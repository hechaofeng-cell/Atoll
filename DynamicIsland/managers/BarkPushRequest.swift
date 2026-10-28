import Foundation

enum BarkPushError: LocalizedError {
    case invalidAddress, missingAddress, keychain, rejected, network

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "请粘贴 Bark 中的 HTTPS 推送地址，例如 https://api.day.app/你的密钥。"
        case .missingAddress: return "请先保存 Bark 推送地址。"
        case .keychain: return "无法读写钥匙串，请检查 Atoll 的钥匙串访问权限后重试。"
        case .rejected: return "推送服务未接受通知，请检查 Bark 地址和设备密钥。"
        case .network: return "推送未确认成功，请检查网络后重试。"
        }
    }
}

/// Accepts the test URL copied from Bark, discarding sample content and options.
/// The device key travels in the POST body, never in the request URL.
struct BarkPushRequest {
    let address: String
    private let endpoint: URL
    private let deviceKey: String

    init(address: String) throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil
        else { throw BarkPushError.invalidAddress }
        let segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard let rawKey = segments.first, let key = String(rawKey).removingPercentEncoding,
              !key.isEmpty, key.count <= 256,
              key != "push", key != "ping", key != "register",
              key.unicodeScalars.allSatisfy({
                  CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0)
              })
        else { throw BarkPushError.invalidAddress }
        deviceKey = String(key)
        parts.scheme = "https"
        parts.query = nil
        parts.fragment = nil
        parts.path = "/\(key)"
        guard let canonical = parts.url else { throw BarkPushError.invalidAddress }
        self.address = canonical.absoluteString
        parts.path = "/push"
        guard let endpoint = parts.url else { throw BarkPushError.invalidAddress }
        self.endpoint = endpoint
    }

    func makeRequest(isTest: Bool) throws -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "device_key": deviceKey,
            "title": isTest ? "Atoll 提醒测试" : "Codex 任务已完成",
            "body": isTest ? "手机推送已接通。请锁定 iPhone，检查 Apple Watch 是否收到提醒。" : "可以回到电脑查看结果。",
            "group": "Codex",
            "level": "active",
            "isArchive": "0"
        ])
        return request
    }

    static func validateResponse(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = object["code"] as? Int, code == 200
        else { throw BarkPushError.rejected }
    }
}
