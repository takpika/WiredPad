import Foundation
import os

private let batteryLog = Logger(subsystem: "WiredPad", category: "battery")

/// The connected iPad, or an accessory paired with it, as an accessory power source, so macOS
/// lists its battery with the Mac's other devices, as in the Batteries widget. The source goes
/// away when this is released.
final class BatteryPowerSource {
    private let source: IOPSPowerSourceID
    private let identifier: String
    private let category: String
    private let transport: String
    private let vendorID: Int?
    private let productID: Int?
    private var name: String
    private var last: BatteryState?

    /// The defaults describe the iPad itself: macOS has no category for it, and over USB it
    /// draws a cable. A category such as "Pencil" gets that accessory's own icon.
    init?(identifier: String, name: String, category: String = "Tablet", transport: String = "USB",
          vendorID: Int? = nil, productID: Int? = nil) {
        var created: IOPSPowerSourceID?
        let result = IOPSCreatePowerSource(&created)
        guard result == kIOReturnSuccess, let created else {
            batteryLog.error("IOPSCreatePowerSource failed: \(result, privacy: .public)")
            return nil
        }
        source = created
        self.identifier = identifier
        self.category = category
        self.transport = transport
        self.vendorID = vendorID
        self.productID = productID
        self.name = name
    }

    deinit {
        IOPSReleasePowerSource(source)
    }

    func update(_ state: BatteryState, name newName: String) {
        guard state != last || newName != name else { return }
        last = state
        name = newName
        let plugged = state.charging || state.full
        // These keys and values are the ones macOS shows in its battery list.
        var details: [String: Any] = [
            "Type": "Accessory Source",
            "Transport Type": transport,
            "Accessory Category": category,
            "Accessory Identifier": identifier,
            "Name": name,
            "Current Capacity": Int((state.level * 100).rounded()),
            "Max Capacity": 100,
            "Is Present": true,
            // macOS draws the charging bolt only while this is set, so a full iPad on
            // power keeps it, as AirPods in their case do.
            "Is Charging": plugged,
            "Is Charged": state.full,
            "Power Source State": plugged ? "AC Power" : "Battery Power",
            "Low Warn Level": 20,
        ]
        if let vendorID {
            // Without a known vendor macOS draws a generic Bluetooth icon even for Apple Pencil.
            details["Vendor ID"] = vendorID
            details["Vendor ID Source"] = 1
        }
        if let productID { details["Product ID"] = productID }
        let result = IOPSSetPowerSourceDetails(source, details as CFDictionary)
        if result != kIOReturnSuccess {
            batteryLog.error("IOPSSetPowerSourceDetails failed: \(result, privacy: .public)")
        }
    }
}
