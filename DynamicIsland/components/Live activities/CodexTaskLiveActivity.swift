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
import Defaults

/// A status light, hosted in a visible wing when closed and below
/// the camera lane when open. Tap it to view the usage calendar.
struct CodexTaskDot: View {
    var compact = false
    @ObservedObject private var observer = CodexTaskObserver.shared
    @State private var justCompleted = false
    @State private var showUsage = false

    var body: some View {
        HStack(spacing: 6) {
            if observer.isTaskRunning {
                Circle()
                    .fill(Color.cyan)
                    .frame(width: 8, height: 8)
                    .modifier(PulsingModifier())
            } else if observer.isCompletionFlashing {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
                    .scaleEffect(justCompleted ? 1.3 : 1.0)
            }
            if !compact && observer.isTaskRunning && observer.isCompletionFlashing {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.green)
            }
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(observer.isTaskRunning ? "Codex 运行中" : "Codex 已完成")
        .accessibilityIdentifier("CodexTaskStatus")
        .animation(.spring(response: 0.28, dampingFraction: 0.55), value: justCompleted)
        .animation(.smooth(duration: 0.2), value: observer.runningTaskCount)
        .onAppear {
            if observer.isCompletionFlashing { playCompletionFlourish() }
        }
        .onChange(of: observer.completionToken) { _, _ in
            playCompletionFlourish()
        }
        .onTapGesture { showUsage = true }
        .popover(isPresented: $showUsage, arrowEdge: .bottom) {
            CodexUsagePopover()
        }
        .help(observer.isTaskRunning
              ? "\(observer.runningTaskCount) Codex task(s) running — 点击查看用量"
              : "点击查看 Codex 用量")
    }

    private func playCompletionFlourish() {
        justCompleted = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 320_000_000)
            justCompleted = false
        }
    }
}

// MARK: - Preview

#Preview {
    ZStack {
        Color.black.frame(width: 220, height: 36)
        HStack {
            Spacer()
            CodexTaskDot()
        }
        .padding(.trailing, 14)
    }
}
