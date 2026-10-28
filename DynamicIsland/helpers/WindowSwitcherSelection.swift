import Foundation

/// Keeps keyboard navigation independent of asynchronous window discovery.
struct WindowSwitcherSelection {
    private(set) var count = 0
    private(set) var index = 0

    mutating func reset(count: Int, initialStep: Int, hasCurrentWindow: Bool = true) {
        self.count = max(0, count)
        // When the foreground app has no listed window, the first Tab picks
        // the first available window rather than skipping it.
        index = wrapped(!hasCurrentWindow && initialStep > 0 ? initialStep - 1 : initialStep)
    }

    mutating func move(_ step: Int) {
        index = wrapped(index + step)
    }

    mutating func moveVertically(_ direction: Int, rows: [[Int]], frames: [CGRect]) {
        let populated = rows.filter { !$0.isEmpty }
        guard frames.indices.contains(index),
              let row = populated.firstIndex(where: { $0.contains(index) }), !populated.isEmpty else { return }
        let next = ((row + direction) % populated.count + populated.count) % populated.count
        let x = frames[index].midX
        if let nearest = populated[next].filter({ frames.indices.contains($0) }).min(by: {
            abs(frames[$0].midX - x) < abs(frames[$1].midX - x)
        }) { index = nearest }
    }

    private func wrapped(_ value: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((value % count) + count) % count
    }
}
