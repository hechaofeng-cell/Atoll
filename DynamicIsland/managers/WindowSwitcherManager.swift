import AppKit
import Combine
import CoreImage
import Defaults
import OSLog
import ScreenCaptureKit
import SwiftUI

final class WindowSwitcherManager: ObservableObject {
    static let shared = WindowSwitcherManager()
    private let logger = OSLog(subsystem: "com.Ebullioscopic.Atoll", category: "WindowSwitcher")

    @Published private(set) var windows: [SwitcherWindow] = []
    @Published private(set) var thumbnails: [CGWindowID: NSImage] = [:]
    @Published private(set) var selectedIndex = 0
    @Published private(set) var status = ""
    @Published private(set) var actionMessage: String?
    @Published private(set) var pendingActionPIDs = Set<pid_t>()
    @Published private(set) var isShortcutAvailable = false
    @Published var searchText = "" {
        didSet { applySearch() }
    }

    @Published private(set) var geometry = WindowSwitcherGeometry.compute(items: [], screenSize: CGSize(width: 1440, height: 900))
    private var presentationScreen: NSScreen?

    private var allWindows: [SwitcherWindow] = []
    private var cachedWindows: [SwitcherWindow] = []
    private var cachedApplications: [SwitcherApplication] = []
    private var cacheGeneration = UUID()
    private var cacheSuspended = false
    private var observedWindows = Set<CGWindowID>()
    private var refreshWork: DispatchWorkItem?
    private var refreshInFlight = false
    private var refreshAgain = false
    private var retryPolicy = SwitcherRetryPolicy()
    private var lastRefresh = Date.distantPast
    private var windowObservers: [pid_t: AXObserver] = [:]
    private var focusGeneration = UUID()
    private var recentWindows = WindowSwitcherRecentWindows()
    private var focusReadGeneration = UUID()
    private var actionReconciliationPIDs = Set<pid_t>()
    private var requestedWindowClosures = Set<CGWindowID>()
    private var requestedApplicationQuits = Set<pid_t>()

    private var localMonitor: Any?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var panel: NSPanel?
    private var cancellables = Set<AnyCancellable>()
    private var selection = WindowSwitcherSelection()
    private var isPresented = false
    private var captureTask: Task<Void, Never>?
    private var captureToken = UUID()
    private var captureAgain = false
    private var thumbnailCleanupWork: DispatchWorkItem?
    private var capturedAt: [CGWindowID: Date] = [:]
    private var capturedSourceSizes: [CGWindowID: CGSize] = [:]
    private var capturedPixelSizes: [CGWindowID: CGSize] = [:]
    private let imageContext = CIContext()
    private var permissionTimer: Timer?
    private var suppressedKeys = Set<Int64>()

    private init() {}

    func start() {
        guard cancellables.isEmpty, !AppRuntimeEnvironment.isUITesting,
              NSClassFromString("XCTestCase") == nil else { return }
        Defaults.publisher(.enableWindowSwitcher).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.configure() }.store(in: &cancellables)
        Defaults.publisher(.windowSwitcherShortcut).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.cancel() }.store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.suspendCache() }.store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.suspendCache() }.store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.suspendCache() }.store(in: &cancellables)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.publisher(for: name).receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    if name == NSWorkspace.didWakeNotification ||
                       name == NSWorkspace.screensDidWakeNotification ||
                       name == NSWorkspace.sessionDidBecomeActiveNotification {
                        self?.cacheSuspended = false
                    }
                    self?.observeCurrentFocus()
                    self?.scheduleRefresh()
                }.store(in: &cancellables)
        }
        configure()
    }

    func stop() {
        suspendCache()
        permissionTimer?.invalidate()
        permissionTimer = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let tap { CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        isShortcutAvailable = false
    }

    func refreshPermissions() { configure() }

    private func configure() {
        guard Defaults[.enableWindowSwitcher] else { stop(); return }
        guard AXIsProcessTrusted() else {
            if tap != nil { stop() }
            if status != "需要辅助功能权限才能切换窗口" { status = "需要辅助功能权限才能切换窗口" }
            schedulePermissionRetry()
            return
        }
        if localMonitor == nil {
            // Accessibility keyboards can deliver events directly to AppKit,
            // bypassing a session tap. Use the same key handler for those events.
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
                guard let self, let cgEvent = event.cgEvent else { return event }
                return self.handle(cgEvent.type, cgEvent) == nil ? nil : event
            }
        }
        if tap == nil {
            let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, info in
                    guard let info else { return Unmanaged.passUnretained(event) }
                    return Unmanaged<WindowSwitcherManager>.fromOpaque(info).takeUnretainedValue().handle(type, event)
                }, userInfo: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()))
            if let tap {
                tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
                CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        if isShortcutAvailable != (tap != nil) { isShortcutAvailable = tap != nil }
        let nextStatus = tap == nil ? "快捷键尚未就绪，请检查辅助功能权限" : "已就绪"
        if status != nextStatus { status = nextStatus }
        if tap == nil { schedulePermissionRetry() }
        else { permissionTimer?.invalidate(); permissionTimer = nil; cacheSuspended = false; scheduleRefresh() }
    }

    private func schedulePermissionRetry() {
        guard permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.configure()
        }
    }

    private var requiredFlags: CGEventFlags {
        Defaults[.windowSwitcherShortcut] == "controlOption" ? [.maskControl, .maskAlternate] : [.maskAlternate]
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            os_log("Window switcher event tap resumed: %d", log: logger, type: .info, type.rawValue)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if type == .tapDisabledByUserInput { cancel() }
            else if isPresented, waitsForRelease,
                    !CGEventSource.flagsState(.combinedSessionState).contains(requiredFlags) { commit() }
            return Unmanaged.passUnretained(event)
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp, suppressedKeys.remove(key) != nil { return nil }
        let required = requiredFlags
        if type == .flagsChanged, isPresented, waitsForRelease, !event.flags.contains(required) {
            commit()
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        let relevant: CGEventFlags = [.maskAlternate, .maskControl, .maskCommand]
        if key == 48, event.flags.intersection(relevant) == required {
            guard isShortcutAvailable else { return Unmanaged.passUnretained(event) }
            let step = event.flags.contains(.maskShift) ? -1 : 1
            if isPresented { move(step) } else { present(initialStep: step, waitsForRelease: true) }
            suppressedKeys.insert(key)
            return nil
        }
        if isPresented {
            switch key {
            case 53: cancel()
            case 36, 76: commit()
            case 123: move(-1)
            case 124: move(1)
            case 126: moveVertically(-1)
            case 125: moveVertically(1)
            default:
                // Option modifies text input; use unmodified characters while
                // the switcher chord is held so search still types plain text.
                guard waitsForRelease else { return Unmanaged.passUnretained(event) }
                if key == 51 {
                    if !searchText.isEmpty { searchText.removeLast() }
                } else if let text = NSEvent(cgEvent: event)?.charactersIgnoringModifiers,
                          !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    searchText += text
                } else { return nil }
            }
            suppressedKeys.insert(key)
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    /// Preview stays open until click/Return/Esc; hotkey sessions commit on release.
    func preview() {
        guard Defaults[.enableWindowSwitcher], AXIsProcessTrusted() else { return }
        present(initialStep: 0, waitsForRelease: false)
    }

    private var waitsForRelease = true

    private func present(initialStep: Int, waitsForRelease: Bool) {
        cancel()
        thumbnailCleanupWork?.cancel()
        thumbnailCleanupWork = nil
        focusGeneration = UUID()
        self.waitsForRelease = waitsForRelease
        actionMessage = nil
        actionReconciliationPIDs.removeAll()
        requestedWindowClosures.removeAll()
        requestedApplicationQuits.removeAll()
        let started = ProcessInfo.processInfo.systemUptime
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        allWindows = cachedWindows
        // A first launch can precede the initial AX scan. App destinations are
        // immediately actionable, so releasing the shortcut never queues a jump.
        if allWindows.isEmpty {
            allWindows = cachedApplications.filter(\.isRegular).map { app in
                SwitcherWindow(id: 0x8000_0000 | UInt32(app.pid), pid: app.pid, applicationName: app.name,
                    title: app.name, icon: app.icon, element: nil, isMinimized: false, aspectRatio: 1,
                    windowSize: .zero, isApplicationOnly: true)
            }
        }
        windows = allWindows
        selection.reset(count: windows.count, initialStep: initialStep, hasCurrentWindow: windows.first?.pid == frontmost)
        selectedIndex = selection.index
        isPresented = true
        showPanel()
        os_log("Window switcher opened from cache: %d items, %.1f ms", log: logger, type: .info,
               windows.count, (ProcessInfo.processInfo.systemUptime - started) * 1000)
        if Date().timeIntervalSince(lastRefresh) > 2 { scheduleRefresh() }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPresented else { return }
            self.captureThumbnails(token: self.cacheGeneration)
        }
    }

    private func scheduleRefresh() {
        guard Defaults[.enableWindowSwitcher], isShortcutAvailable, !cacheSuspended else { return }
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshInventory() }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func refreshInventory() {
        guard Defaults[.enableWindowSwitcher], isShortcutAvailable, !cacheSuspended else { return }
        if refreshInFlight { refreshAgain = true; return }
        refreshInFlight = true
        let generation = cacheGeneration
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let previous = Dictionary(cachedApplications.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        cachedApplications = NSWorkspace.shared.runningApplications.compactMap { app in
            // The computer-use cursor is an interaction overlay, not a task window.
            guard app.activationPolicy != .prohibited, !app.isTerminated,
                  app.bundleIdentifier != "com.openai.sky.CUAService" else { return nil }
            return SwitcherApplication(pid: app.processIdentifier, name: app.localizedName ?? "App", bundleIdentifier: app.bundleIdentifier,
                isHidden: app.isHidden, isRegular: app.activationPolicy == .regular,
                icon: previous[app.processIdentifier]?.icon ?? WindowSwitcherCatalog.iconWithoutPadding(app.icon))
        }
        let applications = cachedApplications
        let priorWindows = cachedWindows
        let retry = retryPolicy
        let interactive = isPresented
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (found, nextRetry) = WindowSwitcherCatalog.windows(
                applications: applications, frontmostPID: frontmost, previous: priorWindows,
                retry: retry, interactive: interactive)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshInFlight = false
                guard self.cacheGeneration == generation else { self.scheduleRefresh(); return }
                self.retryPolicy = nextRetry
                self.cachedWindows = self.orderedByRecentFocus(found)
                self.observeCurrentFocus()
                self.lastRefresh = Date()
                let liveIDs = Set(found.map(\.id))
                self.thumbnails = self.thumbnails.filter { liveIDs.contains($0.key) }
                self.capturedAt = self.capturedAt.filter { liveIDs.contains($0.key) }
                self.capturedSourceSizes = self.capturedSourceSizes.filter { liveIDs.contains($0.key) }
                self.capturedPixelSizes = self.capturedPixelSizes.filter { liveIDs.contains($0.key) }
                self.observeWindows(applications: applications, windows: found)
                self.reconcileRequestedActions(found)
                // Keep the visible session stable while the user chooses.
                // Capture thumbnails only while the switcher is actually open so
                // background window focus changes do not continuously snapshot every window.
                if self.isPresented {
                    self.captureThumbnails(token: generation)
                }
                os_log("Window cache refreshed: %d items", log: self.logger, type: .info, found.count)
                if self.refreshAgain { self.refreshAgain = false; self.scheduleRefresh() }
            }
        }
    }

    private func observeWindows(applications: [SwitcherApplication], windows: [SwitcherWindow]) {
        let pids = Set(applications.map(\.pid)).subtracting([ProcessInfo.processInfo.processIdentifier])
        for pid in Array(windowObservers.keys) where !pids.contains(pid) {
            if let observer = windowObservers.removeValue(forKey: pid) {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        let windowsByPID = Dictionary(grouping: windows, by: \.pid)
        for pid in pids {
            if windowObservers[pid] == nil {
                var observer: AXObserver?
                let result = AXObserverCreate(pid, { _, _, notification, context in
                    guard let context else { return }
                    let manager = Unmanaged<WindowSwitcherManager>.fromOpaque(context).takeUnretainedValue()
                    if notification as String == kAXFocusedWindowChangedNotification { manager.observeCurrentFocus() }
                    manager.scheduleRefresh()
                }, &observer)
                guard result == .success, let observer else { continue }
                windowObservers[pid] = observer
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
                let app = AXUIElementCreateApplication(pid)
                let context = Unmanaged.passUnretained(self).toOpaque()
                DispatchQueue.global(qos: .utility).async {
                    AXUIElementSetMessagingTimeout(app, 0.2)
                    for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
                        AXObserverAddNotification(observer, app, name as CFString, context)
                    }
                }
            }
            guard let observer = windowObservers[pid] else { continue }
            for window in windowsByPID[pid] ?? [] where !observedWindows.contains(window.id) {
                guard let element = window.element else { continue }
                observedWindows.insert(window.id)
                let context = Unmanaged.passUnretained(self).toOpaque()
                DispatchQueue.global(qos: .utility).async {
                    for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification,
                                 kAXWindowDeminiaturizedNotification, kAXTitleChangedNotification, kAXWindowResizedNotification] {
                        AXObserverAddNotification(observer, element, name as CFString, context)
                    }
                }
            }
        }
        observedWindows.formIntersection(Set(windows.map(\.id)))
    }

    private func suspendCache() {
        cancel()
        cacheSuspended = true
        focusGeneration = UUID()
        focusReadGeneration = UUID()
        cacheGeneration = UUID()
        refreshWork?.cancel()
        refreshWork = nil
        refreshAgain = false
        captureTask?.cancel()
        captureTask = nil
        captureToken = UUID()
        captureAgain = false
        thumbnailCleanupWork?.cancel()
        thumbnailCleanupWork = nil
        capturedAt = [:]
        capturedSourceSizes = [:]
        capturedPixelSizes = [:]
        for observer in windowObservers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        windowObservers.removeAll()
        observedWindows.removeAll()
        cachedWindows = []
        retryPolicy = SwitcherRetryPolicy()
        cachedApplications = []
        thumbnails = [:]
    }

    private func orderedByRecentFocus(_ items: [SwitcherWindow]) -> [SwitcherWindow] {
        let entries = items.map { WindowSwitcherRecentWindows.Entry(key: .init(pid: $0.pid, id: $0.id), applicationOnly: $0.isApplicationOnly) }
        return recentWindows.reconcile(entries).map { items[$0] }
    }

    private func observeCurrentFocus() {
        guard !cacheSuspended, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != "com.openai.sky.CUAService" else { return }
        let pid = app.processIdentifier
        let token = UUID()
        focusReadGeneration = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let id = WindowSwitcherCatalog.focusedWindowID(pid: pid) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.cacheSuspended, self.focusReadGeneration == token,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.recentWindows.record(.init(pid: pid, id: id))
                self.cachedWindows = self.orderedByRecentFocus(self.cachedWindows)
            }
        }
    }

    private func moveVertically(_ direction: Int) {
        selection.moveVertically(direction, rows: geometry.rows, frames: geometry.frames)
        selectedIndex = selection.index
    }

    private func move(_ step: Int) {
        selection.move(step)
        selectedIndex = selection.index
    }

    private func applySearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        windows = query.isEmpty ? allWindows : allWindows.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.applicationName.localizedCaseInsensitiveContains(query)
        }
        selection.reset(count: windows.count, initialStep: 0)
        selectedIndex = selection.index
        if isPresented { updateGeometry() }
    }

    func highlight(_ index: Int) {
        guard windows.indices.contains(index) else { return }
        selection.reset(count: windows.count, initialStep: index)
        selectedIndex = index
    }

    func select(_ index: Int) {
        guard windows.indices.contains(index) else { return }
        selectedIndex = index
        commit()
    }

    func closeWindow(_ window: SwitcherWindow) {
        guard !window.isApplicationOnly else { return }
        performAction(window, quit: false)
    }

    func quitApplication(_ window: SwitcherWindow) {
        performAction(window, quit: true)
    }

    private func performAction(_ window: SwitcherWindow, quit: Bool) {
        guard isPresented, !pendingActionPIDs.contains(window.pid) else { return }
        // Clicking an action turns a held-shortcut session into an interactive
        // session: releasing Option must not also activate an unrelated tile.
        waitsForRelease = false
        focusGeneration = UUID()
        pendingActionPIDs.insert(window.pid)
        actionMessage = nil
        actionReconciliationPIDs.insert(window.pid)
        if quit { requestedApplicationQuits.insert(window.pid) }
        else { requestedWindowClosures.insert(window.id) }
        let generation = focusGeneration
        let completion: (Bool) -> Void = { [weak self] accepted in
            guard let self else { return }
            self.pendingActionPIDs.remove(window.pid)
            if !accepted { self.actionMessage = quit ? "应用未接受退出请求" : "这个窗口暂不支持直接关闭" }
            self.scheduleRefresh()
            // Normal quit/close can complete asynchronously. AX destruction and
            // workspace termination events also refresh; this is one bounded retry.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(600)) { [weak self] in
                self?.scheduleRefresh()
                WindowSwitcherCatalog.revealSavePrompt(pid: window.pid) { [weak self] hasPrompt in
                    guard let self, hasPrompt, self.isPresented, self.focusGeneration == generation else { return }
                    self.actionMessage = nil
                    self.cancel()
                    NSRunningApplication(processIdentifier: window.pid)?.activate(options: [])
                }
            }
        }
        if quit { WindowSwitcherCatalog.quit(window, completion: completion) }
        else { WindowSwitcherCatalog.close(window, completion: completion) }
    }

    private func reconcileRequestedActions(_ found: [SwitcherWindow]) {
        guard isPresented, !actionReconciliationPIDs.isEmpty else { return }
        let selectedID = windows.indices.contains(selectedIndex) ? windows[selectedIndex].id : nil
        let previousIndex = selectedIndex
        let liveIDs = Set(found.map(\.id))
        let runningPIDs = Set(cachedApplications.map(\.pid))
        // CGWindowList can retain closed NSWindows. Reconcile only the exact
        // requested close; quit removes siblings only after the process exits.
        allWindows.removeAll {
            (requestedWindowClosures.contains($0.id) && !liveIDs.contains($0.id)) ||
            (requestedApplicationQuits.contains($0.pid) && !runningPIDs.contains($0.pid))
        }
        // Closing an app's last window leaves its normal app destination below
        // the previews. A refused quit or save prompt keeps the real window tile.
        let existing = Set(allWindows.map(\.id))
        allWindows += found.filter { $0.isApplicationOnly && actionReconciliationPIDs.contains($0.pid) && !existing.contains($0.id) }
        applySearch()
        let index = windows.firstIndex(where: { $0.id == selectedID }) ?? min(previousIndex, max(0, windows.count - 1))
        selection.reset(count: windows.count, initialStep: index)
        selectedIndex = selection.index
    }

    func commit() {
        guard isPresented else { return }
        let target = windows.indices.contains(selectedIndex) ? windows[selectedIndex] : nil
        os_log("Window switcher committed, target available: %d", log: logger, type: .info, target != nil)
        cancel()
        if let target {
            let generation = focusGeneration
            WindowSwitcherCatalog.raise(target, isCurrent: { [weak self] in
                DispatchQueue.main.sync { self?.focusGeneration == generation }
            }) { [weak self] landed in
                guard let self, self.focusGeneration == generation else { return }
                if landed, !target.isApplicationOnly {
                    self.recentWindows.record(.init(pid: target.pid, id: target.id))
                    self.cachedWindows = self.orderedByRecentFocus(self.cachedWindows)
                }
                self.observeCurrentFocus()
                self.scheduleRefresh()
            }
        }
    }

    func cancel() {
        isPresented = false
        panel?.orderOut(nil)
        allWindows = []
        searchText = ""
        windows = []
        captureTask?.cancel()
        captureTask = nil
        captureToken = UUID()
        captureAgain = false
        scheduleThumbnailCleanup()
    }

    private func scheduleThumbnailCleanup() {
        thumbnailCleanupWork?.cancel()
        guard !thumbnails.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPresented else { return }
            self.thumbnails = [:]
            self.capturedAt = [:]
            self.capturedSourceSizes = [:]
            self.capturedPixelSizes = [:]
        }
        thumbnailCleanupWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    private func showPanel() {
        if panel == nil {
            let p = WindowSwitcherNativePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.title = "Atoll 窗口切换"
            p.isFloatingPanel = true
            p.level = .popUpMenu
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let host = NSHostingView(rootView: WindowSwitcherPanel(manager: self))
            if #available(macOS 26.0, *) {
                // Same native background as AltTab's makeGlassEffectView.
                let glass = NSGlassEffectView()
                glass.style = .regular
                glass.cornerRadius = 43
                glass.wantsLayer = true
                glass.layer?.masksToBounds = true
                glass.layer?.cornerRadius = 43
                glass.layer?.cornerCurve = .continuous
                glass.contentView = host
                p.contentView = glass
            } else { p.contentView = host }
            p.setAccessibilityLabel("Atoll 窗口切换")
            panel = p
        }
        presentationScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        updateGeometry()
        panel?.makeKeyAndOrderFront(nil)
    }

    private func updateGeometry() {
        let frame = presentationScreen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let display = presentationScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let physical = display.map { CGDisplayScreenSize($0.uint32Value).width }.flatMap { $0 > 0 ? Double($0) : nil }
        let modern: Bool
        if #available(macOS 26.0, *) { modern = true } else { modern = false }
        geometry = WindowSwitcherGeometry.compute(items: windows.map {
            .init(size: $0.windowSize, applicationOnly: $0.isApplicationOnly)
        }, screenSize: frame.size, physicalWidth: physical, modern: modern)
        let size = geometry.panelSize
        panel?.setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
    }

    private func previewCaptureSlots() -> [CGWindowID: [(CGSize, CGFloat)]] {
        var slots: [CGWindowID: [(CGSize, CGFloat)]] = [:]
        let items = cachedWindows.map { WindowSwitcherGeometry.Item(size: $0.windowSize, applicationOnly: $0.isApplicationOnly) }
        for screen in NSScreen.screens {
            let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let physical = display.map { CGDisplayScreenSize($0.uint32Value).width }.flatMap { $0 > 0 ? Double($0) : nil }
            let layout = WindowSwitcherGeometry.compute(items: items, screenSize: screen.frame.size, physicalWidth: physical)
            for index in cachedWindows.indices where !cachedWindows[index].isApplicationOnly {
                slots[cachedWindows[index].id, default: []].append((layout.imageSizes[index], screen.backingScaleFactor))
            }
        }
        if isPresented {
            for index in windows.indices where !windows[index].isApplicationOnly && geometry.imageSizes.indices.contains(index) {
                slots[windows[index].id, default: []].append((geometry.imageSizes[index], presentationScreen?.backingScaleFactor ?? 2))
            }
        }
        return slots
    }

    private func captureThumbnails(token: UUID) {
        guard CGPreflightScreenCaptureAccess(), !cacheSuspended else { return }
        if captureTask != nil { captureAgain = true; return }
        var targets = cachedWindows.filter { !$0.isApplicationOnly }
        if isPresented, windows.indices.contains(selectedIndex) {
            let selected = windows[selectedIndex].id
            targets.sort { ($0.id == selected ? 0 : 1) < ($1.id == selected ? 0 : 1) }
        }
        let runToken = UUID()
        captureToken = runToken
        captureTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.cacheGeneration == token, self.captureToken == runToken {
                    self.captureTask = nil
                    if self.captureAgain, self.isPresented {
                        self.captureAgain = false
                        self.captureThumbnails(token: token)
                    }
                }
            }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
            let available = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
            guard let owner = self, owner.captureToken == runToken else { return }
            let slots = owner.previewCaptureSlots()
            for target in targets {
                guard !Task.isCancelled, let self, self.cacheGeneration == token, self.captureToken == runToken else { return }
                guard let window = available[target.id], window.frame.width > 0, window.frame.height > 0 else { continue }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let desired = (slots[target.id] ?? []).map { preview, scale in
                    WindowSwitcherThumbnailPolicy.pixelSize(source: window.frame.size, preview: preview,
                        displayScale: scale, sourceScale: CGFloat(filter.pointPixelScale))
                }.max(by: { $0.width < $1.width }) ?? .zero
                guard desired.width > 0, desired.height > 0 else { continue }
                // NSImage's snapshot representation can report logical size ×
                // backing scale instead of the captured raster's real pixels.
                let previous = self.capturedPixelSizes[target.id]
                let sameBounds = self.capturedSourceSizes[target.id] == window.frame.size
                let enoughPixels = sameBounds && (previous?.width ?? 0) >= desired.width && (previous?.height ?? 0) >= desired.height
                if enoughPixels, Date().timeIntervalSince(self.capturedAt[target.id] ?? .distantPast) < 3 { continue }
                var pixels = desired
                if sameBounds, let previous, previous.width > pixels.width {
                    pixels = previous
                }
                let configuration = SCStreamConfiguration()
                configuration.width = max(1, Int(pixels.width))
                configuration.height = max(1, Int(pixels.height))
                configuration.showsCursor = false
                configuration.ignoreShadowsSingleWindow = true
                configuration.captureResolution = .best
                let image: CGImage?
                if target.isFullscreen {
                    if let buffer = try? await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: configuration),
                       let bufferPixels = buffer.imageBuffer {
                        let source = CIImage(cvPixelBuffer: bufferPixels)
                        image = self.imageContext.createCGImage(source, from: source.extent)
                    } else { image = nil }
                } else if #available(macOS 26.0, *) {
                    let config = SCScreenshotConfiguration()
                    config.width = configuration.width
                    config.height = configuration.height
                    config.showsCursor = false
                    config.ignoreShadows = true
                    config.dynamicRange = .sdr
                    image = try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config).sdrImage
                } else {
                    image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                }
                guard !Task.isCancelled, self.cacheGeneration == token, self.captureToken == runToken else { return }
                if let rawImage = image, self.cachedWindows.contains(where: { $0.id == target.id }) {
                    let image = WindowSwitcherThumbnailPolicy.preparedImage(rawImage, pixelSize: pixels)
                    let bitmap = NSBitmapImageRep(cgImage: image)
                    bitmap.size = window.frame.size
                    let thumbnail = NSImage(size: window.frame.size)
                    thumbnail.addRepresentation(bitmap)
                    self.thumbnails[target.id] = thumbnail
                    self.capturedAt[target.id] = Date()
                    self.capturedSourceSizes[target.id] = window.frame.size
                    self.capturedPixelSizes[target.id] = CGSize(width: image.width, height: image.height)
                    os_log("Window preview cached: id=%u pixels=%dx%d", log: self.logger, type: .info,
                           target.id, image.width, image.height)
                }
            }
        }
    }

}

private final class WindowSwitcherNativePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
