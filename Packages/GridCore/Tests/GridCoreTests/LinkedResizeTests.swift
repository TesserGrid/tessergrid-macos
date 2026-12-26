import CoreGraphics
import Foundation
import Testing
@testable import GridCore

@Suite("LinkedResizeCalculator")
struct LinkedResizeTests {
    @Test("Dragging right edge of a snapped window moves its right column divider cleanly")
    func rightEdgeResizeUpdatesDivider() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 800)
        let layout = GridLayout.uniform(name: "2x4", rows: 2, columns: 4, outerMargin: 0, cellGap: 8)

        let leftSpan = CellSpan(rowStart: 0, rowEnd: 0, colStart: 0, colEnd: 1) // cols 0..1 (divider 1 at x=800)
        let rightSpan = CellSpan(rowStart: 0, rowEnd: 0, colStart: 2, colEnd: 3) // cols 2..3
        let initialLeft = FrameCalculator.rect(for: leftSpan, in: layout, containerRect: screen)

        // User drags right edge of left window +160pt rightward (divider moves 800 -> 960 = 0.60)
        let resizedLeft = CGRect(
            x: initialLeft.minX,
            y: initialLeft.minY,
            width: initialLeft.width + 160,
            height: initialLeft.height
        )

        let result = LinkedResizeCalculator.applyWindowResize(
            initialFrame: initialLeft,
            liveFrame: resizedLeft,
            windowSpan: leftSpan,
            in: layout,
            containerRect: screen
        )

        #expect(result != nil)
        #expect(result?.movedColumnDivider == 1)
        #expect(result?.movedRowDivider == nil)
        #expect(abs((result?.updatedLayout.columnDividers[1] ?? 0) - 0.60) < 1e-6)

        // Neighboring right window should now start exactly 8pt after resizedLeft.maxX
        let updatedRight = FrameCalculator.rect(
            for: rightSpan,
            in: result!.updatedLayout,
            containerRect: screen
        )
        #expect(updatedRight.minX - resizedLeft.maxX == 8)
    }

    @Test("Corner resize updates both vertical and horizontal dividers simultaneously")
    func cornerResizeUpdatesBothAxes() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let layout = GridLayout.uniform(name: "2x2", rows: 2, columns: 2, outerMargin: 0, cellGap: 0)
        let topLeft = CellSpan(row: 0, column: 0)
        let initial = FrameCalculator.rect(for: topLeft, in: layout, containerRect: screen)

        // Resize bottom-right corner from (500, 500) to (650, 400)
        let live = CGRect(x: 0, y: 0, width: 650, height: 400)
        let result = LinkedResizeCalculator.applyWindowResize(
            initialFrame: initial,
            liveFrame: live,
            windowSpan: topLeft,
            in: layout,
            containerRect: screen
        )

        #expect(result?.movedColumnDivider == 0)
        #expect(result?.movedRowDivider == 0)
        #expect(abs((result?.updatedLayout.columnDividers[0] ?? 0) - 0.65) < 1e-6)
        #expect(abs((result?.updatedLayout.rowDividers[0] ?? 0) - 0.40) < 1e-6)
        #expect(
            LinkedResizeCalculator.spanBordersDivider(
                CellSpan(row: 1, column: 1),
                columnDivider: result?.movedColumnDivider,
                rowDivider: result?.movedRowDivider
            )
        )
    }

    @Test("Resizing an outer screen edge does not move any interior divider")
    func outerEdgeReturnsNil() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 800)
        let layout = GridLayout.uniform(name: "2x4", rows: 2, columns: 4, outerMargin: 0, cellGap: 0)
        let span = CellSpan(row: 0, column: 0)
        let initial = FrameCalculator.rect(for: span, in: layout, containerRect: screen)

        // Moving left outer edge (colStart == 0) has no left divider
        let movedOuterLeft = CGRect(x: 40, y: 0, width: initial.width - 40, height: initial.height)
        let result = LinkedResizeCalculator.applyWindowResize(
            initialFrame: initial,
            liveFrame: movedOuterLeft,
            windowSpan: span,
            in: layout,
            containerRect: screen
        )
        #expect(result == nil)
    }

    @Test("Regular grid supports left, top, bottom, and top-left corner resizes with multi-neighbor propagation")
    func regularAllEdgesAndMultiNeighborPropagation() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let layout = GridLayout.uniform(name: "3x3", rows: 3, columns: 3, outerMargin: 0, cellGap: 10)
        // Center cell (row 1, col 1) borders col dividers 0 & 1 and row dividers 0 & 1
        let center = CellSpan(row: 1, column: 1)
        let initial = FrameCalculator.rect(for: center, in: layout, containerRect: screen)

        // 1. Drag left edge leftward by 50pt (maxX stays anchored) -> moves col divider 0
        let leftResized = CGRect(
            x: initial.minX - 50,
            y: initial.minY,
            width: initial.width + 50,
            height: initial.height
        )
        let leftResult = LinkedResizeCalculator.applyWindowResize(
            initialFrame: initial,
            liveFrame: leftResized,
            windowSpan: center,
            in: layout,
            containerRect: screen
        )
        #expect(leftResult?.didMoveDivider == true)
        #expect(leftResult?.movedColumnDivider == 0)
        #expect(leftResult?.movedRowDivider == nil)
        let leftNeighbor = FrameCalculator.rect(
            for: CellSpan(row: 1, column: 0),
            in: leftResult!.updatedLayout,
            containerRect: screen
        )
        #expect(leftResized.minX - leftNeighbor.maxX == 10)

        // 2. Drag top edge upward by 60pt (maxY stays anchored) -> moves row divider 0
        let topResized = CGRect(
            x: initial.minX,
            y: initial.minY - 60,
            width: initial.width,
            height: initial.height + 60
        )
        let topResult = LinkedResizeCalculator.applyWindowResize(
            initialFrame: initial,
            liveFrame: topResized,
            windowSpan: center,
            in: layout,
            containerRect: screen
        )
        #expect(topResult?.movedColumnDivider == nil)
        #expect(topResult?.movedRowDivider == 0)
        let topNeighbor = FrameCalculator.rect(
            for: CellSpan(row: 0, column: 1),
            in: topResult!.updatedLayout,
            containerRect: screen
        )
        #expect(topResized.minY - topNeighbor.maxY == 10)

        // 3. Drag top-left corner -> updates col divider 0 AND row divider 0 simultaneously
        let topLeftCorner = CGRect(
            x: initial.minX - 40,
            y: initial.minY - 40,
            width: initial.width + 40,
            height: initial.height + 40
        )
        let cornerResult = LinkedResizeCalculator.applyWindowResize(
            initialFrame: initial,
            liveFrame: topLeftCorner,
            windowSpan: center,
            in: layout,
            containerRect: screen
        )
        #expect(cornerResult?.movedColumnDivider == 0)
        #expect(cornerResult?.movedRowDivider == 0)

        // Multi-neighbor propagation: cells bordering col divider 0 or row divider 0 are affected; (2, 2) is not
        #expect(LinkedResizeCalculator.targetAffectedByResize(.regular(CellSpan(row: 0, column: 0)), result: cornerResult!, in: layout))
        #expect(LinkedResizeCalculator.targetAffectedByResize(.regular(CellSpan(row: 2, column: 0)), result: cornerResult!, in: layout))
        #expect(LinkedResizeCalculator.targetAffectedByResize(.regular(CellSpan(row: 0, column: 2)), result: cornerResult!, in: layout))
        #expect(LinkedResizeCalculator.targetAffectedByResize(.regular(CellSpan(rowStart: 1, rowEnd: 2, colStart: 1, colEnd: 2)), result: cornerResult!, in: layout))
        #expect(!LinkedResizeCalculator.targetAffectedByResize(.regular(CellSpan(row: 2, column: 2)), result: cornerResult!, in: layout))
        // Mismatched mosaic target on regular layout returns false
        #expect(!LinkedResizeCalculator.targetAffectedByResize(.mosaic([UUID()]), result: cornerResult!, in: layout))
    }

    @Test("Rejects pure drags, sub-tolerance jitter, outer edges, and clamps extreme drags to minTrackFraction")
    func dragRejectionJitterAndMinTrackClamping() {
        let screen = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let layout = GridLayout.uniform(name: "2x4", rows: 2, columns: 4, outerMargin: 8, cellGap: 8)
        let span = CellSpan(row: 0, column: 1)
        let initial = FrameCalculator.rect(for: span, in: layout, containerRect: screen)

        // Pure translation (window dragged right +100pt without anchoring either edge) -> nil
        let translated = initial.offsetBy(dx: 100, dy: 50)
        #expect(
            LinkedResizeCalculator.applyWindowResize(
                initialFrame: initial,
                liveFrame: translated,
                windowSpan: span,
                in: layout,
                containerRect: screen
            ) == nil
        )

        // Sub-tolerance jitter (<= 2pt) -> nil
        let jitter = CGRect(x: initial.minX, y: initial.minY, width: initial.width + 1.5, height: initial.height - 1.0)
        #expect(
            LinkedResizeCalculator.applyWindowResize(
                initialFrame: initial,
                liveFrame: jitter,
                windowSpan: span,
                in: layout,
                containerRect: screen
            ) == nil
        )

        // Outer bottom-right edges on cell (1, 3) cannot move any interior divider
        let bottomRight = CellSpan(row: 1, column: 3)
        let brInitial = FrameCalculator.rect(for: bottomRight, in: layout, containerRect: screen)
        let brOuter = CGRect(x: brInitial.minX, y: brInitial.minY, width: brInitial.width - 40, height: brInitial.height - 40)
        #expect(
            LinkedResizeCalculator.applyWindowResize(
                initialFrame: brInitial,
                liveFrame: brOuter,
                windowSpan: bottomRight,
                in: layout,
                containerRect: screen
            ) == nil
        )

        // Extreme drag far past adjacent divider clamps safely to neighbor - minTrackFraction
        let extremeRight = CGRect(x: initial.minX, y: initial.minY, width: 1500, height: initial.height)
        let clampedResult = LinkedResizeCalculator.applyWindowResize(
            initialFrame: initial,
            liveFrame: extremeRight,
            windowSpan: span,
            in: layout,
            containerRect: screen
        )
        #expect(clampedResult?.movedColumnDivider == 1)
        let newDivider = clampedResult!.updatedLayout.columnDividers[1]
        let rightNeighborDivider = clampedResult!.updatedLayout.columnDividers[2]
        #expect(abs(newDivider - (rightNeighborDivider - layout.minTrackFraction)) < 1e-6)
        #expect(LinkedResizeResult(updatedLayout: layout, movedColumnDivider: nil, movedRowDivider: nil).didMoveDivider == false)
    }

    @Test("Mosaic linked resize supports left, top, corner dual-split drags, perpendicular isolation, and clamping")
    func mosaicMultiEdgeCornerIsolationAndClamping() {
        let screen = CGRect(x: -2000, y: 0, width: 1000, height: 800)
        let focus = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack(), outerMargin: 0, cellGap: 8)
        let focusTiles = FrameCalculator.tiles(for: focus, in: screen)
        let bottomRightTile = focusTiles[2]
        let bottomRightTarget: SnapTarget = .mosaic([bottomRightTile.leafID!])

        // 1. Drag top-left corner of bottom-right tile -> updates BOTH root column split and right row split
        let cornerLive = CGRect(
            x: bottomRightTile.rect.minX - 100,
            y: bottomRightTile.rect.minY - 80,
            width: bottomRightTile.rect.width + 100,
            height: bottomRightTile.rect.height + 80
        )
        let cornerResult = LinkedResizeCalculator.applyTargetResize(
            initialFrame: bottomRightTile.rect,
            liveFrame: cornerLive,
            target: bottomRightTarget,
            in: focus,
            containerRect: screen
        )
        #expect(cornerResult != nil)
        #expect(cornerResult!.didMoveDivider)
        #expect(cornerResult!.movedSplitIDs.count == 2)
        // All 3 tiles are affected because root column split was moved
        for tile in focusTiles {
            #expect(LinkedResizeCalculator.targetAffectedByResize(tile.snapTarget, result: cornerResult!, in: focus))
        }

        // 2. Pure translation and outer edge drag in mosaic return nil
        let movedOnly = bottomRightTile.rect.offsetBy(dx: -50, dy: -50)
        #expect(
            LinkedResizeCalculator.applyTargetResize(
                initialFrame: bottomRightTile.rect,
                liveFrame: movedOnly,
                target: bottomRightTarget,
                in: focus,
                containerRect: screen
            ) == nil
        )
        let outerRightDrag = CGRect(
            x: bottomRightTile.rect.minX,
            y: bottomRightTile.rect.minY,
            width: bottomRightTile.rect.width - 40,
            height: bottomRightTile.rect.height
        )
        #expect(
            LinkedResizeCalculator.applyTargetResize(
                initialFrame: bottomRightTile.rect,
                liveFrame: outerRightDrag,
                target: bottomRightTarget,
                in: focus,
                containerRect: screen
            ) == nil
        )

        // 3. Perpendicular range isolation in Ultrawide Bento (left and right columns both have y=400 splits)
        let bento = GridLayout.mosaic(name: "Bento", root: .ultrawideBento(), outerMargin: 0, cellGap: 8)
        let bentoTiles = FrameCalculator.tiles(for: bento, in: screen)
        // bentoTiles: [0]=topLeft, [1]=bottomLeft, [2]=centerHero, [3]=topRight, [4]=bottomRight
        let topLeftRect = bentoTiles[0].rect
        let topLeftDraggedDown = CGRect(
            x: topLeftRect.minX,
            y: topLeftRect.minY,
            width: topLeftRect.width,
            height: topLeftRect.height + 120
        )
        let bentoResult = LinkedResizeCalculator.applyTargetResize(
            initialFrame: topLeftRect,
            liveFrame: topLeftDraggedDown,
            target: bentoTiles[0].snapTarget,
            in: bento,
            containerRect: screen
        )
        #expect(bentoResult?.movedSplitIDs.count == 1)
        #expect(LinkedResizeCalculator.targetAffectedByResize(bentoTiles[0].snapTarget, result: bentoResult!, in: bento))
        #expect(LinkedResizeCalculator.targetAffectedByResize(bentoTiles[1].snapTarget, result: bentoResult!, in: bento))
        #expect(!LinkedResizeCalculator.targetAffectedByResize(bentoTiles[2].snapTarget, result: bentoResult!, in: bento))
        #expect(!LinkedResizeCalculator.targetAffectedByResize(bentoTiles[3].snapTarget, result: bentoResult!, in: bento))
        #expect(!LinkedResizeCalculator.targetAffectedByResize(bentoTiles[4].snapTarget, result: bentoResult!, in: bento))

        // 4. Extreme mosaic drag clamps split ratio to [max(minTrackFraction, 0.10), 1 - max(minTrackFraction, 0.10)]
        let extremeDown = CGRect(
            x: topLeftRect.minX,
            y: topLeftRect.minY,
            width: topLeftRect.width,
            height: 2000
        )
        let clampedMosaic = LinkedResizeCalculator.applyTargetResize(
            initialFrame: topLeftRect,
            liveFrame: extremeDown,
            target: bentoTiles[0].snapTarget,
            in: bento,
            containerRect: screen
        )
        let movedID = clampedMosaic!.movedSplitIDs.first!
        let movedDivider = FrameCalculator.mosaicDividers(for: clampedMosaic!.updatedLayout, in: screen)
            .first(where: { $0.id == movedID })
        let expectedMaxRatio = 1.0 - max(bento.minTrackFraction, 0.10)
        #expect(abs((movedDivider?.ratio ?? 0) - expectedMaxRatio) < 1e-6)
    }
}
