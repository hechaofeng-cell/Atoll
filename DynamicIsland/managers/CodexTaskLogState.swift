import Foundation

/// Incremental rollout reader. Preserve unfinished JSON lines between polls and
/// apply lifecycle events in order, including a finish and restart in one poll.
struct CodexTaskLogState {
    private(set) var isRunning = false
    private(set) var completedEventIDs: [String] = []
    private var turnID: String?
    private var lastClosedTurnID: String?
    private var pending = Data()

    mutating func append(_ data: Data, recovering: Bool = false, completedSince: Date? = nil) -> Int {
        completedEventIDs.removeAll()
        pending.append(data)
        var completions = 0
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[..<newline]
            defer { pending.removeSubrange(...newline) }
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any],
                  let type = payload["type"] as? String else { continue }
            let eventTurnID = payload["turn_id"] as? String
            switch type {
            case "task_started":
                isRunning = true
                turnID = eventTurnID
            case "task_complete", "task_completed":
                // Ignore a late completion belonging to an older turn.
                guard turnID == nil || eventTurnID == nil || turnID == eventTurnID else { continue }
                isRunning = false
                turnID = nil
                if eventTurnID == nil || eventTurnID != lastClosedTurnID {
                    let before = completions
                    if let completedSince {
                        let formatter = ISO8601DateFormatter()
                        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                        let timestamp = object["timestamp"] as? String ?? ""
                        let date = formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp)
                        if let date, date >= completedSince { completions += 1 }
                    } else {
                        completions += 1
                    }
                    if completions > before {
                        completedEventIDs.append(eventTurnID ?? (object["timestamp"] as? String) ?? String(decoding: line, as: UTF8.self))
                    }
                }
                lastClosedTurnID = eventTurnID
            case "turn_aborted", "task_aborted":
                guard turnID == nil || eventTurnID == nil || turnID == eventTurnID else { continue }
                isRunning = false
                turnID = nil
                lastClosedTurnID = eventTurnID
            case "item_completed", "agent_message", "agent_reasoning":
                // A resumed large rollout can have its start outside the tail.
                if recovering, let eventTurnID, eventTurnID != lastClosedTurnID {
                    isRunning = true
                    turnID = eventTurnID
                }
            default:
                break
            }
        }
        // Bound memory if a corrupt file never terminates its current record.
        if pending.count > 1_048_576 { pending.removeAll() }
        return completions
    }

    mutating func expire() {
        isRunning = false
        turnID = nil
    }
}
