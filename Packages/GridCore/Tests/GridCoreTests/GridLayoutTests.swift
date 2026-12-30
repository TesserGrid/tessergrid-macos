import Foundation
import Testing
@testable import GridCore

@Suite("GridLayout & CellSpan")
struct GridLayoutTests {
    @Test("Dwindle preserves spacing, adapts to display orientation, and rejects unusable layouts")
    func dwindle() throws {
        let grid = GridLayout.defaultTwoByFour()
        let bounds = CGRect(x: -1200, y: 40, width: 1200, height: 800)
        let single = try #require(grid.dwindle(windowCount: 1, in: bounds))
        let margin = CGFloat(grid.outerMargin)
        #expect(FrameCalculator.tiles(for: single, in: bounds).first?.rect == bounds.insetBy(dx: margin, dy: margin))

        // Landscape display starts with a vertical (column) split and alternates
        let layout = try #require(grid.dwindle(windowCount: 5, in: bounds))
        let frames = FrameCalculator.tiles(for: layout, in: bounds).map(\.rect)
        try #require(frames.count == 5)
        let gap = CGFloat(grid.cellGap)
        #expect(frames[0].maxX + gap == frames[1].minX)
        #expect(frames[1].maxY + gap == frames[2].minY)
        #expect(frames[2].maxX + gap == frames[3].minX)
        #expect(frames[3].maxY + gap == frames[4].minY)
        #expect(grid.mosaicRoot == nil)

        // Portrait display starts with a horizontal (row) split and alternates
        let portraitBounds = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let portraitLayout = try #require(grid.dwindle(windowCount: 4, in: portraitBounds))
        let portraitFrames = FrameCalculator.tiles(for: portraitLayout, in: portraitBounds).map(\.rect)
        try #require(portraitFrames.count == 4)
        #expect(portraitFrames[0].maxY + gap == portraitFrames[1].minY)
        #expect(portraitFrames[1].maxX + gap == portraitFrames[2].minX)
        #expect(portraitFrames[2].maxY + gap == portraitFrames[3].minY)

        // Exact max window count succeeds when display is large enough, while +1 is rejected
        let largeBounds = CGRect(x: 0, y: 0, width: 16000, height: 16000)
        let maxLayout = try #require(grid.dwindle(windowCount: SplitNode.maxAllowedDepth + 1, in: largeBounds))
        #expect(FrameCalculator.tiles(for: maxLayout, in: largeBounds).count == SplitNode.maxAllowedDepth + 1)

        // Unusable counts and tiny/empty bounds return nil
        #expect(grid.dwindle(windowCount: 0, in: bounds) == nil)
        #expect(grid.dwindle(windowCount: 1, in: .zero) == nil)
        #expect(grid.dwindle(windowCount: 2, in: CGRect(x: 0, y: 0, width: 160, height: 160)) == nil)
        #expect(grid.dwindle(windowCount: SplitNode.maxAllowedDepth + 2, in: largeBounds) == nil)
    }

    @Test("Default layout is 2 rows by 4 columns with equal tracks")
    func defaultTwoByFour() {
        let layout = GridLayout.defaultTwoByFour()
        #expect(layout.rowCount == 2)
        #expect(layout.columnCount == 4)
        #expect(layout.rowDividers == [0.5])
        #expect(layout.columnDividers == [0.25, 0.5, 0.75])
        #expect(layout.isUniform(axis: .column))
        #expect(layout.isUniform(axis: .row))

        let colSum = layout.columnFractions.reduce(0, +)
        let rowSum = layout.rowFractions.reduce(0, +)
        #expect(abs(colSum - 1.0) < 1e-9)
        #expect(abs(rowSum - 1.0) < 1e-9)
    }

    @Test("Adding tracks on a uniform grid redistributes evenly")
    func addTrackUniform() {
        var layout = GridLayout.defaultTwoByFour()
        let addedCol = layout.addTrack(axis: .column)
        #expect(addedCol)
        #expect(layout.columnCount == 5)
        #expect(layout.isUniform(axis: .column))
        #expect(abs(layout.columnDividers[0] - 0.2) < 1e-9)
        #expect(abs(layout.columnDividers[3] - 0.8) < 1e-9)

        let addedRow = layout.addTrack(axis: .row)
        #expect(addedRow)
        #expect(layout.rowCount == 3)
        #expect(layout.isUniform(axis: .row))
    }

    @Test("Adding a track on a custom grid splits only the widest track")
    func addTrackCustomPreservesDividers() {
        var layout = GridLayout(
            name: "Custom",
            columnDividers: [0.2, 0.35],
            rowDividers: [0.5]
        )
        #expect(!layout.isUniform(axis: .column))
        // Tracks are 0.20, 0.15, 0.65 -> widest is [0.35, 1.0], midpoint = 0.675
        let added = layout.addTrack(axis: .column)
        #expect(added)
        #expect(layout.columnCount == 4)
        #expect(abs(layout.columnDividers[0] - 0.2) < 1e-9)
        #expect(abs(layout.columnDividers[1] - 0.35) < 1e-9)
        #expect(abs(layout.columnDividers[2] - 0.675) < 1e-9)
    }

    @Test("Removing tracks respects minimum of 1 and handles custom layouts")
    func removeTrackBehavior() {
        var uniform = GridLayout.defaultTwoByFour()
        let removedRow = uniform.removeTrack(axis: .row)
        #expect(removedRow)
        #expect(uniform.rowCount == 1)
        #expect(uniform.rowDividers.isEmpty)
        let removedLastRow = uniform.removeTrack(axis: .row)
        #expect(!removedLastRow)

        // Custom layout: fractions [0.15, 0.15, 0.70] -> narrowest adjacent pair is 0 & 1 (divider 0)
        var custom = GridLayout(name: "Custom", columnDividers: [0.15, 0.30], rowDividers: [])
        let removedCol = custom.removeTrack(axis: .column)
        #expect(removedCol)
        #expect(custom.columnDividers == [0.30])
    }

    @Test("Moving a divider clamps to neighbors and supports snapping")
    func moveDividerClampingAndSnapping() {
        var layout = GridLayout.defaultTwoByFour()
        // Divider 1 sits between 0.25 and 0.75 with minTrackFraction 0.08 -> [0.33, 0.67]
        let tooLow = layout.moveDivider(axis: .column, at: 1, to: 0.10)
        #expect(tooLow != nil)
        #expect(abs(tooLow! - 0.33) < 1e-9)

        let tooHigh = layout.moveDivider(axis: .column, at: 1, to: 0.99)
        #expect(abs(tooHigh! - 0.67) < 1e-9)

        let snapped = layout.moveDivider(axis: .column, at: 1, to: 0.52, snapStep: 0.05)
        #expect(abs(snapped! - 0.50) < 1e-9)

        let outOfBounds = layout.moveDivider(axis: .column, at: 99, to: 0.5)
        #expect(outOfBounds == nil)
    }

    @Test("Equalize restores uniform dividers per axis or overall")
    func equalizeAxes() {
        var layout = GridLayout(name: "Skewed", columnDividers: [0.15, 0.80], rowDividers: [0.25])
        layout.equalize(axis: .column)
        #expect(layout.isUniform(axis: .column))
        #expect(!layout.isUniform(axis: .row))

        layout.equalize()
        #expect(layout.isUniform(axis: .row))
    }

    @Test("CellSpan movement, expansion, shrinking, and union")
    func cellSpanOperations() {
        let layout = GridLayout.defaultTwoByFour()
        let start = CellSpan(row: 0, column: 1)

        #expect(start.moved(.left, in: layout) == CellSpan(row: 0, column: 0))
        #expect(start.moved(.up, in: layout) == CellSpan(row: 0, column: 1)) // clamped at top
        #expect(start.moved(.down, in: layout) == CellSpan(row: 1, column: 1))

        let grown = start.expanded(.right, in: layout).expanded(.down, in: layout)
        #expect(grown == CellSpan(rowStart: 0, rowEnd: 1, colStart: 1, colEnd: 2))
        #expect(grown.cellCount == 4)

        let shrunk = grown.shrunk(.left).shrunk(.up)
        #expect(shrunk == CellSpan(row: 0, column: 1))
        #expect(shrunk.shrunk(.left) == shrunk) // single cell cannot shrink further

        let union = CellSpan(union: CellSpan(row: 1, column: 3), CellSpan(row: 0, column: 1))
        #expect(union == CellSpan(rowStart: 0, rowEnd: 1, colStart: 1, colEnd: 3))
    }

    @Test("GridLayout sanitizes NaN, Infinity, negative, unsorted, and colliding inputs")
    func layoutSanitizationAndBounds() {
        let dirty = GridLayout(
            name: "Dirty",
            columnDividers: [0.9, -0.5, .nan, .infinity, -.infinity, 0.0, 1.0, 0.5, 0.5, 0.52, 0.2],
            rowDividers: [0.01, 0.99],
            outerMargin: -20,
            cellGap: .infinity,
            minTrackFraction: .nan
        )

        #expect(dirty.outerMargin == 0)
        #expect(dirty.cellGap == 0)
        #expect(dirty.minTrackFraction == GridLayout.defaultMinTrackFraction)
        #expect(dirty.columnDividers.allSatisfy { $0.isFinite && $0 > 0 && $0 < 1 })
        // Strictly ascending and separated by at least minTrackFraction
        let colEdges = dirty.columnEdges
        for i in 0..<(colEdges.count - 1) {
            #expect(colEdges[i + 1] - colEdges[i] >= dirty.minTrackFraction - 1e-9)
        }
        let rowEdges = dirty.rowEdges
        for i in 0..<(rowEdges.count - 1) {
            #expect(rowEdges[i + 1] - rowEdges[i] >= dirty.minTrackFraction - 1e-9)
        }

        // minTrackFraction clamped to [0.02, 0.45]
        let tooSmallMin = GridLayout(name: "SmallMin", columnDividers: [0.5], rowDividers: [], minTrackFraction: 0.001)
        let tooLargeMin = GridLayout(name: "LargeMin", columnDividers: [0.5], rowDividers: [], minTrackFraction: 0.9)
        #expect(tooSmallMin.minTrackFraction == 0.02)
        #expect(tooLargeMin.minTrackFraction == 0.45)

        // Non-positive rows/columns clamp to 1x1
        let oneByOne = GridLayout.uniform(name: "Zero", rows: 0, columns: -3)
        #expect(oneByOne.rowCount == 1)
        #expect(oneByOne.columnCount == 1)
        #expect(oneByOne.tileCount == 1)
        #expect(oneByOne.summaryLabel == "1 × 1")
        #expect(oneByOne.fullGridTarget == .regular(CellSpan(row: 0, column: 0)))
    }

    @Test("Regular grid track capacity limits, removeDivider, and divider snapping edge cases")
    func regularGridCapacityAndEdgeSnapping() {
        // Uniform grid with high minTrackFraction hits capacity limit cleanly
        var highMin = GridLayout(
            name: "TwoCols",
            columnDividers: [0.5],
            rowDividers: [],
            minTrackFraction: 0.40
        )
        let addedOverCap = highMin.addTrack(axis: .column)
        #expect(!addedOverCap) // 1/3 < 0.40
        #expect(highMin.columnCount == 2)

        // Non-uniform grid whose widest track is < 2 * minTrackFraction refuses addTrack
        var nonUniformTight = GridLayout(
            name: "Tight",
            columnDividers: [0.35, 0.70],
            rowDividers: [],
            minTrackFraction: 0.25
        )
        #expect(!nonUniformTight.isUniform(axis: .column))
        let addedTight = nonUniformTight.addTrack(axis: .column)
        #expect(!addedTight) // widest track 0.35 < 0.50

        // removeDivider rejects negative and out-of-bounds indices, succeeds on valid index
        let removedNeg = nonUniformTight.removeDivider(axis: .column, at: -1)
        let removedOOB = nonUniformTight.removeDivider(axis: .column, at: 5)
        let removedValid = nonUniformTight.removeDivider(axis: .column, at: 0)
        #expect(!removedNeg)
        #expect(!removedOOB)
        #expect(removedValid)
        #expect(nonUniformTight.columnDividers == [0.70])

        // moveDivider handles NaN, ±Infinity, non-positive/infinite snapStep, and edge snapping
        var layout = GridLayout.defaultTwoByFour()
        let before = layout.columnDividers
        let movedNaN = layout.moveDivider(axis: .column, at: 1, to: .nan)
        #expect(movedNaN == nil)
        #expect(layout.columnDividers == before)

        let clampedLow = layout.moveDivider(axis: .column, at: 0, to: -.infinity, snapStep: 0.05)
        #expect(abs((clampedLow ?? 0) - layout.minTrackFraction) < 1e-9)

        let clampedHigh = layout.moveDivider(axis: .column, at: 2, to: .infinity, snapStep: 0.05)
        #expect(abs((clampedHigh ?? 0) - (1.0 - layout.minTrackFraction)) < 1e-9)

        // Snapping near lower edge still respects minTrackFraction clamp (0.01 snaps to 0.0 -> clamped to 0.08)
        let edgeSnapped = layout.moveDivider(axis: .column, at: 0, to: 0.01, snapStep: 0.05)
        #expect(abs((edgeSnapped ?? 0) - layout.minTrackFraction) < 1e-9)

        // Zero, negative, NaN, and Infinity snapStep are safely ignored
        let noSnapZero = layout.moveDivider(axis: .column, at: 1, to: 0.513, snapStep: 0)
        #expect(abs((noSnapZero ?? 0) - 0.513) < 1e-9)
        let noSnapInf = layout.moveDivider(axis: .column, at: 1, to: 0.527, snapStep: .infinity)
        #expect(abs((noSnapInf ?? 0) - 0.527) < 1e-9)
    }

    @Test("Cross-mode operations return false/nil and clamping handles inverted or mismatched targets")
    func crossModeSafetyAndClamping() {
        var regular = GridLayout.defaultTwoByFour()
        let someID = UUID()
        let splitOnReg = regular.splitMosaicTile(someID, axis: .column)
        let removeOnReg = regular.removeMosaicTile(someID)
        let moveOnReg = regular.moveMosaicDivider(someID, to: 0.5)
        #expect(!splitOnReg)
        #expect(!removeOnReg)
        #expect(!moveOnReg)

        // Clamping a mosaic target against a regular layout falls back to (0, 0)
        #expect(regular.clamped(.mosaic([someID])) == .regular(CellSpan(row: 0, column: 0)))

        // Inverted CellSpan arguments normalize automatically, and negative/oversized spans clamp cleanly
        let inverted = CellSpan(rowStart: 3, rowEnd: 1, colStart: 5, colEnd: 2)
        #expect(inverted.rowStart == 1 && inverted.rowEnd == 3)
        #expect(inverted.colStart == 2 && inverted.colEnd == 5)
        #expect(regular.clamped(inverted) == CellSpan(rowStart: 1, rowEnd: 1, colStart: 2, colEnd: 3))

        let negativeSpan = CellSpan(rowStart: -4, rowEnd: -1, colStart: -2, colEnd: -1)
        #expect(regular.clamped(negativeSpan) == CellSpan(row: 0, column: 0))

        // Mosaic layout refuses regular track mutations
        var mosaic = GridLayout.mosaic(name: "Focus", root: .focusAndStack())
        let addOnMosaic = mosaic.addTrack(axis: .column)
        let removeOnMosaic = mosaic.removeTrack(axis: .row)
        let removeDivOnMosaic = mosaic.removeDivider(axis: .column, at: 0)
        let moveDivOnMosaic = mosaic.moveDivider(axis: .column, at: 0, to: 0.5)
        #expect(!addOnMosaic)
        #expect(!removeOnMosaic)
        #expect(!removeDivOnMosaic)
        #expect(moveDivOnMosaic == nil)

        // Clamping targets against mosaic layout filters invalid UUIDs and handles empty/regular targets
        let validIDs = mosaic.mosaicRoot!.leafIDs
        #expect(mosaic.clamped(.mosaic([validIDs[1], UUID()])) == .mosaic([validIDs[1]]))
        #expect(mosaic.clamped(.mosaic([UUID()])) == .mosaic([validIDs[0]]))
        #expect(mosaic.clamped(.mosaic([])) == .mosaic([validIDs[0]]))
        #expect(mosaic.clamped(.regular(CellSpan(row: 0, column: 0))) == .mosaic([validIDs[0]]))
    }

    @Test("CellSpan full directional movement, expansion, shrinking, and contains boundaries")
    func cellSpanExhaustiveDirections() {
        let layout = GridLayout.uniform(name: "3x3", rows: 3, columns: 3)
        let center = CellSpan(row: 1, column: 1)

        // All 4 directions for move
        #expect(center.moved(.right, in: layout) == CellSpan(row: 1, column: 2))
        #expect(center.moved(.right, in: layout).moved(.right, in: layout) == CellSpan(row: 1, column: 2))
        #expect(center.moved(.down, in: layout).moved(.down, in: layout) == CellSpan(row: 2, column: 1))

        // All 4 directions for expand
        let full = center
            .expanded(.left, in: layout)
            .expanded(.right, in: layout)
            .expanded(.up, in: layout)
            .expanded(.down, in: layout)
        #expect(full == CellSpan(rowStart: 0, rowEnd: 2, colStart: 0, colEnd: 2))
        #expect(full.cellCount == 9)
        #expect(!full.isSingleCell)
        #expect(full.contains(row: 0, column: 0))
        #expect(full.contains(row: 2, column: 2))
        #expect(!full.contains(row: -1, column: 0))
        #expect(!full.contains(row: 3, column: 0))

        // Shrinking from right (increments colStart) and down (increments rowStart)
        let shrunkRight = full.shrunk(.right)
        #expect(shrunkRight == CellSpan(rowStart: 0, rowEnd: 2, colStart: 1, colEnd: 2))
        let shrunkDown = shrunkRight.shrunk(.down)
        #expect(shrunkDown == CellSpan(rowStart: 1, rowEnd: 2, colStart: 1, colEnd: 2))

        // 1x1 grid movement and expansion stay at (0, 0)
        let oneByOne = GridLayout.uniform(name: "1x1", rows: 1, columns: 1)
        for dir in GridDirection.allCases {
            #expect(CellSpan(row: 0, column: 0).moved(dir, in: oneByOne) == CellSpan(row: 0, column: 0))
            #expect(CellSpan(row: 0, column: 0).expanded(dir, in: oneByOne) == CellSpan(row: 0, column: 0))
            #expect(CellSpan(row: 0, column: 0).shrunk(dir) == CellSpan(row: 0, column: 0))
        }
    }
}
