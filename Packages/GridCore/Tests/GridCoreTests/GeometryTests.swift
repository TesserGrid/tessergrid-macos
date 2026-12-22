import CoreGraphics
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
}
