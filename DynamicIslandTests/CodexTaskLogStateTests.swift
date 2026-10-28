import XCTest
@testable import Atoll

final class CodexTaskLogStateTests: XCTestCase {
    private func withLocalScanner(_ body: (CodexTaskLocalScanner, URL, Date) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(CodexTaskLocalScanner(root: root), root, Date())
    }

    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    func testLocalScannerPrimesRunningTasksWithoutReplayingHistoryOrHelpers() throws {
        try withLocalScanner { scanner, root, now in
            try (metadata(source: "cli") + event("task_started")).write(to: root.appendingPathComponent("running.jsonl"))
            try (metadata(source: "vscode") + event("task_complete")).write(to: root.appendingPathComponent("finished.jsonl"))
            try (metadata(source: "subagent") + event("task_started")).write(to: root.appendingPathComponent("helper.jsonl"))
            let initial = scanner.scan(at: now)
            XCTAssertEqual(initial.runningCount, 1)
            XCTAssertTrue(initial.completions.isEmpty)
            XCTAssertTrue(initial.reliable)
        }
    }

    func testDiscoverySelectsNewestMainSessionsBehindNewerHelpers() throws {
        try withLocalScanner { scanner, root, now in
            for index in 0..<30 {
                let url = root.appendingPathComponent("main-\(index).jsonl")
                try (metadata(source: "cli") + event(index >= 20 ? "task_started" : "task_complete")).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(Double(index) - 60)], ofItemAtPath: url.path)
            }
            for index in 0..<15 {
                let url = root.appendingPathComponent("helper-\(index).jsonl")
                try (metadata(source: "subagent") + event("task_started")).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
            }
            let snapshot = scanner.scan(at: now)
            XCTAssertEqual(snapshot.runningCount, 10)
            XCTAssertTrue(snapshot.reliable)
            XCTAssertTrue(snapshot.completions.isEmpty)
        }
    }

    func testCachedLocalSessionStillUpdatesEachSecondAndBuffersPartialRecords() throws {
        try withLocalScanner { scanner, root, now in
            let url = root.appendingPathComponent("known.jsonl")
            try (metadata(source: "cli") + event("task_started")).write(to: url)
            XCTAssertEqual(scanner.scan(at: now).runningCount, 1)
            let completion = event("task_complete")
            let split = completion.count / 2
            try append(completion.prefix(split), to: url)
            XCTAssertEqual(scanner.scan(at: now.addingTimeInterval(1)).runningCount, 1)
            try append(completion.suffix(completion.count - split), to: url)
            let finished = scanner.scan(at: now.addingTimeInterval(2))
            XCTAssertEqual(finished.runningCount, 0)
            XCTAssertEqual(finished.completions, ["local:known.jsonl:a"])
            XCTAssertEqual(finished.confirmedThrough, now)
            XCTAssertTrue(scanner.scan(at: now.addingTimeInterval(3)).completions.isEmpty)
            try append(event("task_started", turn: "b"), to: url)
            XCTAssertEqual(scanner.scan(at: now.addingTimeInterval(4)).runningCount, 1)
        }
    }

    func testDiscoveryRecoversShortTaskThatFinishedBetweenDirectoryScans() throws {
        try withLocalScanner { scanner, root, now in
            _ = scanner.scan(at: now)
            let url = root.appendingPathComponent("short.jsonl")
            let timestamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(2))
            try (metadata(source: "cli") + event("task_started") + event("task_complete", timestamp: timestamp)).write(to: url)
            // The file list is cached, rather than enumerated again at one second.
            XCTAssertTrue(scanner.scan(at: now.addingTimeInterval(1)).completions.isEmpty)
            _ = scanner.scan(at: now.addingTimeInterval(3))
            let discovered = scanner.scan(at: now.addingTimeInterval(5))
            XCTAssertEqual(discovered.runningCount, 0)
            XCTAssertEqual(discovered.completions, ["local:short.jsonl:a"])
            XCTAssertEqual(discovered.confirmedThrough, now.addingTimeInterval(5))
            XCTAssertTrue(scanner.scan(at: now.addingTimeInterval(6)).completions.isEmpty)
        }
    }

    func testActiveSessionRemainsTrackedWhenNewerFilesDisplaceIt() throws {
        try withLocalScanner { scanner, root, now in
            let active = root.appendingPathComponent("active.jsonl")
            try (metadata(source: "cli") + event("task_started")).write(to: active)
            XCTAssertEqual(scanner.scan(at: now).runningCount, 1)
            for index in 0..<12 {
                let url = root.appendingPathComponent("new-\(index).jsonl")
                try (metadata(source: "cli") + event("task_complete")).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(2)], ofItemAtPath: url.path)
            }
            XCTAssertEqual(scanner.scan(at: now.addingTimeInterval(5)).runningCount, 1)
            try append(event("task_complete"), to: active)
            let finished = scanner.scan(at: now.addingTimeInterval(6))
            XCTAssertEqual(finished.runningCount, 0)
            XCTAssertEqual(finished.completions, ["local:active.jsonl:a"])
        }
    }

    func testLocalScannerRecoversAfterLogTruncation() throws {
        try withLocalScanner { scanner, root, now in
            let url = root.appendingPathComponent("truncated.jsonl")
            try (metadata(source: "cli") + event("task_started") + Data(repeating: 32, count: 200)).write(to: url)
            XCTAssertEqual(scanner.scan(at: now).runningCount, 1)
            try (metadata(source: "cli") + event("task_started", turn: "b")).write(to: url)
            XCTAssertEqual(scanner.scan(at: now.addingTimeInterval(1)).runningCount, 1)
            try append(event("task_complete", turn: "b"), to: url)
            let finished = scanner.scan(at: now.addingTimeInterval(2))
            XCTAssertEqual(finished.runningCount, 0)
            XCTAssertEqual(finished.completions, ["local:truncated.jsonl:b"])
        }
    }

    func testDelayedDiscoveryPreventsCompletionWhileANewTaskIsRunning() throws {
        try withLocalScanner { scanner, root, now in
            let url = root.appendingPathComponent("first.jsonl")
            try (metadata(source: "cli") + event("task_started")).write(to: url)
            _ = scanner.scan(at: now)
            try append(event("task_complete"), to: url)
            let finished = scanner.scan(at: now.addingTimeInterval(1))
            var gate = CodexTaskCompletionGate()
            _ = gate.update(events: finished.completions, isRunning: false, isReliable: finished.reliable,
                            confirmedThrough: finished.confirmedThrough, now: now.addingTimeInterval(1))
            try (metadata(source: "cli") + event("task_started", turn: "b")).write(to: root.appendingPathComponent("second.jsonl"))
            let discovered = scanner.scan(at: now.addingTimeInterval(6))
            XCTAssertEqual(discovered.runningCount, 1)
            XCTAssertTrue(gate.update(events: discovered.completions, isRunning: discovered.runningCount > 0,
                                      isReliable: discovered.reliable, confirmedThrough: discovered.confirmedThrough,
                                      now: now.addingTimeInterval(6)).isEmpty)
        }
    }

    func testMissingActiveLogDoesNotProduceCompletion() throws {
        try withLocalScanner { scanner, root, now in
            let url = root.appendingPathComponent("deleted.jsonl")
            try (metadata(source: "cli") + event("task_started")).write(to: url)
            _ = scanner.scan(at: now)
            try FileManager.default.removeItem(at: url)
            let missing = scanner.scan(at: now.addingTimeInterval(1))
            XCTAssertFalse(missing.reliable)
            XCTAssertTrue(missing.completions.isEmpty)
        }
    }

    func testDirectoryFailureAtStartupDoesNotReplayHistoryAfterRecovery() throws {
        try withLocalScanner { scanner, root, now in
            try FileManager.default.removeItem(at: root)
            try Data("not a directory".utf8).write(to: root)
            let failed = scanner.scan(at: now)
            XCTAssertFalse(failed.reliable)
            XCTAssertTrue(failed.completions.isEmpty)
            try FileManager.default.removeItem(at: root)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try (metadata(source: "cli") + event("task_complete")).write(to: root.appendingPathComponent("history.jsonl"))
            let recovered = scanner.scan(at: now.addingTimeInterval(5))
            XCTAssertTrue(recovered.reliable)
            XCTAssertEqual(recovered.runningCount, 0)
            XCTAssertTrue(recovered.completions.isEmpty)
        }
    }

    private func metadata(source: Any, forked: Bool = false) throws -> Data {
        var payload: [String: Any] = ["source": source]
        if forked { payload["forked_from_id"] = "parent-chat" }
        return try JSONSerialization.data(withJSONObject: ["type": "session_meta", "payload": payload]) + Data([0x0A])
    }

    func testInternalGuardianAndDelegatedAgentSessionsAreExcluded() throws {
        XCTAssertEqual(CodexTaskSessionMetadata.isMainSession(header: try metadata(source: ["subagent": ["other": "guardian"]])), false)
        XCTAssertEqual(CodexTaskSessionMetadata.isMainSession(header: try metadata(source: ["subagent": ["thread_spawn": ["parent_thread_id": "chat"]]])), false)
        XCTAssertEqual(CodexTaskSessionMetadata.isMainSession(header: try metadata(source: "subagent")), false)
        XCTAssertEqual(CodexTaskSessionMetadata.isMainSession(header: try metadata(source: "vscode", forked: true)), true)
        XCTAssertEqual(CodexTaskSessionMetadata.isMainSession(header: try metadata(source: "cli")), true)
        XCTAssertNil(CodexTaskSessionMetadata.isMainSession(header: Data("partial metadata".utf8)))
    }

    func testCompletionWaitsForStableIdleAndDoesNotReplay() {
        var gate = CodexTaskCompletionGate()
        let now = Date()
        XCTAssertTrue(gate.update(events: ["done"], isRunning: false, isReliable: true, confirmedThrough: now, now: now).isEmpty)
        XCTAssertTrue(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(4), now: now.addingTimeInterval(4)).isEmpty)
        XCTAssertEqual(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(5), now: now.addingTimeInterval(5)), ["done"])
        XCTAssertTrue(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(6), now: now.addingTimeInterval(6)).isEmpty)
    }

    func testOneChatFinishingWhileAnotherRunsDoesNotNotify() {
        var gate = CodexTaskCompletionGate()
        let now = Date()
        XCTAssertTrue(gate.update(events: ["chat-a"], isRunning: true, isReliable: true, confirmedThrough: now, now: now).isEmpty)
        // The remaining task aborting/expiring must not revive chat-a's finish.
        XCTAssertTrue(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(10), now: now.addingTimeInterval(10)).isEmpty)
    }

    func testImmediateContinuationCancelsCompletionCandidate() {
        var gate = CodexTaskCompletionGate()
        let now = Date()
        _ = gate.update(events: ["first-turn"], isRunning: false, isReliable: true, confirmedThrough: now, now: now)
        _ = gate.update(events: [], isRunning: true, isReliable: true, confirmedThrough: now, now: now.addingTimeInterval(2))
        XCTAssertTrue(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(10), now: now.addingTimeInterval(10)).isEmpty)
        _ = gate.update(events: ["final-turn"], isRunning: false, isReliable: true, confirmedThrough: now, now: now.addingTimeInterval(11))
        XCTAssertEqual(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(16), now: now.addingTimeInterval(16)), ["final-turn"])
    }

    func testRemoteMustConfirmIdleAfterLocalCompletion() {
        var gate = CodexTaskCompletionGate()
        let now = Date()
        _ = gate.update(events: ["done"], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(-1), now: now)
        XCTAssertTrue(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(-1), now: now.addingTimeInterval(6)).isEmpty)
        XCTAssertEqual(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(2), now: now.addingTimeInterval(7)), ["done"])
    }

    func testSSHFailureAndInactivityCannotEmitPendingCompletion() {
        var gate = CodexTaskCompletionGate()
        let now = Date()
        _ = gate.update(events: ["done"], isRunning: false, isReliable: true, confirmedThrough: now, now: now)
        XCTAssertTrue(gate.update(events: [], isRunning: false, isReliable: false, confirmedThrough: now, now: now.addingTimeInterval(6)).isEmpty)
        XCTAssertTrue(gate.update(events: [], isRunning: false, isReliable: true, confirmedThrough: now.addingTimeInterval(10), now: now.addingTimeInterval(10)).isEmpty)
    }

    @MainActor
    func testRemoteScannerFiltersHelpersBeforeSelectingRecentMainSessions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main.jsonl")
        try (metadata(source: "vscode") + event("task_started")).write(to: main)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-20)], ofItemAtPath: main.path)
        for index in 0..<12 {
            let helper = root.appendingPathComponent("helper-\(index).jsonl")
            try (metadata(source: ["subagent": ["other": "guardian"]]) + event("task_started") + event("task_complete", timestamp: ISO8601DateFormatter().string(from: Date()))).write(to: helper)
        }
        let script = CodexTaskObserver.remoteScanScript.replacingOccurrences(
            of: "root = Path.home() / \".codex/sessions\"",
            with: "import os\nroot = Path(os.environ[\"ATOLL_TEST_SESSION_ROOT\"])")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script]
        var environment = ProcessInfo.processInfo.environment
        environment["ATOLL_TEST_SESSION_ROOT"] = root.path
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as? [String: Any])
        XCTAssertEqual(snapshot["count"] as? Int, 1)
        XCTAssertEqual(snapshot["completions"] as? [String], [])
        XCTAssertEqual(snapshot["reliable"] as? Bool, true)
    }

    private func event(_ type: String, turn: String = "a", timestamp: String = "2026-10-06T09:00:00.000Z") -> Data {
        Data("{\"type\":\"event_msg\",\"timestamp\":\"\(timestamp)\",\"payload\":{\"type\":\"\(type)\",\"turn_id\":\"\(turn)\"}}\n".utf8)
    }

    func testRecoversAnAlreadyRunningLargeSession() {
        var state = CodexTaskLogState()
        XCTAssertEqual(state.append(event("item_completed"), recovering: true), 0)
        XCTAssertTrue(state.isRunning)
        XCTAssertEqual(state.append(event("task_complete")), 1)
        XCTAssertFalse(state.isRunning)
    }

    func testKeepsPartialJSONUntilNextPoll() {
        var state = CodexTaskLogState()
        let record = event("task_started")
        let split = record.count / 2
        XCTAssertEqual(state.append(record.prefix(split)), 0)
        XCTAssertFalse(state.isRunning)
        XCTAssertEqual(state.append(record.suffix(record.count - split)), 0)
        XCTAssertTrue(state.isRunning)
    }

    func testFinishAndRestartInOnePollStillNotifies() {
        var state = CodexTaskLogState()
        _ = state.append(event("task_started"))
        XCTAssertEqual(state.append(event("task_complete") + event("task_started", turn: "b")), 1)
        XCTAssertEqual(state.completedEventIDs, ["a"])
        XCTAssertTrue(state.isRunning)
        XCTAssertEqual(state.append(event("task_complete", turn: "a")), 0)
        XCTAssertTrue(state.completedEventIDs.isEmpty)
        XCTAssertTrue(state.isRunning)
    }

    func testCancellationAndInactivityDoNotNotify() {
        var state = CodexTaskLogState()
        _ = state.append(event("task_started"))
        XCTAssertEqual(state.append(event("turn_aborted")), 0)
        XCTAssertFalse(state.isRunning)
        _ = state.append(event("task_started", turn: "b"))
        state.expire()
        XCTAssertFalse(state.isRunning)
    }

    func testQuotedLifecycleInToolOutputIsIgnored() {
        var state = CodexTaskLogState()
        let output = Data("{\"type\":\"response_item\",\"payload\":{\"type\":\"task_started\"}}\n".utf8)
        XCTAssertEqual(state.append(output), 0)
        XCTAssertFalse(state.isRunning)
    }

    func testRecoveryDoesNotReplayOldCompletionsOrDuplicateThem() {
        var state = CodexTaskLogState()
        let since = ISO8601DateFormatter().date(from: "2026-10-06T09:01:00Z")!
        XCTAssertEqual(state.append(event("task_complete"), recovering: true, completedSince: since), 0)
        XCTAssertEqual(state.append(event("item_completed"), recovering: true), 0)
        XCTAssertFalse(state.isRunning)
        XCTAssertEqual(state.append(event("task_complete")), 0)
        XCTAssertEqual(state.append(event("task_started", turn: "b") + event("task_complete", turn: "b", timestamp: "2026-10-06T09:02:00.000Z"), recovering: true, completedSince: since), 1)
    }
    func testStatusBadgeClearsPhysicalCameraOnBothNotchWidths() {
        for width: CGFloat in [179, 230, 300] {
            let size = CodexTaskIndicatorLayout.reservedSize(from: CGSize(width: width, height: 32), isVisible: true)
            let rightEdge = size.width / 2 - CodexTaskIndicatorLayout.outerPadding
            let badgeLeftEdge = rightEdge - CodexTaskIndicatorLayout.badgeWidth
            XCTAssertGreaterThan(badgeLeftEdge, width / 2)
            XCTAssertEqual(size.height, 32)
        }
    }

    func testHiddenIndicatorDoesNotReserveSpace() {
        let original = CGSize(width: 230, height: 32)
        XCTAssertEqual(CodexTaskIndicatorLayout.reservedSize(from: original, isVisible: false), original)
    }

    func testExternalAndBuiltInDisplaysKeepIndependentStatusBudgets() {
        let builtIn = CGSize(width: 179, height: 32)
        let external = CGSize(width: 230, height: 28)
        let closedExternal = CodexTaskIndicatorLayout.reservedSize(from: external, isVisible: true)
        let openBuiltIn = CodexTaskIndicatorLayout.reservedSize(from: builtIn, isVisible: false)
        XCTAssertEqual(openBuiltIn, builtIn)
        XCTAssertEqual(closedExternal.width, 310)
        XCTAssertEqual(closedExternal.height, 28)
    }

}
