import SwiftUI
import Defaults

struct DiskHealthStatsView: View {
    let readings: [DiskHealthStats]
    @Default(.cpuTemperatureUnit) private var unit
    var body: some View {
        StatsCard(title: String(localized: "Disk Health (SMART)")) {
            VStack(spacing: 12) {
                if readings.isEmpty {
                    Text("SMART data is unavailable or still loading. Some external drives do not expose health data to macOS.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(readings) { disk in
                    VStack(spacing: 8) {
                        Text(disk.name).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                        row(String(localized: "Status"), disk.failing.map { $0 ? String(localized: "Warning") : String(localized: "Verified") } ?? "—")
                        row(String(localized: "Temperature"), disk.temperature.map {
                            String(format: "%.1f%@", unit == .celsius ? $0 : $0 * 9 / 5 + 32, unit.symbol)
                        } ?? "—")
                        if disk.isNVMe {
                            row(String(localized: "Remaining Life"), disk.lifePercentage.map { String(format: "%.0f%%", $0) } ?? "—")
                            row(String(localized: "Available Spare"), disk.availableSpare.map { "\($0)%" } ?? "—")
                            row(String(localized: "Lifetime Read"), bytes(disk.totalReadBytes))
                            row(String(localized: "Lifetime Written"), bytes(disk.totalWrittenBytes))
                            row(String(localized: "Media Errors"), disk.mediaErrors.map(String.init) ?? "—")
                        }
                        row(String(localized: "Power Cycles"), disk.powerCycles.map(String.init) ?? "—")
                        row(String(localized: "Power On Hours"), disk.powerOnHours.map { "\($0) h" } ?? "—")
                        row(String(localized: "Unsafe Shutdowns"), disk.unsafeShutdowns.map(String.init) ?? "—")
                    }
                }
                Text("Drive health refreshes once per minute while disk monitoring is active. ATA wear values are vendor-specific and may be unavailable.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func row(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).monospacedDigit() }.font(.caption)
    }
    private func bytes(_ value: Double?) -> String {
        guard let value else { return "—" }
        guard value < Double(Int64.max) else { return String(format: "%.2e B", value) }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .decimal)
    }
}
