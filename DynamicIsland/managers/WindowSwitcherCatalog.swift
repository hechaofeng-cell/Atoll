import AppKit
import ApplicationServices
import OSLog

// macOS exposes AX window operations and CG window IDs through separate APIs.
// This system bridge lets us raise the exact window, even with duplicate titles.
@_silgen_name("_AXUIElementGetWindow")
private func switcherWindowID(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

@_silgen_name("_AXUIElementCreateWithRemoteToken")
private func switcherRemoteElement(_ data: CFData) -> Unmanaged<AXUIElement>?

struct SwitcherApplication {
    let pid: pid_t
    let name: String
    let bundleIdentifier: String?
    let isHidden: Bool
    let isRegular: Bool
    let icon: NSImage?
}

struct SwitcherWindow: Identifiable {
    let id: CGWindowID
    let pid: pid_t
    let applicationName: String
    let title: String
    let icon: NSImage?
    let element: AXUIElement?
    let isMinimized: Bool
    let aspectRatio: CGFloat
    let windowSize: CGSize
    var isFullscreen = false
    var isApplicationOnly = false
}

/// Only the expensive fallback is throttled. The published AX window list
/// remains authoritative on every refresh, including during the retry window.
struct SwitcherRetryPolicy {
    struct Key: Hashable {
        let pid: pid_t
        let id: CGWindowID
    }
    private var retryAfter: [Key: TimeInterval] = [:]

    mutating func prune(liveIDs: Set<CGWindowID>, now: TimeInterval) {
        retryAfter = retryAfter.filter { liveIDs.contains($0.key.id) && $0.value > now }
    }

    func eligible(pid: pid_t, id: CGWindowID, now: TimeInterval) -> Bool {
        (retryAfter[Key(pid: pid, id: id)] ?? 0) <= now
    }

    mutating func missed(pid: pid_t, ids: Set<CGWindowID>, now: TimeInterval) {
        for id in ids { retryAfter[Key(pid: pid, id: id)] = now + 8 }
    }
}

enum WindowSwitcherCatalog {
    static func windows(applications: [SwitcherApplication], frontmostPID: pid_t?,
                        previous: [SwitcherWindow], retry: SwitcherRetryPolicy,
                        interactive: Bool) -> ([SwitcherWindow], SwitcherRetryPolicy) {
        let infos = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let ids = infos.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        let ranks = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let bounds = Dictionary(infos.compactMap { info -> (CGWindowID, CGRect)? in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: raw) else { return nil }
            return (id, frame)
        }, uniquingKeysWith: { first, _ in first })
        let rawRows = WindowSwitcherWindowServer.snapshot(ids: ids, bounds: bounds)
        let rowsByPID = Dictionary(grouping: rawRows.values, by: \.pid)
        let previousByPID = Dictionary(grouping: previous, by: \.pid)
        let infoByID = Dictionary(infos.compactMap { info -> (CGWindowID, [String: Any])? in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return (id, info)
        }, uniquingKeysWith: { first, _ in first })
        let now = ProcessInfo.processInfo.systemUptime
        var nextRetry = retry
        nextRetry.prune(liveIDs: Set(ids), now: now)
        let lock = NSLock()
        var windows: [SwitcherWindow] = []
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        for application in applications {
            queue.addOperation {
                let isAtoll = application.pid == ProcessInfo.processInfo.processIdentifier
                let app = AXUIElementCreateApplication(application.pid)
                AXUIElementSetMessagingTimeout(app, 0.2)
                let rows = (rowsByPID[application.pid] ?? []).filter { raw in
                    SwitcherWindowAdmissionResolver.shouldAcquireSemantics(SwitcherPhysicalSurface(raw)) &&
                    !WindowSwitcherWindowServer.isPhantom(raw, appHidden: application.isHidden) &&
                    (!isAtoll || (raw.level == 0 && SwitcherWsWindowState.isVisible(raw)))
                }
                guard application.isRegular || !rows.isEmpty else { return }
                let wanted = Set(rows.map(\.wid))
                var elements = onCorrectThread(application.pid) { publishedWindows(app) }
                let known = Set(elements.compactMap { element -> CGWindowID? in
                    onCorrectThread(application.pid) {
                        var id: CGWindowID = 0
                        return switcherWindowID(element, &id) == .success ? id : nil
                    }
                })
                // AltTab's bounded remote-token pass covers windows omitted by
                // kAXWindows (other Spaces and inactive applications).
                if !isAtoll {
                    var missing = wanted.subtracting(known)
                    for cached in previousByPID[application.pid] ?? [] where missing.contains(cached.id) {
                        guard let element = cached.element else { continue }
                        var id: CGWindowID = 0
                        guard switcherWindowID(element, &id) == .success, id == cached.id else { continue }
                        elements.append(element)
                        missing.remove(id)
                    }
                    let candidates = missing.filter {
                        interactive || retry.eligible(pid: application.pid, id: $0, now: now)
                    }
                    if !candidates.isEmpty {
                        let recovered = acquireMissing(pid: application.pid, ids: candidates)
                        elements += recovered.elements
                        lock.lock()
                        nextRetry.missed(pid: application.pid, ids: recovered.remaining, now: now)
                        lock.unlock()
                    }
                }
                var seen = Set<CGWindowID>()
                var found: [SwitcherWindow] = []
                for element in elements {
                    let candidate: SwitcherWindow? = onCorrectThread(application.pid) {
                        AXUIElementSetMessagingTimeout(element, 0.2)
                        var id: CGWindowID = 0
                        guard switcherWindowID(element, &id) == .success, id != 0,
                              !seen.contains(id) else { return nil }
                        let raw: SwitcherWsRawWindow
                        if let row = rawRows[id] { raw = row }
                        else {
                            guard let info = infoByID[id] else { return nil }
                            raw = SwitcherWsRawWindow(wid: id, pid: application.pid,
                                attributes: (info[kCGWindowIsOnscreen as String] as? Bool) == true ? 2 : 0,
                                level: info[kCGWindowLayer as String] as? Int32 ?? 0, spaceTypeMask: 0,
                                title: info[kCGWindowName as String] as? String ?? "", bounds: bounds[id] ?? .zero)
                        }
                        guard !WindowSwitcherWindowServer.isPhantom(raw, appHidden: application.isHidden),
                              !isAtoll || (raw.level == 0 && SwitcherWsWindowState.isVisible(raw)) else { return nil }
                        let title: String? = attribute(kAXTitleAttribute, of: element)
                        let semantics = SwitcherSemanticSurface(title: title?.isEmpty == false ? title : raw.title,
                            subrole: attribute(kAXSubroleAttribute, of: element), role: attribute(kAXRoleAttribute, of: element),
                            isMain: attribute(kAXMainAttribute, of: element))
                        guard SwitcherWindowAdmissionResolver.resolve(SwitcherPhysicalSurface(raw), semantics).isDestination else { return nil }
                        let minimized = !SwitcherWsWindowState.isVisible(raw) &&
                            (SwitcherWsWindowState.isMinimized(raw) || (attribute(kAXMinimizedAttribute, of: element) ?? false))
                        let label = semantics.title?.isEmpty == false ? semantics.title! : application.name
                        seen.insert(id)
                        return SwitcherWindow(id: id, pid: application.pid, applicationName: application.name,
                            title: label, icon: application.icon, element: element, isMinimized: minimized,
                            aspectRatio: raw.bounds.width / max(1, raw.bounds.height), windowSize: raw.bounds.size, isFullscreen: SwitcherWsWindowState.isFullscreen(raw))
                    }
                    if let candidate { found.append(candidate) }
                }
                // Match the original installation's Finder exception: no empty Finder tile.
                if found.isEmpty, !isAtoll, application.isRegular, application.bundleIdentifier != "com.apple.finder" {
                    found.append(SwitcherWindow(id: 0x8000_0000 | UInt32(application.pid), pid: application.pid,
                        applicationName: application.name, title: application.name, icon: application.icon,
                        element: nil, isMinimized: false, aspectRatio: 1, windowSize: .zero, isApplicationOnly: true))
                }
                lock.lock()
                windows += found
                lock.unlock()
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        let ordered = windows.sorted { lhs, rhs in
            if lhs.isApplicationOnly != rhs.isApplicationOnly { return !lhs.isApplicationOnly }
            let l = ranks[lhs.id] ?? Int.max
            let r = ranks[rhs.id] ?? Int.max
            if l != r { return l < r }
            if (lhs.pid == frontmostPID) != (rhs.pid == frontmostPID) { return lhs.pid == frontmostPID }
            return lhs.id < rhs.id
        }
        return (ordered, nextRetry)
    }

    /// AltTab trims the OS-supplied padding so a 56 pt icon really fills 56 pt.
    static func iconWithoutPadding(_ icon: NSImage?) -> NSImage? {
        guard let icon else { return nil }
        let padding: CGFloat
        if #available(macOS 26.0, *) { padding = 84 } else { padding = 24 }
        var proposed = CGRect(x: 0, y: 0, width: 140, height: 140)
        guard let image = icon.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else { return icon }
        let inset = CGFloat(image.width) * padding / 1024
        guard let cropped = image.cropping(to: CGRect(x: inset, y: inset,
            width: CGFloat(image.width) - 2 * inset, height: CGFloat(image.height) - 2 * inset).integral) else { return icon }
        return NSImage(cgImage: cropped, size: CGSize(width: 56, height: 56))
    }

    private static func publishedWindows(_ app: AXUIElement) -> [AXUIElement] {
        var windows: [AXUIElement] = attribute(kAXWindowsAttribute, of: app) ?? []
        for key in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let element: AXUIElement = attribute(key, of: app), !windows.contains(where: { CFEqual($0, element) }) {
                windows.append(element)
            }
        }
        return windows
    }

    private static func acquireMissing(pid: pid_t, ids: Set<CGWindowID>) -> (elements: [AXUIElement], remaining: Set<CGWindowID>) {
        guard !ids.isEmpty, let token = CFDataCreateMutable(kCFAllocatorDefault, 20) else { return ([], ids) }
        CFDataSetLength(token, 20)
        guard let bytes = CFDataGetMutableBytePtr(token) else { return ([], ids) }
        memset(bytes, 0, 20)
        var pidField = pid
        var magic = Int32(0x636f636f)
        memcpy(bytes, &pidField, 4)
        memcpy(bytes + 8, &magic, 4)
        let deadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
        var remaining = ids
        var found: [AXUIElement] = []
        var index: UInt64 = 0
        while DispatchTime.now().uptimeNanoseconds < deadline, !remaining.isEmpty {
            memcpy(bytes + 12, &index, 8)
            index += 1
            guard let element = switcherRemoteElement(token)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(element, 0.05)
            var id: CGWindowID = 0
            guard switcherWindowID(element, &id) == .success, remaining.contains(id),
                  DispatchTime.now().uptimeNanoseconds < deadline,
                  attribute(kAXRoleAttribute, of: element) as String? == kAXWindowRole else { continue }
            remaining.remove(id)
            found.append(element)
        }
        return (found, remaining)
    }

    private static func onCorrectThread<T>(_ pid: pid_t, _ body: () -> T) -> T {
        if pid == ProcessInfo.processInfo.processIdentifier, !Thread.isMainThread {
            return DispatchQueue.main.sync(execute: body)
        }
        return body()
    }

    static func focusedWindowID(pid: pid_t) -> CGWindowID? {
        onCorrectThread(pid) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            guard let window: AXUIElement = attribute(kAXFocusedWindowAttribute, of: app) else { return nil }
            var id: CGWindowID = 0
            return switcherWindowID(window, &id) == .success && id != 0 ? id : nil
        }
    }

    private static let focusQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Atoll.WindowSwitcher.Focus"
        // Serial ordering ensures a slow previous AX command cannot finish
        // after, and steal focus back from, a newer selection.
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private static let focusLog = OSLog(subsystem: "com.Ebullioscopic.Atoll", category: "WindowSwitcher")

    /// Use the application's normal close action, including its save/cancel flow.
    /// An accepted AX press is not proof that a window actually closed.
    static func close(_ window: SwitcherWindow, completion: @escaping (Bool) -> Void) {
        focusQueue.addOperation {
            let accepted = onCorrectThread(window.pid) { () -> Bool in
                guard !window.isApplicationOnly,
                      let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { return false }
                if window.pid == ProcessInfo.processInfo.processIdentifier {
                    guard let local = NSApp.windows.first(where: { $0.windowNumber == Int(window.id) }) else { return false }
                    local.performClose(nil)
                    return true
                }
                let application = AXUIElementCreateApplication(window.pid)
                AXUIElementSetMessagingTimeout(application, 0.2)
                let element = ([window.element].compactMap { $0 } + publishedWindows(application)).first { candidate in
                    var id: CGWindowID = 0
                    return switcherWindowID(candidate, &id) == .success && id == window.id
                }
                guard let element else { return false }
                AXUIElementSetMessagingTimeout(element, 0.2)
                guard let button: AXUIElement = attribute(kAXCloseButtonAttribute, of: element) else { return false }
                AXUIElementSetMessagingTimeout(button, 0.2)
                return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
            }
            DispatchQueue.main.async { completion(accepted) }
        }
    }

    static func quit(_ window: SwitcherWindow, completion: @escaping (Bool) -> Void) {
        focusQueue.addOperation {
            let accepted = NSRunningApplication(processIdentifier: window.pid)?.terminate() ?? false
            DispatchQueue.main.async { completion(accepted) }
        }
    }

    static func revealSavePrompt(pid: pid_t, completion: @escaping (Bool) -> Void) {
        focusQueue.addOperation {
            let hasPrompt = onCorrectThread(pid) { () -> Bool in
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.15)
                return publishedWindows(app).contains { window in
                    let modal: Bool = attribute(kAXModalAttribute, of: window) ?? false
                    let children: [AXUIElement] = attribute(kAXChildrenAttribute, of: window) ?? []
                    let sheet = (attribute(kAXRoleAttribute, of: window) as String?) == kAXSheetRole ||
                        children.contains { (attribute(kAXRoleAttribute, of: $0) as String?) == kAXSheetRole }
                    return modal || sheet
                }
            }
            DispatchQueue.main.async { completion(hasPrompt) }
        }
    }

    static func raise(_ window: SwitcherWindow, isCurrent: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        focusQueue.addOperation {
            guard isCurrent(), let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { return }
            app.unhide()
            if window.isApplicationOnly {
                guard isCurrent() else { return }
                if let url = app.bundleURL {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                } else { app.activate(options: .activateAllWindows) }
            } else if window.pid == ProcessInfo.processInfo.processIdentifier {
                DispatchQueue.main.sync {
                    guard let local = NSApp.windows.first(where: { $0.windowNumber == Int(window.id) }) else { return }
                    NSApp.activate(ignoringOtherApps: true)
                    if local.isMiniaturized { local.deminiaturize(nil) }
                    local.makeKeyAndOrderFront(nil)
                }
            } else {
                var element = window.element
                if window.isMinimized, let element {
                    AXUIElementSetMessagingTimeout(element, 0.2)
                    AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                guard isCurrent() else { return }
                let activation = WindowSwitcherActivationWaiter(pid: window.pid)
                if !WindowSwitcherWindowServer.front(pid: window.pid, window: window.id, isCurrent: isCurrent) {
                    guard isCurrent() else { return }
                    app.activate(options: [])
                }
                // Glide serializes activation and waits for the activation event
                // before raising; an early AX raise only reorders the app's own stack.
                activation.waitIfNeeded(app: app)
                guard isCurrent() else { return }
                var result = AXError.invalidUIElement
                if let element {
                    AXUIElementSetMessagingTimeout(element, 0.2)
                    result = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                }
                if result != .success, isCurrent() {
                    let appElement = AXUIElementCreateApplication(window.pid)
                    AXUIElementSetMessagingTimeout(appElement, 0.2)
                    element = publishedWindows(appElement).first { candidate in
                        var id: CGWindowID = 0
                        return switcherWindowID(candidate, &id) == .success && id == window.id
                    }
                    if let element, isCurrent() {
                        AXUIElementSetMessagingTimeout(element, 0.2)
                        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                    }
                }
            }
            verifyFocus(window, isCurrent: isCurrent, completion: completion,
                        deadline: ProcessInfo.processInfo.systemUptime + 1)
        }
    }

    private static func verifyFocus(_ window: SwitcherWindow, isCurrent: @escaping () -> Bool,
                                    completion: @escaping (Bool) -> Void, deadline: TimeInterval, attempt: Int = 0) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(attempt == 0 ? 350 : 150)) {
            focusQueue.addOperation {
                guard isCurrent() else { return }
                let focused: AXUIElement? = onCorrectThread(window.pid) {
                    let app = AXUIElementCreateApplication(window.pid)
                    AXUIElementSetMessagingTimeout(app, 0.2)
                    return attribute(kAXFocusedWindowAttribute, of: app)
                }
                let focusedID: CGWindowID = onCorrectThread(window.pid) {
                    var id: CGWindowID = 0
                    if let focused { _ = switcherWindowID(focused, &id) }
                    return id
                }
                let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                let surfaces = infos.compactMap { row -> WindowSwitcherFocusOutcome.Surface? in
                    guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                          let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                          let raw = row[kCGWindowBounds as String] as? NSDictionary,
                          let bounds = CGRect(dictionaryRepresentation: raw) else { return nil }
                    return .init(wid: id, pid: pid, layer: row[kCGWindowLayer as String] as? Int ?? 0,
                                 bounds: bounds, alpha: row[kCGWindowAlpha as String] as? Double ?? 1)
                }
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
                guard isCurrent() else { return }
                let visible = surfaces.contains { $0.wid == window.id }
                let covered = WindowSwitcherFocusOutcome.needsRaise(window.id, window.pid, front, true, surfaces)
                if attempt == 0, covered, let focused,
                   WindowSwitcherFocusOutcome.mayRaise(window.id, window.pid, frontPid: front, focusedWid: focusedID,
                       current: isCurrent(), now: ProcessInfo.processInfo.systemUptime, deadline: deadline) {
                    onCorrectThread(window.pid) { _ = AXUIElementPerformAction(focused, kAXRaiseAction as CFString) }
                    verifyFocus(window, isCurrent: isCurrent, completion: completion, deadline: deadline, attempt: 1)
                    return
                }
                let landed = front == window.pid && (window.isApplicationOnly || (focusedID == window.id && visible && !covered))
                if !landed, attempt < 3, ProcessInfo.processInfo.systemUptime < deadline {
                    verifyFocus(window, isCurrent: isCurrent, completion: completion, deadline: deadline, attempt: attempt + 1)
                    return
                }
                os_log("Window focus outcome: target pid=%d id=%u, actual pid=%d id=%u, visible=%d covered=%d landed=%d",
                       log: focusLog, type: .info, window.pid, window.id, front, focusedID, visible, covered, landed)
                DispatchQueue.main.async { completion(landed) }
            }
        }
    }

    private static func attribute<T>(_ name: String, of element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}

private final class WindowSwitcherActivationWaiter {
    private let signal = DispatchSemaphore(value: 0)
    private var observer: NSObjectProtocol?

    init(pid: pid_t) {
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: nil) { [weak self] notification in
                if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.processIdentifier == pid { self?.signal.signal() }
            }
    }

    func waitIfNeeded(app: NSRunningApplication) {
        if !app.isActive { _ = signal.wait(timeout: .now() + .milliseconds(120)) }
    }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}
