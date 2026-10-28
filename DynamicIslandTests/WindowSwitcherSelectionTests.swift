import XCTest
@testable import Atoll

final class WindowSwitcherSelectionTests: XCTestCase {
    func testForwardAndReverseCycleWindowsRatherThanApplications() {
        var selection = WindowSwitcherSelection()
        selection.reset(count: 3, initialStep: 1)
        XCTAssertEqual(selection.index, 1)
        selection.move(1)
        XCTAssertEqual(selection.index, 2)
        selection.move(1)
        XCTAssertEqual(selection.index, 0)
        selection.move(-1)
        XCTAssertEqual(selection.index, 2)
        selection.reset(count: 3, initialStep: -1)
        XCTAssertEqual(selection.index, 2)
    }

    func testRapidTabsBeforeDiscoveryAndForegroundWithoutAWindow() {
        var selection = WindowSwitcherSelection()
        // Four Tab presses can arrive before the asynchronous catalog finishes.
        selection.reset(count: 3, initialStep: 4)
        XCTAssertEqual(selection.index, 1)
        selection.reset(count: 3, initialStep: 1, hasCurrentWindow: false)
        XCTAssertEqual(selection.index, 0)
        selection.reset(count: 3, initialStep: -1, hasCurrentWindow: false)
        XCTAssertEqual(selection.index, 2)
    }

    func testClosedWindowsAndEmptyCatalogDoNotLeaveAnInvalidIndex() {
        var selection = WindowSwitcherSelection()
        selection.reset(count: 5, initialStep: 4)
        selection.reset(count: 0, initialStep: 1)
        selection.move(-1)
        XCTAssertEqual(selection.index, 0)
        selection.reset(count: 1, initialStep: -10)
        selection.move(100)
        XCTAssertEqual(selection.index, 0)
    }
}

// AltTab reference layout regression tests (GPL-3.0).

/// Pins the switcher's grid arithmetic: where each tile goes, when a row wraps, the two totals the panel is
/// sized from, how a short row is centered, and which appearance size **auto** settles on. Pure numbers in,
/// numbers out — no AppKit, no screen, no `Appearance`.
///
/// Groups: A one row · B wrapping · C right-to-left · D tile size (the shape of #6010) · E centering ·
/// F the auto size.
final class WindowSwitcherTileGridLayoutTests: XCTestCase {
    private let padding = CGFloat(5)
    private let tileHeight = CGFloat(100)

    func testApplicationSectionStartsBelowAllWindowsAndKeepsInputIndexes() {
        let input = WindowSwitcherTileGridLayout.Input(widths: [40, 40, 40, 40], tileHeight: 100, widthMax: 100, padding: 5)
        let result = WindowSwitcherTileGridLayout.computeSections(input, applications: [0, 2], applicationHeight: 60, headerHeight: 20)
        XCTAssertEqual(result.rows, [[1, 3], [0, 2]])
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 155), CGPoint(x: 5, y: 25),
                                        CGPoint(x: 50, y: 155), CGPoint(x: 50, y: 25)])
        XCTAssertEqual(result.sections, [.init(isApplication: false, y: 5), .init(isApplication: true, y: 135)])
        XCTAssertEqual(result.maxY, 220)
        XCTAssertEqual(result.maxX, 95)
    }

    func testApplicationSectionWrapsIndependently() {
        let input = WindowSwitcherTileGridLayout.Input(widths: [90, 40, 40, 40], tileHeight: 100, widthMax: 100, padding: 5)
        let result = WindowSwitcherTileGridLayout.computeSections(input, applications: [1, 2, 3], applicationHeight: 60, headerHeight: 20)
        XCTAssertEqual(result.rows, [[0], [1, 2], [3]])
        XCTAssertEqual(result.origins.map { $0.y }, [25, 155, 155, 220])
        XCTAssertEqual(result.maxY, 285)
    }

    func testApplicationOnlyResultsHaveNoEmptyWindowSection() {
        let input = WindowSwitcherTileGridLayout.Input(widths: [40], tileHeight: 100, widthMax: 100, padding: 5)
        let result = WindowSwitcherTileGridLayout.computeSections(input, applications: [0], applicationHeight: 60, headerHeight: 20)
        XCTAssertEqual(result.sections, [.init(isApplication: true, y: 5)])
        XCTAssertEqual(result.rows, [[0]])
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 25)])
        XCTAssertEqual(result.maxY, 90)
    }

    func testWindowOnlyResultsHaveNoEmptyApplicationSection() {
        let input = WindowSwitcherTileGridLayout.Input(widths: [40], tileHeight: 100, widthMax: 100, padding: 5)
        let result = WindowSwitcherTileGridLayout.computeSections(input, applications: [], applicationHeight: 60, headerHeight: 20)
        XCTAssertEqual(result.sections, [.init(isApplication: false, y: 5)])
        XCTAssertEqual(result.maxY, 130)
    }

    func testSectionsPreserveRtlPlacement() {
        let input = WindowSwitcherTileGridLayout.Input(widths: [40, 40], tileHeight: 100, widthMax: 100, padding: 5, isLeftToRight: false)
        let result = WindowSwitcherTileGridLayout.computeSections(input, applications: [1], applicationHeight: 60, headerHeight: 20)
        XCTAssertEqual(result.origins, [CGPoint(x: 55, y: 25), CGPoint(x: 55, y: 155)])
        XCTAssertEqual(result.rows, [[0], [1]])
        XCTAssertEqual(result.maxX, 50)
    }

    func testEmptySectionLayoutKeepsEmptyGridBehavior() {
        let input = WindowSwitcherTileGridLayout.Input(widths: [], tileHeight: 100, widthMax: 100, padding: 5)
        XCTAssertEqual(WindowSwitcherTileGridLayout.computeSections(input, applications: [], applicationHeight: 60, headerHeight: 20),
                       WindowSwitcherTileGridLayout.compute(input))
    }

    private func layout(_ widths: [CGFloat], widthMax: CGFloat, tileHeight: CGFloat? = nil,
                        isLeftToRight: Bool = true) -> WindowSwitcherTileGridLayout.Result {
        WindowSwitcherTileGridLayout.compute(WindowSwitcherTileGridLayout.Input(widths: widths, tileHeight: tileHeight ?? self.tileHeight,
            widthMax: widthMax, padding: padding, isLeftToRight: isLeftToRight))
    }

    // MARK: - A. One row

    func testTilesAdvanceByTheirOwnWidthPlusPadding() {
        let result = layout([40, 40], widthMax: 100)
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 5), CGPoint(x: 50, y: 5)])
        XCTAssertEqual(result.rows, [[0, 1]])
        XCTAssertEqual(result.maxX, 95)
        XCTAssertEqual(result.maxY, 110)
    }

    func testEmptyGridStillReservesOneRow() {
        let result = layout([], widthMax: 100)
        XCTAssertEqual(result.origins, [])
        XCTAssertEqual(result.rows, [[]])
        XCTAssertEqual(result.maxX, 0)
        XCTAssertEqual(result.maxY, 110)
    }

    func testSingleTileFillsTheGridExactly() {
        let result = layout([90], widthMax: 100)
        XCTAssertEqual(result.rows, [[0]])
        XCTAssertEqual(result.maxX, 100)
    }

    // MARK: - B. Wrapping

    func testATileThatWouldCrossTheEdgeStartsANewRow() {
        let result = layout([40, 40, 40], widthMax: 100)
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 5), CGPoint(x: 50, y: 5), CGPoint(x: 5, y: 110)])
        XCTAssertEqual(result.rows, [[0, 1], [2]])
        XCTAssertEqual(result.maxX, 95)
        XCTAssertEqual(result.maxY, 215)
    }

    func testEachRowIsOneTileHeightPlusPaddingBelowTheLast() {
        let result = layout([90, 90, 90, 90], widthMax: 100)
        XCTAssertEqual(result.origins.map { $0.y }, [5, 110, 215, 320])
        XCTAssertEqual(result.rows, [[0], [1], [2], [3]])
        XCTAssertEqual(result.maxY, 425)
    }

    func testSingleTileWiderThanTheGrid() {
        let result = layout([200], widthMax: 100)
        XCTAssertEqual(result.rows, [[], [0]])
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 110)])
        XCTAssertEqual(result.maxX, 0)
    }

    // MARK: - C. Right to left

    func testRtlPlacesTilesFromTheRightEdge() {
        let result = layout([40, 40, 40], widthMax: 100, isLeftToRight: false)
        XCTAssertEqual(result.origins, [CGPoint(x: 55, y: 5), CGPoint(x: 10, y: 5), CGPoint(x: 55, y: 110)])
        XCTAssertEqual(result.rows, [[0, 1], [2]])
        XCTAssertEqual(result.maxX, 95)
        XCTAssertEqual(result.maxY, 215)
    }

    func testRtlWrapsWhenTheLeadingEdgeWouldPassZero() {
        let result = layout([90], widthMax: 100, isLeftToRight: false)
        XCTAssertEqual(result.rows, [[0]])
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 5)])
    }

    // MARK: - D. Tile size (the shape of #6010)

    /// A three-line title added two line heights (38pt at the medium appearance) to `labelHeight`, and
    /// `TileView.height` adds `labelHeight` straight into the tile. Every row below the first moved down by
    /// that much, for every window — which is what the report describes as the grid breaking.
    func testATallerTileMovesEveryRowDownByTheDifference() {
        let normal = layout([40, 40, 40], widthMax: 100)
        let inflated = layout([40, 40, 40], widthMax: 100, tileHeight: tileHeight + 38)
        XCTAssertEqual(inflated.origins[2].y - normal.origins[2].y, 38)
        XCTAssertEqual(inflated.maxY - normal.maxY, 76)
        XCTAssertEqual(inflated.rows, normal.rows)
    }

    func testANarrowerGridWrapsSooner() {
        let widths = [40, 40, 40] as [CGFloat]
        XCTAssertEqual(layout(widths, widthMax: 140).rows.count, 1)
        XCTAssertEqual(layout(widths, widthMax: 100).rows.count, 2)
        XCTAssertEqual(layout(widths, widthMax: 50).rows.count, 3)
    }

    func testWiderTilesFitFewerPerRow() {
        XCTAssertEqual(layout([20, 20, 20, 20], widthMax: 120).rows, [[0, 1, 2, 3]])
        XCTAssertEqual(layout([45, 45, 45, 45], widthMax: 120).rows, [[0, 1], [2, 3]])
    }

    // MARK: - E. Centering

    func testAFullRowIsNotMoved() {
        let offsets = WindowSwitcherTileGridLayout.centeringOffsets(rowWidths: [[40, 40]], padding: padding, within: 95)
        XCTAssertEqual(offsets, [0])
    }

    func testAShortRowIsCentered() {
        let offsets = WindowSwitcherTileGridLayout.centeringOffsets(rowWidths: [[40, 40], [40]], padding: padding, within: 95)
        XCTAssertEqual(offsets, [0, 23])
    }

    func testAnEmptyRowGetsNoOffset() {
        let offsets = WindowSwitcherTileGridLayout.centeringOffsets(rowWidths: [[], [40]], padding: padding, within: 95)
        XCTAssertEqual(offsets, [0, 23])
    }

    func testARowWiderThanTheSpaceIsNotPulledBack() {
        let offsets = WindowSwitcherTileGridLayout.centeringOffsets(rowWidths: [[400]], padding: padding, within: 95)
        XCTAssertEqual(offsets, [0])
    }

    // MARK: - F. The auto size

    func testAutoTakesTheFirstSizeThatFits() {
        let heights: [String: CGFloat] = ["large": 200, "medium": 100, "small": 50]
        let picked = WindowSwitcherTileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 300) { heights[$0]! }
        XCTAssertEqual(picked, "large")
    }

    func testAutoFallsThroughToTheNextSize() {
        let heights: [String: CGFloat] = ["large": 200, "medium": 100, "small": 50]
        var measured = [String]()
        let picked = WindowSwitcherTileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 150) {
            measured.append($0)
            return heights[$0]!
        }
        XCTAssertEqual(picked, "medium")
        XCTAssertEqual(measured, ["large", "medium"])
    }

    func testAutoKeepsTheSmallestWhenNothingFits() {
        let heights: [String: CGFloat] = ["large": 200, "medium": 100, "small": 50]
        let picked = WindowSwitcherTileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 10) { heights[$0]! }
        XCTAssertEqual(picked, "small")
    }

    /// In production the measurement applies the size to `Appearance` before laying the grid out, so the
    /// appearance is left on whatever was measured last. It must be the size that is returned.
    func testAutoMeasuresEachCandidateExactlyOnce() {
        var measured = [String]()
        let picked = WindowSwitcherTileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 10) {
            measured.append($0)
            return 999
        }
        XCTAssertEqual(measured, ["large", "medium", "small"])
        XCTAssertEqual(picked, measured.last)
    }
}

final class WindowSwitcherAdmissionTests: XCTestCase {
    private let physical = SwitcherPhysicalSurface(wid: 123, pid: 42, bounds: CGRect(x: 0, y: 0, width: 900, height: 600), level: 0)

    func testMissingAccessibilityIsNotAnExcuseToAdmitEveryCGSurface() {
        XCTAssertFalse(SwitcherWindowAdmissionResolver.resolve(physical, nil).isDestination)
        let standard = SwitcherSemanticSurface(title: "Document", subrole: "AXStandardWindow", role: "AXWindow", isMain: false)
        XCTAssertTrue(SwitcherWindowAdmissionResolver.resolve(physical, standard).isDestination)
    }

    func testCustomWindowRootsAreRecognizedButAuxiliaryPanelsAreNot() {
        let custom = SwitcherSemanticSurface(title: "Video", subrole: nil, role: "AXWindow", isMain: false)
        XCTAssertTrue(SwitcherWindowAdmissionResolver.resolve(physical, custom).isDestination)
        let floating = SwitcherSemanticSurface(title: "Video", subrole: "AXFloatingWindow", role: "AXWindow", isMain: false)
        XCTAssertFalse(SwitcherWindowAdmissionResolver.resolve(physical, floating).isDestination)
    }

    func testChildSurfacesRepresentTheDocumentRatherThanDuplicateIt() {
        let child = SwitcherPhysicalSurface(wid: 124, pid: 42, bounds: physical.bounds, level: 0, parentWid: 123)
        XCTAssertEqual(SwitcherWindowAdmissionResolver.resolve(child, nil), .represent(parentWid: 123, .attachedSurface))
    }

    func testGeometryCentersFixedWidthAppsBelowEveryWindow() {
        let windows = (0..<14).map { _ in WindowSwitcherGeometry.Item(size: CGSize(width: 1440, height: 900), applicationOnly: false) }
        let apps = (0..<2).map { _ in WindowSwitcherGeometry.Item(size: .zero, applicationOnly: true) }
        let layout = WindowSwitcherGeometry.compute(items: windows + apps, screenSize: CGSize(width: 1920, height: 1080), physicalWidth: 600)
        XCTAssertEqual(layout.frames[14].width, 120)
        XCTAssertEqual(layout.frames[15].minX - layout.frames[14].maxX, 1)
        XCTAssertEqual((layout.frames[14].minX + layout.frames[15].maxX) / 2, layout.contentSize.width / 2, accuracy: 1)
        XCTAssertGreaterThan(layout.frames[14].minY, layout.frames.prefix(14).map(\.maxY).max()!)
        XCTAssertLessThanOrEqual(layout.panelSize.height, 1080 * 0.8 + 1)
    }

    func testPanelShrinksToContentInsteadOfStretchingIconsToScreenEdges() {
        let layout = WindowSwitcherGeometry.compute(items: [.init(size: .zero, applicationOnly: true)], screenSize: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(layout.panelSize.width, 376)
        XCTAssertLessThan(layout.panelSize.height, 300)
        XCTAssertEqual(layout.frames[0].midX, layout.contentSize.width / 2, accuracy: 1)
    }
}

// AltTab focus verification regression tests (GPL-3.0).
final class WindowSwitcherFocusOutcomeTests: XCTestCase {
    private let safari: pid_t = 500
    private let terminal: pid_t = 600
    private let finder: pid_t = 700

    func testDeferredRaiseRequiresTheSameNativeFocusAtExecution() {
        XCTAssertTrue(WindowSwitcherFocusOutcome.mayRaise(1, safari, frontPid: safari, focusedWid: 1,
            current: true, now: 10.2, deadline: 11))
        XCTAssertFalse(WindowSwitcherFocusOutcome.mayRaise(1, safari, frontPid: terminal, focusedWid: 1,
            current: true, now: 10.2, deadline: 11))
        XCTAssertFalse(WindowSwitcherFocusOutcome.mayRaise(1, safari, frontPid: safari, focusedWid: 2,
            current: true, now: 10.2, deadline: 11))
        XCTAssertFalse(WindowSwitcherFocusOutcome.mayRaise(1, safari, frontPid: safari, focusedWid: nil,
            current: true, now: 10.2, deadline: 11))
    }

    func testDeferredRaiseStopsAfterTheDeadlineOrANewerAltTab() {
        XCTAssertFalse(WindowSwitcherFocusOutcome.mayRaise(1, safari, frontPid: safari, focusedWid: 1,
            current: true, now: 11.01, deadline: 11))
        XCTAssertFalse(WindowSwitcherFocusOutcome.mayRaise(1, safari, frontPid: safari, focusedWid: 1,
            current: false, now: 10.2, deadline: 11))
    }

    private func surface(_ wid: CGWindowID, _ pid: pid_t,
                         _ frame: CGRect = CGRect(x: 0, y: 0, width: 100, height: 100),
                         layer: Int = 0, alpha: Double = 1) -> WindowSwitcherFocusOutcome.Surface {
        .init(wid: wid, pid: pid, layer: layer, bounds: frame, alpha: alpha)
    }

    func testCurrentTargetCoveredByAnotherAppNeedsARaise() {
        let surfaces = [surface(2, terminal), surface(1, safari)]
        XCTAssertTrue(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, true, surfaces))
    }

    func testCorrectZOrderNeedsNoRaise() {
        let surfaces = [surface(1, safari), surface(2, terminal)]
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, true, surfaces))
    }

    func testSupersededOrNoLongerFrontTargetNeedsNoRaise() {
        let surfaces = [surface(2, terminal), surface(1, safari)]
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, false, surfaces))
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, terminal, true, surfaces))
    }

    func testATargetMissingFromTheScreenNeedsNoRaise() {
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, true, [surface(2, terminal)]))
    }

    func testNonCoveringAndTransparentWindowsNeedNoRaise() {
        let away = CGRect(x: 200, y: 200, width: 100, height: 100)
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, true,
            [surface(2, terminal, away), surface(1, safari)]))
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, true,
            [surface(2, terminal, alpha: 0), surface(1, safari)]))
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, true,
            [surface(2, terminal, layer: 3), surface(1, safari)]))
        XCTAssertFalse(WindowSwitcherFocusOutcome.needsRaise(1, safari, safari, true,
            [surface(2, safari), surface(1, safari)]))
    }

}

final class WindowSwitcherThumbnailPolicyTests: XCTestCase {
    func testNativeScreenshotIsActuallyDownsampledAndNeverEnlarged() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2400, height: 1200, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1200))
        let source = try XCTUnwrap(context.makeImage())
        let prepared = WindowSwitcherThumbnailPolicy.preparedImage(source, pixelSize: CGSize(width: 960, height: 600))
        XCTAssertEqual(prepared.width, 960)
        XCTAssertEqual(prepared.height, 480)
        XCTAssertTrue(WindowSwitcherThumbnailPolicy.preparedImage(prepared,
            pixelSize: CGSize(width: 1920, height: 1200)) === prepared)
    }

    func testRetinaPreviewGetsBackingPixelsRatherThanAnEnlargedOneXThumbnail() {
        let size = WindowSwitcherThumbnailPolicy.pixelSize(source: CGSize(width: 1440, height: 900),
            preview: CGSize(width: 480, height: 300), displayScale: 2, sourceScale: 2)
        XCTAssertEqual(size, CGSize(width: 960, height: 600))
    }

    func testAspectFitDoesNotDistortPortraitWindowsOrUltrawideWindows() {
        XCTAssertEqual(WindowSwitcherThumbnailPolicy.pixelSize(source: CGSize(width: 600, height: 1200),
            preview: CGSize(width: 400, height: 300), displayScale: 2, sourceScale: 2), CGSize(width: 300, height: 600))
        XCTAssertEqual(WindowSwitcherThumbnailPolicy.pixelSize(source: CGSize(width: 2400, height: 600),
            preview: CGSize(width: 400, height: 300), displayScale: 2, sourceScale: 2), CGSize(width: 800, height: 200))
    }

    func testExternalOneXScreenAndNativeSourceLimitAreRespected() {
        XCTAssertEqual(WindowSwitcherThumbnailPolicy.pixelSize(source: CGSize(width: 1440, height: 900),
            preview: CGSize(width: 480, height: 300), displayScale: 1, sourceScale: 2), CGSize(width: 480, height: 300))
        XCTAssertEqual(WindowSwitcherThumbnailPolicy.pixelSize(source: CGSize(width: 200, height: 100),
            preview: CGSize(width: 480, height: 300), displayScale: 2, sourceScale: 1), CGSize(width: 200, height: 100))
    }

    func testOversizedPreviewHasABoundedMemoryFootprint() {
        let size = WindowSwitcherThumbnailPolicy.pixelSize(source: CGSize(width: 7680, height: 4320),
            preview: CGSize(width: 6000, height: 4000), displayScale: 2, sourceScale: 2)
        XCTAssertLessThanOrEqual(size.width * size.height, 2_004_000)
        XCTAssertEqual(size.width / size.height, 16 / 9, accuracy: 0.002)
    }

    func testInvalidWindowBoundsDoNotCreateCaptureRequests() {
        XCTAssertEqual(WindowSwitcherThumbnailPolicy.pixelSize(source: .zero, preview: CGSize(width: 400, height: 300),
            displayScale: 2, sourceScale: 2), .zero)
        XCTAssertEqual(WindowSwitcherThumbnailPolicy.pixelSize(source: CGSize(width: CGFloat.infinity, height: 900),
            preview: CGSize(width: 400, height: 300), displayScale: 2, sourceScale: 2), .zero)
    }
}

final class WindowSwitcherRecentWindowsTests: XCTestCase {
    private func entry(_ id: UInt32, pid: Int32 = 10, app: Bool = false) -> WindowSwitcherRecentWindows.Entry {
        .init(key: .init(pid: pid, id: id), applicationOnly: app)
    }

    func testObservedSameAppWindowFocusSurvivesWindowServerReordering() {
        var recent = WindowSwitcherRecentWindows()
        recent.record(entry(1).key)
        recent.record(entry(2).key)
        XCTAssertEqual(recent.reconcile([entry(1), entry(3), entry(2)]), [2, 0, 1])
        recent.record(entry(1).key)
        XCTAssertEqual(recent.reconcile([entry(2), entry(3), entry(1)]), [2, 0, 1])
    }

    func testWindowlessAppsStayBelowWindowsAndUnknownWindowsKeepTheirOrder() {
        var recent = WindowSwitcherRecentWindows()
        recent.record(entry(4, app: true).key)
        XCTAssertEqual(recent.reconcile([entry(4, app: true), entry(3), entry(2), entry(1, app: true)]), [1, 2, 0, 3])
    }

    func testClosedWindowAndRecycledWindowIDDoNotInheritFocusHistory() {
        var recent = WindowSwitcherRecentWindows()
        recent.record(entry(1).key)
        XCTAssertEqual(recent.reconcile([entry(2)]), [0])
        XCTAssertEqual(recent.reconcile([entry(2), entry(1)]), [0, 1])
        recent.record(entry(1).key)
        XCTAssertEqual(recent.reconcile([entry(2), entry(1, pid: 20)]), [0, 1])
    }
}

final class WindowSwitcherSpatialNavigationTests: XCTestCase {
    private let frames = [CGRect(x: 0, y: 0, width: 100, height: 80),
                          CGRect(x: 110, y: 0, width: 100, height: 80),
                          CGRect(x: 220, y: 0, width: 100, height: 80),
                          CGRect(x: 70, y: 90, width: 100, height: 80),
                          CGRect(x: 180, y: 90, width: 100, height: 80),
                          CGRect(x: 110, y: 180, width: 100, height: 80)]
    private let rows = [[0, 1, 2], [3, 4], [5]]

    func testDownSelectsNearestWindowInTheNextUnevenRow() {
        var selection = WindowSwitcherSelection()
        selection.reset(count: frames.count, initialStep: 2)
        selection.moveVertically(1, rows: rows, frames: frames)
        XCTAssertEqual(selection.index, 4)
        selection.moveVertically(1, rows: rows, frames: frames)
        XCTAssertEqual(selection.index, 5)
    }

    func testUpAndWrapRespectCenteredApplicationRow() {
        var selection = WindowSwitcherSelection()
        selection.reset(count: frames.count, initialStep: 1)
        selection.moveVertically(-1, rows: rows, frames: frames)
        XCTAssertEqual(selection.index, 5)
        selection.moveVertically(1, rows: rows, frames: frames)
        XCTAssertEqual(selection.index, 1)
    }

    func testEmptyOrStaleLayoutCannotMoveSelectionOutOfBounds() {
        var selection = WindowSwitcherSelection()
        selection.reset(count: frames.count, initialStep: 2)
        selection.moveVertically(1, rows: [], frames: frames)
        XCTAssertEqual(selection.index, 2)
        selection.moveVertically(1, rows: [[2], [], [99]], frames: frames)
        XCTAssertEqual(selection.index, 2)
    }
}
