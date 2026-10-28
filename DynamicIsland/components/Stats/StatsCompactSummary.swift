import SwiftUI

enum StatsCompactSummaryLayout {
    /// Built-in displays keep their normal closed-notch content.
    static func showsSummary(isBuiltIn: Bool?, isClosed: Bool, enabled: Bool, hasActiveMedia: Bool = false) -> Bool {
        enabled && isClosed && isBuiltIn == false && !hasActiveMedia
    }

    static func isExternalScreen(named name: String?) -> Bool {
        guard let name,
              let screen = NSScreen.screens.first(where: { $0.localizedName == name }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) == 0
    }

    static let horizontalPadding: CGFloat = 14
    static let metricSpacing: CGFloat = 12
    static let contentWidth: CGFloat = 54 + 54 + 58 + 86 + metricSpacing * 3
    static var surfaceWidth: CGFloat { contentWidth + horizontalPadding * 2 }

}

private enum StatsSummaryMetric: String, Identifiable {
    case cpu, memory, power, network
    var id: String { rawValue }
}

/// External displays have no camera housing to reserve a centre lane for.
struct StatsCompactSummary: View {
    let height: CGFloat
    @ObservedObject private var manager = StatsManager.shared
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @State private var selected: StatsSummaryMetric?

    var body: some View {
        HStack(spacing: StatsCompactSummaryLayout.metricSpacing) {
            metric(.cpu, title: "CPU", value: manager.cpuUsageString, color: .blue).frame(width: 54, alignment: .leading)
            metric(.memory, title: "RAM", value: manager.memoryUsageString, color: .green).frame(width: 54, alignment: .leading)
            metric(.power, title: String(localized: "Power"), value: power, color: .orange).frame(width: 58, alignment: .leading)
            Button { selected = .network } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("↓ " + manager.networkDownloadString).foregroundStyle(.cyan)
                    Text("↑ " + manager.networkUploadString).foregroundStyle(.orange)
                }.font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }.buttonStyle(.plain)
                .highPriorityGesture(TapGesture().onEnded { selected = .network })
                .frame(width: 86, alignment: .leading)
                .accessibilityLabel(String(localized: "Network Activity"))
        }
        .frame(width: StatsCompactSummaryLayout.contentWidth, height: max(height, 28))
        .foregroundStyle(.white)
        .popover(item: $selected, arrowEdge: .bottom) { metric in
            switch metric {
            case .cpu: RankedProcessPopover(rankingType: .cpu)
            case .memory: RankedProcessPopover(rankingType: .memory)
            case .network: RankedProcessPopover(rankingType: .network)
            case .power: SystemStatsModulePopover(module: .sensors)
            }
        }
        .onChange(of: selected) { _, value in
            vm.isStatsPopoverActive = value != nil
            manager.setCompactDetailsVisible(value != nil)
        }
        .onDisappear {
            if selected != nil {
                vm.isStatsPopoverActive = false
                manager.setCompactDetailsVisible(false)
            }
        }
    }

    private func metric(_ metric: StatsSummaryMetric, title: String, value: String, color: Color) -> some View {
        Button { selected = metric } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(color)
                Text(value).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
            }.frame(minWidth: 48, alignment: .leading).lineLimit(1).minimumScaleFactor(0.75)
        }.buttonStyle(.plain)
            .highPriorityGesture(TapGesture().onEnded { selected = metric })
            .help(String(localized: "Click for details"))
    }
    private var power: String {
        guard let value = manager.hardware.sensors.first(where: { $0.id == "PSTR" })?.value else { return "—" }
        return String(format: "%.1fW", value)
    }
}
