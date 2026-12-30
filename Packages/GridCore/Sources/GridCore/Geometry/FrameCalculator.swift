import CoreGraphics
import Foundation

/// Computes concrete pixel/point frames for grid cells, mosaic tiles, spans, and dividers
/// in a top-left coordinate space (such as AX coordinates or local SwiftUI overlay coordinates).
public enum FrameCalculator {
    // MARK: - Regular Grid Dividers & Cells

    /// Returns the center coordinate along `axis` for every interior divider of a regular `layout`.
    public static func dividerPositions(
        axis: TrackAxis,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> [CGFloat] {
        let rect = containerRect.standardized
        let margin = CGFloat(layout.outerMargin)
        switch axis {
        case .column:
            let usableWidth = max(0, rect.width - 2 * margin)
            let start = rect.minX + margin
            return layout.columnDividers.map { fraction in
                (start + CGFloat(fraction) * usableWidth).rounded()
            }
        case .row:
            let usableHeight = max(0, rect.height - 2 * margin)
            let start = rect.minY + margin
            return layout.rowDividers.map { fraction in
                (start + CGFloat(fraction) * usableHeight).rounded()
            }
        }
    }

    /// Returns the coordinate of a single divider if `index` is valid.
    public static func dividerPosition(
        axis: TrackAxis,
        index: Int,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> CGFloat? {
        let positions = dividerPositions(axis: axis, in: layout, containerRect: containerRect)
        guard positions.indices.contains(index) else { return nil }
        return positions[index]
    }

    /// Computes the target frame for a single cell or multi-cell `CellSpan` on a regular grid.
    public static func rect(
        for span: CellSpan,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> CGRect {
        let rect = containerRect.standardized
        let clamped = layout.clamped(span)
        let margin = CGFloat(layout.outerMargin)
        let halfGap = CGFloat(layout.cellGap) / 2.0

        let colDividers = dividerPositions(axis: .column, in: layout, containerRect: rect)
        let rowDividers = dividerPositions(axis: .row, in: layout, containerRect: rect)

        let minX: CGFloat = clamped.colStart == 0
            ? (rect.minX + margin).rounded()
            : (colDividers[clamped.colStart - 1] + halfGap).rounded()

        let maxX: CGFloat = clamped.colEnd == layout.columnCount - 1
            ? (rect.maxX - margin).rounded()
            : (colDividers[clamped.colEnd] - halfGap).rounded()

        let minY: CGFloat = clamped.rowStart == 0
            ? (rect.minY + margin).rounded()
            : (rowDividers[clamped.rowStart - 1] + halfGap).rounded()

        let maxY: CGFloat = clamped.rowEnd == layout.rowCount - 1
            ? (rect.maxY - margin).rounded()
            : (rowDividers[clamped.rowEnd] - halfGap).rounded()

        return CGRect(
            x: minX,
            y: minY,
            width: max(1, maxX - minX),
            height: max(1, maxY - minY)
        )
    }

    /// Returns all single-cell rectangles of a regular grid in row-major order (`result[row][column]`).
    public static func cellRects(
        for layout: GridLayout,
        in containerRect: CGRect
    ) -> [[CGRect]] {
        (0..<layout.rowCount).map { row in
            (0..<layout.columnCount).map { col in
                rect(for: CellSpan(row: row, column: col), in: layout, containerRect: containerRect)
            }
        }
    }

    /// Converts a container coordinate along `axis` back into a normalized divider fraction in `[0, 1]`.
    public static func normalizedFraction(
        for coordinate: CGFloat,
        axis: TrackAxis,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> Double {
        let rect = containerRect.standardized
        let margin = CGFloat(layout.outerMargin)
        switch axis {
        case .column:
            let usable = rect.width - 2 * margin
            guard usable > 0 else { return 0.5 }
            return Double((coordinate - (rect.minX + margin)) / usable)
        case .row:
            let usable = rect.height - 2 * margin
            guard usable > 0 else { return 0.5 }
            return Double((coordinate - (rect.minY + margin)) / usable)
        }
    }

    // MARK: - Unified Tiles & Dynamic Mosaic Geometry

    /// Resolves both tiles and interior split dividers for a Dynamic Mosaic layout in a single tree pass.
    /// For regular layouts, returns the resolved cells with an empty dividers array.
    public static func mosaicGeometry(
        for layout: GridLayout,
        in containerRect: CGRect
    ) -> (tiles: [ResolvedTile], dividers: [ResolvedMosaicDivider]) {
        let rect = containerRect.standardized
        if let root = layout.mosaicRoot {
            let margin = CGFloat(layout.outerMargin)
            let usable = CGRect(
                x: (rect.minX + margin).rounded(),
                y: (rect.minY + margin).rounded(),
                width: max(1, (rect.width - 2 * margin).rounded()),
                height: max(1, (rect.height - 2 * margin).rounded())
            )
            var leaves: [(UUID, CGRect)] = []
            var dividers: [ResolvedMosaicDivider] = []
            resolveMosaic(
                node: root,
                bounds: usable,
                gap: CGFloat(layout.cellGap),
                leaves: &leaves,
                dividers: &dividers
            )
            let tiles = leaves.enumerated().map { idx, item in
                ResolvedTile(
                    id: item.0.uuidString,
                    displayIndex: idx + 1,
                    rect: item.1,
                    cellSpan: nil,
                    leafID: item.0
                )
            }
            return (tiles, dividers)
        }

        let matrix = cellRects(for: layout, in: rect)
        var result: [ResolvedTile] = []
        result.reserveCapacity(layout.rowCount * layout.columnCount)
        var counter = 1
        for r in 0..<layout.rowCount {
            for c in 0..<layout.columnCount {
                result.append(
                    ResolvedTile(
                        id: "r\(r)c\(c)",
                        displayIndex: counter,
                        rect: matrix[r][c],
                        cellSpan: CellSpan(row: r, column: c),
                        leafID: nil
                    )
                )
                counter += 1
            }
        }
        return (result, [])
    }

    /// Resolves every tile in `layout` (both regular row × column grids and dynamic mosaic trees).
    public static func tiles(
        for layout: GridLayout,
        in containerRect: CGRect
    ) -> [ResolvedTile] {
        mosaicGeometry(for: layout, in: containerRect).tiles
    }

    /// Resolves every interior split divider bar for a Dynamic Mosaic layout (empty for regular grids).
    public static func mosaicDividers(
        for layout: GridLayout,
        in containerRect: CGRect
    ) -> [ResolvedMosaicDivider] {
        guard layout.mosaicRoot != nil else { return [] }
        return mosaicGeometry(for: layout, in: containerRect).dividers
    }

    /// Converts a drag coordinate into a normalized split ratio within `divider.bounds`.
    public static func normalizedMosaicRatio(
        for coordinate: CGFloat,
        divider: ResolvedMosaicDivider
    ) -> Double {
        switch divider.axis {
        case .column:
            guard divider.bounds.width > 0 else { return 0.5 }
            return Double((coordinate - divider.bounds.minX) / divider.bounds.width)
        case .row:
            guard divider.bounds.height > 0 else { return 0.5 }
            return Double((coordinate - divider.bounds.minY) / divider.bounds.height)
        }
    }

    /// Computes the target frame for any `SnapTarget` (regular single/multi-cell or mosaic single/multi-tile).
    public static func rect(
        for target: SnapTarget,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> CGRect {
        let clamped = layout.clamped(target)
        switch clamped {
        case .regular(let span):
            return rect(for: span, in: layout, containerRect: containerRect)
        case .mosaic(let ids):
            let resolved = tiles(for: layout, in: containerRect)
            let matched = resolved.filter { tile in
                guard let leafID = tile.leafID else { return false }
                return ids.contains(leafID)
            }
            guard let first = matched.first else {
                return resolved.first?.rect ?? containerRect.standardized
            }
            return matched.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        }
    }

    /// Combines two targets (e.g., anchor + current during Option sweep spanning).
    public static func unionTarget(
        from first: SnapTarget,
        to second: SnapTarget,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> SnapTarget {
        if !layout.isMosaic,
           case .regular(let a) = first,
           case .regular(let b) = second {
            return .regular(CellSpan(union: a, b))
        }

        let r1 = rect(for: first, in: layout, containerRect: containerRect)
        let r2 = rect(for: second, in: layout, containerRect: containerRect)
        let bounding = r1.union(r2)
        let allTiles = tiles(for: layout, in: containerRect)
        let coveredIDs = Set(
            allTiles.compactMap { tile -> UUID? in
                guard let leafID = tile.leafID else { return nil }
                let center = CGPoint(x: tile.rect.midX, y: tile.rect.midY)
                return bounding.contains(center) ? leafID : nil
            }
        )
        if !coveredIDs.isEmpty {
            return .mosaic(coveredIDs)
        }
        return layout.clamped(second)
    }

    // MARK: - Nearest Span / Target & Spatial Navigation

    /// Estimates the regular `CellSpan` currently occupied by `windowRect`.
    public static func nearestSpan(
        for windowRect: CGRect,
        in layout: GridLayout,
        containerRect: CGRect,
        coverageThreshold: CGFloat = 0.35
    ) -> CellSpan {
        let cells = cellRects(for: layout, in: containerRect)
        let window = windowRect.standardized

        var matchedRows: [Int] = []
        var matchedCols: [Int] = []

        for r in 0..<layout.rowCount {
            for c in 0..<layout.columnCount {
                let cell = cells[r][c]
                let cellArea = cell.width * cell.height
                guard cellArea > 0 else { continue }
                let intersection = cell.intersection(window)
                if !intersection.isNull {
                    let coverage = (intersection.width * intersection.height) / cellArea
                    if coverage >= coverageThreshold {
                        matchedRows.append(r)
                        matchedCols.append(c)
                    }
                }
            }
        }

        if let minR = matchedRows.min(),
           let maxR = matchedRows.max(),
           let minC = matchedCols.min(),
           let maxC = matchedCols.max() {
            return CellSpan(rowStart: minR, rowEnd: maxR, colStart: minC, colEnd: maxC)
        }

        let center = CGPoint(x: window.midX, y: window.midY)
        return ZoneHitTester.hitTest(
            point: center,
            in: layout,
            containerRect: containerRect,
            dividerSpanThreshold: 0,
            clampToBounds: true
        ) ?? CellSpan(row: 0, column: 0)
    }

    /// Estimates the `SnapTarget` currently occupied by `windowRect` in either a regular or mosaic layout.
    public static func nearestTarget(
        for windowRect: CGRect,
        in layout: GridLayout,
        containerRect: CGRect,
        coverageThreshold: CGFloat = 0.35
    ) -> SnapTarget {
        if !layout.isMosaic {
            return .regular(
                nearestSpan(
                    for: windowRect,
                    in: layout,
                    containerRect: containerRect,
                    coverageThreshold: coverageThreshold
                )
            )
        }

        let allTiles = tiles(for: layout, in: containerRect)
        let window = windowRect.standardized
        var matched = Set<UUID>()

        for tile in allTiles {
            guard let leafID = tile.leafID else { continue }
            let area = tile.rect.width * tile.rect.height
            guard area > 0 else { continue }
            let intersection = tile.rect.intersection(window)
            if !intersection.isNull && (intersection.width * intersection.height) / area >= coverageThreshold {
                matched.insert(leafID)
            }
        }

        if !matched.isEmpty {
            return .mosaic(matched)
        }

        let center = CGPoint(x: window.midX, y: window.midY)
        return ZoneHitTester.hitTestTarget(
            point: center,
            in: layout,
            containerRect: containerRect,
            dividerSpanThreshold: 0,
            clampToBounds: true
        ) ?? layout.fullGridTarget
    }

    /// Moves `target` by one step in `direction` (supports both regular and dynamic mosaic grids).
    public static func movedTarget(
        _ target: SnapTarget,
        direction: GridDirection,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> SnapTarget {
        let clamped = layout.clamped(target)
        if case .regular(let span) = clamped {
            return .regular(span.moved(direction, in: layout))
        }

        let currentRect = rect(for: clamped, in: layout, containerRect: containerRect)
        let allTiles = tiles(for: layout, in: containerRect)
        if let neighbor = bestDirectionalTile(from: currentRect, direction: direction, among: allTiles, excluding: clamped),
           let leafID = neighbor.leafID {
            return .mosaic([leafID])
        }
        return clamped
    }

    /// Expands `target` by adding an adjacent neighbor in `direction`.
    public static func expandedTarget(
        _ target: SnapTarget,
        direction: GridDirection,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> SnapTarget {
        let clamped = layout.clamped(target)
        if case .regular(let span) = clamped {
            return .regular(span.expanded(direction, in: layout))
        }

        let currentRect = rect(for: clamped, in: layout, containerRect: containerRect)
        let allTiles = tiles(for: layout, in: containerRect)
        guard let neighbor = bestDirectionalTile(from: currentRect, direction: direction, among: allTiles, excluding: clamped),
              let leafID = neighbor.leafID else {
            return clamped
        }
        return unionTarget(from: clamped, to: .mosaic([leafID]), in: layout, containerRect: containerRect)
    }

    /// Shrinks `target` if it spans multiple cells/tiles.
    public static func shrunkTarget(
        _ target: SnapTarget,
        direction: GridDirection,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> SnapTarget {
        let clamped = layout.clamped(target)
        if case .regular(let span) = clamped {
            return .regular(span.shrunk(direction))
        }

        guard case .mosaic(let ids) = clamped, ids.count > 1 else {
            return clamped
        }

        let allTiles = tiles(for: layout, in: containerRect).filter { tile in
            guard let id = tile.leafID else { return false }
            return ids.contains(id)
        }
        guard allTiles.count > 1 else { return clamped }

        let tolerance: CGFloat = 4.0
        let remaining: [ResolvedTile]
        switch direction {
        case .left:
            let maxEdge = allTiles.map(\.rect.maxX).max() ?? 0
            remaining = allTiles.filter { abs($0.rect.maxX - maxEdge) > tolerance }
        case .right:
            let minEdge = allTiles.map(\.rect.minX).min() ?? 0
            remaining = allTiles.filter { abs($0.rect.minX - minEdge) > tolerance }
        case .up:
            let maxEdge = allTiles.map(\.rect.maxY).max() ?? 0
            remaining = allTiles.filter { abs($0.rect.maxY - maxEdge) > tolerance }
        case .down:
            let minEdge = allTiles.map(\.rect.minY).min() ?? 0
            remaining = allTiles.filter { abs($0.rect.minY - minEdge) > tolerance }
        }

        let nextIDs = Set(remaining.compactMap(\.leafID))
        return nextIDs.isEmpty ? clamped : .mosaic(nextIDs)
    }

    // MARK: - Quick Snap Targets (Halves, Quarters, Direct Tile Index, Center)

    private static let quickSnapKeys: [String] = [
        "1", "2", "3", "4", "5", "6", "7", "8", "9", "0",
        "A", "B", "C", "D", "E", "F", "G", "H", "I", "J",
        "K", "L", "M", "N", "O", "P", "Q", "R", "S", "T",
        "U", "V", "W", "X", "Y", "Z"
    ]

    /// Returns the single-key jump label (`1`–`9`, `0`, `A`–`Z`) for a 1-based tile index (`1...36`),
    /// or `nil` beyond 36 tiles.
    public static func quickSnapKeyLabel(forOneBasedIndex oneBasedIndex: Int) -> String? {
        guard oneBasedIndex >= 1, oneBasedIndex <= quickSnapKeys.count else { return nil }
        return quickSnapKeys[oneBasedIndex - 1]
    }

    /// Resolves a typed Quick Snap key (`1`–`9`, `0`, `A`–`Z`, case-insensitive) to a 1-based tile index (`1...36`).
    public static func oneBasedTileIndex(forQuickSnapKey key: String) -> Int? {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let idx = quickSnapKeys.firstIndex(of: normalized) else { return nil }
        return idx + 1
    }

    /// Returns the `SnapTarget` for the 1-based tile number shown in the overlay (`1...tileCount`),
    /// or `nil` if `oneBasedIndex` is out of range.
    public static func tileTarget(
        atOneBasedIndex oneBasedIndex: Int,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> SnapTarget? {
        guard oneBasedIndex >= 1 else { return nil }
        let resolved = tiles(for: layout, in: containerRect)
        guard oneBasedIndex <= resolved.count else { return nil }
        let tile = resolved[oneBasedIndex - 1]
        if let leafID = tile.leafID {
            return .mosaic([leafID])
        }
        if let span = tile.cellSpan {
            return .regular(span)
        }
        return nil
    }

    /// Computes a half-screen `SnapTarget` along `edge` (`.left`, `.right`, `.up`, `.down`) for either
    /// a regular or dynamic mosaic layout.
    public static func halfTarget(
        _ edge: GridDirection,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> SnapTarget {
        if !layout.isMosaic {
            let maxRow = max(0, layout.rowCount - 1)
            let maxCol = max(0, layout.columnCount - 1)
            let midCol = max(0, (layout.columnCount / 2) - 1)
            let midRow = max(0, (layout.rowCount / 2) - 1)
            switch edge {
            case .left:
                return .regular(CellSpan(rowStart: 0, rowEnd: maxRow, colStart: 0, colEnd: midCol))
            case .right:
                let startCol = layout.columnCount >= 2 ? min(maxCol, midCol + 1) : 0
                return .regular(CellSpan(rowStart: 0, rowEnd: maxRow, colStart: startCol, colEnd: maxCol))
            case .up:
                return .regular(CellSpan(rowStart: 0, rowEnd: midRow, colStart: 0, colEnd: maxCol))
            case .down:
                let startRow = layout.rowCount >= 2 ? min(maxRow, midRow + 1) : 0
                return .regular(CellSpan(rowStart: startRow, rowEnd: maxRow, colStart: 0, colEnd: maxCol))
            }
        }

        let rect = containerRect.standardized
        let halfRect: CGRect
        switch edge {
        case .left:
            halfRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)
        case .right:
            halfRect = CGRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)
        case .up:
            halfRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height / 2)
        case .down:
            halfRect = CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2)
        }
        return nearestTarget(for: halfRect, in: layout, containerRect: rect, coverageThreshold: 0.45)
    }

    /// Computes a quarter-screen `SnapTarget` (`horizontal`: `.left`/`.right`, `vertical`: `.up`/`.down`).
    public static func quarterTarget(
        horizontal: GridDirection,
        vertical: GridDirection,
        in layout: GridLayout,
        containerRect: CGRect
    ) -> SnapTarget {
        if !layout.isMosaic {
            let maxRow = max(0, layout.rowCount - 1)
            let maxCol = max(0, layout.columnCount - 1)
            let midCol = max(0, (layout.columnCount / 2) - 1)
            let midRow = max(0, (layout.rowCount / 2) - 1)
            let colStart = (horizontal == .right && layout.columnCount >= 2) ? min(maxCol, midCol + 1) : 0
            let colEnd = (horizontal == .right) ? maxCol : midCol
            let rowStart = (vertical == .down && layout.rowCount >= 2) ? min(maxRow, midRow + 1) : 0
            let rowEnd = (vertical == .down) ? maxRow : midRow
            return .regular(CellSpan(rowStart: rowStart, rowEnd: rowEnd, colStart: colStart, colEnd: colEnd))
        }

        let rect = containerRect.standardized
        let qX = horizontal == .right ? rect.midX : rect.minX
        let qY = vertical == .down ? rect.midY : rect.minY
        let quarterRect = CGRect(x: qX, y: qY, width: rect.width / 2, height: rect.height / 2)
        return nearestTarget(for: quarterRect, in: layout, containerRect: rect, coverageThreshold: 0.45)
    }

    /// Computes a centered frame for `windowSize` inside `containerRect` respecting `outerMargin`,
    /// shrinking only if the window exceeds the usable area.
    public static func centeredRect(
        for windowSize: CGSize,
        in containerRect: CGRect,
        outerMargin: Double = 0
    ) -> CGRect {
        let rect = containerRect.standardized
        let safeMargin = outerMargin.isFinite ? CGFloat(max(0, outerMargin)) : 0
        let usableWidth = max(1, rect.width - 2 * safeMargin)
        let usableHeight = max(1, rect.height - 2 * safeMargin)
        let width = windowSize.width.isFinite && windowSize.width > 0
            ? min(windowSize.width, usableWidth)
            : usableWidth
        let height = windowSize.height.isFinite && windowSize.height > 0
            ? min(windowSize.height, usableHeight)
            : usableHeight
        let x = (rect.minX + safeMargin + (usableWidth - width) / 2.0).rounded()
        let y = (rect.minY + safeMargin + (usableHeight - height) / 2.0).rounded()
        return CGRect(x: x, y: y, width: width.rounded(), height: height.rounded())
    }

    // MARK: - Private Mosaic Recursion & Spatial Helpers

    private static func resolveMosaic(
        node: SplitNode,
        bounds: CGRect,
        gap: CGFloat,
        leaves: inout [(UUID, CGRect)],
        dividers: inout [ResolvedMosaicDivider]
    ) {
        switch node {
        case .leaf(let id):
            let rounded = CGRect(
                x: bounds.minX.rounded(),
                y: bounds.minY.rounded(),
                width: max(1, bounds.width.rounded()),
                height: max(1, bounds.height.rounded())
            )
            leaves.append((id, rounded))

        case .split(let id, let axis, let ratio, let first, let second):
            let clampedRatio = ratio.isFinite ? min(max(ratio, 0.05), 0.95) : 0.5
            let halfGap = gap / 2.0

            switch axis {
            case .column:
                let dividerX = (bounds.minX + CGFloat(clampedRatio) * bounds.width).rounded()
                dividers.append(
                    ResolvedMosaicDivider(
                        id: id,
                        axis: .column,
                        position: dividerX,
                        bounds: bounds,
                        ratio: clampedRatio
                    )
                )
                let firstMaxX = (dividerX - halfGap).rounded()
                let secondMinX = (dividerX + halfGap).rounded()
                let firstBounds = CGRect(
                    x: bounds.minX,
                    y: bounds.minY,
                    width: max(1, firstMaxX - bounds.minX),
                    height: bounds.height
                )
                let secondBounds = CGRect(
                    x: secondMinX,
                    y: bounds.minY,
                    width: max(1, bounds.maxX - secondMinX),
                    height: bounds.height
                )
                resolveMosaic(node: first, bounds: firstBounds, gap: gap, leaves: &leaves, dividers: &dividers)
                resolveMosaic(node: second, bounds: secondBounds, gap: gap, leaves: &leaves, dividers: &dividers)

            case .row:
                let dividerY = (bounds.minY + CGFloat(clampedRatio) * bounds.height).rounded()
                dividers.append(
                    ResolvedMosaicDivider(
                        id: id,
                        axis: .row,
                        position: dividerY,
                        bounds: bounds,
                        ratio: clampedRatio
                    )
                )
                let firstMaxY = (dividerY - halfGap).rounded()
                let secondMinY = (dividerY + halfGap).rounded()
                let firstBounds = CGRect(
                    x: bounds.minX,
                    y: bounds.minY,
                    width: bounds.width,
                    height: max(1, firstMaxY - bounds.minY)
                )
                let secondBounds = CGRect(
                    x: bounds.minX,
                    y: secondMinY,
                    width: bounds.width,
                    height: max(1, bounds.maxY - secondMinY)
                )
                resolveMosaic(node: first, bounds: firstBounds, gap: gap, leaves: &leaves, dividers: &dividers)
                resolveMosaic(node: second, bounds: secondBounds, gap: gap, leaves: &leaves, dividers: &dividers)
            }
        }
    }

    /// Selects the best neighbor frame index in `direction` from `origin`.
    /// Frames use Accessibility coordinates and front-to-back order to break ties.
    /// Separates meaningfully overlapping background windows from adjacent/separate windows
    /// while tolerating minor edge rounding overlaps (<= 4 pt).
    public static func neighborIndex(from origin: CGRect, direction: GridDirection, frames: [CGRect]) -> Int? {
        let originRect = origin.standardized
        let standardizedFrames = frames.map(\.standardized)
        return standardizedFrames.indices.filter { index in
            let frame = standardizedFrames[index]
            switch direction {
            case .left: return frame.midX < originRect.minX + 2
            case .right: return frame.midX > originRect.maxX - 2
            case .up: return frame.midY < originRect.minY + 2
            case .down: return frame.midY > originRect.maxY - 2
            }
        }.min { lhs, rhs in
            let lhsOverlaps = significantlyOverlaps(originRect, standardizedFrames[lhs])
            let rhsOverlaps = significantlyOverlaps(originRect, standardizedFrames[rhs])
            if lhsOverlaps != rhsOverlaps { return !lhsOverlaps }
            return directionalScore(from: originRect, to: standardizedFrames[lhs], direction: direction)
                < directionalScore(from: originRect, to: standardizedFrames[rhs], direction: direction)
        }
    }

    private static func significantlyOverlaps(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 4.0) -> Bool {
        let intersection = lhs.intersection(rhs)
        return !intersection.isNull && intersection.width > tolerance && intersection.height > tolerance
    }

    private static func bestDirectionalTile(
        from rect: CGRect,
        direction: GridDirection,
        among tiles: [ResolvedTile],
        excluding current: SnapTarget
    ) -> ResolvedTile? {
        let candidates = tiles.filter { tile in
            guard !current.contains(tile: tile) else { return false }
            switch direction {
            case .left: return tile.rect.midX < rect.minX + 2
            case .right: return tile.rect.midX > rect.maxX - 2
            case .up: return tile.rect.midY < rect.minY + 2
            case .down: return tile.rect.midY > rect.maxY - 2
            }
        }

        return candidates.min { lhs, rhs in
            directionalScore(from: rect, to: lhs.rect, direction: direction)
                < directionalScore(from: rect, to: rhs.rect, direction: direction)
        }
    }

    private static func directionalScore(
        from origin: CGRect,
        to candidate: CGRect,
        direction: GridDirection
    ) -> CGFloat {
        switch direction {
        case .left:
            let primaryGap = max(0, origin.minX - candidate.maxX)
            let overlap = max(0, min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY))
            let perpDistance = abs(origin.midY - candidate.midY)
            return primaryGap * 4.0 + (overlap > 0 ? perpDistance * 0.25 : perpDistance * 2.0 + 500)
        case .right:
            let primaryGap = max(0, candidate.minX - origin.maxX)
            let overlap = max(0, min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY))
            let perpDistance = abs(origin.midY - candidate.midY)
            return primaryGap * 4.0 + (overlap > 0 ? perpDistance * 0.25 : perpDistance * 2.0 + 500)
        case .up:
            let primaryGap = max(0, origin.minY - candidate.maxY)
            let overlap = max(0, min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX))
            let perpDistance = abs(origin.midX - candidate.midX)
            return primaryGap * 4.0 + (overlap > 0 ? perpDistance * 0.25 : perpDistance * 2.0 + 500)
        case .down:
            let primaryGap = max(0, candidate.minY - origin.maxY)
            let overlap = max(0, min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX))
            let perpDistance = abs(origin.midX - candidate.midX)
            return primaryGap * 4.0 + (overlap > 0 ? perpDistance * 0.25 : perpDistance * 2.0 + 500)
        }
    }
}
