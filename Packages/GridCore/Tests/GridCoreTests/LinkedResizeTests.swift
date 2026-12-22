import CoreGraphics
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
}
