import Foundation
import IOKit

/// A HID device that exists only in software. WiredPad's driver makes it, on every macOS the same, and
/// a connection to the driver is one device: it goes when the connection does.
final class VirtualHIDDevice: @unchecked Sendable {
    struct Properties {
        let descriptor: Data
        let vendorID: UInt32
        let productID: UInt32
        let product: String
        var serialNumber: String?
        /// For a keyboard, whose shape macOS goes by the country for.
        var shape: KeyboardLayout.Shape?
        var extra: [String: AnyObject] = [:]

        static let manufacturer = "WiredPad"

        /// By the names IOKit knows them by.
        fileprivate var byName: [String: Any] {
            var values: [String: Any] = extra
            values[kIOHIDReportDescriptorKey] = descriptor
            values[kIOHIDVendorIDKey] = vendorID
            values[kIOHIDProductIDKey] = productID
            values[kIOHIDProductKey] = product
            values[kIOHIDManufacturerKey] = Self.manufacturer
            values[kIOHIDSerialNumberKey] = serialNumber
            // The HID standard's numbers for these countries.
            values[kIOHIDCountryCodeKey] = shape.map { shape in
                switch shape {
                case .ansi: 33
                case .iso: 32
                case .jis: 15
                }
            }
            return values
        }
    }

    /// Answers macOS's questions about a device's feature reports.
    struct Features {
        /// The report with this ID, led by the ID.
        var get: (UInt8?, _ maxSize: Int) -> Data = { _, _ in Data() }
        var set: (UInt8?, Data) -> Void = { _, _ in }
    }

    private let connection: io_connect_t
    private let news: IONotificationPortRef
    private let listener: Listener
    private let queue = DispatchQueue(label: "WiredPad.driver")
    private let description: Data

    /// Nil without the driver.
    init?(_ properties: Properties, features: Features = Features()) {
        guard let service = Self.driver() else { return nil }
        defer { IOObjectRelease(service) }
        guard let description = Self.serialize(properties.byName),
              let news = IONotificationPortCreate(Self.mainPort) else { return nil }
        var connection: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == kIOReturnSuccess else {
            linkLog.error("driver refuses a connection: \(String(UInt32(bitPattern: result), radix: 16), privacy: .public)")
            IONotificationPortDestroy(news)
            return nil
        }
        self.connection = connection
        self.news = news
        self.description = description
        listener = Listener(connection, features)
        IONotificationPortSetDispatchQueue(news, queue)
    }

    private static func serialize(_ properties: [String: Any]) -> Data? {
        if #available(macOS 12, *) {
            return IOCFSerialize(properties as CFDictionary, CFOptionFlags(kIOCFSerializeToBinary)) as Data?
        }
        return IndexedProperties(properties).data
    }

    deinit {
        // After whatever the listener may be hearing just now.
        queue.async { [connection, news, listener] in
            IOServiceClose(connection)
            IONotificationPortDestroy(news)
            withExtendedLifetime(listener) {}
        }
    }

    func activate() async {
        var callback = [io_user_reference_t](repeating: 0, count: Int(kIOAsyncCalloutCount))
        callback[Int(kIOAsyncCalloutFuncIndex)] = UInt64(UInt(bitPattern: unsafeBitCast(Listener.heard, to: Int.self)))
        callback[Int(kIOAsyncCalloutRefconIndex)] = UInt64(UInt(bitPattern: Unmanaged.passUnretained(listener).toOpaque()))
        let listening = IOConnectCallAsyncScalarMethod(connection, UInt32(WiredPadDriverListen),
                                                       IONotificationPortGetMachPort(news), &callback,
                                                       UInt32(kIOAsyncCalloutCount), nil, 0, nil, nil)
        let made = description.withUnsafeBytes {
            IOConnectCallStructMethod(connection, UInt32(WiredPadDriverMake), $0.baseAddress, $0.count, nil, nil)
        }
        guard listening != kIOReturnSuccess || made != kIOReturnSuccess else { return }
        linkLog.error("""
        driver made no device: \(String(UInt32(bitPattern: listening), radix: 16), privacy: .public) \
        \(String(UInt32(bitPattern: made), radix: 16), privacy: .public)
        """)
    }

    func send(_ report: Data) async throws {
        var time = mach_absolute_time()
        let result = report.withUnsafeBytes {
            IOConnectCallMethod(connection, UInt32(WiredPadDriverSend), &time, 1, $0.baseAddress, $0.count,
                                nil, nil, nil, nil)
        }
        guard result == kIOReturnSuccess else { throw NSError(domain: NSMachErrorDomain, code: Int(result)) }
    }

    /// Hears what macOS asks of the device and writes to it.
    private final class Listener: @unchecked Sendable {
        private let connection: io_connect_t
        private let features: Features

        init(_ connection: io_connect_t, _ features: Features) {
            self.connection = connection
            self.features = features
        }

        static let heard: @convention(c) (UnsafeMutableRawPointer?, IOReturn, UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
                                          UInt32) -> Void = { listener, result, numbers, count in
            guard let listener, let numbers, result == kIOReturnSuccess, count > 4 else { return }
            let news = (0..<Int(count)).map { UInt64(UInt(bitPattern: numbers[$0])) }
            Unmanaged<Listener>.fromOpaque(listener).takeUnretainedValue().hear(news)
        }

        private func hear(_ news: [UInt64]) {
            let id = UInt8(truncatingIfNeeded: news[1])
            switch Int(news[0]) {
            case WiredPadDriverAsks:
                var question = news[2]
                let answer = features.get(id, Int(news[3]))
                answer.withUnsafeBytes {
                    _ = IOConnectCallMethod(connection, UInt32(WiredPadDriverAnswer), &question, 1,
                                            $0.baseAddress, $0.count, nil, nil, nil, nil)
                }
            case WiredPadDriverTells:
                features.set(id, news.dropFirst(4).withUnsafeBytes { Data($0.prefix(Int(news[2]))) })
            default:
                break
            }
        }
    }

    // MARK: The driver

    /// IOKit's own main port, whose name changed with macOS 12.
    private static let mainPort = mach_port_t(MACH_PORT_NULL)

    /// The service of this app's own driver that makes devices. A development build has another driver
    /// than a release, and both may be on.
    private static func driver() -> io_service_t? {
        let service = IOServiceGetMatchingService(mainPort, matching)
        return service == 0 ? nil : service
    }

    private static var matching: CFDictionary {
        let matching = IOServiceNameMatching("WiredPadDevices") as NSMutableDictionary
        matching[kIOPropertyMatchKey] = ["IOUserServerName": DriverExtensionController.identifier]
        return matching
    }

    /// The version of the driver at work, or nil without one that makes devices. The one of WiredPad 0.2
    /// and before does not.
    static var driverVersion: String? {
        guard let service = driver() else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, WiredPadDriverVersionKey as CFString, nil, 0)?
            .takeRetainedValue() as? String
    }

    /// Tells one driver at work from the one before it, also of the same version. Nil without a driver.
    static var driverID: UInt64? {
        guard let service = driver() else { return nil }
        defer { IOObjectRelease(service) }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(service, &id) == kIOReturnSuccess ? id : nil
    }

    /// Calls back on the main queue whenever a driver comes to work, as when the user allows it.
    final class DriverWatch {
        private let arrived: () -> Void
        private let news: IONotificationPortRef
        private var arrivals: io_iterator_t = 0

        init?(_ arrived: @escaping () -> Void) {
            guard let news = IONotificationPortCreate(mainPort) else { return nil }
            self.arrived = arrived
            self.news = news
            IONotificationPortSetDispatchQueue(news, .main)
            IOServiceAddMatchingNotification(news, kIOFirstMatchNotification, matching, { watch, arrivals in
                guard let watch, DriverWatch.takeAll(arrivals) else { return }
                Unmanaged<DriverWatch>.fromOpaque(watch).takeUnretainedValue().arrived()
            }, Unmanaged.passUnretained(self).toOpaque(), &arrivals)
            // The next ones are told only once these are taken.
            _ = Self.takeAll(arrivals)
        }

        deinit {
            IOObjectRelease(arrivals)
            IONotificationPortDestroy(news)
        }

        private static func takeAll(_ services: io_iterator_t) -> Bool {
            var any = false
            while case let service = IOIteratorNext(services), service != 0 {
                IOObjectRelease(service)
                any = true
            }
            return any
        }
    }

    /// Waits until this version of the driver is at work. The one before has no hardware that could be
    /// unplugged, so it is asked to end; macOS starts the new one after that. No device may be left.
    static func handOver(to version: String) async {
        if let before = driverVersion, before != version { endDriver() }
        for _ in 0..<50 where driverVersion != version { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    private static func endDriver() {
        guard let service = driver() else { return }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return }
        IOConnectCallScalarMethod(connection, UInt32(WiredPadDriverLeave), nil, 0, nil, nil)
        IOServiceClose(connection)
    }
}

/// Properties in the one form a driver takes on macOS 10.15 and 11. `IOCFSerialize` writes the same but for the
/// size of the whole, which newer drivers can do without.
struct IndexedProperties {
    private(set) var data = Data()

    /// For numbers, strings and data, which are all that a device's properties are made of.
    init(_ properties: [String: Any]) {
        let last: UInt32 = 0x8000_0000
        add(0xD4)
        add(0x0100_0000 | last | UInt32(properties.count))
        add(0)
        for (index, (name, value)) in properties.enumerated() {
            let end = index == properties.count - 1 ? last : 0
            add(0x0800_0000, Data(name.utf8) + [0])
            switch value {
            case let data as Data: add(0x0A00_0000 | end, data)
            case let text as String: add(0x0900_0000 | end, Data(text.utf8))
            case let number as NSNumber:
                add(0x0400_0000 | end | 64)
                withUnsafeBytes(of: number.uint64Value.littleEndian) { data.append(contentsOf: $0) }
            default: preconditionFailure("\(name) is of a kind that no device has had")
            }
        }
        // How many words the whole takes from its beginning, which is after the first one.
        let words = UInt32(data.count / 4 - 1)
        withUnsafeBytes(of: words.littleEndian) { data.replaceSubrange(8..<12, with: $0) }
    }

    private mutating func add(_ word: UInt32) {
        withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
    }

    private mutating func add(_ kind: UInt32, _ bytes: Data) {
        add(kind | UInt32(bytes.count))
        data.append(bytes)
        data.append(Data(count: -bytes.count & 3))
    }
}
