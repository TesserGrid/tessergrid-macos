import CoreGraphics
import Foundation

/// Resolves a cursor position into the target `CellSpan` or `SnapTarget`
/// (single tile or divider-adjacent multi-tile span) for both regular and dynamic mosaic grids.
public enum ZoneHitTester {
    /// Hit-tests `point` against a regular `layout` inside `containerRect` (top-left coordinates).
    public static func hitTest(
        point: CGPoint,
        in layout: GridLayout,
        containerRect: CGRect,
        dividerSpanThreshold: CGFloat = 24,
        clampToBounds: Bool = false
    ) -> CellSpan? {
        let rect = containerRect.standardized
        guard point.x.isFinite, point.y.isFinite,
              !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.width > 0, rect.height > 0 else {
            return nil
        }

        let targetPoint: CGPoint
        if rect.contains(point) {
            targetPoint = point
        } else if clampToBounds {
            targetPoint = CGPoint(
                x: min(max(point.x, rect.minX), rect.maxX),
                y: min(max(point.y, rect.minY), rect.maxY)
            )
        } else {
            return nil
        }

        let margin = CGFloat(layout.outerMargin)
        let safeThreshold: CGFloat = dividerSpanThreshold.isFinite ? max(0, dividerSpanThreshold) : 0
        let colDividers = FrameCalculator.dividerPositions(axis: .column, in: layout, containerRect: rect)
        let rowDividers = FrameCalculator.dividerPositions(axis: .row, in: layout, containerRect: rect)

        let (colStart, colEnd) = resolveAxisRange(
            coordinate: targetPoint.x,
            minEdge: rect.minX + margin,
            maxEdge: rect.maxX - margin,
            dividers: colDividers,
            threshold: safeThreshold
        )

        let (rowStart, rowEnd) = resolveAxisRange(
            coordinate: targetPoint.y,
            minEdge: rect.minY + margin,
            maxEdge: rect.maxY - margin,
            dividers: rowDividers,
            threshold: safeThreshold
        )

        return CellSpan(
            rowStart: rowStart,
            rowEnd: rowEnd,
            colStart: colStart,
            colEnd: colEnd
        )
    }

    /// Mode-agnostic hit-testing returning a `SnapTarget` for either regular or dynamic mosaic layouts.
    public static func hitTestTarget(
        point: CGPoint,
        in layout: GridLayout,
        containerRect: CGRect,
        dividerSpanThreshold: CGFloat = 24,
        clampToBounds: Bool = false
    ) -> SnapTarget? {
        if !layout.isMosaic {
            guard let span = hitTest(
                point: point,
                in: layout,
                containerRect: containerRect,
                dividerSpanThreshold: dividerSpanThreshold,
                clampToBounds: clampToBounds
            ) else {
                return nil
            }
            return .regular(span)
        }

        let rect = containerRect.standardized
        guard point.x.isFinite, point.y.isFinite,
              !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.width > 0, rect.height > 0 else {
            return nil
        }

        let targetPoint: CGPoint
        if rect.contains(point) {
            targetPoint = point
        } else if clampToBounds {
            targetPoint = CGPoint(
                x: min(max(point.x, rect.minX), rect.maxX),
                y: min(max(point.y, rect.minY), rect.maxY)
            )
        } else {
            return nil
        }

        let (tiles, dividers) = FrameCalculator.mosaicGeometry(for: layout, in: rect)
        guard !tiles.isEmpty else { return nil }

        // Check divider proximity for multi-tile auto-spanning in mosaic mode
        let safeThreshold: CGFloat = dividerSpanThreshold.isFinite ? max(0, dividerSpanThreshold) : 0
        if safeThreshold > 0 {
            let gapHalf = CGFloat(layout.cellGap) / 2.0
            var spannedIDs = Set<UUID>()

            for divider in dividers {
                switch divider.axis {
                case .column:
                    guard targetPoint.y >= divider.bounds.minY - safeThreshold,
                          targetPoint.y <= divider.bounds.maxY + safeThreshold else {
                        continue
                    }
                    let leftWidth = max(0, divider.position - divider.bounds.minX)
                    let rightWidth = max(0, divider.bounds.maxX - divider.position)
                    let effectiveThreshold = min(safeThreshold, min(leftWidth, rightWidth) * 0.35)
                    if abs(targetPoint.x - divider.position) <= effectiveThreshold {
                        let sampleOffset = max(gapHalf + 6, effectiveThreshold + 4)
                        let leftPt = CGPoint(x: divider.position - sampleOffset, y: targetPoint.y)
                        let rightPt = CGPoint(x: divider.position + sampleOffset, y: targetPoint.y)
                        if let leftID = nearestTile(to: leftPt, in: tiles)?.leafID {
                            spannedIDs.insert(leftID)
                        }
                        if let rightID = nearestTile(to: rightPt, in: tiles)?.leafID {
                            spannedIDs.insert(rightID)
                        }
                    }

                case .row:
                    guard targetPoint.x >= divider.bounds.minX - safeThreshold,
                          targetPoint.x <= divider.bounds.maxX + safeThreshold else {
                        continue
                    }
                    let topHeight = max(0, divider.position - divider.bounds.minY)
                    let bottomHeight = max(0, divider.bounds.maxY - divider.position)
                    let effectiveThreshold = min(safeThreshold, min(topHeight, bottomHeight) * 0.35)
                    if abs(targetPoint.y - divider.position) <= effectiveThreshold {
                        let sampleOffset = max(gapHalf + 6, effectiveThreshold + 4)
                        let topPt = CGPoint(x: targetPoint.x, y: divider.position - sampleOffset)
                        let bottomPt = CGPoint(x: targetPoint.x, y: divider.position + sampleOffset)
                        if let topID = nearestTile(to: topPt, in: tiles)?.leafID {
                            spannedIDs.insert(topID)
                        }
                        if let bottomID = nearestTile(to: bottomPt, in: tiles)?.leafID {
                            spannedIDs.insert(bottomID)
                        }
                    }
                }
            }

            if spannedIDs.count >= 2 {
                // Ensure the bounding rectangle includes any intermediate tile covered cleanly
                let matchedRects = tiles.filter { tile in
                    guard let id = tile.leafID else { return false }
                    return spannedIDs.contains(id)
                }
                if let first = matchedRects.first {
                    let bounding = matchedRects.dropFirst().reduce(first.rect) { $0.union($1.rect) }
                    for tile in tiles {
                        if let id = tile.leafID, bounding.contains(CGPoint(x: tile.rect.midX, y: tile.rect.midY)) {
                            spannedIDs.insert(id)
                        }
                    }
                }
                return .mosaic(spannedIDs)
            }
        }

        if let direct = tiles.first(where: { $0.rect.contains(targetPoint) }),
           let leafID = direct.leafID {
            return .mosaic([leafID])
        }

        if let nearest = nearestTile(to: targetPoint, in: tiles),
           let leafID = nearest.leafID {
            return .mosaic([leafID])
        }
        return nil
    }

    private static func nearestTile(to point: CGPoint, in tiles: [ResolvedTile]) -> ResolvedTile? {
        if let containing = tiles.first(where: { $0.rect.contains(point) }) {
            return containing
        }
        return tiles.min { lhs, rhs in
            let d1 = distanceSquared(from: point, to: lhs.rect)
            let d2 = distanceSquared(from: point, to: rhs.rect)
            return d1 < d2
        }
    }

    private static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }

    private static func resolveAxisRange(
        coordinate: CGFloat,
        minEdge: CGFloat,
        maxEdge: CGFloat,
        dividers: [CGFloat],
        threshold: CGFloat
    ) -> (Int, Int) {
        guard !dividers.isEmpty else { return (0, 0) }

        if threshold > 0 {
            let edges = [minEdge] + dividers + [maxEdge]
            var bestDividerIndex: Int?
            var bestDistance = CGFloat.infinity

            for i in 0..<dividers.count {
                let leftTrack = max(0, edges[i + 1] - edges[i])
                let rightTrack = max(0, edges[i + 2] - edges[i + 1])
                let effectiveThreshold = min(threshold, min(leftTrack, rightTrack) * 0.35)
                let distance = abs(coordinate - dividers[i])
                if distance <= effectiveThreshold && distance < bestDistance {
                    bestDistance = distance
                    bestDividerIndex = i
                }
            }

            if let dividerIndex = bestDividerIndex {
                return (dividerIndex, dividerIndex + 1)
            }
        }

        for (index, divider) in dividers.enumerated() where coordinate < divider {
            return (index, index)
        }
        return (dividers.count, dividers.count)
    }
}
