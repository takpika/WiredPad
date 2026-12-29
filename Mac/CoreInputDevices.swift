import CoreHID
import Foundation

extension KeyboardLayout.Shape {
    /// The number macOS knows a keyboard of this shape by when Apple did not make it.
    var keyboardType: Int {
        switch self {
        case .ansi: 40
        case .iso: 41
        case .jis: 42
        }
    }
}

/// The keyboard on the iPad's screen. macOS's own HID driver handles it like any keyboard, so
/// input methods, shortcuts, and key repeat are the Mac's.
final class CoreKeyboardDevice: HIDVirtualDeviceDelegate, @unchecked Sendable {
    private let device: HIDVirtualDevice

    init?(shape: KeyboardLayout.Shape) {
        // Report 1 is the boot keyboard's layout with one bit per key instead of six slots.
        // Report 2 is the globe key, on the consumer page as other makers' keyboards send it.
        let descriptor = Data([
            0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, 0x01,
            0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7,             // Modifiers
            0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
            0x19, 0x00, 0x29, 0x97, 0x95, 0x98, 0x81, 0x02, // Keys 0x00...0x97
            0xC0,
            0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x02,
            0x0A, 0x9D, 0x02,                               // AC Next Keyboard Layout Select
            0x95, 0x01, 0x81, 0x02, 0x75, 0x07, 0x81, 0x03,
            0xC0
        ])
        let properties = HIDVirtualDevice.Properties(
            descriptor: descriptor,
            vendorID: 0x5750,
            productID: 5,
            product: "WiredPad Keyboard",
            manufacturer: "WiredPad",
            // Without a country macOS opens its keyboard setup to ask for the shape.
            localizationCode: { switch shape {
                case .ansi: .unitedStates
                case .iso: .unitedKingdom
                case .jis: .japan
            } }(),
            // The country alone leaves the keyboard an ANSI one, with other symbols on some keys.
            extraProperties: ["alt_handler_id": NSNumber(value: shape.keyboardType)]
        )
        guard let device = HIDVirtualDevice(properties: properties) else { return nil }
        self.device = device
    }

    func activate() async {
        await device.activate(delegate: WeakHIDDelegate(self))
    }

    func send(_ usages: Set<Int>) async throws {
        var report = [UInt8](repeating: 0, count: 21)
        report[0] = 1
        for usage in usages {
            switch usage {
            case 0xE0...0xE7: report[1] |= 1 << UInt8(usage - 0xE0)
            case 0x04...0x97: report[2 + usage / 8] |= 1 << UInt8(usage % 8)
            default: break
            }
        }
        try await device.dispatchInputReport(data: Data(report), timestamp: SuspendingClock().now)
    }

    func sendGlobe(_ down: Bool) async throws {
        try await device.dispatchInputReport(data: Data([2, down ? 1 : 0]), timestamp: SuspendingClock().now)
    }

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType, id: HIDReportID?, data: Data) async throws {}

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedGetReportRequestOfType type: HIDReportType, id: HIDReportID?, maxSize: Int) async throws -> Data {
        Data()
    }
}

/// The trackpad on the iPad's screen. Report 4 is a plain mouse, which works even without the
/// WiredPad driver; the driver turns the others into the scroll and gesture events a trackpad
/// sends, which no standard report carries.
final class CoreTrackpadDevice: HIDVirtualDeviceDelegate, @unchecked Sendable {
    /// Counts per inch, the resolution macOS gives its own trackpads.
    static let resolution = 400.0

    /// IOHIDEvent's phase bits.
    enum Phase: UInt8 {
        case none = 0, began = 1, changed = 2, ended = 4
    }

    /// IOHIDEvent's momentum bits, for a scroll that coasts after the fingers left.
    enum Momentum: UInt8 {
        case none = 0, changed = 1, began = 2, ended = 4
    }

    private let device: HIDVirtualDevice

    init?() {
        let properties = HIDVirtualDevice.Properties(
            descriptor: WiredPadTrackpadReportDescriptor() as Data,
            vendorID: 0x5750,
            productID: 4,
            product: "WiredPad Trackpad",
            manufacturer: "WiredPad"
        )
        guard let device = HIDVirtualDevice(properties: properties) else { return nil }
        self.device = device
    }

    func activate() async {
        await device.activate(delegate: WeakHIDDelegate(self))
    }

    /// Counts moved and the buttons now down.
    func point(x: Int, y: Int, buttons: Int) async throws {
        try await send([4, UInt8(buttons & 7)] + bytes(Int16(clamping: x)) + bytes(Int16(clamping: y)))
    }

    /// Counts the fingers moved right and down. Scroll events count left and up, as a wheel
    /// does; macOS then applies its natural scrolling setting.
    func scroll(x: Double, y: Double, phase: Phase, momentum: Momentum) async throws {
        try await send([5, phase.rawValue, momentum.rawValue] + fixed(-x) + fixed(-y))
    }

    func magnify(_ amount: Double, phase: Phase) async throws {
        try await send([6, phase.rawValue] + fixed(amount))
    }

    /// macOS decides by the velocity at the end whether the swipe goes through or springs back.
    func swipe(vertical: Bool, progress: Double, velocity: Double = 0, phase: Phase) async throws {
        try await send([7, phase.rawValue, vertical ? 2 : 1] + fixed(progress) + fixed(velocity))
    }

    private func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    /// 16.16 fixed point, as HID events hold numbers.
    private func fixed(_ value: Double) -> [UInt8] {
        bytes(Int32(max(-32767, min(32767, value)) * 65536))
    }

    private func send(_ report: [UInt8]) async throws {
        try await device.dispatchInputReport(data: Data(report), timestamp: SuspendingClock().now)
    }

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType, id: HIDReportID?, data: Data) async throws {}

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedGetReportRequestOfType type: HIDReportType, id: HIDReportID?, maxSize: Int) async throws -> Data {
        Data()
    }
}
