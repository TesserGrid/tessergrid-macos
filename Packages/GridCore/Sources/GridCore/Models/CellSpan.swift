import Foundation

/// Cardinal direction for keyboard-driven grid navigation and span resizing.
public enum GridDirection: String, Codable, Hashable, Sendable, CaseIterable {
    case left
    case right
    case up
    case down
}

/// Rectangular selection of one or more adjacent grid cells (zero-based, inclusive).
public struct CellSpan: Hashable, Codable, Sendable {
    public let rowStart: Int
    public let rowEnd: Int
    public let colStart: Int
    public let colEnd: Int

    public init(rowStart: Int, rowEnd: Int, colStart: Int, colEnd: Int) {
        self.rowStart = min(rowStart, rowEnd)
        self.rowEnd = max(rowStart, rowEnd)
        self.colStart = min(colStart, colEnd)
        self.colEnd = max(colStart, colEnd)
    }

    /// Single-cell span at `(row, column)`.
    public init(row: Int, column: Int) {
        self.init(rowStart: row, rowEnd: row, colStart: column, colEnd: column)
    }

    /// Bounding rectangle covering both `first` and `second` spans.
    public init(union first: CellSpan, _ second: CellSpan) {
        self.init(
            rowStart: min(first.rowStart, second.rowStart),
            rowEnd: max(first.rowEnd, second.rowEnd),
            colStart: min(first.colStart, second.colStart),
            colEnd: max(first.colEnd, second.colEnd)
        )
    }

    public var rowCount: Int { rowEnd - rowStart + 1 }
    public var columnCount: Int { colEnd - colStart + 1 }
    public var cellCount: Int { rowCount * columnCount }
    public var isSingleCell: Bool { rowCount == 1 && columnCount == 1 }

    public func contains(row: Int, column: Int) -> Bool {
        row >= rowStart && row <= rowEnd && column >= colStart && column <= colEnd
    }

    /// Translates the entire span by one cell in `direction`, preserving its size within `layout`.
    public func moved(_ direction: GridDirection, in layout: GridLayout) -> CellSpan {
        let clamped = layout.clamped(self)
        switch direction {
        case .left:
            let shift = min(1, clamped.colStart)
            return CellSpan(
                rowStart: clamped.rowStart,
                rowEnd: clamped.rowEnd,
                colStart: clamped.colStart - shift,
                colEnd: clamped.colEnd - shift
            )
        case .right:
            let maxShift = max(0, (layout.columnCount - 1) - clamped.colEnd)
            let shift = min(1, maxShift)
            return CellSpan(
                rowStart: clamped.rowStart,
                rowEnd: clamped.rowEnd,
                colStart: clamped.colStart + shift,
                colEnd: clamped.colEnd + shift
            )
        case .up:
            let shift = min(1, clamped.rowStart)
            return CellSpan(
                rowStart: clamped.rowStart - shift,
                rowEnd: clamped.rowEnd - shift,
                colStart: clamped.colStart,
                colEnd: clamped.colEnd
            )
        case .down:
            let maxShift = max(0, (layout.rowCount - 1) - clamped.rowEnd)
            let shift = min(1, maxShift)
            return CellSpan(
                rowStart: clamped.rowStart + shift,
                rowEnd: clamped.rowEnd + shift,
                colStart: clamped.colStart,
                colEnd: clamped.colEnd
            )
        }
    }

    /// Expands the span by one track in `direction`, clamped to `layout` bounds.
    public func expanded(_ direction: GridDirection, in layout: GridLayout) -> CellSpan {
        let clamped = layout.clamped(self)
        switch direction {
        case .left:
            return CellSpan(
                rowStart: clamped.rowStart,
                rowEnd: clamped.rowEnd,
                colStart: max(0, clamped.colStart - 1),
                colEnd: clamped.colEnd
            )
        case .right:
            return CellSpan(
                rowStart: clamped.rowStart,
                rowEnd: clamped.rowEnd,
                colStart: clamped.colStart,
                colEnd: min(layout.columnCount - 1, clamped.colEnd + 1)
            )
        case .up:
            return CellSpan(
                rowStart: max(0, clamped.rowStart - 1),
                rowEnd: clamped.rowEnd,
                colStart: clamped.colStart,
                colEnd: clamped.colEnd
            )
        case .down:
            return CellSpan(
                rowStart: clamped.rowStart,
                rowEnd: min(layout.rowCount - 1, clamped.rowEnd + 1),
                colStart: clamped.colStart,
                colEnd: clamped.colEnd
            )
        }
    }

    /// Shrinks the span by one track from the opposite edge of `direction` if span size > 1.
    ///
    /// For example, `.left` pulls the right edge leftward; `.right` pulls the left edge rightward.
    public func shrunk(_ direction: GridDirection) -> CellSpan {
        switch direction {
        case .left:
            guard colEnd > colStart else { return self }
            return CellSpan(rowStart: rowStart, rowEnd: rowEnd, colStart: colStart, colEnd: colEnd - 1)
        case .right:
            guard colEnd > colStart else { return self }
            return CellSpan(rowStart: rowStart, rowEnd: rowEnd, colStart: colStart + 1, colEnd: colEnd)
        case .up:
            guard rowEnd > rowStart else { return self }
            return CellSpan(rowStart: rowStart, rowEnd: rowEnd - 1, colStart: colStart, colEnd: colEnd)
        case .down:
            guard rowEnd > rowStart else { return self }
            return CellSpan(rowStart: rowStart + 1, rowEnd: rowEnd, colStart: colStart, colEnd: colEnd)
        }
    }
}
