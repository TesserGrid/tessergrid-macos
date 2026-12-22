import Foundation
import Testing
@testable import GridCore

@Suite("GridLayout & CellSpan")
struct GridLayoutTests {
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
}
