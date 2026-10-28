import SwiftUI
import Defaults

enum SystemStatsModule: String, CaseIterable, Identifiable {
    case sensors, battery, bluetooth, clock
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sensors: return String(localized: "Sensors & Fans")
        case .battery: return String(localized: "Battery")
        case .bluetooth: return String(localized: "Bluetooth")
        case .clock: return String(localized: "World Clocks")
        }
    }
    var icon: String {
        switch self {
        case .sensors: return "thermometer.medium"
        case .battery: return "battery.100percent"
        case .bluetooth: return "headphones"
        case .clock: return "clock"
        }
    }
    var color: Color {
        switch self {
        case .sensors: return .red
        case .battery: return .mint
        case .bluetooth: return .indigo
        case .clock: return .yellow
        }
    }
}

struct ModuleGraphData: GraphData {
    let module: SystemStatsModule
    var title: String { module.title }
    var color: Color { module.color }
    var icon: String { module.icon }
    let type: GraphType = .single
    let rankingType: ProcessRankingType? = nil
}

struct ModuleStatsCard: View {
    let module: SystemStatsModule
    @ObservedObject private var manager = StatsManager.shared
    @Default(.cpuTemperatureUnit) private var unit
    @Default(.statsTimeZones) private var zones
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 3) {
            Label(module.title, systemImage: module.icon)
                .font(.caption).foregroundStyle(module.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.8)
            if module == .clock {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 3) {
                        Text(clockTime(context.date, zone: zones.first ?? TimeZone.current.identifier))
                            .font(.caption.bold()).frame(height: 18)
                        Text(zones.first ?? TimeZone.current.identifier)
                            .font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                            .frame(height: 36)
                    }
                }
            } else {
                Text(summary).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).frame(height: 26)
                Group {
                    switch module {
                    case .sensors:
                        MiniGraph(data: manager.temperatureHistory, color: module.color)
                    case .battery:
                        MiniGraph(data: manager.batteryHistory, color: module.color)
                    case .bluetooth:
                        HStack(alignment: .bottom, spacing: 4) {
                            ForEach(manager.hardware.accessories.prefix(8)) { device in
                                let level = device.levels.values.min()
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(module.color.opacity(level == nil ? 0.2 : 0.8))
                                    .frame(height: max(3, 36 * CGFloat(level ?? 0) / 100))
                                    .help(device.name)
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    case .clock: EmptyView()
                    }
                }.frame(height: 36)
            }
            Text("Click for details").font(.caption2)
                .opacity(hovered ? 0.75 : 0)
        }
        .foregroundStyle(.white)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(hovered ? 0.45 : 0.18)))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityLabel(module.title + ": " + summary)
    }

    private var summary: String {
        switch module {
        case .sensors:
            return formattedTemperature(manager.cpuTemperature.celsius, unit: unit)
        case .battery:
            return manager.hardware.battery?.percentage.map { String(format: "%.0f%%", $0) } ?? "—"
        case .bluetooth:
            return String(localized: "\(manager.hardware.accessories.count) devices")
        case .clock: return ""
        }
    }
}

struct SystemStatsModulePopover: View {
    let module: SystemStatsModule
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            StatsPanelHeader(title: module.title, icon: module.icon, color: module.color) { dismiss() }
            Divider()
            Group {
                switch module {
                case .sensors: SensorsStatsDetailView()
                case .battery: BatteryStatsDetailView()
                case .bluetooth: BluetoothStatsDetailView()
                case .clock: WorldClockStatsDetailView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: StatsPanelLayout.width, height: StatsPanelLayout.height)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

private func formattedTemperature(_ value: Double?, unit: LockScreenWeatherTemperatureUnit) -> String {
    guard let value else { return "—" }
    return String(format: "%.1f%@", unit == .celsius ? value : value * 9 / 5 + 32, unit.symbol)
}

private struct SensorsStatsDetailView: View {
    @ObservedObject private var manager = StatsManager.shared
    @Default(.cpuTemperatureUnit) private var unit
    @State private var search = ""
    var body: some View {
        VStack(spacing: 0) {
            TextField("Filter sensors", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 16).padding(.top, 12)
            ScrollView {
                LazyVStack(spacing: 14) {
                    StatsHistoryCard(values: manager.temperatureHistory, color: .red, ceiling: 110)
                    ForEach(HardwareSensorKind.allCases) { kind in
                        let readings = manager.hardware.sensors.filter {
                            $0.kind == kind && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search))
                        }
                        if !readings.isEmpty {
                            StatsCard(title: kind.title) {
                                VStack(spacing: 8) {
                                    ForEach(readings) { reading in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(reading.name).font(.caption)
                                                if reading.name != reading.id {
                                                    Text(reading.id).font(.caption2).foregroundStyle(.secondary)
                                                }
                                            }
                                            Spacer()
                                            Text(kind == .temperature ? formattedTemperature(reading.value, unit: unit)
                                                 : String(format: kind == .fan ? "%.0f %@" : "%.2f %@", reading.value, kind.unit))
                                                .font(.caption.monospacedDigit())
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if manager.hardware.sensors.isEmpty {
                        Text("Sensor readings are unavailable on this Mac.").foregroundStyle(.secondary)
                    }
                    Text("Available sensors depend on your Mac. Unnamed thermal zones use their sensor key. Fan speeds are read only.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(16)
            }
        }
    }
}

private struct BatteryStatsDetailView: View {
    @ObservedObject private var manager = StatsManager.shared
    @Default(.cpuTemperatureUnit) private var unit
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let battery = manager.hardware.battery {
                    StatsCard(title: String(localized: "Battery Overview")) {
                        VStack(spacing: 10) {
                            Text(battery.percentage.map { String(format: "%.0f%%", $0) } ?? "—")
                                .font(.system(size: 34, weight: .semibold, design: .rounded))
                            Text(battery.isCharging ? String(localized: "Charging") : battery.isPluggedIn ? String(localized: "Connected, Not Charging") : String(localized: "On Battery"))
                                .foregroundStyle(.secondary)
                            if let minutes = battery.timeRemainingMinutes, battery.isCharging || !battery.isPluggedIn {
                                row(battery.isCharging ? String(localized: "Time to Full Charge") : String(localized: "Time Remaining"),
                                    StatsFormatting.abbreviatedDuration(Double(minutes) * 60))
                            }
                        }
                    }
                    StatsHistoryCard(values: manager.batteryHistory, color: .mint, ceiling: 100)
                    StatsCard(title: String(localized: "Battery Health")) {
                        VStack(spacing: 10) {
                            row(String(localized: "Maximum Capacity"), formatted(battery.healthPercentage, "%%", digits: 0))
                            row(String(localized: "Cycle Count"), battery.cycleCount.map(String.init) ?? "—")
                            row(String(localized: "Full Charge Capacity"), formatted(battery.fullCapacity, "mAh", digits: 0))
                            row(String(localized: "Design Capacity"), formatted(battery.designCapacity, "mAh", digits: 0))
                        }
                    }
                    StatsCard(title: String(localized: "Battery Power")) {
                        VStack(spacing: 10) {
                            row(String(localized: "Temperature"), formattedTemperature(battery.temperature, unit: unit))
                            row(String(localized: "Voltage"), formatted(battery.voltage, "V"))
                            row(String(localized: "Electrical Current"), formatted(battery.amperage, "A"))
                            row(String(localized: "Battery Power"), formatted(battery.power, "W"))
                            row(String(localized: "Adapter Rating"), formatted(battery.adapterWatts, "W", digits: 0))
                            Text("Positive battery power means charging; negative means discharging. Adapter rating is its advertised capacity.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("No internal battery detected.").foregroundStyle(.secondary).padding()
                }
            }.padding(16)
        }
    }
    private func formatted(_ value: Double?, _ suffix: String, digits: Int = 2) -> String {
        value.map { String(format: "%.*f " + suffix, digits, $0) } ?? "—"
    }
    private func row(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).monospacedDigit() }.font(.caption)
    }
}

private struct BluetoothStatsDetailView: View {
    @ObservedObject private var manager = StatsManager.shared
    @ObservedObject private var audio = BluetoothAudioManager.shared

    private var devices: [AccessoryBatteryReading] {
        manager.hardware.accessories.map { reading in
            var reading = reading
            if let device = audio.connectedDevices.first(where: { AccessoryBatteryReading.normalizedAddress($0.address) == reading.id }),
               let level = device.batteryLevel {
                reading.levels["Battery"] = level
            }
            return reading
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !manager.hardware.bluetoothAvailable {
                    Text("Bluetooth is off or unavailable. Allow Bluetooth access in System Settings if requested.").foregroundStyle(.secondary)
                } else if devices.isEmpty {
                    Text("No connected Bluetooth devices.").foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    StatsCard(title: device.name) {
                        VStack(spacing: 8) {
                            if device.levels.isEmpty {
                                Text("Battery level is not reported by this device.").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(device.levels.keys.sorted(), id: \.self) { key in
                                if let value = device.levels[key] {
                                    HStack {
                                        Text(LocalizedStringKey(key)).font(.caption).frame(width: 50, alignment: .leading)
                                        ProgressView(value: Double(value), total: 100).tint(value <= 20 ? .red : .green)
                                        Text("\(value)%").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                                    }
                                }
                            }
                        }
                    }
                }
                Text("macOS accessory readings refresh every 20 seconds while monitoring. Cached levels may be delayed; some devices do not report battery levels.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
    }
}

private func clockDate(_ date: Date, zone: String) -> String {
    let formatter = DateFormatter()
    formatter.timeZone = TimeZone(identifier: zone) ?? .current
    formatter.dateStyle = .medium
    return formatter.string(from: date)
}

private func clockTime(_ date: Date, zone: String) -> String {
    let formatter = DateFormatter()
    formatter.timeZone = TimeZone(identifier: zone) ?? .current
    formatter.timeStyle = .medium
    return formatter.string(from: date)
}

private struct WorldClockStatsDetailView: View {
    @Default(.statsTimeZones) private var zones
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(Array(Set(zones)).sorted(), id: \.self) { zone in
                        StatsCard(title: zone) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(clockTime(context.date, zone: zone)).font(.title2.monospacedDigit())
                                Text(clockDate(context.date, zone: zone))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if zones.isEmpty { Text("Add time zones in Settings → Stats.").foregroundStyle(.secondary) }
                }.padding(16)
            }
        }
    }
}

struct StatsTimeZoneSettings: View {
    @Default(.statsTimeZones) private var zones
    @State private var selection = "UTC"
    var body: some View {
        ForEach(Array(Set(zones)).sorted(), id: \.self) { zone in
            HStack {
                Text(zone)
                Spacer()
                Button { zones.removeAll { $0 == zone } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).accessibilityLabel(String(localized: "Remove time zone") + " " + zone)
            }
        }
        Picker("Time Zone", selection: $selection) {
            ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) }
        }
        Button("Add Time Zone") {
            if !zones.contains(selection) { zones.append(selection) }
        }.disabled(zones.contains(selection))
    }
}
