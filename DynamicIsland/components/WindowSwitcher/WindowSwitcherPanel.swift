import AppKit
import SwiftUI

struct WindowSwitcherPanel: View {
    @ObservedObject var manager: WindowSwitcherManager
    @FocusState private var searchFocused: Bool

    var body: some View {
        let layout = manager.geometry
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索", text: $manager.searchText)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .accessibilityIdentifier("WindowSwitcher.Search")
                if !manager.searchText.isEmpty {
                    Button { manager.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(width: min(320, layout.contentSize.width), height: WindowSwitcherGeometry.searchHeight)
            .background(.background.opacity(0.35), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(searchFocused ? 0.65 : 0.2), lineWidth: searchFocused ? 3 : 1))
            if manager.windows.isEmpty {
                Text(manager.searchText.isEmpty ? "没有可切换的窗口" : "没有匹配的窗口或应用")
                    .foregroundStyle(.secondary).frame(width: layout.contentSize.width, height: layout.viewportHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        ZStack(alignment: .topLeading) {
                            ForEach(Array(manager.windows.enumerated()), id: \.element.id) { entry in
                                if layout.frames.indices.contains(entry.offset) {
                                    let frame = layout.frames[entry.offset]
                                    card(entry.element, index: entry.offset, layout: layout)
                                        .frame(width: frame.width, height: frame.height)
                                        .position(x: frame.midX, y: frame.midY)
                                        .id(entry.offset)
                                }
                            }
                        }.frame(width: layout.contentSize.width, height: layout.contentSize.height)
                    }
                    .frame(width: layout.contentSize.width, height: layout.viewportHeight)
                    .onChange(of: manager.selectedIndex) { _, index in
                        if layout.contentSize.height > layout.viewportHeight { proxy.scrollTo(index, anchor: .center) }
                    }
                }
            }
        }
        .padding(layout.padding)
        .frame(width: layout.panelSize.width, height: layout.panelSize.height)
        .background {
            if #unavailable(macOS 26.0) { WindowSwitcherMaterial() }
        }
        .clipShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: layout.cornerRadius).strokeBorder(.white.opacity(0.4)))
        .overlay(alignment: .bottom) {
            if let message = manager.actionMessage {
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 6)
            }
        }
        .onAppear { searchFocused = true }
    }

    private func card(_ window: SwitcherWindow, index: Int, layout: WindowSwitcherGeometry) -> some View {
        let selected = manager.selectedIndex == index
        let imageSize = layout.imageSizes[index]
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 2) {
                if let icon = window.icon { Image(nsImage: icon).resizable().frame(width: layout.iconSize, height: layout.iconSize) }
                Text(window.isApplicationOnly ? window.applicationName : window.title)
                    .font(.system(size: layout.fontSize, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                if window.isMinimized { Image(systemName: "minus.circle").font(.system(size: layout.fontSize)).foregroundStyle(.secondary) }
            }.padding(.trailing, window.isApplicationOnly ? 23 : 46).frame(height: layout.iconSize)
            ZStack {
                if window.isApplicationOnly, let icon = window.icon {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 56, height: 56)
                } else if let image = manager.thumbnails[window.id] {
                    Image(nsImage: image).resizable().interpolation(.high).antialiased(true).scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .shadow(color: .black.opacity(0.2), radius: 3, x: 0.8, y: 2.2)
                } else if let icon = window.icon {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 56, height: 56)
                }
            }
            .frame(width: imageSize.width, height: imageSize.height)
            .frame(maxWidth: .infinity, alignment: .center)
            if window.isApplicationOnly {
                Capsule().fill(.secondary.opacity(0.65)).frame(width: 11, height: 5).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: layout.cellCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: layout.cellCornerRadius).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3))
        .contentShape(RoundedRectangle(cornerRadius: layout.cellCornerRadius))
        .onTapGesture { manager.select(index) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.applicationName)，\(window.title)")
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(selected ? "已选中" : "")
        .accessibilityAction { manager.select(index) }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 5) {
                if !window.isApplicationOnly {
                    actionButton(symbol: "xmark", color: .red, label: "关闭窗口：\(window.title)",
                                 help: "关闭这个窗口", identifier: "WindowSwitcher.Close.\(window.id)") {
                        manager.closeWindow(window)
                    }
                }
                actionButton(symbol: "power", color: .purple, label: "退出应用：\(window.applicationName)",
                             help: "退出 \(window.applicationName) 的所有窗口", identifier: "WindowSwitcher.Quit.\(window.id)") {
                    manager.quitApplication(window)
                }
            }
            .disabled(manager.pendingActionPIDs.contains(window.pid))
            .padding(12)
        }
    }

    private func actionButton(symbol: String, color: Color, label: String, help: String,
                              identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                .foregroundStyle(color).frame(width: 18, height: 18)
                .background(color.opacity(0.16), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(label).accessibilityIdentifier(identifier)
    }
}

private struct WindowSwitcherMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        // Same explicit light/dark materials as the original AltTab thumbnail panel.
        view.material = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSVisualEffectView.Material(rawValue: 2)! : NSVisualEffectView.Material(rawValue: 8)!
    }
}
