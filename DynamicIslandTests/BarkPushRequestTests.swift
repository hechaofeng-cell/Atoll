import XCTest
@testable import Atoll

final class BarkPushRequestTests: XCTestCase {
    func testMultipleAppCopiesClaimEachCompletionOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let installed = CodexNotificationClaims(directory: directory)
        let development = CodexNotificationClaims(directory: directory)
        XCTAssertEqual(try installed.claim(["session:turn-a"]), 1)
        XCTAssertEqual(try development.claim(["session:turn-a"]), 0)
        XCTAssertEqual(try development.claim(["session:turn-a", "session:turn-b"]), 1)
        XCTAssertEqual(try installed.claim(["session:turn-b"]), 0)
        XCTAssertEqual(try CodexNotificationClaims(directory: directory).claim(["session:turn-a"]), 0)
    }

    func testDifferentTasksAreNotSuppressedByATimeWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexNotificationClaims(directory: directory)
        let instant = Date()
        XCTAssertEqual(try store.claim(["local:session-a:turn"], now: instant), 1)
        XCTAssertEqual(try store.claim(["remote:host:session-b:turn"], now: instant), 1)
    }

    func testCorruptedClaimsFailClosedInsteadOfSendingDuplicates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: directory.appendingPathComponent("claims.json"))
        XCTAssertThrowsError(try CodexNotificationClaims(directory: directory).claim(["event"]))
    }

    func testCopiedBarkURLDiscardsSampleContentAndOptions() throws {
        let configuration = try BarkPushRequest(address: " https://api.day.app/abc_123/Test/Body?call=1&level=critical \n")
        XCTAssertEqual(configuration.address, "https://api.day.app/abc_123")
        let request = try configuration.makeRequest(isTest: false)
        XCTAssertEqual(request.url?.absoluteString, "https://api.day.app/push")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(body["device_key"], "abc_123")
        XCTAssertEqual(body["title"], "Codex 任务已完成")
        XCTAssertEqual(body["level"], "active")
        XCTAssertNil(body["call"])
        XCTAssertNil(body["url"])
        XCTAssertFalse(request.url!.absoluteString.contains("abc_123"))
    }

    func testCustomHTTPSBarkServerAndTestNotification() throws {
        let configuration = try BarkPushRequest(address: "https://push.example.com:8443/deviceKey")
        let request = try configuration.makeRequest(isTest: true)
        XCTAssertEqual(request.url?.absoluteString, "https://push.example.com:8443/push")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(body["title"], "Atoll 提醒测试")
    }

    func testRejectsInvalidOrInsecureAddresses() {
        for address in ["", "http://api.day.app/key", "https://api.day.app", "https://api.day.app/push", "https://user:password@api.day.app/key", "https://api.day.app/key%2Fother", "not a URL"] {
            XCTAssertThrowsError(try BarkPushRequest(address: address), address)
        }
    }

    func testServerMustConfirmAcceptanceEvenOnHTTP200() throws {
        let url = URL(string: "https://api.day.app/push")!
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let denied = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
        XCTAssertNoThrow(try BarkPushRequest.validateResponse(data: Data("{\"code\":200}".utf8), response: ok))
        XCTAssertThrowsError(try BarkPushRequest.validateResponse(data: Data("{\"code\":400}".utf8), response: ok))
        XCTAssertThrowsError(try BarkPushRequest.validateResponse(data: Data("{\"code\":200}".utf8), response: denied))
        XCTAssertThrowsError(try BarkPushRequest.validateResponse(data: Data("invalid".utf8), response: ok))
    }
}
