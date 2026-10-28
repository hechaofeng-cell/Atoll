import ApplicationServices
import Foundation

/// Only value snapshots cross from AppKit's main thread to the verification queue.
enum FullscreenWindowVerifier {
    struct Candidate: Sendable {
        let processID: pid_t
        let bundleIdentifier: String?
        let screenName: String
        let quartzFrame: CGRect
    }

    static func nativeCandidates(
        _ candidates: [Candidate],
        spaceScreens: Set<String>,
        accessibilityTrusted: Bool,
        readFullscreenFrames: (pid_t, [CGRect]) -> [CGRect] = fullscreenFrames
    ) -> [Candidate] {
        var confirmed: Set<Int> = []
        var unresolved: [pid_t: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            guard candidate.bundleIdentifier != "com.apple.finder" else { continue }
            if spaceScreens.contains(candidate.screenName) || !accessibilityTrusted {
                confirmed.insert(index)
            } else {
                unresolved[candidate.processID, default: []].append(index)
            }
        }
        // An app can fill several displays. Read its window list once per scan,
        // then match each candidate to its own window and display.
        for (processID, indices) in unresolved {
            let frames = readFullscreenFrames(processID, indices.map { candidates[$0].quartzFrame })
            for index in indices where frames.contains(where: { framesMatch($0, candidates[index].quartzFrame) }) {
                confirmed.insert(index)
            }
        }
        return candidates.enumerated().compactMap { confirmed.contains($0.offset) ? $0.element : nil }
    }

    static func framesMatch(_ actual: CGRect, _ expected: CGRect) -> Bool {
        abs(actual.minX - expected.minX) <= 3 && abs(actual.minY - expected.minY) <= 3
            && abs(actual.width - expected.width) <= 3 && abs(actual.height - expected.height) <= 3
    }

    /// Synchronous AX requests run on the detector's utility queue, never on the UI thread.
    static func fullscreenFrames(processID: pid_t, matching candidates: [CGRect]) -> [CGRect] {
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, 0.15)
        let focused: AXUIElement? = copyAttribute(kAXFocusedWindowAttribute as CFString, from: application)
        var frames: [CGRect] = []
        if let focused, let frame = fullscreenFrame(of: focused) { frames.append(frame) }
        // Preserve the fast path when the focused window answers every candidate.
        if candidates.allSatisfy({ candidate in frames.contains { framesMatch($0, candidate) } }) { return frames }
        if let windows: [AXUIElement] = copyAttribute(kAXWindowsAttribute as CFString, from: application) {
            for window in windows {
                // The focused window normally also appears in AXWindows.
                if let focused, CFEqual(focused, window) { continue }
                if let frame = fullscreenFrame(of: window) { frames.append(frame) }
                if candidates.allSatisfy({ candidate in frames.contains { framesMatch($0, candidate) } }) { break }
            }
        }
        return frames
    }

    private static func fullscreenFrame(of window: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(window, 0.15)
        let fullscreen: Bool? = copyAttribute("AXFullScreen" as CFString, from: window)
        guard fullscreen == true,
              let positionValue: AXValue = copyAttribute(kAXPositionAttribute as CFString, from: window),
              let sizeValue: AXValue = copyAttribute(kAXSizeAttribute as CFString, from: window) else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func copyAttribute<T>(_ attribute: CFString, from element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? T
    }
}
