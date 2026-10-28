import AppKit
import Defaults
import SwiftUI

struct WindowSwitcherSettings: View {
    @Default(.enableWindowSwitcher) private var enabled
    @Default(.windowSwitcherShortcut) private var shortcut
    @ObservedObject private var manager = WindowSwitcherManager.shared
    @ObservedObject private var accessibility = AccessibilityPermissionStore.shared
    @State private var screenCaptureAllowed = CGPreflightScreenCaptureAccess()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                Toggle("启用窗口切换", isOn: $enabled)
                Text("在 Atoll 中预览并切换每一个窗口，无需单独启动窗口切换应用。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("操作") {
                Picker("快捷键", selection: $shortcut) {
                    Text("⌥ Tab").tag("option")
                    Text("⌃ ⌥ Tab").tag("controlOption")
                }
                .disabled(!enabled)
                Text("按住修饰键，连续按 Tab 选择窗口；松开修饰键确认。加入 Shift 反向切换，Esc 取消，也可以用方向键选择、Return 确认。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("预览窗口切换") { manager.preview() }
                    .disabled(!enabled || !accessibility.isAuthorized)
                Text(manager.status).font(.caption).foregroundStyle(.secondary)
            }
            Section("权限") {
                HStack {
                    Label("辅助功能", systemImage: accessibility.isAuthorized ? "checkmark.circle.fill" : "circle")
                    Spacer()
                    Text(accessibility.isAuthorized ? "已授权" : "未授权").foregroundStyle(.secondary)
                    Button("辅助功能设置") { accessibility.openSystemSettings() }
                        .accessibilityIdentifier("WindowSwitcher.AccessibilitySettings")
                }
                Text("用于读取窗口列表、响应快捷键和选中指定窗口。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Label("屏幕录制", systemImage: screenCaptureAllowed ? "checkmark.circle.fill" : "circle")
                    Spacer()
                    Text(screenCaptureAllowed ? "已授权" : "未授权").foregroundStyle(.secondary)
                    Button("屏幕录制设置") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    .accessibilityIdentifier("WindowSwitcher.ScreenCaptureSettings")
                }
                Text("用于显示窗口缩略图。未授权时显示应用图标，仍可切换窗口；预览仅保留在内存中，退出或关闭功能后清除。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("刷新权限状态") { refresh() }
            }
            Section {
                Text("如果原 AltTab 仍在运行，请先退出它，或在这里改用 ⌃⌥Tab，避免两个应用同时响应同一快捷键。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("窗口切换")
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
    }

    private func refresh() {
        accessibility.refreshStatus()
        screenCaptureAllowed = CGPreflightScreenCaptureAccess()
        manager.refreshPermissions()
    }
}
