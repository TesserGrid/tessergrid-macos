import AppKit
import GridCore
import SwiftUI

/// Identifies a specific vertical or horizontal divider being hovered, focused, or dragged in a regular grid.
struct ActiveDivider: Equatable, Hashable {
    let axis: TrackAxis
    let index: Int
}

private enum FocusedDivider: Hashable {
    case regular(ActiveDivider)
    case mosaic(UUID)
}

/// Starter template options when creating a new layout from the Grid Editor HUD.
enum NewLayoutTemplate {
    case regularTwoByFour
    case mosaicFocusAndStack
    case mosaicUltrawideBento
    case mosaicDashboard
    case mosaicSingleTile
}

/// Observable state backing the live interactive Grid Layout Editor (regular & dynamic mosaic).
@MainActor
@Observable
final class GridEditorViewModel {
    var isPresented: Bool = false
    var displays: [DisplayInfo]
    var targetDisplay: DisplayInfo
    var workspaceLabel: String?
    var allLayouts: [GridCore.GridLayout]
    var draftLayout: GridCore.GridLayout
    var activeDivider: ActiveDivider?
    var hoveredDivider: ActiveDivider?
    var activeMosaicDividerID: UUID?
    var hoveredMosaicDividerID: UUID?
    var isShiftSnapActive: Bool = false
    var hudAtTop: Bool = false

    let onSelectDisplay: @MainActor (DisplayInfo) -> Void
    let onSaveAndApply: @MainActor (GridCore.GridLayout, DisplayInfo) -> Void
    let onCreateLayout: @MainActor (GridCore.GridLayout, DisplayInfo) -> Void
    let onDeleteLayout: @MainActor (UUID) -> Bool
    let onCancel: @MainActor () -> Void

    init(
        displays: [DisplayInfo],
        targetDisplay: DisplayInfo,
        workspaceLabel: String? = nil,
        allLayouts: [GridCore.GridLayout],
        initialLayout: GridCore.GridLayout,
        onSelectDisplay: @escaping @MainActor (DisplayInfo) -> Void,
        onSaveAndApply: @escaping @MainActor (GridCore.GridLayout, DisplayInfo) -> Void,
        onCreateLayout: @escaping @MainActor (GridCore.GridLayout, DisplayInfo) -> Void,
        onDeleteLayout: @escaping @MainActor (UUID) -> Bool,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.displays = displays
        self.targetDisplay = targetDisplay
        self.workspaceLabel = workspaceLabel
        self.allLayouts = allLayouts
        self.draftLayout = initialLayout
        self.onSelectDisplay = onSelectDisplay
        self.onSaveAndApply = onSaveAndApply
        self.onCreateLayout = onCreateLayout
        self.onDeleteLayout = onDeleteLayout
        self.onCancel = onCancel
    }

    var isDraggingAnyDivider: Bool {
        activeDivider != nil || activeMosaicDividerID != nil
    }

    var canDeleteCurrentLayout: Bool {
        allLayouts.count > 1 && allLayouts.contains(where: { $0.id == draftLayout.id })
    }

    func isCellAdjacentToActiveDivider(row: Int, column: Int) -> Bool {
        guard let divider = activeDivider else { return false }
        switch divider.axis {
        case .column:
            return column == divider.index || column == divider.index + 1
        case .row:
            return row == divider.index || row == divider.index + 1
        }
    }

    func isMosaicTileAdjacentToActiveDivider(_ leafID: UUID) -> Bool {
        guard let splitID = activeMosaicDividerID,
              let root = draftLayout.mosaicRoot else {
            return false
        }
        return root.leafIDs(underSplit: splitID).contains(leafID)
    }

    func selectPreset(id: UUID) {
        guard let found = allLayouts.first(where: { $0.id == id }) else { return }
        draftLayout = found
        endDividerDrag()
    }

    func createNewPreset(_ template: NewLayoutTemplate) {
        let margin = draftLayout.outerMargin
        let gap = draftLayout.cellGap
        let newLayout: GridCore.GridLayout

        switch template {
        case .regularTwoByFour:
            newLayout = .uniform(
                name: uniqueName(startingWith: "Custom 2 × 4"),
                rows: 2,
                columns: 4,
                outerMargin: margin,
                cellGap: gap
            )
        case .mosaicFocusAndStack:
            newLayout = .mosaic(
                name: uniqueName(startingWith: "Focus + Stack"),
                root: .focusAndStack(),
                outerMargin: margin,
                cellGap: gap
            )
        case .mosaicUltrawideBento:
            newLayout = .mosaic(
                name: uniqueName(startingWith: "Ultrawide Bento"),
                root: .ultrawideBento(),
                outerMargin: margin,
                cellGap: gap
            )
        case .mosaicDashboard:
            newLayout = .mosaic(
                name: uniqueName(startingWith: "Dashboard 1 + 3"),
                root: .dashboardOnePlusThree(),
                outerMargin: margin,
                cellGap: gap
            )
        case .mosaicSingleTile:
            newLayout = .mosaic(
                name: uniqueName(startingWith: "Custom Mosaic"),
                root: .leaf(id: UUID()),
                outerMargin: margin,
                cellGap: gap
            )
        }

        allLayouts.append(newLayout)
        draftLayout = newLayout
        onCreateLayout(newLayout, targetDisplay)
    }

    func duplicateCurrentPreset() {
        let copy = GridCore.GridLayout(
            id: UUID(),
            name: uniqueName(startingWith: "\(draftLayout.name) Copy"),
            columnDividers: draftLayout.columnDividers,
            rowDividers: draftLayout.rowDividers,
            outerMargin: draftLayout.outerMargin,
            cellGap: draftLayout.cellGap,
            minTrackFraction: draftLayout.minTrackFraction,
            mosaicRoot: draftLayout.mosaicRoot
        )
        allLayouts.append(copy)
        draftLayout = copy
        onCreateLayout(copy, targetDisplay)
    }

    func deleteCurrentPreset() {
        guard canDeleteCurrentLayout else { return }
        let deletedID = draftLayout.id
        if onDeleteLayout(deletedID) {
            allLayouts.removeAll { $0.id == deletedID }
            if let fallback = allLayouts.first {
                draftLayout = fallback
            }
        }
    }

    func convertToDynamicMosaic() {
        draftLayout = draftLayout.convertedToMosaic()
        endDividerDrag()
    }

    // MARK: - Regular Track Editing

    func addTrack(_ axis: TrackAxis) {
        _ = draftLayout.addTrack(axis: axis)
    }

    func removeTrack(_ axis: TrackAxis) {
        _ = draftLayout.removeTrack(axis: axis)
    }

    func removeDivider(axis: TrackAxis, at index: Int) {
        _ = draftLayout.removeDivider(axis: axis, at: index)
        if activeDivider == ActiveDivider(axis: axis, index: index) {
            activeDivider = nil
        }
        if hoveredDivider == ActiveDivider(axis: axis, index: index) {
            hoveredDivider = nil
        }
    }

    func dragDivider(axis: TrackAxis, index: Int, to coordinate: CGFloat, in containerRect: CGRect) {
        let fraction = FrameCalculator.normalizedFraction(
            for: coordinate,
            axis: axis,
            in: draftLayout,
            containerRect: containerRect
        )
        let shiftPressed = NSEvent.modifierFlags.contains(.shift)
        isShiftSnapActive = shiftPressed
        let snapStep: Double? = shiftPressed ? 0.05 : nil
        _ = draftLayout.moveDivider(axis: axis, at: index, to: fraction, snapStep: snapStep)
    }

    func nudgeDivider(axis: TrackAxis, index: Int, delta: Double) {
        let dividers = draftLayout.dividers(for: axis)
        guard dividers.indices.contains(index) else { return }
        _ = draftLayout.moveDivider(axis: axis, at: index, to: dividers[index] + delta)
    }

    // MARK: - Dynamic Mosaic Editing

    func splitMosaicTile(_ leafID: UUID, axis: TrackAxis) {
        _ = draftLayout.splitMosaicTile(leafID, axis: axis)
    }

    func removeMosaicTile(_ leafID: UUID) {
        _ = draftLayout.removeMosaicTile(leafID)
    }

    func dragMosaicDivider(_ divider: ResolvedMosaicDivider, to coordinate: CGFloat) {
        let ratio = FrameCalculator.normalizedMosaicRatio(for: coordinate, divider: divider)
        let shiftPressed = NSEvent.modifierFlags.contains(.shift)
        isShiftSnapActive = shiftPressed
        let snapStep: Double? = shiftPressed ? 0.05 : nil
        _ = draftLayout.moveMosaicDivider(divider.id, to: ratio, snapStep: snapStep)
    }

    func nudgeMosaicDivider(_ divider: ResolvedMosaicDivider, delta: Double) {
        _ = draftLayout.moveMosaicDivider(divider.id, to: divider.ratio + delta)
    }

    func equalize(_ axis: TrackAxis? = nil) {
        draftLayout.equalize(axis: axis)
    }

    func endDividerDrag() {
        activeDivider = nil
        activeMosaicDividerID = nil
        isShiftSnapActive = false
    }

    func saveAndClose() {
        var sanitized = draftLayout
        let trimmed = sanitized.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            sanitized.name = sanitized.isMosaic
                ? "Dynamic \(sanitized.summaryLabel)"
                : "\(sanitized.rowCount) × \(sanitized.columnCount) Grid"
        } else {
            sanitized.name = trimmed
        }
        onSaveAndApply(sanitized, targetDisplay)
    }

    private func uniqueName(startingWith base: String) -> String {
        let existing = Set(allLayouts.map(\.name))
        if !existing.contains(base) { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)") {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }
}

/// Interactive full-screen overlay editor supporting both Regular Row × Column grids
/// and Dynamic Mosaic (split-tree) grids with independent tile sizes.
struct GridEditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var focusedDivider: FocusedDivider?
    @Bindable var viewModel: GridEditorViewModel
    private let theme = SystemThemeObserver.shared

    private var accentColor: Color {
        theme.accentColor
    }

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var backdropColor: Color {
        if reduceTransparency {
            return colorScheme == .dark ? Color.black.opacity(0.82) : Color.black.opacity(0.45)
        }
        return colorScheme == .dark
            ? Color.black.opacity(0.46)
            : Color.black.opacity(0.20)
    }

    private var cellStrokeColor: Color {
        if isHighContrast {
            return accentColor.opacity(0.9)
        }
        return accentColor.opacity(colorScheme == .dark ? 0.42 : 0.36)
    }

    private var cellBaseTintOpacity: Double {
        if reduceTransparency {
            return colorScheme == .dark ? 0.18 : 0.12
        }
        return colorScheme == .dark ? 0.12 : 0.08
    }

    private var baseStrokeWidth: CGFloat {
        isHighContrast ? 2.0 : 1.1
    }

    private var gridChangeAnimation: Animation? {
        if reduceMotion || viewModel.isDraggingAnyDivider {
            return nil
        }
        return .spring(response: 0.24, dampingFraction: 0.84)
    }

    private var appearAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.16)
    }

    var body: some View {
        GeometryReader { geometry in
            let container = CGRect(origin: .zero, size: geometry.size)
            let layout = viewModel.draftLayout

            ZStack(alignment: .topLeading) {
                backdropColor
                    .ignoresSafeArea()

                if layout.isMosaic {
                    mosaicCanvas(layout: layout, container: container)
                } else {
                    regularCanvas(layout: layout, container: container)
                }

                // Floating control HUD
                VStack {
                    if !viewModel.hudAtTop {
                        Spacer()
                    }

                    editorHUD
                        .padding(.vertical, 22)
                        .padding(.horizontal, 24)

                    if viewModel.hudAtTop {
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .coordinateSpace(name: "gridEditorCanvas")
        }
        .opacity(viewModel.isPresented ? 1 : 0)
        .scaleEffect(reduceMotion || viewModel.isPresented ? 1 : 0.988)
        .animation(appearAnimation, value: viewModel.isPresented)
        .ignoresSafeArea()
        .onDisappear {
            NSCursor.arrow.set()
        }
    }

    // MARK: - Dynamic Mosaic Canvas

    private func mosaicCanvas(layout: GridCore.GridLayout, container: CGRect) -> some View {
        let (tiles, dividers) = FrameCalculator.mosaicGeometry(for: layout, in: container)
        let usableWidth = max(1, container.width - CGFloat(layout.outerMargin) * 2)
        let usableHeight = max(1, container.height - CGFloat(layout.outerMargin) * 2)

        return ZStack(alignment: .topLeading) {
            ForEach(tiles) { tile in
                if let leafID = tile.leafID {
                    let isAdjacent = viewModel.isMosaicTileAdjacentToActiveDivider(leafID)
                    let widthPct = Int(((tile.rect.width / usableWidth) * 100).rounded())
                    let heightPct = Int(((tile.rect.height / usableHeight) * 100).rounded())

                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.ultraThinMaterial))
                        .opacity(reduceTransparency ? 0.94 : (colorScheme == .dark ? (isAdjacent ? 0.82 : 0.68) : (isAdjacent ? 0.86 : 0.72)))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(accentColor.opacity(isAdjacent ? 0.22 : cellBaseTintOpacity))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(
                                    isAdjacent ? accentColor.opacity(0.95) : cellStrokeColor,
                                    lineWidth: isAdjacent ? max(2.0, baseStrokeWidth + 0.5) : baseStrokeWidth
                                )
                        )
                        .overlay {
                            VStack(spacing: 6) {
                                Text("Tile \(tile.displayIndex)")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.primary)

                                Text("\(widthPct)% × \(heightPct)%")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundStyle(accentColor)
                                    .contentTransition(.numericText())

                                Text("\(Int(tile.rect.width)) × \(Int(tile.rect.height)) px")
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .contentTransition(.numericText())

                                // Inline tile split & merge controls
                                HStack(spacing: 6) {
                                    Button {
                                        viewModel.splitMosaicTile(leafID, axis: .column)
                                    } label: {
                                        Image(systemName: "rectangle.split.2x1")
                                            .font(.system(size: 12, weight: .medium))
                                            .frame(width: 24, height: 22)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .accessibilityLabel("Split Tile \(tile.displayIndex) Left and Right")
                                    .help("Split tile Left / Right")

                                    Button {
                                        viewModel.splitMosaicTile(leafID, axis: .row)
                                    } label: {
                                        Image(systemName: "rectangle.split.1x2")
                                            .font(.system(size: 12, weight: .medium))
                                            .frame(width: 24, height: 22)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .accessibilityLabel("Split Tile \(tile.displayIndex) Top and Bottom")
                                    .help("Split tile Top / Bottom")

                                    if layout.tileCount > 1 {
                                        Button(role: .destructive) {
                                            viewModel.removeMosaicTile(leafID)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 11, weight: .semibold))
                                                .frame(width: 22, height: 22)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .accessibilityLabel("Remove Tile \(tile.displayIndex)")
                                        .help("Remove tile & merge with neighbor")
                                    }
                                }
                                .padding(.top, 2)
                            }
                            .padding(8)
                        }
                        .frame(width: tile.rect.width, height: tile.rect.height)
                        .position(x: tile.rect.midX, y: tile.rect.midY)
                        .animation(gridChangeAnimation, value: tile.rect)
                }
            }

            // Independent split divider handles (each spans strictly its own subtree bounds)
            ForEach(dividers) { divider in
                mosaicDividerHandle(divider)
            }
        }
    }

    private func mosaicDividerHandle(_ divider: ResolvedMosaicDivider) -> some View {
        let isDragging = viewModel.activeMosaicDividerID == divider.id
        let isHovering = viewModel.hoveredMosaicDividerID == divider.id
        let isFocused = focusedDivider == .mosaic(divider.id)
        let isHighlighted = isDragging || isHovering || isFocused
        let isVerticalLine = divider.axis == .column
        let lineLength = max(24, isVerticalLine ? divider.bounds.height : divider.bounds.width)
        let centerX = isVerticalLine ? divider.position : divider.bounds.midX
        let centerY = isVerticalLine ? divider.bounds.midY : divider.position

        return ZStack {
            Rectangle()
                .fill(isHighlighted ? accentColor : accentColor.opacity(0.48))
                .frame(
                    width: isVerticalLine ? (isDragging ? 3.5 : (isHovering ? 2.5 : 1.5)) : lineLength,
                    height: isVerticalLine ? lineLength : (isDragging ? 3.5 : (isHovering ? 2.5 : 1.5))
                )
                .shadow(color: isHighlighted ? accentColor.opacity(0.45) : .clear, radius: 6)

            Capsule(style: .continuous)
                .fill(isHighlighted ? accentColor : Color(nsColor: .windowBackgroundColor).opacity(0.94))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(accentColor, lineWidth: 1.5)
                )
                .overlay {
                    Image(systemName: isVerticalLine ? "arrow.left.and.right" : "arrow.up.and.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isHighlighted ? Color.white : accentColor)
                }
                .frame(width: isVerticalLine ? 24 : 46, height: isVerticalLine ? 46 : 24)
                .scaleEffect(reduceMotion ? 1 : (isDragging ? 1.12 : (isHovering ? 1.06 : 1.0)))
                .shadow(color: .black.opacity(0.25), radius: isDragging ? 8 : 4, y: 2)
                .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.78), value: isHighlighted)

            if isDragging {
                HStack(spacing: 6) {
                    Text(
                        isVerticalLine
                            ? "\(divider.firstPercent)% | \(divider.secondPercent)%"
                            : "\(divider.firstPercent)% / \(divider.secondPercent)%"
                    )
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .contentTransition(.numericText())
                    if viewModel.isShiftSnapActive {
                        Text("5% SNAP")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(accentColor)
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(accentColor, lineWidth: 1.2)
                        )
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                )
                .offset(y: isVerticalLine ? -44 : -34)
            }
        }
        .frame(
            width: isVerticalLine ? 28 : lineLength,
            height: isVerticalLine ? lineLength : 28
        )
        .contentShape(Rectangle())
        .position(x: centerX, y: centerY)
        .animation(gridChangeAnimation, value: divider.position)
        .onHover { hovering in
            if hovering {
                viewModel.hoveredMosaicDividerID = divider.id
                (isVerticalLine ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
            } else if viewModel.hoveredMosaicDividerID == divider.id {
                viewModel.hoveredMosaicDividerID = nil
                if !viewModel.isDraggingAnyDivider {
                    NSCursor.arrow.set()
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("gridEditorCanvas"))
                .onChanged { value in
                    viewModel.activeMosaicDividerID = divider.id
                    (isVerticalLine ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                    let coord = isVerticalLine ? value.location.x : value.location.y
                    viewModel.dragMosaicDivider(divider, to: coord)
                }
                .onEnded { _ in
                    viewModel.endDividerDrag()
                    if viewModel.hoveredMosaicDividerID == nil {
                        NSCursor.arrow.set()
                    }
                }
        )
        .contextMenu {
            Button("Equalize All Splits") {
                viewModel.equalize()
            }
        }
        .focusable()
        .focused($focusedDivider, equals: .mosaic(divider.id))
        .onKeyPress { press in
            let step = press.modifiers.contains(.option) ? 0.01 : 0.05
            if isVerticalLine {
                if press.key == .leftArrow {
                    viewModel.nudgeMosaicDivider(divider, delta: -step)
                    return .handled
                }
                if press.key == .rightArrow {
                    viewModel.nudgeMosaicDivider(divider, delta: step)
                    return .handled
                }
            } else {
                if press.key == .upArrow {
                    viewModel.nudgeMosaicDivider(divider, delta: -step)
                    return .handled
                }
                if press.key == .downArrow {
                    viewModel.nudgeMosaicDivider(divider, delta: step)
                    return .handled
                }
            }
            return .ignored
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isVerticalLine ? "Vertical split divider" : "Horizontal split divider")
        .accessibilityValue(
            isVerticalLine
                ? "\(divider.firstPercent)% left, \(divider.secondPercent)% right"
                : "\(divider.firstPercent)% top, \(divider.secondPercent)% bottom"
        )
        .accessibilityHint("Adjust to move the split divider in 5% increments")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                viewModel.nudgeMosaicDivider(divider, delta: 0.05)
            case .decrement:
                viewModel.nudgeMosaicDivider(divider, delta: -0.05)
            @unknown default:
                break
            }
        }
    }

    // MARK: - Regular Row × Column Canvas

    private func regularCanvas(layout: GridCore.GridLayout, container: CGRect) -> some View {
        let cells = FrameCalculator.cellRects(for: layout, in: container)
        let colDividers = FrameCalculator.dividerPositions(axis: .column, in: layout, containerRect: container)
        let rowDividers = FrameCalculator.dividerPositions(axis: .row, in: layout, containerRect: container)
        let colFractions = layout.columnFractions
        let rowFractions = layout.rowFractions
        let verticalPillY = Self.safeHandleCoordinate(
            edges: layout.rowEdges,
            margin: CGFloat(layout.outerMargin),
            origin: container.minY,
            length: container.height
        )
        let horizontalPillX = Self.safeHandleCoordinate(
            edges: layout.columnEdges,
            margin: CGFloat(layout.outerMargin),
            origin: container.minX,
            length: container.width
        )

        return ZStack(alignment: .topLeading) {
            ForEach(0..<layout.rowCount, id: \.self) { row in
                ForEach(0..<layout.columnCount, id: \.self) { col in
                    let cellRect = cells[row][col]
                    let colPct = Int((colFractions[col] * 100).rounded())
                    let rowPct = Int((rowFractions[row] * 100).rounded())
                    let isAdjacent = viewModel.isCellAdjacentToActiveDivider(row: row, column: col)

                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.ultraThinMaterial))
                        .opacity(reduceTransparency ? 0.94 : (colorScheme == .dark ? (isAdjacent ? 0.82 : 0.68) : (isAdjacent ? 0.86 : 0.72)))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(accentColor.opacity(isAdjacent ? 0.22 : cellBaseTintOpacity))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(
                                    isAdjacent ? accentColor.opacity(0.95) : cellStrokeColor,
                                    lineWidth: isAdjacent ? max(2.0, baseStrokeWidth + 0.5) : baseStrokeWidth
                                )
                        )
                        .overlay {
                            VStack(spacing: 4) {
                                Text("R\(row + 1) · C\(col + 1)")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.primary)

                                Text("\(colPct)% × \(rowPct)%")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundStyle(accentColor)
                                    .contentTransition(.numericText())

                                Text("\(Int(cellRect.width)) × \(Int(cellRect.height)) px")
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .contentTransition(.numericText())
                            }
                            .padding(6)
                        }
                        .frame(width: cellRect.width, height: cellRect.height)
                        .position(x: cellRect.midX, y: cellRect.midY)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Row \(row + 1), Column \(col + 1)")
                        .accessibilityValue("\(colPct)% wide by \(rowPct)% tall")
                        .animation(gridChangeAnimation, value: cellRect)
                }
            }

            if let active = viewModel.activeDivider, viewModel.isShiftSnapActive {
                snapGuidesLayer(for: active.axis, in: container, layout: layout)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            ForEach(Array(colDividers.enumerated()), id: \.offset) { index, xPos in
                verticalDividerHandle(
                    index: index,
                    xPos: xPos,
                    pillCenterY: verticalPillY,
                    container: container,
                    leftPct: Int((colFractions[index] * 100).rounded()),
                    rightPct: Int((colFractions[index + 1] * 100).rounded())
                )
            }

            ForEach(Array(rowDividers.enumerated()), id: \.offset) { index, yPos in
                horizontalDividerHandle(
                    index: index,
                    yPos: yPos,
                    pillCenterX: horizontalPillX,
                    container: container,
                    topPct: Int((rowFractions[index] * 100).rounded()),
                    bottomPct: Int((rowFractions[index + 1] * 100).rounded())
                )
            }
        }
    }

    // MARK: - 5% Snap Ruler Guides (Shift Drag)

    private func snapGuidesLayer(
        for axis: TrackAxis,
        in container: CGRect,
        layout: GridCore.GridLayout
    ) -> some View {
        let margin = CGFloat(layout.outerMargin)
        let steps = Array(1..<20)

        return ZStack(alignment: .topLeading) {
            ForEach(steps, id: \.self) { step in
                let fraction = Double(step) * 0.05
                let isMajor = step % 5 == 0

                switch axis {
                case .column:
                    let usableW = max(0, container.width - 2 * margin)
                    let x = margin + CGFloat(fraction) * usableW
                    Rectangle()
                        .fill(accentColor.opacity(isMajor ? 0.55 : 0.24))
                        .frame(width: isMajor ? 1.5 : 1, height: isMajor ? 22 : 12)
                        .position(x: x, y: margin + 12)

                case .row:
                    let usableH = max(0, container.height - 2 * margin)
                    let y = margin + CGFloat(fraction) * usableH
                    Rectangle()
                        .fill(accentColor.opacity(isMajor ? 0.55 : 0.24))
                        .frame(width: isMajor ? 22 : 12, height: isMajor ? 1.5 : 1)
                        .position(x: margin + 12, y: y)
                }
            }
        }
    }

    private static func safeHandleCoordinate(
        edges: [Double],
        margin: CGFloat,
        origin: CGFloat,
        length: CGFloat
    ) -> CGFloat {
        let usable = max(0, length - 2 * margin)
        guard edges.count >= 2 else { return origin + length / 2 }
        var bestMid = 0.5
        var bestSpan = -1.0
        for i in 0..<(edges.count - 1) {
            let span = edges[i + 1] - edges[i]
            if span > bestSpan {
                bestSpan = span
                bestMid = (edges[i] + edges[i + 1]) / 2.0
            }
        }
        return origin + margin + CGFloat(bestMid) * usable
    }

    // MARK: - Regular Divider Handles

    private func verticalDividerHandle(
        index: Int,
        xPos: CGFloat,
        pillCenterY: CGFloat,
        container: CGRect,
        leftPct: Int,
        rightPct: Int
    ) -> some View {
        let id = ActiveDivider(axis: .column, index: index)
        let isDragging = viewModel.activeDivider == id
        let isHovering = viewModel.hoveredDivider == id
        let isFocused = focusedDivider == .regular(id)
        let isHighlighted = isDragging || isHovering || isFocused
        let usableHeight = max(40, container.height - CGFloat(viewModel.draftLayout.outerMargin) * 2)
        let pillOffsetY = pillCenterY - container.midY

        return ZStack {
            Rectangle()
                .fill(isHighlighted ? accentColor : accentColor.opacity(0.42))
                .frame(width: isDragging ? 3.5 : (isHovering ? 2.5 : 1.5), height: usableHeight)
                .shadow(color: isHighlighted ? accentColor.opacity(0.45) : .clear, radius: 6)

            Capsule(style: .continuous)
                .fill(isHighlighted ? accentColor : Color(nsColor: .windowBackgroundColor).opacity(0.92))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(accentColor, lineWidth: 1.5)
                )
                .overlay {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isHighlighted ? Color.white : accentColor)
                }
                .frame(width: 24, height: 50)
                .scaleEffect(reduceMotion ? 1 : (isDragging ? 1.12 : (isHovering ? 1.06 : 1.0)))
                .shadow(color: .black.opacity(0.25), radius: isDragging ? 8 : 4, y: 2)
                .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.78), value: isHighlighted)
                .offset(y: pillOffsetY)

            if isDragging {
                HStack(spacing: 6) {
                    Text("\(leftPct)% | \(rightPct)%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .contentTransition(.numericText())
                    if viewModel.isShiftSnapActive {
                        Text("5% SNAP")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(accentColor)
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(accentColor, lineWidth: 1.2)
                        )
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                )
                .offset(y: pillOffsetY - 46)
            }
        }
        .frame(width: 30, height: usableHeight)
        .contentShape(Rectangle())
        .position(x: xPos, y: container.midY)
        .animation(gridChangeAnimation, value: xPos)
        .onHover { hovering in
            if hovering {
                viewModel.hoveredDivider = id
                NSCursor.resizeLeftRight.set()
            } else if viewModel.hoveredDivider == id {
                viewModel.hoveredDivider = nil
                if !viewModel.isDraggingAnyDivider {
                    NSCursor.arrow.set()
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("gridEditorCanvas"))
                .onChanged { value in
                    viewModel.activeDivider = id
                    NSCursor.resizeLeftRight.set()
                    viewModel.dragDivider(axis: .column, index: index, to: value.location.x, in: container)
                }
                .onEnded { _ in
                    viewModel.endDividerDrag()
                    if viewModel.hoveredDivider == nil {
                        NSCursor.arrow.set()
                    }
                }
        )
        .contextMenu {
            Button("Remove Column Divider") {
                viewModel.removeDivider(axis: .column, at: index)
            }
            Button("Equalize Columns") {
                viewModel.equalize(.column)
            }
        }
        .focusable()
        .focused($focusedDivider, equals: .regular(id))
        .onKeyPress { press in
            let step = press.modifiers.contains(.option) ? 0.01 : 0.05
            switch press.key {
            case .leftArrow:
                viewModel.nudgeDivider(axis: .column, index: index, delta: -step)
                return .handled
            case .rightArrow:
                viewModel.nudgeDivider(axis: .column, index: index, delta: step)
                return .handled
            case .delete, .deleteForward:
                viewModel.removeDivider(axis: .column, at: index)
                return .handled
            default:
                return .ignored
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Column divider \(index + 1)")
        .accessibilityValue("\(leftPct)% left, \(rightPct)% right")
        .accessibilityHint("Adjust to move the column divider in 5% increments")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                viewModel.nudgeDivider(axis: .column, index: index, delta: 0.05)
            case .decrement:
                viewModel.nudgeDivider(axis: .column, index: index, delta: -0.05)
            @unknown default:
                break
            }
        }
    }

    private func horizontalDividerHandle(
        index: Int,
        yPos: CGFloat,
        pillCenterX: CGFloat,
        container: CGRect,
        topPct: Int,
        bottomPct: Int
    ) -> some View {
        let id = ActiveDivider(axis: .row, index: index)
        let isDragging = viewModel.activeDivider == id
        let isHovering = viewModel.hoveredDivider == id
        let isFocused = focusedDivider == .regular(id)
        let isHighlighted = isDragging || isHovering || isFocused
        let usableWidth = max(40, container.width - CGFloat(viewModel.draftLayout.outerMargin) * 2)
        let pillOffsetX = pillCenterX - container.midX

        return ZStack {
            Rectangle()
                .fill(isHighlighted ? accentColor : accentColor.opacity(0.42))
                .frame(width: usableWidth, height: isDragging ? 3.5 : (isHovering ? 2.5 : 1.5))
                .shadow(color: isHighlighted ? accentColor.opacity(0.45) : .clear, radius: 6)

            Capsule(style: .continuous)
                .fill(isHighlighted ? accentColor : Color(nsColor: .windowBackgroundColor).opacity(0.92))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(accentColor, lineWidth: 1.5)
                )
                .overlay {
                    Image(systemName: "arrow.up.and.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isHighlighted ? Color.white : accentColor)
                }
                .frame(width: 50, height: 24)
                .scaleEffect(reduceMotion ? 1 : (isDragging ? 1.12 : (isHovering ? 1.06 : 1.0)))
                .shadow(color: .black.opacity(0.25), radius: isDragging ? 8 : 4, y: 2)
                .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.78), value: isHighlighted)
                .offset(x: pillOffsetX)

            if isDragging {
                HStack(spacing: 6) {
                    Text("\(topPct)% / \(bottomPct)%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .contentTransition(.numericText())
                    if viewModel.isShiftSnapActive {
                        Text("5% SNAP")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(accentColor)
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(accentColor, lineWidth: 1.2)
                        )
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                )
                .offset(x: pillOffsetX, y: -34)
            }
        }
        .frame(width: usableWidth, height: 30)
        .contentShape(Rectangle())
        .position(x: container.midX, y: yPos)
        .animation(gridChangeAnimation, value: yPos)
        .onHover { hovering in
            if hovering {
                viewModel.hoveredDivider = id
                NSCursor.resizeUpDown.set()
            } else if viewModel.hoveredDivider == id {
                viewModel.hoveredDivider = nil
                if !viewModel.isDraggingAnyDivider {
                    NSCursor.arrow.set()
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("gridEditorCanvas"))
                .onChanged { value in
                    viewModel.activeDivider = id
                    NSCursor.resizeUpDown.set()
                    viewModel.dragDivider(axis: .row, index: index, to: value.location.y, in: container)
                }
                .onEnded { _ in
                    viewModel.endDividerDrag()
                    if viewModel.hoveredDivider == nil {
                        NSCursor.arrow.set()
                    }
                }
        )
        .contextMenu {
            Button("Remove Row Divider") {
                viewModel.removeDivider(axis: .row, at: index)
            }
            Button("Equalize Rows") {
                viewModel.equalize(.row)
            }
        }
        .focusable()
        .focused($focusedDivider, equals: .regular(id))
        .onKeyPress { press in
            let step = press.modifiers.contains(.option) ? 0.01 : 0.05
            switch press.key {
            case .upArrow:
                viewModel.nudgeDivider(axis: .row, index: index, delta: -step)
                return .handled
            case .downArrow:
                viewModel.nudgeDivider(axis: .row, index: index, delta: step)
                return .handled
            case .delete, .deleteForward:
                viewModel.removeDivider(axis: .row, at: index)
                return .handled
            default:
                return .ignored
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Row divider \(index + 1)")
        .accessibilityValue("\(topPct)% top, \(bottomPct)% bottom")
        .accessibilityHint("Adjust to move the row divider in 5% increments")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                viewModel.nudgeDivider(axis: .row, index: index, delta: 0.05)
            case .decrement:
                viewModel.nudgeDivider(axis: .row, index: index, delta: -0.05)
            @unknown default:
                break
            }
        }
    }

    // MARK: - Floating Control HUD

    private var editorHUD: some View {
        let isMosaic = viewModel.draftLayout.isMosaic

        return VStack(spacing: 12) {
            // Row 1: Mode badge + Preset management + Display switcher + HUD anchor toggle
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: isMosaic ? "rectangle.3.group.fill" : "square.grid.2x2.fill")
                        .foregroundStyle(accentColor)
                    Text(viewModel.draftLayout.summaryLabel)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(accentColor.opacity(0.14))
                )

                Picker("Preset", selection: Binding(
                    get: { viewModel.draftLayout.id },
                    set: { viewModel.selectPreset(id: $0) }
                )) {
                    ForEach(viewModel.allLayouts) { preset in
                        Text("\(preset.name) (\(preset.summaryLabel))")
                            .tag(preset.id)
                    }
                }
                .labelsHidden()
                .frame(width: 205)

                TextField("Layout Name", text: $viewModel.draftLayout.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 155)

                Menu {
                    Button("Regular Grid (2 × 4)") {
                        viewModel.createNewPreset(.regularTwoByFour)
                    }
                    Divider()
                    Section("Dynamic Mosaic") {
                        Button("Focus + Stack (3 tiles)") {
                            viewModel.createNewPreset(.mosaicFocusAndStack)
                        }
                        Button("Ultrawide Bento (5 tiles)") {
                            viewModel.createNewPreset(.mosaicUltrawideBento)
                        }
                        Button("Dashboard 1 + 3 (4 tiles)") {
                            viewModel.createNewPreset(.mosaicDashboard)
                        }
                        Button("Blank Single Tile") {
                            viewModel.createNewPreset(.mosaicSingleTile)
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuIndicator(.hidden)
                .frame(width: 28)
                .accessibilityLabel("New Layout")
                .help("New Regular or Dynamic Mosaic Layout")

                Button {
                    viewModel.duplicateCurrentPreset()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .accessibilityLabel("Duplicate Layout")
                .help("Duplicate Layout")

                Button(role: .destructive) {
                    viewModel.deleteCurrentPreset()
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(!viewModel.canDeleteCurrentLayout)
                .accessibilityLabel("Delete Layout")
                .help("Delete Layout")

                if viewModel.displays.count > 1 {
                    Divider()
                        .frame(height: 18)

                    Picker("Display", selection: Binding(
                        get: { viewModel.targetDisplay.id },
                        set: { newID in
                            if let match = viewModel.displays.first(where: { $0.id == newID }) {
                                viewModel.onSelectDisplay(match)
                            }
                        }
                    )) {
                        ForEach(viewModel.displays) { display in
                            Text(display.localizedName).tag(display.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                if let workspaceLabel = viewModel.workspaceLabel, !workspaceLabel.isEmpty {
                    Label(workspaceLabel, systemImage: "macwindow.on.rectangle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                        )
                        .accessibilityLabel("Target workspace: \(workspaceLabel)")
                }

                Divider()
                    .frame(height: 18)

                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.85)) {
                        viewModel.hudAtTop.toggle()
                    }
                } label: {
                    Image(systemName: viewModel.hudAtTop ? "arrow.down.to.line" : "arrow.up.to.line")
                }
                .accessibilityLabel(viewModel.hudAtTop ? "Move Toolbar to Bottom" : "Move Toolbar to Top")
                .help(viewModel.hudAtTop ? "Move Toolbar to Bottom" : "Move Toolbar to Top")
            }

            Divider()

            // Row 2: Mode-specific controls + Window Gap + Screen Margin + Save/Cancel
            HStack(spacing: 12) {
                if isMosaic {
                    Label("Dynamic Mosaic", systemImage: "rectangle.3.group")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    Button("Equalize Splits") {
                        viewModel.equalize()
                    }
                    .help("Rebalance split ratios proportionally across tiles")
                } else {
                    trackStepper(
                        label: "Columns",
                        count: viewModel.draftLayout.columnCount,
                        onDecrement: { viewModel.removeTrack(.column) },
                        onIncrement: { viewModel.addTrack(.column) }
                    )

                    trackStepper(
                        label: "Rows",
                        count: viewModel.draftLayout.rowCount,
                        onDecrement: { viewModel.removeTrack(.row) },
                        onIncrement: { viewModel.addTrack(.row) }
                    )

                    Button("Equalize") {
                        viewModel.equalize()
                    }
                    .help("Reset all columns and rows to equal widths/heights")

                    Button("Make Dynamic") {
                        viewModel.convertToDynamicMosaic()
                    }
                    .help("Convert into a Dynamic Mosaic to split or merge individual tiles independently")
                }

                Divider()
                    .frame(height: 20)

                HStack(spacing: 6) {
                    Text("Window Gap")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(value: $viewModel.draftLayout.cellGap, in: 0...48, step: 2) {
                        Text("Window Gap")
                    }
                    .labelsHidden()
                    .accessibilityValue("\(Int(viewModel.draftLayout.cellGap)) points")
                    .frame(width: 72)
                    Text("\(Int(viewModel.draftLayout.cellGap)) pt")
                        .font(.caption.monospacedDigit())
                        .frame(width: 32, alignment: .trailing)
                        .accessibilityHidden(true)
                }

                HStack(spacing: 6) {
                    Text("Screen Margin")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(value: $viewModel.draftLayout.outerMargin, in: 0...48, step: 2) {
                        Text("Screen Margin")
                    }
                    .labelsHidden()
                    .accessibilityValue("\(Int(viewModel.draftLayout.outerMargin)) points")
                    .frame(width: 72)
                    Text("\(Int(viewModel.draftLayout.outerMargin)) pt")
                        .font(.caption.monospacedDigit())
                        .frame(width: 32, alignment: .trailing)
                        .accessibilityHidden(true)
                }

                Divider()
                    .frame(height: 20)

                Button("Cancel") {
                    viewModel.onCancel()
                }
                .keyboardShortcut(.escape, modifiers: [])

                Button("Save & Apply") {
                    viewModel.saveAndClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
            }

            Text(
                isMosaic
                    ? "Split/merge tiles via buttons • Drag or Tab + Arrow keys on dividers • Hold ⇧ for 5% snap • ⌘↩ to save"
                    : "Drag or Tab + Arrow keys on dividers • Hold ⇧ for 5% snap • Make Dynamic for bento tiles • ⌘↩ to save"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.regularMaterial))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.24 : 0.65),
                                    cellStrokeColor
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: isHighContrast ? 1.75 : 1
                        )
                )
                .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
        )
    }

    private func trackStepper(
        label: String,
        count: Int,
        onDecrement: @escaping () -> Void,
        onIncrement: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                onDecrement()
            } label: {
                Image(systemName: "minus")
                    .frame(width: 14, height: 14)
            }
            .disabled(count <= 1)
            .accessibilityLabel("Decrease \(label)")
            .help("Remove \(label.dropLast())")

            Text("\(count)")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .contentTransition(.numericText())
                .frame(minWidth: 18)
                .accessibilityLabel("\(count) \(label)")

            Button {
                onIncrement()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 14, height: 14)
            }
            .accessibilityLabel("Increase \(label)")
            .help("Add \(label.dropLast())")
        }
    }
}
