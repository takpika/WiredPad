import CoreGraphics
import Foundation

/// Lets a device's virtual display come back as the person left it.
///
/// macOS keeps the mirroring, the arrangement and the resolution of a display that is gone, but
/// gives them back only if that resolution is among the display's modes as it appears. So the
/// display starts at the size it last had, beside the same other displays, rather than at the
/// device's full screen. And as a new size replaces all of a display's modes, for example when
/// the keyboard comes up, the resolution chosen at each size is kept here.
final class DisplayMemory {
    /// What is kept for one set of other displays, as macOS keeps its settings.
    private struct Kept: Codable {
        /// The size of the display when macOS last saved its settings.
        var size: DisplaySize?
        /// The resolution chosen at each size.
        var modes: [String: DisplaySize] = [:]
    }

    private let key: String
    private var kept: [String: Kept]
    private var others: String
    private var mirroring = false

    /// `display` is one still there from before, if any.
    init(deviceID: String, display: CGDirectDisplayID) {
        key = "WiredPad.display." + deviceID
        kept = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
        others = Self.others(than: display)
    }

    var startingSize: DisplaySize? { kept[others]?.size }

    /// The resolutions to try at a size: the chosen one, then twice the pixels for each point.
    func modes(at size: DisplaySize) -> [DisplaySize] {
        guard let chosen = kept[others]?.modes[Self.name(size)], chosen != size.usable else { return [size.usable] }
        return [chosen, size.usable]
    }

    /// Call when the app has given the display a size.
    func applied(_ size: DisplaySize, to display: CGDirectDisplayID) {
        others = Self.others(than: display)
        mirroring = Self.isMirroring(display)
        // macOS still has the size at which it began to mirror another display.
        guard !mirroring else { return }
        kept[others, default: Kept()].size = size
        save()
    }

    /// Call when a size could not be set, so the next display starts at the full screen.
    func failed() {
        kept[others]?.size = nil
        save()
    }

    /// Call when macOS reports a change that the app did not make.
    func changed(_ display: CGDirectDisplayID, at size: DisplaySize) {
        let before = (others, mirroring)
        others = Self.others(than: display)
        mirroring = Self.isMirroring(display)
        // When another display comes or goes, macOS picks the settings, not the person.
        guard before.0 == others, !(before.1 && mirroring) else { return }
        kept[others, default: Kept()].size = size
        // While it mirrors another display it has a resolution to go with that one's.
        if !mirroring, let mode = CGDisplayCopyDisplayMode(display), mode.pixelHeight > 0,
           abs(Double(mode.pixelWidth) / Double(mode.pixelHeight) - Double(size.width) / Double(size.height)) < 0.02 {
            kept[others]?.modes[Self.name(size)] = DisplaySize(width: mode.pixelWidth, height: mode.pixelHeight,
                                                               logicalWidth: mode.width, logicalHeight: mode.height)
        }
        save()
    }

    /// The serial number by which macOS tells one device's display from another's. The first
    /// device has the one that all had before, so what macOS keeps for it still holds.
    ///
    /// Serial 1 was turned with a private WindowServer call in a test build, and macOS
    /// remembers that per display.
    static func serial(for deviceID: String) -> UInt32 {
        let key = "WiredPad.firstDisplayDevice"
        let first = UserDefaults.standard.string(forKey: key) ?? deviceID
        UserDefaults.standard.set(first, forKey: key)
        return first == deviceID ? 2 : max(3, UInt32(deviceID.prefix(8), radix: 16) ?? 3)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(kept) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    private static func name(_ size: DisplaySize) -> String { "\(size.width)x\(size.height)" }

    private static func isMirroring(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayMirrorsDisplay(display) != kCGNullDirectDisplay
    }

    private static func others(than display: CGDirectDisplayID) -> String {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return "" }
        return ids.prefix(Int(count)).filter { $0 != display }
            .map { "\(CGDisplayVendorNumber($0))-\(CGDisplayModelNumber($0))-\(CGDisplaySerialNumber($0))" }
            .sorted().joined(separator: " ")
    }
}

extension DisplaySize {
    /// From macOS 27 on a display can be as small as the area beside the device's keyboard.
    static let anyIsUsable: Bool = if #available(macOS 27, *) { true } else { false }

    /// The size to give the display for video of this size. Older versions of macOS refuse to have
    /// a desktop on a display of less than 800 by 540 points. They get a larger one of the same
    /// shape, which the video then shows smaller.
    var usable: DisplaySize {
        let long = max(logicalWidth, logicalHeight), short = min(logicalWidth, logicalHeight)
        let most = Double(Self.limit) / 2 / Double(long)
        let scale = min(most, max(800 / Double(long), 540 / Double(short)))
        guard !Self.anyIsUsable, scale > 1 else { return self }
        // The long side follows the short one, to keep the shape as exact as can be.
        let newShort = (Double(short) * scale).rounded(scale < most ? .up : .down)
        let newLong = (newShort * Double(long) / Double(short)).rounded()
        let wide = Int(logicalWidth > logicalHeight ? newLong : newShort)
        let high = Int(logicalWidth > logicalHeight ? newShort : newLong)
        return DisplaySize(width: wide * 2, height: high * 2, logicalWidth: wide, logicalHeight: high)
    }
}
