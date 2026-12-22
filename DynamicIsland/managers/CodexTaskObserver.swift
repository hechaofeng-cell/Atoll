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

import AppKit
import Foundation
import SwiftUI
import Defaults

/// Watches Codex CLI/Desktop session logs and reports whether a task is
/// currently running.
///
/// Codex writes every session turn to
/// `~/.codex/sessions/<year>/<month>/<day>/rollout-*.jsonl`. A turn opens
/// with a `task_started` event and closes with `task_complete`, so the two
/// give an exact running/idle edge -- no polling of process tables, no
/// accessibility permissions, and it works for both the CLI and the desktop
/// app (they share the same session directory).
///
/// Known logs are read incrementally each second on a utility queue. Discovery
/// of new logs is cached for five seconds instead of walking history every tick.
@MainActor
final class CodexTaskObserver: ObservableObject {
    static let shared = CodexTaskObserver()

    // MARK: - Published state

    @Published private(set) var isTaskRunning = false

    /// Number of Codex tasks believed to be running right now (local sessions
    /// + remote hosts). Drives the multi-dot indicator — one dot per task.
    @Published private(set) var runningTaskCount = 0

    /// True for a short window after a task finishes, so the notch can play a
    /// completion flourish before the indicator disappears.
    @Published private(set) var isCompletionFlashing = false

    /// Bumped on every completion so views can key an animation off it.
    @Published private(set) var completionToken = 0

    /// Whether the indicator should occupy the notch at all.
    var isIndicatorVisible: Bool { isTaskRunning || isCompletionFlashing }

    // MARK: - Tunables

    private static let pollInterval: TimeInterval = 1.0
    private static let completionFlashDuration: TimeInterval = 3.0

    /// How old the daemon's snapshot may be before we stop trusting it.
    nonisolated private static let daemonStaleTimeout: TimeInterval = 15

    /// SSH polling is expensive; use elapsed time so slow local scans do not change its cadence.
    private static let remotePollInterval: TimeInterval = 10
    nonisolated private static let sshTimeoutSeconds: TimeInterval = 9

    // MARK: - Internals

    private let root: URL
    private var timer: Timer?
    private var isStarted = false
    private var isPausedForSleep = false
    private var sleepObservers: [NSObjectProtocol] = []
    private var flashResetTask: Task<Void, Never>?
    private var isScanning = false
    private let scanQueue = DispatchQueue(label: "com.atoll.codex-task-scanner", qos: .utility)
    private var localScanner: CodexTaskLocalScanner?
    private var monitoringGeneration = UUID()

    // Remote (SSH) state
    private var lastRemoteScanAt = Date.distantPast
    /// Number of tasks running across all remote hosts (one per actively
    /// written session file). Zero when no host reports activity.
    private var remoteTaskCount = 0
    private var isRemoteScanInFlight = false

    private struct RemoteSnapshot: Sendable {
        let count: Int
        let completions: Set<String>
        let observedAt: Date
        let reliable: Bool
        var updatedAt = Date()
    }
    private var remoteSnapshots: [String: RemoteSnapshot] = [:]
    private var remoteCompletionPending = false
    private var deferredLocalCompletionPending = false
    private var pendingNotificationEventIDs: Set<String> = []
    private var completionGate = CodexTaskCompletionGate()

    private init() {
        self.root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions")
    }

    // MARK: - Lifecycle

    func syncMonitoring() {
        if Defaults[.showCodexTaskIndicator] || Defaults[.codexTaskCompletionSound]
            || Defaults[.codexWatchNotifications] || Defaults[.codexDesktopNotifications] {
            start()
        } else if isStarted {
            stop()
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        isPausedForSleep = false
        monitoringGeneration = UUID()
        localScanner = CodexTaskLocalScanner(root: root)
        lastRemoteScanAt = Date()
        installSleepObservers()
        schedulePollingTimer()
        // Run one immediately so a task started before launch is picked up.
        tick()
    }

    func stop() {
        isStarted = false
        isPausedForSleep = false
        removeSleepObservers()
        timer?.invalidate()
        timer = nil
        flashResetTask?.cancel()
        flashResetTask = nil
        monitoringGeneration = UUID()
        localScanner = nil
        isScanning = false
        isRemoteScanInFlight = false
        if isTaskRunning { isTaskRunning = false }
        if isCompletionFlashing { isCompletionFlashing = false }
        if runningTaskCount != 0 { runningTaskCount = 0 }
        remoteSnapshots.removeAll()
        remoteCompletionPending = false
        deferredLocalCompletionPending = false
        pendingNotificationEventIDs.removeAll()
        remoteTaskCount = 0
        completionGate.reset()
    }

    private func schedulePollingTimer() {
        timer?.invalidate()
        let pollingTimer = Timer(
            timeInterval: Self.pollInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer = pollingTimer
        RunLoop.main.add(pollingTimer, forMode: .common)
    }

    private func installSleepObservers() {
        guard sleepObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification
        ]
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification
        ]
        for name in sleepNames {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.pauseForSleep() }
            }
            sleepObservers.append(token)
        }
        for name in wakeNames {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.resumeFromSleep() }
            }
            sleepObservers.append(token)
        }
    }

    private func removeSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for token in sleepObservers {
            nc.removeObserver(token)
        }
        sleepObservers.removeAll()
    }

    private func pauseForSleep() {
        guard isStarted, !isPausedForSleep else { return }
        isPausedForSleep = true
        timer?.invalidate()
        timer = nil
    }

    private func resumeFromSleep() {
        guard isStarted, isPausedForSleep else { return }
        isPausedForSleep = false
        schedulePollingTimer()
        tick()
    }

    // MARK: - Scanning

    private func tick() {
        guard isStarted, !isPausedForSleep, timer != nil else { return }
        let now = Date()
        if now.timeIntervalSince(lastRemoteScanAt) >= Self.remotePollInterval {
            scheduleRemoteScanIfNeeded()
        }
        // Never queue a second scan behind a slow disk read.
        guard !isScanning, let scanner = localScanner else { return }
        isScanning = true
        let generation = monitoringGeneration
        scanQueue.async { [weak self] in
            let snapshot = scanner.scan()
            let daemon = Self.readDaemonStatus()
            Task { @MainActor in
                guard let self, self.monitoringGeneration == generation else { return }
                self.isScanning = false
                if self.isPausedForSleep {
                    if !snapshot.completions.isEmpty {
                        self.pendingNotificationEventIDs.formUnion(snapshot.completions)
                        self.deferredLocalCompletionPending = true
                    }
                    return
                }
                guard self.isStarted else { return }
                self.applyLocalSnapshot(snapshot, daemon: daemon)
            }
        }
    }

    private func applyLocalSnapshot(_ local: CodexTaskLocalScanner.Snapshot, daemon: DaemonStatus?) {
        let now = Date()
        let configuredHosts = Set(remoteHostList())
        remoteSnapshots = remoteSnapshots.filter { configuredHosts.contains($0.key) && now.timeIntervalSince($0.value.updatedAt) < 30 }
        remoteTaskCount = remoteSnapshots.values.reduce(0) { $0 + $1.count }
        let daemonCount = (daemon?.running == true && local.runningCount == 0 && remoteTaskCount == 0) ? 1 : 0
        let total = local.runningCount + remoteTaskCount + daemonCount
        let remoteCompleted = remoteCompletionPending
        remoteCompletionPending = false
        let deferredLocalCompleted = deferredLocalCompletionPending
        deferredLocalCompletionPending = false
        let notificationEventIDs = pendingNotificationEventIDs.union(local.completions)
        pendingNotificationEventIDs.removeAll()
        if runningTaskCount != total { runningTaskCount = total }
        if isTaskRunning != (total > 0) { isTaskRunning = total > 0 }

        // Never notify for a helper, an intermediate finish while another main
        // chat is running, or an idle guess after loss of SSH/log access.
        let remoteReliable = configuredHosts.allSatisfy { host in
            guard let snapshot = remoteSnapshots[host] else { return false }
            return snapshot.reliable && now.timeIntervalSince(snapshot.observedAt) <= 15
        }
        let confirmedThrough = min(local.confirmedThrough, remoteSnapshots.values.map(\.observedAt).min() ?? now)
        let finished = completionGate.update(
            events: (!local.completions.isEmpty || remoteCompleted || deferredLocalCompleted) ? notificationEventIDs : [],
            isRunning: total > 0, isReliable: local.reliable && remoteReliable,
            confirmedThrough: confirmedThrough, now: now
        )
        if !finished.isEmpty { markCompleted(eventIDs: finished) }
    }

    private func markCompleted(eventIDs: Set<String>) {
        isCompletionFlashing = true
        completionToken += 1
        playCompletionChimeIfEnabled()
        if Defaults[.codexDesktopNotifications] { postDesktopCompletionNotification() }
        CodexWatchNotificationService.shared.notifyCompletion(eventIDs: eventIDs)

        flashResetTask?.cancel()
        let duration = Self.completionFlashDuration
        flashResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.isCompletionFlashing = false }
        }
    }

    // MARK: - Daemon status file

    /// Status published by `codex-status-daemon.py` (local + remote merged).
    private struct DaemonStatus {
        let running: Bool
        let source: String
        let updatedAt: TimeInterval
    }

    /// Reads `~/.codex-task-status.json`. Returns nil when the daemon is not
    /// running or the file has gone stale, so we fall back to local scanning.
    nonisolated private static func readDaemonStatus() -> DaemonStatus? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex-task-status.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let running = object["running"] as? Bool,
              let updatedAt = object["updated_at"] as? TimeInterval
        else { return nil }

        // Daemon gone (crashed / not started): stop trusting the snapshot.
        let age = Date().timeIntervalSince1970 - updatedAt
        guard age < Self.daemonStaleTimeout else { return nil }

        return DaemonStatus(
            running: running,
            source: (object["source"] as? String) ?? "unknown",
            updatedAt: updatedAt
        )
    }

    // MARK: - Remote (SSH) scanning

    /// Decode real event records so quoted task names in tool output cannot
    /// masquerade as lifecycle changes. Completion identities survive polling.
    nonisolated static let remoteScanScript = """
    import json, time
    from datetime import datetime
    from pathlib import Path
    root = Path.home() / ".codex/sessions"
    reliable = root.is_dir()
    files = []
    for p in sorted(root.rglob("*.jsonl"), key=lambda p: p.stat().st_mtime, reverse=True):
        try:
            with p.open("rb") as fh:
                meta = json.loads(fh.readline())
            if meta.get("type") != "session_meta":
                continue
            source = meta.get("payload", {}).get("source")
            if source == "subagent" or (isinstance(source, dict) and "subagent" in source):
                continue
        except (OSError, ValueError, UnicodeDecodeError):
            reliable = False
            continue
        files.append(p)
        if len(files) >= 10:
            break
    count = 0
    completions = []
    for p in files:
        try:
            st = p.stat()
            with p.open("rb") as fh:
                fh.seek(max(0, st.st_size - 262144))
                lines = fh.read().splitlines()
        except OSError:
            reliable = False
            continue
        running = False
        closed_turn = None
        active_turn = None
        for line in lines:
            try:
                obj = json.loads(line)
            except (ValueError, UnicodeDecodeError):
                continue
            if obj.get("type") != "event_msg":
                continue
            payload = obj.get("payload", {})
            kind = payload.get("type")
            turn = payload.get("turn_id")
            if kind == "task_started":
                running = True
                active_turn = turn
            elif kind in ("task_complete", "task_completed", "turn_aborted", "task_aborted"):
                if active_turn and turn and active_turn != turn:
                    continue
                running = False
                active_turn = None
                closed_turn = turn
                if kind in ("task_complete", "task_completed"):
                    timestamp = obj.get("timestamp", "")
                    try:
                        age = time.time() - datetime.fromisoformat(timestamp.replace("Z", "+00:00")).timestamp()
                    except ValueError:
                        continue
                    if 0 <= age <= 30:
                        completions.append(p.name + ":" + str(turn) + ":" + timestamp)
            elif kind in ("item_completed", "agent_message", "agent_reasoning") and turn and turn != closed_turn:
                running = True
                active_turn = turn
        if running and time.time() - st.st_mtime <= 1800:
            count += 1
    print(json.dumps({"running": count > 0, "count": count, "completions": completions, "reliable": reliable}))
    """

    private func remoteHostList() -> [String] {
        Defaults[.codexRemoteHosts]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func scheduleRemoteScanIfNeeded() {
        let hosts = remoteHostList()
        guard !hosts.isEmpty, !isRemoteScanInFlight else { return }
        isRemoteScanInFlight = true
        lastRemoteScanAt = Date()
        let generation = monitoringGeneration

        // Off the main actor: SSH can hang, and the notch must not stutter.
        // Hop back with `Task { @MainActor }` rather than touching isolated
        // state from the background queue.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var snapshots: [String: RemoteSnapshot] = [:]
            for host in hosts {
                if let snapshot = Self.runRemoteScan(host: host) { snapshots[host] = snapshot }
            }
            Task { @MainActor in
                guard let self, self.monitoringGeneration == generation else { return }
                self.isRemoteScanInFlight = false
                guard self.isStarted else { return }
                for (host, snapshot) in snapshots {
                    if let previous = self.remoteSnapshots[host],
                       !snapshot.completions.subtracting(previous.completions).isEmpty {
                        self.remoteCompletionPending = true
                        self.pendingNotificationEventIDs.formUnion(snapshot.completions.subtracting(previous.completions).map { "remote:\(host):\($0)" })
                    }
                    self.remoteSnapshots[host] = snapshot
                }
            }
        }
    }

    /// Failed scans preserve the last short-lived snapshot and never signal a finish.
    nonisolated private static func runRemoteScan(host: String) -> RemoteSnapshot? {
        let observedAt = Date()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", host, "python3 -"]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe.fileHandleForReading
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        // Retain the reader only in SSH so an early exit is visible as EPIPE.
        try? stdinPipe.fileHandleForReading.close()
        guard SubprocessInputWriter.write(Data(remoteScanScript.utf8), to: stdinPipe.fileHandleForWriting) else {
            if process.isRunning { process.terminate() }
            return nil
        }
        if finished.wait(timeout: .now() + sshTimeoutSeconds) == .timedOut {
            if process.isRunning { process.terminate() }
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let count = object["count"] as? Int else { continue }
            return RemoteSnapshot(count: max(0, count), completions: Set(object["completions"] as? [String] ?? []), observedAt: observedAt, reliable: object["reliable"] as? Bool ?? false)
        }
        return nil
    }

    // MARK: - Completion chime

    private func playCompletionChimeIfEnabled() {
        guard Defaults[.codexTaskCompletionSound] else { return }
        let sound = "/System/Library/Sounds/Glass.aiff"
        guard FileManager.default.fileExists(atPath: sound) else { return }
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            process.arguments = [sound]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
        }
    }

    private func postDesktopCompletionNotification() {
        let candidates = [
            "/opt/homebrew/bin/terminal-notifier",
            "/usr/local/bin/terminal-notifier"
        ]
        guard let notifierPath = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: notifierPath)
            process.arguments = [
                "-title", "Codex",
                "-message", "任务完成",
                "-group", "atoll-codex-complete"
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
        }
    }
}
