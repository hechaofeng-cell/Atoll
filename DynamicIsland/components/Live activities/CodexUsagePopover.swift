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

/// One surface for live quota and historical daily usage, in both hosts.
struct CodexUsageCalendarView: View {
    @ObservedObject private var store = CodexUsageStore.shared
    @ObservedObject private var manager = LLMUsageManager.shared
    @ObservedObject private var observer = CodexTaskObserver.shared
    @State private var displayMonth = Date()
    @State private var hoveredDate: Date?
    @State private var selectedDate: Date?
    var cellSize: CGFloat = 34
    var showsLegend = true
    private static var calendar: Calendar { CodexUsageStore.calendar }
    private let weekdays = ["日", "一", "二", "三", "四", "五", "六"]
    private var gridSpacing: CGFloat { 4 }
    private var monthUsage: DayUsage { store.monthSummary(for: displayMonth) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            quotaOverview
            monthNavigation
            HStack {
                Text("本月总用量")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(tokens(monthUsage.totalTokens)) Token")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            .font(.caption)
            .help("本月本机与远程合计：\(number(monthUsage.totalTokens)) Token")
            HStack(spacing: gridSpacing) {
                ForEach(weekdays, id: \.self) { day in
                    Text(day).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            calendarGrid
            if showsLegend { legend }
            dailyDetail
            if let error = store.lastError {
                Text(error).font(.caption2).foregroundStyle(.orange).lineLimit(1).help(error)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { store.reload(); manager.refreshAll() }
        .onChange(of: observer.completionToken) { _, _ in store.reload(force: true) }
    }

    private var quotaWindows: [CodexQuotaWindow] {
        // Do not add quota percentages from different local/remote accounts.
        if let quota = store.logQuota { return quota.windows }
        if case .success(let snapshot) = manager.results[.codex] {
            var windows: [CodexQuotaWindow] = []
            if let limit = snapshot.sessionLimit { windows.append(CodexQuotaWindow(minutes: 300, usedPercent: limit.fraction * 100, resetsAt: limit.resetsAt)) }
            if let limit = snapshot.weekLimit { windows.append(CodexQuotaWindow(minutes: 10080, usedPercent: limit.fraction * 100, resetsAt: limit.resetsAt)) }
            return windows
        }
        return []
    }

    private var quotaOverview: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("配额总览").font(.caption.weight(.semibold))
                Spacer()
                Button {
                    store.reload(force: true)
                    manager.refreshAll(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
                .buttonStyle(.plain)
                .disabled(store.isLoading || manager.isRefreshing)
                .help("刷新配额与本机、远程用量")
            }
            if quotaWindows.isEmpty {
                Text(store.isLoading || manager.isRefreshing ? "正在读取配额…" : "配额暂不可用")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                ForEach(Array(quotaWindows.enumerated()), id: \.offset) { _, window in
                    VStack(spacing: 3) {
                        HStack(spacing: 4) {
                            Text(window.label).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Text("已用 \(Int(window.usedPercent.rounded()))% · 剩余 \(Int((100 - window.usedPercent).rounded()))%")
                                .monospacedDigit()
                        }
                        .font(.caption2)
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.18))
                                Capsule().fill(window.usedPercent >= 90 ? Color.orange : Color.accentColor)
                                    .frame(width: geometry.size.width * window.usedPercent / 100)
                            }
                        }
                        .frame(height: 6)
                    }
                    .help(quotaHelp(window))
                }
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func quotaHelp(_ window: CodexQuotaWindow) -> String {
        var text = "当前账户\(window.label)：已用 \(Int(window.usedPercent.rounded()))%，剩余 \(Int((100 - window.usedPercent).rounded()))%"
        if let reset = window.resetsAt { text += "\n重置：" + reset.formatted(date: .abbreviated, time: .shortened) }
        if let quota = store.logQuota { text += "\n记录更新：" + quota.timestamp.formatted(date: .abbreviated, time: .shortened) }
        return text
    }

    private var monthNavigation: some View {
        HStack {
            Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.plain)
            Spacer()
            Text(displayMonth, format: .dateTime.year().month(.wide)).fontWeight(.semibold)
            Spacer()
            Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.plain)
            if store.isLoading { ProgressView().controlSize(.mini).frame(width: 12) }
        }
        .font(.caption)
    }

    private func shiftMonth(_ delta: Int) {
        if let next = Self.calendar.date(byAdding: .month, value: delta, to: displayMonth) {
            displayMonth = next
            hoveredDate = nil
            selectedDate = nil
        }
    }

    private var calendarGrid: some View {
        let cells = store.monthCells(for: displayMonth)
        let rows = cells.count / 7
        let maxTokens = max(1, cells.compactMap { $0 }.compactMap { store.usage(for: $0)?.totalTokens }.max() ?? 1)
        return VStack(spacing: gridSpacing) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: gridSpacing) {
                    ForEach(0..<7, id: \.self) { column in
                        if let date = cells[row * 7 + column] {
                            dayCell(date, maxTokens: maxTokens)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func dayCell(_ date: Date, maxTokens: Int) -> some View {
        let usage = store.usage(for: date)
        let active = usage?.hasActivity == true
        let fraction = Double(usage?.totalTokens ?? 0) / Double(maxTokens)
        let highlighted = hoveredDate == date || selectedDate == date
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5)
                .fill(active ? Color.accentColor.opacity(0.2 + 0.8 * fraction) : Color.secondary.opacity(0.10))
            Text("\(Self.calendar.component(.day, from: date))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(highlighted ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { hoveredDate = date }
            else if hoveredDate == date { hoveredDate = nil }
        }
        .onTapGesture { selectedDate = date }
        .help(dayHelp(date))
        .accessibilityLabel(dayHelp(date))
    }

    private var detailDate: Date? {
        if let date = hoveredDate ?? selectedDate { return date }
        if Self.calendar.isDate(Date(), equalTo: displayMonth, toGranularity: .month) { return Self.calendar.startOfDay(for: Date()) }
        return store.monthCells(for: displayMonth).compactMap { $0 }.last(where: { store.usage(for: $0)?.hasActivity == true })
    }

    private var dailyDetail: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let date = detailDate {
                let usage = store.usage(for: date) ?? DayUsage(date: date)
                HStack {
                    Text(date, format: .dateTime.month().day()).fontWeight(.semibold)
                    Spacer()
                    Text(usage.hasTokenUsage ? "\(tokens(usage.totalTokens)) Token" : "Token 无记录")
                        .monospacedDigit()
                }
                Text("\(usage.sessions) 会话 · \(usage.turns) 轮 · \(duration(usage.seconds)) · 输入 \(tokens(usage.inputTokens)) / 输出 \(tokens(usage.outputTokens))")
                    .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            } else {
                Text("悬浮日期查看当天用量").foregroundStyle(.secondary)
                Text("本机与远程合计").foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
        .frame(height: 38, alignment: .topLeading)
        .help(detailDate.map(dayHelp) ?? "悬浮日期查看用量")
        .accessibilityIdentifier("CodexDailyUsageDetail")
    }

    private func dayHelp(_ date: Date) -> String {
        let usage = store.usage(for: date) ?? DayUsage(date: date)
        let count = usage.hasTokenUsage ? "\(number(usage.totalTokens)) Token\n输入：\(number(usage.inputTokens)) · 输出：\(number(usage.outputTokens))\n缓存输入：\(number(usage.cachedInputTokens))（已含在输入中）" : "Token 无记录"
        return date.formatted(.dateTime.year().month().day()) + "\n" + count + "\n\(usage.sessions) 会话 · \(usage.turns) 轮 · \(duration(usage.seconds))\n本机与远程合计"
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("用量少").foregroundStyle(.secondary)
            ForEach(0..<5) { i in
                RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(0.2 + 0.8 * Double(i) / 4))
                    .frame(width: 12, height: 12)
            }
            Text("多").foregroundStyle(.secondary)
            Spacer()
            Text("本机 + 远程").foregroundStyle(.secondary)
        }
        .font(.caption2)
    }

    private func tokens(_ value: Int) -> String {
        switch value {
        case 1_000_000...: return String(format: "%.1fM", Double(value) / 1_000_000)
        case 1_000...: return String(format: "%.1fK", Double(value) / 1_000)
        default: return "\(value)"
        }
    }
    private func number(_ value: Int) -> String { value.formatted(.number) }
    private func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分钟" }
        return "\(seconds / 3600) 小时 \((seconds % 3600) / 60) 分"
    }
}

struct CodexUsagePopover: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Codex 用量").font(.headline)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            CodexUsageCalendarView()
        }
        .padding(16)
        .frame(width: 420, height: 520)
        .background(Color(NSColor.controlBackgroundColor))
    }
}

#if DEBUG
#Preview { CodexUsagePopover() }
#endif
