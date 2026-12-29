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
enum NewLayoutTemplate: Equatable {
    case regularTwoByFour
    case mosaicFocusAndStack
    case mosaicUltrawideBento
    case mosaicDashboard
    case mosaicSingleTile

    var displayName: String {
        switch self {
        case .regularTwoByFour:
            String(localized: "Regular Grid (2 × 4)", comment: "Starter grid template name in Grid Editor")
        case .mosaicFocusAndStack:
            String(localized: "Focus + Stack", comment: "Starter mosaic template name in Grid Editor")
        case .mosaicUltrawideBento:
            String(localized: "Ultrawide Bento", comment: "Starter mosaic template name in Grid Editor")
        case .mosaicDashboard:
            String(localized: "Dashboard 1 + 3", comment: "Starter mosaic template name in Grid Editor")
        case .mosaicSingleTile:
            String(localized: "Blank Single Tile", comment: "Starter mosaic template name in Grid Editor")
        }
    }
}

/// Deferred editor action awaiting user confirmation because the current grid has unsaved edits.
enum PendingUnsavedAction: Equatable {
    case selectPreset(UUID)
    case selectDisplay(DisplayInfo)
    case createNewPreset(NewLayoutTemplate)
    case cancelEditor
}

/// Observable state backing the live interactive Grid Layout Editor (regular & dynamic mosaic).
@MainActor
@Observable
final class GridEditorViewModel {
    private static let maxUndoDepth = 50

    var isPresented: Bool = false
    var displays: [DisplayInfo]
    var targetDisplay: DisplayInfo
    var workspaceLabel: String?
    var allLayouts: [GridCore.GridLayout]
    var draftLayout: GridCore.GridLayout
    private(set) var savedBaselineLayout: GridCore.GridLayout
    private(set) var undoStack: [GridCore.GridLayout] = []
    private(set) var redoStack: [GridCore.GridLayout] = []
    private var pendingContinuousSnapshot: GridCore.GridLayout?
    var pendingUnsavedAction: PendingUnsavedAction?
    var pickerResetToken: Int = 0
    var activeDivider: ActiveDivider?
    var hoveredDivider: ActiveDivider?
    var activeMosaicDividerID: UUID?
    var hoveredMosaicDividerID: UUID?
    var isShiftSnapActive: Bool = false
    var hudAtTop: Bool = false

    let onSelectDisplay: @MainActor (DisplayInfo) -> Void
    let onSaveAndApply: @MainActor (GridCore.GridLayout, DisplayInfo) -> Void
    let onSaveLayoutOnly: @MainActor (GridCore.GridLayout, DisplayInfo) -> Void
    let onCreateLayout: @MainActor (GridCore.GridLayout, DisplayInfo) -> Void
    let onDeleteLayout: @MainActor (UUID) -> Bool
    let onResetAllLayouts: @MainActor () -> [GridCore.GridLayout]
    let onCancel: @MainActor () -> Void

    init(
        displays: [DisplayInfo],
        targetDisplay: DisplayInfo,
        workspaceLabel: String? = nil,
        allLayouts: [GridCore.GridLayout],
        initialLayout: GridCore.GridLayout,
        onSelectDisplay: @escaping @MainActor (DisplayInfo) -> Void,
        onSaveAndApply: @escaping @MainActor (GridCore.GridLayout, DisplayInfo) -> Void,
        onSaveLayoutOnly: @escaping @MainActor (GridCore.GridLayout, DisplayInfo) -> Void = { _, _ in },
        onCreateLayout: @escaping @MainActor (GridCore.GridLayout, DisplayInfo) -> Void,
        onDeleteLayout: @escaping @MainActor (UUID) -> Bool,
        onResetAllLayouts: @escaping @MainActor () -> [GridCore.GridLayout] = { [] },
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.displays = displays
        self.targetDisplay = targetDisplay
        self.workspaceLabel = workspaceLabel
        self.allLayouts = allLayouts
        self.draftLayout = initialLayout
        self.savedBaselineLayout = initialLayout
        self.onSelectDisplay = onSelectDisplay
        self.onSaveAndApply = onSaveAndApply
        self.onSaveLayoutOnly = onSaveLayoutOnly
        self.onCreateLayout = onCreateLayout
        self.onDeleteLayout = onDeleteLayout
        self.onResetAllLayouts = onResetAllLayouts
        self.onCancel = onCancel
    }

    var isDraggingAnyDivider: Bool {
        activeDivider != nil || activeMosaicDividerID != nil
    }

    var hasUnsavedChanges: Bool {
        draftLayout != savedBaselineLayout
    }

    var canUndo: Bool {
        !undoStack.isEmpty || (pendingContinuousSnapshot != nil && pendingContinuousSnapshot != draftLayout)
    }

    var canRedo: Bool {
        !redoStack.isEmpty
    }

    var defaultLayouts: [GridCore.GridLayout] {
        allLayouts.filter(\.isDefault)
    }

    var customLayouts: [GridCore.GridLayout] {
        allLayouts.filter { !$0.isDefault }
    }

    var canDeleteCurrentLayout: Bool {
        allLayouts.count > 1 && allLayouts.contains(where: { $0.id == draftLayout.id })
    }

    func loadDisplay(_ display: DisplayInfo, layout: GridCore.GridLayout, workspaceLabel: String?) {
        targetDisplay = display
        self.workspaceLabel = workspaceLabel
        draftLayout = layout
        savedBaselineLayout = layout
        clearHistory()
        endDividerDragStateOnly()
    }

    func syncExternalSelection(layout: GridCore.GridLayout, allLayouts: [GridCore.GridLayout]) {
        self.allLayouts = allLayouts
        draftLayout = layout
        savedBaselineLayout = layout
        pendingUnsavedAction = nil
        pickerResetToken &+= 1
        clearHistory()
        endDividerDragStateOnly()
    }

    // MARK: - Undo / Redo

    func beginContinuousEdit() {
        if pendingContinuousSnapshot == nil {
            pendingContinuousSnapshot = draftLayout
        }
    }

    func endContinuousEdit() {
        guard let before = pendingContinuousSnapshot else { return }
        pendingContinuousSnapshot = nil
        if before != draftLayout {
            pushUndoSnapshot(before)
        }
    }

    func undo() {
        if let pending = pendingContinuousSnapshot {
            pendingContinuousSnapshot = nil
            if pending != draftLayout {
                redoStack.append(draftLayout)
                draftLayout = pending
                endDividerDragStateOnly()
                return
            }
        }
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(draftLayout)
        draftLayout = previous
        endDividerDragStateOnly()
    }

    func redo() {
        pendingContinuousSnapshot = nil
        guard let next = redoStack.popLast() else { return }
        undoStack.append(draftLayout)
        if undoStack.count > Self.maxUndoDepth {
            undoStack.removeFirst(undoStack.count - Self.maxUndoDepth)
        }
        draftLayout = next
        endDividerDragStateOnly()
    }

    private func recordDiscreteEdit(_ mutate: () -> Void) {
        endContinuousEdit()
        let before = draftLayout
        mutate()
        if draftLayout != before {
            pushUndoSnapshot(before)
        }
    }

    private func pushUndoSnapshot(_ snapshot: GridCore.GridLayout) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxUndoDepth {
            undoStack.removeFirst(undoStack.count - Self.maxUndoDepth)
        }
        redoStack.removeAll()
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        pendingContinuousSnapshot = nil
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

    func requestSelectPreset(id: UUID) {
        guard id != draftLayout.id else { return }
        if hasUnsavedChanges {
            pendingUnsavedAction = .selectPreset(id)
            pickerResetToken &+= 1
        } else {
            selectPreset(id: id)
        }
    }

    func requestSelectDisplay(_ display: DisplayInfo) {
        guard display.id != targetDisplay.id else { return }
        if hasUnsavedChanges {
            pendingUnsavedAction = .selectDisplay(display)
            pickerResetToken &+= 1
        } else {
            onSelectDisplay(display)
        }
    }

    func requestCreateNewPreset(_ template: NewLayoutTemplate) {
        if hasUnsavedChanges {
            pendingUnsavedAction = .createNewPreset(template)
        } else {
            createNewPreset(template)
        }
    }

    func requestCancel() {
        if hasUnsavedChanges {
            pendingUnsavedAction = .cancelEditor
        } else {
            onCancel()
        }
    }

    func confirmPendingAction(saveFirst: Bool) {
        guard let action = pendingUnsavedAction else { return }
        pendingUnsavedAction = nil
        if case .cancelEditor = action {
            if saveFirst {
                saveAndClose()
            } else {
                onCancel()
            }
            return
        }
        if saveFirst {
            saveCurrentDraftInPlace()
        }
        switch action {
        case .selectPreset(let id):
            selectPreset(id: id)
        case .selectDisplay(let display):
            onSelectDisplay(display)
        case .createNewPreset(let template):
            createNewPreset(template)
        case .cancelEditor:
            break
        }
        pickerResetToken &+= 1
    }

    func cancelPendingAction() {
        pendingUnsavedAction = nil
        pickerResetToken &+= 1
    }

    func pendingActionSummary(for action: PendingUnsavedAction) -> (
        message: String,
        saveButtonTitle: String,
        discardButtonTitle: String
    ) {
        switch action {
        case .selectPreset(let id):
            let name = allLayouts.first(where: { $0.id == id })?.name
                ?? String(localized: "the selected grid", comment: "Fallback grid name in unsaved changes alert")
            return (
                String(localized: "The current grid has unsaved edits. Save them before applying “\(name)”, or discard your changes?", comment: "Unsaved changes prompt when switching presets"),
                String(localized: "Save & Apply", comment: "Alert button saving edits before applying another preset"),
                String(localized: "Discard & Apply", comment: "Alert button discarding edits before applying another preset")
            )
        case .selectDisplay(let display):
            let name = display.disambiguatedName(in: displays)
            return (
                String(localized: "The current grid has unsaved edits. Save them before switching to \(name)’s grid, or discard your changes?", comment: "Unsaved changes prompt when switching monitors"),
                String(localized: "Save & Switch", comment: "Alert button saving edits before switching monitors"),
                String(localized: "Discard & Switch", comment: "Alert button discarding edits before switching monitors")
            )
        case .createNewPreset(let template):
            let templateName = template.displayName
            return (
                String(localized: "The current grid has unsaved edits. Save them before creating a new “\(templateName)” grid, or discard your changes?", comment: "Unsaved changes prompt when creating a new grid"),
                String(localized: "Save & Create", comment: "Alert button saving edits before creating a new grid"),
                String(localized: "Discard & Create", comment: "Alert button discarding edits before creating a new grid")
            )
        case .cancelEditor:
            return (
                String(localized: "The current grid has unsaved edits. Save and apply them before closing, or discard your changes?", comment: "Unsaved changes prompt when closing the Grid Editor"),
                String(localized: "Save & Close", comment: "Alert button saving edits before closing Grid Editor"),
                String(localized: "Discard & Close", comment: "Alert button discarding edits before closing Grid Editor")
            )
        }
    }

    func selectPreset(id: UUID) {
        guard let found = allLayouts.first(where: { $0.id == id }) else { return }
        draftLayout = found
        savedBaselineLayout = found
        clearHistory()
        endDividerDragStateOnly()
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
        savedBaselineLayout = newLayout
        clearHistory()
        endDividerDragStateOnly()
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
            mosaicRoot: draftLayout.mosaicRoot,
            isDefault: false
        )
        allLayouts.append(copy)
        draftLayout = copy
        savedBaselineLayout = copy
        clearHistory()
        endDividerDragStateOnly()
        onCreateLayout(copy, targetDisplay)
    }

    func deleteCurrentPreset() {
        guard canDeleteCurrentLayout else { return }
        let deletedID = draftLayout.id
        if onDeleteLayout(deletedID) {
            allLayouts.removeAll { $0.id == deletedID }
            if let fallback = allLayouts.first {
                draftLayout = fallback
                savedBaselineLayout = fallback
            }
            clearHistory()
            endDividerDragStateOnly()
        }
    }

    func resetAllLayouts() {
        let freshLayouts = onResetAllLayouts()
        guard !freshLayouts.isEmpty else { return }
        allLayouts = freshLayouts
        let fallback = freshLayouts[0]
        draftLayout = fallback
        savedBaselineLayout = fallback
        pendingUnsavedAction = nil
        pickerResetToken &+= 1
        clearHistory()
        endDividerDragStateOnly()
    }

    func convertToDynamicMosaic() {
        recordDiscreteEdit {
            draftLayout = draftLayout.convertedToMosaic()
        }
        endDividerDragStateOnly()
    }

    // MARK: - Regular Track Editing

    func addTrack(_ axis: TrackAxis) {
        recordDiscreteEdit {
            _ = draftLayout.addTrack(axis: axis)
        }
    }

    func removeTrack(_ axis: TrackAxis) {
        recordDiscreteEdit {
            _ = draftLayout.removeTrack(axis: axis)
        }
    }

    func removeDivider(axis: TrackAxis, at index: Int) {
        recordDiscreteEdit {
            _ = draftLayout.removeDivider(axis: axis, at: index)
        }
        if activeDivider == ActiveDivider(axis: axis, index: index) {
            activeDivider = nil
        }
        if hoveredDivider == ActiveDivider(axis: axis, index: index) {
            hoveredDivider = nil
        }
    }

    func dragDivider(axis: TrackAxis, index: Int, to coordinate: CGFloat, in containerRect: CGRect) {
        beginContinuousEdit()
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
        recordDiscreteEdit {
            let dividers = draftLayout.dividers(for: axis)
            guard dividers.indices.contains(index) else { return }
            _ = draftLayout.moveDivider(axis: axis, at: index, to: dividers[index] + delta)
        }
    }

    // MARK: - Dynamic Mosaic Editing

    func splitMosaicTile(_ leafID: UUID, axis: TrackAxis) {
        recordDiscreteEdit {
            _ = draftLayout.splitMosaicTile(leafID, axis: axis)
        }
    }

    func removeMosaicTile(_ leafID: UUID) {
        recordDiscreteEdit {
            _ = draftLayout.removeMosaicTile(leafID)
        }
    }

    func dragMosaicDivider(_ divider: ResolvedMosaicDivider, to coordinate: CGFloat) {
        beginContinuousEdit()
        let ratio = FrameCalculator.normalizedMosaicRatio(for: coordinate, divider: divider)
        let shiftPressed = NSEvent.modifierFlags.contains(.shift)
        isShiftSnapActive = shiftPressed
        let snapStep: Double? = shiftPressed ? 0.05 : nil
        _ = draftLayout.moveMosaicDivider(divider.id, to: ratio, snapStep: snapStep)
    }

    func nudgeMosaicDivider(_ divider: ResolvedMosaicDivider, delta: Double) {
        recordDiscreteEdit {
            _ = draftLayout.moveMosaicDivider(divider.id, to: divider.ratio + delta)
        }
    }

    func equalize(_ axis: TrackAxis? = nil) {
        recordDiscreteEdit {
            draftLayout.equalize(axis: axis)
        }
    }

    func endDividerDrag() {
        endContinuousEdit()
        endDividerDragStateOnly()
    }

    private func endDividerDragStateOnly() {
        activeDivider = nil
        activeMosaicDividerID = nil
        isShiftSnapActive = false
    }

    func saveCurrentDraftInPlace() {
        endContinuousEdit()
        let saved = preparedLayoutForSave()
        draftLayout = saved
        if let idx = allLayouts.firstIndex(where: { $0.id == saved.id }) {
            allLayouts[idx] = saved
        } else {
            allLayouts.append(saved)
        }
        savedBaselineLayout = saved
        clearHistory()
        onSaveLayoutOnly(saved, targetDisplay)
    }

    func saveAndClose() {
        endContinuousEdit()
        let saved = preparedLayoutForSave()
        draftLayout = saved
        if let idx = allLayouts.firstIndex(where: { $0.id == saved.id }) {
            allLayouts[idx] = saved
        } else {
            allLayouts.append(saved)
        }
        savedBaselineLayout = saved
        clearHistory()
        onSaveAndApply(saved, targetDisplay)
    }

    /// Sanitizes the draft layout for saving. When a built-in Default preset was modified, forks it into
    /// a new Custom layout (`isDefault == false`) so factory Default presets remain intact.
    private func preparedLayoutForSave() -> GridCore.GridLayout {
        var sanitized = sanitizedDraftLayout()
        if savedBaselineLayout.isDefault && hasUnsavedChanges {
            let customName: String
            if sanitized.name == savedBaselineLayout.name {
                customName = uniqueName(startingWith: "\(sanitized.name) Custom")
            } else {
                customName = sanitized.name
            }
            sanitized = GridCore.GridLayout(
                id: UUID(),
                name: customName,
                columnDividers: sanitized.columnDividers,
                rowDividers: sanitized.rowDividers,
                outerMargin: sanitized.outerMargin,
                cellGap: sanitized.cellGap,
                minTrackFraction: sanitized.minTrackFraction,
                mosaicRoot: sanitized.mosaicRoot,
                isDefault: false
            )
        }
        return sanitized
    }

    private func sanitizedDraftLayout() -> GridCore.GridLayout {
        var sanitized = draftLayout
        let trimmed = sanitized.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            sanitized.name = sanitized.isMosaic
                ? "Dynamic \(sanitized.summaryLabel)"
                : "\(sanitized.rowCount) × \(sanitized.columnCount) Grid"
        } else {
            sanitized.name = trimmed
        }
        return sanitized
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

/// Describes a hovered Interactive Grid Editor control and its frame in canvas coordinates for unclipped tooltips.
private struct EditorTooltipTarget: Equatable {
    let sourceID: UUID
    let text: String
    let frame: CGRect
}

/// Reports a control's hover state and canvas-space frame to render crisp, unclipped tooltips
/// even inside borderless floating windows and Liquid Glass containers.
private struct EditorTooltipModifier: ViewModifier {
    let text: String
    let onHoverChange: @MainActor (EditorTooltipTarget?, UUID) -> Void

    @State private var sourceID = UUID()
    @State private var frameInCanvas: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            frameInCanvas = proxy.frame(in: .named("gridEditorCanvas"))
                        }
                        .onChange(of: proxy.frame(in: .named("gridEditorCanvas"))) { _, newFrame in
                            frameInCanvas = newFrame
                        }
                }
            )
            .onHover { hovering in
                if hovering {
                    onHoverChange(
                        EditorTooltipTarget(sourceID: sourceID, text: text, frame: frameInCanvas),
                        sourceID
                    )
                } else {
                    onHoverChange(nil, sourceID)
                }
            }
            .onDisappear {
                onHoverChange(nil, sourceID)
            }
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
    @FocusState private var isEditingLayoutName: Bool
    @State private var showDeleteConfirmation: Bool = false
    @State private var showResetAllGridsConfirmation: Bool = false
    @State private var hoveredTooltip: EditorTooltipTarget?
    @State private var visibleTooltip: EditorTooltipTarget?
    @State private var tooltipTask: Task<Void, Never>?
    @State private var tooltipSize: CGSize = .zero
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

                if let tooltip = visibleTooltip,
                   !viewModel.isDraggingAnyDivider,
                   !showDeleteConfirmation,
                   !showResetAllGridsConfirmation,
                   viewModel.pendingUnsavedAction == nil {
                    editorTooltipBubble(tooltip, in: container)
                        .zIndex(1000)
                }
            }
            .coordinateSpace(name: "gridEditorCanvas")
        }
        .opacity(viewModel.isPresented ? 1 : 0)
        .scaleEffect(reduceMotion || viewModel.isPresented ? 1 : 0.988)
        .animation(appearAnimation, value: viewModel.isPresented)
        .ignoresSafeArea()
        .onChange(of: viewModel.isDraggingAnyDivider) { _, dragging in
            if dragging {
                clearTooltip()
            }
        }
        .onDisappear {
            clearTooltip()
            NSCursor.arrow.set()
        }
        .alert(
            deleteAlertTitle,
            isPresented: $showDeleteConfirmation
        ) {
            Button("Delete", role: .destructive) {
                viewModel.deleteCurrentPreset()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This grid layout will be permanently deleted. Monitors or workspaces using it will revert to the default grid.")
        }
        .alert(
            "Reset All Grids to Defaults?",
            isPresented: $showResetAllGridsConfirmation
        ) {
            Button("Reset All Grids", role: .destructive) {
                viewModel.resetAllLayouts()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove all custom grids, restore all default grids to their factory layouts, and reset monitor and workspace grid assignments.")
        }
        .alert(
            unsavedAlertTitle,
            isPresented: Binding(
                get: { viewModel.pendingUnsavedAction != nil },
                set: { isPresented in
                    if !isPresented {
                        viewModel.cancelPendingAction()
                    }
                }
            ),
            presenting: viewModel.pendingUnsavedAction
        ) { action in
            let summary = viewModel.pendingActionSummary(for: action)
            Button(summary.saveButtonTitle) {
                viewModel.confirmPendingAction(saveFirst: true)
            }
            Button(summary.discardButtonTitle, role: .destructive) {
                viewModel.confirmPendingAction(saveFirst: false)
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelPendingAction()
            }
        } message: { action in
            let summary = viewModel.pendingActionSummary(for: action)
            Text(summary.message)
        }
    }

    private var deleteAlertTitle: String {
        let trimmed = viewModel.draftLayout.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? String(localized: "Delete Grid?", comment: "Delete confirmation alert title when grid name is blank")
            : String(localized: "Delete “\(trimmed)”?", comment: "Delete confirmation alert title with grid name")
    }

    private var unsavedAlertTitle: String {
        let trimmed = viewModel.draftLayout.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? String(localized: "Unsaved Grid Changes", comment: "Unsaved changes alert title when grid name is blank")
            : String(localized: "Unsaved Changes to “\(trimmed)”", comment: "Unsaved changes alert title with grid name")
    }

    private func handleTooltipHover(_ target: EditorTooltipTarget?, sourceID: UUID) {
        if let target {
            hoveredTooltip = target
            tooltipTask?.cancel()
            let delayMs: UInt64 = visibleTooltip == nil ? 320 : 60
            tooltipTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, hoveredTooltip?.sourceID == target.sourceID else { return }
                visibleTooltip = target
            }
        } else if hoveredTooltip?.sourceID == sourceID {
            hoveredTooltip = nil
            tooltipTask?.cancel()
            tooltipTask = nil
            visibleTooltip = nil
        }
    }

    private func clearTooltip() {
        hoveredTooltip = nil
        visibleTooltip = nil
        tooltipTask?.cancel()
        tooltipTask = nil
    }

    private func editorTooltipBubble(_ tooltip: EditorTooltipTarget, in container: CGRect) -> some View {
        let estimatedWidth = tooltipSize.width > 0
            ? tooltipSize.width
            : max(80, CGFloat(tooltip.text.count) * 6.8 + 22)
        let estimatedHeight = tooltipSize.height > 0 ? tooltipSize.height : 26
        let margin: CGFloat = 14
        let halfW = estimatedWidth / 2
        let clampedX = min(
            max(tooltip.frame.midX, container.minX + margin + halfW),
            container.maxX - margin - halfW
        )
        let showAbove = tooltip.frame.minY - estimatedHeight - 10 >= container.minY + margin
        let yPos = showAbove
            ? tooltip.frame.minY - 8 - estimatedHeight / 2
            : tooltip.frame.maxY + 8 + estimatedHeight / 2

        return Text(tooltip.text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        reduceTransparency
                            ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                            : AnyShapeStyle(.regularMaterial)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isHighContrast ? 0.45 : 0.16), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
            )
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { tooltipSize = proxy.size }
                        .onChange(of: proxy.size) { _, newSize in tooltipSize = newSize }
                }
            )
            .position(x: clampedX, y: yPos)
            .allowsHitTesting(false)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visibleTooltip?.sourceID)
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
                                    .modifier(EditorTooltipModifier(
                                        text: String(localized: "Split tile Left / Right", comment: "Grid Editor tooltip"),
                                        onHoverChange: handleTooltipHover
                                    ))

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
                                    .modifier(EditorTooltipModifier(
                                        text: String(localized: "Split tile Top / Bottom", comment: "Grid Editor tooltip"),
                                        onHoverChange: handleTooltipHover
                                    ))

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
                                        .modifier(EditorTooltipModifier(
                                            text: String(localized: "Remove tile & merge with neighbor", comment: "Grid Editor tooltip"),
                                            onHoverChange: handleTooltipHover
                                        ))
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
                .tesserGlassSurface(
                    in: Capsule(style: .continuous),
                    strokeColor: accentColor,
                    strokeWidth: 1.2,
                    shadowOpacity: 0.2,
                    shadowRadius: 8,
                    shadowY: 3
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
        .accessibilityLabel(
            isVerticalLine
                ? String(localized: "Vertical split divider", comment: "Accessibility label for mosaic split divider")
                : String(localized: "Horizontal split divider", comment: "Accessibility label for mosaic split divider")
        )
        .accessibilityValue(
            isVerticalLine
                ? String(localized: "\(divider.firstPercent)% left, \(divider.secondPercent)% right", comment: "Accessibility value for vertical divider percentages")
                : String(localized: "\(divider.firstPercent)% top, \(divider.secondPercent)% bottom", comment: "Accessibility value for horizontal divider percentages")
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
                .tesserGlassSurface(
                    in: Capsule(style: .continuous),
                    strokeColor: accentColor,
                    strokeWidth: 1.2,
                    shadowOpacity: 0.2,
                    shadowRadius: 8,
                    shadowY: 3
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
                .tesserGlassSurface(
                    in: Capsule(style: .continuous),
                    strokeColor: accentColor,
                    strokeWidth: 1.2,
                    shadowOpacity: 0.2,
                    shadowRadius: 8,
                    shadowY: 3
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
        let defaultLayouts = viewModel.defaultLayouts
        let customLayouts = viewModel.customLayouts
        let summaryLabel = viewModel.draftLayout.localizedSummaryLabel

        return VStack(spacing: 12) {
            // Row 1: Mode badge + Preset management + Display switcher + HUD anchor toggle
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: isMosaic ? "rectangle.3.group.fill" : "square.grid.2x2.fill")
                        .foregroundStyle(accentColor)
                    Text(summaryLabel)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    if viewModel.hasUnsavedChanges {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Unsaved changes")
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(accentColor.opacity(0.14))
                )
                .modifier(EditorTooltipModifier(
                    text: viewModel.hasUnsavedChanges
                        ? (isMosaic
                            ? String(localized: "Dynamic Mosaic (\(summaryLabel)) • Unsaved changes", comment: "Grid Editor mode badge tooltip")
                            : String(localized: "Regular Grid (\(summaryLabel)) • Unsaved changes", comment: "Grid Editor mode badge tooltip"))
                        : (isMosaic
                            ? String(localized: "Dynamic Mosaic (\(summaryLabel))", comment: "Grid Editor mode badge tooltip")
                            : String(localized: "Regular Grid (\(summaryLabel))", comment: "Grid Editor mode badge tooltip")),
                    onHoverChange: handleTooltipHover
                ))

                Picker("Preset", selection: Binding(
                    get: { viewModel.draftLayout.id },
                    set: { viewModel.requestSelectPreset(id: $0) }
                )) {
                    if !defaultLayouts.isEmpty {
                        Section("Default") {
                            ForEach(defaultLayouts) { preset in
                                Text("\(preset.name) (\(preset.localizedSummaryLabel))")
                                    .tag(preset.id)
                            }
                        }
                    }
                    if !customLayouts.isEmpty {
                        Section("Custom") {
                            ForEach(customLayouts) { preset in
                                Text("\(preset.name) (\(preset.localizedSummaryLabel))")
                                    .tag(preset.id)
                            }
                        }
                    }
                }
                .id("preset-picker-\(viewModel.pickerResetToken)")
                .labelsHidden()
                .frame(width: 205)
                .modifier(EditorTooltipModifier(
                    text: String(localized: "Select a saved grid layout", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))

                TextField("Layout Name", text: $viewModel.draftLayout.name)
                    .textFieldStyle(.roundedBorder)
                    .focused($isEditingLayoutName)
                    .onExitCommand {
                        isEditingLayoutName = false
                    }
                    .onSubmit {
                        isEditingLayoutName = false
                    }
                    .onChange(of: isEditingLayoutName) { _, isFocused in
                        if isFocused {
                            viewModel.beginContinuousEdit()
                        } else {
                            viewModel.endContinuousEdit()
                        }
                    }
                    .frame(width: 155)
                    .modifier(EditorTooltipModifier(
                        text: String(localized: "Rename the current grid layout", comment: "Grid Editor tooltip"),
                        onHoverChange: handleTooltipHover
                    ))

                Menu {
                    Button("Regular Grid (2 × 4)") {
                        viewModel.requestCreateNewPreset(.regularTwoByFour)
                    }
                    Divider()
                    Section("Dynamic Mosaic") {
                        Button("Focus + Stack (3 tiles)") {
                            viewModel.requestCreateNewPreset(.mosaicFocusAndStack)
                        }
                        Button("Ultrawide Bento (5 tiles)") {
                            viewModel.requestCreateNewPreset(.mosaicUltrawideBento)
                        }
                        Button("Dashboard 1 + 3 (4 tiles)") {
                            viewModel.requestCreateNewPreset(.mosaicDashboard)
                        }
                        Button("Blank Single Tile") {
                            viewModel.requestCreateNewPreset(.mosaicSingleTile)
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuIndicator(.hidden)
                .frame(width: 28)
                .accessibilityLabel("New Layout")
                .modifier(EditorTooltipModifier(
                    text: String(localized: "Create a new Regular or Dynamic Mosaic layout", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))

                Button {
                    viewModel.duplicateCurrentPreset()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .accessibilityLabel("Duplicate Layout")
                .modifier(EditorTooltipModifier(
                    text: String(localized: "Duplicate current layout as a Custom grid", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))

                Button(role: .destructive) {
                    clearTooltip()
                    showDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(!viewModel.canDeleteCurrentLayout)
                .accessibilityLabel("Delete Layout")
                .modifier(EditorTooltipModifier(
                    text: viewModel.canDeleteCurrentLayout
                        ? String(localized: "Delete current layout", comment: "Grid Editor tooltip")
                        : String(localized: "Cannot delete the last remaining layout", comment: "Grid Editor tooltip when delete is disabled"),
                    onHoverChange: handleTooltipHover
                ))

                Button(role: .destructive) {
                    clearTooltip()
                    showResetAllGridsConfirmation = true
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .accessibilityLabel("Reset All Grids to Defaults")
                .modifier(EditorTooltipModifier(
                    text: String(localized: "Reset all grids to factory defaults", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))

                Divider()
                    .frame(height: 18)

                Button {
                    viewModel.undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(!viewModel.canUndo)
                .keyboardShortcut(isEditingLayoutName ? nil : KeyboardShortcut("z", modifiers: .command))
                .accessibilityLabel("Undo")
                .modifier(EditorTooltipModifier(
                    text: viewModel.canUndo
                        ? String(localized: "Undo last edit (⌘Z)", comment: "Grid Editor tooltip")
                        : String(localized: "Nothing to undo", comment: "Grid Editor tooltip when undo is unavailable"),
                    onHoverChange: handleTooltipHover
                ))

                Button {
                    viewModel.redo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .disabled(!viewModel.canRedo)
                .keyboardShortcut(isEditingLayoutName ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
                .accessibilityLabel("Redo")
                .modifier(EditorTooltipModifier(
                    text: viewModel.canRedo
                        ? String(localized: "Redo last undone edit (⇧⌘Z)", comment: "Grid Editor tooltip")
                        : String(localized: "Nothing to redo", comment: "Grid Editor tooltip when redo is unavailable"),
                    onHoverChange: handleTooltipHover
                ))

                if viewModel.displays.count > 1 {
                    Divider()
                        .frame(height: 18)

                    Picker("Display", selection: Binding(
                        get: { viewModel.targetDisplay.id },
                        set: { newID in
                            if let match = viewModel.displays.first(where: { $0.id == newID }) {
                                viewModel.requestSelectDisplay(match)
                            }
                        }
                    )) {
                        ForEach(viewModel.displays) { display in
                            Text(display.disambiguatedName(in: viewModel.displays)).tag(display.id)
                        }
                    }
                    .id("display-picker-\(viewModel.pickerResetToken)")
                    .labelsHidden()
                    .frame(width: 150)
                    .modifier(EditorTooltipModifier(
                        text: String(localized: "Switch target monitor", comment: "Grid Editor tooltip"),
                        onHoverChange: handleTooltipHover
                    ))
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
                        .modifier(EditorTooltipModifier(
                            text: String(localized: "Target workspace: \(workspaceLabel)", comment: "Grid Editor tooltip"),
                            onHoverChange: handleTooltipHover
                        ))
                }

                Divider()
                    .frame(height: 18)

                Button {
                    clearTooltip()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.85)) {
                        viewModel.hudAtTop.toggle()
                    }
                } label: {
                    Image(systemName: viewModel.hudAtTop ? "arrow.down.to.line" : "arrow.up.to.line")
                }
                .accessibilityLabel(
                    viewModel.hudAtTop
                        ? String(localized: "Move Toolbar to Bottom", comment: "Accessibility label for HUD position toggle")
                        : String(localized: "Move Toolbar to Top", comment: "Accessibility label for HUD position toggle")
                )
                .modifier(EditorTooltipModifier(
                    text: viewModel.hudAtTop
                        ? String(localized: "Move toolbar to bottom of screen", comment: "Grid Editor tooltip")
                        : String(localized: "Move toolbar to top of screen", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))
            }

            Divider()

            // Row 2: Mode-specific controls + Window Gap + Screen Margin + Save/Cancel
            HStack(spacing: 12) {
                if isMosaic {
                    Label("Dynamic Mosaic", systemImage: "rectangle.3.group")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .modifier(EditorTooltipModifier(
                            text: String(localized: "Split or merge individual tiles independently", comment: "Grid Editor tooltip"),
                            onHoverChange: handleTooltipHover
                        ))

                    Button("Equalize Splits") {
                        viewModel.equalize()
                    }
                    .modifier(EditorTooltipModifier(
                        text: String(localized: "Rebalance split ratios proportionally across tiles", comment: "Grid Editor tooltip"),
                        onHoverChange: handleTooltipHover
                    ))
                } else {
                    trackStepper(
                        axis: .column,
                        count: viewModel.draftLayout.columnCount,
                        onDecrement: { viewModel.removeTrack(.column) },
                        onIncrement: { viewModel.addTrack(.column) }
                    )

                    trackStepper(
                        axis: .row,
                        count: viewModel.draftLayout.rowCount,
                        onDecrement: { viewModel.removeTrack(.row) },
                        onIncrement: { viewModel.addTrack(.row) }
                    )

                    Button("Equalize") {
                        viewModel.equalize()
                    }
                    .modifier(EditorTooltipModifier(
                        text: String(localized: "Reset all columns and rows to equal widths and heights", comment: "Grid Editor tooltip"),
                        onHoverChange: handleTooltipHover
                    ))

                    Button("Make Dynamic") {
                        viewModel.convertToDynamicMosaic()
                    }
                    .modifier(EditorTooltipModifier(
                        text: String(localized: "Convert into a Dynamic Mosaic to split or merge individual tiles", comment: "Grid Editor tooltip"),
                        onHoverChange: handleTooltipHover
                    ))
                }

                Divider()
                    .frame(height: 20)

                HStack(spacing: 6) {
                    Text("Window Gap")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(
                        value: $viewModel.draftLayout.cellGap,
                        in: 0...48,
                        step: 2,
                        onEditingChanged: { editing in
                            if editing {
                                viewModel.beginContinuousEdit()
                            } else {
                                viewModel.endContinuousEdit()
                            }
                        }
                    ) {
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
                .modifier(EditorTooltipModifier(
                    text: String(localized: "Space between adjacent snapped windows", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))

                HStack(spacing: 6) {
                    Text("Screen Margin")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(
                        value: $viewModel.draftLayout.outerMargin,
                        in: 0...48,
                        step: 2,
                        onEditingChanged: { editing in
                            if editing {
                                viewModel.beginContinuousEdit()
                            } else {
                                viewModel.endContinuousEdit()
                            }
                        }
                    ) {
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
                .modifier(EditorTooltipModifier(
                    text: String(localized: "Margin between the grid and screen edges", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))

                Divider()
                    .frame(height: 20)

                Button("Cancel") {
                    clearTooltip()
                    viewModel.requestCancel()
                }
                .keyboardShortcut(isEditingLayoutName ? nil : KeyboardShortcut(.escape, modifiers: []))
                .modifier(EditorTooltipModifier(
                    text: viewModel.hasUnsavedChanges
                        ? String(localized: "Close editor (prompts to save or discard changes, Esc)", comment: "Grid Editor tooltip")
                        : String(localized: "Close editor (Esc)", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))

                Button("Save & Apply") {
                    viewModel.saveAndClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .modifier(EditorTooltipModifier(
                    text: viewModel.savedBaselineLayout.isDefault && viewModel.hasUnsavedChanges
                        ? String(localized: "Save as a new Custom grid and apply (⌘↩)", comment: "Grid Editor tooltip")
                        : String(localized: "Save changes and apply this grid (⌘↩)", comment: "Grid Editor tooltip"),
                    onHoverChange: handleTooltipHover
                ))
            }

            Text(
                isMosaic
                    ? String(localized: "Split/merge tiles via buttons • Drag or Tab + Arrow keys on dividers • ⌘Z undo • ⇧⌘Z redo • ⌘↩ save", comment: "Grid Editor bottom keyboard instructions for Dynamic Mosaic")
                    : String(localized: "Drag or Tab + Arrow keys on dividers • Hold ⇧ for 5% snap • ⌘Z undo • ⇧⌘Z redo • ⌘↩ save", comment: "Grid Editor bottom keyboard instructions for Regular Grid")
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .tesserGlassSurface(
            in: RoundedRectangle(cornerRadius: 18, style: .continuous),
            strokeColor: cellStrokeColor,
            strokeWidth: isHighContrast ? 1.75 : 1,
            shadowOpacity: 0.28,
            shadowRadius: 22,
            shadowY: 10
        )
    }

    private func trackStepper(
        axis: TrackAxis,
        count: Int,
        onDecrement: @escaping () -> Void,
        onIncrement: @escaping () -> Void
    ) -> some View {
        let label = axis == .column
            ? String(localized: "Columns", comment: "Grid Editor column count stepper label")
            : String(localized: "Rows", comment: "Grid Editor row count stepper label")
        let decreaseA11y = axis == .column
            ? String(localized: "Decrease Columns", comment: "Accessibility label for remove column button")
            : String(localized: "Decrease Rows", comment: "Accessibility label for remove row button")
        let increaseA11y = axis == .column
            ? String(localized: "Increase Columns", comment: "Accessibility label for add column button")
            : String(localized: "Increase Rows", comment: "Accessibility label for add row button")
        let removeTooltip = axis == .column
            ? (count <= 1
                ? String(localized: "Minimum 1 column", comment: "Grid Editor tooltip")
                : String(localized: "Remove column", comment: "Grid Editor tooltip"))
            : (count <= 1
                ? String(localized: "Minimum 1 row", comment: "Grid Editor tooltip")
                : String(localized: "Remove row", comment: "Grid Editor tooltip"))
        let addTooltip = axis == .column
            ? String(localized: "Add column", comment: "Grid Editor tooltip")
            : String(localized: "Add row", comment: "Grid Editor tooltip")
        let countA11y = axis == .column
            ? String(localized: "\(count) columns", comment: "Accessibility label for column count")
            : String(localized: "\(count) rows", comment: "Accessibility label for row count")

        return HStack(spacing: 6) {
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
            .accessibilityLabel(decreaseA11y)
            .modifier(EditorTooltipModifier(
                text: removeTooltip,
                onHoverChange: handleTooltipHover
            ))

            Text("\(count)")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .contentTransition(.numericText())
                .frame(minWidth: 18)
                .accessibilityLabel(countA11y)

            Button {
                onIncrement()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 14, height: 14)
            }
            .accessibilityLabel(increaseA11y)
            .modifier(EditorTooltipModifier(
                text: addTooltip,
                onHoverChange: handleTooltipHover
            ))
        }
    }
}
