import Foundation

@main
struct HardwareStatsRegression {
    static func main() {
        let source: [String: Any] = ["Current Capacity": 80, "Max Capacity": 100,
                                    "Is Charging": false, "Power Source State": "Battery Power", "Time to Empty": 123]
        let registry: [String: Any] = ["AppleRawMaxCapacity": 4500, "DesignCapacity": 5000,
                                      "MaxCapacity": 100, "CycleCount": 34, "Voltage": 12000,
                                      "Amperage": NSNumber(value: UInt64.max - 1999), "Temperature": 3050]
        let battery = BatteryTelemetry(registry: registry, source: source)
        precondition(battery.percentage == 80 && battery.healthPercentage == 90)
        precondition(battery.voltage == 12 && battery.amperage == -2 && battery.power == -24)
        precondition(battery.temperature == 30.5 && battery.cycleCount == 34 && battery.timeRemainingMinutes == 123)
        let signed32 = BatteryTelemetry(registry: ["Amperage": NSNumber(value: UInt32.max - 1999)], source: source)
        precondition(signed32.amperage == -2)
        let missing = BatteryTelemetry(registry: ["MaxCapacity": 100, "DesignCapacity": 5000], source: [:])
        precondition(missing.percentage == nil && missing.healthPercentage == nil && missing.power == nil)
        let fallback = BatteryTelemetry(registry: ["BatteryData": ["NominalChargeCapacity": 4000, "DesignCapacity": 5000]], source: source)
        precondition(fallback.healthPercentage == 80)
        let invalid = BatteryTelemetry(registry: ["Temperature": 65535, "CycleCount": -1], source: ["Time to Empty": 65535])
        precondition(invalid.temperature == nil && invalid.cycleCount == nil && invalid.timeRemainingMinutes == nil)
        precondition(AccessoryBatteryReading.percentage(0) == 0)
        precondition(AccessoryBatteryReading.percentage(1) == 1)
        precondition(AccessoryBatteryReading.percentage("82%") == 82)
        precondition(AccessoryBatteryReading.percentage(-1) == nil)
        precondition(AccessoryBatteryReading.percentage(255) == nil)
        precondition(AccessoryBatteryReading.normalizedAddress("AA-BB-CC-DD-EE-FF") == "aabbccddeeff")
        precondition(HardwareSensorKind.kind(for: "F0Ac") == .fan)
        precondition(HardwareSensorKind.kind(for: "F0Mx") == nil)
        precondition(HardwareSensorKind.fan.accepts(0))
        precondition(!HardwareSensorKind.temperature.accepts(.nan))
        precondition(!HardwareSensorKind.temperature.accepts(-1))
        precondition(!HardwareSensorKind.power.accepts(.infinity))
        precondition(SMCNumericDecoder.decode(type: "sp78", bytes: [0x19, 0x80]) == 25.5)
        precondition(SMCNumericDecoder.decode(type: "sp78", bytes: [0xff, 0x00]) == -1)
        precondition(SMCNumericDecoder.decode(type: "fpe2", bytes: [0x1f, 0x40]) == 2000)
        precondition(SMCNumericDecoder.decode(type: "fp2e", bytes: [0x40, 0x00]) == 1)
        precondition(SMCNumericDecoder.decode(type: "flt ", bytes: [0, 0, 0x80, 0x3f]) == 1)
        precondition(SMCNumericDecoder.decode(type: "flt ", bytes: [0, 0, 0x80, 0x7f]) == nil)
        precondition(SMCNumericDecoder.decode(type: "sp78", bytes: [0]) == nil)
        precondition(SMCNumericDecoder.decode(type: "ch8*", bytes: [0, 0]) == nil)
        print("Hardware telemetry and SMC format regressions passed")

        // Read real hardware without exposing addresses, names, or serial numbers.
        let collector = HardwareStatsCollector()
        let snapshot = collector.collect(sensors: true, battery: true, bluetooth: false)
        precondition(snapshot.sensors.allSatisfy { $0.kind.accepts($0.value) })
        precondition(Set(snapshot.sensors.map(\.id)).count == snapshot.sensors.count)
        if let percentage = snapshot.battery?.percentage { precondition((0...100).contains(percentage)) }
        let disabled = collector.collect(sensors: false, battery: false, bluetooth: false)
        precondition(disabled.sensors.isEmpty && disabled.battery == nil && disabled.accessories.isEmpty)
        print("Hardware smoke passed: \(snapshot.sensors.count) sensors; internal battery \(snapshot.battery != nil ? "available" : "absent")")
    }
}
