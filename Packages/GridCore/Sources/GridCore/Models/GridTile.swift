import CoreGraphics
import Foundation

/// Distinguishes classic uniform/non-uniform `Row × Column` grids from asymmetric Dynamic Mosaic grids.
public enum GridKind: String, Codable, Hashable, Sendable {
    case regular
    case mosaic
}

/// Concrete resolved geometry for a single tile in either a regular or dynamic mosaic grid.
public struct ResolvedTile: Identifiable, Equatable, Sendable {
    public let id: String
    /// 1-based display number shown in overlays and editors.
    public let displayIndex: Int
    public let rect: CGRect
    /// Non-nil for regular `Row × Column` grids.
    public let cellSpan: CellSpan?
    /// Non-nil for dynamic mosaic grids.
    public let leafID: UUID?

    public init(
        id: String,
        displayIndex: Int,
        rect: CGRect,
        cellSpan: CellSpan?,
        leafID: UUID?
    ) {
        self.id = id
        self.displayIndex = displayIndex
        self.rect = rect
        self.cellSpan = cellSpan
        self.leafID = leafID
    }

    public var snapTarget: SnapTarget {
        if let leafID {
            return .mosaic([leafID])
        }
        return .regular(cellSpan ?? CellSpan(row: 0, column: 0))
    }
}

/// Concrete resolved geometry for an interior split divider bar in a dynamic mosaic grid.
public struct ResolvedMosaicDivider: Identifiable, Equatable, Sendable {
    /// Matches the `.split` node's `id`.
    public let id: UUID
    /// `.column` = vertical bar dividing left | right; `.row` = horizontal bar dividing top / bottom.
    public let axis: TrackAxis
    /// X coordinate (for `.column`) or Y coordinate (for `.row`) of the divider center.
    public let position: CGFloat
    /// Parent subtree bounding rect along which this divider spans.
    public let bounds: CGRect
    /// Normalized ratio `[0, 1]` belonging to the `first` child of this split.
    public let ratio: Double

    public init(id: UUID, axis: TrackAxis, position: CGFloat, bounds: CGRect, ratio: Double) {
        self.id = id
        self.axis = axis
        self.position = position
        self.bounds = bounds
        self.ratio = ratio
    }

    public var firstPercent: Int { Int((ratio * 100).rounded()) }
    public var secondPercent: Int { max(0, 100 - firstPercent) }
}

/// Mode-agnostic snap target supporting single or multi-cell spans in both regular and dynamic mosaic grids.
public enum SnapTarget: Hashable, Codable, Sendable {
    case regular(CellSpan)
    case mosaic(Set<UUID>)

    public var tileCount: Int {
        switch self {
        case .regular(let span): span.cellCount
        case .mosaic(let ids): ids.count
        }
    }

    public var isSingleTile: Bool {
        tileCount == 1
    }

    public func contains(tile: ResolvedTile) -> Bool {
        switch self {
        case .regular(let span):
            guard let cell = tile.cellSpan else { return false }
            return span.contains(row: cell.rowStart, column: cell.colStart)
        case .mosaic(let ids):
            guard let leafID = tile.leafID else { return false }
            return ids.contains(leafID)
        }
    }
}
