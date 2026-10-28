/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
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

import CoreAudio
import Combine
import Defaults
import XCTest
@testable import Atoll

/// Covers the decisions the per-app volume feature makes before it touches
/// CoreAudio: which apps get a tap, what gain that tap runs at, how helper
/// processes are folded into the app the user recognises, and the row order.
final class PerAppVolumeTests: XCTestCase {

    func testAudioSnapshotGroupsHelpersAndExcludesOurOwnOutput() {
        let snapshot = PerAppVolumeManager.AudioSnapshot(processes: [
            .init(id: 3, bundleIdentifier: "com.player.helper", isPlaying: true),
            .init(id: 1, bundleIdentifier: "com.player", isPlaying: false),
            .init(id: 9, bundleIdentifier: "com.atoll", isPlaying: true)
        ], outputDeviceUID: nil)
        let apps = PerAppVolumeManager.audioApps(snapshot: snapshot, runningIdentifiers: ["com.player", "com.atoll"],
                                                 names: ["com.player": "Player"], ownIdentifier: "com.atoll")
        XCTAssertEqual(apps, [AudioApp(bundleIdentifier: "com.player", name: "Player", isPlaying: true, processObjectIDs: [1, 3])])
    }

    @MainActor
    func testAudioRefreshRunsOffMainAndCoalescesRepeatedRequests() async {
        let originalEnabled = Defaults[.enablePerAppVolume]
        Defaults[.enablePerAppVolume] = true
        defer { Defaults[.enablePerAppVolume] = originalEnabled }
        let firstStarted = expectation(description: "First query started")
        let latestApplied = expectation(description: "Latest snapshot applied")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let lock = NSLock()
        var reads = 0
        let manager = PerAppVolumeManager(readAudioSnapshot: {
            XCTAssertFalse(Thread.isMainThread)
            lock.lock()
            reads += 1
            let read = reads
            lock.unlock()
            if read == 1 {
                firstStarted.fulfill()
                _ = release.wait(timeout: .now() + 3)
            }
            return .init(processes: [.init(id: UInt32(read), bundleIdentifier: "test.snapshot.\(read)", isPlaying: true)], outputDeviceUID: nil)
        })
        let subscription = manager.$apps.dropFirst().sink { apps in
            if apps.first?.bundleIdentifier == "test.snapshot.2" { latestApplied.fulfill() }
        }
        defer { subscription.cancel() }
        manager.refreshApps()
        await fulfillment(of: [firstStarted], timeout: 3)
        manager.refreshApps()
        manager.refreshApps()
        manager.refreshApps()
        release.signal()
        await fulfillment(of: [latestApplied], timeout: 3)
        lock.lock()
        let totalReads = reads
        lock.unlock()
        XCTAssertEqual(totalReads, 2)
        XCTAssertEqual(manager.apps.first?.bundleIdentifier, "test.snapshot.2")
    }

    // MARK: - needsTap

    func testAppAtFullVolumeAndUnmutedIsNotTapped() {
        // The whole point of the check: Atoll must not insert itself into the
        // audio path of every app on the Mac just to list it.
        XCTAssertFalse(PerAppVolumeManager.needsTap(volume: 1.0, isMuted: false))
    }

    func testAnyAdjustmentRequiresATap() {
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: 0.5, isMuted: false))
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: 0.0, isMuted: false))
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: 1.0, isMuted: true))
    }

    func testOutOfRangeVolumesClampBeforeTheTapDecision() {
        // A stored 1.4 would otherwise read as "adjusted" forever, holding a
        // tap that applies a gain of exactly 1.
        XCTAssertFalse(PerAppVolumeManager.needsTap(volume: 1.4, isMuted: false))
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: -0.2, isMuted: false))
    }

    // MARK: - effectiveGain

    func testGainFollowsVolumeWhenUnmuted() {
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 0.25, isMuted: false), 0.25)
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 1.0, isMuted: false), 1.0)
    }

    func testMuteWinsOverTheSlider() {
        // Changing the level of a muted app must not make it audible again.
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 0.8, isMuted: true), 0)
    }

    func testGainIsClamped() {
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 3.0, isMuted: false), 1.0)
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: -1.0, isMuted: false), 0.0)
    }

    // MARK: - percentLabel

    func testPercentLabelRoundsToWholePercent() {
        XCTAssertEqual(PerAppVolumeManager.percentLabel(0), "0%")
        XCTAssertEqual(PerAppVolumeManager.percentLabel(0.5), "50%")
        XCTAssertEqual(PerAppVolumeManager.percentLabel(0.333), "33%")
        XCTAssertEqual(PerAppVolumeManager.percentLabel(1), "100%")
    }

    // MARK: - canonicalBundleIdentifier

    func testRunningAppKeepsItsOwnIdentifier() {
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier("com.spotify.client", among: ["com.spotify.client"]),
            "com.spotify.client"
        )
    }

    func testHelperProcessRollsUpToItsParentApp() {
        // CoreAudio reports TIDAL's audio under the player helper, which is not
        // an app the user would recognise in a list.
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier(
                "com.tidal.desktop.player",
                among: ["com.tidal.desktop"]
            ),
            "com.tidal.desktop"
        )
    }

    func testLongestRunningAncestorWins() {
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier(
                "com.foo.bar.helper.renderer",
                among: ["com.foo", "com.foo.bar"]
            ),
            "com.foo.bar"
        )
    }

    func testUnknownProcessKeepsItsOwnIdentifier() {
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier("com.unknown.thing", among: []),
            "com.unknown.thing"
        )
    }

    func testSingleComponentIdentifierIsLeftAlone() {
        // The roll-up loop must not run itself down to an empty string.
        XCTAssertEqual(PerAppVolumeManager.canonicalBundleIdentifier("coreaudiod", among: []), "coreaudiod")
    }

    // MARK: - sorting

    func testPlayingAppsSortAboveEverythingElse() {
        let apps = [
            makeApp("com.b", name: "Bravo", isPlaying: false),
            makeApp("com.a", name: "Alpha", isPlaying: true)
        ]

        let sorted = PerAppVolumeManager.sorted(apps, adjusted: { _ in false })
        XCTAssertEqual(sorted.map(\.bundleIdentifier), ["com.a", "com.b"])
    }

    func testAdjustedAppsSortAboveUntouchedOnes() {
        let apps = [
            makeApp("com.a", name: "Alpha", isPlaying: false),
            makeApp("com.z", name: "Zulu", isPlaying: false)
        ]

        // Alphabetical order would put Alpha first; the adjustment overrides it.
        let sorted = PerAppVolumeManager.sorted(apps, adjusted: { $0 == "com.z" })
        XCTAssertEqual(sorted.map(\.bundleIdentifier), ["com.z", "com.a"])
    }

    func testOtherwiseAppsSortByName() {
        let apps = [
            makeApp("com.c", name: "Charlie", isPlaying: false),
            makeApp("com.a", name: "alpha", isPlaying: false),
            makeApp("com.b", name: "Bravo", isPlaying: false)
        ]

        let sorted = PerAppVolumeManager.sorted(apps, adjusted: { _ in false })
        XCTAssertEqual(sorted.map(\.name), ["alpha", "Bravo", "Charlie"])
    }

    // MARK: - fallbackName

    func testFallbackNameUsesTheLastIdentifierComponent() {
        XCTAssertEqual(PerAppVolumeManager.fallbackName(for: "com.example.Widget"), "Widget")
        XCTAssertEqual(PerAppVolumeManager.fallbackName(for: "coreaudiod"), "coreaudiod")
    }

    // MARK: - Helpers

    private func makeApp(_ identifier: String, name: String, isPlaying: Bool) -> AudioApp {
        AudioApp(
            bundleIdentifier: identifier,
            name: name,
            isPlaying: isPlaying,
            processObjectIDs: [AudioObjectID(1)]
        )
    }
}
