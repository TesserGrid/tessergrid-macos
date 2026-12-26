import CoreGraphics
import Foundation
import Testing
@testable import GridCore

@Suite("Dynamic Mosaic Layouts")
struct MosaicLayoutTests {
    @Test("Focus + Stack resolves 3 asymmetric tiles with exact margins and gaps")
    func focusAndStackGeometry() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let layout = GridLayout.mosaic(
            name: "Focus + Stack",
            root: .focusAndStack(),
            outerMargin: 0,
            cellGap: 8
        )

        #expect(layout.isMosaic)
        #expect(layout.kind == .mosaic)
        #expect(layout.tileCount == 3)

        let tiles = FrameCalculator.tiles(for: layout, in: screen)
        #expect(tiles.count == 3)

        // Tile 1: Left 62% full height (0 .. 620 - 4 = 616)
        #expect(tiles[0].rect == CGRect(x: 0, y: 0, width: 616, height: 800))
        // Tile 2: Top-right (624 .. 1000, 0 .. 396)
        #expect(tiles[1].rect == CGRect(x: 624, y: 0, width: 376, height: 396))
        // Tile 3: Bottom-right (624 .. 1000, 404 .. 800)
        #expect(tiles[2].rect == CGRect(x: 624, y: 404, width: 376, height: 396))

        // Gaps between adjacent tiles are exactly 8pt
        #expect(tiles[1].rect.minX - tiles[0].rect.maxX == 8)
        #expect(tiles[2].rect.minY - tiles[1].rect.maxY == 8)
    }

    @Test("Splitting, removing, moving dividers, and equalizing mosaic trees")
    func splitRemoveAndMoveDividers() {
        let initialLeaf = UUID()
        var layout = GridLayout.mosaic(
            name: "Starter",
            root: .leaf(id: initialLeaf),
            outerMargin: 0,
            cellGap: 0
        )

        // Cannot remove the sole tile
        let removedLast = layout.removeMosaicTile(initialLeaf)
        #expect(!removedLast)
        #expect(layout.tileCount == 1)

        // Split into 2 columns, then split right column into 2 rows -> 3 tiles
        let splitCol = layout.splitMosaicTile(initialLeaf, axis: .column)
        #expect(splitCol)
        #expect(layout.tileCount == 2)

        let rightID = layout.mosaicRoot!.leafIDs[1]
        let splitRow = layout.splitMosaicTile(rightID, axis: .row)
        #expect(splitRow)
        #expect(layout.tileCount == 3)

        // Move root column split to 0.72 snapped to 0.05 -> 0.70
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let dividers = FrameCalculator.mosaicDividers(for: layout, in: screen)
        #expect(dividers.count == 2)
        let moved = layout.moveMosaicDivider(dividers[0].id, to: 0.72, snapStep: 0.05)
        #expect(moved)

        let updatedDividers = FrameCalculator.mosaicDividers(for: layout, in: screen)
        #expect(abs(updatedDividers[0].ratio - 0.70) < 1e-6)

        // Equalize restores balanced ratios
        layout.equalize()
        let equalizedDividers = FrameCalculator.mosaicDividers(for: layout, in: screen)
        #expect(abs(equalizedDividers[0].ratio - 0.5) < 1e-6)

        // Removing right tile collapses back to 2 tiles
        let removed = layout.removeMosaicTile(rightID)
        #expect(removed)
        #expect(layout.tileCount == 2)
    }

    @Test("ZoneHitTester resolves single mosaic tiles and divider-proximity multi-tile spans")
    func mosaicHitTesting() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let layout = GridLayout.mosaic(
            name: "Focus + Stack",
            root: .focusAndStack(),
            outerMargin: 0,
            cellGap: 8
        )
        let tiles = FrameCalculator.tiles(for: layout, in: screen)

        // Inside left tile center -> single tile 0
        let leftHit = ZoneHitTester.hitTestTarget(
            point: CGPoint(x: 300, y: 400),
            in: layout,
            containerRect: screen,
            dividerSpanThreshold: 24
        )
        #expect(leftHit == .mosaic([tiles[0].leafID!]))

        // Hovering over the horizontal split between top-right and bottom-right (x=800, y=400)
        let rightStackSpan = ZoneHitTester.hitTestTarget(
            point: CGPoint(x: 800, y: 400),
            in: layout,
            containerRect: screen,
            dividerSpanThreshold: 24
        )
        #expect(rightStackSpan == .mosaic([tiles[1].leafID!, tiles[2].leafID!]))
    }

    @Test("Linked resize in mosaic mode updates only the touched split branch")
    func mosaicLinkedResize() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let layout = GridLayout.mosaic(
            name: "Focus + Stack",
            root: .focusAndStack(),
            outerMargin: 0,
            cellGap: 8
        )
        let tiles = FrameCalculator.tiles(for: layout, in: screen)
        let leftTarget: SnapTarget = .mosaic([tiles[0].leafID!])
        let topRightTarget: SnapTarget = .mosaic([tiles[1].leafID!])
        let bottomRightTarget: SnapTarget = .mosaic([tiles[2].leafID!])

        // Drag bottom edge of top-right tile downward by +80pt (y: 396 -> 476; divider moves 400 -> 480 = 0.60)
        let initialTopRight = tiles[1].rect
        let liveTopRight = CGRect(
            x: initialTopRight.minX,
            y: initialTopRight.minY,
            width: initialTopRight.width,
            height: initialTopRight.height + 80
        )

        let result = LinkedResizeCalculator.applyTargetResize(
            initialFrame: initialTopRight,
            liveFrame: liveTopRight,
            target: topRightTarget,
            in: layout,
            containerRect: screen
        )

        #expect(result != nil)
        #expect(result!.movedSplitIDs.count == 1)

        // Bottom-right tile IS affected, while left main tile is NOT affected
        #expect(LinkedResizeCalculator.targetAffectedByResize(bottomRightTarget, result: result!, in: layout))
        #expect(!LinkedResizeCalculator.targetAffectedByResize(leftTarget, result: result!, in: layout))

        let newBottomRight = FrameCalculator.rect(for: bottomRightTarget, in: result!.updatedLayout, containerRect: screen)
        #expect(newBottomRight.minY - liveTopRight.maxY == 8)
    }

    @Test("Spatial keyboard movement and expansion across asymmetric mosaic tiles")
    func mosaicNavigation() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let layout = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack(), outerMargin: 0, cellGap: 8)
        let tiles = FrameCalculator.tiles(for: layout, in: screen)

        let topRight: SnapTarget = .mosaic([tiles[1].leafID!])
        let movedDown = FrameCalculator.movedTarget(topRight, direction: .down, in: layout, containerRect: screen)
        #expect(movedDown == .mosaic([tiles[2].leafID!]))

        let movedLeft = FrameCalculator.movedTarget(movedDown, direction: .left, in: layout, containerRect: screen)
        #expect(movedLeft == .mosaic([tiles[0].leafID!]))

        let expandedDown = FrameCalculator.expandedTarget(topRight, direction: .down, in: layout, containerRect: screen)
        #expect(expandedDown == .mosaic([tiles[1].leafID!, tiles[2].leafID!]))

        let shrunkUp = FrameCalculator.shrunkTarget(expandedDown, direction: .up, in: layout, containerRect: screen)
        #expect(shrunkUp == topRight)
    }

    @Test("Converting regular grid to mosaic and JSON round-trip persistence")
    func regularToMosaicAndPersistence() throws {
        let regular = GridLayout.defaultTwoByFour()
        let mosaic = regular.convertedToMosaic()
        #expect(mosaic.isMosaic)
        #expect(mosaic.tileCount == 8)

        let data = try JSONEncoder().encode(mosaic)
        let decoded = try JSONDecoder().decode(GridLayout.self, from: data)
        #expect(decoded == mosaic)
    }

    @Test("SplitNode sanitization caps extreme depth, clamps invalid ratios, and deduplicates UUIDs")
    func splitNodeSanitization() {
        let duplicateLeaf = UUID()
        let duplicateSplit = UUID()
        let malformed = SplitNode.split(
            id: duplicateSplit,
            axis: .column,
            ratio: .nan,
            first: .leaf(id: duplicateLeaf),
            second: .split(
                id: duplicateSplit,
                axis: .row,
                ratio: 5.0,
                first: .leaf(id: duplicateLeaf),
                second: .leaf(id: duplicateLeaf)
            )
        )
        let cleaned = malformed.sanitized()
        #expect(Set(cleaned.leafIDs).count == 3)

        // Build a tree deeper than maxAllowedDepth
        var deep: SplitNode = .leaf(id: UUID())
        for _ in 0..<(SplitNode.maxAllowedDepth + 5) {
            deep = .split(id: UUID(), axis: .column, ratio: 0.5, first: .leaf(id: UUID()), second: deep)
        }
        let capped = deep.sanitized()
        #expect(capped.leafCount <= SplitNode.maxAllowedDepth + 1)

        // Single-pass mosaicGeometry matches tiles() and mosaicDividers()
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let layout = GridLayout.mosaic(name: "Cleaned", root: cleaned)
        let singlePass = FrameCalculator.mosaicGeometry(for: layout, in: screen)
        #expect(singlePass.tiles == FrameCalculator.tiles(for: layout, in: screen))
        #expect(singlePass.dividers == FrameCalculator.mosaicDividers(for: layout, in: screen))
    }

    @Test("SplitNode guards NaN/Infinity ratios, unknown IDs, single-leaf trees, and deep equalizing")
    func splitNodeEdgeCases() {
        let leafA = UUID()
        let missingID = UUID()
        let singleLeaf = SplitNode.leaf(id: leafA)

        // Single-leaf summaryLabel and removal semantics
        let singleLayout = GridLayout.mosaic(name: "Solo", root: singleLeaf)
        #expect(singleLayout.summaryLabel == "1 tile")
        #expect(singleLeaf.removingLeaf(leafA) == nil)
        #expect(singleLeaf.removingLeaf(missingID) == singleLeaf)
        #expect(singleLeaf.leafIDs(underSplit: missingID).isEmpty)

        // Splitting with NaN or out-of-range ratios produces safe finite ratios in [0.15, 0.85]
        let splitID = UUID()
        let leafB = UUID()
        let splitNaN = singleLeaf.splittingLeaf(leafA, axis: .column, ratio: .nan, newLeafID: leafB, newSplitID: splitID)
        if case .split(_, _, let r, _, _) = splitNaN {
            #expect(r == 0.5)
        } else {
            Issue.record("Expected split node")
        }
        let splitLow = singleLeaf.splittingLeaf(leafA, axis: .row, ratio: -10.0)
        if case .split(_, _, let r, _, _) = splitLow {
            #expect(r == 0.15)
        }
        let splitHigh = singleLeaf.splittingLeaf(leafA, axis: .row, ratio: 99.0)
        if case .split(_, _, let r, _, _) = splitHigh {
            #expect(r == 0.85)
        }

        // updatingSplitRatio ignores NaN proposedRatio and non-finite snapStep
        let afterNaN = splitNaN.updatingSplitRatio(splitID, to: .nan, minRatio: 0.12)
        #expect(afterNaN == splitNaN)
        let afterInfStep = splitNaN.updatingSplitRatio(splitID, to: 0.7, minRatio: .nan, snapStep: .infinity)
        if case .split(_, _, let r, _, _) = afterInfStep {
            #expect(abs(r - 0.7) < 1e-9)
        }
        let afterPosInf = splitNaN.updatingSplitRatio(splitID, to: .infinity, minRatio: 0.15, snapStep: 0.05)
        if case .split(_, _, let r, _, _) = afterPosInf {
            #expect(abs(r - 0.85) < 1e-9)
        }

        // moveMosaicDivider returns false for NaN or unknown splitID
        var layout = GridLayout.mosaic(name: "Pair", root: splitNaN)
        let movedNaN = layout.moveMosaicDivider(splitID, to: .nan)
        let movedMissing = layout.moveMosaicDivider(missingID, to: 0.5)
        #expect(!movedNaN)
        #expect(!movedMissing)

        // sanitized(maxDepth: 0) clamps depth to 1
        let bentoCapped = SplitNode.ultrawideBento().sanitized(maxDepth: 0)
        #expect(bentoCapped.leafCount == 2)

        // Equalizing asymmetric templates balances column/row track weights
        let eqBento = SplitNode.ultrawideBento().equalized()
        if case .split(_, .column, let rootRatio, _, let right) = eqBento {
            #expect(abs(rootRatio - (1.0 / 3.0)) < 1e-9)
            if case .split(_, .column, let innerRatio, _, _) = right {
                #expect(abs(innerRatio - 0.5) < 1e-9)
            }
        }
        let eqDash = SplitNode.dashboardOnePlusThree().equalized()
        if case .split(_, .row, let rootRatio, _, _) = eqDash {
            #expect(abs(rootRatio - 0.5) < 1e-9)
        }

        // fromRegularGrid handles 1x1 and non-uniform dividers; convertedToMosaic is idempotent on mosaic
        let oneByOneTree = SplitNode.fromRegularGrid(columnDividers: [], rowDividers: [])
        #expect(oneByOneTree.leafCount == 1)
        let nonUniformRegular = GridLayout(name: "NU", columnDividers: [0.2, 0.7], rowDividers: [0.3])
        let converted = nonUniformRegular.convertedToMosaic()
        #expect(converted.tileCount == 6)
        #expect(converted.convertedToMosaic() == converted)
    }

    @Test("Mosaic navigation boundary no-ops, GridTile helpers, and perpendicular shrink")
    func mosaicBoundaryNavigationAndTileHelpers() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let layout = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack(), outerMargin: 0, cellGap: 8)
        let (tiles, dividers) = FrameCalculator.mosaicGeometry(for: layout, in: screen)

        // Divider percentages sum to 100
        for d in dividers {
            #expect(d.firstPercent + d.secondPercent == 100)
        }

        // SnapTarget metadata & cross-mode contains() returns false
        let regularTile = ResolvedTile(
            id: "r0c0",
            displayIndex: 1,
            rect: CGRect(x: 0, y: 0, width: 100, height: 100),
            cellSpan: CellSpan(row: 0, column: 0),
            leafID: nil
        )
        let leftTarget = tiles[0].snapTarget
        #expect(leftTarget.isSingleTile)
        #expect(leftTarget.contains(tile: tiles[0]))
        #expect(!leftTarget.contains(tile: regularTile))
        #expect(!regularTile.snapTarget.contains(tile: tiles[0]))

        // Moving or expanding past outer edge returns target unchanged
        #expect(FrameCalculator.movedTarget(leftTarget, direction: .left, in: layout, containerRect: screen) == leftTarget)
        #expect(FrameCalculator.expandedTarget(leftTarget, direction: .left, in: layout, containerRect: screen) == leftTarget)
        #expect(FrameCalculator.shrunkTarget(leftTarget, direction: .left, in: layout, containerRect: screen) == leftTarget)

        // Shrinking a vertical 2-tile stack horizontally (perpendicular) is a safe no-op
        let rightStack: SnapTarget = .mosaic([tiles[1].leafID!, tiles[2].leafID!])
        #expect(FrameCalculator.shrunkTarget(rightStack, direction: .left, in: layout, containerRect: screen) == rightStack)
        #expect(FrameCalculator.shrunkTarget(rightStack, direction: .right, in: layout, containerRect: screen) == rightStack)
        // Shrinking down removes top tile, leaving bottom tile
        #expect(FrameCalculator.shrunkTarget(rightStack, direction: .down, in: layout, containerRect: screen) == .mosaic([tiles[2].leafID!]))
    }
}
