import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Takes the pictures of one display, each as it changes. ScreenCaptureKit gives them from
/// macOS 13 on. macOS 12 has that only from 12.3 on, in an early form, so there it is
/// `CGDisplayStream`, which it replaced.
@MainActor protocol ScreenCapture: AnyObject {
    /// Looks the display up as it is now. False if macOS does not list it.
    func findDisplay() async throws -> Bool
    /// Starts to give pictures of this size. Called again after it stopped, it starts afresh.
    func start(_ settings: ScreenCaptureSettings) async throws
    func stop() async
    /// Goes on with pictures of another size, of the display as it is now.
    func resize(to size: DisplaySize) async throws
}

struct ScreenCaptureSettings {
    var size: DisplaySize
    let frameRate: Int
    let hdr: Bool
}

struct ScreenCaptureEvents {
    let queue: DispatchQueue
    /// Called on `queue` with each picture.
    let onPicture: (CMSampleBuffer) -> Void
    /// macOS ended the capture on its own. Called on any queue.
    let onStop: (Error) -> Void
}

@MainActor func makeScreenCapture(of display: CGDirectDisplayID, _ events: ScreenCaptureEvents) -> any ScreenCapture {
    if #available(macOS 13, *) { StreamCapture(display, events) } else { DisplayStreamCapture(display, events) }
}

/// The key a picture has its changed areas under, as ScreenCaptureKit names it.
private let changedAreas = "SCStreamUpdateFrameDirtyRect"

/// How much of the screen is new in a picture, from 0 to 1.
func changedShare(of sample: CMSampleBuffer) -> Double {
    let key: String = if #available(macOS 13, *) { SCStreamFrameInfo.dirtyRects.rawValue } else { changedAreas }
    guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]])?.first,
          let areas = info[key] as? [Any], let pixel = CMSampleBufferGetImageBuffer(sample) else { return 0 }
    let area = areas.reduce(0.0) { sum, rect in
        guard let rect = CGRect(dictionaryRepresentation: rect as! CFDictionary) else { return sum }
        return sum + rect.width * rect.height
    }
    return min(1, area / Double(CVPixelBufferGetWidth(pixel) * CVPixelBufferGetHeight(pixel)))
}

@available(macOS 13, *)
private final class StreamCapture: NSObject, ScreenCapture, SCStreamOutput, SCStreamDelegate {
    private let display: CGDirectDisplayID
    private let events: ScreenCaptureEvents
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var configuration: SCStreamConfiguration?

    init(_ display: CGDirectDisplayID, _ events: ScreenCaptureEvents) {
        self.display = display
        self.events = events
    }

    func findDisplay() async throws -> Bool {
        try await find(tries: 10, every: 200_000_000) { _ in true }
    }

    private func find(tries: Int, every pause: UInt64, where fits: (SCDisplay) -> Bool) async throws -> Bool {
        for _ in 0..<tries {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if let found = content.displays.first(where: { $0.displayID == display && fits($0) }) {
                filter = SCContentFilter(display: found, excludingWindows: [])
                return true
            }
            try await Task.sleep(nanoseconds: pause)
        }
        return false
    }

    func start(_ settings: ScreenCaptureSettings) async throws {
        guard let filter else { return }
        let configuration = SCStreamConfiguration()
        configuration.width = settings.size.width
        configuration.height = settings.size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.frameRate))
        // One more than usual, since the last picture is kept until the iPad has it.
        configuration.queueDepth = 4
        configuration.showsCursor = true
        if #available(macOS 15, *), settings.hdr {
            configuration.captureDynamicRange = .hdrLocalDisplay
            configuration.pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            configuration.colorSpaceName = CGColorSpace.itur_2100_PQ
            configuration.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_2020
        }
        self.configuration = configuration
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: events.queue)
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() async {
        let ending = stream
        stream = nil
        try? await ending?.stopCapture()
    }

    func resize(to size: DisplaySize) async throws {
        // Matched by shape, not by points: a 3x iPhone screen gets a 2x mode, whose
        // points differ from the iPhone's. A stale filter would capture only part of it.
        _ = try await find(tries: 10, every: 100_000_000) {
            abs($0.width * size.height - $0.height * size.width) <= size.height
        }
        // Without one, a start is to come, with this size.
        guard let stream, let configuration else { return }
        configuration.width = size.width
        configuration.height = size.height
        if let filter { try await stream.updateContentFilter(filter) }
        try await stream.updateConfiguration(configuration)
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen { events.onPicture(sample) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in if self.stream === stream { events.onStop(error) } }
    }
}

private final class DisplayStreamCapture: ScreenCapture {
    private struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private let display: CGDirectDisplayID
    private let events: ScreenCaptureEvents
    private var stream: CGDisplayStream?
    private var settings: ScreenCaptureSettings?
    /// Guards the two below. The events' queue cannot, as it is never free while the screen changes
    /// faster than its pictures are encoded.
    private nonisolated let lock = NSLock()
    /// The stream the pictures are wanted of, by number.
    private nonisolated(unsafe) var current = 0
    /// Every stream until macOS reports its end, as it asks for.
    private nonisolated(unsafe) var streams: [Int: CGDisplayStream] = [:]

    init(_ display: CGDirectDisplayID, _ events: ScreenCaptureEvents) {
        self.display = display
        self.events = events
    }

    private nonisolated func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func findDisplay() async throws -> Bool { CGDisplayIsOnline(display) != 0 }

    func start(_ settings: ScreenCaptureSettings) async throws {
        self.settings = settings
        let mine = locked { current += 1; return current }
        let properties: [CFString: Any] = [
            CGDisplayStream.showCursor: true,
            // A little less than a frame, or every other one of the display's could come too soon.
            CGDisplayStream.minimumFrameTime: 0.9 / Double(settings.frameRate),
            CGDisplayStream.queueDepth: 4,
        ]
        let stream = CGDisplayStream(dispatchQueueDisplay: display, outputWidth: settings.size.width,
                                     outputHeight: settings.size.height,
                                     pixelFormat: Int32(bitPattern: kCVPixelFormatType_32BGRA),
                                     properties: properties as CFDictionary, queue: events.queue) { status, time, surface, update in
            if status == .stopped {
                self.events.queue.async {
                    // Let go of outside the lock.
                    let ended = self.locked { self.streams.removeValue(forKey: mine) }
                    withExtendedLifetime(ended) {}
                }
            }
            guard self.locked({ self.current == mine }) else { return }
            switch status {
            case .frameComplete:
                if let surface, let sample = Self.sample(surface, at: time, update) { self.events.onPicture(sample) }
            case .stopped:
                self.events.onStop(Failure(errorDescription: "the display stream ended"))
            default: break
            }
        }
        guard let stream else { throw Failure(errorDescription: "no display stream") }
        locked { streams[mine] = stream }
        let result = stream.start()
        guard result == .success else {
            locked { streams[mine] = nil }
            throw Failure(errorDescription: "display stream error \(result.rawValue)")
        }
        self.stream = stream
    }

    func stop() async {
        locked { current += 1 }
        stream?.stop()
        stream = nil
    }

    func resize(to size: DisplaySize) async throws {
        guard var settings, stream != nil else { return }
        settings.size = size
        await stop()
        try await start(settings)
    }

    /// The picture as ScreenCaptureKit would give it.
    private nonisolated static func sample(_ surface: IOSurfaceRef, at time: UInt64, _ update: CGDisplayStreamUpdate?) -> CMSampleBuffer? {
        // This marks the surface as in use, so the stream leaves it alone meanwhile.
        var made: Unmanaged<CVPixelBuffer>?
        CVPixelBufferCreateWithIOSurface(nil, surface, nil, &made)
        guard let pixel = made?.takeRetainedValue() else { return nil }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockMakeHostTimeFromSystemUnits(time),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        var count = 0
        if let sample, let areas = update?.getRects(.dirtyRects, rectCount: &count),
           let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary])?.first {
            info[changedAreas] = (0..<count).map { areas[$0].dictionaryRepresentation }
        }
        return sample
    }
}
