/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import SwiftUI

struct MemoryStatsDetailView: View {
    @ObservedObject private var manager = StatsManager.shared
    private var memory: MemoryBreakdown { manager.memoryBreakdown }
    private let appColor = Color.blue
    private let wiredColor = Color.orange
    private let compressedColor = Color.pink

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 40) {
                    MemoryPressureDial(pressure: memory.pressure)
                    usageRing
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
                StatsSectionHeading(title: String(localized: "Load History"))
                StatsHistoryChart(values: manager.memoryHistory, color: .blue, ceiling: 100)
                StatsSectionHeading(title: String(localized: "Detailed Information"))
                VStack(spacing: 10) {
                    DetailRow(color: nil, label: String(localized: "Used"), value: bytes(memory.usedBytes))
                    memoryBar.frame(height: 10).padding(.bottom, 3)
                    DetailRow(color: appColor, label: String(localized: "App Memory"), value: bytes(memory.appBytes))
                    DetailRow(color: wiredColor, label: String(localized: "Wired Memory"), value: bytes(memory.wiredBytes))
                    DetailRow(color: compressedColor, label: String(localized: "Compressed Memory"), value: bytes(memory.compressedBytes))
                    DetailRow(color: .gray.opacity(0.4), label: String(localized: "Available Memory"), value: bytes(memory.freeBytes))
                    DetailRow(color: nil, label: String(localized: "Cached"), value: bytes(memory.cacheBytes))
                    DetailRow(color: nil, label: String(localized: "Total"), value: bytes(memory.totalBytes))
                    DetailRow(color: nil, label: String(localized: "Swap"), value: bytes(memory.swap.usedBytes))
                }
                StatsSectionHeading(title: String(localized: "Top Processes"))
                MemoryProcessTable(processes: Array(manager.getProcessesRankedByMemory().prefix(8)))
            }.padding(18)
        }
    }

    private var segments: [(Double, Color)] {
        let total = max(Double(memory.totalBytes), 1)
        return [(Double(memory.appBytes) / total, appColor),
                (Double(memory.wiredBytes) / total, wiredColor),
                (Double(memory.compressedBytes) / total, compressedColor)]
    }
    private var usageRing: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.18), lineWidth: 10)
            ForEach(segments.indices, id: \.self) { index in
                let start = min(1, segments.prefix(index).reduce(0) { $0 + $1.0 })
                let end = min(1, start + segments[index].0)
                RingArc(start: start, end: end, color: segments[index].1, lineWidth: 10)
            }
            Text(memory.totalBytes > 0 ? String(format: "%.0f%%", memory.usedPercentage) : "—")
                .font(.system(size: 25, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(width: 106, height: 106)
    }
    private var memoryBar: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(segments.indices, id: \.self) { index in
                    Rectangle().fill(segments[index].1)
                        .frame(width: geometry.size.width * min(1, max(0, segments[index].0)))
                }
                Color.secondary.opacity(0.15)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 4))
    }
    private func bytes(_ value: UInt64) -> String { StatsFormatting.bytes(value) }
}

private struct MemoryPressureDial: View {
    let pressure: MemoryPressure
    private var position: Double {
        switch pressure.level { case .normal: return 0.2; case .warning: return 0.5; case .critical: return 0.85 }
    }
    private var title: String {
        guard pressure.rawValue != 0 else { return "—" }
        switch pressure.level {
        case .normal: return String(localized: "Normal")
        case .warning: return String(localized: "Warning")
        case .critical: return String(localized: "Critical")
        }
    }
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                ForEach(0..<3) { index in
                    Circle().trim(from: CGFloat(index) / 6, to: CGFloat(index + 1) / 6)
                        .stroke([Color.green, .yellow, .red][index], style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(180))
                }
                if pressure.rawValue != 0 {
                    Capsule().fill(.blue).frame(width: 43, height: 3)
                        .offset(x: -21).rotationEffect(.degrees(position * 180))
                    Circle().fill(.blue).frame(width: 7, height: 7)
                }
            }.frame(width: 106, height: 106).frame(height: 58, alignment: .top).clipped()
            Text(title).font(.system(size: 15, weight: .semibold))
            Text("Pressure").font(.caption2).foregroundStyle(.secondary)
        }.frame(width: 120)
    }
}

struct MemoryProcessTable: View {
    let processes: [ProcessStats]
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Process"); Spacer(); Text("Memory Usage")
            }.font(.caption).foregroundStyle(.secondary)
            if processes.isEmpty {
                Text("Collecting process activity…").font(.caption).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            ForEach(processes, id: \.pid) { process in
                HStack(spacing: 8) {
                    Group {
                        if let icon = process.icon { Image(nsImage: icon).resizable().scaledToFit() }
                        else { Image(systemName: "app").foregroundStyle(.secondary) }
                    }.frame(width: 18, height: 18)
                    Text(process.name).lineLimit(1).truncationMode(.tail).help(process.name)
                    Spacer(minLength: 8)
                    Text(process.memoryUsageString).monospacedDigit().fixedSize()
                }.font(.system(size: 13))
            }
        }
    }
}
