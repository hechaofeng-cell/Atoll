/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import ApplicationServices
import Darwin
import Defaults
import SwiftUI

@MainActor
final class FullscreenMediaDetector: ObservableObject {
    static let shared = FullscreenMediaDetector()
    @ObservedObject private var musicManager = MusicManager.shared
    @Published private(set) var fullscreenStatus: [String: Bool] = [:]
    /// External fullscreen keeps only the Codex light, independently of media preferences.
    @Published private(set) var externalFullscreenScreens: Set<String> = []
    private var notificationObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var delayedRefreshTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    private let verificationQueue = DispatchQueue(label: "com.atoll.fullscreen-verification", qos: .utility)
    private var isVerificationInFlight = false
    private var rescanRequested = false
    private var changeGeneration = 0

    private init() {
        setupNotificationObservers()
        updateFullScreenStatus()
        // Chrome can finish its fullscreen animation after the Space notification.
        // Also covers missed notifications and fullscreen transitions within a Space.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateFullScreenStatus() }
        }
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func setupNotificationObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        let changes: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (workspace, NSWorkspace.didActivateApplicationNotification),
            (.default, NSApplication.didChangeScreenParametersNotification)
        ]
        for (center, name) in changes {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleChange() }
            }
            notificationObservers.append((center, token))
        }
    }

    private func handleChange() {
        // One transition can emit several notices. Keep one follow-up after its
        // animation settles, while the one-second timer continues as before.
        changeGeneration &+= 1
        delayedRefreshTask?.cancel()
        delayedRefreshTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            guard let self else { return }
            self.delayedRefreshTask = nil
            self.updateFullScreenStatus()
        }
    }

    private func updateFullScreenStatus() {
        // Coalesce requests arriving during a slow app's AX reply. Never build
        // an unbounded queue, and keep one follow-up so transitions are not lost.
        guard !isVerificationInFlight else {
            rescanRequested = true
            return
        }
        isVerificationInFlight = true
        let generation = changeGeneration
        // AppKit screen objects stay on the main thread; only values cross queues.
        let screens = NSScreen.screens.compactMap { screen -> FullscreenWindowScanner.Screen? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let insets = screen.safeAreaInsets
            let frame = screen.frame
            return .init(id: number.uint32Value, name: screen.localizedName, frame: frame,
                         safeFrame: CGRect(x: frame.minX + insets.left, y: frame.minY + insets.bottom,
                                           width: frame.width - insets.left - insets.right,
                                           height: frame.height - insets.top - insets.bottom))
        }
        let names = screens.map(\.name)
        let accessibilityTrusted = AXIsProcessTrusted()
        verificationQueue.async { [weak self] in
            let spaceScreens = FullscreenDisplaySpaces.currentFullscreenScreens(screens: screens) ?? []
            let candidates = FullscreenWindowScanner.scan(screens: screens)
            let externalDisplayNames = Set(screens.filter { CGDisplayIsBuiltin($0.id) == 0 }.map(\.name))
            let nativeApps = FullscreenWindowVerifier.nativeCandidates(
                candidates, spaceScreens: spaceScreens, accessibilityTrusted: accessibilityTrusted)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isVerificationInFlight = false
                // An older screen/Space snapshot must not overwrite a newer transition.
                if generation == self.changeGeneration {
                    self.applyFullscreenStatus(nativeApps: nativeApps, spaceScreens: spaceScreens,
                                               names: names, externalDisplayNames: externalDisplayNames)
                }
                if self.rescanRequested {
                    self.rescanRequested = false
                    self.updateFullScreenStatus()
                }
            }
        }
    }

    private func applyFullscreenStatus(nativeApps: [FullscreenWindowVerifier.Candidate],
                                       spaceScreens: Set<String>, names: [String],
                                       externalDisplayNames: Set<String>) {
        // Some browser fullscreen transitions report AXFullScreen before the
        // managed Space changes type. Either signal can confirm the active window.
        let nativeScreens = spaceScreens.union(nativeApps.map(\.screenName))
        let externalScreens = nativeScreens.intersection(externalDisplayNames)
        if externalScreens != externalFullscreenScreens {
            externalFullscreenScreens = externalScreens
            NSLog("External fullscreen displays: \(externalScreens.sorted())")
        }
        let hideOption = Defaults[.hideNotchOption]

        var newStatus: [String: Bool] = [:]
        for name in names {
            guard Defaults[.enableFullscreenMediaDetection] else {
                newStatus[name] = false
                continue
            }
            switch hideOption {
            case .always:
                newStatus[name] = nativeScreens.contains(name)
            case .nowPlayingOnly:
                newStatus[name] = nativeApps.contains {
                    $0.screenName == name && $0.bundleIdentifier == musicManager.bundleIdentifier
                }
            case .never:
                newStatus[name] = false
            }
        }

        if newStatus != fullscreenStatus {
            fullscreenStatus = newStatus
            NSLog("✅ Fullscreen status: \(newStatus)")
        }
    }

    deinit {
        refreshTimer?.invalidate()
        delayedRefreshTask?.cancel()
        for (center, token) in notificationObservers { center.removeObserver(token) }
    }
}

/// Reads the active Space for each physical display. Inactive fullscreen windows
/// and maximized desktop windows must not hide an unrelated display.
enum FullscreenDisplaySpaces {
    private static let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private typealias Connection = @convention(c) () -> UInt32
    private typealias CopySpaces = @convention(c) (UInt32) -> Unmanaged<CFArray>?

    @MainActor
    static func currentFullscreenScreens() -> Set<String>? {
        let screens = NSScreen.screens.compactMap { screen -> FullscreenWindowScanner.Screen? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return .init(id: number.uint32Value, name: screen.localizedName, frame: screen.frame, safeFrame: screen.frame)
        }
        return currentFullscreenScreens(screens: screens)
    }

    static func currentFullscreenScreens(screens: [FullscreenWindowScanner.Screen]) -> Set<String>? {
        guard let library,
              let connectionSymbol = dlsym(library, "CGSMainConnectionID"),
              let spacesSymbol = dlsym(library, "CGSCopyManagedDisplaySpaces") else { return nil }
        let connection = unsafeBitCast(connectionSymbol, to: Connection.self)
        let copySpaces = unsafeBitCast(spacesSymbol, to: CopySpaces.self)
        guard let rows = copySpaces(connection())?.takeRetainedValue() as? [[String: Any]],
              !rows.isEmpty,
              rows.allSatisfy({ row in
                  let current = row["Current Space"] as? [String: Any]
                  return current?["type"] is NSNumber && row["Display Identifier"] is String
              }) else { return nil }
        var displayNames: [String: String] = [:]
        var primaryName: String?
        for screen in screens {
            if screen.id == CGMainDisplayID() { primaryName = screen.name }
            if let uuid = CGDisplayCreateUUIDFromDisplayID(screen.id)?.takeRetainedValue() {
                displayNames[CFUUIDCreateString(nil, uuid) as String] = screen.name
            }
        }
        return fullscreenScreens(rows: rows, displayNames: displayNames, primaryName: primaryName)
    }

    static func fullscreenScreens(rows: [[String: Any]], displayNames: [String: String], primaryName: String?) -> Set<String> {
        Set(rows.compactMap { row in
            guard let current = row["Current Space"] as? [String: Any],
                  (current["type"] as? NSNumber)?.intValue == 4,
                  let identifier = row["Display Identifier"] as? String else { return nil }
            return displayNames[identifier] ?? (identifier == "Main" ? primaryName : nil)
        })
    }
}
