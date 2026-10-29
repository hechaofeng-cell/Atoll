import XCTest
@testable import Atoll

final class CodexDailyUsageTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }
    private func record(_ timestamp: String, _ payload: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["type": "event_msg", "timestamp": timestamp, "payload": payload])
        return String(data: data, encoding: .utf8)!
    }
    private func tokens(_ timestamp: String, input: Int, output: Int, cached: Int) -> String {
        record(timestamp, ["type": "token_count", "info": [
            "total_token_usage": ["input_tokens": input, "output_tokens": output, "cached_input_tokens": cached],
            "last_token_usage": ["input_tokens": input, "output_tokens": output, "cached_input_tokens": cached]
        ]])
    }

    func testResumedSessionIsAssignedToActualDayAndDuplicateTotalsAreIgnored() {
        var reader = CodexDailyUsageAccumulator(calendar: calendar)
        reader.consume(tokens("2026-10-05T15:59:00Z", input: 100, output: 10, cached: 80))
        reader.consume(tokens("2026-10-05T16:01:00Z", input: 100, output: 10, cached: 80))
        reader.consume(tokens("2026-10-05T16:02:00Z", input: 150, output: 15, cached: 100))
        let days = reader.days.values.sorted { $0.date < $1.date }
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(calendar.component(.day, from: days[0].date), 5)
        XCTAssertEqual(calendar.component(.day, from: days[1].date), 6)
        XCTAssertEqual(days[0].totalTokens, 110)
        XCTAssertEqual(days[1].totalTokens, 55)
        XCTAssertEqual(days[1].cachedInputTokens, 20)
        XCTAssertEqual(days[0].sessions, 1)
        XCTAssertEqual(days[1].sessions, 1)
    }

    func testCompletionDurationFallbackAndDeduplication() {
        var reader = CodexDailyUsageAccumulator(calendar: calendar)
        reader.consume(record("2026-10-06T01:00:00Z", ["type": "task_started", "turn_id": "a"]))
        let completion = record("2026-10-06T01:01:10Z", ["type": "task_complete", "turn_id": "a"])
        reader.consume(completion)
        reader.consume(completion)
        let day = reader.days.values.first!
        XCTAssertEqual(day.turns, 1)
        XCTAssertEqual(day.seconds, 70)
        XCTAssertEqual(day.sessions, 1)
        XCTAssertFalse(day.hasTokenUsage)
    }

    func testTokenCounterResetStartsANewBaselineWithoutNegativeUsage() {
        var reader = CodexDailyUsageAccumulator(calendar: calendar)
        reader.consume(tokens("2026-10-06T01:00:00Z", input: 100, output: 10, cached: 80))
        reader.consume(tokens("2026-10-06T01:01:00Z", input: 20, output: 2, cached: 10))
        XCTAssertEqual(reader.days.values.first?.totalTokens, 132)
        XCTAssertEqual(reader.days.values.first?.cachedInputTokens, 90)
    }

    func testPrimaryWeeklyWindowIsLabelledAsWeekRatherThanFiveHours() {
        var reader = CodexDailyUsageAccumulator(calendar: calendar)
        reader.consume(record("2026-10-06T01:00:00Z", ["type": "token_count", "rate_limits": ["primary": ["used_percent": 25.0, "window_minutes": 10080, "resets_at": 1791589761]]]))
        XCTAssertEqual(reader.quota?.windows.first?.label, "周配额")
        XCTAssertEqual(reader.quota?.windows.first?.usedPercent, 25)
    }

    func testLocalScannerUsesTimestampsInsteadOfFileDirectoryDate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("2025/01/01")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let content = tokens("2026-10-06T01:00:00Z", input: 100, output: 10, cached: 80)
        try (content + "\n" + content).write(to: folder.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)
        let snapshot = CodexUsageScanner.scanLocal(root: root)
        XCTAssertEqual(snapshot.days.count, 1)
        let day = snapshot.days.values.first!
        XCTAssertEqual(CodexUsageStore.calendar.component(.year, from: day.date), 2026)
        XCTAssertEqual(day.totalTokens, 110)
    }

    func testLocalCacheSkipsUnchangedLogsAndRecountsAppendedTotals() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("session.jsonl")
        let first = tokens("2026-10-06T01:00:00Z", input: 100, output: 10, cached: 80)
        try first.write(to: file, atomically: true, encoding: .utf8)
        let cache = CodexUsageFileCache()
        var reads = 0
        func scan() -> (days: [Date: DayUsage], quota: CodexLogQuota?) {
            CodexUsageScanner.scanLocal(root: root, cache: cache) { url in
                reads += 1
                return CodexUsageScanner.readLocalFile(url)
            }
        }
        XCTAssertEqual(scan().days.values.first?.totalTokens, 110)
        XCTAssertEqual(scan().days.values.first?.totalTokens, 110)
        XCTAssertEqual(reads, 1)
        let next = tokens("2026-10-06T01:01:00Z", input: 150, output: 15, cached: 90)
        try (first + "\n" + next).write(to: file, atomically: false, encoding: .utf8)
        XCTAssertEqual(scan().days.values.first?.totalTokens, 165)
        XCTAssertEqual(scan().days.values.first?.cachedInputTokens, 90)
        XCTAssertEqual(reads, 2)
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(scan().days.isEmpty)
        try first.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(scan().days.values.first?.totalTokens, 110)
        XCTAssertEqual(reads, 3)
    }

    func testLocalCacheDetectsReplacementWithSameSizeAndModificationTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("session.jsonl")
        let first = tokens("2026-10-06T01:00:00Z", input: 100, output: 10, cached: 80)
        try first.write(to: file, atomically: true, encoding: .utf8)
        let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        let cache = CodexUsageFileCache()
        XCTAssertEqual(CodexUsageScanner.scanLocal(root: root, cache: cache).days.values.first?.totalTokens, 110)
        let replacement = first.replacingOccurrences(of: "100", with: "200")
        XCTAssertEqual(first.utf8.count, replacement.utf8.count)
        try replacement.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        XCTAssertEqual(CodexUsageScanner.scanLocal(root: root, cache: cache).days.values.first?.totalTokens, 210)
    }

    func testLocalCacheDoesNotKeepIncompleteReadsAndHonorsCapacity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<2 {
            try tokens("2026-10-06T01:00:00Z", input: 100, output: 10, cached: 80)
                .write(to: root.appendingPathComponent("\(index).jsonl"), atomically: true, encoding: .utf8)
        }
        let cache = CodexUsageFileCache(capacity: 1)
        var reads = 0
        _ = CodexUsageScanner.scanLocal(root: root, cache: cache) { url in
            reads += 1
            guard let snapshot = CodexUsageScanner.readLocalFile(url) else { return nil }
            return (snapshot.days, snapshot.quota, false)
        }
        XCTAssertEqual(reads, 2)
        func scan() -> Int {
            reads = 0
            let snapshot = CodexUsageScanner.scanLocal(root: root, cache: cache) { url in
                reads += 1
                return CodexUsageScanner.readLocalFile(url)
            }
            XCTAssertEqual(snapshot.days.values.first?.totalTokens, 220)
            return reads
        }
        XCTAssertEqual(scan(), 2)
        XCTAssertEqual(scan(), 1)
        let dayLimitedCache = CodexUsageFileCache(capacity: 8, maxCachedDays: 1)
        for expectedReads in [2, 1] {
            reads = 0
            let snapshot = CodexUsageScanner.scanLocal(root: root, cache: dayLimitedCache) { url in
                reads += 1
                return CodexUsageScanner.readLocalFile(url)
            }
            XCTAssertEqual(reads, expectedReads)
            XCTAssertEqual(snapshot.days.values.first?.totalTokens, 220)
        }
    }

    func testMergingRemoteUsageIncludesTokensWithoutDoubleCountingCache() {
        let date = Date()
        var local = DayUsage(date: date, sessions: 1, inputTokens: 100, outputTokens: 10, cachedInputTokens: 80, tokenRecords: 1)
        local.merge(DayUsage(date: date, sessions: 2, inputTokens: 50, outputTokens: 5, cachedInputTokens: 20, tokenRecords: 1))
        XCTAssertEqual(local.totalTokens, 165)
        XCTAssertEqual(local.cachedInputTokens, 100)
        XCTAssertEqual(local.sessions, 3)
    }
}
