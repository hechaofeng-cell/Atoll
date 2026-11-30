import Foundation
import IOKit
import IOKit.ps
import IOBluetooth

/// Used only on StatsManager's serial hardware queue. Never spawns a subprocess,
/// connects to an accessory, or writes to the SMC.
final class HardwareStatsCollector {
    private var sensorKeys: [String]?
    private var lastDiscovery = Date.distantPast
    private var lastBluetoothRead = Date.distantPast
    private var accessories: [AccessoryBatteryReading] = []
    private var bluetoothAvailable = false

    func collect(
        sensors: Bool,
        battery: Bool,
        bluetooth: Bool,
        summaryPowerOnly: Bool = false
    ) -> HardwareStatsSnapshot {
        var snapshot = HardwareStatsSnapshot()
        if sensors {
            snapshot.sensors = summaryPowerOnly ? readSummaryPowerSensor() : readSensors()
        }
        if battery { snapshot.battery = readBattery() }
        if bluetooth {
            // Accessory caches change slowly; do not poll them at the graph rate.
            if Date().timeIntervalSince(lastBluetoothRead) >= 20 {
                (accessories, bluetoothAvailable) = readAccessories()
                lastBluetoothRead = Date()
            }
            snapshot.accessories = accessories
            snapshot.bluetoothAvailable = bluetoothAvailable
        } else {
            accessories = []
            lastBluetoothRead = .distantPast
        }
        return snapshot
    }

    private func readSummaryPowerSensor() -> [HardwareSensorReading] {
        let key = "PSTR"
        guard let kind = HardwareSensorKind.kind(for: key),
              let value = SMC.shared.getValue(key, allowZero: true, logErrors: false, sensorOnly: true),
              kind.accepts(value) else { return [] }
        return [HardwareSensorReading(id: key, name: sensorName(key, kind: kind), kind: kind, value: value)]
    }

    private func readSensors() -> [HardwareSensorReading] {
        if sensorKeys == nil || (sensorKeys?.isEmpty == true && Date().timeIntervalSince(lastDiscovery) > 60) {
            sensorKeys = Array(Set(SMC.shared.getAllKeys().filter { HardwareSensorKind.kind(for: $0) != nil })).sorted()
            lastDiscovery = Date()
        }
        return (sensorKeys ?? []).compactMap { key in
            guard let kind = HardwareSensorKind.kind(for: key),
                  let value = SMC.shared.getValue(key, allowZero: true, logErrors: false, sensorOnly: kind != .fan),
                  kind.accepts(value) else { return nil }
            return HardwareSensorReading(id: key, name: sensorName(key, kind: kind), kind: kind, value: value)
        }
    }

    private func sensorName(_ key: String, kind: HardwareSensorKind) -> String {
        let names = ["TC0P": "CPU Proximity", "TC0D": "CPU Diode", "TC0H": "CPU Heatsink",
                     "TG0P": "GPU Proximity", "TG0D": "GPU Diode", "TB0T": "Battery",
                     "TB1T": "Battery", "TB2T": "Battery", "TA0P": "Ambient",
                     "Tm0P": "Memory", "PSTR": "System Total", "PCPC": "CPU Package",
                     "PCPG": "GPU", "PPBR": "Battery", "PDTR": "Power Adapter"]
        if let name = names[key] { return String(localized: String.LocalizationValue(name)) }
        if kind == .fan, let index = Int(String(key.dropFirst().prefix(1)), radix: 16) {
            return String(localized: "Fan") + " \(index + 1)"
        }
        // Unknown Apple Silicon zones retain their key; do not invent core names.
        return key
    }

    private func properties(_ service: io_registry_entry_t) -> [String: Any]? {
        var raw: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return raw?.takeRetainedValue() as? [String: Any]
    }

    private func readBattery() -> BatteryTelemetry? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              let source = sources.compactMap({ IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
                .first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        defer { if service != 0 { IOObjectRelease(service) } }
        let temperatures = ["TB1T", "TB2T"].compactMap { SMC.shared.getValue($0, logErrors: false) }.filter { $0.isFinite && $0 > 0 && $0 < 100 }
        let fallback = temperatures.isEmpty ? nil : temperatures.reduce(0, +) / Double(temperatures.count)
        return BatteryTelemetry(registry: service == 0 ? [:] : properties(service) ?? [:], source: source, temperatureFallback: fallback)
    }

    private func readAccessories() -> ([AccessoryBatteryReading], Bool) {
        guard IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON else { return ([], false) }
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let connected = paired.filter { $0.isConnected() }
        let preferences = UserDefaults(suiteName: "/Library/Preferences/com.apple.Bluetooth")
        let cache = preferences?.dictionary(forKey: "DeviceCache") ?? [:]
        var cachedLevels: [String: [String: Int]] = [:]
        for (address, raw) in cache {
            guard let payload = raw as? [String: Any] else { continue }
            let fields = ["BatteryPercent": "Battery", "BatteryPercentSingle": "Battery",
                          "BatteryPercentLeft": "Left", "BatteryPercentRight": "Right", "BatteryPercentCase": "Case"]
            var levels: [String: Int] = [:]
            for (key, label) in fields {
                if let value = AccessoryBatteryReading.percentage(payload[key]) { levels[label] = value }
            }
            cachedLevels[AccessoryBatteryReading.normalizedAddress(address)] = levels
        }
        var readings: [String: AccessoryBatteryReading] = [:]
        for device in connected {
            guard let address = device.addressString else { continue }
            let id = AccessoryBatteryReading.normalizedAddress(address)
            readings[id] = AccessoryBatteryReading(id: id, name: device.name ?? String(localized: "Bluetooth Device"),
                                                   levels: cachedLevels[id] ?? [:], source: "macOS")
        }
        // Magic Keyboard / Mouse / Trackpad expose live levels in the HID registry.
        for className in ["AppleDeviceManagementHIDEventService", "IOBluetoothHIDDriver"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }
                guard let payload = properties(service),
                      let address = payload["DeviceAddress"] as? String ?? payload["BluetoothDeviceAddress"] as? String,
                      let level = AccessoryBatteryReading.percentage(payload["BatteryPercent"]) else { continue }
                let id = AccessoryBatteryReading.normalizedAddress(address)
                // Never revive a disconnected paired device from a cached registry entry.
                guard var reading = readings[id] else { continue }
                reading.levels["Battery"] = level
                readings[id] = reading
            }
        }
        return (readings.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, true)
    }
}
