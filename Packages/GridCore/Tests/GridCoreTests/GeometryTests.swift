import CoreGraphics
import Foundation
import Testing
@testable import GridCore

@Suite("Geometry, Coordinates & Hit-Testing")
struct GeometryTests {
    @Test("CoordinateConverter handles primary screen, menu bar, and multi-monitor offsets")
    func coordinateConverterMultiMonitor() {
        let converter = CoordinateConverter(primaryDisplayHeight: 1080)

        // Primary display with 38pt menu bar and 70pt dock at bottom:
        // AppKit visibleFrame: y = 70, height = 972 -> maxY = 1042 -> AX y = 1080 - 1042 = 38
        let appKitVisible = CGRect(x: 0, y: 70, width: 1920, height: 972)
        let axVisible = converter.appKitToAX(appKitVisible)
        #expect(axVisible == CGRect(x: 0, y: 38, width: 1920, height: 972))
        #expect(converter.axToAppKit(axVisible) == appKitVisible)

        // Secondary monitor to the left, taller (1440x1200), top-aligned with primary
        let leftAppKit = CGRect(x: -1440, y: -120, width: 1440, height: 1200)
        let leftAX = converter.appKitToAX(leftAppKit)
        #expect(leftAX == CGRect(x: -1440, y: 0, width: 1440, height: 1200))
        #expect(converter.axToAppKit(leftAX) == leftAppKit)

        // Secondary monitor directly above primary (1920x1080)
        let topAppKit = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
        let topAX = converter.appKitToAX(topAppKit)
        #expect(topAX == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
        #expect(converter.axToAppKit(topAX) == topAppKit)

        let pt = CGPoint(x: 500, y: 200)
        #expect(converter.axToAppKit(converter.appKitToAX(pt)) == pt)
    }

    @Test("FrameCalculator tiles exactly with zero margin/gap and aligns multi-cell spans with gaps")
    func frameCalculatorTilingAndSpans() {
        let screen = CGRect(x: 0, y: 40, width: 1600, height: 1000)

        let tightLayout = GridLayout.uniform(
            name: "Tight",
            rows: 2,
            columns: 4,
            outerMargin: 0,
            cellGap: 0
        )
        let cells = FrameCalculator.cellRects(for: tightLayout, in: screen)
        #expect(cells.count == 2)
        #expect(cells[0].count == 4)
        #expect(cells[0][0] == CGRect(x: 0, y: 40, width: 400, height: 500))
        #expect(cells[1][3] == CGRect(x: 1200, y: 540, width: 400, height: 500))

        // With outer margin 10 and gap 8
        let spacedLayout = GridLayout.uniform(
            name: "Spaced",
            rows: 2,
            columns: 4,
            outerMargin: 10,
            cellGap: 8
        )
        let col0 = FrameCalculator.rect(for: CellSpan(row: 0, column: 0), in: spacedLayout, containerRect: screen)
        let col1 = FrameCalculator.rect(for: CellSpan(row: 0, column: 1), in: spacedLayout, containerRect: screen)
        let col2 = FrameCalculator.rect(for: CellSpan(row: 0, column: 2), in: spacedLayout, containerRect: screen)
        let spanned01 = FrameCalculator.rect(
            for: CellSpan(rowStart: 0, rowEnd: 0, colStart: 0, colEnd: 1),
            in: spacedLayout,
            containerRect: screen
        )

        #expect(col0.minX == screen.minX + 10)
        #expect(col1.minX - col0.maxX == 8)
        // Spanned rect starts at col0.minX and ends at col1.maxX, leaving exactly 8pt gap to col2
        #expect(spanned01.minX == col0.minX)
        #expect(spanned01.maxX == col1.maxX)
        #expect(col2.minX - spanned01.maxX == 8)
    }

    @Test("FrameCalculator.nearestSpan identifies single and multi-cell windows")
    func nearestSpanDetection() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 800)
        let layout = GridLayout.defaultTwoByFour()

        let targetSpan = CellSpan(rowStart: 0, rowEnd: 1, colStart: 1, colEnd: 2)
        let windowFrame = FrameCalculator.rect(for: targetSpan, in: layout, containerRect: screen)
        #expect(FrameCalculator.nearestSpan(for: windowFrame, in: layout, containerRect: screen) == targetSpan)

        // Small floating window centered in bottom-right cell (1, 3)
        let smallWindow = CGRect(x: 1350, y: 550, width: 100, height: 100)
        #expect(
            FrameCalculator.nearestSpan(for: smallWindow, in: layout, containerRect: screen)
                == CellSpan(row: 1, column: 3)
        )
    }

    @Test("ZoneHitTester resolves single cells, vertical/horizontal dividers, and 4-way intersections")
    func zoneHitTesterSingleAndMultiCell() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 800)
        let layout = GridLayout.uniform(name: "2x4", rows: 2, columns: 4, outerMargin: 0, cellGap: 0)

        // Center of cell (0, 0) -> (200, 200)
        let single = ZoneHitTester.hitTest(
            point: CGPoint(x: 200, y: 200),
            in: layout,
            containerRect: screen,
            dividerSpanThreshold: 24
        )
        #expect(single == CellSpan(row: 0, column: 0))

        // On vertical divider between col 0 and col 1 (x = 400, y = 200)
        let horizontalPair = ZoneHitTester.hitTest(
            point: CGPoint(x: 405, y: 200),
            in: layout,
            containerRect: screen,
            dividerSpanThreshold: 24
        )
        #expect(horizontalPair == CellSpan(rowStart: 0, rowEnd: 0, colStart: 0, colEnd: 1))

        // On horizontal divider between row 0 and row 1 (x = 1000, y = 400)
        let verticalPair = ZoneHitTester.hitTest(
            point: CGPoint(x: 1000, y: 392),
            in: layout,
            containerRect: screen,
            dividerSpanThreshold: 24
        )
        #expect(verticalPair == CellSpan(rowStart: 0, rowEnd: 1, colStart: 2, colEnd: 2))

        // 4-way intersection between col 1/2 (x = 800) and row 0/1 (y = 400)
        let quad = ZoneHitTester.hitTest(
            point: CGPoint(x: 800, y: 400),
            in: layout,
            containerRect: screen,
            dividerSpanThreshold: 24
        )
        #expect(quad == CellSpan(rowStart: 0, rowEnd: 1, colStart: 1, colEnd: 2))

        // Auto-span disabled (threshold = 0) picks single cell
        let noAutoSpan = ZoneHitTester.hitTest(
            point: CGPoint(x: 800, y: 400),
            in: layout,
            containerRect: screen,
            dividerSpanThreshold: 0
        )
        #expect(noAutoSpan == CellSpan(row: 1, column: 2))

        // Out of bounds returns nil unless clamped
        #expect(
            ZoneHitTester.hitTest(point: CGPoint(x: -50, y: 100), in: layout, containerRect: screen) == nil
        )
        #expect(
            ZoneHitTester.hitTest(
                point: CGPoint(x: -50, y: 100),
                in: layout,
                containerRect: screen,
                dividerSpanThreshold: 0,
                clampToBounds: true
            ) == CellSpan(row: 0, column: 0)
        )
    }

    @Test("CoordinateConverter handles inverted, zero-sized, fractional, and below-primary rects")
    func coordinateConverterEdgeCases() {
        let converter = CoordinateConverter(primaryDisplayHeight: 1117.5)

        // Inverted rect (negative width and height) is standardized before flipping Y
        let inverted = CGRect(x: 300, y: 500, width: -100, height: -200)
        let expectedStd = CGRect(x: 200, y: 300, width: 100, height: 200)
        #expect(converter.appKitToAX(inverted) == converter.appKitToAX(expectedStd))
        #expect(converter.axToAppKit(inverted) == converter.axToAppKit(expectedStd))

        // Zero-sized rect and zero primary height
        let zeroHeightConverter = CoordinateConverter(primaryDisplayHeight: 0)
        #expect(zeroHeightConverter.appKitToAX(CGRect.zero) == CGRect.zero)
        #expect(zeroHeightConverter.axToAppKit(CGPoint(x: 42, y: -10)) == CGPoint(x: 42, y: 10))

        // Monitor positioned below primary in AppKit (negative Y) maps to Y > primaryDisplayHeight in AX
        let belowAppKit = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let belowAX = converter.appKitToAX(belowAppKit)
        #expect(belowAX == CGRect(x: 0, y: 1117.5, width: 1920, height: 1080))
        #expect(converter.axToAppKit(belowAX) == belowAppKit)
    }

    @Test("FrameCalculator handles 1x1 grids, inverted/zero containers, and extreme margins or gaps")
    func frameCalculatorBoundaryConditions() {
        // 1x1 grid has no interior dividers and fills usable bounds
        let single = GridLayout.uniform(name: "1x1", rows: 1, columns: 1, outerMargin: 12, cellGap: 16)
        let screen = CGRect(x: 100, y: 50, width: 1000, height: 800)
        #expect(FrameCalculator.dividerPositions(axis: .column, in: single, containerRect: screen).isEmpty)
        #expect(FrameCalculator.dividerPositions(axis: .row, in: single, containerRect: screen).isEmpty)
        #expect(FrameCalculator.dividerPosition(axis: .column, index: 0, in: single, containerRect: screen) == nil)
        #expect(
            FrameCalculator.rect(for: CellSpan(row: 0, column: 0), in: single, containerRect: screen)
                == CGRect(x: 112, y: 62, width: 976, height: 776)
        )

        // Inverted container rect produces identical geometry to standardized rect
        let layout = GridLayout.defaultTwoByFour()
        let inverted = CGRect(x: 1100, y: 850, width: -1000, height: -800)
        #expect(
            FrameCalculator.cellRects(for: layout, in: inverted)
                == FrameCalculator.cellRects(for: layout, in: screen)
        )

        // dividerPosition valid and out-of-bounds indices
        #expect(FrameCalculator.dividerPosition(axis: .column, index: -1, in: layout, containerRect: screen) == nil)
        #expect(FrameCalculator.dividerPosition(axis: .column, index: 3, in: layout, containerRect: screen) == nil)
        #expect(FrameCalculator.dividerPosition(axis: .column, index: 1, in: layout, containerRect: screen) == 600)
        #expect(FrameCalculator.dividerPosition(axis: .row, index: 0, in: layout, containerRect: screen) == 450)

        // Extreme outerMargin and cellGap larger than container still produce finite positive >= 1pt rects
        let extremeRegular = GridLayout.uniform(
            name: "Extreme",
            rows: 2,
            columns: 3,
            outerMargin: 900,
            cellGap: 500
        )
        for row in FrameCalculator.cellRects(for: extremeRegular, in: CGRect(x: 0, y: 0, width: 200, height: 150)) {
            for cell in row {
                #expect(cell.origin.x.isFinite && cell.origin.y.isFinite)
                #expect(cell.width >= 1 && cell.height >= 1)
            }
        }

        let extremeMosaic = GridLayout.mosaic(
            name: "Extreme Mosaic",
            root: .ultrawideBento(),
            outerMargin: 900,
            cellGap: 500
        )
        for tile in FrameCalculator.tiles(for: extremeMosaic, in: CGRect(x: 0, y: 0, width: 200, height: 150)) {
            #expect(tile.rect.origin.x.isFinite && tile.rect.origin.y.isFinite)
            #expect(tile.rect.width >= 1 && tile.rect.height >= 1)
        }

        // Zero-sized container: normalizedFraction & normalizedMosaicRatio return safe 0.5 fallback
        #expect(FrameCalculator.normalizedFraction(for: 100, axis: .column, in: layout, containerRect: .zero) == 0.5)
        #expect(FrameCalculator.normalizedFraction(for: 100, axis: .row, in: layout, containerRect: .zero) == 0.5)
        let zeroColDivider = ResolvedMosaicDivider(
            id: UUID(),
            axis: .column,
            position: 0,
            bounds: CGRect(x: 0, y: 0, width: 0, height: 500),
            ratio: 0.5
        )
        let zeroRowDivider = ResolvedMosaicDivider(
            id: UUID(),
            axis: .row,
            position: 0,
            bounds: CGRect(x: 0, y: 0, width: 500, height: 0),
            ratio: 0.5
        )
        #expect(FrameCalculator.normalizedMosaicRatio(for: 50, divider: zeroColDivider) == 0.5)
        #expect(FrameCalculator.normalizedMosaicRatio(for: 50, divider: zeroRowDivider) == 0.5)

        // Negative-origin multi-monitor normalizedFraction round-trip
        let leftMonitor = CGRect(x: -1920, y: -1080, width: 1920, height: 1080)
        let colMid = FrameCalculator.dividerPosition(axis: .column, index: 1, in: layout, containerRect: leftMonitor)!
        let fracX = FrameCalculator.normalizedFraction(for: colMid, axis: .column, in: layout, containerRect: leftMonitor)
        #expect(abs(fracX - 0.5) < 1e-3)
    }

    @Test("ZoneHitTester guards NaN/Infinity/zero rects, 1x1 grids, threshold capping, and mosaic gaps")
    func zoneHitTesterEdgeCases() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let regular = GridLayout.uniform(name: "2x4", rows: 2, columns: 4, outerMargin: 0, cellGap: 12)
        let mosaic = GridLayout.mosaic(name: "Focus", root: .focusAndStack(), outerMargin: 0, cellGap: 12)

        // Zero, null, and infinite containers return nil
        #expect(ZoneHitTester.hitTest(point: .zero, in: regular, containerRect: .zero) == nil)
        #expect(ZoneHitTester.hitTest(point: .zero, in: regular, containerRect: .null) == nil)
        #expect(ZoneHitTester.hitTest(point: .zero, in: regular, containerRect: .infinite) == nil)
        #expect(ZoneHitTester.hitTestTarget(point: .zero, in: mosaic, containerRect: .zero) == nil)
        #expect(ZoneHitTester.hitTestTarget(point: .zero, in: mosaic, containerRect: .null) == nil)

        // Non-finite points return nil even with clampToBounds: true
        let nanPoint = CGPoint(x: CGFloat.nan, y: 100)
        let infPoint = CGPoint(x: 100, y: CGFloat.infinity)
        #expect(ZoneHitTester.hitTest(point: nanPoint, in: regular, containerRect: screen, clampToBounds: true) == nil)
        #expect(ZoneHitTester.hitTest(point: infPoint, in: regular, containerRect: screen, clampToBounds: true) == nil)
        #expect(ZoneHitTester.hitTestTarget(point: nanPoint, in: mosaic, containerRect: screen, clampToBounds: true) == nil)
        #expect(ZoneHitTester.hitTestTarget(point: infPoint, in: mosaic, containerRect: screen, clampToBounds: true) == nil)

        // Inverted container works identically to standardized
        let inverted = CGRect(x: 1000, y: 800, width: -1000, height: -800)
        #expect(
            ZoneHitTester.hitTest(point: CGPoint(x: 100, y: 100), in: regular, containerRect: inverted)
                == CellSpan(row: 0, column: 0)
        )

        // 1x1 regular and 1-leaf mosaic always hit the sole tile
        let oneByOne = GridLayout.uniform(name: "1x1", rows: 1, columns: 1, outerMargin: 0, cellGap: 0)
        #expect(
            ZoneHitTester.hitTest(point: CGPoint(x: 500, y: 400), in: oneByOne, containerRect: screen)
                == CellSpan(row: 0, column: 0)
        )
        let soleLeaf = UUID()
        let singleMosaic = GridLayout.mosaic(name: "Single", root: .leaf(id: soleLeaf), outerMargin: 0, cellGap: 0)
        #expect(
            ZoneHitTester.hitTestTarget(point: CGPoint(x: 500, y: 400), in: singleMosaic, containerRect: screen)
                == .mosaic([soleLeaf])
        )

        // Negative or NaN dividerSpanThreshold disables auto-span without crashing
        #expect(
            ZoneHitTester.hitTest(
                point: CGPoint(x: 250, y: 200),
                in: regular,
                containerRect: screen,
                dividerSpanThreshold: -10
            ) == CellSpan(row: 0, column: 1)
        )
        #expect(
            ZoneHitTester.hitTest(
                point: CGPoint(x: 250, y: 200),
                in: regular,
                containerRect: screen,
                dividerSpanThreshold: .nan
            ) == CellSpan(row: 0, column: 1)
        )

        // Huge dividerSpanThreshold is capped to 35% of narrower track so tile centers remain single-cell
        #expect(
            ZoneHitTester.hitTest(
                point: CGPoint(x: 125, y: 200),
                in: regular,
                containerRect: screen,
                dividerSpanThreshold: 500
            ) == CellSpan(row: 0, column: 0)
        )

        // Mosaic out-of-bounds returns nil unless clampToBounds is true, and gap falls back to nearest tile
        #expect(
            ZoneHitTester.hitTestTarget(
                point: CGPoint(x: -40, y: 400),
                in: mosaic,
                containerRect: screen,
                clampToBounds: false
            ) == nil
        )
        let mosaicTiles = FrameCalculator.tiles(for: mosaic, in: screen)
        #expect(
            ZoneHitTester.hitTestTarget(
                point: CGPoint(x: -40, y: 400),
                in: mosaic,
                containerRect: screen,
                dividerSpanThreshold: 0,
                clampToBounds: true
            ) == .mosaic([mosaicTiles[0].leafID!])
        )
        // Inside the 12pt gap between left tile (maxX=614) and right tiles (minX=626) with threshold=0
        let gapHit = ZoneHitTester.hitTestTarget(
            point: CGPoint(x: 618, y: 200),
            in: mosaic,
            containerRect: screen,
            dividerSpanThreshold: 0
        )
        #expect(gapHit == .mosaic([mosaicTiles[0].leafID!]))

        // T-junction in Focus + Stack (x=620, y=400) spans all 3 tiles when auto-span is active
        let tJunctionHit = ZoneHitTester.hitTestTarget(
            point: CGPoint(x: 620, y: 400),
            in: mosaic,
            containerRect: screen,
            dividerSpanThreshold: 24
        )
        #expect(tJunctionHit == .mosaic(Set(mosaicTiles.compactMap(\.leafID))))
    }

    @Test("FrameCalculator computes direct tile, half, quarter, and centered frames for regular and mosaic grids")
    func quickSnapTargetsAndCentering() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let regular = GridLayout.uniform(name: "2x4", rows: 2, columns: 4, outerMargin: 10, cellGap: 10)
        let mosaic = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack(), outerMargin: 10, cellGap: 10)

        // Direct 1-based tile lookup matches displayIndex order
        #expect(FrameCalculator.tileTarget(atOneBasedIndex: 0, in: regular, containerRect: screen) == nil)
        #expect(FrameCalculator.tileTarget(atOneBasedIndex: 1, in: regular, containerRect: screen) == .regular(CellSpan(row: 0, column: 0)))
        #expect(FrameCalculator.tileTarget(atOneBasedIndex: 5, in: regular, containerRect: screen) == .regular(CellSpan(row: 1, column: 0)))
        #expect(FrameCalculator.tileTarget(atOneBasedIndex: 9, in: regular, containerRect: screen) == nil)

        // Quick Snap key labels scale up to 36 tiles (`1`–`9`, `0`, `A`–`Z`) and round-trip case-insensitively
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 0) == nil)
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 1) == "1")
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 9) == "9")
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 10) == "0")
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 11) == "A")
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 12) == "B")
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 36) == "Z")
        #expect(FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: 37) == nil)
        #expect(FrameCalculator.oneBasedTileIndex(forQuickSnapKey: "1") == 1)
        #expect(FrameCalculator.oneBasedTileIndex(forQuickSnapKey: "0") == 10)
        #expect(FrameCalculator.oneBasedTileIndex(forQuickSnapKey: "a") == 11)
        #expect(FrameCalculator.oneBasedTileIndex(forQuickSnapKey: "Z") == 36)
        #expect(FrameCalculator.oneBasedTileIndex(forQuickSnapKey: "?") == nil)

        let mosaicTiles = FrameCalculator.tiles(for: mosaic, in: screen)
        #expect(FrameCalculator.tileTarget(atOneBasedIndex: 1, in: mosaic, containerRect: screen) == .mosaic([mosaicTiles[0].leafID!]))
        #expect(FrameCalculator.tileTarget(atOneBasedIndex: 3, in: mosaic, containerRect: screen) == .mosaic([mosaicTiles[2].leafID!]))
        #expect(FrameCalculator.tileTarget(atOneBasedIndex: 4, in: mosaic, containerRect: screen) == nil)

        // Regular halves and quarters
        #expect(FrameCalculator.halfTarget(.left, in: regular, containerRect: screen) == .regular(CellSpan(rowStart: 0, rowEnd: 1, colStart: 0, colEnd: 1)))
        #expect(FrameCalculator.halfTarget(.right, in: regular, containerRect: screen) == .regular(CellSpan(rowStart: 0, rowEnd: 1, colStart: 2, colEnd: 3)))
        #expect(FrameCalculator.halfTarget(.up, in: regular, containerRect: screen) == .regular(CellSpan(rowStart: 0, rowEnd: 0, colStart: 0, colEnd: 3)))
        #expect(FrameCalculator.halfTarget(.down, in: regular, containerRect: screen) == .regular(CellSpan(rowStart: 1, rowEnd: 1, colStart: 0, colEnd: 3)))
        #expect(
            FrameCalculator.quarterTarget(horizontal: .right, vertical: .down, in: regular, containerRect: screen)
                == .regular(CellSpan(rowStart: 1, rowEnd: 1, colStart: 2, colEnd: 3))
        )

        // Mosaic halves resolve valid non-empty targets
        let mosaicLeft = FrameCalculator.halfTarget(.left, in: mosaic, containerRect: screen)
        let mosaicRight = FrameCalculator.halfTarget(.right, in: mosaic, containerRect: screen)
        #expect(mosaicLeft == .mosaic([mosaicTiles[0].leafID!]))
        #expect(mosaicRight == .mosaic([mosaicTiles[1].leafID!, mosaicTiles[2].leafID!]))

        // Centered rect keeps smaller windows centered and clamps oversized windows to usable bounds
        let smallCentered = FrameCalculator.centeredRect(for: CGSize(width: 800, height: 600), in: screen, outerMargin: 10)
        #expect(smallCentered == CGRect(x: 400, y: 200, width: 800, height: 600))

        let oversizedCentered = FrameCalculator.centeredRect(for: CGSize(width: 2400, height: 1400), in: screen, outerMargin: 10)
        #expect(oversizedCentered == CGRect(x: 10, y: 10, width: 1580, height: 980))
    }
}
