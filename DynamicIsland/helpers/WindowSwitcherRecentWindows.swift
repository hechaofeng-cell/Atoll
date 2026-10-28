import Foundation

/// Records observed focus rather than treating WindowServer stacking as usage order.
/// PID is part of the identity because the server may recycle a closed window's ID.
struct WindowSwitcherRecentWindows {
    struct Key: Hashable {
        var pid: Int32
        var id: UInt32
    }
    struct Entry {
        var key: Key
        var applicationOnly: Bool
    }
    private var history: [Key] = []

    mutating func record(_ key: Key) {
        history.removeAll { $0 == key }
        history.insert(key, at: 0)
        if history.count > 512 { history.removeLast(history.count - 512) }
    }

    mutating func reconcile(_ entries: [Entry]) -> [Int] {
        let live = Set(entries.map(\.key))
        history.removeAll { !live.contains($0) }
        let ranks = Dictionary(history.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return entries.indices.sorted { lhs, rhs in
            if entries[lhs].applicationOnly != entries[rhs].applicationOnly { return !entries[lhs].applicationOnly }
            let l = ranks[entries[lhs].key] ?? Int.max
            let r = ranks[entries[rhs].key] ?? Int.max
            return l == r ? lhs < rhs : l < r
        }
    }
}
