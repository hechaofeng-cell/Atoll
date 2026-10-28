// Derived from AltTab FocusIntentPolicy.swift (GPL-3.0); see NOTICE.
import Foundation
import CoreGraphics

struct WindowSwitcherFocusOutcome {
    struct Surface {
        let wid: CGWindowID
        let pid: pid_t
        let layer: Int
        let bounds: CGRect
        let alpha: Double
    }

    /// Re-read at the execution boundary: a native click or Cmd-Tab does not create an AltTab generation.
    /// Unknown focus and work delayed more than a second are not grounds for moving another window.
    static func mayRaise(_ targetWid: CGWindowID, _ targetPid: pid_t, frontPid: pid_t?, focusedWid: CGWindowID?,
                         current: Bool, now: TimeInterval, deadline: TimeInterval) -> Bool {
        current && now <= deadline && frontPid == targetPid && focusedWid == targetWid
    }

    static func needsRaise(_ targetWid: CGWindowID, _ targetPid: pid_t, _ frontPid: pid_t?, _ current: Bool,
                           _ surfaces: [Surface]) -> Bool {
        guard current, frontPid == targetPid,
              let targetIndex = surfaces.firstIndex(where: { $0.wid == targetWid }) else { return false }
        let target = surfaces[targetIndex]
        return surfaces[..<targetIndex].contains {
            $0.layer == 0 && $0.alpha > 0 && $0.pid != targetPid && $0.bounds.intersects(target.bounds)
        }
    }
}
