import AVFAudio
import os

/// The Mac's sound between its arrival and the iPad's speaker. It keeps just enough waiting to
/// bridge uneven arrivals, and says how much faster or slower to play so that the two devices'
/// clocks stay together.
final class SoundBuffer {
    let sampleRate: Int
    private let lock = OSAllocatedUnfairLock()
    private let capacity: Int
    private let ring: UnsafeMutablePointer<Int16>
    private var written = 0
    private var read = 0
    private var playing = false
    private var packetFrames = 0
    private var renderFrames = 0
    /// Frames to jump ahead by, to be rid of a delay that is no longer needed.
    private var skip = 0
    private var speed: Float = 1
    private var gapCount = 0

    private var fewest = Int.max
    private var playedInSecond = 0
    /// The fewest frames that were waiting in each of the last seconds.
    private var history: [Int] = []
    /// How many seconds must have done without a delay before it goes. A gap leaves the sound
    /// delayed by its length, which covers the next one; the more often there are gaps, the
    /// longer that is kept.
    private var patience = 2
    private var secondsSinceGap = 0

    init(sampleRate: Int) {
        self.sampleRate = sampleRate
        capacity = sampleRate * 2
        ring = .allocate(capacity: capacity * 2)
        history.reserveCapacity(Self.longestPatience + 1)
    }

    deinit { ring.deallocate() }

    private static let longestPatience = 32
    /// The longest sound waits, in milliseconds.
    private static let mostDelay = 400

    /// How many frames should be waiting when the fewest are. An arrival that slips behind the
    /// playing of a step takes a whole step away, which the clocks make happen now and then.
    private var margin: Int { renderFrames + sampleRate / 250 }

    /// The playing speed, the waiting time in seconds and the number of gaps so far.
    var state: (speed: Float, delay: Double, gaps: Int) {
        lock.withLockUnchecked { (speed, Double(written - read) / Double(sampleRate), gapCount) }
    }

    func write(_ samples: [Int16]) {
        let frames = samples.count / 2
        guard frames > 0, frames < capacity else { return }
        lock.withLockUnchecked {
            if written - read + frames > capacity { read = written + frames - capacity }
            for frame in 0..<frames {
                let slot = (written + frame) % capacity * 2
                ring[slot] = samples[frame * 2]
                ring[slot + 1] = samples[frame * 2 + 1]
            }
            written += frames
            packetFrames = frames
            // After a phone line stood still, all that was under way comes at once. Go on with the
            // newest instead of playing everything late from then on.
            if written - read > Self.mostDelay * sampleRate / 1000 {
                skip = max(skip, written - read - margin - renderFrames - packetFrames)
            }
        }
    }

    /// Fills both channels, with silence while nothing is waiting. Called on the audio thread.
    func render(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        lock.withLockUnchecked {
            var fadeIn = false
            renderFrames = max(renderFrames, frames)
            if !playing, written - read >= margin + frames + packetFrames {
                playing = true
                fadeIn = true
                history.removeAll(keepingCapacity: true)
                startSecond()
            }
            let count = playing ? max(0, min(frames, written - read - skip)) : 0
            let ends = playing && count < frames
            let last = count > 0 ? (read + skip + count - 1) % capacity * 2 : 0
            let quiet = count > 0 ? ring[last] == 0 && ring[last + 1] == 0 : true
            for frame in 0..<count {
                var gain = Float(1) / 32768
                if fadeIn { gain *= min(1, Float(frame) / 64) }
                if ends { gain *= min(1, Float(count - 1 - frame) / 64) }
                let slot = (read + frame) % capacity * 2
                var l = Float(ring[slot]), r = Float(ring[slot + 1])
                if skip > 0 {
                    let ahead = (read + skip + frame) % capacity * 2, share = Float(frame + 1) / Float(count)
                    l += (Float(ring[ahead]) - l) * share
                    r += (Float(ring[ahead + 1]) - r) * share
                }
                left[frame] = l * gain
                right[frame] = r * gain
            }
            for frame in count..<frames { left[frame] = 0; right[frame] = 0 }
            guard playing else { return }
            read = min(written, read + skip + count)
            skip = 0
            if ends {
                playing = false
                speed = 1
                // The Mac stops sending in silence, so only sound that breaks off is a gap.
                if !quiet {
                    gapCount += 1
                    patience = min(Self.longestPatience, patience * 2)
                    secondsSinceGap = 0
                }
                return
            }
            fewest = min(fewest, written - read)
            playedInSecond += frames
            if playedInSecond >= sampleRate { adjust() }
        }
    }

    private func startSecond() {
        fewest = .max
        playedInSecond = 0
    }

    private func adjust() {
        history.append(fewest)
        if history.count > Self.longestPatience { history.removeFirst() }
        startSecond()
        secondsSinceGap += 1
        if secondsSinceGap % 60 == 0 { patience = max(2, patience / 2) }
        guard history.count >= patience, let least = history.suffix(patience).min() else {
            speed = 1
            return
        }
        let extra = least - margin
        if extra > sampleRate / 100 {
            skip = extra
            for second in history.indices { history[second] -= extra }
            speed = 1
        } else {
            // At most 0.2 %, which is not heard as a change of pitch.
            speed = 1 + max(-0.002, min(0.002, Float(extra) / Float(sampleRate * 3)))
        }
    }
}

/// Plays the Mac's sound while the iPad is one of its sound outputs.
final class SoundPlayer {
    private let queue = DispatchQueue(label: "WiredPad.sound", qos: .userInteractive)
    private var buffer: SoundBuffer?
    private var engine: AVAudioEngine?
    private var varispeed: AVAudioUnitVarispeed?
    private var timer: DispatchSourceTimer?
    private var chosen = false
    private var muted = false
    private var lastPacket: TimeInterval = 0
    private var lastStart: TimeInterval = 0
    private var outputLatency = 0.0
    private var earlierGaps = 0
    private var decoder: AVAudioConverter?
    /// The first moment of `SoundFrames` that has not been played yet.
    private var nextMoment: UInt32 = 0

    /// Whether the iPad is the Mac's chosen output. The player then stays ready, so that the
    /// beginning of a sound is not lost while the speaker starts.
    func setChosen(_ chosen: Bool) {
        queue.async {
            self.chosen = chosen
            if chosen { self.prepare(sampleRate: self.buffer?.sampleRate ?? 48_000) }
        }
    }

    func play(_ data: Data) {
        guard let packet = SoundPacket(data) else { return }
        queue.async {
            self.lastPacket = Self.now
            self.prepare(sampleRate: packet.sampleRate)
            self.buffer?.write(packet.samples)
        }
    }

    /// Sound on a call. A message may be missing, and has moments that came before.
    func play(frames data: Data) {
        guard let frames = SoundFrames(data) else { return }
        queue.async {
            self.lastPacket = Self.now
            self.prepare(sampleRate: SoundFrames.sampleRate)
            let last = frames.first &+ UInt32(frames.moments.count)
            // Another count: the Mac started anew.
            if self.nextMoment > last &+ 250 { self.nextMoment = 0 }
            for (index, moment) in frames.moments.enumerated() {
                let number = frames.first &+ UInt32(index)
                guard number >= self.nextMoment else { continue }
                self.nextMoment = number + 1
                if let samples = self.decode(moment) { self.buffer?.write(samples) }
            }
        }
    }

    private func decode(_ moment: Data) -> [Int16]? {
        if decoder == nil, let from = SoundFrames.format,
           let to = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(SoundFrames.sampleRate), channels: 2, interleaved: true) {
            decoder = AVAudioConverter(from: from, to: to)
        }
        guard let decoder, let output = AVAudioPCMBuffer(pcmFormat: decoder.outputFormat, frameCapacity: 2 * AVAudioFrameCount(SoundFrames.length))
        else { return nil }
        let input = AVAudioCompressedBuffer(format: decoder.inputFormat, packetCapacity: 1, maximumPacketSize: moment.count)
        moment.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: moment.count)
        input.byteLength = UInt32(moment.count)
        input.packetCount = 1
        input.packetDescriptions?[0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(moment.count))
        var given = false
        decoder.convert(to: output, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        guard output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength) * 2))
    }

    /// Silenced on the Mac, which leaves the iPad's volume as it is.
    func setMuted(_ muted: Bool) {
        queue.async {
            self.muted = muted
            self.engine?.mainMixerNode.outputVolume = muted ? 0 : 1
        }
    }

    func stop() {
        queue.async {
            self.chosen = false
            self.muted = false
            self.stopEngine()
            self.buffer = nil
            self.earlierGaps = 0
            self.decoder = nil
            self.nextMoment = 0
        }
    }

    /// nil while nothing plays.
    var report: SoundReport? {
        queue.sync {
            guard let buffer, Self.now - lastPacket < 1 else { return nil }
            let state = buffer.state
            return SoundReport(waitingMS: state.delay * 1000, outputMS: outputLatency * 1000, gaps: earlierGaps + state.gaps)
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Starts the speaker unless it runs. A call or a change of headphones stops it, and it then
    /// starts again with the next sound.
    private func prepare(sampleRate: Int) {
        if let buffer, buffer.sampleRate == sampleRate, engine?.isRunning == true { return }
        guard buffer?.sampleRate != sampleRate || Self.now - lastStart > 0.5 else { return }
        lastStart = Self.now
        stopEngine()
        let buffer = SoundBuffer(sampleRate: sampleRate)
        earlierGaps += self.buffer?.state.gaps ?? 0
        self.buffer = buffer
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 2) else { return }
        let engine = AVAudioEngine()
        let varispeed = AVAudioUnitVarispeed()
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let channels = UnsafeMutableAudioBufferListPointer(list)
            guard channels.count == 2, let left = channels[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = channels[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            buffer.render(Int(frames), left: left, right: right)
            return noErr
        }
        engine.attach(source)
        engine.attach(varispeed)
        engine.connect(source, to: varispeed, format: format)
        engine.connect(varispeed, to: engine.mainMixerNode, format: format)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try? session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            engine.mainMixerNode.outputVolume = muted ? 0 : 1
            try engine.start()
            outputLatency = session.outputLatency + session.ioBufferDuration
        } catch {
            Logger(subsystem: "WiredPad", category: "sound").error("\(error.localizedDescription, privacy: .public)")
            return
        }
        self.engine = engine
        self.varispeed = varispeed
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        if !chosen, Self.now - lastPacket > 5 { return stopEngine() }
        if let buffer { varispeed?.rate = buffer.state.speed }
    }

    private func stopEngine() {
        timer?.cancel()
        timer = nil
        engine?.stop()
        engine = nil
        varispeed = nil
    }
}
