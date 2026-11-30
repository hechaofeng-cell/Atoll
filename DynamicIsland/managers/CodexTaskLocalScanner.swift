import Foundation

/// Called on the observer's utility queue. All mutable state is protected by scanLock.
final class CodexTaskLocalScanner: @unchecked Sendable {
    struct Snapshot: Sendable {
        let runningCount: Int
        let completions: Set<String>
        let reliable: Bool
        /// A quiet workload is not confirmed until new-session discovery catches up.
        let confirmedThrough: Date
    }

    static let discoveryInterval: TimeInterval = 5
    static let fullDiscoveryInterval: TimeInterval = 30
    private static let trackedFileCount = 10
    private static let staleTimeout: TimeInterval = 1800
    private let root: URL
    private let scanLock = NSLock()
    private var recentFiles: [URL] = []
    private var recentBucketPaths: Set<String> = []
    private var lastDiscoveryAttempt: Date?
    private var lastFullDiscoveryAttempt: Date?
    private var discoveryConfirmedAt = Date.distantPast
    private var discoveryLookback = Date.distantPast
    private var fullDiscoveryConfirmedAt = Date.distantPast
    private var fullDiscoveryLookback = Date.distantPast
    private var discoveryReliable = false
    private var hasPrimed = false
    private var offsets: [String: UInt64] = [:]
    private var fileStates: [String: CodexTaskLogState] = [:]
    private var fileLastActivity: [String: Date] = [:]
    private var mainSessionCache: [String: Bool] = [:]
    private var completions: Set<String> = []

    init(root: URL) {
        self.root = root
    }

    func scan(at now: Date = Date()) -> Snapshot {
        scanLock.lock()
        defer { scanLock.unlock() }
        completions.removeAll()
        // Retain a startup cutoff even if the first directory read fails. A later
        // successful scan must not replay completions from before monitoring began.
        if !hasPrimed {
            discoveryConfirmedAt = now
            discoveryLookback = now
            fullDiscoveryConfirmedAt = now
            fullDiscoveryLookback = now
        }
        let needsFullDiscovery = lastFullDiscoveryAttempt.map({ now.timeIntervalSince($0) >= Self.fullDiscoveryInterval }) ?? true
        if lastDiscoveryAttempt.map({ now.timeIntervalSince($0) >= Self.discoveryInterval }) ?? true {
            lastDiscoveryAttempt = now
            if let result = discoverRecentFiles(at: now, fullWalk: needsFullDiscovery) {
                discoveryLookback = discoveryConfirmedAt
                discoveryConfirmedAt = now
                if result.didFullWalk {
                    lastFullDiscoveryAttempt = now
                    fullDiscoveryLookback = fullDiscoveryConfirmedAt
                    fullDiscoveryConfirmedAt = now
                }
                recentFiles = result.files
                recentBucketPaths = result.recentBucketPaths
                discoveryReliable = true
            } else {
                discoveryReliable = false
            }
        }

        let recentPaths = Set(recentFiles.map(\.path))
        // A busy session must remain tracked even after newer sessions displace it.
        let activePaths = Set(fileStates.filter { $0.value.isRunning }.keys)
        let files = recentFiles + activePaths.subtracting(recentPaths).map { URL(fileURLWithPath: $0) }
        var reliable = discoveryReliable
        for url in files {
            let lookback = recentBucketPaths.contains(url.path) ? discoveryLookback : fullDiscoveryLookback
            let readSucceeded = offsets[url.path] == nil
                ? recoverState(from: url, completedSince: hasPrimed ? lookback : nil, now: now)
                : readNewBytes(from: url, now: now)
            if !readSucceeded { reliable = false }
        }
        hasPrimed = true

        for path in Array(fileStates.keys) {
            if now.timeIntervalSince(fileLastActivity[path] ?? .distantPast) > Self.staleTimeout {
                if fileStates[path]?.isRunning == true { reliable = false }
                fileStates[path]?.expire()
            }
            if fileStates[path]?.isRunning != true && !recentPaths.contains(path) {
                fileStates.removeValue(forKey: path)
                offsets.removeValue(forKey: path)
                fileLastActivity.removeValue(forKey: path)
            }
        }
        return Snapshot(runningCount: fileStates.values.filter { $0.isRunning }.count,
                        completions: completions, reliable: reliable,
                        confirmedThrough: discoveryConfirmedAt)
    }

    private func discoverRecentFiles(at now: Date, fullWalk: Bool) -> (files: [URL], didFullWalk: Bool, recentBucketPaths: Set<String>)? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return ([], true, []) }

        var files: [(url: URL, modified: Date, order: Int)] = []
        var didFullWalk = fullWalk
        var bucketPaths = Set<String>()

        let calendar = Calendar.current
        let dayDirs: [URL] = [0, -1].compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
            let comps = calendar.dateComponents([.year, .month, .day], from: day)
            guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
            let dir = root
                .appendingPathComponent(String(format: "%04d", y))
                .appendingPathComponent(String(format: "%02d", m))
                .appendingPathComponent(String(format: "%02d", d))
            return fm.fileExists(atPath: dir.path) ? dir : nil
        }

        if !fullWalk {
            // Fast path: scan only today's and yesterday's YYYY/MM/DD buckets plus currently tracked files.
            if dayDirs.isEmpty {
                // Flat test directories or empty recent buckets fall back to full walk.
                didFullWalk = true
            } else {
                var seenPaths = Set<String>()
                for dir in dayDirs {
                    guard let entries = try? fm.contentsOfDirectory(
                        at: dir,
                        includingPropertiesForKeys: [.contentModificationDateKey],
                        options: [.skipsHiddenFiles]
                    ) else { return nil }
                    for url in entries where url.pathExtension == "jsonl" {
                        bucketPaths.insert(url.path)
                        guard seenPaths.insert(url.path).inserted else { continue }
                        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                        files.append((url, values?.contentModificationDate ?? .distantPast, files.count))
                    }
                }
                for url in recentFiles where seenPaths.insert(url.path).inserted {
                    guard fm.fileExists(atPath: url.path) else { continue }
                    let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey])
                    files.append((url, values?.contentModificationDate ?? .distantPast, files.count))
                }
            }
        }

        if didFullWalk {
            let dayPrefixes = dayDirs.map { $0.path + "/" }
            var failed = false
            guard let enumerator = fm.enumerator(
                at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles], errorHandler: { _, _ in failed = true; return true }
            ) else { return nil }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]) else {
                    failed = true
                    continue
                }
                if dayPrefixes.contains(where: { url.path.hasPrefix($0) }) {
                    bucketPaths.insert(url.path)
                }
                files.append((url, values.contentModificationDate ?? .distantPast, files.count))
            }
            guard !failed else { return nil }
            // Drop metadata for files that no longer exist, but keep known helpers cached.
            let paths = Set(files.map { $0.url.path })
            mainSessionCache = mainSessionCache.filter { paths.contains($0.key) }
        }

        // Build a newest-first heap in linear time, then inspect only as many
        // entries as needed to find ten main sessions. Preserve discovery order
        // for equal dates, just like the previous stable sort.
        func precedes(_ a: Int, _ b: Int) -> Bool {
            files[a].modified > files[b].modified
                || (files[a].modified == files[b].modified && files[a].order < files[b].order)
        }
        func siftDown(_ start: Int) {
            var parent = start
            while parent * 2 + 1 < files.count {
                var child = parent * 2 + 1
                if child + 1 < files.count, precedes(child + 1, child) { child += 1 }
                guard precedes(child, parent) else { break }
                files.swapAt(parent, child)
                parent = child
            }
        }
        if files.count > 1 {
            for index in stride(from: files.count / 2 - 1, through: 0, by: -1) { siftDown(index) }
        }
        var mainFiles: [URL] = []
        while !files.isEmpty {
            let url = files[0].url
            files.swapAt(0, files.count - 1)
            files.removeLast()
            if !files.isEmpty { siftDown(0) }
            guard isMainSession(url) else { continue }
            mainFiles.append(url)
            if mainFiles.count >= Self.trackedFileCount { break }
        }
        return (mainFiles, didFullWalk, bucketPaths)
    }

    private func isMainSession(_ url: URL) -> Bool {
        if let cached = mainSessionCache[url.path] { return cached }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 1_048_576),
              let main = CodexTaskSessionMetadata.isMainSession(header: header) else { return false }
        mainSessionCache[url.path] = main
        return main
    }

    private func recoverState(from url: URL, completedSince: Date?, now: Date) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do {
            let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = UInt64(values.fileSize ?? 0)
            let start = size > 262_144 ? size - 262_144 : 0
            try handle.seek(toOffset: start)
            var data = try handle.readToEnd() ?? Data()
            if start > 0, let newline = data.firstIndex(of: 0x0A) { data.removeSubrange(...newline) }
            var state = CodexTaskLogState()
            _ = state.append(data, recovering: true, completedSince: completedSince)
            if completedSince != nil { recordCompletions(state, url: url) }
            let modified = values.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) > Self.staleTimeout { state.expire() }
            fileStates[url.path] = state
            fileLastActivity[url.path] = modified
            // A tail may have discarded its leading partial record; the entire file was read.
            offsets[url.path] = try handle.offset()
            return true
        } catch { return false }
    }

    private func readNewBytes(from url: URL, now: Date) -> Bool {
        do {
            // Cached URLs can retain an old file size across ticks. Refresh the
            // metadata even when the directory listing itself is intentionally cached.
            let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey])
            let size = UInt64(values.fileSize ?? 0)
            let path = url.path
            var start = offsets[path] ?? 0
            if size < start {
                start = 0
                fileStates[path] = CodexTaskLogState()
            }
            guard size > start else { return FileManager.default.isReadableFile(atPath: path) }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: start)
            let data = try handle.readToEnd() ?? Data()
            offsets[path] = start + UInt64(data.count)
            fileLastActivity[path] = now
            var state = fileStates[path] ?? CodexTaskLogState()
            _ = state.append(data)
            recordCompletions(state, url: url)
            fileStates[path] = state
            return true
        } catch { return false }
    }

    private func recordCompletions(_ state: CodexTaskLogState, url: URL) {
        completions.formUnion(state.completedEventIDs.map { "local:\(url.lastPathComponent):\($0)" })
    }
}
