import CoreMedia
import Foundation
import VideoToolbox

enum HardwareVideoEncoderError: Error, LocalizedError {
    case operation(String, OSStatus)
    var errorDescription: String? {
        if case let .operation(name, status) = self {
            return L10n.tr("mac.error.encode.operation", L10n.tr(name), status)
        }
        return nil
    }
}

final class HardwareVideoEncoder {
    let codec: String
    /// 10-bit HEVC tagged as BT.2100 PQ, for an iPad that can show HDR.
    let hdr: Bool
    let width: Int
    let height: Int
    /// The video is this much smaller than the pictures given, along each side.
    let scale: Double
    private(set) var frameRate: Int
    private(set) var bitRate: Int
    /// How often a whole picture is sent. Every link delivers all there is, so a decoder needs
    /// one only to start with, or to recover from an error of its own.
    var keyFrameSeconds = 2 {
        didSet { if keyFrameSeconds != oldValue { setFrameRate(frameRate) } }
    }

    private var session: VTCompressionSession?
    private let onPacket: (WireType, Data) -> Void
    private var lastFormat: VideoFormat?
    private var beginsAnew = false
    private let statsLock = NSLock()
    private var completedFrames = 0
    private var framesInside = 0
    /// The encoder keeps pictures until more come, whatever it was asked for. On the capture queue only.
    private var holdsPictures = false
    private var pausesHolding = 0
    private var sentSincePause = 0
    private var failedFrames = 0
    private var skippedFrames = 0
    private var lastBytes: Int?
    private var lastTime = CMTime.invalid
    private var totalEncodeMS = 0.0

    init(codec: String, hdr: Bool = false, width: Int, height: Int, frameRate: Int, scale: Double = 1,
         onPacket: @escaping (WireType, Data) -> Void) throws {
        guard codec == "hevc" || codec == "h264", !hdr || codec == "hevc" else {
            throw HardwareVideoEncoderError.operation("encode.stage.codec", -1)
        }
        self.codec = codec
        self.hdr = hdr
        self.width = width
        self.height = height
        self.scale = scale
        self.frameRate = frameRate
        self.bitRate = min(VideoRate.untested, max(8_000_000, width * height * frameRate / 10))
        self.onPacket = onPacket

        // Low-latency rate control encodes each frame as it arrives, without holding frames
        // back to even out the bit rate. Fall back to the normal mode where it is unsupported.
        var created: VTCompressionSession?
        var status: OSStatus = -1
        // The encoder makes larger pictures fit by itself.
        let codedWidth = Self.coded(width, scale), codedHeight = Self.coded(height, scale)
        for lowLatency in [true, false] {
            var specification: [String: Any] = [
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true
            ]
            if lowLatency {
                guard #available(macOS 11.3, *) else { continue }
                specification[Self.lowLatencyKey()] = true
            }
            status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: Int32(codedWidth), height: Int32(codedHeight),
                codecType: codec == "hevc" ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                encoderSpecification: specification as CFDictionary, imageBufferAttributes: nil,
                compressedDataAllocator: nil, outputCallback: hardwareEncodeOutput,
                refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &created
            )
            if status == noErr, created != nil { break }
        }
        guard status == noErr, let created else {
            throw HardwareVideoEncoderError.operation("encode.stage.create", status)
        }
        session = created
        try set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        try set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        try set(kVTCompressionPropertyKey_ProfileLevel,
                hdr ? kVTProfileLevel_HEVC_Main10_AutoLevel
                    : codec == "hevc" ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        if hdr {
            // Written into the stream, so the iPad's decoder and display layer treat it as HDR.
            try set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_2020)
            try set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)
            try set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_2020)
        }
        try set(kVTCompressionPropertyKey_ExpectedFrameRate, frameRate as CFNumber)
        try set(kVTCompressionPropertyKey_AverageBitRate, bitRate as CFNumber)
        try set(kVTCompressionPropertyKey_MaxKeyFrameInterval, (frameRate * 2) as CFNumber)
        // Optional speed-ups; not every encoder supports them.
        if #available(macOS 11, *) {
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
                                 value: kCFBooleanTrue)
        }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        let prepared = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepared == noErr else { throw HardwareVideoEncoderError.operation("encode.stage.prepare", prepared) }
    }

    deinit {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
    }

    /// Not a part of the loop above: the compiler would read the name before the check of the macOS
    /// version, and macOS without that name ends the app there.
    @available(macOS 11.3, *) @inline(never)
    private static func lowLatencyKey() -> String {
        kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String
    }

    private func set(_ key: CFString, _ value: CFTypeRef) throws {
        guard let session else { return }
        let status = VTSessionSetProperty(session, key: key, value: value)
        guard status == noErr else { throw HardwareVideoEncoderError.operation("encode.stage.setting", status) }
    }

    /// Video has an even number of pixels each way.
    private static func coded(_ length: Int, _ scale: Double) -> Int {
        scale == 1 ? length : Int((Double(length) * scale / 2).rounded()) * 2
    }

    /// The same encoder for smaller or larger video.
    func scaled(to scale: Double) throws -> HardwareVideoEncoder {
        try HardwareVideoEncoder(codec: codec, hdr: hdr, width: width, height: height,
                                 frameRate: frameRate, scale: scale, onPacket: onPacket)
    }

    func isAlike(_ other: HardwareVideoEncoder) -> Bool {
        codec == other.codec && hdr == other.hdr && width == other.width && height == other.height
    }

    /// Goes on in place of another one, which has then sent everything it had. The iPad has
    /// nothing of this size, so it begins with a whole picture.
    func takeOver(from other: HardwareVideoEncoder) {
        setBitRate(other.bitRate, floor: 0)
        if frameRate != other.frameRate { setFrameRate(other.frameRate) }
        keyFrameSeconds = other.keyFrameSeconds
        if let session = other.session { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }
        lastFormat = nil
        beginsAnew = true
    }

    /// Encodes a picture, or the same one again `delay` seconds after it was captured.
    func encode(_ sample: CMSampleBuffer, after delay: TimeInterval = 0) throws {
        guard let session, let pixel = CMSampleBufferGetImageBuffer(sample) else { return }
        var time = CMSampleBufferGetPresentationTimeStamp(sample)
        if delay > 0 { time = CMTimeAdd(time, CMTime(seconds: delay, preferredTimescale: 100_000)) }
        if lastTime.isValid, time <= lastTime { time = CMTimeAdd(lastTime, CMTime(value: 1, timescale: 1000)) }
        lastTime = time
        let refcon = Unmanaged.passRetained(NSNumber(value: ProcessInfo.processInfo.systemUptime)).toOpaque()
        let whole = beginsAnew ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        beginsAnew = false
        statsLock.lock(); framesInside += 1; statsLock.unlock()
        sentSincePause += 1
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixel,
            presentationTimeStamp: time,
            duration: .invalid, frameProperties: whole, sourceFrameRefcon: refcon, infoFlagsOut: nil
        )
        if status != noErr {
            Unmanaged<NSNumber>.fromOpaque(refcon).release()
            statsLock.lock(); framesInside -= 1; statsLock.unlock()
        }
        guard status == noErr else { throw HardwareVideoEncoderError.operation("encode.stage.frame", status) }
        if holdsPictures { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time) }
    }

    /// Lets go of the pictures an encoder may keep until more come. Called once none has come for a while.
    func finish() {
        statsLock.lock(); let inside = framesInside; statsLock.unlock()
        // One or two may still be at work by now. More of them, pause after pause, are being kept;
        // an encoder that is only slow for a moment has none left at one of them.
        if sentSincePause > 2 {
            pausesHolding = inside > 2 ? pausesHolding + 1 : 0
            if pausesHolding == 3 { holdsPictures = true }
        }
        sentSincePause = 0
        guard inside > 0, let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    /// The most the picture has use for, in bits per second.
    var enoughBitRate: Int {
        VideoRate.enough(width: Self.coded(width, scale), height: Self.coded(height, scale), frameRate: frameRate)
    }

    func setBitRate(_ value: Int, floor: Int = 4_000_000) {
        guard let session else { return }
        let adjusted = min(enoughBitRate, max(floor, value))
        if VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
                                value: adjusted as CFNumber) == noErr {
            bitRate = adjusted
        }
    }

    func setFrameRate(_ value: Int) {
        guard let session else { return }
        if VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate,
                                value: value as CFNumber) == noErr {
            frameRate = value
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
                                 value: (value * keyFrameSeconds) as CFNumber)
        }
    }

    func takeTelemetry(queuedBytes: Int) -> VideoTelemetry {
        statsLock.lock()
        defer { statsLock.unlock() }
        let report = VideoTelemetry(side: "mac", frames: completedFrames, droppedFrames: failedFrames,
                                    averageProcessingMS: completedFrames > 0 ? totalEncodeMS / Double(completedFrames) : 0,
                                    queuedBytes: queuedBytes, bitRate: bitRate)
        completedFrames = 0
        failedFrames = 0
        totalEncodeMS = 0
        return report
    }

    /// How many frames the encoder left out since the last call, as it does when the picture
    /// changes by more than its bit rate has room for.
    func takeSkippedFrames() -> Int {
        statsLock.lock(); defer { statsLock.unlock() }
        defer { skippedFrames = 0 }
        return skippedFrames
    }

    /// How large the last frame came out, or nil if the encoder left it out.
    var lastFrameBytes: Int? {
        statsLock.lock(); defer { statsLock.unlock() }
        return lastBytes
    }

    fileprivate func finishFrame(start: Double, status: OSStatus, sample: CMSampleBuffer?) {
        statsLock.lock()
        framesInside -= 1
        lastBytes = status == noErr ? sample.map(CMSampleBufferGetTotalSampleSize) : nil
        if status == noErr, sample != nil {
            completedFrames += 1
            totalEncodeMS += (ProcessInfo.processInfo.systemUptime - start) * 1000
        } else {
            failedFrames += 1
            skippedFrames += 1
        }
        statsLock.unlock()
        if let sample, status == noErr { receive(sample) }
    }

    fileprivate func receive(_ sample: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [NSDictionary]
        let isKeyframe = attachments?.first?[kCMSampleAttachmentKey_NotSync] == nil
        if isKeyframe, let description = CMSampleBufferGetFormatDescription(sample) {
            var sets: [Data] = []
            for index in 0..<(codec == "hevc" ? 3 : 2) {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let result = codec == "hevc"
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                        description, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                        parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        description, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                        parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                guard result == noErr, let pointer else { return }
                sets.append(Data(bytes: pointer, count: size))
            }
            let format = VideoFormat(codec: codec, width: Self.coded(width, scale), height: Self.coded(height, scale),
                                     parameterSets: sets)
            if format != lastFormat {
                lastFormat = format
                if let encoded = try? JSONEncoder().encode(format) { onPacket(.videoFormat, encoded) }
            }
        }
        let length = CMBlockBufferGetDataLength(block)
        var frame = Data(count: length + 1)
        frame[0] = isKeyframe ? 1 : 0
        let copied = frame.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base.advanced(by: 1))
        }
        if copied == noErr { onPacket(.videoFrame, frame) }
    }
}

private let hardwareEncodeOutput: VTCompressionOutputCallback = { refcon, frameRefcon, status, _, sample in
    guard let refcon else { return }
    let start = frameRefcon.map { Unmanaged<NSNumber>.fromOpaque($0).takeRetainedValue().doubleValue } ?? ProcessInfo.processInfo.systemUptime
    Unmanaged<HardwareVideoEncoder>.fromOpaque(refcon).takeUnretainedValue().finishFrame(start: start, status: status, sample: sample)
}
