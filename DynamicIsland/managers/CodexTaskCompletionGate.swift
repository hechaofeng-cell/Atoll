import Foundation

/// Complete events are candidates, not proof that the monitored workload is idle.
/// Require a quiet interval plus fresh confirmation from every configured host.
struct CodexTaskCompletionGate {
    static let quietInterval: TimeInterval = 5
    private var candidates: Set<String> = []
    private var idleSince: Date?

    mutating func reset() {
        candidates.removeAll()
        idleSince = nil
    }

    mutating func update(events: Set<String>, isRunning: Bool, isReliable: Bool,
                         confirmedThrough: Date, now: Date) -> Set<String> {
        guard !isRunning, isReliable else {
            reset()
            return []
        }
        if !events.isEmpty {
            candidates.formUnion(events)
            idleSince = now
        }
        guard let idleSince, !candidates.isEmpty,
              now.timeIntervalSince(idleSince) >= Self.quietInterval,
              confirmedThrough >= idleSince else { return [] }
        let finished = candidates
        reset()
        return finished
    }
}

enum CodexTaskSessionMetadata {
    /// The metadata sits at the start, outside the incrementally-read tail.
    /// A user-created fork is still a main chat; a subagent source is not.
    static func isMainSession(header: Data) -> Bool? {
        guard let newline = header.firstIndex(of: 0x0A),
              let object = try? JSONSerialization.jsonObject(with: Data(header[..<newline])) as? [String: Any],
              object["type"] as? String == "session_meta",
              let payload = object["payload"] as? [String: Any] else { return nil }
        if let source = payload["source"] as? [String: Any], source["subagent"] != nil { return false }
        if let source = payload["source"] as? String, source == "subagent" { return false }
        return true
    }
}
