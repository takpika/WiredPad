import AVFAudio
import CoreAudio
import Foundation

/// The iPad as one of the Mac's sound outputs, for macOS's own sound settings to choose.
///
/// The audio driver shows it when it is installed, with the iPad's volume for macOS's slider and
/// keys. Without the driver it is an aggregate device around an output the Mac already has, which
/// gives it a clock but cannot have a volume. Either way a tap takes what is played to it. macOS
/// allows the tap with the Screen Recording permission WiredPad already has. Should WiredPad
/// quit unexpectedly, the sound comes out of the Mac.
final class RemoteSpeaker {
    /// Sound to play on the iPad. Called on a queue of its own.
    private let onSound: (SoundPacket) -> Void
    /// Whether the iPad is the Mac's chosen sound output. Called on a queue of its own.
    private let onSelected: (Bool) -> Void
    /// The volume chosen on the Mac, for the iPad to take. Called on a queue of its own.
    private let onVolume: (SoundVolume) -> Void

    /// Core Audio can take its time to answer, so nothing here runs on the main thread. One queue
    /// for all keeps a device's end before the beginning of the next.
    private static let queue = DispatchQueue(label: "WiredPad.speaker", qos: .userInitiated)
    private let soundQueue = DispatchQueue(label: "WiredPad.speaker.sound", qos: .userInteractive)
    private let aggregateUID: String
    /// The driver's device has an identifier of its own: with the aggregate's, a tap made after
    /// one took the other's place would hear nothing.
    private var uid: String { driver == kAudioObjectUnknown ? aggregateUID : aggregateUID + ".driver" }
    private let name: String
    private var device = AudioObjectID(kAudioObjectUnknown)
    /// The driver that shows the device, or unknown for an aggregate device.
    private var driver = AudioObjectID(kAudioObjectUnknown)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var reader = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var listeners: [(object: AudioObjectID, address: AudioObjectPropertyAddress,
                             block: AudioObjectPropertyListenerBlock)] = []
    private var stopped = false
    private var starts = 0
    private var selectAgain = false
    private var failures = 0
    private var reading = false
    private var selected: Bool?
    /// What both sides have, once the iPad has told its volume.
    private var volume: SoundVolume?
    private var sampleRate = 48_000
    private var silentFrames = 0
    private var heardBuffers = 0
    /// While a sound plays and the tap has yet to be checked: what it had heard before, and when
    /// the sound began.
    private var hearing: (before: Int, from: Date)?

    /// `iPadID` keeps the device the same one across connections, so macOS chooses it again
    /// when it comes back after it was chosen once.
    init(iPadID: String, name: String, onSound: @escaping (SoundPacket) -> Void, onSelected: @escaping (Bool) -> Void,
         onVolume: @escaping (SoundVolume) -> Void) {
        aggregateUID = Self.uidPrefix + iPadID
        self.name = name
        self.onSound = onSound
        self.onSelected = onSelected
        self.onVolume = onVolume
        Self.queue.async { [self] in start() }
    }

    /// The volume the iPad has, or was given with its buttons.
    func setVolume(_ level: Float) {
        Self.queue.async { [self] in
            guard selected == true, let shown = shownVolume() else { return }
            let before = volume
            // From here on the listener sees nothing new in it.
            volume = SoundVolume(level: level, muted: before == nil && shown.muted)
            set(device, kAudioDevicePropertyVolumeScalar, Float32(level))
            // The iPad's buttons end the silence, as the Mac's own do.
            if before != nil, shown.muted { set(device, kAudioDevicePropertyMute, UInt32(0)) }
            if before?.muted != volume?.muted, let volume { onVolume(volume) }
        }
    }

    /// Removes the device. macOS goes back to the output it used before.
    func stop() {
        Self.queue.async { [self] in
            stopped = true
            tearDown()
        }
    }

    /// Lets the devices go before WiredPad quits, unless Core Audio does not answer.
    static func finish() {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    /// macOS keeps the device of a WiredPad that did not get to remove it.
    static func removeLeftovers() {
        queue.async { destroyLeftovers() }
    }

    private static func destroyLeftovers() {
        for device in outputs() where uid(of: device).hasPrefix(uidPrefix) {
            AudioHardwareDestroyAggregateDevice(device)
        }
    }

    private static let uidPrefix = (Bundle.main.bundleIdentifier ?? "WiredPad") + ".sound."

    // MARK: The device

    private func start() {
        do {
            try make()
        } catch {
            linkLog.error("sound output: \(error.localizedDescription, privacy: .public)")
            tearDown()
            failures += 1
            if failures < 10 { return startSoon() }
        }
        // Core Audio starts again when the driver is installed or removed, and forgets the device.
        // The driver comes a little after Core Audio does.
        let system = AudioObjectID(kAudioObjectSystemObject)
        listen(system, kAudioHardwarePropertyServiceRestarted) { [weak self] in
            self?.failures = 0
            self?.startSoon()
        }
        listen(system, kAudioHardwarePropertyPlugInList) { [weak self] in
            guard let self, AudioDriver.object != driver else { return }
            startSoon()
        }
    }

    /// Makes the device anew once Core Audio has settled: before that the Mac has no outputs, and
    /// a tap made just as they come never hears anything.
    private func startSoon() {
        if selected == true { selectAgain = true }
        tearDown()
        starts += 1
        let mine = starts
        Self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !stopped, mine == starts else { return }
            start()
        }
    }

    private func make() throws {
        Self.destroyLeftovers()
        driver = AudioDriver.object
        if driver != kAudioObjectUnknown {
            try showDevice()
        } else {
            guard let carrier = Self.carrier() else { throw Self.error("the Mac has no sound output") }
            try Self.check(AudioHardwareCreateAggregateDevice([
                kAudioAggregateDeviceUIDKey: uid,
                kAudioAggregateDeviceNameKey: name,
                kAudioAggregateDeviceIsPrivateKey: 0,
                kAudioAggregateDeviceMainSubDeviceKey: carrier,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: carrier]],
            ] as CFDictionary, &device), "device")
        }

        let description = CATapDescription(__excludingProcesses: [], andDeviceUID: uid, withStream: 0)
        description.name = name
        description.isPrivate = true
        description.muteBehavior = .muted
        try Self.check(AudioHardwareCreateProcessTap(description, &tap), "tap")
        try Self.check(AudioHardwareCreateAggregateDevice([
            kAudioAggregateDeviceUIDKey: uid + ".reader",
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceIsPrivateKey: 1,
            // The reader then waits for sound, so none is missed and nothing runs before it.
            kAudioAggregateDeviceTapAutoStartKey: 1,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ] as CFDictionary, &reader), "reader")
        // Small steps, since each one's length is added to the delay.
        var address = Self.address(kAudioDevicePropertyBufferFrameSize), step = UInt32(128)
        AudioObjectSetPropertyData(reader, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &step)
        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, reader, soundQueue) { [weak self] _, input, _, _, _ in
            self?.deliver(input)
        }, "reader")

        listen(device, kAudioDevicePropertyDeviceIsRunningSomewhere) { [weak self] in self?.updateReading() }
        listen(tap, kAudioTapPropertyFormat) { [weak self] in self?.updateFormat() }
        listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.updateSelected()
        }
        if driver != kAudioObjectUnknown {
            for property in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
                listen(device, property, kAudioObjectPropertyScopeOutput) { [weak self] in self?.updateVolume() }
            }
        }
        updateFormat()
        // macOS knows the choice only while the device stays the same one.
        if selectAgain {
            selectAgain = false
            Self.chooseOutput(device)
        }
        updateSelected()
        arm()
        linkLog.info("sound output \(self.device) made, driver \(self.driver != 0), \(self.sampleRate) Hz")
    }

    /// Asks the driver for the device and waits for Core Audio to list it.
    private func showDevice() throws {
        try Self.check(AudioDriver.show(["uid": uid, "name": name], on: driver), "driver")
        let deadline = Date(timeIntervalSinceNow: 3)
        repeat {
            device = AudioDriver.translate(uid, kAudioHardwarePropertyTranslateUIDToDevice)
            if device != kAudioObjectUnknown { return }
            usleep(10_000)
        } while Date() < deadline
        throw Self.error("the driver's device did not appear")
    }

    private func tearDown() {
        for entry in listeners {
            var address = entry.address
            AudioObjectRemovePropertyListenerBlock(entry.object, &address, Self.queue, entry.block)
        }
        listeners = []
        if let ioProc {
            AudioDeviceStop(reader, ioProc)
            AudioDeviceDestroyIOProcID(reader, ioProc)
        }
        ioProc = nil
        // The device goes before its tap, or the sound would come out of the Mac for a moment.
        if driver != kAudioObjectUnknown {
            _ = AudioDriver.show([:], on: driver)
            // Core Audio would not take the device again while it still has this one.
            let deadline = Date(timeIntervalSinceNow: 1)
            while Date() < deadline, AudioDriver.translate(uid, kAudioHardwarePropertyTranslateUIDToDevice) != kAudioObjectUnknown {
                usleep(5_000)
            }
        } else if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
        }
        if reader != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(reader) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = AudioObjectID(kAudioObjectUnknown)
        reader = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        driver = AudioObjectID(kAudioObjectUnknown)
        reading = false
        hearing = nil
        selected = nil
        volume = nil
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ change: @escaping () -> Void) {
        var address = Self.address(selector, scope)
        let block: AudioObjectPropertyListenerBlock = { _, _ in change() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, Self.queue, block) == noErr else { return }
        listeners.append((object, address, block))
    }

    private func updateSelected() {
        let output: AudioObjectID = Self.value(AudioObjectID(kAudioObjectSystemObject),
                                               kAudioHardwarePropertyDefaultOutputDevice) ?? 0
        guard device != kAudioObjectUnknown else { return }
        let now = output == device
        guard now != selected else { return }
        selected = now
        // The iPad answers with the volume it has then.
        volume = nil
        linkLog.info("sound output chosen: \(now)")
        onSelected(now)
    }

    private func updateVolume() {
        guard let last = volume, let shown = shownVolume(), shown != last else { return }
        volume = shown
        onVolume(shown)
    }

    private func shownVolume() -> SoundVolume? {
        guard let level: Float32 = Self.value(device, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput)
        else { return nil }
        let muted: UInt32? = Self.value(device, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)
        return SoundVolume(level: level, muted: muted == 1)
    }

    private func set<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) {
        var address = Self.address(selector, kAudioObjectPropertyScopeOutput), value = value
        AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value)
    }

    private func updateFormat() {
        guard let format: AudioStreamBasicDescription = Self.value(tap, kAudioTapPropertyFormat),
              format.mSampleRate > 0 else { return }
        let rate = Int(format.mSampleRate)
        soundQueue.async { [weak self] in self?.sampleRate = rate }
    }

    // MARK: Reading

    /// Once started, the reader runs on after the sound ends, which would keep the Mac awake.
    private func updateReading() {
        let playing = (Self.value(device, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? UInt32(0)) != 0
        if playing, !reading {
            reading = true
            let heard = soundQueue.sync { heardBuffers }
            hearing = (heard, Date())
            Self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, reading, hearing?.before == heard else { return }
                hearing = nil
                checkHearing(since: heard)
            }
        } else if !playing, reading, let ioProc {
            reading = false
            AudioDeviceStop(reader, ioProc)
            arm()
            // The tap takes a moment to start, so a very short sound tells nothing.
            if let hearing, hearing.from.timeIntervalSinceNow < -0.4 { checkHearing(since: hearing.before) }
            hearing = nil
        }
    }

    /// Makes the device anew if the tap heard nothing of what played, not even silence.
    private func checkHearing(since heard: Int) {
        if soundQueue.sync(execute: { heardBuffers }) != heard { return failures = 0 }
        failures += 1
        linkLog.error("sound output: the tap hears nothing (\(self.failures))")
        if failures < 10 { startSoon() }
    }

    private func arm() {
        guard let ioProc else { return }
        let result = AudioDeviceStart(reader, ioProc)
        if result != noErr { linkLog.error("sound output reader: \(result)") }
    }

    private func deliver(_ input: UnsafePointer<AudioBufferList>) {
        heardBuffers &+= 1
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, first.mNumberChannels > 0,
              let left = first.mData?.assumingMemoryBound(to: Float.self) else { return }
        // The channels are either interleaved or in a buffer each.
        let stride = Int(first.mNumberChannels)
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / stride
        let other = stride > 1 ? left + 1 : (buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil)
        let right = other ?? left
        var samples = [Int16](repeating: 0, count: frames * 2)
        var silent = true
        for frame in 0..<frames {
            let l = left[frame * stride], r = right[frame * stride]
            if l != 0 || r != 0 { silent = false }
            samples[frame * 2] = Int16(max(-1, min(1, l)) * 32767)
            samples[frame * 2 + 1] = Int16(max(-1, min(1, r)) * 32767)
        }
        // Apps often keep playing silence; it need not be sent.
        silentFrames = silent ? silentFrames + frames : 0
        guard silentFrames < sampleRate / 2 else { return }
        onSound(SoundPacket(sampleRate: sampleRate, samples: samples))
    }

    // MARK: Core Audio

    /// The output to build the device around: the Mac's own speakers when it has them, since
    /// that wakes no headphones and is always there.
    private static func carrier() -> String? {
        let candidates = outputs().filter {
            value($0, kAudioDevicePropertyTransportType) != UInt32(kAudioDeviceTransportTypeAggregate)
        }
        let output: AudioObjectID? = value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        let chosen = candidates.first { value($0, kAudioDevicePropertyTransportType) == UInt32(kAudioDeviceTransportTypeBuiltIn) }
            ?? candidates.first { $0 == output } ?? candidates.first
        return chosen.map(uid)
    }

    private static func chooseOutput(_ device: AudioObjectID) {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice), device = device
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &device)
    }

    private static func outputs() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyDevices)
        var size = UInt32(0)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).filter {
            var streams = Self.address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
            var size = UInt32(0)
            return AudioObjectGetPropertyDataSize($0, &streams, 0, nil, &size) == noErr && size > 0
        }
    }

    private static func uid(of device: AudioObjectID) -> String {
        let uid: Unmanaged<CFString>? = value(device, kAudioDevicePropertyDeviceUID)
        return uid?.takeRetainedValue() as String? ?? ""
    }

    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                 _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = address(selector, scope)
        var size = UInt32(MemoryLayout<T>.size)
        let memory = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, memory) == noErr,
              size == MemoryLayout<T>.size else { return nil }
        return memory.move()
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func check(_ result: OSStatus, _ step: String) throws {
        if result != noErr { throw error("\(step) failed with \(result)") }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "WiredPad.sound", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Compresses the Mac's sound for a call. Not safe from several threads.
final class SoundCompressor {
    private var converter: AVAudioConverter?
    private var input: AVAudioFormat?
    private var samples: [Int16] = []
    private var count: UInt32 = 0
    private var recent: [Data] = []

    /// What there is to send since the last call.
    func add(_ sound: SoundPacket) -> [SoundFrames] {
        if converter == nil || input?.sampleRate != Double(sound.sampleRate) {
            input = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sound.sampleRate), channels: 2, interleaved: true)
            converter = input.flatMap { input in SoundFrames.format.flatMap { AVAudioConverter(from: input, to: $0) } }
            converter?.bitRate = 96_000
            samples = []
        }
        guard let converter, let input else { return [] }
        samples += sound.samples
        // As much as a moment needs, so that none is left half full.
        let needed = SoundFrames.length * sound.sampleRate / SoundFrames.sampleRate
        var ready: [SoundFrames] = []
        while samples.count >= needed * 2 {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(needed)),
                  let target = buffer.int16ChannelData?[0] else { return ready }
            buffer.frameLength = AVAudioFrameCount(needed)
            for index in 0..<needed * 2 { target[index] = samples[index] }
            samples.removeFirst(needed * 2)
            let output = AVAudioCompressedBuffer(format: converter.outputFormat, packetCapacity: 4,
                                                 maximumPacketSize: max(1, converter.maximumOutputPacketSize))
            var given = false
            converter.convert(to: output, error: nil) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : buffer
            }
            for index in 0..<Int(output.packetCount) {
                guard let place = output.packetDescriptions?[index], place.mDataByteSize > 0 else { continue }
                recent.append(Data(bytes: output.data + Int(place.mStartOffset), count: Int(place.mDataByteSize)))
                count &+= 1
                while recent.count > 3 || recent.reduce(4, { $0 + 2 + $1.count }) > DatagramStream.payload, recent.count > 1 { recent.removeFirst() }
                ready.append(SoundFrames(first: count &- UInt32(recent.count), moments: recent))
            }
        }
        return ready
    }
}
