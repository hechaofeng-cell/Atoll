import AppKit
import SwiftUI
import XCTest
@testable import Atoll

final class SystemStatsModuleTests: XCTestCase {
    func testFullscreenWindowScanPreservesNotchInsetsAndExternalCoordinates() {
        let screens = [
            FullscreenWindowScanner.Screen(id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1500, height: 1000),
                                           safeFrame: CGRect(x: 0, y: 0, width: 1500, height: 970)),
            FullscreenWindowScanner.Screen(id: 2, name: "Left", frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                           safeFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080))
        ]
        XCTAssertEqual(FullscreenWindowScanner.matchingScreen(quartzFrame: CGRect(x: 0, y: 30, width: 1500, height: 970),
                                                               screens: screens, mainDisplayHeight: 1000)?.name, "Built-in")
        XCTAssertEqual(FullscreenWindowScanner.matchingScreen(quartzFrame: CGRect(x: -1920, y: -80, width: 1920, height: 1080),
                                                               screens: screens, mainDisplayHeight: 1000)?.name, "Left")
        XCTAssertNil(FullscreenWindowScanner.matchingScreen(quartzFrame: CGRect(x: 0, y: 100, width: 1200, height: 800),
                                                            screens: screens, mainDisplayHeight: 1000))
        XCTAssertNil(FullscreenWindowScanner.matchingScreen(quartzFrame: CGRect(x: 5, y: 30, width: 1495, height: 970),
                                                            screens: screens, mainDisplayHeight: 1000))
    }

    func testSiriWindowDetectionKeepsOwnerAndHeightRules() {
        let owner = kCGWindowOwnerName as String
        let bounds = kCGWindowBounds as String
        XCTAssertFalse(SiriVisibilityMonitor.containsSiriWindow([[owner: "Other App", bounds: ["Height": 900]]]))
        XCTAssertFalse(SiriVisibilityMonitor.containsSiriWindow([[owner: "Siri", bounds: ["Height": 400]]]))
        XCTAssertFalse(SiriVisibilityMonitor.containsSiriWindow([[owner: "Siri"]]))
        XCTAssertTrue(SiriVisibilityMonitor.containsSiriWindow([
            [owner: "Other App", bounds: ["Height": 900]],
            [owner: "Siri", bounds: ["Height": 401]]
        ]))
    }

    func testBrightnessReadUsesCurrentDisplayWithoutExtraQueries() {
        var displays: [CGDirectDisplayID] = []
        let reading = SystemBrightnessController.readBrightnessViaDisplayServices(displayID: 7, read: { display in
            displays.append(display)
            return (0, 0.75)
        }, mainDisplay: {
            XCTFail("A successful read must not refresh or query another display.")
            return 9
        })
        XCTAssertEqual(displays, [7])
        XCTAssertEqual(reading.value, 0.75)
        XCTAssertEqual(reading.displayID, 7)
    }

    func testBrightnessReadRetriesChangedDisplayAndKeepsUnavailableFallback() {
        var displays: [CGDirectDisplayID] = []
        let reading = SystemBrightnessController.readBrightnessViaDisplayServices(displayID: 7, read: { display in
            displays.append(display)
            return display == 7 ? (-1, 0) : (0, 0.5)
        }, mainDisplay: { 9 })
        XCTAssertEqual(displays, [7, 9])
        XCTAssertEqual(reading.value, 0.5)
        XCTAssertEqual(reading.displayID, 9)
        let unavailable = SystemBrightnessController.readBrightnessViaDisplayServices(displayID: 7, read: { _ in nil }, mainDisplay: {
            XCTFail("An unavailable API should proceed directly to the existing IODisplay fallback.")
            return 9
        })
        XCTAssertNil(unavailable.value)
        XCTAssertEqual(unavailable.displayID, 7)
    }

    func testBluetoothAudioClassAvoidsRedundantServiceQueries() {
        XCTAssertTrue(BluetoothAudioManager.isAudioDevice(deviceClass: 0x0400) { _ in
            XCTFail("The Audio/Video device class already establishes that this is audio.")
            return false
        })
    }

    func testBluetoothOtherClassesRetainAllAudioServiceFallbacks() {
        let services: [UInt16] = [0x110B, 0x1108, 0x111E]
        for (index, supported) in services.enumerated() {
            var queries: [UInt16] = []
            XCTAssertTrue(BluetoothAudioManager.isAudioDevice(deviceClass: 0) { uuid in
                queries.append(uuid)
                return uuid == supported
            })
            XCTAssertEqual(queries, Array(services.prefix(index + 1)))
        }
        XCTAssertFalse(BluetoothAudioManager.isAudioDevice(deviceClass: 0) { _ in false })
    }

    @MainActor
    func testBackgroundSystemReadingsPreserveTransferRatesAndRestartBaselines() {
        let manager = StatsManager.makeForTesting()
        manager.stopMonitoring()
        manager.startMonitoring()
        defer { manager.stopMonitoring() }
        let mb = UInt64(1_048_576)
        let start = Date(timeIntervalSince1970: 1000)
        let initial = SystemStatsReading(networkCounters: ["en0": .init(incoming: 100 * mb, outgoing: 50 * mb)],
                                         disk: (100 * mb, 50 * mb), sampledAt: start)
        manager.applySystemStats(initial)
        XCTAssertEqual(manager.networkDownload, 0)
        XCTAssertEqual(manager.diskRead, 0)
        let next = SystemStatsReading(networkCounters: ["en0": .init(incoming: 102 * mb, outgoing: 51 * mb)],
                                      disk: (103 * mb, 54 * mb), sampledAt: start.addingTimeInterval(2))
        manager.applySystemStats(next)
        XCTAssertEqual(manager.networkDownload, 1, accuracy: 0.0001)
        XCTAssertEqual(manager.networkUpload, 0.5, accuracy: 0.0001)
        XCTAssertEqual(manager.diskRead, 1.5, accuracy: 0.0001)
        XCTAssertEqual(manager.diskWrite, 2, accuracy: 0.0001)
        XCTAssertEqual(manager.networkTotals.downloadedMB, 2)
        XCTAssertEqual(manager.diskTotals.writtenMB, 4)
        manager.stopMonitoring()
        manager.startMonitoring()
        manager.applySystemStats(next)
        XCTAssertEqual(manager.networkDownload, 0, "Stopped time must not be counted as a burst of traffic.")
        XCTAssertEqual(manager.diskRead, 0)
        XCTAssertEqual(manager.networkTotals.downloadedMB, 0)
    }

    @MainActor
    func testSystemStatsWorkerDoesNotAccumulateOrPublishAnOldSession() async throws {
        let manager = StatsManager.makeForTesting()
        manager.stopMonitoring()
        let releaseRead = DispatchSemaphore(value: 0)
        defer { releaseRead.signal(); manager.stopMonitoring() }
        let started = expectation(description: "System query runs in background")
        let published = expectation(description: "Current session publishes")
        let old = SystemStatsReading(uptime: 999_000_001)
        let fresh = SystemStatsReading(uptime: 999_000_002)
        var uptimes: [TimeInterval] = []
        var sawFresh = false
        let observation = manager.$cpuUptime.sink { uptime in
            XCTAssertTrue(Thread.isMainThread)
            uptimes.append(uptime)
            if uptime == fresh.uptime, !sawFresh { sawFresh = true; published.fulfill() }
        }
        defer { observation.cancel() }
        manager.startMonitoring()
        manager.refreshSystemStats {
            XCTAssertFalse(Thread.isMainThread)
            started.fulfill()
            XCTAssertEqual(releaseRead.wait(timeout: .now() + 5), .success)
            return old
        }
        manager.refreshSystemStats {
            XCTFail("A slow system query must not allow a backlog.")
            return old
        }
        await fulfillment(of: [started], timeout: 2)
        manager.stopMonitoring()
        manager.startMonitoring()
        releaseRead.signal()
        for _ in 0..<100 {
            if sawFresh { break }
            manager.refreshSystemStats { fresh }
            try await Task.sleep(for: .milliseconds(20))
        }
        await fulfillment(of: [published], timeout: 2)
        XCTAssertFalse(uptimes.contains(old.uptime))
        XCTAssertEqual(manager.cpuUptime, fresh.uptime)
    }

    func testDiskCapacityDoesNotQueryEstimatesWhenAvailableSpaceExists() {
        for available in [512, 0, -1] {
            let capacity = StatsManager.diskFreeCapacity(available: available) { _ in
                XCTFail("A preferred value, including zero, must avoid both fallback queries.")
                return 999
            }
            XCTAssertEqual(capacity, Int64(max(available, 0)))
        }
    }

    func testDiskCapacityRetainsFallbackPriorityAndClamping() {
        let importantKey = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
        let opportunisticKey = URLResourceKey.volumeAvailableCapacityForOpportunisticUsageKey
        for important in [400, 0, -1] as [Int64] {
            var queries: [URLResourceKey] = []
            let capacity = StatsManager.diskFreeCapacity(available: nil) { key in
                queries.append(key)
                return important
            }
            XCTAssertEqual(capacity, max(important, 0))
            XCTAssertEqual(queries, [importantKey])
        }
        for opportunistic in [200, -1, nil] as [Int64?] {
            var queries: [URLResourceKey] = []
            let capacity = StatsManager.diskFreeCapacity(available: nil) { key in
                queries.append(key)
                return key == importantKey ? nil : opportunistic
            }
            XCTAssertEqual(capacity, max(opportunistic ?? 0, 0))
            XCTAssertEqual(queries, [importantKey, opportunisticKey])
        }
    }

    func testDiskCapacityDoesNotHideQueryErrors() {
        enum ReadError: Error { case unavailable }
        XCTAssertThrowsError(try StatsManager.diskFreeCapacity(available: nil) { _ in
            throw ReadError.unavailable
        })
    }

    @MainActor
    func testDiskRefreshRunsOffMainWithoutBacklogOrOldSessionResults() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = previous
        arguments["enableStatsFeature"] = true
        arguments["showCollapsedStats"] = false
        arguments["statsUpdateInterval"] = 60.0
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let manager = StatsManager.makeForTesting()
        manager.stopMonitoring()
        let releaseRead = DispatchSemaphore(value: 0)
        defer {
            releaseRead.signal()
            manager.stopMonitoring()
            defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain)
        }
        let old = DiskDeviceMetrics(id: "old-session", name: "Old", path: URL(fileURLWithPath: "/old"),
                                    totalBytes: 1000, freeBytes: 500, isRoot: false, isRemovable: true)
        let fresh = DiskDeviceMetrics(id: "new-session", name: "New", path: URL(fileURLWithPath: "/new"),
                                      totalBytes: 1000, freeBytes: 400, isRoot: false, isRemovable: true)
        let started = expectation(description: "Slow background disk query started")
        let published = expectation(description: "The new session can publish after the old query finishes")
        var publishedIDs: [String] = []
        var sawFresh = false
        let observation = manager.$diskDevices.sink { devices in
            XCTAssertTrue(Thread.isMainThread)
            publishedIDs.append(contentsOf: devices.map(\.id))
            if devices == [fresh], !sawFresh {
                sawFresh = true
                published.fulfill()
            }
        }
        defer { observation.cancel() }
        manager.startMonitoring()
        manager.refreshDiskDevices {
            XCTAssertFalse(Thread.isMainThread, "Disk enumeration must not block the UI.")
            started.fulfill()
            XCTAssertEqual(releaseRead.wait(timeout: .now() + 5), .success)
            return [old]
        }
        manager.refreshDiskDevices {
            XCTFail("An unfinished scan must not accumulate another disk query.")
            return []
        }
        await fulfillment(of: [started], timeout: 2)
        manager.stopMonitoring()
        XCTAssertTrue(manager.diskDevices.isEmpty)
        manager.startMonitoring()
        releaseRead.signal()
        // Retry scheduling while the old request drains; the production timer stays at 60 seconds.
        for _ in 0..<100 {
            if sawFresh { break }
            manager.refreshDiskDevices { [fresh] }
            try await Task.sleep(for: .milliseconds(20))
        }
        await fulfillment(of: [published], timeout: 2)
        XCTAssertEqual(manager.diskDevices, [fresh])
        XCTAssertFalse(publishedIDs.contains(old.id), "Restarting must invalidate the previous session's result.")
    }

    func testCPUTemperatureStopsAfterFirstValidPrimarySensor() {
        var queries: [String] = []
        let values: [String: Double] = ["missing": .nan, "zero": 0, "hot": 110, "first": 52, "later": 61]
        let temperature = CPUSensorCollector.readTemperature(
            primaryKeys: ["unavailable", "missing", "zero", "hot", "first", "later"], fallbackKeys: ["fallback"]
        ) { key in
            queries.append(key)
            return values[key]
        }
        XCTAssertEqual(temperature.celsius, 52)
        XCTAssertEqual(queries, ["unavailable", "missing", "zero", "hot", "first"])
    }

    func testCPUTemperatureFallbackStillAveragesAllValidSensors() {
        var queries: [String] = []
        let values: [String: Double] = ["primary": -1, "a": 40, "b": 60, "invalid": .infinity, "limit": 110]
        let temperature = CPUSensorCollector.readTemperature(
            primaryKeys: ["primary"], fallbackKeys: ["a", "b", "invalid", "limit", "unavailable"]
        ) { key in
            queries.append(key)
            return values[key]
        }
        XCTAssertEqual(temperature.celsius, 50)
        XCTAssertEqual(queries, ["primary", "a", "b", "invalid", "limit", "unavailable"])
        XCTAssertNil(CPUSensorCollector.readTemperature(primaryKeys: ["a"], fallbackKeys: ["b"]) { _ in nil }.celsius)
    }

    func testFullscreenVerificationQueriesEachAppOnceAcrossDisplays() {
        let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: 1512, y: -100, width: 2560, height: 1440)
        let other = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let candidates = [
            FullscreenWindowVerifier.Candidate(processID: 123, bundleIdentifier: "browser", screenName: "Retina", quartzFrame: builtIn),
            FullscreenWindowVerifier.Candidate(processID: 123, bundleIdentifier: "browser", screenName: "External", quartzFrame: external),
            FullscreenWindowVerifier.Candidate(processID: 123, bundleIdentifier: "browser", screenName: "Other", quartzFrame: other)
        ]
        var requests = 0
        let verified = FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: [], accessibilityTrusted: true) { pid, frames in
            requests += 1
            XCTAssertEqual(pid, 123)
            XCTAssertEqual(frames.count, 3)
            return [builtIn, external]
        }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(verified.map(\.screenName), ["Retina", "External"])
    }

    func testSpaceConfirmedFullscreenAvoidsAXAndKeepsFinderExcluded() {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let candidates = [
            FullscreenWindowVerifier.Candidate(processID: 10, bundleIdentifier: "player", screenName: "External", quartzFrame: frame),
            FullscreenWindowVerifier.Candidate(processID: 11, bundleIdentifier: "com.apple.finder", screenName: "Retina", quartzFrame: frame)
        ]
        let verified = FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: ["External", "Retina"], accessibilityTrusted: true) { _, _ in
            XCTFail("The active fullscreen Space already confirms this display.")
            return []
        }
        XCTAssertEqual(verified.map(\.screenName), ["External"])
        XCTAssertEqual(verified.first?.bundleIdentifier, "player")
    }

    func testFullscreenWithoutAXPermissionPreservesFrameBasedFallback() {
        let candidates = [FullscreenWindowVerifier.Candidate(processID: 10, bundleIdentifier: "player", screenName: "Retina", quartzFrame: .zero)]
        let verified = FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: [], accessibilityTrusted: false) { _, _ in
            XCTFail("No AX calls should be made without permission.")
            return []
        }
        XCTAssertEqual(verified.map(\.screenName), ["Retina"])
    }

    func testBrowserFullscreenIsDetectedBeforeSpaceAnimationFinishes() {
        let frame = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        let candidates = [FullscreenWindowVerifier.Candidate(processID: 10, bundleIdentifier: "browser", screenName: "External", quartzFrame: frame)]
        let verified = FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: [], accessibilityTrusted: true) { _, _ in [frame] }
        XCTAssertEqual(verified.map(\.screenName), ["External"])
    }

    func testMaximizedWindowAndFullscreenOnAnotherDisplayDoNotConfirmCandidate() {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let candidates = [FullscreenWindowVerifier.Candidate(processID: 10, bundleIdentifier: "browser", screenName: "Retina", quartzFrame: frame)]
        XCTAssertTrue(FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: [], accessibilityTrusted: true) { _, _ in [] }.isEmpty)
        XCTAssertTrue(FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: [], accessibilityTrusted: true) { _, _ in
            [frame.offsetBy(dx: 1920, dy: 0)]
        }.isEmpty)
    }

    func testFullscreenFrameToleranceRemainsThreePoints() {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let candidates = [FullscreenWindowVerifier.Candidate(processID: 10, bundleIdentifier: "player", screenName: "External", quartzFrame: frame)]
        let near = FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: [], accessibilityTrusted: true) { _, _ in
            [CGRect(x: 3, y: -3, width: 1917, height: 1083)]
        }
        XCTAssertEqual(near.count, 1)
        let far = FullscreenWindowVerifier.nativeCandidates(candidates, spaceScreens: [], accessibilityTrusted: true) { _, _ in
            [frame.offsetBy(dx: 4, dy: 0)]
        }
        XCTAssertTrue(far.isEmpty)
    }

    func testFullscreenUsesActiveSpaceOnTheCorrectDisplay() {
        let rows: [[String: Any]] = [
            ["Display Identifier": "external", "Current Space": ["type": 4], "Spaces": [["type": 0], ["type": 4]]],
            ["Display Identifier": "built-in", "Current Space": ["type": 0], "Spaces": [["type": 0], ["type": 4]]]
        ]
        XCTAssertEqual(FullscreenDisplaySpaces.fullscreenScreens(rows: rows,
            displayNames: ["external": "LECOO", "built-in": "Retina"], primaryName: "LECOO"), ["LECOO"])
    }

    func testLeavingFullscreenDoesNotKeepAnInactiveFullscreenWindowHidden() {
        let desktop: [[String: Any]] = [["Display Identifier": "external", "Current Space": ["type": 0],
                                        "Spaces": [["type": 4], ["type": 0]]]]
        XCTAssertTrue(FullscreenDisplaySpaces.fullscreenScreens(rows: desktop,
            displayNames: ["external": "LECOO"], primaryName: "LECOO").isEmpty)
    }

    func testFullscreenSupportsPrimaryAliasAndIgnoresDisconnectedDisplays() {
        let rows: [[String: Any]] = [
            ["Display Identifier": "Main", "Current Space": ["type": 4]],
            ["Display Identifier": "unplugged", "Current Space": ["type": 4]]
        ]
        XCTAssertEqual(FullscreenDisplaySpaces.fullscreenScreens(rows: rows,
            displayNames: [:], primaryName: "LECOO"), ["LECOO"])
    }

    @MainActor
    func testExternalFullscreenClosesPanelAndRestoresOpeningAfterExit() {
        let external = DynamicIslandViewModel(screen: "Test External")
        let builtIn = DynamicIslandViewModel(screen: "Test Built-in")
        defer { external.destroy(); builtIn.destroy() }
        external.open()
        builtIn.open()
        XCTAssertEqual(external.notchState, .open)
        external.applyFullscreenPresentation(.init(hide: true, external: true))
        XCTAssertTrue(external.isExternalFullscreen)
        XCTAssertTrue(external.hideOnClosed)
        XCTAssertEqual(external.notchState, .closed)
        external.open()
        XCTAssertEqual(external.notchState, .closed, "Hover and shortcuts must not reveal the panel in fullscreen.")
        XCTAssertFalse(builtIn.isExternalFullscreen)
        XCTAssertEqual(builtIn.notchState, .open, "Another display must retain its own presentation.")
        external.applyFullscreenPresentation(.init(hide: false, external: false))
        external.open()
        XCTAssertEqual(external.notchState, .open)
    }

    func testSummaryOnlyAppearsOnClosedExternalDisplays() {
        XCTAssertTrue(StatsCompactSummaryLayout.showsSummary(isBuiltIn: false, isClosed: true, enabled: true))
        XCTAssertFalse(StatsCompactSummaryLayout.showsSummary(isBuiltIn: true, isClosed: true, enabled: true))
        XCTAssertFalse(StatsCompactSummaryLayout.showsSummary(isBuiltIn: false, isClosed: false, enabled: true))
        XCTAssertFalse(StatsCompactSummaryLayout.showsSummary(isBuiltIn: nil, isClosed: true, enabled: true))
        XCTAssertFalse(StatsCompactSummaryLayout.showsSummary(isBuiltIn: false, isClosed: true, enabled: false))
    }

    func testPlaybackKeepsOriginalLiveActivityOnBothDisplays() {
        XCTAssertFalse(StatsCompactSummaryLayout.showsSummary(isBuiltIn: false, isClosed: true, enabled: true, hasActiveMedia: true))
        XCTAssertFalse(StatsCompactSummaryLayout.showsSummary(isBuiltIn: true, isClosed: true, enabled: true, hasActiveMedia: true))
        XCTAssertTrue(StatsCompactSummaryLayout.showsSummary(isBuiltIn: false, isClosed: true, enabled: true, hasActiveMedia: false))
    }

    @MainActor
    func testMusicSpectrumFollowsPlaybackAndWindowLifecycle() throws {
        let spectrum = AudioSpectrum(frame: NSRect(x: 0, y: 0, width: 24, height: 14))
        spectrum.setPlaying(false)
        let window = NSWindow(contentRect: spectrum.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = spectrum
        let bars = try XCTUnwrap(spectrum.layer?.sublayers)
        XCTAssertFalse(bars.isEmpty)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: "scaleY") == nil })
        spectrum.setPlaying(true)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: "scaleY") != nil })
        let firstCurve = try XCTUnwrap(bars.first?.animation(forKey: "scaleY") as? CAKeyframeAnimation)
        spectrum.setPlaying(true) // SwiftUI telemetry refreshes must not restart the curve.
        let refreshedCurve = try XCTUnwrap(bars.first?.animation(forKey: "scaleY") as? CAKeyframeAnimation)
        XCTAssertEqual(firstCurve.values as? [CGFloat], refreshedCurve.values as? [CGFloat])
        spectrum.setPlaying(false)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: "scaleY") == nil })
        XCTAssertTrue(bars.allSatisfy { abs($0.transform.m22 - 0.35) < 0.001 })
        window.contentView = nil
        XCTAssertTrue(bars.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
        spectrum.setPlaying(true)
        XCTAssertTrue(bars.allSatisfy { ($0.animationKeys() ?? []).isEmpty }, "Hidden visualizers must not animate.")
        window.contentView = spectrum
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: "scaleY") != nil }, "Reopening the notch must restore playback motion.")
    }

    func testBuiltInCodexDotDoesNotWidenOrClipTheNotch() {
        for width: CGFloat in [179, 230, 300] {
            let base = CGSize(width: width, height: 32)
            XCTAssertEqual(CodexTaskIndicatorLayout.reservedSize(from: base, isVisible: true, isBuiltIn: true), base)
            let leftEdge = CodexTaskIndicatorLayout.detachedBadgeOffset(surfaceWidth: width)
                - CodexTaskIndicatorLayout.detachedBadgeSize / 2
            XCTAssertGreaterThanOrEqual(leftEdge, width / 2 + 4)
        }
        XCTAssertEqual(CodexTaskIndicatorLayout.idleSurfaceWidth(physicalWidth: 179, fallbackWidth: 230), 183)
        XCTAssertEqual(CodexTaskIndicatorLayout.idleSurfaceWidth(physicalWidth: 0, fallbackWidth: 230), 230)
    }

    func testListeningModeRequiresExplicitCurrentValue() {
        XCTAssertEqual(AirPodsListeningMode.from("LsnM ANC" as Any), .noiseCancellation)
        XCTAssertEqual(AirPodsListeningMode.from("activeNoiseControlMode = 2" as Any), .transparency)
        XCTAssertEqual(AirPodsListeningMode.from(userInfo: ["noiseControlMode": 1]), .noiseCancellation)
        XCTAssertNil(AirPodsListeningMode.from("supported modes: noise cancellation, transparency" as Any))
        XCTAssertNil(AirPodsListeningMode.from("Bluetooth performance changed" as Any))
        XCTAssertNil(AirPodsListeningMode.from(userInfo: ["capabilities": "Transparency NoiseCancellation"]))
        XCTAssertNil(AirPodsListeningMode.from(userInfo: ["conversationAwareness": true]))
    }

    @MainActor
    func testStoppingDiscardsPendingTelemetry() async throws {
        let manager = StatsManager.makeForTesting()
        defer { manager.stopMonitoring() }
        manager.startMonitoring()
        // Let the first monitoring tick enqueue its background hardware request.
        await Task.yield()
        manager.stopMonitoring()
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(manager.isMonitoring)
        XCTAssertTrue(manager.hardware.sensors.isEmpty)
        XCTAssertNil(manager.hardware.battery)
        XCTAssertNil(manager.networkProcesses)
        XCTAssertNil(manager.diskProcesses)
        XCTAssertNil(manager.cpuTemperature.celsius)
        XCTAssertNil(manager.cpuFrequency)
        XCTAssertTrue(manager.diskDevices.isEmpty)
    }

    @MainActor
    func testCollapsedSummaryMonitoringPolicy() async throws {
        let manager = StatsManager.makeForTesting()
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain); manager.stopMonitoring() }
        var arguments = previous
        arguments["enableStatsFeature"] = true
        arguments["showCollapsedStats"] = true
        arguments["statsStopWhenNotchCloses"] = true
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        manager.updateMonitoringState(notchIsOpen: false, currentView: "other")
        XCTAssertTrue(manager.isMonitoring, "The collapsed summary needs live telemetry even with the close timeout enabled.")
        arguments["enableStatsFeature"] = false
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        manager.updateMonitoringState(notchIsOpen: false, currentView: "other")
        XCTAssertFalse(manager.isMonitoring, "Disabling Stats must stop background sampling.")
        arguments["enableStatsFeature"] = true
        arguments["showCollapsedStats"] = false
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        manager.startMonitoring()
        manager.updateMonitoringState(notchIsOpen: false, currentView: "other")
        manager.setCompactDetailsVisible(true)
        try await Task.sleep(for: .milliseconds(3200))
        XCTAssertTrue(manager.isMonitoring, "An open detail panel must keep sampling past a pending close timeout.")
        manager.setCompactDetailsVisible(false)
        try await Task.sleep(for: .milliseconds(3200))
        XCTAssertFalse(manager.isMonitoring, "Dismissing details must restore the close timeout.")
    }

    @MainActor
    func testModuleViewsRenderWithRealHardware() async throws {
        let defaults = UserDefaults.standard
        let previousArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var activeArguments = previousArguments
        activeArguments["enableStatsFeature"] = true
        activeArguments["showCollapsedStats"] = false
        activeArguments["statsUpdateInterval"] = 1.0
        activeArguments["showNetworkGraph"] = false
        activeArguments["showDiskGraph"] = false
        defaults.setVolatileDomain(activeArguments, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain) }
        let manager = StatsManager.shared
        manager.startMonitoring()
        manager.setCompactDetailsVisible(true)
        defer { manager.stopMonitoring() }
        for _ in 0..<16 {
            if manager.networkProcesses?.isEmpty == false && manager.diskProcesses?.isEmpty == false && !manager.diskDevices.isEmpty { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertFalse(manager.getProcessesRankedByMemory().isEmpty)
        XCTAssertFalse(manager.diskProcesses?.isEmpty ?? true)
        XCTAssertFalse(manager.diskDevices.isEmpty, "The background scan must still populate real disk details.")
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/stats-previews", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func render<V: View>(_ view: V, name: String, width: CGFloat = 430, height: CGFloat = StatsPanelLayout.height, scheme: ColorScheme = .dark) throws {
            let host = NSHostingView(rootView: view.preferredColorScheme(scheme))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 3000)
            try png.write(to: directory.appendingPathComponent(name + ".png"))
            window.close()
        }
        for module in SystemStatsModule.allCases {
            try render(SystemStatsModulePopover(module: module), name: module.rawValue)
        }
        for type in [ProcessRankingType.cpu, .memory, .gpu, .network, .disk] {
            try render(RankedProcessPopover(rankingType: type), name: "details-" + type.icon)
        }
        try render(RankedProcessPopover(rankingType: .memory), name: "memory-light", scheme: .light)
        let summaryWidth = StatsCompactSummaryLayout.surfaceWidth
        XCTAssertLessThan(summaryWidth, 340, "External summaries must not reserve a camera lane.")
        try render(StatsCompactSummary(height: 34)
            .environmentObject(DynamicIslandViewModel())
            .padding(.horizontal, StatsCompactSummaryLayout.horizontalPadding).background(.black),
            name: "collapsed-summary", width: summaryWidth, height: 34)
        if let builtIn = NSScreen.screens.first(where: { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
        }) {
            let music = MusicManager.shared
            let wasPlaying = music.isPlaying
            let wasIdle = music.isPlayerIdle
            defer { music.isPlaying = wasPlaying; music.isPlayerIdle = wasIdle }
            music.isPlaying = false
            music.isPlayerIdle = true
            let model = DynamicIslandViewModel(screen: builtIn.localizedName)
            try render(ContentView().environmentObject(model).environmentObject(WebcamManager.shared),
                       name: "built-in-actual-closed", width: 640, height: 64)
        }
        try render(StatsCard(title: String(localized: "Top Processes")) {
            ProcessIOList(processes: manager.networkProcesses, incomingLabel: String(localized: "Download"), outgoingLabel: String(localized: "Upload"))
        }.padding(16), name: "network-processes", height: 440)
        try render(StatsCard(title: String(localized: "Top Processes")) {
            ProcessIOList(processes: manager.diskProcesses, incomingLabel: String(localized: "Read"), outgoingLabel: String(localized: "Write"))
        }.padding(16), name: "disk-processes", height: 440)
        let health = DiskSMARTCollector().collect()
        try render(ScrollView { DiskHealthStatsView(readings: health).padding(16) }, name: "disk-health")
        // Process-local overrides exercise all nine cards without writing user preferences.
        let oldArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = oldArguments
        for key in ["showCpuGraph", "showMemoryGraph", "showGpuGraph", "showNetworkGraph", "showDiskGraph",
                    "showSensorsGraph", "showBatteryGraph", "showBluetoothGraph", "showClockGraph"] {
            arguments[key] = true
        }
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(oldArguments, forName: UserDefaults.argumentDomain) }
        XCTAssertEqual(NotchStatsView().availableGraphs.count, 9)
        try render(NotchStatsView().statsGridLayout.padding(12).background(Color.black), name: "all-cards", width: 640, height: 384)

    }
}
