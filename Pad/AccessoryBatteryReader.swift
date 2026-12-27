#if !APP_STORE
import Foundation
import notify

/// Reads the batteries of accessories paired with this device, such as Apple Pencil, from the
/// system's power source list. iOS keeps those functions out of its SDK, so they are looked up
/// at run time; without them the list stays empty. App Review refuses them, so the App Store build
/// (APP_STORE, set by appstore/build.sh) leaves this file out.
final class AccessoryBatteryReader {
    /// Categories the Mac can't see on its own. AirPods and keyboards pair with the Mac too.
    private static let forwarded: Set<String> = ["Pencil"]

    private typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private typealias CopyList = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias GetDescription = @convention(c) (CFTypeRef, CFTypeRef) -> Unmanaged<CFDictionary>?

    private static let functions: (CopyByType, CopyList, GetDescription)? = {
        guard let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let byType = dlsym(iokit, "IOPSCopyPowerSourcesByType"),
              let list = dlsym(iokit, "IOPSCopyPowerSourcesList"),
              let description = dlsym(iokit, "IOPSGetPowerSourceDescription") else { return nil }
        return (unsafeBitCast(byType, to: CopyByType.self), unsafeBitCast(list, to: CopyList.self),
                unsafeBitCast(description, to: GetDescription.self))
    }()

    /// kIOPSSourceForAccessories.
    private static let accessorySources: Int32 = 4

    private let onChange: ([AccessoryBattery]) -> Void
    private var tokens: [Int32] = []
    private var timer: Timer?

    /// Calls `onChange` on the main queue now and whenever an accessory's battery changes.
    init(onChange: @escaping ([AccessoryBattery]) -> Void) {
        self.onChange = onChange
        for name in ["com.apple.system.accpowersources.source", "com.apple.system.accpowersources.attach",
                     "com.apple.system.accpowersources.timeremaining"] {
            var token: Int32 = 0
            if notify_register_dispatch(name, &token, .main, { [weak self] _ in self?.report() }) == NOTIFY_STATUS_OK {
                tokens.append(token)
            }
        }
        // In case a change goes by without a notification.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.report() }
        report()
    }

    deinit {
        tokens.forEach { notify_cancel($0) }
        timer?.invalidate()
    }

    private func report() {
        onChange(Self.read())
    }

    static func read() -> [AccessoryBattery] {
        guard let (copyByType, copyList, getDescription) = functions,
              let blob = copyByType(accessorySources)?.takeRetainedValue(),
              let sources = copyList(blob)?.takeRetainedValue() as? [AnyObject] else { return [] }
        return sources.compactMap { source in
            guard let details = getDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let category = details["Accessory Category"] as? String, forwarded.contains(category),
                  details["Is Present"] as? Bool != false,
                  let current = details["Current Capacity"] as? Int,
                  let maximum = details["Max Capacity"] as? Int, maximum > 0 else { return nil }
            let name = details["Name"] as? String ?? category
            let id = details["Accessory Identifier"] as? String
                ?? (details["Power Source ID"] as? Int).map(String.init) ?? name
            let level = min(max(Double(current) / Double(maximum), 0), 1)
            let state = BatteryState(level: level, charging: details["Is Charging"] as? Bool ?? false,
                                     full: details["Is Charged"] as? Bool ?? false)
            return AccessoryBattery(id: id, name: name, category: category,
                                    vendorID: details["Vendor ID"] as? Int, productID: details["Product ID"] as? Int,
                                    state: state)
        }
        .sorted { $0.id < $1.id }
    }
}
#endif
