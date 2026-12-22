import CoreGraphics
import Foundation

/// Result of translating a snapped window's edge resize into updated grid dividers.
public struct LinkedResizeResult: Equatable, Sendable {
    public let updatedLayout: GridLayout
    public let movedColumnDivider: Int?
    public let movedRowDivider: Int?
    /// Split node IDs moved when resizing inside a Dynamic Mosaic layout.
    public let movedSplitIDs: Set<UUID>

    public init(
        updatedLayout: GridLayout,
        movedColumnDivider: Int?,
        movedRowDivider: Int?,
        movedSplitIDs: Set<UUID> = []
    ) {
        self.updatedLayout = updatedLayout
        self.movedColumnDivider = movedColumnDivider
        self.movedRowDivider = movedRowDivider
        self.movedSplitIDs = movedSplitIDs
    }

    public var didMoveDivider: Bool {
        movedColumnDivider != nil || movedRowDivider != nil || !movedSplitIDs.isEmpty
    }
}

/// Computes updated grid divider positions when a snapped window is resized along an interior edge
/// (supports both regular row × column grids and dynamic mosaic split trees).
public enum LinkedResizeCalculator {
    /// Regular-grid convenience overload kept for direct `CellSpan` callers.
    public static func applyWindowResize(
        initialFrame: CGRect,
        liveFrame: CGRect,
        windowSpan: CellSpan,
        in layout: GridLayout,
        containerRect: CGRect,
        edgeTolerance: CGFloat = 2.0
    ) -> LinkedResizeResult? {
        applyTargetResize(
            initialFrame: initialFrame,
            liveFrame: liveFrame,
            target: .regular(windowSpan),
            in: layout,
            containerRect: containerRect,
            edgeTolerance: edgeTolerance
        )
    }

    /// Mode-agnostic linked resize calculation for either a regular `CellSpan` or dynamic mosaic tile target.
    public static func applyTargetResize(
        initialFrame: CGRect,
        liveFrame: CGRect,
        target: SnapTarget,
        in layout: GridLayout,
        containerRect: CGRect,
        edgeTolerance: CGFloat = 2.0
    ) -> LinkedResizeResult? {
        if layout.isMosaic {
            return applyMosaicResize(
                initialFrame: initialFrame,
                liveFrame: liveFrame,
                in: layout,
                containerRect: containerRect,
                edgeTolerance: edgeTolerance
            )
        }

        guard case .regular(let windowSpan) = layout.clamped(target) else {
            return nil
        }

        let initial = initialFrame.standardized
        let live = liveFrame.standardized
        let clamped = layout.clamped(windowSpan)
        let halfGap = CGFloat(layout.cellGap) / 2.0

        var updated = layout
        var movedColDivider: Int?
        var movedRowDivider: Int?

        let minXDelta = abs(live.minX - initial.minX)
        let maxXDelta = abs(live.maxX - initial.maxX)
        let minYDelta = abs(live.minY - initial.minY)
        let maxYDelta = abs(live.maxY - initial.maxY)

        if maxXDelta > edgeTolerance && minXDelta <= edgeTolerance && clamped.colEnd < layout.columnCount - 1 {
            let dividerIndex = clamped.colEnd
            let dividerCoord = live.maxX + halfGap
            let fraction = FrameCalculator.normalizedFraction(
                for: dividerCoord,
                axis: .column,
                in: layout,
                containerRect: containerRect
            )
            if updated.moveDivider(axis: .column, at: dividerIndex, to: fraction) != nil {
                movedColDivider = dividerIndex
            }
        } else if minXDelta > edgeTolerance && maxXDelta <= edgeTolerance && clamped.colStart > 0 {
            let dividerIndex = clamped.colStart - 1
            let dividerCoord = live.minX - halfGap
            let fraction = FrameCalculator.normalizedFraction(
                for: dividerCoord,
                axis: .column,
                in: layout,
                containerRect: containerRect
            )
            if updated.moveDivider(axis: .column, at: dividerIndex, to: fraction) != nil {
                movedColDivider = dividerIndex
            }
        }

        if maxYDelta > edgeTolerance && minYDelta <= edgeTolerance && clamped.rowEnd < layout.rowCount - 1 {
            let dividerIndex = clamped.rowEnd
            let dividerCoord = live.maxY + halfGap
            let fraction = FrameCalculator.normalizedFraction(
                for: dividerCoord,
                axis: .row,
                in: layout,
                containerRect: containerRect
            )
            if updated.moveDivider(axis: .row, at: dividerIndex, to: fraction) != nil {
                movedRowDivider = dividerIndex
            }
        } else if minYDelta > edgeTolerance && maxYDelta <= edgeTolerance && clamped.rowStart > 0 {
            let dividerIndex = clamped.rowStart - 1
            let dividerCoord = live.minY - halfGap
            let fraction = FrameCalculator.normalizedFraction(
                for: dividerCoord,
                axis: .row,
                in: layout,
                containerRect: containerRect
            )
            if updated.moveDivider(axis: .row, at: dividerIndex, to: fraction) != nil {
                movedRowDivider = dividerIndex
            }
        }

        guard movedColDivider != nil || movedRowDivider != nil else {
            return nil
        }

        return LinkedResizeResult(
            updatedLayout: updated,
            movedColumnDivider: movedColDivider,
            movedRowDivider: movedRowDivider
        )
    }

    /// Returns `true` if `span` borders the moved regular column or row divider.
    public static func spanBordersDivider(
        _ span: CellSpan,
        columnDivider: Int?,
        rowDivider: Int?
    ) -> Bool {
        if let col = columnDivider {
            if span.colEnd == col || span.colStart == col + 1 {
                return true
            }
        }
        if let row = rowDivider {
            if span.rowEnd == row || span.rowStart == row + 1 {
                return true
            }
        }
        return false
    }

    /// Mode-agnostic check determining whether a neighbor `target` should realign after `result`.
    public static func targetAffectedByResize(
        _ target: SnapTarget,
        result: LinkedResizeResult,
        in layout: GridLayout
    ) -> Bool {
        switch target {
        case .regular(let span):
            return spanBordersDivider(
                span,
                columnDivider: result.movedColumnDivider,
                rowDivider: result.movedRowDivider
            )
        case .mosaic(let leafIDs):
            guard let root = layout.mosaicRoot else { return false }
            for splitID in result.movedSplitIDs {
                let subtreeLeaves = root.leafIDs(underSplit: splitID)
                if !leafIDs.isDisjoint(with: subtreeLeaves) {
                    return true
                }
            }
            return false
        }
    }

    // MARK: - Private Mosaic Resize Matching

    private static func applyMosaicResize(
        initialFrame: CGRect,
        liveFrame: CGRect,
        in layout: GridLayout,
        containerRect: CGRect,
        edgeTolerance: CGFloat
    ) -> LinkedResizeResult? {
        let initial = initialFrame.standardized
        let live = liveFrame.standardized
        let halfGap = CGFloat(layout.cellGap) / 2.0
        let dividers = FrameCalculator.mosaicDividers(for: layout, in: containerRect)
        let matchTolerance: CGFloat = 16.0

        var updated = layout
        var movedSplits = Set<UUID>()

        let minXDelta = abs(live.minX - initial.minX)
        let maxXDelta = abs(live.maxX - initial.maxX)
        let minYDelta = abs(live.minY - initial.minY)
        let maxYDelta = abs(live.maxY - initial.maxY)

        // Vertical divider matching (left or right edge moved)
        if maxXDelta > edgeTolerance && minXDelta <= edgeTolerance {
            let expectedDividerX = initial.maxX + halfGap
            if let match = closestMatchingDivider(
                axis: .column,
                expectedPosition: expectedDividerX,
                perpendicularRange: initial.minY...initial.maxY,
                in: dividers,
                tolerance: matchTolerance
            ) {
                let newRatio = FrameCalculator.normalizedMosaicRatio(
                    for: live.maxX + halfGap,
                    divider: match
                )
                if updated.moveMosaicDivider(match.id, to: newRatio) {
                    movedSplits.insert(match.id)
                }
            }
        } else if minXDelta > edgeTolerance && maxXDelta <= edgeTolerance {
            let expectedDividerX = initial.minX - halfGap
            if let match = closestMatchingDivider(
                axis: .column,
                expectedPosition: expectedDividerX,
                perpendicularRange: initial.minY...initial.maxY,
                in: dividers,
                tolerance: matchTolerance
            ) {
                let newRatio = FrameCalculator.normalizedMosaicRatio(
                    for: live.minX - halfGap,
                    divider: match
                )
                if updated.moveMosaicDivider(match.id, to: newRatio) {
                    movedSplits.insert(match.id)
                }
            }
        }

        // Horizontal divider matching (top or bottom edge moved)
        if maxYDelta > edgeTolerance && minYDelta <= edgeTolerance {
            let expectedDividerY = initial.maxY + halfGap
            if let match = closestMatchingDivider(
                axis: .row,
                expectedPosition: expectedDividerY,
                perpendicularRange: initial.minX...initial.maxX,
                in: dividers,
                tolerance: matchTolerance
            ) {
                let newRatio = FrameCalculator.normalizedMosaicRatio(
                    for: live.maxY + halfGap,
                    divider: match
                )
                if updated.moveMosaicDivider(match.id, to: newRatio) {
                    movedSplits.insert(match.id)
                }
            }
        } else if minYDelta > edgeTolerance && maxYDelta <= edgeTolerance {
            let expectedDividerY = initial.minY - halfGap
            if let match = closestMatchingDivider(
                axis: .row,
                expectedPosition: expectedDividerY,
                perpendicularRange: initial.minX...initial.maxX,
                in: dividers,
                tolerance: matchTolerance
            ) {
                let newRatio = FrameCalculator.normalizedMosaicRatio(
                    for: live.minY - halfGap,
                    divider: match
                )
                if updated.moveMosaicDivider(match.id, to: newRatio) {
                    movedSplits.insert(match.id)
                }
            }
        }

        guard !movedSplits.isEmpty else { return nil }
        return LinkedResizeResult(
            updatedLayout: updated,
            movedColumnDivider: nil,
            movedRowDivider: nil,
            movedSplitIDs: movedSplits
        )
    }

    private static func closestMatchingDivider(
        axis: TrackAxis,
        expectedPosition: CGFloat,
        perpendicularRange: ClosedRange<CGFloat>,
        in dividers: [ResolvedMosaicDivider],
        tolerance: CGFloat
    ) -> ResolvedMosaicDivider? {
        let candidates = dividers.filter { divider in
            guard divider.axis == axis else { return false }
            guard abs(divider.position - expectedPosition) <= tolerance else { return false }
            let dividerRange: ClosedRange<CGFloat> = axis == .column
                ? (divider.bounds.minY...divider.bounds.maxY)
                : (divider.bounds.minX...divider.bounds.maxX)
            return dividerRange.overlaps(perpendicularRange)
        }
        return candidates.min { abs($0.position - expectedPosition) < abs($1.position - expectedPosition) }
    }
}
