import Foundation

struct DiskHealthStats: Identifiable, Equatable {
    let id: String
    let name: String
    let isNVMe: Bool
    let failing: Bool?
    var temperature: Double?
    var lifePercentage: Double?
    var totalReadBytes: Double?
    var totalWrittenBytes: Double?
    var powerCycles: UInt64?
    var powerOnHours: UInt64?
    var unsafeShutdowns: UInt64?
    var mediaErrors: UInt64?
    var availableSpare: Int?

    init?(id: String, name: String, nvme: Bool, failing: Bool?, data: [UInt8]) {
        guard data.count == 512 else { return nil }
        self.id = id
        self.name = name
        self.isNVMe = nvme
        self.failing = failing
        if nvme {
            let kelvin = Int(data[1]) | Int(data[2]) << 8
            let celsius = Double(kelvin) - 273.15
            temperature = (0..<150).contains(celsius) ? celsius : nil
            lifePercentage = Double(max(0, 100 - Int(data[5])))
            availableSpare = data[3] <= 100 ? Int(data[3]) : nil
            totalReadBytes = Self.wideCounter(data, at: 32) * 512_000
            totalWrittenBytes = Self.wideCounter(data, at: 48) * 512_000
            powerCycles = Self.counter(data, at: 112)
            powerOnHours = Self.counter(data, at: 128)
            unsafeShutdowns = Self.counter(data, at: 144)
            mediaErrors = Self.counter(data, at: 160)
        } else {
            var attributes: [Int: (current: Int, raw: [UInt8])] = [:]
            for index in 0..<30 {
                let offset = 2 + index * 12
                guard data[offset] != 0 else { continue }
                attributes[Int(data[offset])] = (Int(data[offset + 3]), Array(data[(offset + 5)..<(offset + 11)]))
            }
            if let raw = attributes[194]?.raw.first ?? attributes[190]?.raw.first, raw > 0 && raw < 150 {
                temperature = Double(raw)
            }
            // ATA wear values are vendor-specific; do not claim a generic health percentage.
            if let raw = attributes[12]?.raw { powerCycles = Self.littleEndian(raw) }
            if let raw = attributes[9]?.raw { powerOnHours = Self.littleEndian(raw) }
            if let raw = attributes[174]?.raw { unsafeShutdowns = Self.littleEndian(raw) }
        }
    }
    private static func littleEndian(_ bytes: [UInt8]) -> UInt64 {
        bytes.prefix(8).enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * $1.offset) }
    }
    private static func counter(_ bytes: [UInt8], at offset: Int) -> UInt64? {
        guard bytes[(offset + 8)..<(offset + 16)].allSatisfy({ $0 == 0 }) else { return nil }
        return littleEndian(Array(bytes[offset..<(offset + 8)]))
    }
    private static func wideCounter(_ bytes: [UInt8], at offset: Int) -> Double {
        bytes[offset..<(offset + 16)].reversed().reduce(0.0) { $0 * 256 + Double($1) }
    }
}
