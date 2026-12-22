import XCTest
@testable import Atoll

final class PerformanceRegressionTests: XCTestCase {
    func testFallbackRetryIsScopedToWindowAndOwner() {
        var policy = SwitcherRetryPolicy()
        policy.missed(pid: 10, ids: [20], now: 10)
        XCTAssertFalse(policy.eligible(pid: 10, id: 20, now: 11))
        XCTAssertTrue(policy.eligible(pid: 10, id: 21, now: 11))
        XCTAssertTrue(policy.eligible(pid: 11, id: 20, now: 11))
        XCTAssertTrue(policy.eligible(pid: 10, id: 20, now: 18))
        policy.prune(liveIDs: [21], now: 12)
        XCTAssertTrue(policy.eligible(pid: 10, id: 20, now: 13))
    }

    @MainActor
    func testShelfBurstAndImmediateShutdownPreserveLastState() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ShelfPersistenceService(fileURL: url)
        XCTAssertTrue(store.load().isEmpty)
        let items = (0..<250).map { ShelfItem(kind: .text(string: "item-\($0)")) }
        for count in 1...250 { store.save(Array(items.prefix(count))) }
        store.flush()
        XCTAssertEqual(ShelfPersistenceService(fileURL: url).load().map(\.id), items.map(\.id))
    }

    @MainActor
    func testDamagedShelfPreservedBeforeReplacement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("items.json")
        let original = Data("[1, null]".utf8)
        try original.write(to: file)
        let store = ShelfPersistenceService(fileURL: file)
        XCTAssertTrue(store.load().isEmpty)
        store.save([ShelfItem(kind: .text(string: "new"))])
        store.flush()
        let contents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(contents.first { $0.lastPathComponent.contains("recovery-") })
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(ShelfPersistenceService(fileURL: file).load().count, 1)
    }

    func testUnreadableFavoritesAreDistinctFromEmptyFavorites() throws {
        let name = "AtollTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(ClipboardManager.storedPinnedImageFileNames(defaults: defaults), [])
        defaults.set(Data("broken".utf8), forKey: "ClipboardPinnedItems")
        XCTAssertNil(ClipboardManager.storedPinnedImageFileNames(defaults: defaults))
    }

    func testExportDrainsLargeOutputAndSurfacesFailure() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/head")
        child.arguments = ["-c", "1048576", "/dev/zero"]
        try DiagnosticsExporter.run(child, output: url)
        XCTAssertEqual(try Data(contentsOf: url).count, 1048576)
        let failure = Process()
        failure.executableURL = URL(fileURLWithPath: "/usr/bin/false")
        XCTAssertThrowsError(try DiagnosticsExporter.run(failure))
    }
}
