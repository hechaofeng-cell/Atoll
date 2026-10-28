import SwiftUI
import Defaults

struct CodexWatchNotificationSettings: View {
    @ObservedObject private var service = CodexWatchNotificationService.shared
    @Default(.codexWatchNotifications) private var enabled
    @State private var address = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("iPhone / Apple Watch 完成提醒", isOn: $enabled)
                .disabled(!service.hasConfiguration)

            Text("在 iPhone 安装 Bark 并允许通知，将 App 中的推送地址粘贴到这里。Watch App → 通知 → 开启 Bark 镜像提醒。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("仅在监控中的主会话全部结束并确认 5 秒没有继续运行后提醒；内部辅助会话不触发通知。")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("https://api.day.app/你的密钥", text: $address)
                .textFieldStyle(.roundedBorder)
                .disabled(service.isTesting)

            HStack {
                Button("保存地址") {
                    if service.saveAddress(address) { address = service.savedAddress }
                }
                .disabled(service.isTesting)

                Button(service.isTesting ? "发送中…" : "发送测试通知") {
                    Task { await service.sendTest() }
                }
                .disabled(service.isTesting || !service.hasConfiguration || address != service.savedAddress)

                Link("安装 Bark", destination: URL(string: "https://apps.apple.com/app/id1403753865")!)
            }

            if !service.status.isEmpty {
                Text(service.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Text("测试时锁定 iPhone、佩戴并解锁手表；专注模式与通知设置会影响提醒。只推送完成提示。清空地址后保存可关闭并移除配置。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            service.loadConfiguration()
            address = service.savedAddress
        }
    }
}
