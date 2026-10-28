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
    private static let trackedFileCount = 10
    private static let staleTimeout: TimeInterval = 1800
    private let root: URL
    private let scanLock = NSLock()
    private var recentFiles: [URL] = []
    private var lastDiscoveryAttempt: Date?
    private var discoveryConfirmedAt = Date.distantPast
    private var discoveryLookback = Date.distantPast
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
        if !hasPrimed { discoveryConfirmedAt = now }
        if lastDiscoveryAttempt.map({ now.timeIntervalSince($0) >= Self.discoveryInterval }) ?? true {
            lastDiscoveryAttempt = now
            if let discovered = discoverRecentFiles() {
                discoveryLookback = discoveryConfirmedAt
                discoveryConfirmedAt = now
                recentFiles = discovered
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
            let readSucceeded = offsets[url.path] == nil
                ? recoverState(from: url, completedSince: hasPrimed ? discoveryLookback : nil, now: now)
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

    private func discoverRecentFiles() -> [URL]? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        var failed = false
        guard let enumerator = fm.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles], errorHandler: { _, _ in failed = true; return true }
        ) else { return nil }
        var files: [(url: URL, modified: Date, order: Int)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]) else {
                failed = true
                continue
            }
            files.append((url, values.contentModificationDate ?? .distantPast, files.count))
        }
        guard !failed else { return nil }
        // Drop metadata for files that no longer exist, but keep known helpers cached.
        let paths = Set(files.map { $0.url.path })
        mainSessionCache = mainSessionCache.filter { paths.contains($0.key) }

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
        return mainFiles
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
