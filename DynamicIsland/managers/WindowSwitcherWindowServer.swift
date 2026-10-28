import AppKit
import Darwin
import Carbon

@_silgen_name("GetProcessForPID")
private func switcherGetProcessForPID(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

/// AltTab's batched WindowServer snapshot. Private symbols are optional so an OS
/// that removes them can still use the published AX window list.
enum WindowSwitcherWindowServer {
    private static let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let library, let address = dlsym(library, name) else { return nil }
        return unsafeBitCast(address, to: type)
    }
    private typealias Connection = @convention(c) () -> UInt32
    private typealias Query = @convention(c) (UInt32, CFArray, Int32) -> Unmanaged<CFTypeRef>
    private typealias Iterator = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>
    private typealias Advance = @convention(c) (CFTypeRef) -> Bool
    private typealias WindowID = @convention(c) (CFTypeRef) -> UInt32
    private typealias Bits = @convention(c) (CFTypeRef) -> UInt64
    private typealias Level = @convention(c) (CFTypeRef) -> Int32
    private typealias Alpha = @convention(c) (CFTypeRef) -> Float
    private typealias Title = @convention(c) (CFTypeRef) -> Unmanaged<CFString>?
    private typealias Spaces = @convention(c) (UInt32, Int, CFArray) -> CFArray?

    private typealias FrontProcess = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32
    private typealias PostRecord = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> Int32

    /// The window-specific front switch also follows the target into its Space.
    /// Ported from AltTab's applyFocus/makeKeyWindow (GPL-3.0, see NOTICE).
    static func front(pid: pid_t, window: CGWindowID, isCurrent: () -> Bool) -> Bool {
        guard let setFront = symbol("_SLPSSetFrontProcessWithOptions", FrontProcess.self),
              let post = symbol("SLPSPostEventRecordTo", PostRecord.self), isCurrent() else { return false }
        var psn = ProcessSerialNumber()
        guard switcherGetProcessForPID(pid, &psn) == noErr else { return false }
        let result = withUnsafeMutablePointer(to: &psn) { setFront(UnsafeMutableRawPointer($0), window, 0x200) }
        guard result == 0, isCurrent() else { return false }
        // A down alone makes the exact window key without completing a click.
        // Keep the entire 0x100 buffer zeroed: newer WindowServer versions read
        // past the declared 0xf8 record. The point stays outside window content.
        var bytes = [UInt8](repeating: 0, count: 0x100)
        bytes[0x04] = 0xf8
        bytes[0x08] = 0x01
        bytes[0x3a] = 0x10
        var id = window
        var point = CGPoint(x: 300_000, y: 300_000)
        bytes.withUnsafeMutableBytes { buffer in
            memcpy(buffer.baseAddress!.advanced(by: 0x3c), &id, MemoryLayout<CGWindowID>.size)
            memcpy(buffer.baseAddress!.advanced(by: 0x20), &point, MemoryLayout<CGPoint>.size)
        }
        return withUnsafeMutablePointer(to: &psn) { pointer in
            bytes.withUnsafeMutableBufferPointer { post(UnsafeMutableRawPointer(pointer), $0.baseAddress!) == 0 }
        }
    }

    static func snapshot(ids: [CGWindowID], bounds: [CGWindowID: CGRect]) -> [CGWindowID: SwitcherWsRawWindow] {
        guard !ids.isEmpty,
              let connection = symbol("CGSMainConnectionID", Connection.self),
              let query = symbol("SLSWindowQueryWindows", Query.self),
              let iterator = symbol("SLSWindowQueryResultCopyWindows", Iterator.self),
              let advance = symbol("SLSWindowIteratorAdvance", Advance.self),
              let windowID = symbol("SLSWindowIteratorGetWindowID", WindowID.self),
              let parentID = symbol("SLSWindowIteratorGetParentID", WindowID.self),
              let pid = symbol("SLSWindowIteratorGetPID", Level.self),
              let attributes = symbol("SLSWindowIteratorGetAttributes", Bits.self),
              let level = symbol("SLSWindowIteratorGetLevel", Level.self),
              let spaceMask = symbol("SLSWindowIteratorGetSpaceTypeMask", Bits.self),
              let tags = symbol("SLSWindowIteratorGetTags", Bits.self),
              let alpha = symbol("SLSWindowIteratorGetAlpha", Alpha.self),
              let title = symbol("SLSWindowIteratorCopyTitle", Title.self) else { return [:] }
        let snapshot = query(connection(), ids as CFArray, 1).takeRetainedValue()
        let rows = iterator(snapshot).takeRetainedValue()
        let requested = Set(ids)
        var result: [CGWindowID: SwitcherWsRawWindow] = [:]
        while result.count < ids.count, advance(rows) {
            let id = windowID(rows)
            guard requested.contains(id), result[id] == nil else { continue }
            result[id] = SwitcherWsRawWindow(wid: id, pid: pid(rows), attributes: attributes(rows),
                level: level(rows), spaceTypeMask: spaceMask(rows), title: title(rows)?.takeRetainedValue() as String? ?? "",
                parentWid: parentID(rows), alpha: alpha(rows), bounds: bounds[id] ?? .zero, tags: tags(rows))
        }
        return result
    }

    static func isPhantom(_ raw: SwitcherWsRawWindow, appHidden: Bool) -> Bool {
        if raw.alpha == 0 { return true }
        if SwitcherWsWindowState.isVisible(raw) { return false }
        if SwitcherWsWindowState.isMinimized(raw) || appHidden || raw.tags & SwitcherWsWindowState.hiddenTag != 0 { return false }
        guard let connection = symbol("CGSMainConnectionID", Connection.self),
              let spaces = symbol("CGSCopySpacesForWindows", Spaces.self) else { return false }
        // A real window on another Space is legitimately ordered out. A hidden
        // helper window has no Space at all (AltTab's synchronous phantom rule).
        return (spaces(connection(), 7, [raw.wid] as CFArray) as? [NSNumber] ?? []).isEmpty
    }
}
