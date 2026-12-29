import Foundation
import Network

/// Carries a link's bytes in order over UDP, for calls through other networks. TCP takes every
/// lost packet for a full path and sends far less for a while, but a phone line loses a packet
/// now and then with plenty of room left, and answers late for a moment now and then. Here a lost
/// packet is only sent again, and how much is sent goes by how much has arrived.
///
/// DTLS protects the datagrams, so nothing here checks who sent them. Everything but `send`,
/// `waitingBytes` and `close` runs on the connection's queue.
final class DatagramStream {
    /// Bytes in the order they were sent.
    var onData: ((Data) -> Void)?
    /// A message that came on its own, see `sendLoose`.
    var onLoose: ((Data) -> Void)?
    /// The other side closed the link.
    var onEnd: (() -> Void)?

    /// Fits a VPN's packets, which hold 1280 bytes, with the headers of IPv6, UDP and DTLS.
    static let payload = 1140
    private static let ackInterval = 0.008
    /// Packets that may wait for a missing one. A second's worth: a phone's answers are late, and
    /// so is what was asked for again.
    private static let reach: UInt64 = 4096
    /// How many rows of packets one acknowledgement tells of at most.
    private static let rows = 48
    private enum Kind: UInt8 { case data = 1, ack = 4, end = 3, loose = 5 }

    private struct Flight {
        let data: Data
        var sentAt: TimeInterval
        let firstSentAt: TimeInterval
        /// Counts transmissions, so that a packet sent again is not taken for lost at once.
        var order: UInt64
        var isLost = false
        var wasLost = false
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let timer: DispatchSourceTimer
    private var isOpen = false, isClosed = false

    // Sending
    private let lock = NSLock()
    private var _waitingBytes = 0
    private var _missingBytes = 0
    private var _roundTrips: [Double] = []
    private var _arrivedBytes = 0
    private var _capacity = 0
    private var _summary = ""
    private var _waits = 0.0
    private var _answerDelay = 0.0
    /// When all that waited by the last answer will have arrived, and bytes per second.
    private var _emptyAt: TimeInterval = 0
    private var _pathSpeed = 1_250_000.0
    /// Messages, or what is left of them, and when a packet with the end of one has to go.
    private var waiting: [(data: Data, due: TimeInterval)] = []
    private var waitingHead = 0
    /// Bytes in `waiting`.
    private var unsent = 0
    /// How long a small message may wait for others to share its packet. Sound comes as hundreds
    /// of them a second, and a phone line drops packets by number, whatever their size.
    private static let company = 0.005
    private var flights: [UInt64: Flight] = [:]
    private var lost: [UInt64] = []
    private var nextSequence: UInt64 = 0
    /// The first packet the other side has yet to get. It turns away what is too far beyond.
    private var firstMissing: UInt64 = 0
    private var order: UInt64 = 0
    private var inFlight = 0
    /// What the path is known to carry, in bytes per second. It only gets less while data waits on
    /// the way: otherwise what arrives says how much was sent, and sending goes by this figure, so
    /// it would sink further and further on a path that has room.
    private var capacity = 1_250_000.0
    /// Nothing has been measured yet.
    private var isGuess = true
    private static let leastCapacity = 60_000.0
    /// How much had arrived when, over the last second, and the same since the path is full.
    private var arrivals: [(time: TimeInterval, bytes: Int)] = []
    private var fullArrivals: [(time: TimeInterval, bytes: Int)] = []
    /// What the path carried before it suddenly got slow.
    private var beforeFall = 0.0
    private var fellAt: TimeInterval = 0
    /// How long everything waits on the way since the path is full, in seconds.
    private var waits = 0.0
    private var isQueued: Bool { waits > 0.06 }
    /// Packets to send again without being asked, and when. A phone line loses some for no longer
    /// than a few hundredths of a second, but to hear of it takes up to a second, and the picture
    /// stands still until then. So as long as there is much room, everything is sent three times.
    /// Not more than a third of what the path carries, though: a phone line carries only that much
    /// for a moment now and then, and with more than that under way all of it would be late.
    private var copies: [[(sequence: UInt64, due: TimeInterval)]] = [[], []]
    private var copyHeads = [0, 0]
    private static let copyDelays = [0.015, 0.045]
    private var copyCredit = 0.0
    private var copyCount = 0
    /// What was sent of late, in bytes per second, without the copies.
    private var sentSpeed = 0.0
    private var sentSpeedAt: TimeInterval = 0
    /// Everything that arrived, and when the last of it did, but for a constant.
    private var arrived = 0
    private var arrivalAt: TimeInterval = 0
    private var credit = 0.0
    private var creditAt: TimeInterval = 0
    private var smoothed = 0.1, variation = 0.05
    private var quickest: [(time: TimeInterval, seconds: Double)] = []
    private var recent: [(time: TimeInterval, seconds: Double)] = []
    /// How much later than others a packet may come before it counts as lost. Everything after it
    /// waits, so not long: packets hardly ever overtake each other on a phone line. Those that
    /// come late there do so by a tenth of a second and more, and one sent again is there first.
    private var overtaking = DatagramStream.leastOvertaking
    private static let leastOvertaking = 0.012
    /// When the newest packet that arrived was sent, by the stamp in it. A packet that was sent
    /// twice may have arrived the first time, which says nothing about all that was sent since.
    private var newestSentAt: TimeInterval = 0
    private var adjustedAt: TimeInterval = 0
    private var sentCount = 0, lostCount = 0, falseCount = 0
    private var allSent = 0, allLost = 0, falselyLost = 0
    private var progressAt: TimeInterval = 0
    private var probes = 0
    /// When something was last sent, and how often the last packet was sent again since.
    private var sentAt: TimeInterval = 0
    private var tails = 0

    // How much later than the quickest the other side's packets come. On a phone line that is
    // often a third of a second, while what is sent there arrives at once. Its answers are late
    // by as much, which must not pass for data that waits on the way there.
    private var answerDelay = 0.0
    /// The most over the last seconds, and when something was last heard.
    private var mostAnswerDelay = 0.0
    private var heardAt: TimeInterval = 0
    private var firstWay: UInt32?
    private var quickestWays: [(time: TimeInterval, seconds: Double)] = []

    // Receiving
    private var expected: UInt64 = 0
    private var early: [UInt64: Data] = [:]
    private var ackAt: TimeInterval?
    private var lastAck: TimeInterval = 0
    private var echo: (stamp: UInt32, at: TimeInterval) = (0, 0)

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
    }

    deinit { timer.cancel() }

    /// Bytes that have not been sent for the first time yet. Safe from any thread.
    var waitingBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return _waitingBytes
    }

    /// Bytes given to `send` that have not arrived yet, as far as known. Safe from any thread.
    var missingBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return _missingBytes
    }

    /// How late what is sent now would arrive, in seconds: by what the last answer said, less the
    /// time since, or by how long the path takes for all that has no answer yet. That answers stay
    /// away says nothing by itself: a phone's are up to a second late while everything arrives in
    /// time, and to wait for them would stop the picture for no reason. Safe from any thread.
    var lateness: TimeInterval { lateness(atMost: .infinity) }

    /// The same, if the path carries no more than this many bytes a second. After it stood still,
    /// all that was held up arrives at once, and the path seems faster than it is.
    func lateness(atMost speed: Double) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard _missingBytes > 0 else { return 0 }
        return max(0, _emptyAt - Self.now, Double(_missingBytes) / min(_pathSpeed, speed) - _answerDelay)
    }

    /// What the last connection over this path carried, in bits per second. Better to begin with
    /// than a guess: a line that has just got slow would be blocked at once.
    func expect(bitRate: Int) {
        queue.async { [weak self] in
            guard let self, self.isGuess else { return }
            self.capacity = min(self.capacity, max(375_000, Double(bitRate) / 8))
        }
    }

    /// How long packets took there and back since the last call, in milliseconds. Unlike the
    /// time until a message is acknowledged, this leaves out the wait for packets sent again.
    /// Safe from any thread.
    func takeRoundTrips() -> [Double] {
        lock.lock(); defer { lock.unlock() }
        let taken = _roundTrips
        _roundTrips.removeAll(keepingCapacity: true)
        return taken
    }

    /// Bytes that reached the other side since the last call, in order or not. Safe from any thread.
    func takeArrivedBytes() -> Int {
        lock.lock(); defer { lock.unlock() }
        defer { _arrivedBytes = 0 }
        return _arrivedBytes
    }

    /// What the path is known to carry, in bits per second. Safe from any thread.
    var bitRate: Int {
        lock.lock(); defer { lock.unlock() }
        return _capacity
    }

    /// How long data waits on the way since the path is full, in seconds. Safe from any thread.
    var pathWait: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return _waits
    }

    /// For the log. Safe from any thread.
    var summary: String {
        lock.lock(); defer { lock.unlock() }
        return _summary
    }

    /// The connection is ready.
    func open() {
        guard !isOpen, !isClosed else { return }
        isOpen = true
        creditAt = Self.now
        receive()
        tick()
    }

    func send(_ packet: Data) {
        lock.lock(); _waitingBytes += packet.count; _missingBytes += packet.count; lock.unlock()
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            let now = Self.now
            self.waiting.append((packet, packet.count < Self.payload && now - self.sentAt < Self.company ? now + Self.company : now))
            self.unsent += packet.count
            self.tick()
        }
    }

    /// Sends a message of at most `payload` bytes on its own: neither in order with the rest, which
    /// it could hold up or wait for, nor again if it gets lost.
    func sendLoose(_ message: Data) {
        queue.async { [weak self] in
            guard let self, self.isOpen, !self.isClosed else { return }
            self.credit -= Double(message.count)
            self.connection.send(content: Data([Kind.loose.rawValue]) + message, completion: .idempotent)
        }
    }

    /// Tells the other side, which would otherwise wait for a while. UDP has no end of its own.
    func close(_ completion: @escaping () -> Void) {
        queue.async { [self] in
            guard isOpen, !isClosed else { isClosed = true; return completion() }
            isClosed = true
            timer.schedule(deadline: .distantFuture)
            let end = Data([Kind.end.rawValue])
            connection.send(content: end, completion: .idempotent)
            connection.send(content: end, completion: .contentProcessed { _ in completion() })
        }
    }

    // MARK: Timing

    /// Sends whatever is due, and sets the timer for what comes next.
    private func tick() {
        guard isOpen, !isClosed else { return }
        let now = Self.now
        if !flights.isEmpty, now >= progressAt + probeDelay {
            // Nothing came back at all: ask again with the oldest packets. The other side's
            // answer tells which of the rest are missing.
            probes += 1
            progressAt = now
            for sequence in flights.filter({ !$0.value.isLost }).keys.sorted().prefix(2) { markLost(sequence) }
            transmit(at: now, isProbe: true)
        }
        transmit(at: now, isProbe: false)
        if !flights.isEmpty, now >= sentAt + tailDelay {
            // Only a later packet's arrival tells that one is missing, and after the last there is
            // none. So send that again: soon, since all of the picture may wait for this.
            tails += 1
            if let last = flights.filter({ !$0.value.isLost }).max(by: { $0.value.order < $1.value.order }) {
                inFlight -= last.value.data.count
                put(last.key, at: now)
            }
        }
        sendCopies(at: now)
        if let due = ackAt, now >= due { acknowledge(at: now) }
        var next = ackAt ?? .infinity
        for (queue, head) in zip(copies, copyHeads) where head < queue.count { next = min(next, queue[head].due) }
        if !flights.isEmpty { next = min(next, progressAt + probeDelay, sentAt + tailDelay) }
        if inFlight < Int(window) {
            if hasMore { next = min(next, now + max(0.001, (1 - credit) / pace)) }
            else if unsent > 0, waiting[waitingHead].due > now { next = min(next, waiting[waitingHead].due) }
        }
        if next < .infinity {
            timer.schedule(deadline: .now() + max(0.0005, next - now), leeway: .microseconds(200))
        } else {
            timer.schedule(deadline: .distantFuture)
        }
    }

    private var hasMore: Bool {
        if !lost.isEmpty { return true }
        guard unsent > 0, nextSequence < firstMissing + Self.reach else { return false }
        return unsent >= Self.payload || waiting[waitingHead].due <= Self.now
    }
    private var base: TimeInterval { quickest.map(\.seconds).min() ?? 0.1 }
    /// Bytes that may be under way. Answers that are late say nothing about the way there.
    private var window: Double { max(64_000, capacity * (base + 0.15 + mostAnswerDelay)) }
    /// Bytes per second. Spread out, since a phone line that gets too much at once goes silent for
    /// a second or more, but faster than the path is known to be for as long as nothing waits. A
    /// path this quick is a building's own network, which takes a whole picture at once.
    private var pace: Double { capacity * (isQueued ? 0.85 : base < 0.008 ? 4 : 1.5) }
    /// A phone line can go silent for seconds. Two packets now and then cost nothing, and find out
    /// soon that it is back.
    private var probeDelay: TimeInterval {
        min(probes > 0 ? 0.3 : 1, max(0.1, smoothed + 4 * variation + 0.02))
    }

    /// Longer each time, and then left to the probes.
    private var tailDelay: TimeInterval { tails < 4 ? 0.025 * Double(1 << tails) : .infinity }

    // MARK: Sending

    private func transmit(at now: TimeInterval, isProbe: Bool) {
        // A busy device runs the timer some milliseconds late, which must not cost any speed.
        credit = min(credit + (now - creditAt) * pace, max(8 * Double(Self.payload), pace * 0.015))
        creditAt = now
        connection.batch {
            var probesLeft = isProbe ? 2 : 0
            while hasMore {
                if isProbe { guard probesLeft > 0, !lost.isEmpty else { break }; probesLeft -= 1 }
                else if credit <= 0 || inFlight >= Int(window) { break }
                if lost.isEmpty {
                    let data = nextPayload()
                    lock.lock(); _waitingBytes -= data.count; lock.unlock()
                    tails = 0
                    flights[nextSequence] = Flight(data: data, sentAt: now, firstSentAt: now, order: 0)
                    put(nextSequence, at: now)
                    nextSequence += 1
                } else {
                    put(lost.removeFirst(), at: now)
                }
            }
        }
        if waitingHead > 512, waitingHead * 2 > waiting.count {
            waiting.removeFirst(waitingHead)
            waitingHead = 0
        }
    }

    /// As much of what waits as fits in a packet.
    private func nextPayload() -> Data {
        var payload = Data(capacity: Self.payload)
        while payload.count < Self.payload, waitingHead < waiting.count {
            let data = waiting[waitingHead].data, part = data.prefix(Self.payload - payload.count)
            payload.append(part)
            if part.count == data.count {
                waiting[waitingHead].data = Data()
                waitingHead += 1
            } else {
                waiting[waitingHead].data = data.dropFirst(part.count)
            }
        }
        unsent -= payload.count
        return payload
    }

    private func put(_ sequence: UInt64, at now: TimeInterval) {
        guard var flight = flights[sequence] else { return }
        if inFlight == 0 { progressAt = now }
        order += 1
        flight.order = order
        flight.sentAt = now
        flight.isLost = false
        flights[sequence] = flight
        inFlight += flight.data.count
        sentAt = now
        credit -= Double(flight.data.count)
        sentCount += 1; allSent += 1
        sentSpeed += Double(flight.data.count) / 0.3
        for (index, delay) in Self.copyDelays.enumerated() { copies[index].append((sequence, now + delay)) }
        transfer(sequence, flight.data, at: now)
    }

    private func sendCopies(at now: TimeInterval) {
        let passed = min(0.1, now - sentSpeedAt)
        sentSpeed *= exp(-passed / 0.3)
        sentSpeedAt = now
        copyCredit = min(20_000, copyCredit + passed * max(0, capacity * 0.35 - sentSpeed))
        for index in copies.indices {
            while copyHeads[index] < copies[index].count, copies[index][copyHeads[index]].due <= now {
                let sequence = copies[index][copyHeads[index]].sequence
                copyHeads[index] += 1
                guard let flight = flights[sequence], !flight.isLost, !isQueued, copyCredit >= Double(flight.data.count) else { continue }
                copyCredit -= Double(flight.data.count)
                copyCount += 1
                transfer(sequence, flight.data, at: now)
            }
            if copyHeads[index] > 512 || copyHeads[index] == copies[index].count {
                copies[index].removeFirst(copyHeads[index])
                copyHeads[index] = 0
            }
        }
    }

    private func transfer(_ sequence: UInt64, _ data: Data, at now: TimeInterval) {
        var packet = Data(capacity: 13 + data.count)
        packet.append(Kind.data.rawValue)
        packet.append(WireFraming.uint64(sequence))
        packet.append(Self.bytes(Self.stamp(now)))
        packet.append(data)
        connection.send(content: packet, completion: .idempotent)
    }

    private func markLost(_ sequence: UInt64) {
        guard var flight = flights[sequence], !flight.isLost else { return }
        flight.isLost = true
        flight.wasLost = true
        flights[sequence] = flight
        inFlight -= flight.data.count
        lostCount += 1; allLost += 1
        // The oldest first: everything after it waits for it.
        lost.insert(sequence, at: lost.firstIndex { $0 > sequence } ?? lost.endIndex)
    }

    private func acknowledged(_ data: Data, at now: TimeInterval) {
        guard let next = WireFraming.readUInt64(data, at: 1), data.count >= 19, next <= nextSequence else { return }
        firstMissing = max(firstMissing, next)
        let bytes = [UInt8](data)
        let stamp = Self.readStamp(bytes, at: 9)
        let held = Double(Self.readShort(bytes, at: 13)) / 10_000
        let trip = Double(Self.stamp(now) &- stamp) / 10_000 - held
        if trip > 0, trip < 60 { newestSentAt = max(newestSentAt, now - trip - held) }
        timeWay(from: Self.readStamp(bytes, at: 15), at: now)
        // The rows of packets that are there beyond the first missing one.
        var rows: [Range<UInt64>] = [], end = next
        for index in stride(from: 19, to: bytes.count - 3, by: 4) {
            let start = end + UInt64(Self.readShort(bytes, at: index))
            end = start + UInt64(Self.readShort(bytes, at: index + 2))
            rows.append(start..<end)
        }
        let gone = flights.keys.filter { sequence in sequence < next || (sequence < end && rows.contains { $0.contains(sequence) }) }
        var count = 0
        for sequence in gone {
            guard let flight = flights.removeValue(forKey: sequence) else { continue }
            count += flight.data.count
            // Here before what was sent again can be: it was only late.
            if flight.isLost || (flight.wasLost && now - flight.sentAt < base * 0.8) {
                falselyLost += 1
                falseCount += 1
                let late = newestSentAt - flight.firstSentAt
                if late < 0.08 { overtaking = max(overtaking, min(0.08, late * 1.3)) }
            }
            if flight.isLost {
                lost.removeAll { $0 == sequence }
            } else {
                inFlight -= flight.data.count
            }
        }
        if count > 0 {
            arrived += count
            // Answers that were held up come all at once, and would make the path look faster than
            // it is.
            let last = arrivalAt
            arrivalAt = max(arrivalAt, now - answerDelay - held)
            // A phone line that went silent for a while says nothing about what it carries.
            if arrivalAt - last > 0.4 { arrivals.removeAll(); fullArrivals.removeAll() }
            lock.lock(); _arrivedBytes += count; _missingBytes -= count; lock.unlock()
            progressAt = now
            probes = 0
        }
        if trip > 0, trip < 60 {
            variation += (abs(trip - smoothed) - variation) / 8
            smoothed += (trip - smoothed) / 8
            let there = max(min(trip, base), trip - answerDelay)
            recent.append((now, there))
            lock.lock()
            _emptyAt = now - answerDelay + there - base
            if _roundTrips.count < 1024 { _roundTrips.append(there * 1000) }
            lock.unlock()
            if let last = quickest.last, now - last.time < 0.5 {
                quickest[quickest.count - 1].seconds = min(last.seconds, trip)
            } else {
                quickest.append((now, trip))
            }
        }
        // Later packets arrived, so these are missing.
        for sequence in flights.filter({ !$0.value.isLost && $0.value.sentAt + overtaking <= newestSentAt }).keys { markLost(sequence) }
        adjust(at: now)
    }

    /// Looks at the path as a whole, once per round trip.
    private func adjust(at now: TimeInterval) {
        guard now - adjustedAt >= min(0.2, max(0.1, smoothed)) else { return }
        adjustedAt = now
        recent.removeAll { now - $0.time > 0.3 }
        quickest.removeAll { now - $0.time > 30 }
        let base = self.base, least = recent.map(\.seconds).min() ?? base
        arrivals.append((arrivalAt, arrived))
        arrivals.removeAll { arrivalAt - $0.time > 1 }
        let carried = arrivals.first.map { arrivalAt > $0.time ? Double(arrived - $0.bytes) / (arrivalAt - $0.time) : 0 } ?? 0
        // A few packets that come late are no full path.
        waits = (least - base) * carried > 25_000 ? least - base : 0
        if isQueued {
            // As long as data waits on the way, the path is full, and what arrives is what it carries.
            fullArrivals.append((arrivalAt, arrived))
            fullArrivals.removeAll { arrivalAt - $0.time > 1 }
            if let first = fullArrivals.first, arrivalAt - first.time >= 0.25 {
                let speed = max(Self.leastCapacity, Double(arrived - first.bytes) / (arrivalAt - first.time))
                if speed < capacity * 0.55 {
                    if beforeFall == 0 { fellAt = now }
                    beforeFall = max(beforeFall, capacity)
                }
                capacity = speed
                isGuess = false
            }
        } else {
            fullArrivals.removeAll()
            // How much more it carries shows when more arrives. Packets that came close together
            // for a moment only look like speed.
            if let first = arrivals.last(where: { arrivalAt - $0.time >= 0.25 }), arrivalAt - first.time < 0.5 {
                let speed = Double(arrived - first.bytes) / (arrivalAt - first.time)
                if speed > capacity { capacity = min(speed, capacity * 1.5); isGuess = false }
            }
            if beforeFall > 0 {
                // After a short pause a phone line carries as much as before.
                capacity = max(capacity, beforeFall * (now - fellAt < 1.5 ? 0.95 : 0.6))
                beforeFall = 0
            }
        }
        // A phone line loses a dozen packets in a row now and then. Only many of a lot count.
        if sentCount >= 300 {
            if (lostCount - falseCount) * 100 > sentCount * 25 { capacity = max(Self.leastCapacity, capacity * 0.8) }
            sentCount = 0; lostCount = 0; falseCount = 0
            overtaking = max(Self.leastOvertaking, overtaking * 0.95)
        }
        lock.lock()
        // Half of a guess, so that nothing counts on it.
        _capacity = Int(capacity * (isGuess ? 4 : 8))
        _waits = waits
        _pathSpeed = capacity
        _summary = "path \(Int(capacity * 8) / 1000) kbps, carries \(Int(carried * 8) / 1000), round trip \(Int(base * 1000)) to \(Int(smoothed * 1000)) ms, waits \(Int(waits * 1000)), lost \(allLost) of \(allSent), \(falselyLost) falsely, \(copyCount) copies"
        lock.unlock()
    }

    // MARK: Receiving

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, !self.isClosed else { return }
            if let data, let kind = data.first.flatMap(Kind.init) {
                let now = Self.now
                switch kind {
                case .data: self.arrived(data, at: now)
                case .ack: self.acknowledged(data, at: now)
                case .loose: self.onLoose?(data.dropFirst())
                case .end: self.onEnd?()
                }
                self.tick()
            }
            // A failed connection reports that by its state.
            if error == nil { self.receive() }
        }
    }

    private func arrived(_ data: Data, at now: TimeInterval) {
        guard data.count > 13, let sequence = WireFraming.readUInt64(data, at: 1) else { return }
        guard sequence < expected + Self.reach else { return }
        echo = (Self.readStamp([UInt8](data.prefix(13)), at: 9), now)
        timeWay(from: echo.stamp, at: now)
        if ackAt == nil { ackAt = max(now, lastAck + Self.ackInterval) }
        guard sequence >= expected, early[sequence] == nil else { return }
        early[sequence] = data.dropFirst(13)
        while let next = early.removeValue(forKey: expected) {
            expected += 1
            onData?(next)
        }
    }

    /// The two clocks have nothing to do with each other, but run equally fast.
    private func timeWay(from stamp: UInt32, at now: TimeInterval) {
        let way = Self.stamp(now) &- stamp, first = firstWay ?? way
        firstWay = first
        let seconds = Double(Int32(bitPattern: way &- first)) / 10_000
        if let last = quickestWays.last, now - last.time < 0.5 {
            quickestWays[quickestWays.count - 1].seconds = min(last.seconds, seconds)
        } else {
            quickestWays.append((now, seconds))
            quickestWays.removeAll { now - $0.time > 30 }
        }
        answerDelay = seconds - (quickestWays.map(\.seconds).min() ?? seconds)
        mostAnswerDelay = max(min(0.45, answerDelay), mostAnswerDelay * exp((heardAt - now) / 3))
        heardAt = now
        lock.lock(); _answerDelay = base + mostAnswerDelay; lock.unlock()
    }

    /// Says which packets are here. Not more often than every few milliseconds, since a phone's
    /// way up may be narrow.
    private func acknowledge(at now: TimeInterval) {
        ackAt = nil
        lastAck = now
        var packet = Data([Kind.ack.rawValue])
        packet.append(WireFraming.uint64(expected))
        packet.append(Self.bytes(echo.stamp))
        let held = UInt16(min(65_535, (now - echo.at) * 10_000))
        packet.append(Self.bytes(held))
        // Shows how late this comes, which has nothing to do with the way of the data.
        packet.append(Self.bytes(Self.stamp(Self.now)))
        var end = expected, row: (start: UInt64, end: UInt64)?, count = 0
        func add() {
            guard let row, count < Self.rows else { return }
            packet.append(Self.bytes(UInt16(row.start - end)))
            packet.append(Self.bytes(UInt16(row.end - row.start)))
            end = row.end
            count += 1
        }
        for sequence in early.keys.sorted() {
            if row?.end == sequence { row?.end += 1; continue }
            add()
            row = (sequence, sequence + 1)
        }
        add()
        connection.send(content: packet, completion: .idempotent)
    }

    // MARK: Time stamps, in tenths of a millisecond

    private static func stamp(_ time: TimeInterval) -> UInt32 { UInt32(truncatingIfNeeded: UInt64(time * 10_000)) }
    private static func bytes<Value: FixedWidthInteger>(_ value: Value) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }
    private static func readShort(_ bytes: [UInt8], at offset: Int) -> Int { Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) }
    private static func readStamp(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
}
