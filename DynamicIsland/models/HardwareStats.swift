import Foundation

/// Values remain optional when the machine does not expose a measurement.
struct BatteryTelemetry: Equatable {
    let percentage: Double?
    let isCharging: Bool
    let isPluggedIn: Bool
    let healthPercentage: Double?
    let cycleCount: Int?
    let temperature: Double?
    let voltage: Double?
    let amperage: Double?
    let power: Double?
    let adapterWatts: Double?
    let timeRemainingMinutes: Int?
    let fullCapacity: Double?
    let designCapacity: Double?

    init(registry: [String: Any], source: [String: Any], temperatureFallback: Double? = nil) {
        let data = registry["BatteryData"] as? [String: Any] ?? [:]
        func number(_ key: String) -> Double? {
            let value = (registry[key] as? NSNumber ?? data[key] as? NSNumber)?.doubleValue
            return value.flatMap { $0.isFinite ? $0 : nil }
        }
        func positive(_ values: Double?...) -> Double? {
            values.compactMap { $0 }.first { $0 > 0 && $0.isFinite }
        }
        let current = (source["Current Capacity"] as? NSNumber)?.doubleValue
        let maximum = (source["Max Capacity"] as? NSNumber)?.doubleValue
        if let current, let maximum, maximum > 0, current >= 0 {
            percentage = min(100, current / maximum * 100)
        } else {
            percentage = nil
        }
        isCharging = registry["IsCharging"] as? Bool ?? source["Is Charging"] as? Bool ?? false
        isPluggedIn = registry["ExternalConnected"] as? Bool ?? (source["Power Source State"] as? String == "AC Power")
        // Apple Silicon's MaxCapacity is a percentage; never compare it to mAh.
        fullCapacity = positive(number("AppleRawMaxCapacity"), number("NominalChargeCapacity"), number("FullChargeCapacity"),
                                number("MaxCapacity").flatMap { $0 > 100 ? $0 : nil })
        designCapacity = positive(number("DesignCapacity"))
        if let fullCapacity, let designCapacity {
            healthPercentage = min(100, fullCapacity / designCapacity * 100)
        } else {
            healthPercentage = nil
        }
        cycleCount = number("CycleCount").flatMap { $0 >= 0 && $0 < 100_000 ? Int($0) : nil }
        temperature = number("Temperature").map { $0 / 100 }.flatMap { (0..<100).contains($0) ? $0 : nil }
            ?? temperatureFallback.flatMap { $0.isFinite && (0..<100).contains($0) ? $0 : nil }
        voltage = positive(number("Voltage")).map { $0 / 1000 }
        // Some drivers return a negative current as an unsigned two's-complement number.
        if let raw = registry["Amperage"] as? NSNumber {
            let signed = raw.int64Value
            let milliamps = signed > Int64(Int32.max) && signed <= Int64(UInt32.max)
                ? Int64(Int32(bitPattern: UInt32(signed))) : signed
            amperage = abs(Double(milliamps)) < 100_000 ? Double(milliamps) / 1000 : nil
        } else {
            amperage = nil
        }
        if let voltage, let amperage { power = voltage * amperage } else { power = nil }
        let adapter = registry["AdapterDetails"] as? [String: Any]
        adapterWatts = ((adapter?["Watts"] as? NSNumber)?.doubleValue).flatMap { $0 > 0 ? $0 : nil }
        let timeKey = isCharging ? "Time to Full Charge" : "Time to Empty"
        let minutes = (source[timeKey] as? NSNumber)?.intValue
        timeRemainingMinutes = minutes.flatMap { $0 > 0 && $0 < 65535 ? $0 : nil }
    }
}

enum HardwareSensorKind: String, CaseIterable, Identifiable {
    case temperature, fan, voltage, current, power
    var id: String { rawValue }
    var title: String {
        switch self {
        case .temperature: return String(localized: "Temperature")
        case .fan: return String(localized: "Fan Speed")
        case .voltage: return String(localized: "Voltage")
        case .current: return String(localized: "Electrical Current")
        case .power: return String(localized: "Power")
        }
    }
    var unit: String {
        switch self {
        case .temperature: return "°C"
        case .fan: return "RPM"
        case .voltage: return "V"
        case .current: return "A"
        case .power: return "W"
        }
    }
    static func kind(for key: String) -> Self? {
        guard key.utf8.count == 4 else { return nil }
        if key.first == "F", key.hasSuffix("Ac") { return .fan }
        switch key.first {
        case "T": return .temperature
        case "V": return .voltage
        case "I": return .current
        case "P": return .power
        default: return nil
        }
    }
    func accepts(_ value: Double) -> Bool {
        guard value.isFinite else { return false }
        switch self {
        case .temperature: return value > 0 && value < 150
        case .fan: return (0...30_000).contains(value)
        case .voltage: return (0...100).contains(value)
        case .current: return (-500...500).contains(value)
        case .power: return (-2000...2000).contains(value)
        }
    }
}

struct HardwareSensorReading: Identifiable, Equatable {
    let id: String // SMC key, stable across refreshes
    let name: String
    let kind: HardwareSensorKind
    let value: Double
}

struct AccessoryBatteryReading: Identifiable, Equatable {
    let id: String // Normalized Bluetooth address
    let name: String
    var levels: [String: Int]
    let source: String

    static func normalizedAddress(_ address: String) -> String {
        address.lowercased().filter { $0.isHexDigit }
    }
    static func percentage(_ raw: Any?) -> Int? {
        let value: Double?
        if let number = raw as? NSNumber { value = number.doubleValue }
        else if let string = raw as? String { value = Double(string.replacingOccurrences(of: "%", with: "")) }
        else { value = nil }
        // These registry / preference keys use 0...100, including 1% and 0%.
        return value.flatMap { $0.isFinite && (0...100).contains($0) ? Int($0.rounded()) : nil }
    }
}

struct HardwareStatsSnapshot {
    var sensors: [HardwareSensorReading] = []
    var battery: BatteryTelemetry?
    var accessories: [AccessoryBatteryReading] = []
    var bluetoothAvailable = false
}
