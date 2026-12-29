import Foundation

/// How far the bit rate for video may go: as far as the path carries it, and a picture gets better.
enum VideoRate {
    /// As far as it goes on a path that has not shown what it carries.
    static let untested = 36_000_000

    /// Half as much again as the path was seen to carry, in bits per second.
    static func most(carried: Double) -> Int { max(untested, Int(carried * 1.5)) }

    /// What a picture has use for: one and a half bits for each pixel. With Mission Control full of
    /// windows, the hardest thing on a desktop, the median PSNR is 33 dB at a third of a bit, 41 at
    /// 0.85, 46 at 1.3, and 48 from there on, where the encoder no longer uses all it may. Any more
    /// would only wait on the way.
    static func enough(width: Int, height: Int, frameRate: Int) -> Int {
        max(untested, width * height * frameRate * 3 / 2)
    }
}

/// The bit rate for video on a path through other networks. That may be the internet, which can
/// carry a tenth of what Wi-Fi does, or a router in the same building, which carries as much. The
/// rate goes by what the path was seen to carry, and by whether the video arrives in time. Over
/// TCP neither is known, so there it goes by how much waits to be sent.
struct RemoteRate {
    static let start = 6_000_000
    static let floor = 1_000_000
    /// How often to send a whole picture, which takes a slow path a while.
    static let keyFrameSeconds = 10

    private var checked: TimeInterval?
    /// How long a round trip usually takes, in milliseconds, and how long one in five takes.
    private var typical = 100.0
    private var slow = 150.0
    /// What the iPad acknowledged of late, in bytes, and over how long.
    private var deliveries: [(bytes: Int, seconds: TimeInterval)] = []
    /// At how many checks in a row too much was waiting.
    private var full = 0
    /// Without a figure from the path: what it carried when too much last waited, in bits per
    /// second, and when that was.
    private var known: (bitRate: Double, time: TimeInterval)?
    private var cutAt: TimeInterval = 0
    /// What the rate was then.
    private var cutFrom = 0
    /// At how many checks in a row data waited on the way.
    private var waiting = 0
    /// When much of the screen last changed.
    private var movedAt: TimeInterval = 0
    /// At how many checks in a row the encoder left out frames, and at how many it had much room.
    private var crowded = 0
    private var calm = 0
    private var busy = 0
    /// The largest share of the screen that was new of late, and the share that proved to be
    /// little work: a blinking dot may count as a third of the screen.
    private var latestChange = 0.0
    private var lightChange = 0.0

    /// Bits per second over the last checks.
    private func carried(over checks: Int) -> Double {
        let latest = deliveries.suffix(checks), seconds = latest.reduce(0) { $0 + $1.seconds }
        return seconds > 0 ? Double(latest.reduce(0) { $0 + $1.bytes }) * 8 / seconds : 0
    }

    func isDue(at now: TimeInterval) -> Bool {
        checked.map { now - $0 >= 0.25 } ?? true
    }

    /// The rate to go on with. `delivered` is what the iPad acknowledged since the last call, in
    /// bytes, `queued` what it has yet to, `skipped` how many frames the encoder left out because
    /// the rate had no room for them, `leftOut` how many never got to it since too much waited,
    /// `path` what the path is known to carry, if anything, and `wait` how long data waits on the
    /// way there since the path is full, in seconds.
    mutating func next(after rate: Int, roundTrips: [Double], delivered: Int, skipped: Int, leftOut: Int,
                       queued: Int, path: Int?, wait: TimeInterval, at now: TimeInterval) -> Int {
        guard let last = checked else {
            checked = now
            return rate
        }
        checked = now
        // Nothing was sent while the picture stood still, which would pass for a slow path.
        if now - last > 1 { deliveries = [] } else { deliveries.append((delivered, now - last)) }
        if deliveries.count > 16 { deliveries.removeFirst() }
        if !roundTrips.isEmpty {
            let sorted = roundTrips.sorted()
            typical += (sorted[sorted.count / 2] - typical) / 4
            slow += (sorted[sorted.count * 4 / 5] - slow) / 8
        }
        let isFull = leftOut > 0 || (path == nil && queued > queueLimit(at: rate))
        full = isFull ? full + 1 : 0
        crowded = skipped > 1 ? crowded + 1 : 0
        calm = skipped == 0 && leftOut == 0 && carried(over: 4) < Double(rate) * 0.3 ? calm + 1 : 0
        // A single sharp picture also takes much for a second.
        busy = carried(over: 4) > Double(rate) * 0.6 ? busy + 1 : 0
        if calm >= 4 { lightChange = max(lightChange, latestChange) }
        if busy >= 8 || crowded >= 2 { lightChange = 0 }
        if calm == 0 || calm >= 4 { latestChange = 0 }
        let isUsed = skipped > 0 || carried(over: 4) > Double(rate) / 2
        if let path {
            // Only a full path calls for less, and not at once: a phone line carries a quarter for
            // half a second now and then, and then as much as before.
            waiting = wait > 0.08 ? waiting + 1 : 0
            if waiting >= 2 {
                guard now - cutAt >= 0.5 else { return rate }
                // What the path carries on average, such moments included. That falls short when
                // there was little to send, so it only counts for so much.
                cutFrom = max(Int(carried(over: 16)), Int(Double(max(cutFrom, rate)) * 0.85))
                cutAt = now
                let less = max(Double(rate) * (wait > 0.3 ? 0.5 : 0.75), Double(path) * 0.85, carried(over: 8) * 0.9)
                return max(Self.floor, min(rate, Int(less)))
            }
            guard leftOut == 0, wait < 0.04 else { return rate }
            // Only as much as was really sent shows that nothing waits.
            guard skipped > 0 || carried(over: 4) > Double(rate) * 0.7 || rate < Int(Double(path) * 0.7) else { return rate }
            let most = max(rate, VideoRate.most(carried: Double(path)))
            guard cutAt > 0 else { return min(most, Int(Double(rate) * 1.25)) }
            // Quickly up to a little less than what was too much, or to what was seen to arrive
            // since. From there on slowly, and faster the longer it goes well, since the path may
            // have got better.
            let near = max(Int(Double(cutFrom) * 0.92), Int(Double(path) * 0.65))
            if rate < near { return min(most, near, Int(Double(rate) * 1.25)) }
            return min(most, Int(Double(rate) * (1 + min(0.25, 0.01 + 0.025 * max(0, now - cutAt - 3)))))
        }
        if isFull {
            // One large picture does that for a moment.
            guard full > 2 else { return rate }
            full = 0
            let through = max(carried(over: 2), carried(over: 4))
            known = (through, now)
            return max(Self.floor, min(rate, max(rate / 2, Int(through * 0.85))))
        }
        guard isUsed else { return rate }
        // Near what was too much, go slowly at first, and faster the longer it goes well: the path
        // may have got better.
        let step = known.map { Double(rate) < $0.bitRate * 0.7 ? 0.25 : min(0.25, 0.01 * (now - $0.time)) } ?? 0.25
        return min(max(rate, VideoRate.most(carried: carried(over: 4))), Int(Double(rate) * (1 + step)))
    }

    /// The sizes the video may have, along each side.
    static let scales = [1, 2.0 / 3, 0.5]

    /// How much smaller to make the video. When much of the screen moves, as in Mission Control,
    /// a full-size picture has too few bits for each pixel, and the encoder leaves out most
    /// frames: at 3 Mbps five of six, but none at two thirds of the size. Nobody can tell while
    /// it moves, and once it stands still, or little changes, it is as sharp as ever again.
    /// `changed` is the share of the screen that is new in this picture.
    mutating func scale(from scale: Double, pixels: Int, rate: Int, changed: Double, at now: TimeInterval) -> Double {
        latestChange = max(latestChange, changed)
        if changed > max(0.25, lightChange) || crowded >= 2 { movedAt = now }
        // The sharp picture is a large one, and would be in the way if it all moves again.
        guard now - movedAt < min(1.5, max(0.4, 4_000_000 / Double(rate))) else { return 1 }
        // With this much, all frames get through at the full size.
        if scale == 1, Double(rate) > 2.3 * Double(pixels) { return 1 }
        let wanted = Double(rate) < 0.7 * Double(pixels) ? Self.scales[2] : Self.scales[1]
        // Every change takes a whole picture, so go up only once it stands still.
        return min(scale, scale < 1 && crowded == 0 ? scale : wanted)
    }

    /// Whether to leave out frames until more has arrived. A page would go on scrolling after the
    /// finger stopped if it waited on the way. `lateness` tells how late this one would arrive.
    func isFull(at rate: Int, missing: Int, lateness: TimeInterval?) -> Bool {
        guard let lateness else { return missing > queueLimit(at: rate) }
        return lateness > 0.1 || missing > 1_500_000
    }

    /// The same over TCP, in bytes: what the path holds by itself, some of it sent twice, and a
    /// tenth of a second on top.
    private func queueLimit(at rate: Int) -> Int {
        max(60_000, Int(Double(rate) / 8 * (0.1 + 1.5 * min(typical, 120) / 1000)))
    }
}

/// The most the iPad decodes in time, while that is less than the picture has use for.
struct DecodableRate {
    /// In bits per second, or nil if the iPad keeps up with everything.
    private(set) var most: Int?

    /// The rate to go on with, after pictures at this one took the iPad too long.
    mutating func fellBehind(at rate: Int) -> Int {
        let less = max(VideoRate.untested, Int(Double(rate) * 0.75))
        most = less
        return less
    }

    /// Called for each second in which the iPad kept up. `enough` is what the picture has use for.
    mutating func keptUp(enough: Int) {
        guard let most else { return }
        let more = Int(Double(most) * 1.02)
        self.most = more < enough ? more : nil
    }
}

/// The bit rate for video on a path between two devices near each other: below what the path
/// carries without queueing. Data that waits in a queue shows up as round trips longer than the
/// path's quickest one, so the rate drops as soon as that wait grows, and climbs back slowly while
/// it stays short.
struct NearbyRate {
    /// Wi-Fi carries far less than a cable. Start at a rate it can take, rather than let the queue
    /// grow until this catches up.
    static let start = 12_000_000

    private var checked: TimeInterval = 0
    /// Less than this under way, in bits per second, cannot fill a path that carries the lowest rate.
    private static let little = 3_000_000.0
    /// Round trips of late and what was delivered since the check before, and the quickest round
    /// trip of each check, in milliseconds.
    private var recent: [(since: TimeInterval, time: TimeInterval, ms: [Double], bytes: Int)] = []
    private var quickest: [(time: TimeInterval, ms: Double)] = []
    /// The most the path was seen to carry, in bits per second.
    private var carried = 0.0
    /// What the last check went by, for the log.
    private(set) var summary = ""

    func isDue(onAWDL: Bool, at now: TimeInterval) -> Bool { now - checked >= (onAWDL ? 2 : 0.25) }

    /// The rate to go on with, after the round trips since the last call. `delivered` is what the
    /// iPad acknowledged since then, and `queued` what it has yet to, in bytes.
    mutating func next(after rate: Int, roundTrips: [Double], delivered: Int, queued: Int, onAWDL: Bool,
                       at now: TimeInterval) -> Int {
        let since = checked > 0 && checked < now ? checked : now - 0.25
        if checked > 0, now > checked { carried = max(carried, Double(delivered) * 8 / (now - checked)) }
        checked = now
        guard let least = roundTrips.min() else { return rate }
        // The quickest round trip over the last ten seconds stands for the empty path.
        quickest.append((now, least))
        quickest.removeAll { now - $0.time > 10 }
        recent.append((since, now, roundTrips, delivered))
        recent.removeAll { now - $0.time > (onAWDL ? 1.9 : 0.95) }
        let samples = recent.flatMap(\.ms).sorted()
        // A full path delays everything, so go by the typical wait. A radio also leaves its channel
        // for up to a tenth of a second, once or twice a second, whatever the rate: AWDL to get back
        // to the network, and an iPad on the network for reasons of its own. All that was sent
        // meanwhile is late at once, and lowering the rate does not help it.
        let empty = quickest.map(\.ms).min() ?? least
        let wait = samples[samples.count / 2] - empty
        summary = "\(samples.count) round trips, quickest \(Int(empty)) ms, typical \(Int(wait + empty)), slow \(Int(samples[samples.count * 9 / 10])), carried \(Int(carried / 1000)) kbps"
        // While the picture is still, a handful of small packets is all there is, and one gap makes
        // half of them late. That says nothing about the path, and a lower rate would not help it.
        let saysNothing = Double(recent.reduce(queued) { $0 + $1.bytes }) * 8 / (now - recent[0].since) < Self.little
        if queued > max(1_000_000, Int(Double(rate) / 8 * 0.12)) || (wait > (onAWDL ? 40 : 25) && !saysNothing) {
            // The next check goes by what comes after this one.
            recent = []
            carried *= 0.85
            return Int(Double(rate) * 0.85)
        }
        guard wait < 15 || saysNothing else { return rate }
        return min(max(rate, VideoRate.most(carried: carried)), Int(Double(rate) * (onAWDL ? 1.08 : 1.03)))
    }
}
