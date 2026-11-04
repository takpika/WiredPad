import Foundation
import os

private let batteryLog = Logger(subsystem: "WiredPad", category: "battery")

/// The connected iPad as an accessory power source, so macOS lists its battery with the
/// Mac's other devices, as in the Batteries widget. The source goes away when this is released.
final class BatteryPowerSource {
    private let source: IOPSPowerSourceID
    private let identifier: String
    private var name: String
    private var last: BatteryState?

    init?(identifier: String, name: String) {
        var created: IOPSPowerSourceID?
        let result = IOPSCreatePowerSource(&created)
        guard result == kIOReturnSuccess, let created else {
            batteryLog.error("IOPSCreatePowerSource failed: \(result, privacy: .public)")
            return nil
        }
        source = created
        self.identifier = identifier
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
        let details: [String: Any] = [
            "Type": "Accessory Source",
            "Transport Type": "USB",
            "Accessory Category": "Tablet",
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
        let result = IOPSSetPowerSourceDetails(source, details as CFDictionary)
        if result != kIOReturnSuccess {
            batteryLog.error("IOPSSetPowerSourceDetails failed: \(result, privacy: .public)")
        }
    }
}
