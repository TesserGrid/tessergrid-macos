import CoreGraphics
import Foundation

/// Binary space partitioning tree representing a dynamic mosaic layout where every tile
/// can be split independently into columns (left | right) or rows (top / bottom).
public indirect enum SplitNode: Codable, Equatable, Hashable, Sendable {
    /// A single snap zone tile.
    case leaf(id: UUID)
    /// Divides its bounding rectangle into `first` and `second` along `axis` at normalized `ratio`.
    /// - `.column`: `first` is Left, `second` is Right (vertical divider).
    /// - `.row`: `first` is Top, `second` is Bottom (horizontal divider).
    case split(
        id: UUID,
        axis: TrackAxis,
        ratio: Double,
        first: SplitNode,
        second: SplitNode
    )

    // MARK: - Validation & Sanitization

    /// Maximum supported split-tree nesting depth to prevent stack exhaustion on malformed data.
    public static let maxAllowedDepth: Int = 12

    /// Returns a sanitized copy of the tree with finite clamped ratios, unique leaf/split UUIDs,
    /// and nesting depth capped at `maxDepth`.
    public func sanitized(maxDepth: Int = SplitNode.maxAllowedDepth) -> SplitNode {
        var seenLeafIDs = Set<UUID>()
        var seenSplitIDs = Set<UUID>()
        return sanitizeNode(
            depth: 0,
            maxDepth: max(1, maxDepth),
            seenLeafIDs: &seenLeafIDs,
            seenSplitIDs: &seenSplitIDs
        )
    }

    private func sanitizeNode(
        depth: Int,
        maxDepth: Int,
        seenLeafIDs: inout Set<UUID>,
        seenSplitIDs: inout Set<UUID>
    ) -> SplitNode {
        switch self {
        case .leaf(let id):
            let uniqueID = seenLeafIDs.insert(id).inserted ? id : UUID()
            return .leaf(id: uniqueID)

        case .split(let id, let axis, let ratio, let first, let second):
            if depth >= maxDepth {
                let fallbackID = first.leafIDs.first ?? UUID()
                let uniqueID = seenLeafIDs.insert(fallbackID).inserted ? fallbackID : UUID()
                return .leaf(id: uniqueID)
            }
            let uniqueSplitID = seenSplitIDs.insert(id).inserted ? id : UUID()
            let safeRatio = ratio.isFinite ? min(max(ratio, 0.05), 0.95) : 0.5
            let cleanFirst = first.sanitizeNode(
                depth: depth + 1,
                maxDepth: maxDepth,
                seenLeafIDs: &seenLeafIDs,
                seenSplitIDs: &seenSplitIDs
            )
            let cleanSecond = second.sanitizeNode(
                depth: depth + 1,
                maxDepth: maxDepth,
                seenLeafIDs: &seenLeafIDs,
                seenSplitIDs: &seenSplitIDs
            )
            return .split(
                id: uniqueSplitID,
                axis: axis,
                ratio: safeRatio,
                first: cleanFirst,
                second: cleanSecond
            )
        }
    }

    // MARK: - Inspection

    /// All leaf tile IDs in deterministic traversal order (top-left to bottom-right).
    public var leafIDs: [UUID] {
        switch self {
        case .leaf(let id):
            [id]
        case .split(_, _, _, let first, let second):
            first.leafIDs + second.leafIDs
        }
    }

    public var leafCount: Int {
        switch self {
        case .leaf:
            1
        case .split(_, _, _, let first, let second):
            first.leafCount + second.leafCount
        }
    }

    public func containsLeaf(_ targetID: UUID) -> Bool {
        switch self {
        case .leaf(let id):
            id == targetID
        case .split(_, _, _, let first, let second):
            first.containsLeaf(targetID) || second.containsLeaf(targetID)
        }
    }

    public func containsSplit(_ targetSplitID: UUID) -> Bool {
        switch self {
        case .leaf:
            false
        case .split(let id, _, _, let first, let second):
            id == targetSplitID || first.containsSplit(targetSplitID) || second.containsSplit(targetSplitID)
        }
    }

    /// Returns all leaf IDs residing under the split node with `splitID`.
    public func leafIDs(underSplit splitID: UUID) -> Set<UUID> {
        switch self {
        case .leaf:
            return []
        case .split(let id, _, _, let first, let second):
            if id == splitID {
                return Set(first.leafIDs + second.leafIDs)
            }
            let fromFirst = first.leafIDs(underSplit: splitID)
            if !fromFirst.isEmpty { return fromFirst }
            return second.leafIDs(underSplit: splitID)
        }
    }

    // MARK: - Editing Operations

    /// Splits the leaf with `targetID` into two equal tiles along `axis`.
    public func splittingLeaf(
        _ targetID: UUID,
        axis: TrackAxis,
        ratio: Double = 0.5,
        newLeafID: UUID = UUID(),
        newSplitID: UUID = UUID()
    ) -> SplitNode {
        switch self {
        case .leaf(let id):
            guard id == targetID else { return self }
            let safeRatio = ratio.isFinite ? ratio : 0.5
            let clamped = min(max(safeRatio, 0.15), 0.85)
            return .split(
                id: newSplitID,
                axis: axis,
                ratio: clamped,
                first: .leaf(id: id),
                second: .leaf(id: newLeafID)
            )
        case .split(let id, let splitAxis, let splitRatio, let first, let second):
            return .split(
                id: id,
                axis: splitAxis,
                ratio: splitRatio,
                first: first.splittingLeaf(targetID, axis: axis, ratio: ratio, newLeafID: newLeafID, newSplitID: newSplitID),
                second: second.splittingLeaf(targetID, axis: axis, ratio: ratio, newLeafID: newLeafID, newSplitID: newSplitID)
            )
        }
    }

    /// Removes the leaf with `targetID` and collapses its parent split into its sibling subtree.
    /// Returns `nil` only if `self` is the single leaf being removed.
    public func removingLeaf(_ targetID: UUID) -> SplitNode? {
        switch self {
        case .leaf(let id):
            return id == targetID ? nil : self
        case .split(let id, let axis, let ratio, let first, let second):
            let updatedFirst = first.removingLeaf(targetID)
            let updatedSecond = second.removingLeaf(targetID)
            switch (updatedFirst, updatedSecond) {
            case (nil, nil):
                return nil
            case (let surviving?, nil):
                return surviving
            case (nil, let surviving?):
                return surviving
            case (let f?, let s?):
                return .split(id: id, axis: axis, ratio: ratio, first: f, second: s)
            }
        }
    }

    /// Updates the split ratio for `splitID`, clamping to `[minRatio, 1 - minRatio]` and optionally snapping.
    public func updatingSplitRatio(
        _ splitID: UUID,
        to proposedRatio: Double,
        minRatio: Double = 0.12,
        snapStep: Double? = nil
    ) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case .split(let id, let axis, let ratio, let first, let second):
            if id == splitID {
                guard !proposedRatio.isNaN else { return self }
                let bound = minRatio.isFinite ? min(max(minRatio, 0.05), 0.45) : 0.12
                var candidate = proposedRatio
                if let step = snapStep, step.isFinite, step > 0, candidate.isFinite {
                    candidate = (candidate / step).rounded() * step
                }
                let clamped = min(max(candidate, bound), 1.0 - bound)
                return .split(id: id, axis: axis, ratio: clamped, first: first, second: second)
            }
            return .split(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.updatingSplitRatio(splitID, to: proposedRatio, minRatio: minRatio, snapStep: snapStep),
                second: second.updatingSplitRatio(splitID, to: proposedRatio, minRatio: minRatio, snapStep: snapStep)
            )
        }
    }

    /// Rebalances split ratios proportionally to track counts along each split's axis.
    public func equalized() -> SplitNode {
        switch self {
        case .leaf:
            return self
        case .split(let id, let axis, _, let first, let second):
            let eqFirst = first.equalized()
            let eqSecond = second.equalized()
            let firstWeight = Double(eqFirst.trackWeight(along: axis))
            let secondWeight = Double(eqSecond.trackWeight(along: axis))
            let ratio = firstWeight / max(1.0, firstWeight + secondWeight)
            return .split(id: id, axis: axis, ratio: ratio, first: eqFirst, second: eqSecond)
        }
    }

    private func trackWeight(along axis: TrackAxis) -> Int {
        switch self {
        case .leaf:
            return 1
        case .split(_, let splitAxis, _, let first, let second):
            if splitAxis == axis {
                return first.trackWeight(along: axis) + second.trackWeight(along: axis)
            } else {
                return max(first.trackWeight(along: axis), second.trackWeight(along: axis))
            }
        }
    }

    // MARK: - Built-in Mosaic Templates

    /// 62% left main window + 38% right column split into 2 stacked tiles.
    public static func focusAndStack() -> SplitNode {
        .split(
            id: UUID(),
            axis: .column,
            ratio: 0.62,
            first: .leaf(id: UUID()),
            second: .split(
                id: UUID(),
                axis: .row,
                ratio: 0.5,
                first: .leaf(id: UUID()),
                second: .leaf(id: UUID())
            )
        )
    }

    /// 25% left (2 stacked) | 50% center full-height hero | 25% right (2 stacked).
    public static func ultrawideBento() -> SplitNode {
        .split(
            id: UUID(),
            axis: .column,
            ratio: 0.25,
            first: .split(
                id: UUID(),
                axis: .row,
                ratio: 0.5,
                first: .leaf(id: UUID()),
                second: .leaf(id: UUID())
            ),
            second: .split(
                id: UUID(),
                axis: .column,
                ratio: 2.0 / 3.0, // 50% of total screen vs 25% of total screen
                first: .leaf(id: UUID()),
                second: .split(
                    id: UUID(),
                    axis: .row,
                    ratio: 0.5,
                    first: .leaf(id: UUID()),
                    second: .leaf(id: UUID())
                )
            )
        )
    }

    /// 62% top main tile + 38% bottom row split into 3 equal tiles.
    public static func dashboardOnePlusThree() -> SplitNode {
        .split(
            id: UUID(),
            axis: .row,
            ratio: 0.62,
            first: .leaf(id: UUID()),
            second: .split(
                id: UUID(),
                axis: .column,
                ratio: 1.0 / 3.0,
                first: .leaf(id: UUID()),
                second: .split(
                    id: UUID(),
                    axis: .column,
                    ratio: 0.5,
                    first: .leaf(id: UUID()),
                    second: .leaf(id: UUID())
                )
            )
        )
    }

    /// Converts a regular `rows × columns` grid with explicit divider fractions into an equivalent `SplitNode` tree.
    public static func fromRegularGrid(columnDividers: [Double], rowDividers: [Double]) -> SplitNode {
        let colEdges = [0.0] + columnDividers + [1.0]
        let rowEdges = [0.0] + rowDividers + [1.0]
        return buildColumns(colEdges: colEdges, rowEdges: rowEdges)
    }

    private static func buildColumns(colEdges: [Double], rowEdges: [Double]) -> SplitNode {
        guard colEdges.count > 2 else {
            return buildRows(rowEdges: rowEdges)
        }
        let total = colEdges.last! - colEdges.first!
        let firstSpan = colEdges[1] - colEdges[0]
        let ratio = total > 0 ? firstSpan / total : 0.5
        return .split(
            id: UUID(),
            axis: .column,
            ratio: ratio,
            first: buildRows(rowEdges: rowEdges),
            second: buildColumns(colEdges: Array(colEdges.dropFirst()), rowEdges: rowEdges)
        )
    }

    private static func buildRows(rowEdges: [Double]) -> SplitNode {
        guard rowEdges.count > 2 else {
            return .leaf(id: UUID())
        }
        let total = rowEdges.last! - rowEdges.first!
        let firstSpan = rowEdges[1] - rowEdges[0]
        let ratio = total > 0 ? firstSpan / total : 0.5
        return .split(
            id: UUID(),
            axis: .row,
            ratio: ratio,
            first: .leaf(id: UUID()),
            second: buildRows(rowEdges: Array(rowEdges.dropFirst()))
        )
    }
}
