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

import Foundation
import SwiftUI
import Defaults

struct DayUsage: Identifiable, Sendable {
    var id: Date { date }
    let date: Date
    var sessions = 0
    var turns = 0
    var seconds = 0
    var inputTokens = 0
    var outputTokens = 0
    var cachedInputTokens = 0
    var tokenRecords = 0
    var totalTokens: Int { inputTokens + outputTokens }
    var hasActivity: Bool { sessions > 0 || turns > 0 || totalTokens > 0 }
    var hasTokenUsage: Bool { tokenRecords > 0 }

    mutating func merge(_ other: DayUsage) {
        sessions += other.sessions
        turns += other.turns
        seconds += other.seconds
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        cachedInputTokens += other.cachedInputTokens
        tokenRecords += other.tokenRecords
    }
}

struct CodexQuotaWindow: Sendable {
    let minutes: Int
    let usedPercent: Double
    let resetsAt: Date?
    var label: String {
        if minutes >= 10080 { return "周配额" }
        if minutes > 0 { return "\(minutes / 60) 小时配额" }
        return "当前配额"
    }
}

struct CodexLogQuota: Sendable {
    let timestamp: Date
    let windows: [CodexQuotaWindow]
}

/// Per-file accumulator: timestamps determine the day, while cumulative token
/// deltas prevent repeated rate-limit/token-count records from inflating usage.
struct CodexDailyUsageAccumulator {
    private(set) var days: [Date: DayUsage] = [:]
    private(set) var quota: CodexLogQuota?
    let calendar: Calendar
    private var touchedDays: Set<Date> = []
    private var previousTokens: [String: Int]?
    private var completedTurns: Set<String> = []
    private var starts: [String: Date] = [:]
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func timestamp(_ raw: String) -> Date? {
        fractional.date(from: raw) ?? plain.date(from: raw)
    }

    mutating func consume(_ line: String) {
        guard line.contains("event_msg"),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              object["type"] as? String == "event_msg",
              let payload = object["payload"] as? [String: Any],
              let type = payload["type"] as? String,
              let rawDate = object["timestamp"] as? String,
              let date = Self.timestamp(rawDate) else { return }
        guard ["task_started", "task_complete", "task_completed", "token_count", "user_message", "agent_message", "item_completed"].contains(type) else { return }
        let day = calendar.startOfDay(for: date)
        var usage = days[day] ?? DayUsage(date: day)
        if touchedDays.insert(day).inserted { usage.sessions += 1 }
        let turn = payload["turn_id"] as? String ?? "legacy"
        if type == "task_started" { starts[turn] = date }
        if type == "task_complete" || type == "task_completed" {
            let identity = payload["turn_id"] as? String ?? rawDate
            if completedTurns.insert(identity).inserted {
                usage.turns += 1
                let duration = (payload["duration_ms"] as? Double).map { max(0, Int($0 / 1000)) }
                    ?? starts[turn].map { max(0, Int(date.timeIntervalSince($0))) } ?? 0
                usage.seconds += duration
                starts.removeValue(forKey: turn)
            }
        }
        if type == "token_count" {
            if let info = payload["info"] as? [String: Any] {
                let cumulative = info["total_token_usage"] as? [String: Int]
                let last = info["last_token_usage"] as? [String: Int]
                if let counters = cumulative ?? last {
                    let rolledBack = cumulative != nil && previousTokens != nil
                        && (counters["input_tokens", default: 0] + counters["output_tokens", default: 0])
                            < (previousTokens!["input_tokens", default: 0] + previousTokens!["output_tokens", default: 0])
                    func delta(_ key: String) -> Int {
                        let value = max(0, counters[key, default: 0])
                        guard cumulative != nil, let previousTokens, !rolledBack else { return value }
                        return max(0, value - previousTokens[key, default: 0])
                    }
                    let input = delta("input_tokens") + delta("cache_write_input_tokens")
                    usage.inputTokens += input
                    usage.outputTokens += delta("output_tokens")
                    usage.cachedInputTokens += min(input, delta("cached_input_tokens"))
                    usage.tokenRecords += 1
                    if cumulative != nil { previousTokens = counters }
                }
            }
            if let limits = payload["rate_limits"] as? [String: Any] {
                let windows = ["primary", "secondary"].compactMap { key -> CodexQuotaWindow? in
                    guard let window = limits[key] as? [String: Any], let used = window["used_percent"] as? Double else { return nil }
                    return CodexQuotaWindow(
                        minutes: window["window_minutes"] as? Int ?? 0,
                        usedPercent: min(100, max(0, used)),
                        resetsAt: (window["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
                    )
                }
                if !windows.isEmpty, date >= (quota?.timestamp ?? .distantPast) {
                    quota = CodexLogQuota(timestamp: date, windows: windows)
                }
            }
        }
        days[day] = usage
    }
}

@MainActor
final class CodexUsageStore: ObservableObject {
    static let shared = CodexUsageStore()
    @Published private(set) var days: [Date: DayUsage] = [:]
    @Published private(set) var logQuota: CodexLogQuota?
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    private var remoteDays: [String: [Date: DayUsage]] = [:]
    private let localFileCache = CodexUsageFileCache()
    private var lastRefresh = Date.distantPast
    nonisolated static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()
    private init() {}

    func reload(force: Bool = false) {
        guard !isLoading, force || Date().timeIntervalSince(lastRefresh) >= 30 else { return }
        isLoading = true
        lastError = nil
        lastRefresh = Date()
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        let hosts = Defaults[.codexRemoteHosts].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let cachedRemote = remoteDays.filter { hosts.contains($0.key) }
        let localFileCache = localFileCache
        Task.detached(priority: .userInitiated) { [weak self] in
            let local = CodexUsageScanner.scanLocal(root: root, cache: localFileCache)
            var snapshots = cachedRemote
            var failures: [String] = []
            for host in hosts {
                if let remote = CodexUsageScanner.scanRemote(host: host) { snapshots[host] = remote }
                else { failures.append(host) }
            }
            var merged = local.days
            for snapshot in snapshots.values {
                for (day, usage) in snapshot {
                    var total = merged[day] ?? DayUsage(date: day)
                    total.merge(usage)
                    merged[day] = total
                }
            }
            let finalDays = merged
            let finalSnapshots = snapshots
            let error = failures.isEmpty ? nil : "远程暂未更新：" + failures.joined(separator: ", ")
            await MainActor.run { [weak self] in
                self?.days = finalDays
                self?.logQuota = local.quota
                self?.remoteDays = finalSnapshots
                self?.lastError = error
                self?.isLoading = false
            }
        }
    }

    func monthCells(for month: Date) -> [Date?] {
        guard let first = Self.calendar.date(from: Self.calendar.dateComponents([.year, .month], from: month)) else { return [] }
        let leading = Self.calendar.component(.weekday, from: first) - 1
        let count = Self.calendar.range(of: .day, in: .month, for: first)?.count ?? 0
        var cells: [Date?] = Array(repeating: nil, count: leading)
        for d in 0..<count { cells.append(Self.calendar.date(byAdding: .day, value: d, to: first)) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    func usage(for date: Date) -> DayUsage? { days[Self.calendar.startOfDay(for: date)] }

    func monthSummary(for month: Date) -> DayUsage {
        var total = DayUsage(date: month)
        for date in monthCells(for: month).compactMap({ $0 }) {
            if let usage = usage(for: date) { total.merge(usage) }
        }
        return total
    }
}

/// Stores summaries, never raw logs. Access is serialized across complete scans.
/// Entries disappear with their files; admission is capped to bound memory.
final class CodexUsageFileCache: @unchecked Sendable {
    fileprivate struct Stamp: Equatable {
        let size: Int?
        let modified: Date?
        let changed: Date?
        let identity: NSObject?

        init(_ values: URLResourceValues) {
            size = values.fileSize
            modified = values.contentModificationDate
            changed = values.attributeModificationDate
            identity = values.fileResourceIdentifier as? NSObject
        }
    }
    fileprivate struct Entry {
        let stamp: Stamp
        let days: [Date: DayUsage]
        let quota: CodexLogQuota?
    }
    fileprivate let lock = NSLock()
    fileprivate var entries: [String: Entry] = [:]
    fileprivate let capacity: Int
    fileprivate let maxCachedDays: Int

    init(capacity: Int = 4096, maxCachedDays: Int = 32768) {
        self.capacity = max(0, capacity)
        self.maxCachedDays = max(0, maxCachedDays)
    }
}

enum CodexUsageScanner {
    static func scanLocal(root: URL) -> (days: [Date: DayUsage], quota: CodexLogQuota?) {
        scanLocal(root: root, cache: nil)
    }

    static func scanLocal(
        root: URL, cache: CodexUsageFileCache?,
        readFile: (URL) -> (days: [Date: DayUsage], quota: CodexLogQuota?, complete: Bool)? = readLocalFile
    ) -> (days: [Date: DayUsage], quota: CodexLogQuota?) {
        cache?.lock.lock()
        defer { cache?.lock.unlock() }
        var result: [Date: DayUsage] = [:]
        var quota: CodexLogQuota?
        var cachedDays = cache?.entries.values.reduce(0) { $0 + $1.days.count } ?? 0
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey, .fileResourceIdentifierKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: cache == nil ? nil : Array(keys), options: [.skipsHiddenFiles]) else {
            cache?.entries.removeAll()
            return (result, quota)
        }
        var existingPaths: Set<String> = []
        for case let url as URL in files where url.pathExtension == "jsonl" {
            let path = url.path
            existingPaths.insert(path)
            let stamp = cache == nil ? nil : (try? url.resourceValues(forKeys: keys)).map(CodexUsageFileCache.Stamp.init)
            let days: [Date: DayUsage]
            let fileQuota: CodexLogQuota?
            if let stamp, let entry = cache?.entries[path], entry.stamp == stamp {
                days = entry.days
                fileQuota = entry.quota
            } else {
                if let removed = cache?.entries.removeValue(forKey: path) { cachedDays -= removed.days.count }
                guard let snapshot = readFile(url) else { continue }
                days = snapshot.days
                fileQuota = snapshot.quota
                // A log may be appended while being read. Recheck a fresh URL so
                // a partial/changed read is never treated as an unchanged file.
                if let cache, let stamp, stamp.size != nil, stamp.modified != nil,
                   snapshot.complete, cache.entries.count < cache.capacity,
                   cachedDays + days.count <= cache.maxCachedDays {
                    let fresh = (try? URL(fileURLWithPath: path).resourceValues(forKeys: keys)).map(CodexUsageFileCache.Stamp.init)
                    if stamp == fresh {
                        cache.entries[path] = .init(stamp: stamp, days: days, quota: fileQuota)
                        cachedDays += days.count
                    }
                }
            }
            for (day, usage) in days {
                var total = result[day] ?? DayUsage(date: day)
                total.merge(usage)
                result[day] = total
            }
            if let current = fileQuota, current.timestamp > (quota?.timestamp ?? .distantPast) { quota = current }
        }
        if let cache { cache.entries = cache.entries.filter { existingPaths.contains($0.key) } }
        return (result, quota)
    }

    static func readLocalFile(_ url: URL) -> (days: [Date: DayUsage], quota: CodexLogQuota?, complete: Bool)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var reader = CodexDailyUsageAccumulator(calendar: CodexUsageStore.calendar)
        var buffer = Data()
        var complete = true
        do {
            while true {
                // Drain the file-read and JSON decoding temporaries after each chunk.
                let didRead = try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty else { return false }
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        if let line = String(data: buffer[..<newline], encoding: .utf8) { reader.consume(line) }
                        buffer.removeSubrange(...newline)
                    }
                    return true
                }
                if !didRead { break }
            }
        } catch { complete = false }
        autoreleasepool {
            if let line = String(data: buffer, encoding: .utf8), !line.isEmpty { reader.consume(line) }
        }
        return (reader.days, reader.quota, complete)
    }

    static func scanRemote(host: String) -> [Date: DayUsage]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", host, "python3 -"]
        let input = Pipe()
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("codex-daily-" + UUID().uuidString + ".json")
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil),
              let output = try? FileHandle(forWritingTo: outputURL) else { return nil }
        defer {
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
        }
        process.standardInput = input.fileHandleForReading
        // A long history can exceed a pipe's buffer; a temporary output file
        // lets SSH finish without blocking while the caller enforces a timeout.
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        try? input.fileHandleForReading.close()
        defer { try? input.fileHandleForWriting.close() }
        let config: [String: Any] = ["timezone": CodexUsageStore.calendar.timeZone.identifier, "offset": CodexUsageStore.calendar.timeZone.secondsFromGMT()]
        guard let data = try? JSONSerialization.data(withJSONObject: config), let json = String(data: data, encoding: .utf8) else {
            if process.isRunning { process.terminate() }
            return nil
        }
        let script = "CONFIG = " + json + "\n" + remoteUsageScript
        guard SubprocessInputWriter.write(Data(script.utf8), to: input.fileHandleForWriting) else {
            if process.isRunning { process.terminate() }
            return nil
        }
        let deadline = Date().addingTimeInterval(25)
        while process.isRunning && Date() < deadline { usleep(100_000) }
        if process.isRunning { process.terminate(); return nil }
        guard process.terminationStatus == 0,
              let rawData = try? Data(contentsOf: outputURL),
              let raw = String(data: rawData, encoding: .utf8),
              let line = raw.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: [String: Int]] else { return nil }
        var result: [Date: DayUsage] = [:]
        for (key, values) in object {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let day = CodexUsageStore.calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { continue }
            result[day] = DayUsage(date: day, sessions: values["sessions", default: 0], turns: values["turns", default: 0], seconds: values["seconds", default: 0], inputTokens: values["inputTokens", default: 0], outputTokens: values["outputTokens", default: 0], cachedInputTokens: values["cachedInputTokens", default: 0], tokenRecords: values["tokenRecords", default: 0])
        }
        return result
    }

    static let remoteUsageScript = """
    import json
    from pathlib import Path
    from datetime import datetime, timezone, timedelta
    try:
        from zoneinfo import ZoneInfo
        zone = ZoneInfo(CONFIG["timezone"])
    except (ImportError, KeyError):
        zone = timezone(timedelta(seconds=CONFIG["offset"]))
    out = {}
    for p in (Path.home() / ".codex/sessions").rglob("*.jsonl"):
        touched, completed, starts = set(), set(), {}
        previous = None
        try:
            fh = p.open("r", encoding="utf-8", errors="ignore")
        except OSError:
            continue
        with fh:
            for line in fh:
                if "event_msg" not in line:
                    continue
                try:
                    obj = json.loads(line)
                    if obj.get("type") != "event_msg":
                        continue
                    pl = obj.get("payload") or {}
                    kind = pl.get("type")
                    if kind not in ("task_started", "task_complete", "task_completed", "token_count", "user_message", "agent_message", "item_completed"):
                        continue
                    date = datetime.fromisoformat(obj["timestamp"].replace("Z", "+00:00"))
                except (ValueError, KeyError, TypeError):
                    continue
                day = date.astimezone(zone).strftime("%Y-%m-%d")
                s = out.setdefault(day, dict(sessions=0, turns=0, seconds=0, inputTokens=0, outputTokens=0, cachedInputTokens=0, tokenRecords=0))
                if day not in touched:
                    touched.add(day)
                    s["sessions"] += 1
                turn = pl.get("turn_id") or "legacy"
                if kind == "task_started":
                    starts[turn] = date
                if kind in ("task_complete", "task_completed"):
                    identity = pl.get("turn_id") or obj["timestamp"]
                    if identity not in completed:
                        completed.add(identity)
                        s["turns"] += 1
                        duration = pl.get("duration_ms")
                        if isinstance(duration, (int, float)):
                            s["seconds"] += max(0, int(duration / 1000))
                        elif turn in starts:
                            s["seconds"] += max(0, int((date - starts[turn]).total_seconds()))
                        starts.pop(turn, None)
                if kind != "token_count":
                    continue
                info = pl.get("info") or {}
                cumulative = info.get("total_token_usage")
                counters = cumulative or info.get("last_token_usage")
                if not isinstance(counters, dict):
                    continue
                rolled_back = cumulative is not None and previous is not None and sum(counters.get(k, 0) for k in ("input_tokens", "output_tokens")) < sum(previous.get(k, 0) for k in ("input_tokens", "output_tokens"))
                def delta(key):
                    value = max(0, int(counters.get(key, 0)))
                    return max(0, value - previous.get(key, 0)) if cumulative is not None and previous is not None and not rolled_back else value
                inputs = delta("input_tokens") + delta("cache_write_input_tokens")
                s["inputTokens"] += inputs
                s["outputTokens"] += delta("output_tokens")
                s["cachedInputTokens"] += min(inputs, delta("cached_input_tokens"))
                s["tokenRecords"] += 1
                if cumulative is not None:
                    previous = counters
    print(json.dumps(out))
    """
}
