import Foundation

/// Axis along which grid dividers and tracks are arranged.
public enum TrackAxis: String, Codable, Hashable, Sendable, CaseIterable {
    /// Vertical dividers separating columns left-to-right.
    case column
    /// Horizontal dividers separating rows top-to-bottom.
    case row
}

/// Resolution-independent grid definition supporting both:
/// - **Regular grids** (`mosaicRoot == nil`): orthogonal rows × columns using normalized dividers in `(0, 1)`.
/// - **Dynamic Mosaic grids** (`mosaicRoot != nil`): asymmetric split-tree tiles with independent sizes.
public struct GridLayout: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    /// Sorted normalized positions in `(0, 1)` for vertical column dividers (regular grids). Count equals `columnCount - 1`.
    public var columnDividers: [Double]
    /// Sorted normalized positions in `(0, 1)` for horizontal row dividers (regular grids). Count equals `rowCount - 1`.
    public var rowDividers: [Double]
    /// Space in points between the usable screen edges and the outer grid boundary.
    public var outerMargin: Double
    /// Space in points between adjacent cells along an interior divider.
    public var cellGap: Double
    /// Minimum normalized width/height allowed for any column, row, or mosaic split branch.
    public var minTrackFraction: Double
    /// When non-nil, this layout uses a Dynamic Mosaic split tree instead of a regular row × column matrix.
    public var mosaicRoot: SplitNode?
    /// Whether this layout is one of TesserGrid's built-in default presets (vs. a user-created custom grid).
    public var isDefault: Bool

    public static let defaultMinTrackFraction: Double = 0.08
    private static let uniformityTolerance: Double = 1e-4

    /// Names of built-in starter presets, used when migrating persisted layouts that predate `isDefault`.
    public static let starterPresetNames: Set<String> = [
        "2 × 4 Default",
        "Focus + Stack",
        "Ultrawide Bento",
        "Dashboard 1 + 3",
        "1 × 2 Halves",
        "1 × 3 Thirds",
        "2 × 3 Six-Up"
    ]

    public init(
        id: UUID = UUID(),
        name: String,
        columnDividers: [Double],
        rowDividers: [Double],
        outerMargin: Double = 8,
        cellGap: Double = 8,
        minTrackFraction: Double = GridLayout.defaultMinTrackFraction,
        mosaicRoot: SplitNode? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.outerMargin = outerMargin.isFinite ? max(0, outerMargin) : 0
        self.cellGap = cellGap.isFinite ? max(0, cellGap) : 0
        self.minTrackFraction = minTrackFraction.isFinite
            ? min(max(minTrackFraction, 0.02), 0.45)
            : Self.defaultMinTrackFraction
        self.columnDividers = Self.sanitizedDividers(columnDividers, minTrackFraction: self.minTrackFraction)
        self.rowDividers = Self.sanitizedDividers(rowDividers, minTrackFraction: self.minTrackFraction)
        self.mosaicRoot = mosaicRoot?.sanitized()
        self.isDefault = isDefault
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        let name = try container.decode(String.self, forKey: .name)
        let columnDividers = try container.decodeIfPresent([Double].self, forKey: .columnDividers) ?? []
        let rowDividers = try container.decodeIfPresent([Double].self, forKey: .rowDividers) ?? []
        let outerMargin = try container.decodeIfPresent(Double.self, forKey: .outerMargin) ?? 8
        let cellGap = try container.decodeIfPresent(Double.self, forKey: .cellGap) ?? 8
        let minTrackFraction = try container.decodeIfPresent(Double.self, forKey: .minTrackFraction) ?? Self.defaultMinTrackFraction
        let mosaicRoot = try container.decodeIfPresent(SplitNode.self, forKey: .mosaicRoot)
        let isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault)
            ?? Self.starterPresetNames.contains(name)
        self.init(
            id: id,
            name: name,
            columnDividers: columnDividers,
            rowDividers: rowDividers,
            outerMargin: outerMargin,
            cellGap: cellGap,
            minTrackFraction: minTrackFraction,
            mosaicRoot: mosaicRoot,
            isDefault: isDefault
        )
    }

    /// Creates a uniform regular `rows × columns` grid layout.
    public static func uniform(
        id: UUID = UUID(),
        name: String,
        rows: Int,
        columns: Int,
        outerMargin: Double = 8,
        cellGap: Double = 8,
        minTrackFraction: Double = GridLayout.defaultMinTrackFraction,
        isDefault: Bool = false
    ) -> GridLayout {
        let clampedRows = max(1, rows)
        let clampedCols = max(1, columns)
        let effectiveMinTrack = min(
            minTrackFraction,
            1.0 / Double(max(clampedRows, clampedCols)) * 0.5
        )
        return GridLayout(
            id: id,
            name: name,
            columnDividers: equalDividers(forTrackCount: clampedCols),
            rowDividers: equalDividers(forTrackCount: clampedRows),
            outerMargin: outerMargin,
            cellGap: cellGap,
            minTrackFraction: effectiveMinTrack,
            mosaicRoot: nil,
            isDefault: isDefault
        )
    }

    /// Builds a one-shot Dwindle mosaic layout alternating splits starting from `bounds`' longer axis.
    /// Returns `nil` when `windowCount` exceeds `SplitNode.maxAllowedDepth + 1` or any tile would fall below 80 × 80 pt.
    public func dwindle(windowCount: Int, in bounds: CGRect) -> GridLayout? {
        guard (1...(SplitNode.maxAllowedDepth + 1)).contains(windowCount) else { return nil }
        let rect = bounds.standardized
        let startWithRow = rect.height > rect.width
        var root = SplitNode.leaf(id: UUID())
        for depth in (0..<(windowCount - 1)).reversed() {
            let axis: TrackAxis = (depth.isMultiple(of: 2) != startWithRow) ? .column : .row
            root = .split(
                id: UUID(),
                axis: axis,
                ratio: 0.5,
                first: .leaf(id: UUID()),
                second: root
            )
        }
        let layout = GridLayout.mosaic(name: "Dwindle", root: root, outerMargin: outerMargin, cellGap: cellGap)
        let tiles = FrameCalculator.tiles(for: layout, in: rect)
        // Match the minimum visible window dimensions in WindowManager.
        guard tiles.count == windowCount,
              tiles.allSatisfy({ $0.rect.width >= 80 && $0.rect.height >= 80 }) else {
            return nil
        }
        return layout
    }

    /// Creates a Dynamic Mosaic grid layout backed by a split tree.
    public static func mosaic(
        id: UUID = UUID(),
        name: String,
        root: SplitNode,
        outerMargin: Double = 8,
        cellGap: Double = 8,
        minTrackFraction: Double = 0.12,
        isDefault: Bool = false
    ) -> GridLayout {
        GridLayout(
            id: id,
            name: name,
            columnDividers: [],
            rowDividers: [],
            outerMargin: outerMargin,
            cellGap: cellGap,
            minTrackFraction: minTrackFraction,
            mosaicRoot: root,
            isDefault: isDefault
        )
    }

    /// The default starter layout: 2 rows × 4 columns.
    public static func defaultTwoByFour(id: UUID = UUID()) -> GridLayout {
        .uniform(id: id, name: "2 × 4 Default", rows: 2, columns: 4, isDefault: true)
    }

    /// Built-in starter presets seeded on first launch (both regular and dynamic mosaic).
    public static func starterPresets() -> [GridLayout] {
        [
            .defaultTwoByFour(),
            .mosaic(name: "Focus + Stack", root: .focusAndStack(), isDefault: true),
            .mosaic(name: "Ultrawide Bento", root: .ultrawideBento(), isDefault: true),
            .mosaic(name: "Dashboard 1 + 3", root: .dashboardOnePlusThree(), isDefault: true),
            .uniform(name: "1 × 2 Halves", rows: 1, columns: 2, isDefault: true),
            .uniform(name: "1 × 3 Thirds", rows: 1, columns: 3, isDefault: true),
            .uniform(name: "2 × 3 Six-Up", rows: 2, columns: 3, isDefault: true)
        ]
    }

    // MARK: - Mode & Derived Metadata

    public var kind: GridKind {
        mosaicRoot == nil ? .regular : .mosaic
    }

    public var isMosaic: Bool {
        mosaicRoot != nil
    }

    public var columnCount: Int { columnDividers.count + 1 }
    public var rowCount: Int { rowDividers.count + 1 }

    public var tileCount: Int {
        mosaicRoot?.leafCount ?? (rowCount * columnCount)
    }

    public var summaryLabel: String {
        if let root = mosaicRoot {
            let count = root.leafCount
            return count == 1 ? "1 tile" : "\(count) tiles"
        }
        return "\(rowCount) × \(columnCount)"
    }

    public var fullGridTarget: SnapTarget {
        if let root = mosaicRoot {
            return .mosaic(Set(root.leafIDs))
        }
        return .regular(
            CellSpan(
                rowStart: 0,
                rowEnd: max(0, rowCount - 1),
                colStart: 0,
                colEnd: max(0, columnCount - 1)
            )
        )
    }

    /// Column boundaries from `0.0` through `1.0` (count = `columnCount + 1`).
    public var columnEdges: [Double] { [0.0] + columnDividers + [1.0] }

    /// Row boundaries from `0.0` through `1.0` (count = `rowCount + 1`).
    public var rowEdges: [Double] { [0.0] + rowDividers + [1.0] }

    /// Normalized width of each column (sums to `1.0`).
    public var columnFractions: [Double] { Self.trackFractions(from: columnDividers) }

    /// Normalized height of each row (sums to `1.0`).
    public var rowFractions: [Double] { Self.trackFractions(from: rowDividers) }

    public func dividers(for axis: TrackAxis) -> [Double] {
        switch axis {
        case .column: columnDividers
        case .row: rowDividers
        }
    }

    public func trackCount(for axis: TrackAxis) -> Int {
        switch axis {
        case .column: columnCount
        case .row: rowCount
        }
    }

    public func isUniform(axis: TrackAxis) -> Bool {
        let current = dividers(for: axis)
        let expected = Self.equalDividers(forTrackCount: current.count + 1)
        guard current.count == expected.count else { return false }
        return zip(current, expected).allSatisfy { abs($0 - $1) <= Self.uniformityTolerance }
    }

    /// Converts a regular row × column layout into a Dynamic Mosaic layout with matching initial tiles.
    public func convertedToMosaic() -> GridLayout {
        if isMosaic { return self }
        let root = SplitNode.fromRegularGrid(
            columnDividers: columnDividers,
            rowDividers: rowDividers
        )
        return GridLayout(
            id: id,
            name: name,
            columnDividers: [],
            rowDividers: [],
            outerMargin: outerMargin,
            cellGap: cellGap,
            minTrackFraction: max(minTrackFraction, 0.10),
            mosaicRoot: root,
            isDefault: isDefault
        )
    }

    // MARK: - Regular Grid Editing Operations

    /// Adds a track (column or row) on a regular grid.
    @discardableResult
    public mutating func addTrack(axis: TrackAxis) -> Bool {
        guard !isMosaic else { return false }
        let count = trackCount(for: axis)
        if isUniform(axis: axis) {
            let nextFraction = 1.0 / Double(count + 1)
            guard nextFraction >= minTrackFraction - 1e-9 else { return false }
            setDividers(Self.equalDividers(forTrackCount: count + 1), for: axis)
            return true
        }

        let current = dividers(for: axis)
        let edges = [0.0] + current + [1.0]
        var widestIndex = 0
        var widestSpan = -1.0
        for i in 0..<(edges.count - 1) {
            let span = edges[i + 1] - edges[i]
            if span > widestSpan {
                widestSpan = span
                widestIndex = i
            }
        }

        guard widestSpan >= minTrackFraction * 2.0 - 1e-9 else { return false }
        let midpoint = (edges[widestIndex] + edges[widestIndex + 1]) / 2.0
        var updated = current
        updated.insert(midpoint, at: widestIndex)
        setDividers(updated, for: axis)
        return true
    }

    /// Removes a track (column or row) on a regular grid if more than one exists.
    @discardableResult
    public mutating func removeTrack(axis: TrackAxis) -> Bool {
        guard !isMosaic else { return false }
        let count = trackCount(for: axis)
        guard count > 1 else { return false }

        if isUniform(axis: axis) {
            setDividers(Self.equalDividers(forTrackCount: count - 1), for: axis)
            return true
        }

        let current = dividers(for: axis)
        let fractions = Self.trackFractions(from: current)
        var bestDividerIndex = current.count - 1
        var smallestCombined = Double.infinity
        for i in 0..<current.count {
            let combined = fractions[i] + fractions[i + 1]
            if combined < smallestCombined {
                smallestCombined = combined
                bestDividerIndex = i
            }
        }
        return removeDivider(axis: axis, at: bestDividerIndex)
    }

    /// Removes the specific divider at `index` on a regular grid, merging its two neighboring tracks.
    @discardableResult
    public mutating func removeDivider(axis: TrackAxis, at index: Int) -> Bool {
        guard !isMosaic else { return false }
        var current = dividers(for: axis)
        guard current.indices.contains(index) else { return false }
        current.remove(at: index)
        setDividers(current, for: axis)
        return true
    }

    /// Moves a divider on a regular grid to `proposedValue`, clamped safely between neighbors ± `minTrackFraction`.
    @discardableResult
    public mutating func moveDivider(
        axis: TrackAxis,
        at index: Int,
        to proposedValue: Double,
        snapStep: Double? = nil
    ) -> Double? {
        guard !isMosaic else { return nil }
        guard !proposedValue.isNaN else { return nil }
        var current = dividers(for: axis)
        guard current.indices.contains(index) else { return nil }

        let lowerBound = (index == 0 ? 0.0 : current[index - 1]) + minTrackFraction
        let upperBound = (index == current.count - 1 ? 1.0 : current[index + 1]) - minTrackFraction

        var candidate = proposedValue
        if let step = snapStep, step.isFinite, step > 0, candidate.isFinite {
            candidate = (candidate / step).rounded() * step
        }

        let clamped: Double
        if lowerBound <= upperBound {
            clamped = min(max(candidate, lowerBound), upperBound)
        } else {
            clamped = (lowerBound + upperBound) / 2.0
        }

        current[index] = clamped
        setDividers(current, for: axis)
        return clamped
    }

    // MARK: - Dynamic Mosaic Editing Operations

    /// Splits a tile in a Dynamic Mosaic layout along `axis` (`.column` = left|right, `.row` = top/bottom).
    @discardableResult
    public mutating func splitMosaicTile(_ leafID: UUID, axis: TrackAxis, ratio: Double = 0.5) -> Bool {
        guard let root = mosaicRoot, root.containsLeaf(leafID) else { return false }
        mosaicRoot = root.splittingLeaf(leafID, axis: axis, ratio: ratio)
        return true
    }

    /// Removes a tile in a Dynamic Mosaic layout, expanding its sibling to fill the space.
    /// Refuses to remove the last remaining tile.
    @discardableResult
    public mutating func removeMosaicTile(_ leafID: UUID) -> Bool {
        guard let root = mosaicRoot, root.leafCount > 1, root.containsLeaf(leafID),
              let updated = root.removingLeaf(leafID) else {
            return false
        }
        mosaicRoot = updated
        return true
    }

    /// Updates a split bar's ratio in a Dynamic Mosaic layout.
    @discardableResult
    public mutating func moveMosaicDivider(
        _ splitID: UUID,
        to proposedRatio: Double,
        snapStep: Double? = nil
    ) -> Bool {
        guard !proposedRatio.isNaN, let root = mosaicRoot, root.containsSplit(splitID) else { return false }
        mosaicRoot = root.updatingSplitRatio(
            splitID,
            to: proposedRatio,
            minRatio: max(minTrackFraction, 0.10),
            snapStep: snapStep
        )
        return true
    }

    /// Resets divider spacing to equal proportions (regular axis/both, or balanced mosaic tree).
    public mutating func equalize(axis: TrackAxis? = nil) {
        if let root = mosaicRoot {
            mosaicRoot = root.equalized()
            return
        }
        switch axis {
        case .column:
            columnDividers = Self.equalDividers(forTrackCount: columnCount)
        case .row:
            rowDividers = Self.equalDividers(forTrackCount: rowCount)
        case nil:
            columnDividers = Self.equalDividers(forTrackCount: columnCount)
            rowDividers = Self.equalDividers(forTrackCount: rowCount)
        }
    }

    /// Clamps a `CellSpan` so all indices stay within a regular layout's valid row/column bounds.
    public func clamped(_ span: CellSpan) -> CellSpan {
        let maxRow = max(0, rowCount - 1)
        let maxCol = max(0, columnCount - 1)
        let rStart = min(max(span.rowStart, 0), maxRow)
        let rEnd = min(max(span.rowEnd, rStart), maxRow)
        let cStart = min(max(span.colStart, 0), maxCol)
        let cEnd = min(max(span.colEnd, cStart), maxCol)
        return CellSpan(rowStart: rStart, rowEnd: rEnd, colStart: cStart, colEnd: cEnd)
    }

    /// Clamps any `SnapTarget` so it references valid cells or leaf tiles in this layout.
    public func clamped(_ target: SnapTarget) -> SnapTarget {
        if let root = mosaicRoot {
            let validIDs = Set(root.leafIDs)
            switch target {
            case .mosaic(let requested):
                let filtered = requested.intersection(validIDs)
                if !filtered.isEmpty {
                    return .mosaic(filtered)
                }
            case .regular:
                break
            }
            if let first = root.leafIDs.first {
                return .mosaic([first])
            }
            return .mosaic([])
        } else {
            switch target {
            case .regular(let span):
                return .regular(clamped(span))
            case .mosaic:
                return .regular(CellSpan(row: 0, column: 0))
            }
        }
    }

    // MARK: - Helpers

    private mutating func setDividers(_ dividers: [Double], for axis: TrackAxis) {
        switch axis {
        case .column: columnDividers = dividers
        case .row: rowDividers = dividers
        }
    }

    public static func equalDividers(forTrackCount count: Int) -> [Double] {
        guard count > 1 else { return [] }
        return (1..<count).map { Double($0) / Double(count) }
    }

    private static func trackFractions(from dividers: [Double]) -> [Double] {
        let edges = [0.0] + dividers + [1.0]
        return (0..<(edges.count - 1)).map { edges[$0 + 1] - edges[$0] }
    }

    /// Sorts and filters divider values so they stay strictly within `(0, 1)` and respect `minTrackFraction`.
    private static func sanitizedDividers(_ raw: [Double], minTrackFraction: Double) -> [Double] {
        let sorted = raw
            .filter { $0.isFinite && $0 > 0.0 && $0 < 1.0 }
            .sorted()

        var result: [Double] = []
        var previous = 0.0
        for value in sorted {
            let minAllowed = previous + minTrackFraction
            let maxAllowed = 1.0 - minTrackFraction
            guard minAllowed <= maxAllowed + 1e-9 else { break }
            let adjusted = min(max(value, minAllowed), maxAllowed)
            if adjusted - previous >= minTrackFraction - 1e-9 && 1.0 - adjusted >= minTrackFraction - 1e-9 {
                result.append(adjusted)
                previous = adjusted
            }
        }
        return result
    }
}
