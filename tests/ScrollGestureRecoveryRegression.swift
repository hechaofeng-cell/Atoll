import AppKit

// Compiled in the same file as PanGesture.swift to exercise its private
// coordinator directly, without installing global event monitors.
extension ScrollMonitor.Coordinator {
    @MainActor static func runRecoveryRegression() {
        _ = NSApplication.shared
        var timestamp: UInt64 = 1_000_000_000

        func event(_ phase: NSEvent.Phase, delta: Int32 = 5,
                   momentum: NSEvent.Phase = []) -> NSEvent {
            let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                  wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!
            let cgPhase: Int64 = phase == .began ? 1 : phase == .changed ? 2
                : phase == .ended ? 4 : phase == .cancelled ? 8 : 0
            cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: cgPhase)
            // Core Graphics encodes momentum as 1/2/3; AppKit exposes it as
            // NSEvent.Phase began/changed/ended (1/4/8).
            let cgMomentum: Int64 = momentum == .began ? 1 : momentum == .changed ? 2 : momentum == .ended ? 3 : 0
            cgEvent.setIntegerValueField(.scrollWheelEventMomentumPhase, value: cgMomentum)
            timestamp += 1_000_000
            cgEvent.timestamp = timestamp
            let result = NSEvent(cgEvent: cgEvent)!
            precondition(result.phase == phase && result.momentumPhase == momentum,
                         "Synthetic phase \(phase.rawValue)/\(momentum.rawValue) became \(result.phase.rawValue)/\(result.momentumPhase.rawValue)")
            return result
        }

        func fixture() -> (ScrollMonitor.Coordinator, NSWindow, () -> [(CGFloat, NSEvent.Phase)]) {
            var calls: [(CGFloat, NSEvent.Phase)] = []
            let coordinator = ScrollMonitor.Coordinator(direction: .down, threshold: 4) {
                calls.append(($0, $1))
            }
            let mouse = NSEvent.mouseLocation
            let window = NSWindow(contentRect: NSRect(x: mouse.x - 50, y: mouse.y - 50,
                                                      width: 100, height: 100),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            coordinator.observedView = window.contentView!
            return (coordinator, window, { calls })
        }

        func assertRecovered(_ coordinator: ScrollMonitor.Coordinator,
                             _ calls: [(CGFloat, NSEvent.Phase)], _ name: String) {
            precondition(calls.first?.1 == .began, "\(name): gesture never started")
            precondition(calls.last?.1 == .ended && calls.last?.0 == 0,
                         "\(name): preview was not cleared")
            precondition(!coordinator.active && coordinator.accumulated == 0,
                         "\(name): gesture retained state")
        }

        for phase: NSEvent.Phase in [.ended, .cancelled] {
            let (coordinator, window, calls) = fixture()
            coordinator.handleScroll(event(.began))
            coordinator.observedView = nil // Cursor/view is no longer in the hit area.
            coordinator.handleScroll(event(phase, delta: 0))
            assertRecovered(coordinator, calls(), "outside \(phase)")
            withExtendedLifetime(window) {}
        }

        do {
            let (coordinator, window, calls) = fixture()
            coordinator.handleScroll(event(.began))
            coordinator.observedView = nil
            coordinator.handleScroll(event(.changed))
            assertRecovered(coordinator, calls(), "leave during scroll")
            withExtendedLifetime(window) {}
        }

        do {
            let (coordinator, window, calls) = fixture()
            coordinator.handleScroll(event(.began))
            coordinator.handleScroll(event(.ended, delta: 0))
            let completedCallCount = calls().count
            coordinator.handleScroll(event([], delta: 50, momentum: .began))
            coordinator.handleScroll(event([], delta: 50, momentum: .changed))
            coordinator.handleScroll(event([], delta: 0, momentum: .ended))
            precondition(calls().count == completedCallCount, "Momentum restarted a completed gesture")
            assertRecovered(coordinator, calls(), "momentum tail")
            withExtendedLifetime(window) {}
        }

        do {
            let (coordinator, window, calls) = fixture()
            coordinator.handleScroll(event([]))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            coordinator.handleScroll(event([]))
            RunLoop.main.run(until: Date().addingTimeInterval(0.13))
            precondition(coordinator.active, "Previous wheel timeout ended a continuing scroll")
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            assertRecovered(coordinator, calls(), "phase-less mouse wheel")
            withExtendedLifetime(window) {}
        }

        do {
            let (coordinator, window, calls) = fixture()
            coordinator.handleScroll(event([]))
            coordinator.removeMonitor()
            let countAfterTeardown = calls().count
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            precondition(calls().count == countAfterTeardown, "Wheel timeout ran after teardown")
            precondition(!coordinator.active && coordinator.accumulated == 0)
            withExtendedLifetime(window) {}
        }

        print("Passed 6 scroll gesture recovery regressions")
    }
}

@main struct ScrollGestureRecoveryRegression {
    @MainActor static func main() {
        ScrollMonitor.Coordinator.runRecoveryRegression()
    }
}
