import Foundation
import Security
import Combine
import Defaults

@MainActor
final class CodexWatchNotificationService: ObservableObject {
    static let shared = CodexWatchNotificationService()

    @Published private(set) var savedAddress = ""
    @Published private(set) var status = ""
    @Published private(set) var isTesting = false
    var hasConfiguration: Bool { !savedAddress.isEmpty }

    private var configurationLoaded = false
    private let session: URLSession
    private let redirectGuard = BarkRedirectGuard()

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        session = URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
    }

    func loadConfiguration() {
        guard !configurationLoaded else { return }
        do {
            savedAddress = try BarkAddressKeychain.read() ?? ""
            configurationLoaded = true
        } catch {
            status = BarkPushError.keychain.localizedDescription
        }
    }

    @discardableResult
    func saveAddress(_ value: String) -> Bool {
        do {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = trimmed.isEmpty ? "" : try BarkPushRequest(address: trimmed).address
            try BarkAddressKeychain.save(address)
            savedAddress = address
            configurationLoaded = true
            if address.isEmpty { Defaults[.codexWatchNotifications] = false }
            status = address.isEmpty ? "推送地址已清除。" : "地址已保存，点击测试确认手机和手表提醒。"
            return true
        } catch {
            status = (error as? BarkPushError ?? .keychain).localizedDescription
            return false
        }
    }

    func notifyCompletion(eventIDs: Set<String>) {
        guard Defaults[.codexWatchNotifications] else { return }
        loadConfiguration()
        guard hasConfiguration else {
            if status.isEmpty { status = BarkPushError.missingAddress.localizedDescription }
            return
        }
        do {
            guard try CodexNotificationClaims().claim(eventIDs) > 0 else { return }
        } catch {
            status = "无法保存通知去重状态，请检查磁盘权限后重启 Atoll。"
            return
        }
        let address = savedAddress
        Task { await send(address: address, isTest: false) }
    }

    func sendTest() async {
        guard !isTesting, hasConfiguration else { return }
        isTesting = true
        defer { isTesting = false }
        await send(address: savedAddress, isTest: true)
    }

    private func send(address: String, isTest: Bool) async {
        do {
            let request = try BarkPushRequest(address: address).makeRequest(isTest: isTest)
            let (data, response) = try await session.data(for: request)
            try BarkPushRequest.validateResponse(data: data, response: response)
            status = isTest ? "测试通知已交给推送服务，请检查 iPhone / Apple Watch。" : "任务完成通知已交给推送服务。"
        } catch {
            // Network/server errors can contain the credential: show only fixed messages.
            status = (error as? BarkPushError ?? .network).localizedDescription
        }
    }
}

/// Do not forward a credential-bearing POST to a redirect destination.
private final class BarkRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum BarkAddressKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.Ebullioscopic.Atoll.CodexWatch",
         kSecAttrAccount as String: "barkAddress"]
    }

    static func read() throws -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(attributes as CFDictionary, &item)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8)
        else { throw BarkPushError.keychain }
        return value
    }

    static func save(_ value: String) throws {
        if value.isEmpty {
            let result = SecItemDelete(query as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw BarkPushError.keychain }
            return
        }
        let data = Data(value.utf8)
        let result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if result == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw BarkPushError.keychain }
        } else if result != errSecSuccess {
            throw BarkPushError.keychain
        }
    }
}
