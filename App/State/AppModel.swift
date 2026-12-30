import AppKit
import CoreGraphics
import Foundation
import GridCore
import Observation
import OSLog

/// Controls whether a grid assignment targets the active macOS Space, a specific Space, or the monitor default.
enum LayoutAssignmentScope: Equatable {
    case activeWorkspace
    case workspace(spaceID: String)
    case displayDefault
}

@MainActor
@Observable
final class AppModel {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tessergrid.app",
        category: "AppModel"
    )

    private let store: PresetStore
    let displayManager: DisplayManager
    let spaceManager: SpaceManager
    let windowManager: WindowManager
    let updateChecker: UpdateChecker
    private let overlayController: OverlayWindowController
    private let editorController: GridEditorController
    private let settingsController: SettingsWindowController
    private let hotkeyManager: HotkeyManager
    private var dragMonitor: DragMonitor?

    private(set) var state: WorkspaceState
    private(set) var excludedBundleIDs: Set<String> = []
    private(set) var hasAccessibilityAccess: Bool
    private(set) var isDragMonitorActive: Bool = false
    private(set) var isGridEditorOpen: Bool = false
    private(set) var launchAtLoginError: String?
    private(set) var cachedActiveDisplayID: String?
    private(set) var failedShortcutActions: Set<ShortcutAction> = []
    private(set) var failedWorkspaceShortcutIDs: Set<UUID> = []
    private(set) var failedWorkspaceMoveShortcutIDs: Set<UUID> = []
    private(set) var failedSpaceShortcutIDs: Set<String> = []
    private(set) var failedSpaceMoveShortcutIDs: Set<String> = []
    private var hasPresentedOnboarding: Bool = false
    /// Maps a factory Default layout ID to its forked Custom layout ID during an active linked-resize drag.
    private var activeLinkedResizeForkMap: [UUID: UUID] = [:]
    @ObservationIgnored
    private nonisolated(unsafe) var persistDebounceTask: Task<Void, Never>?
    @ObservationIgnored
    private var hasPendingDeferredPersist: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var willTerminateObserver: NSObjectProtocol?

    @ObservationIgnored
    private nonisolated(unsafe) var automaticTilingTask: Task<Void, Never>?
    @ObservationIgnored
    private var automaticMembership: [String: AutomaticMembership] = [:]

    var automaticTiling: Bool {
        get { state.settings.automaticTiling }
        set {
            guard automaticTiling != newValue else { return }
            state.settings.automaticTiling = newValue
            persist()
            syncObservedWindowRules()
        }
    }

    var isPaused: Bool {
        get { state.settings.isPaused }
        set {
            guard state.settings.isPaused != newValue else { return }
            state.settings.isPaused = newValue
            if newValue {
                cancelAllFocusTasks()
                overlayController.dismissQuickSnapPicker(invokeCancel: false)
            }
            persist()
            hotkeyManager.setAppPaused(newValue)
            syncFailedShortcutState()
            syncDragMonitorState()
            syncObservedWindowRules()
        }
    }

    var isDragToSnapEnabled: Bool {
        get { state.settings.enableDragToSnap }
        set {
            state.settings.enableDragToSnap = newValue
            persist()
            syncDragMonitorState()
        }
    }

    var restoreSizeOnUnsnap: Bool {
        get { state.settings.restoreSizeOnUnsnap }
        set {
            state.settings.restoreSizeOnUnsnap = newValue
            persist()
            syncDragMonitorState()
        }
    }

    var enableEdgeSnapping: Bool {
        get { state.settings.enableEdgeSnapping }
        set {
            state.settings.enableEdgeSnapping = newValue
            persist()
        }
    }

    var dragActivationDelayMs: Int {
        get { state.settings.dragActivationDelayMs }
        set {
            setDragActivationDelayMs(newValue, deferPersist: false)
        }
    }

    func setDragActivationDelayMs(_ value: Int, deferPersist: Bool = false) {
        let clamped = min(max(value, 0), 500)
        guard state.settings.dragActivationDelayMs != clamped else { return }
        state.settings.dragActivationDelayMs = clamped
        persist(deferred: deferPersist)
    }

    var showVisualFeedback: Bool {
        get { state.settings.showVisualFeedback }
        set {
            state.settings.showVisualFeedback = newValue
            persist()
        }
    }

    var overlayOpacity: Double {
        get { state.settings.overlayOpacity }
        set {
            setOverlayOpacity(newValue, deferPersist: false)
        }
    }

    func setOverlayOpacity(_ value: Double, deferPersist: Bool = false) {
        let clamped = value.isFinite ? min(max(value, 0.4), 1.0) : 1.0
        guard abs(state.settings.overlayOpacity - clamped) > 0.0001 else { return }
        state.settings.overlayOpacity = clamped
        persist(deferred: deferPersist)
    }

    var autoRealignOnDisplayChange: Bool {
        get { state.settings.autoRealignOnDisplayChange }
        set {
            state.settings.autoRealignOnDisplayChange = newValue
            persist()
        }
    }

    var checkForUpdatesAutomatically: Bool {
        get { state.settings.checkForUpdatesAutomatically }
        set {
            state.settings.checkForUpdatesAutomatically = newValue
            persist()
            if newValue {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.updateChecker.checkAutomaticallyIfDue(enabled: true)
                }
            }
        }
    }

    var followWindowToDesktop: Bool {
        get { state.settings.followWindowToDesktop }
        set {
            state.settings.followWindowToDesktop = newValue
            persist()
        }
    }

    var realignWindowOnDesktopMove: Bool {
        get { state.settings.realignWindowOnDesktopMove }
        set {
            state.settings.realignWindowOnDesktopMove = newValue
            persist()
        }
    }

    @ObservationIgnored
    private nonisolated(unsafe) var permissionPollTask: Task<Void, Never>?

    init(
        store: PresetStore = .default(),
        displayManager: DisplayManager = DisplayManager(),
        spaceManager: SpaceManager = SpaceManager(),
        windowManager: WindowManager = WindowManager(),
        updateChecker: UpdateChecker = UpdateChecker(),
        overlayController: OverlayWindowController = OverlayWindowController(),
        editorController: GridEditorController = GridEditorController(),
        settingsController: SettingsWindowController = SettingsWindowController(),
        hotkeyManager: HotkeyManager = HotkeyManager(),
        enableOnboardingPrompt: Bool = true
    ) {
        self.store = store
        self.displayManager = displayManager
        self.spaceManager = spaceManager
        self.windowManager = windowManager
        self.updateChecker = updateChecker
        self.overlayController = overlayController
        self.editorController = editorController
        self.settingsController = settingsController
        self.hotkeyManager = hotkeyManager

        do {
            self.state = try store.load()
        } catch {
            let backupURL = store.backupCorruptFile()
            Self.logger.error(
                "Failed to load persisted state (\(error.localizedDescription, privacy: .public)); backed up to \(backupURL?.lastPathComponent ?? "none", privacy: .public) and loaded defaults."
            )
            self.state = .initialDefault()
        }

        self.hasAccessibilityAccess = AccessibilityPermissions.isTrusted
        self.cachedActiveDisplayID = displayManager.primaryDisplay?.id
        self.excludedBundleIDs = Set(self.state.settings.excludedBundleIdentifiers)

        self.willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingPersist()
            }
        }

        // Sync Launch at Login flag with actual system state on startup
        self.state.settings.launchAtLogin = LaunchAtLoginManager.isEnabled

        self.displayManager.onDisplaysChanged = { [weak self] in
            guard let self else { return }
            self.spaceManager.refresh()
            self.refreshCachedActiveDisplay()
            self.editorController.updateDisplays(self.displayManager.displays)
            self.resetAutomaticMembership()
            if self.state.settings.autoRealignOnDisplayChange
                && !self.state.settings.isPaused
                && self.hasAccessibilityAccess {
                for display in self.displayManager.displays {
                    let spaceID = self.activeSpaceID(forDisplayID: display.id)
                    let layout = self.activeLayout(forDisplayID: display.id)
                    self.windowManager.realignAllTrackedWindows(
                        on: display,
                        spaceID: spaceID,
                        layout: layout,
                        excludingBundleIDs: self.excludedBundleIDs
                    )
                }
            }
        }

        self.spaceManager.onActiveSpaceChanged = { [weak self] in
            guard let self else { return }
            self.resetAutomaticMembership()
            self.refreshCachedActiveDisplay()
        }

        self.windowManager.onExternalAppActivated = { [weak self] in
            self?.refreshCachedActiveDisplay()
        }

        self.windowManager.onWindowCandidateForRule = { [weak self] window in
            _ = self?.applyMatchingRule(to: window)
        }

        self.dragMonitor = DragMonitor(
            displayManager: displayManager,
            windowManager: windowManager,
            overlayController: overlayController
        ) { [weak self] in
            guard let self else {
                return DragMonitorConfiguration(
                    isEnabled: false,
                    settings: AppSettings(),
                    layoutForDisplay: { _ in .defaultTwoByFour() },
                    activeSpaceIDForDisplay: { _ in nil },
                    activeSpaceNameForDisplay: { _ in nil },
                    onLiveLayoutUpdated: { _, _, _, _ in }
                )
            }
            return DragMonitorConfiguration(
                isEnabled: self.isDragToSnapEnabled && !self.isGridEditorOpen && !self.state.settings.isPaused,
                settings: self.state.settings,
                excludedBundleIDs: self.excludedBundleIDs,
                layoutForDisplay: { [weak self] displayID in
                    self?.activeLayout(forDisplayID: displayID) ?? .defaultTwoByFour()
                },
                activeSpaceIDForDisplay: { [weak self] displayID in
                    self?.activeSpaceID(forDisplayID: displayID)
                },
                activeSpaceNameForDisplay: { [weak self] displayID in
                    self?.activeWorkspaceDisplayName(forDisplayID: displayID)
                },
                onLiveLayoutUpdated: { [weak self] updatedLayout, display, spaceID, shouldPersist in
                    guard let self, !self.state.settings.lockGridLayout, !self.state.settings.isPaused else { return }
                    let targetLayout: GridLayout
                    if updatedLayout.isDefault {
                        let forkID = self.activeLinkedResizeForkMap[updatedLayout.id] ?? UUID()
                        self.activeLinkedResizeForkMap[updatedLayout.id] = forkID
                        let existingFork = self.state.layouts.first(where: { $0.id == forkID })
                        let forkName = existingFork?.name
                            ?? self.state.uniqueLayoutName(startingWith: "\(updatedLayout.name) Custom")
                        targetLayout = GridLayout(
                            id: forkID,
                            name: forkName,
                            columnDividers: updatedLayout.columnDividers,
                            rowDividers: updatedLayout.rowDividers,
                            outerMargin: updatedLayout.outerMargin,
                            cellGap: updatedLayout.cellGap,
                            minTrackFraction: updatedLayout.minTrackFraction,
                            mosaicRoot: updatedLayout.mosaicRoot,
                            isDefault: false
                        )
                    } else {
                        targetLayout = updatedLayout
                    }
                    self.state.upsertLayout(targetLayout)
                    self.state.assign(layoutID: targetLayout.id, toDisplayID: display.id, spaceID: spaceID)
                    if shouldPersist {
                        self.activeLinkedResizeForkMap.removeValue(forKey: updatedLayout.id)
                        self.persist()
                    }
                }
            )
        }

        self.hotkeyManager.onAction = { [weak self] action in
            self?.handleShortcutAction(action)
        }
        self.hotkeyManager.onWorkspaceShortcut = { [weak self] workspaceID in
            self?.activateLogicalWorkspace(id: workspaceID, showFeedback: true)
        }
        self.hotkeyManager.onWorkspaceMoveShortcut = { [weak self] workspaceID in
            self?.sendFrontWindowAppToLogicalWorkspace(id: workspaceID, showFeedback: true)
        }
        self.hotkeyManager.onSpaceShortcut = { [weak self] spaceID in
            self?.switchToDesktopSpace(id: spaceID, showFeedback: true)
        }
        self.hotkeyManager.onSpaceMoveShortcut = { [weak self] spaceID in
            self?.moveFrontWindowToDesktopSpace(id: spaceID, showFeedback: true)
        }
        self.hotkeyManager.setAppPaused(self.state.settings.isPaused)
        self.registerAllHotkeys()

        if hasAccessibilityAccess {
            syncDragMonitorState()
            syncObservedWindowRules()
        } else {
            startPermissionPolling()
            if enableOnboardingPrompt {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    self?.presentOnboardingIfNeeded()
                }
            }
        }

        if self.state.settings.checkForUpdatesAutomatically {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.state.settings.checkForUpdatesAutomatically else { return }
                await self.updateChecker.checkAutomaticallyIfDue(enabled: true)
            }
        }
    }

    /// Opens Settings → General once on startup if Accessibility permission is not yet granted,
    /// so first-time users immediately see setup instructions instead of a silent menu bar icon.
    func presentOnboardingIfNeeded() {
        guard !hasPresentedOnboarding, !hasAccessibilityAccess else { return }
        hasPresentedOnboarding = true
        openSettings(initialTab: .general)
    }

    deinit {
        automaticTilingTask?.cancel()
        permissionPollTask?.cancel()
        persistDebounceTask?.cancel()
        if let willTerminateObserver {
            NotificationCenter.default.removeObserver(willTerminateObserver)
        }
    }

    // MARK: - Active Context

    var layouts: [GridLayout] {
        state.layouts
    }

    var defaultLayouts: [GridLayout] {
        state.layouts.filter(\.isDefault)
    }

    var customLayouts: [GridLayout] {
        state.layouts.filter { !$0.isDefault }
    }

    var hasUnsavedGridEditorChanges: Bool {
        editorController.hasUnsavedChanges
    }

    var unsavedGridEditorLayoutName: String? {
        editorController.unsavedLayoutName
    }

    var displays: [DisplayInfo] {
        displayManager.displays
    }

    /// Display hosting the currently focused external window (cached to avoid AX IPC during SwiftUI `body`).
    var activeDisplay: DisplayInfo? {
        if let cachedID = cachedActiveDisplayID,
           let match = displayManager.displays.first(where: { $0.id == cachedID }) {
            return match
        }
        return displayManager.primaryDisplay
    }

    /// Updates `cachedActiveDisplayID` only when the value actually changes to avoid redundant `@Observable` invalidations.
    private func setCachedActiveDisplayID(_ newID: String?) {
        if cachedActiveDisplayID != newID {
            cachedActiveDisplayID = newID
        }
    }

    /// Queries Accessibility live for the display currently hosting the focused external window.
    private func liveActiveDisplay() -> DisplayInfo? {
        if let window = frontmostWindow(),
           let frame = windowManager.frame(of: window),
           let display = displayManager.display(forAXWindowFrame: frame) {
            setCachedActiveDisplayID(display.id)
            return display
        }
        let fallback = displayManager.primaryDisplay
        setCachedActiveDisplayID(fallback?.id)
        return fallback
    }

    func refreshCachedActiveDisplay() {
        guard hasAccessibilityAccess else {
            setCachedActiveDisplayID(displayManager.primaryDisplay?.id)
            return
        }
        _ = liveActiveDisplay()
    }

    var activeDisplayID: String {
        activeDisplay?.id ?? "primary"
    }

    var activeSpace: SpaceInfo? {
        spaceManager.activeSpace(forDisplayID: activeDisplayID)
    }

    var activeSpaceID: String? {
        activeSpace?.id
    }

    var logicalWorkspaces: [LogicalWorkspace] {
        state.logicalWorkspaces
    }

    var windowRules: [WindowRule] {
        state.windowRules
    }

    var activeLogicalWorkspace: LogicalWorkspace? {
        guard let activeID = state.activeLogicalWorkspaceID else { return nil }
        return state.logicalWorkspaces.first(where: { $0.id == activeID })
    }

    var showWorkspaceNameInMenuBar: Bool {
        get { state.settings.showWorkspaceNameInMenuBar }
        set {
            state.settings.showWorkspaceNameInMenuBar = newValue
            persist()
        }
    }

    /// Returns the user's custom name for `space` if set, otherwise its numbered default (`Desktop N`).
    func displayName(for space: SpaceInfo) -> String {
        state.customName(forSpaceID: space.id) ?? space.displayName
    }

    func customSpaceName(forSpaceID spaceID: String) -> String {
        state.customName(forSpaceID: spaceID) ?? ""
    }

    func setCustomSpaceName(_ name: String, forSpaceID spaceID: String) {
        state.setCustomName(name, forSpaceID: spaceID)
        persist()
    }

    func shortcutBinding(forSpaceID spaceID: String) -> ShortcutBinding? {
        state.shortcut(forSpaceID: spaceID)
    }

    func setShortcut(_ binding: ShortcutBinding?, forSpaceID spaceID: String) {
        if let binding {
            removeDuplicateShortcut(
                binding,
                excludingAction: nil,
                excludingWorkspaceID: nil,
                excludingWorkspaceMoveID: nil,
                excludingSpaceID: spaceID,
                excludingSpaceMoveID: nil
            )
        }
        state.setShortcut(binding, forSpaceID: spaceID)
        persist()
        registerAllHotkeys()
    }

    func moveShortcutBinding(forSpaceID spaceID: String) -> ShortcutBinding? {
        state.moveShortcut(forSpaceID: spaceID)
    }

    func setMoveShortcut(_ binding: ShortcutBinding?, forSpaceID spaceID: String) {
        if let binding {
            removeDuplicateShortcut(
                binding,
                excludingAction: nil,
                excludingWorkspaceID: nil,
                excludingWorkspaceMoveID: nil,
                excludingSpaceID: nil,
                excludingSpaceMoveID: spaceID
            )
        }
        state.setMoveShortcut(binding, forSpaceID: spaceID)
        persist()
        registerAllHotkeys()
    }

    /// Returns sorted global Desktop numbers among `spaces` that have a TesserGrid switch or move shortcut assigned
    /// while macOS's built-in "Switch to Desktop N" Mission Control shortcut is currently disabled.
    func desktopNumbersNeedingMissionControlShortcut(in spaces: [SpaceInfo]) -> [Int] {
        spaceManager.desktopNumbersNeedingMissionControlShortcut(in: spaces) { space in
            state.shortcut(forSpaceID: space.id) != nil || state.moveShortcut(forSpaceID: space.id) != nil
        }
    }

    func openMissionControlKeyboardShortcuts() {
        let urls = [
            "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts"
        ]
        for raw in urls {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    /// Switches macOS to the Desktop Space identified by `spaceID` (clearing any active App Workspace
    /// so the Menu Bar reflects the destination Desktop).
    func switchToDesktopSpace(id spaceID: String, showFeedback: Bool = true) {
        guard ensureAccessibility() else { return }

        if state.activeLogicalWorkspaceID != nil {
            state.activeLogicalWorkspaceID = nil
            persist()
        }

        let currentFocusDisplay = liveActiveDisplay()
        let outcome = spaceManager.switchToSpace(
            withID: spaceID,
            activeDisplayID: currentFocusDisplay?.id,
            displayCount: displayManager.displays.count
        )

        guard showFeedback else { return }
        let targetSpace = spaceManager.space(withID: spaceID)
        let targetDisplay = targetSpace.flatMap { space in
            displayManager.displays.first { $0.id.uppercased() == space.displayID.uppercased() }
        } ?? currentFocusDisplay ?? displayManager.primaryDisplay

        guard let targetDisplay else { return }
        let desktopTitle = targetSpace.map { displayName(for: $0) }
            ?? String(localized: "Desktop", comment: "Fallback macOS Space name")

        switch outcome {
        case .switchedDirectly, .steppedSpaces:
            if state.settings.showVisualFeedback {
                let layout = state.layout(forDisplayID: targetDisplay.id, spaceID: spaceID)
                overlayController.flashToast(
                    on: targetDisplay,
                    title: desktopTitle,
                    subtitle: layout.name
                )
            }
        case .alreadyActive:
            if state.settings.showVisualFeedback {
                overlayController.flashToast(
                    on: targetDisplay,
                    title: desktopTitle,
                    subtitle: String(localized: "Already active", comment: "Toast subtitle when switching to the currently active Desktop")
                )
            }
        case .needsMissionControlShortcut(let globalIndex):
            overlayController.flashToast(
                on: targetDisplay,
                title: String(localized: "Enable “Switch to Desktop \(globalIndex)”", comment: "Toast prompting user to enable macOS Mission Control Desktop shortcut"),
                subtitle: String(localized: "System Settings → Keyboard → Keyboard Shortcuts → Mission Control", comment: "macOS System Settings path for Mission Control shortcuts")
            )
        case .spaceNotFound:
            break
        }
    }

    /// Moves the currently focused external window to the macOS Desktop Space identified by `spaceID`.
    /// Respects `followWindowToDesktop` and `realignWindowOnDesktopMove`, showing a Liquid Glass toast HUD.
    func moveFrontWindowToDesktopSpace(id spaceID: String, showFeedback: Bool = true) {
        guard ensureAccessibility(), !state.settings.isPaused else { return }
        dragMonitor?.cancelPendingSettle()

        guard let window = frontmostWindow(),
              let currentFrame = windowManager.frame(of: window),
              let sourceDisplay = displayManager.display(forAXWindowFrame: currentFrame) ?? displayManager.primaryDisplay else {
            return
        }

        spaceManager.refresh()
        guard let targetSpace = spaceManager.space(withID: spaceID) else { return }

        let targetDisplay = displayManager.displays.first {
            $0.id.uppercased() == targetSpace.displayID.uppercased()
        } ?? sourceDisplay

        let sourceSpaceID = activeSpaceID(forDisplayID: sourceDisplay.id)
        let sourceLayout = state.layout(forDisplayID: sourceDisplay.id, spaceID: sourceSpaceID)
        let sourceTarget = FrameCalculator.nearestTarget(
            for: currentFrame,
            in: sourceLayout,
            containerRect: sourceDisplay.visibleFrameAX
        )
        let windowID = windowManager.cgWindowID(for: window)
        let desktopTitle = displayName(for: targetSpace)
        let followWindow = state.settings.followWindowToDesktop
        let realignOnDestination = state.settings.realignWindowOnDesktopMove

        spaceManager.moveWindow(
            windowID: windowID,
            windowFrame: currentFrame,
            toSpaceID: spaceID,
            activeDisplayID: sourceDisplay.id,
            displayCount: displayManager.displays.count,
            followWindow: followWindow,
            onSyntheticDragStateChanged: { [weak self] active in
                self?.dragMonitor?.isSyntheticDragInProgress = active
            },
            onCompleted: { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .alreadyOnTargetSpace:
                    if showFeedback && self.state.settings.showVisualFeedback {
                        self.overlayController.flashToast(
                            on: targetDisplay,
                            title: desktopTitle,
                            subtitle: String(localized: "Window is already on \(desktopTitle)", comment: "Toast subtitle when moving a window to its current Desktop")
                        )
                    }
                case .movedDirectly(let followed), .movedViaDragAndSwitch(let followed):
                    let destLayout = self.state.layout(forDisplayID: targetDisplay.id, spaceID: spaceID)
                    if realignOnDestination {
                        let destinationTarget: SnapTarget
                        if sourceLayout.kind == destLayout.kind {
                            destinationTarget = destLayout.clamped(sourceTarget)
                        } else {
                            let projected = sourceDisplay.id == targetDisplay.id
                                ? currentFrame
                                : Self.projectFrame(
                                    currentFrame,
                                    from: sourceDisplay.visibleFrameAX,
                                    to: targetDisplay.visibleFrameAX
                                )
                            destinationTarget = FrameCalculator.nearestTarget(
                                for: projected,
                                in: destLayout,
                                containerRect: targetDisplay.visibleFrameAX
                            )
                        }
                        _ = self.windowManager.snap(
                            window,
                            to: destinationTarget,
                            in: destLayout,
                            on: targetDisplay,
                            spaceID: spaceID,
                            overrideUndoFrame: currentFrame
                        )
                    } else if sourceDisplay.id != targetDisplay.id {
                        let dstBounds = targetDisplay.visibleFrameAX
                        let projected = Self.projectFrame(
                            currentFrame,
                            from: sourceDisplay.visibleFrameAX,
                            to: dstBounds
                        )
                        let clampedWidth = min(currentFrame.width, max(1, dstBounds.width))
                        let clampedHeight = min(currentFrame.height, max(1, dstBounds.height))
                        let originX = min(max(projected.minX, dstBounds.minX), max(dstBounds.minX, dstBounds.maxX - clampedWidth))
                        let originY = min(max(projected.minY, dstBounds.minY), max(dstBounds.minY, dstBounds.maxY - clampedHeight))
                        let movedFrame = CGRect(x: originX.rounded(), y: originY.rounded(), width: clampedWidth, height: clampedHeight)
                        _ = self.windowManager.setFrame(
                            movedFrame,
                            for: window,
                            recordUndo: true,
                            overrideUndoFrame: currentFrame,
                            constrainingTo: dstBounds
                        )
                        self.windowManager.updateTrackedSpace(
                            for: window,
                            displayID: targetDisplay.id,
                            spaceID: spaceID
                        )
                    } else {
                        self.windowManager.updateTrackedSpace(
                            for: window,
                            displayID: targetDisplay.id,
                            spaceID: spaceID
                        )
                    }

                    if followed {
                        self.setCachedActiveDisplayID(targetDisplay.id)
                    }

                    if showFeedback && self.state.settings.showVisualFeedback {
                        let toastDisplay = followed ? targetDisplay : sourceDisplay
                        let subtitle = realignOnDestination ? destLayout.name : (window.appName ?? "")
                        self.overlayController.flashToast(
                            on: toastDisplay,
                            title: String(localized: "Moved to \(desktopTitle)", comment: "Toast title after moving a window to another Desktop"),
                            subtitle: subtitle
                        )
                    }
                case .needsMissionControlShortcut(let globalIndex):
                    if showFeedback {
                        self.overlayController.flashToast(
                            on: sourceDisplay,
                            title: String(localized: "Enable “Switch to Desktop \(globalIndex)”", comment: "Toast prompting user to enable macOS Mission Control Desktop shortcut"),
                            subtitle: String(localized: "System Settings → Keyboard → Keyboard Shortcuts → Mission Control", comment: "macOS System Settings path for Mission Control shortcuts")
                        )
                    }
                case .spaceNotFound, .failed:
                    break
                }
            }
        )
    }

    /// Moves the frontmost window to the next (`step = +1`) or previous (`step = -1`) Desktop on its display.
    func moveFrontWindowToAdjacentDesktop(step: Int, showFeedback: Bool = true) {
        guard ensureAccessibility(), !state.settings.isPaused else { return }
        guard let window = frontmostWindow(),
              let frame = windowManager.frame(of: window),
              let display = displayManager.display(forAXWindowFrame: frame) ?? displayManager.primaryDisplay else {
            return
        }
        spaceManager.refresh()
        let currentSpaceID = activeSpaceID(forDisplayID: display.id)
        guard let nextSpace = spaceManager.adjacentUserSpace(
            fromSpaceID: currentSpaceID,
            onDisplayID: display.id,
            step: step
        ) else {
            return
        }
        moveFrontWindowToDesktopSpace(id: nextSpace.id, showFeedback: showFeedback)
    }

    /// Pins/moves the focused window's application into the chosen App Workspace (removing it from the
    /// currently active App Workspace if different, and hiding it immediately when active focus mode hides others).
    @discardableResult
    func sendFrontWindowAppToLogicalWorkspace(
        id workspaceID: UUID,
        bundleIDOverride: String? = nil,
        appNameOverride: String? = nil,
        showFeedback: Bool = true
    ) -> Bool {
        guard !state.settings.isPaused else { return false }
        guard var targetWorkspace = state.logicalWorkspaces.first(where: { $0.id == workspaceID }) else {
            return false
        }

        let resolvedBundleID: String?
        let resolvedAppName: String?
        if let bundleIDOverride {
            resolvedBundleID = bundleIDOverride
            resolvedAppName = appNameOverride ?? bundleIDOverride
        } else if let window = frontmostWindow() {
            resolvedBundleID = window.bundleIdentifier
            resolvedAppName = window.appName
        } else if let lastApp = windowManager.lastExternalApplication, !lastApp.isTerminated {
            resolvedBundleID = lastApp.bundleIdentifier
            resolvedAppName = lastApp.localizedName
        } else {
            resolvedBundleID = nil
            resolvedAppName = nil
        }

        guard let bundleID = resolvedBundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier,
              !excludedBundleIDs.contains(bundleID) else {
            return false
        }

        if !targetWorkspace.assignedBundleIdentifiers.contains(bundleID) {
            targetWorkspace.assignedBundleIdentifiers.append(bundleID)
            targetWorkspace.assignedBundleIdentifiers.sort()
            state.upsertLogicalWorkspace(targetWorkspace)
        }

        // If another App Workspace is currently active, move the app out of it
        if let activeID = state.activeLogicalWorkspaceID,
           activeID != workspaceID,
           var currentWorkspace = state.logicalWorkspaces.first(where: { $0.id == activeID }) {
            if currentWorkspace.assignedBundleIdentifiers.contains(bundleID) {
                currentWorkspace.assignedBundleIdentifiers.removeAll { $0 == bundleID }
                state.upsertLogicalWorkspace(currentWorkspace)
            }
            if currentWorkspace.hideOtherApps {
                for running in NSWorkspace.shared.runningApplications
                where running.bundleIdentifier == bundleID && !running.isTerminated {
                    running.hide()
                }
            }
        }

        persist()

        if showFeedback && state.settings.showVisualFeedback,
           let display = liveActiveDisplay() ?? displayManager.primaryDisplay {
            let appLabel = resolvedAppName ?? bundleID
            let workspaceTitle = targetWorkspace.localizedDisplayName
            overlayController.flashToast(
                on: display,
                title: String(localized: "Sent to \(workspaceTitle)", comment: "Toast title after sending an application to an App Workspace"),
                subtitle: appLabel
            )
        }
        return true
    }

    /// Returns the preferred human-readable workspace label for `displayID`:
    /// prefers an active App Workspace name when set, otherwise the display's active Desktop name.
    func activeWorkspaceDisplayName(forDisplayID displayID: String) -> String? {
        if let logical = activeLogicalWorkspace {
            return logical.localizedDisplayName
        }
        guard let space = activeSpace(forDisplayID: displayID) else { return nil }
        return displayName(for: space)
    }

    var activeWorkspaceDisplayName: String? {
        activeWorkspaceDisplayName(forDisplayID: activeDisplayID)
    }

    /// Menu Bar indicator label. Because macOS mirrors a single MenuBarExtra across all displays,
    /// multi-monitor setups with separate Spaces show every monitor's active Desktop side by side
    /// (e.g. `"Work · Docs"`), while single-monitor, shared-Space, or active App Workspace setups
    /// display a single concise name.
    var menuBarWorkspaceLabel: String? {
        if let logical = activeLogicalWorkspace {
            return logical.localizedDisplayName
        }
        let ordered = displayManager.orderedDisplays
        guard !ordered.isEmpty else {
            return activeWorkspaceDisplayName
        }
        var seenSpaceIDs = Set<String>()
        var labels: [String] = []
        for display in ordered {
            guard let space = activeSpace(forDisplayID: display.id) else { continue }
            if seenSpaceIDs.insert(space.id).inserted {
                labels.append(displayName(for: space))
            }
        }
        let joined = labels.isEmpty ? activeWorkspaceDisplayName : labels.joined(separator: " · ")
        guard let joined, joined.count > 42 else { return joined }
        return String(joined.prefix(41)) + "…"
    }

    func activeSpace(forDisplayID displayID: String) -> SpaceInfo? {
        spaceManager.activeSpace(forDisplayID: displayID)
    }

    func activeSpaceID(forDisplayID displayID: String) -> String? {
        spaceManager.activeSpaceID(forDisplayID: displayID)
    }

    func userSpaces(forDisplayID displayID: String) -> [SpaceInfo] {
        spaceManager.userSpaces(forDisplayID: displayID)
    }

    /// Returns the preferred Space selection ID for `displayID` in Settings (`""` for Monitor Default).
    func defaultSelectedSpaceID(forDisplayID displayID: String) -> String {
        let validUserSpaceIDs = Set(userSpaces(forDisplayID: displayID).map(\.id))
        if let active = activeSpaceID(forDisplayID: displayID), validUserSpaceIDs.contains(active) {
            return active
        }
        return ""
    }

    func activeLayout(forDisplayID displayID: String) -> GridLayout {
        state.layout(forDisplayID: displayID, spaceID: activeSpaceID(forDisplayID: displayID))
    }

    func layout(forDisplayID displayID: String, spaceID: String?) -> GridLayout {
        state.layout(forDisplayID: displayID, spaceID: spaceID)
    }

    func hasExplicitWorkspaceLayout(forDisplayID displayID: String, spaceID: String?) -> Bool {
        guard let spaceID, !spaceID.isEmpty else { return false }
        return state.hasWorkspaceAssignment(forDisplayID: displayID, spaceID: spaceID)
    }

    var hasExplicitActiveWorkspaceLayout: Bool {
        hasExplicitWorkspaceLayout(forDisplayID: activeDisplayID, spaceID: activeSpaceID)
    }

    var activeLayout: GridLayout {
        activeLayout(forDisplayID: activeDisplayID)
    }

    var excludedBundleIdentifierList: [String] {
        state.settings.excludedBundleIdentifiers
    }

    var dragTrigger: DragTriggerModifier {
        get { state.settings.dragTrigger }
        set {
            state.settings.dragTrigger = newValue
            persist()
        }
    }

    var sweepModifier: SweepModifier {
        get { state.settings.sweepModifier }
        set {
            state.settings.sweepModifier = newValue
            persist()
        }
    }

    var unusedWorkspaceAssignmentCount: Int {
        state.unusedWorkspaceAssignmentCount(knownSpaceIDs: spaceManager.allKnownSpaceIDs)
    }

    @discardableResult
    func pruneUnusedWorkspaceAssignments() -> Int {
        spaceManager.refresh()
        let beforeShortcuts = state.spaceShortcuts
        let beforeMoveShortcuts = state.spaceMoveShortcuts
        let removed = state.pruneWorkspaceAssignments(keepingSpaceIDs: spaceManager.allKnownSpaceIDs)
        if removed > 0 {
            persist()
            if state.spaceShortcuts != beforeShortcuts || state.spaceMoveShortcuts != beforeMoveShortcuts {
                registerAllHotkeys()
            }
        }
        return removed
    }

    var dividerSpanThreshold: Double {
        get { state.settings.dividerSpanThreshold }
        set {
            setDividerSpanThreshold(newValue, deferPersist: false)
        }
    }

    func setDividerSpanThreshold(_ value: Double, deferPersist: Bool = false) {
        let clamped = max(0, value)
        guard abs(state.settings.dividerSpanThreshold - clamped) > 0.0001 else { return }
        state.settings.dividerSpanThreshold = clamped
        persist(deferred: deferPersist)
    }

    var enableDividerAutoSpan: Bool {
        get { state.settings.enableDividerAutoSpan }
        set {
            state.settings.enableDividerAutoSpan = newValue
            persist()
        }
    }

    var enableLinkedWindowResizing: Bool {
        get { state.settings.enableLinkedWindowResizing }
        set {
            state.settings.enableLinkedWindowResizing = newValue
            persist()
            syncDragMonitorState()
        }
    }

    var lockGridLayout: Bool {
        get { state.settings.lockGridLayout }
        set {
            state.settings.lockGridLayout = newValue
            persist()
            syncDragMonitorState()
        }
    }

    var launchAtLogin: Bool {
        get { state.settings.launchAtLogin }
        set {
            switch LaunchAtLoginManager.setEnabled(newValue) {
            case .success(let actualState):
                state.settings.launchAtLogin = actualState
                launchAtLoginError = nil
                persist()
            case .failure(let error):
                state.settings.launchAtLogin = LaunchAtLoginManager.isEnabled
                launchAtLoginError = String(localized: "Could not update Launch at Login: \(error.localizedDescription)", comment: "Error shown when toggling Launch at Login fails")
            }
        }
    }

    // MARK: - Window Snapping Actions

    func snapFrontWindow(to span: CellSpan, showFeedback: Bool = false) {
        snapFrontWindow(to: .regular(span), showFeedback: showFeedback)
    }

    func snapFrontWindow(to target: SnapTarget, showFeedback: Bool = false) {
        guard ensureAccessibility(), !state.settings.isPaused else { return }
        dragMonitor?.cancelPendingSettle()
        guard let window = frontmostWindow(),
              let display = displayForWindow(window) else {
            return
        }

        setCachedActiveDisplayID(display.id)
        let spaceID = activeSpaceID(forDisplayID: display.id)
        let layout = state.layout(forDisplayID: display.id, spaceID: spaceID)
        let clamped = layout.clamped(target)
        let success = windowManager.snap(window, to: clamped, in: layout, on: display, spaceID: spaceID)
        if success && showFeedback && state.settings.showVisualFeedback {
            overlayController.flashSnapFeedback(on: display, layout: layout, target: clamped)
        }
    }

    func snapFrontWindowFullGrid(showFeedback: Bool = false) {
        guard let display = liveActiveDisplay() else { return }
        let layout = activeLayout(forDisplayID: display.id)
        snapFrontWindow(to: layout.fullGridTarget, showFeedback: showFeedback)
    }

    func snapFrontWindowHalf(_ edge: GridDirection, showFeedback: Bool = false) {
        guard ensureAccessibility() else { return }
        guard let window = frontmostWindow(),
              let display = displayForWindow(window) else {
            return
        }
        let layout = activeLayout(forDisplayID: display.id)
        let target = FrameCalculator.halfTarget(edge, in: layout, containerRect: display.visibleFrameAX)
        snapFrontWindow(to: target, showFeedback: showFeedback)
    }

    func snapFrontWindowQuarter(horizontal: GridDirection, vertical: GridDirection, showFeedback: Bool = false) {
        guard ensureAccessibility() else { return }
        guard let window = frontmostWindow(),
              let display = displayForWindow(window) else {
            return
        }
        let layout = activeLayout(forDisplayID: display.id)
        let target = FrameCalculator.quarterTarget(
            horizontal: horizontal,
            vertical: vertical,
            in: layout,
            containerRect: display.visibleFrameAX
        )
        snapFrontWindow(to: target, showFeedback: showFeedback)
    }

    func snapFrontWindowToTile(index oneBasedIndex: Int, showFeedback: Bool = false) {
        guard ensureAccessibility() else { return }
        guard let window = frontmostWindow(),
              let display = displayForWindow(window) else {
            return
        }
        let layout = activeLayout(forDisplayID: display.id)
        guard let target = FrameCalculator.tileTarget(
            atOneBasedIndex: oneBasedIndex,
            in: layout,
            containerRect: display.visibleFrameAX
        ) else {
            return
        }
        snapFrontWindow(to: target, showFeedback: showFeedback)
    }

    func toggleQuickSnapOverlay() {
        if overlayController.isQuickSnapPickerOpen {
            overlayController.dismissQuickSnapPicker(invokeCancel: true)
            return
        }
        guard ensureAccessibility(), !isGridEditorOpen, !state.settings.isPaused else { return }
        dragMonitor?.cancelPendingSettle()
        guard let targetWindow = frontmostWindow(),
              let currentFrame = windowManager.frame(of: targetWindow),
              let display = displayManager.display(forAXWindowFrame: currentFrame) ?? displayManager.primaryDisplay else {
            return
        }

        setCachedActiveDisplayID(display.id)
        let spaceID = activeSpaceID(forDisplayID: display.id)
        let layout = state.layout(forDisplayID: display.id, spaceID: spaceID)
        let initialTarget = FrameCalculator.nearestTarget(
            for: currentFrame,
            in: layout,
            containerRect: display.visibleFrameAX
        )
        let targetPID = targetWindow.pid

        overlayController.showQuickSnapPicker(
            on: display,
            layout: layout,
            initialTarget: initialTarget,
            workspaceName: activeWorkspaceDisplayName(forDisplayID: display.id),
            windowAppName: targetWindow.appName,
            overlayOpacity: state.settings.overlayOpacity,
            onSelectTarget: { [weak self] chosenTarget in
                guard let self else { return }
                let clamped = layout.clamped(chosenTarget)
                let success = self.windowManager.snap(
                    targetWindow,
                    to: clamped,
                    in: layout,
                    on: display,
                    spaceID: spaceID
                )
                NSRunningApplication(processIdentifier: targetPID)?.activate()
                if success && self.state.settings.showVisualFeedback {
                    self.overlayController.flashSnapFeedback(on: display, layout: layout, target: clamped)
                }
            },
            onCancel: {
                NSRunningApplication(processIdentifier: targetPID)?.activate()
            }
        )
    }

    func centerFrontWindow(showFeedback: Bool = false) {
        guard ensureAccessibility(), !state.settings.isPaused else { return }
        dragMonitor?.cancelPendingSettle()
        guard let window = frontmostWindow(),
              let display = displayForWindow(window) else {
            return
        }
        setCachedActiveDisplayID(display.id)
        let layout = activeLayout(forDisplayID: display.id)
        let success = windowManager.center(window, on: display, outerMargin: layout.outerMargin)
        if success && showFeedback && state.settings.showVisualFeedback {
            overlayController.flashToast(
                on: display,
                title: String(localized: "Centered Window", comment: "Toast title after centering the focused window"),
                subtitle: window.appName ?? ""
            )
        }
    }

    func moveFrontWindow(_ direction: GridDirection, showFeedback: Bool = false) {
        transformFrontWindowTarget(showFeedback: showFeedback) { target, layout, bounds in
            FrameCalculator.movedTarget(target, direction: direction, in: layout, containerRect: bounds)
        }
    }

    func expandFrontWindow(_ direction: GridDirection, showFeedback: Bool = false) {
        transformFrontWindowTarget(showFeedback: showFeedback) { target, layout, bounds in
            FrameCalculator.expandedTarget(target, direction: direction, in: layout, containerRect: bounds)
        }
    }

    func shrinkFrontWindow(_ direction: GridDirection, showFeedback: Bool = false) {
        transformFrontWindowTarget(showFeedback: showFeedback) { target, layout, bounds in
            FrameCalculator.shrunkTarget(target, direction: direction, in: layout, containerRect: bounds)
        }
    }

    @ObservationIgnored
    private var focusTasks: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored
    private var focusTailTask: Task<Void, Never>?

    @ObservationIgnored
    private var focusSession = UUID()

    private func cancelAllFocusTasks() {
        focusSession = UUID()
        for task in focusTasks.values {
            task.cancel()
        }
        focusTasks.removeAll()
        focusTailTask = nil
    }

    @discardableResult
    func enqueueFocus(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = focusTailTask
        let session = focusSession
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.focusTasks.removeValue(forKey: taskID)
                    if self.focusSession == session, self.focusTasks.isEmpty {
                        self.focusTailTask = nil
                    }
                }
            }
            await previous?.value
            guard let self, self.focusSession == session, !self.isPaused, !Task.isCancelled else { return }
            await operation()
        }
        focusTasks[taskID] = task
        focusTailTask = task
        return task
    }

    func focusNeighbor(_ direction: GridDirection) {
        guard !isPaused, ensureAccessibility() else { return }
        dragMonitor?.cancelPendingSettle()
        let session = focusSession
        enqueueFocus { [weak self] in
            // Resolve the origin only after the previous activation has settled.
            guard let self, self.focusSession == session, self.hasAccessibilityAccess,
                  let window = self.frontmostWindow(), let display = self.displayForWindow(window) else { return }
            self.setCachedActiveDisplayID(display.id)
            let result = await self.windowManager.focusNeighbor(
                of: window,
                direction: direction,
                on: display,
                excludingBundleIDs: self.excludedBundleIDs
            )
            if result == .failed,
               !Task.isCancelled,
               self.focusSession == session,
               !self.isPaused,
               self.state.settings.showVisualFeedback {
                self.overlayController.flashToast(
                    on: display,
                    title: String(localized: "Unable to Focus Window", comment: "Toast title when focusing a neighboring window fails"),
                    subtitle: ""
                )
            }
        }
    }

    /// Swaps the focused window's grid position with the adjacent snapped/visible window in `direction`.
    @discardableResult
    func swapFrontWindow(_ direction: GridDirection, showFeedback: Bool = false) -> Bool {
        guard ensureAccessibility(), !state.settings.isPaused else { return false }
        dragMonitor?.cancelPendingSettle()
        guard let window = frontmostWindow(),
              let display = displayForWindow(window) else {
            return false
        }

        setCachedActiveDisplayID(display.id)
        let spaceID = activeSpaceID(forDisplayID: display.id)
        let layout = state.layout(forDisplayID: display.id, spaceID: spaceID)
        guard let destinationTarget = windowManager.swap(
            window,
            direction: direction,
            in: layout,
            on: display,
            spaceID: spaceID,
            excludingBundleIDs: excludedBundleIDs
        ) else {
            return false
        }
        if showFeedback && state.settings.showVisualFeedback {
            overlayController.flashSnapFeedback(on: display, layout: layout, target: destinationTarget)
        }
        return true
    }

    /// Arranges all visible, resizable standard windows on the active display into the active grid or a temporary Dwindle layout.
    @discardableResult
    func tileAllOpenWindows(dwindle: Bool = false, showFeedback: Bool = false) -> Int {
        guard ensureAccessibility(), !state.settings.isPaused else { return 0 }
        dragMonitor?.cancelPendingSettle()
        guard let display = liveActiveDisplay() ?? displayManager.primaryDisplay else {
            return 0
        }

        setCachedActiveDisplayID(display.id)
        let spaceID = activeSpaceID(forDisplayID: display.id)
        var layout = state.layout(forDisplayID: display.id, spaceID: spaceID)
        let windows = windowManager.visibleStandardWindows(on: display, excludingBundleIDs: excludedBundleIDs)
        if dwindle && !windows.isEmpty {
            guard let temporary = layout.dwindle(windowCount: windows.count, in: display.visibleFrameAX) else {
                if showFeedback && state.settings.showVisualFeedback {
                    overlayController.flashToast(
                        on: display,
                        title: String(localized: "Too Many Windows for Dwindle", comment: "Toast title when Dwindle tiles would be too small or exceed max depth"),
                        subtitle: ""
                    )
                }
                return 0
            }
            layout = temporary
        }
        // Temporary mosaic IDs have no meaning in the active grid.
        let count = windowManager.tileWindows(windows, in: layout, on: display, spaceID: spaceID, trackSnappedState: !dwindle)
        if showFeedback && state.settings.showVisualFeedback {
            let subtitle = dwindle ? "Dwindle" : layout.name
            if dwindle && count < windows.count {
                overlayController.flashToast(
                    on: display,
                    title: String(localized: "Tiled \(count) of \(windows.count) Windows", comment: "Toast title reporting partial Dwindle tiling results"),
                    subtitle: subtitle
                )
                return count
            }
            let title = count == 0
                ? String(localized: "No Windows to Tile", comment: "Toast title when no eligible windows exist to tile")
                : String(localized: "Tiled \(count) Windows", comment: "Toast title reporting how many windows were tiled")
            overlayController.flashToast(on: display, title: title, subtitle: subtitle)
        }
        return count
    }

    // MARK: - Per-App Auto-Snap Rules

    @discardableResult
    func createWindowRule(
        bundleIdentifier: String,
        windowTitleContains: String? = nil,
        tileIndex: Int = 1,
        layoutID: UUID? = nil,
        displayID: String? = nil,
        isEnabled: Bool = true
    ) -> WindowRule? {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != Bundle.main.bundleIdentifier else { return nil }
        let rule = WindowRule(
            bundleIdentifier: trimmed,
            windowTitleContains: windowTitleContains,
            tileIndex: tileIndex,
            layoutID: layoutID,
            displayID: displayID,
            isEnabled: isEnabled
        )
        state.upsertWindowRule(rule)
        persist()
        syncObservedWindowRules()
        return rule
    }

    func updateWindowRule(_ rule: WindowRule) {
        state.upsertWindowRule(rule)
        persist()
        syncObservedWindowRules()
    }

    func deleteWindowRule(id: UUID) {
        guard state.deleteWindowRule(id: id) else { return }
        persist()
        syncObservedWindowRules()
    }

    /// Evaluates enabled `WindowRule`s against `window` and snaps it if a rule matches.
    @discardableResult
    func applyMatchingRule(to window: ManagedWindow) -> Bool {
        guard hasAccessibilityAccess, !state.settings.isPaused else { return false }
        guard let bundleID = window.bundleIdentifier,
              !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier,
              !excludedBundleIDs.contains(bundleID) else {
            return false
        }

        let windowTitle = windowManager.title(of: window)
        guard let rule = state.matchingWindowRule(bundleIdentifier: bundleID, windowTitle: windowTitle) else {
            return false
        }

        let targetDisplay: DisplayInfo? = rule.displayID.flatMap { wantedID in
            displayManager.displays.first(where: { $0.id.uppercased() == wantedID.uppercased() })
        } ?? displayForWindow(window) ?? displayManager.primaryDisplay

        guard let display = targetDisplay else { return false }
        let spaceID = activeSpaceID(forDisplayID: display.id)
        let activeLayoutForDisplay = state.layout(forDisplayID: display.id, spaceID: spaceID)
        let layout: GridLayout = rule.layoutID.flatMap { lid in
            state.layouts.first(where: { $0.id == lid })
        } ?? activeLayoutForDisplay

        let clampedIndex = min(max(rule.tileIndex, 1), max(1, layout.tileCount))
        guard let target = FrameCalculator.tileTarget(
            atOneBasedIndex: clampedIndex,
            in: layout,
            containerRect: display.visibleFrameAX
        ) else {
            return false
        }

        // Only track snapped state when the rule uses the display's active layout so later layout/display
        // realignments do not clamp a rule-specific target against an unrelated active grid.
        return windowManager.snap(
            window,
            to: target,
            in: layout,
            on: display,
            spaceID: spaceID,
            trackSnappedState: layout.id == activeLayoutForDisplay.id
        )
    }

    struct AutomaticMembership {
        let spaceID: String?
        let keys: Set<WindowKey>

        func shouldTile(after previous: Self?) -> Bool {
            guard let previous, previous.spaceID == spaceID else { return false }
            return !keys.isEmpty && keys != previous.keys
        }
    }

    private func resetAutomaticMembership() {
        automaticTilingTask?.cancel()
        automaticMembership.removeAll()
        if automaticTiling, !isPaused, hasAccessibilityAccess, AccessibilityPermissions.isTrusted {
            // Capture the baseline now, before a newly opened window can join the first debounced batch.
            updateAutomaticMembership()
        }
    }

    private func scheduleAutomaticTiling() {
        automaticTilingTask?.cancel()
        automaticTilingTask = Task { @MainActor [weak self] in
            // Combine launch bursts and let per-app snap rules settle first.
            do {
                try await Task.sleep(for: .milliseconds(300))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.automaticTiling, !self.isPaused,
                  self.hasAccessibilityAccess, AccessibilityPermissions.isTrusted else { return }
            guard !self.isGridEditorOpen else { return }
            guard NSEvent.pressedMouseButtons == 0, !self.overlayController.isQuickSnapPickerOpen else {
                self.scheduleAutomaticTiling()
                return
            }
            self.updateAutomaticMembership()
        }
    }

    private func updateAutomaticMembership() {
        let candidates = windowManager.automaticTilingCandidates(excluding: excludedBundleIDs)
        let grouped = Dictionary(grouping: candidates) { displayManager.display(forAXWindowFrame: $0.frame)?.id }
        for display in displayManager.displays {
            let windows = grouped[display.id] ?? []
            let membership = AutomaticMembership(
                spaceID: activeSpaceID(forDisplayID: display.id),
                keys: Set(windows.map { $0.window.key })
            )
            if membership.shouldTile(after: automaticMembership[display.id]) {
                reflow(windows, on: display, spaceID: membership.spaceID)
            }
            // Always advance the membership baseline so unmovable windows or fully-reserved layouts
            // cannot trigger repeated reflows on subsequent focus-change notifications.
            automaticMembership[display.id] = membership
        }
    }

    static func availableTiles(_ tiles: [ResolvedTile], reserving frames: [CGRect], overlapTolerance: CGFloat = 4.0) -> [ResolvedTile] {
        let standardizedFrames = frames.map(\.standardized)
        return tiles.filter { tile in
            let tileRect = tile.rect.standardized
            return !standardizedFrames.contains { frame in
                let overlap = tileRect.intersection(frame)
                return !overlap.isNull && overlap.width > overlapTolerance && overlap.height > overlapTolerance
            }
        }
    }

    private func reflow(
        _ candidates: [(window: ManagedWindow, frame: CGRect)],
        on display: DisplayInfo,
        spaceID: String?
    ) {
        let layout = state.layout(forDisplayID: display.id, spaceID: spaceID)
        var reserved: [CGRect] = []
        var windows: [ManagedWindow] = []
        for (window, frame) in candidates {
            if !state.windowRules.isEmpty, let bundle = window.bundleIdentifier,
               state.matchingWindowRule(bundleIdentifier: bundle, windowTitle: windowManager.title(of: window)) != nil {
                reserved.append(frame)
            } else {
                windows.append(window)
            }
        }
        guard !windows.isEmpty else { return }
        let tiles = Self.availableTiles(FrameCalculator.tiles(for: layout, in: display.visibleFrameAX), reserving: reserved)
        guard !tiles.isEmpty else { return }
        dragMonitor?.cancelPendingSettle()
        for (window, tile) in zip(windows, tiles) {
            _ = windowManager.snap(window, to: tile.snapTarget, in: layout, on: display, spaceID: spaceID)
        }
    }

    private func syncObservedWindowRules() {
        defer { resetAutomaticMembership() }
        windowManager.onWindowMembershipChanged = nil
        guard hasAccessibilityAccess, !state.settings.isPaused else {
            windowManager.updateObservedRuleBundleIDs([])
            return
        }
        let excluded = excludedBundleIDs
        let activeRuleBundles = Set(
            state.windowRules
                .filter { $0.isEnabled && !excluded.contains($0.bundleIdentifier) }
                .map(\.bundleIdentifier)
        )
        if automaticTiling {
            windowManager.onWindowMembershipChanged = { [weak self] in self?.scheduleAutomaticTiling() }
        }
        windowManager.updateObservedRuleBundleIDs(activeRuleBundles, automaticExclusions: automaticTiling ? excluded : nil)
    }

    /// Moves the frontmost window to the next (`step = +1`) or previous (`step = -1`) connected display,
    /// mapping its relative position cleanly into the destination display's active grid layout.
    func moveFrontWindowToAdjacentDisplay(step: Int, showFeedback: Bool = false) {
        guard ensureAccessibility(), !state.settings.isPaused else { return }
        dragMonitor?.cancelPendingSettle()
        guard let window = frontmostWindow(),
              let currentFrame = windowManager.frame(of: window),
              let sourceDisplay = displayManager.display(forAXWindowFrame: currentFrame) ?? displayManager.primaryDisplay,
              let destinationDisplay = displayManager.adjacentDisplay(from: sourceDisplay, step: step) else {
            return
        }

        let sourceSpaceID = activeSpaceID(forDisplayID: sourceDisplay.id)
        let destSpaceID = activeSpaceID(forDisplayID: destinationDisplay.id)
        let sourceLayout = state.layout(forDisplayID: sourceDisplay.id, spaceID: sourceSpaceID)
        let destLayout = state.layout(forDisplayID: destinationDisplay.id, spaceID: destSpaceID)
        let sourceTarget = FrameCalculator.nearestTarget(
            for: currentFrame,
            in: sourceLayout,
            containerRect: sourceDisplay.visibleFrameAX
        )

        let destinationTarget: SnapTarget
        if sourceLayout.kind == destLayout.kind {
            destinationTarget = destLayout.clamped(sourceTarget)
        } else {
            let dstBounds = destinationDisplay.visibleFrameAX
            let projected = Self.projectFrame(
                currentFrame,
                from: sourceDisplay.visibleFrameAX,
                to: dstBounds
            )
            destinationTarget = FrameCalculator.nearestTarget(
                for: projected,
                in: destLayout,
                containerRect: dstBounds
            )
        }

        setCachedActiveDisplayID(destinationDisplay.id)
        let success = windowManager.snap(
            window,
            to: destinationTarget,
            in: destLayout,
            on: destinationDisplay,
            spaceID: destSpaceID
        )
        if success {
            resetAutomaticMembership()
        }
        if success && showFeedback && state.settings.showVisualFeedback {
            overlayController.flashSnapFeedback(on: destinationDisplay, layout: destLayout, target: destinationTarget)
        }
    }

    func undoLastSnap(showFeedback: Bool = false) {
        guard ensureAccessibility(), !state.settings.isPaused else { return }
        dragMonitor?.cancelPendingSettle()
        guard let window = frontmostWindow() else {
            return
        }
        let restored = windowManager.undoLastSnap(for: window)
        if restored && showFeedback && state.settings.showVisualFeedback, let display = displayForWindow(window) {
            setCachedActiveDisplayID(display.id)
            overlayController.flashToast(
                on: display,
                title: String(localized: "Restored Window", comment: "Toast title after undoing the last snap"),
                subtitle: window.appName ?? ""
            )
        }
    }

    func cycleNextLayout(showFeedback: Bool = false) {
        cycleLayout(step: 1, showFeedback: showFeedback)
    }

    func cyclePreviousLayout(showFeedback: Bool = false) {
        cycleLayout(step: -1, showFeedback: showFeedback)
    }

    func cycleLayout(step: Int, showFeedback: Bool = false) {
        guard !isGridEditorOpen, !state.layouts.isEmpty else { return }
        let targetDisplay = liveActiveDisplay() ?? displayManager.primaryDisplay
        let current = targetDisplay.map { activeLayout(forDisplayID: $0.id) } ?? activeLayout
        let currentIndex = state.layouts.firstIndex(where: { $0.id == current.id }) ?? 0
        let count = state.layouts.count
        let nextIndex = (currentIndex + step % count + count) % count
        let nextLayout = state.layouts[nextIndex]
        selectLayout(nextLayout, for: targetDisplay, scope: .activeWorkspace)
        if showFeedback && state.settings.showVisualFeedback, let targetDisplay {
            let spacePrefix = activeWorkspaceDisplayName(forDisplayID: targetDisplay.id).map { "\($0) • " } ?? ""
            let layoutSummary = nextLayout.isMosaic
                ? String(localized: "Dynamic Mosaic • \(nextLayout.localizedSummaryLabel)", comment: "Toast subtitle for a dynamic mosaic layout")
                : String(localized: "\(nextLayout.rowCount) rows × \(nextLayout.columnCount) columns", comment: "Toast subtitle for a regular grid layout")
            overlayController.flashToast(
                on: targetDisplay,
                title: nextLayout.name,
                subtitle: "\(spacePrefix)\(layoutSummary)"
            )
        }
    }

    func togglePause(showFeedback: Bool = false) {
        isPaused.toggle()
        if showFeedback && state.settings.showVisualFeedback,
           let targetDisplay = liveActiveDisplay() ?? displayManager.primaryDisplay {
            overlayController.flashToast(
                on: targetDisplay,
                title: isPaused
                    ? String(localized: "TesserGrid Paused", comment: "Toast title when TesserGrid is paused")
                    : String(localized: "TesserGrid Resumed", comment: "Toast title when TesserGrid is resumed"),
                subtitle: isPaused
                    ? String(localized: "Drag-to-snap and shortcuts paused", comment: "Toast subtitle when TesserGrid is paused")
                    : String(localized: "Window snapping active", comment: "Toast subtitle when TesserGrid is resumed")
            )
        }
    }

    // MARK: - Logical Workspaces (Hybrid Switching)

    @discardableResult
    func createLogicalWorkspace(
        name: String,
        symbolName: String = "briefcase.fill",
        layoutID: UUID? = nil,
        assignedBundleIdentifiers: [String] = [],
        hideOtherApps: Bool = true,
        shortcut: ShortcutBinding? = nil,
        moveWindowShortcut: ShortcutBinding? = nil
    ) -> LogicalWorkspace {
        let workspace = LogicalWorkspace(
            name: name,
            symbolName: symbolName,
            layoutID: layoutID,
            assignedBundleIdentifiers: assignedBundleIdentifiers,
            hideOtherApps: hideOtherApps,
            shortcut: shortcut,
            moveWindowShortcut: moveWindowShortcut
        )
        if let shortcut {
            removeDuplicateShortcut(
                shortcut,
                excludingAction: nil,
                excludingWorkspaceID: workspace.id,
                excludingWorkspaceMoveID: nil,
                excludingSpaceID: nil,
                excludingSpaceMoveID: nil
            )
        }
        if let moveWindowShortcut {
            removeDuplicateShortcut(
                moveWindowShortcut,
                excludingAction: nil,
                excludingWorkspaceID: nil,
                excludingWorkspaceMoveID: workspace.id,
                excludingSpaceID: nil,
                excludingSpaceMoveID: nil
            )
        }
        state.upsertLogicalWorkspace(workspace)
        persist()
        registerAllHotkeys()
        return workspace
    }

    func updateLogicalWorkspace(_ workspace: LogicalWorkspace) {
        let existing = state.logicalWorkspaces.first(where: { $0.id == workspace.id })
        let shortcutChanged = existing?.shortcut != workspace.shortcut
        let moveShortcutChanged = existing?.moveWindowShortcut != workspace.moveWindowShortcut
        if shortcutChanged, let shortcut = workspace.shortcut {
            removeDuplicateShortcut(
                shortcut,
                excludingAction: nil,
                excludingWorkspaceID: workspace.id,
                excludingWorkspaceMoveID: nil,
                excludingSpaceID: nil,
                excludingSpaceMoveID: nil
            )
        }
        if moveShortcutChanged, let moveShortcut = workspace.moveWindowShortcut {
            removeDuplicateShortcut(
                moveShortcut,
                excludingAction: nil,
                excludingWorkspaceID: nil,
                excludingWorkspaceMoveID: workspace.id,
                excludingSpaceID: nil,
                excludingSpaceMoveID: nil
            )
        }
        state.upsertLogicalWorkspace(workspace)
        persist()
        if shortcutChanged || moveShortcutChanged {
            registerAllHotkeys()
        }
    }

    func setShortcut(_ binding: ShortcutBinding?, forWorkspaceID workspaceID: UUID) {
        guard var workspace = state.logicalWorkspaces.first(where: { $0.id == workspaceID }) else { return }
        if let binding {
            removeDuplicateShortcut(
                binding,
                excludingAction: nil,
                excludingWorkspaceID: workspaceID,
                excludingWorkspaceMoveID: nil,
                excludingSpaceID: nil,
                excludingSpaceMoveID: nil
            )
            // Also avoid colliding with the same workspace's moveWindowShortcut
            if workspace.moveWindowShortcut == binding {
                workspace.moveWindowShortcut = nil
            }
        }
        workspace.shortcut = binding
        state.upsertLogicalWorkspace(workspace)
        persist()
        registerAllHotkeys()
    }

    func setMoveWindowShortcut(_ binding: ShortcutBinding?, forWorkspaceID workspaceID: UUID) {
        guard var workspace = state.logicalWorkspaces.first(where: { $0.id == workspaceID }) else { return }
        if let binding {
            removeDuplicateShortcut(
                binding,
                excludingAction: nil,
                excludingWorkspaceID: nil,
                excludingWorkspaceMoveID: workspaceID,
                excludingSpaceID: nil,
                excludingSpaceMoveID: nil
            )
            // Also avoid colliding with the same workspace's switch shortcut
            if workspace.shortcut == binding {
                workspace.shortcut = nil
            }
        }
        workspace.moveWindowShortcut = binding
        state.upsertLogicalWorkspace(workspace)
        persist()
        registerAllHotkeys()
    }

    func deleteLogicalWorkspace(id: UUID) {
        guard state.deleteLogicalWorkspace(id: id) else { return }
        persist()
        registerAllHotkeys()
    }

    func clearActiveLogicalWorkspace() {
        guard state.activeLogicalWorkspaceID != nil else { return }
        state.activeLogicalWorkspaceID = nil
        persist()
    }

    /// Activates a named logical workspace: switches the active Space's grid layout (if configured),
    /// raises its assigned apps (optionally hiding non-assigned apps with zero Space-switch delay),
    /// and displays a brief Liquid Glass confirmation toast.
    func activateLogicalWorkspace(id: UUID, showFeedback: Bool = true) {
        guard !state.settings.isPaused else { return }
        guard let workspace = state.logicalWorkspaces.first(where: { $0.id == id }) else { return }
        let targetDisplay = liveActiveDisplay() ?? displayManager.primaryDisplay

        state.activeLogicalWorkspaceID = workspace.id

        var appliedLayout: GridLayout?
        if let layoutID = workspace.layoutID,
           let matchedLayout = state.layouts.first(where: { $0.id == layoutID }) {
            appliedLayout = matchedLayout
            selectLayout(matchedLayout, for: targetDisplay, scope: .activeWorkspace)
        } else {
            persist()
        }

        let assignedSet = Set(workspace.assignedBundleIdentifiers)
        if !assignedSet.isEmpty {
            applyAppVisibility(forAssignedBundleIDs: assignedSet, hideOthers: workspace.hideOtherApps)
        }

        if showFeedback && state.settings.showVisualFeedback, let targetDisplay {
            var subtitleParts: [String] = []
            if let appliedLayout {
                subtitleParts.append(appliedLayout.name)
            }
            if !assignedSet.isEmpty {
                subtitleParts.append(String(localized: "\(assignedSet.count) apps", comment: "App count shown in workspace activation toast"))
            }
            overlayController.flashToast(
                on: targetDisplay,
                title: workspace.localizedDisplayName,
                subtitle: subtitleParts.joined(separator: " • ")
            )
        }
    }

    private func applyAppVisibility(forAssignedBundleIDs assigned: Set<String>, hideOthers: Bool) {
        let ownBundle = Bundle.main.bundleIdentifier
        let excluded = excludedBundleIDs
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }

        let matchingApps = regularApps.filter { app in
            guard let bundleID = app.bundleIdentifier, bundleID != ownBundle else { return false }
            return assigned.contains(bundleID)
        }
        guard !matchingApps.isEmpty else { return }

        var firstActivated = false
        for app in matchingApps {
            app.unhide()
            if !firstActivated {
                app.activate()
                firstActivated = true
            }
        }

        if hideOthers {
            for app in regularApps {
                guard let bundleID = app.bundleIdentifier, bundleID != ownBundle else { continue }
                if !assigned.contains(bundleID) && !excluded.contains(bundleID) {
                    app.hide()
                }
            }
        }
    }

    // MARK: - Shortcuts

    func shortcutBinding(for action: ShortcutAction) -> ShortcutBinding? {
        state.settings.shortcuts[action]
    }

    func setShortcut(_ binding: ShortcutBinding?, for action: ShortcutAction) {
        if let binding {
            removeDuplicateShortcut(
                binding,
                excludingAction: action,
                excludingWorkspaceID: nil,
                excludingWorkspaceMoveID: nil,
                excludingSpaceID: nil,
                excludingSpaceMoveID: nil
            )
            state.settings.shortcuts[action] = binding
            state.settings.clearedShortcutActions.remove(action)
        } else {
            state.settings.shortcuts.removeValue(forKey: action)
            state.settings.clearedShortcutActions.insert(action)
        }
        persist()
        registerAllHotkeys()
    }

    func resetShortcutsToDefaults() {
        state.settings.shortcuts = ShortcutBinding.defaults
        state.settings.clearedShortcutActions.removeAll()
        deduplicateDefaultShortcutsFromWorkspacesAndSpaces()
        persist()
        registerAllHotkeys()
    }

    private func deduplicateDefaultShortcutsFromWorkspacesAndSpaces() {
        for defaultBinding in ShortcutBinding.defaults.values {
            for idx in state.logicalWorkspaces.indices {
                if state.logicalWorkspaces[idx].shortcut == defaultBinding {
                    state.logicalWorkspaces[idx].shortcut = nil
                }
                if state.logicalWorkspaces[idx].moveWindowShortcut == defaultBinding {
                    state.logicalWorkspaces[idx].moveWindowShortcut = nil
                }
            }
            for (spaceID, existing) in state.spaceShortcuts where existing == defaultBinding {
                state.spaceShortcuts.removeValue(forKey: spaceID)
            }
            for (spaceID, existing) in state.spaceMoveShortcuts where existing == defaultBinding {
                state.spaceMoveShortcuts.removeValue(forKey: spaceID)
            }
        }
    }

    private func removeDuplicateShortcut(
        _ binding: ShortcutBinding,
        excludingAction: ShortcutAction?,
        excludingWorkspaceID: UUID?,
        excludingWorkspaceMoveID: UUID?,
        excludingSpaceID: String?,
        excludingSpaceMoveID: String?
    ) {
        for (existingAction, existingBinding) in state.settings.shortcuts
        where existingAction != excludingAction && existingBinding == binding {
            state.settings.shortcuts.removeValue(forKey: existingAction)
        }
        for idx in state.logicalWorkspaces.indices {
            if state.logicalWorkspaces[idx].id != excludingWorkspaceID
                && state.logicalWorkspaces[idx].shortcut == binding {
                state.logicalWorkspaces[idx].shortcut = nil
            }
            if state.logicalWorkspaces[idx].id != excludingWorkspaceMoveID
                && state.logicalWorkspaces[idx].moveWindowShortcut == binding {
                state.logicalWorkspaces[idx].moveWindowShortcut = nil
            }
        }
        for (existingSpaceID, existingBinding) in state.spaceShortcuts
        where existingSpaceID != excludingSpaceID && existingBinding == binding {
            state.spaceShortcuts.removeValue(forKey: existingSpaceID)
        }
        for (existingSpaceID, existingBinding) in state.spaceMoveShortcuts
        where existingSpaceID != excludingSpaceMoveID && existingBinding == binding {
            state.spaceMoveShortcuts.removeValue(forKey: existingSpaceID)
        }
    }

    private func registerAllHotkeys() {
        var workspaceBindings: [UUID: ShortcutBinding] = [:]
        var workspaceMoveBindings: [UUID: ShortcutBinding] = [:]
        for workspace in state.logicalWorkspaces {
            if let shortcut = workspace.shortcut {
                workspaceBindings[workspace.id] = shortcut
            }
            if let moveShortcut = workspace.moveWindowShortcut {
                workspaceMoveBindings[workspace.id] = moveShortcut
            }
        }
        hotkeyManager.register(
            bindings: state.settings.shortcuts,
            workspaceBindings: workspaceBindings,
            workspaceMoveBindings: workspaceMoveBindings,
            spaceBindings: state.spaceShortcuts,
            spaceMoveBindings: state.spaceMoveShortcuts
        )
        syncFailedShortcutState()
    }

    private func syncFailedShortcutState() {
        if failedShortcutActions != hotkeyManager.failedActions {
            failedShortcutActions = hotkeyManager.failedActions
        }
        if failedWorkspaceShortcutIDs != hotkeyManager.failedWorkspaceIDs {
            failedWorkspaceShortcutIDs = hotkeyManager.failedWorkspaceIDs
        }
        if failedWorkspaceMoveShortcutIDs != hotkeyManager.failedWorkspaceMoveIDs {
            failedWorkspaceMoveShortcutIDs = hotkeyManager.failedWorkspaceMoveIDs
        }
        if failedSpaceShortcutIDs != hotkeyManager.failedSpaceIDs {
            failedSpaceShortcutIDs = hotkeyManager.failedSpaceIDs
        }
        if failedSpaceMoveShortcutIDs != hotkeyManager.failedSpaceMoveIDs {
            failedSpaceMoveShortcutIDs = hotkeyManager.failedSpaceMoveIDs
        }
    }

    /// Resets all user preferences (General, Drag-to-Snap & Resizing, Startup, Shortcuts, Excluded Apps)
    /// back to their factory defaults while preserving grid layouts and monitor/workspace assignments.
    func resetAllSettingsToDefaults() {
        var defaults = AppSettings()
        if LaunchAtLoginManager.isEnabled {
            switch LaunchAtLoginManager.setEnabled(false) {
            case .success(let actualState):
                defaults.launchAtLogin = actualState
                launchAtLoginError = nil
            case .failure(let error):
                defaults.launchAtLogin = LaunchAtLoginManager.isEnabled
                launchAtLoginError = String(localized: "Could not update Launch at Login: \(error.localizedDescription)", comment: "Error shown when toggling Launch at Login fails")
            }
        } else {
            defaults.launchAtLogin = false
            launchAtLoginError = nil
        }

        state.settings = defaults
        excludedBundleIDs = Set(defaults.excludedBundleIdentifiers)
        deduplicateDefaultShortcutsFromWorkspacesAndSpaces()
        persist()
        hotkeyManager.setAppPaused(defaults.isPaused)
        registerAllHotkeys()
        syncDragMonitorState()
        syncObservedWindowRules()
    }

    /// Resets all grid layouts and display/workspace assignments back to the built-in starter presets,
    /// preserving preferences.
    @discardableResult
    func resetAllLayoutsToDefaults() -> [GridLayout] {
        state.resetLayoutsToDefaults()
        persist()
        return state.layouts
    }

    func setHotkeysPaused(_ paused: Bool) {
        hotkeyManager.setPaused(paused)
        if !paused {
            syncFailedShortcutState()
        }
    }

    func handleShortcutAction(_ action: ShortcutAction) {
        if action == .togglePause {
            togglePause(showFeedback: true)
            return
        }
        guard !state.settings.isPaused else { return }

        switch action {
        case .moveLeft: moveFrontWindow(.left, showFeedback: true)
        case .moveRight: moveFrontWindow(.right, showFeedback: true)
        case .moveUp: moveFrontWindow(.up, showFeedback: true)
        case .moveDown: moveFrontWindow(.down, showFeedback: true)
        case .moveToNextDisplay: moveFrontWindowToAdjacentDisplay(step: 1, showFeedback: true)
        case .moveToPreviousDisplay: moveFrontWindowToAdjacentDisplay(step: -1, showFeedback: true)
        case .moveToNextDesktop: moveFrontWindowToAdjacentDesktop(step: 1, showFeedback: true)
        case .moveToPreviousDesktop: moveFrontWindowToAdjacentDesktop(step: -1, showFeedback: true)
        case .focusLeft: focusNeighbor(.left)
        case .focusRight: focusNeighbor(.right)
        case .focusUp: focusNeighbor(.up)
        case .focusDown: focusNeighbor(.down)
        case .swapLeft: _ = swapFrontWindow(.left, showFeedback: true)
        case .swapRight: _ = swapFrontWindow(.right, showFeedback: true)
        case .swapUp: _ = swapFrontWindow(.up, showFeedback: true)
        case .swapDown: _ = swapFrontWindow(.down, showFeedback: true)
        case .expandLeft: expandFrontWindow(.left, showFeedback: true)
        case .expandRight: expandFrontWindow(.right, showFeedback: true)
        case .expandUp: expandFrontWindow(.up, showFeedback: true)
        case .expandDown: expandFrontWindow(.down, showFeedback: true)
        case .shrinkLeft: shrinkFrontWindow(.left, showFeedback: true)
        case .shrinkRight: shrinkFrontWindow(.right, showFeedback: true)
        case .shrinkUp: shrinkFrontWindow(.up, showFeedback: true)
        case .shrinkDown: shrinkFrontWindow(.down, showFeedback: true)
        case .snapLeftHalf: snapFrontWindowHalf(.left, showFeedback: true)
        case .snapRightHalf: snapFrontWindowHalf(.right, showFeedback: true)
        case .snapTopHalf: snapFrontWindowHalf(.up, showFeedback: true)
        case .snapBottomHalf: snapFrontWindowHalf(.down, showFeedback: true)
        case .snapTopLeftQuarter: snapFrontWindowQuarter(horizontal: .left, vertical: .up, showFeedback: true)
        case .snapTopRightQuarter: snapFrontWindowQuarter(horizontal: .right, vertical: .up, showFeedback: true)
        case .snapBottomLeftQuarter: snapFrontWindowQuarter(horizontal: .left, vertical: .down, showFeedback: true)
        case .snapBottomRightQuarter: snapFrontWindowQuarter(horizontal: .right, vertical: .down, showFeedback: true)
        case .centerWindow: centerFrontWindow(showFeedback: true)
        case .quickSnapOverlay: toggleQuickSnapOverlay()
        case .tileAllWindows: _ = tileAllOpenWindows(showFeedback: true)
        case .tileDwindle: _ = tileAllOpenWindows(dwindle: true, showFeedback: true)
        case .snapFullGrid: snapFrontWindowFullGrid(showFeedback: true)
        case .undoLastSnap: undoLastSnap(showFeedback: true)
        case .toggleGridEditor:
            if isGridEditorOpen {
                editorController.requestClose()
            } else {
                openGridEditor()
            }
        case .cycleNextLayout: cycleNextLayout(showFeedback: true)
        case .cyclePreviousLayout: cyclePreviousLayout(showFeedback: true)
        case .toggleLockGridLayout: toggleLockGridLayout(showFeedback: true)
        case .togglePause: break
        }
    }

    func toggleLockGridLayout(showFeedback: Bool = false) {
        lockGridLayout.toggle()
        if showFeedback && state.settings.showVisualFeedback,
           let targetDisplay = liveActiveDisplay() ?? displayManager.primaryDisplay {
            overlayController.flashToast(
                on: targetDisplay,
                title: lockGridLayout
                    ? String(localized: "Grid Layout Locked", comment: "Toast title when grid layout is locked")
                    : String(localized: "Grid Layout Unlocked", comment: "Toast title when grid layout is unlocked"),
                subtitle: lockGridLayout
                    ? String(localized: "Dividers protected from accidental resize", comment: "Toast subtitle when grid layout is locked")
                    : String(localized: "Linked window resizing resumed", comment: "Toast subtitle when grid layout is unlocked")
            )
        }
    }

    // MARK: - Excluded Apps

    func addExcludedBundleID(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !excludedBundleIDs.contains(trimmed) else {
            return
        }
        state.settings.excludedBundleIdentifiers.append(trimmed)
        state.settings.excludedBundleIdentifiers.sort()
        excludedBundleIDs.insert(trimmed)
        windowManager.removeTrackedWindows(forBundleID: trimmed)
        persist()
        syncObservedWindowRules()
    }

    func removeExcludedBundleID(_ bundleID: String) {
        guard excludedBundleIDs.contains(bundleID) else { return }
        state.settings.excludedBundleIdentifiers.removeAll { $0 == bundleID }
        excludedBundleIDs.remove(bundleID)
        persist()
        syncObservedWindowRules()
    }

    // MARK: - Layout Selection & Quick Track Editing

    func selectLayout(
        _ layout: GridLayout,
        for display: DisplayInfo? = nil,
        scope: LayoutAssignmentScope = .activeWorkspace
    ) {
        let targetDisplay = display ?? liveActiveDisplay() ?? displayManager.primaryDisplay
        let displayID = targetDisplay?.id ?? activeDisplayID
        let targetSpaceID = resolveSpaceID(for: displayID, scope: scope)
        let previousLayout = state.layout(forDisplayID: displayID, spaceID: targetSpaceID)

        state.assign(layoutID: layout.id, toDisplayID: displayID, spaceID: targetSpaceID)
        persist()

        if let targetDisplay {
            let shouldRealign = !state.settings.isPaused
                && (targetSpaceID == nil || targetSpaceID == activeSpaceID(forDisplayID: targetDisplay.id))
            if shouldRealign {
                windowManager.realignSnappedWindows(
                    on: targetDisplay,
                    spaceID: targetSpaceID ?? activeSpaceID(forDisplayID: targetDisplay.id),
                    from: previousLayout,
                    to: layout,
                    excludingBundleIDs: excludedBundleIDs
                )
            }
            if editorController.isOpen {
                editorController.syncExternalLayoutSelection(
                    layout,
                    onDisplayID: targetDisplay.id,
                    allLayouts: state.layouts
                )
            }
        }
    }

    func clearWorkspaceAssignment(for display: DisplayInfo? = nil, spaceID: String? = nil) {
        let targetDisplay = display ?? liveActiveDisplay() ?? displayManager.primaryDisplay
        let displayID = targetDisplay?.id ?? activeDisplayID
        guard let resolvedSpaceID = spaceID ?? activeSpaceID(forDisplayID: displayID) else {
            return
        }
        let previousLayout = state.layout(forDisplayID: displayID, spaceID: resolvedSpaceID)
        state.clearWorkspaceAssignment(forDisplayID: displayID, spaceID: resolvedSpaceID)
        let updatedLayout = state.layout(forDisplayID: displayID, spaceID: resolvedSpaceID)
        persist()

        if let targetDisplay,
           !state.settings.isPaused,
           resolvedSpaceID == activeSpaceID(forDisplayID: targetDisplay.id) {
            windowManager.realignSnappedWindows(
                on: targetDisplay,
                spaceID: resolvedSpaceID,
                from: previousLayout,
                to: updatedLayout,
                excludingBundleIDs: excludedBundleIDs
            )
        }
    }

    func addTrack(axis: TrackAxis, for display: DisplayInfo? = nil, scope: LayoutAssignmentScope = .activeWorkspace) {
        mutateLayout(for: display, scope: scope) { layout in
            _ = layout.addTrack(axis: axis)
        }
    }

    func removeTrack(axis: TrackAxis, for display: DisplayInfo? = nil, scope: LayoutAssignmentScope = .activeWorkspace) {
        mutateLayout(for: display, scope: scope) { layout in
            _ = layout.removeTrack(axis: axis)
        }
    }

    func equalizeActiveLayout(for display: DisplayInfo? = nil, scope: LayoutAssignmentScope = .activeWorkspace) {
        mutateLayout(for: display, scope: scope) { layout in
            layout.equalize()
        }
    }

    func setWindowGap(
        _ gap: Double,
        for display: DisplayInfo? = nil,
        scope: LayoutAssignmentScope = .activeWorkspace,
        deferPersist: Bool = false
    ) {
        let clamped = min(max(gap, 0), 48)
        mutateLayout(for: display, scope: scope, deferPersist: deferPersist) { layout in
            layout.cellGap = clamped
        }
    }

    func setOuterMargin(
        _ margin: Double,
        for display: DisplayInfo? = nil,
        scope: LayoutAssignmentScope = .activeWorkspace,
        deferPersist: Bool = false
    ) {
        let clamped = min(max(margin, 0), 48)
        mutateLayout(for: display, scope: scope, deferPersist: deferPersist) { layout in
            layout.outerMargin = clamped
        }
    }

    // MARK: - Import / Export Layouts & Updates

    func exportLayouts(to url: URL) throws {
        let data = try PresetStore.exportLayoutsData(state.layouts)
        try data.write(to: url, options: .atomic)
    }

    @discardableResult
    func importLayouts(from url: URL) throws -> Int {
        let data = try Data(contentsOf: url)
        let imported = try PresetStore.importLayouts(from: data)
        let processedCount = state.mergeImportedLayouts(imported)
        persist()
        return processedCount
    }

    func checkForUpdates(presentAlert: Bool = true) {
        Task { @MainActor [weak self] in
            await self?.updateChecker.checkForUpdates(presentAlert: presentAlert)
        }
    }

    func installAvailableUpdate(presentErrorAlert: Bool = true) {
        Task { @MainActor [weak self] in
            await self?.updateChecker.installUpdate(presentErrorAlert: presentErrorAlert)
        }
    }

    // MARK: - Windows (Editor & Settings)

    func openSettings(initialTab: SettingsTab? = nil) {
        overlayController.dismissQuickSnapPicker(invokeCancel: false)
        settingsController.show(model: self, initialTab: initialTab)
    }

    func openGridEditor(
        for display: DisplayInfo? = nil,
        scope: LayoutAssignmentScope = .activeWorkspace
    ) {
        displayManager.refresh()
        spaceManager.refresh()
        guard let targetDisplay = display ?? liveActiveDisplay() ?? displayManager.primaryDisplay else {
            return
        }

        isGridEditorOpen = true
        overlayController.hide()

        let resolvedScope: (DisplayInfo) -> (spaceID: String?, label: String?) = { [weak self] chosenDisplay in
            guard let self else { return (nil, nil) }
            switch scope {
            case .displayDefault:
                return (nil, String(localized: "Monitor Default", comment: "Badge showing Grid Editor is editing the monitor default grid"))
            case .workspace(let explicitSpaceID):
                if chosenDisplay.id == targetDisplay.id {
                    let space = self.spaceManager.space(withID: explicitSpaceID, onDisplayID: chosenDisplay.id)
                    let name = space.map { self.displayName(for: $0) }
                        ?? self.state.customName(forSpaceID: explicitSpaceID)
                        ?? String(localized: "Workspace", comment: "Fallback workspace name")
                    return (explicitSpaceID, name)
                }
                let active = self.activeSpace(forDisplayID: chosenDisplay.id)
                return (active?.id, active.map { self.displayName(for: $0) })
            case .activeWorkspace:
                let active = self.activeSpace(forDisplayID: chosenDisplay.id)
                return (active?.id, active.map { self.displayName(for: $0) })
            }
        }

        editorController.open(
            displays: displayManager.displays,
            targetDisplay: targetDisplay,
            allLayouts: state.layouts,
            layoutForDisplay: { [weak self] chosenDisplay in
                let targetSpace = resolvedScope(chosenDisplay).spaceID
                return self?.state.layout(forDisplayID: chosenDisplay.id, spaceID: targetSpace) ?? .defaultTwoByFour()
            },
            workspaceLabelForDisplay: { chosenDisplay in
                resolvedScope(chosenDisplay).label
            },
            onSaveAndApply: { [weak self] savedLayout, savedDisplay in
                guard let self else { return }
                let targetSpaceID = resolvedScope(savedDisplay).spaceID
                let previousLayout = self.state.layout(forDisplayID: savedDisplay.id, spaceID: targetSpaceID)
                self.state.upsertLayout(savedLayout)
                self.state.assign(layoutID: savedLayout.id, toDisplayID: savedDisplay.id, spaceID: targetSpaceID)
                self.persist()
                if !self.state.settings.isPaused,
                   targetSpaceID == nil || targetSpaceID == self.activeSpaceID(forDisplayID: savedDisplay.id) {
                    self.windowManager.realignSnappedWindows(
                        on: savedDisplay,
                        spaceID: targetSpaceID ?? self.activeSpaceID(forDisplayID: savedDisplay.id),
                        from: previousLayout,
                        to: savedLayout,
                        excludingBundleIDs: self.excludedBundleIDs
                    )
                }
            },
            onSaveLayoutOnly: { [weak self] savedLayout, savedDisplay in
                guard let self else { return }
                let targetSpaceID = resolvedScope(savedDisplay).spaceID
                let previousLayout = self.state.layout(forDisplayID: savedDisplay.id, spaceID: targetSpaceID)
                self.state.upsertLayout(savedLayout)
                self.persist()
                if !self.state.settings.isPaused,
                   previousLayout.id == savedLayout.id,
                   targetSpaceID == nil || targetSpaceID == self.activeSpaceID(forDisplayID: savedDisplay.id) {
                    self.windowManager.realignSnappedWindows(
                        on: savedDisplay,
                        spaceID: targetSpaceID ?? self.activeSpaceID(forDisplayID: savedDisplay.id),
                        from: previousLayout,
                        to: savedLayout,
                        excludingBundleIDs: self.excludedBundleIDs
                    )
                }
            },
            onCreateLayout: { [weak self] newLayout, createdDisplay in
                guard let self else { return }
                let targetSpaceID = resolvedScope(createdDisplay).spaceID
                self.state.upsertLayout(newLayout)
                self.state.assign(layoutID: newLayout.id, toDisplayID: createdDisplay.id, spaceID: targetSpaceID)
                self.persist()
            },
            onDeleteLayout: { [weak self] layoutID in
                guard let self else { return false }
                let deleted = self.state.deleteLayout(id: layoutID)
                if deleted {
                    self.persist()
                }
                return deleted
            },
            onResetAllLayouts: { [weak self] in
                self?.resetAllLayoutsToDefaults() ?? GridLayout.starterPresets()
            },
            onClose: { [weak self] in
                self?.isGridEditorOpen = false
                self?.resetAutomaticMembership()
            }
        )
    }

    // MARK: - Permissions & Monitoring

    func refreshAccessibilityStatus() {
        let hadAccess = hasAccessibilityAccess
        hasAccessibilityAccess = AccessibilityPermissions.isTrusted
        if hasAccessibilityAccess {
            permissionPollTask?.cancel()
            permissionPollTask = nil
            syncDragMonitorState()
            if !hadAccess { syncObservedWindowRules() }
        } else {
            dragMonitor?.stop()
            isDragMonitorActive = false
            syncObservedWindowRules()
        }
    }

    func requestAccessibilityAccess() {
        hasAccessibilityAccess = AccessibilityPermissions.requestAccessIfNeeded()
        if hasAccessibilityAccess {
            syncDragMonitorState()
            syncObservedWindowRules()
        } else {
            AccessibilityPermissions.openSystemSettings()
            permissionPollTask?.cancel()
            permissionPollTask = nil
            startPermissionPolling()
        }
    }

    // MARK: - Private Helpers

    private func syncDragMonitorState() {
        guard let dragMonitor else { return }
        let linkedResizeActive = state.settings.enableLinkedWindowResizing && !state.settings.lockGridLayout
        let shouldMonitor = !state.settings.isPaused
            && (isDragToSnapEnabled || linkedResizeActive || state.settings.restoreSizeOnUnsnap)
        if hasAccessibilityAccess && shouldMonitor {
            isDragMonitorActive = dragMonitor.start()
        } else {
            dragMonitor.stop()
            isDragMonitorActive = false
        }
    }

    private func frontmostWindow() -> ManagedWindow? {
        windowManager.frontmostWindow(excludingBundleIDs: excludedBundleIDs)
    }

    private func displayForWindow(_ window: ManagedWindow) -> DisplayInfo? {
        if let frame = windowManager.frame(of: window),
           let display = displayManager.display(forAXWindowFrame: frame) {
            return display
        }
        return displayManager.primaryDisplay
    }

    private func transformFrontWindowTarget(
        showFeedback: Bool,
        _ transform: (SnapTarget, GridLayout, CGRect) -> SnapTarget
    ) {
        guard ensureAccessibility(), !state.settings.isPaused else { return }
        dragMonitor?.cancelPendingSettle()
        guard let window = frontmostWindow(),
              let currentFrame = windowManager.frame(of: window),
              let display = displayManager.display(forAXWindowFrame: currentFrame) ?? displayManager.primaryDisplay else {
            return
        }

        setCachedActiveDisplayID(display.id)
        let spaceID = activeSpaceID(forDisplayID: display.id)
        let layout = state.layout(forDisplayID: display.id, spaceID: spaceID)
        let currentTarget = FrameCalculator.nearestTarget(
            for: currentFrame,
            in: layout,
            containerRect: display.visibleFrameAX
        )
        let nextTarget = transform(currentTarget, layout, display.visibleFrameAX)
        let success = windowManager.snap(window, to: nextTarget, in: layout, on: display, spaceID: spaceID)
        if success && showFeedback && state.settings.showVisualFeedback {
            overlayController.flashSnapFeedback(on: display, layout: layout, target: nextTarget)
        }
    }

    private func resolveSpaceID(for displayID: String, scope: LayoutAssignmentScope) -> String? {
        switch scope {
        case .activeWorkspace:
            activeSpaceID(forDisplayID: displayID)
        case .workspace(let explicitSpaceID):
            explicitSpaceID.isEmpty ? nil : explicitSpaceID
        case .displayDefault:
            nil
        }
    }

    private func mutateActiveLayout(_ edit: (inout GridLayout) -> Void) {
        mutateLayout(for: nil, scope: .activeWorkspace, edit)
    }

    private func mutateLayout(
        for display: DisplayInfo?,
        scope: LayoutAssignmentScope = .activeWorkspace,
        deferPersist: Bool = false,
        _ edit: (inout GridLayout) -> Void
    ) {
        let targetDisplay = display ?? liveActiveDisplay() ?? displayManager.primaryDisplay
        let displayID = targetDisplay?.id ?? activeDisplayID
        let targetSpaceID = resolveSpaceID(for: displayID, scope: scope)
        let previousLayout = state.layout(forDisplayID: displayID, spaceID: targetSpaceID)
        var editedLayout = previousLayout
        edit(&editedLayout)
        guard editedLayout != previousLayout else { return }

        // Preserve factory Default presets: editing spacing/tracks on a Default layout forks a new Custom grid.
        let finalLayout: GridLayout
        if previousLayout.isDefault {
            finalLayout = GridLayout(
                id: UUID(),
                name: state.uniqueLayoutName(startingWith: "\(previousLayout.name) Custom"),
                columnDividers: editedLayout.columnDividers,
                rowDividers: editedLayout.rowDividers,
                outerMargin: editedLayout.outerMargin,
                cellGap: editedLayout.cellGap,
                minTrackFraction: editedLayout.minTrackFraction,
                mosaicRoot: editedLayout.mosaicRoot,
                isDefault: false
            )
            state.upsertLayout(finalLayout)
            state.assign(layoutID: finalLayout.id, toDisplayID: displayID, spaceID: targetSpaceID)
        } else {
            finalLayout = editedLayout
            state.upsertLayout(finalLayout)
        }
        persist(deferred: deferPersist)

        if let targetDisplay {
            if !state.settings.isPaused,
               targetSpaceID == nil || targetSpaceID == activeSpaceID(forDisplayID: targetDisplay.id) {
                windowManager.realignSnappedWindows(
                    on: targetDisplay,
                    spaceID: targetSpaceID ?? activeSpaceID(forDisplayID: targetDisplay.id),
                    from: previousLayout,
                    to: finalLayout,
                    excludingBundleIDs: excludedBundleIDs
                )
            }
            if editorController.isOpen {
                editorController.syncExternalLayoutSelection(
                    finalLayout,
                    onDisplayID: targetDisplay.id,
                    allLayouts: state.layouts
                )
            }
        }
    }

    /// Projects a window rectangle proportionally from `srcBounds` into `dstBounds` across displays.
    static func projectFrame(_ frame: CGRect, from srcBounds: CGRect, to dstBounds: CGRect) -> CGRect {
        let normX = srcBounds.width > 0 ? (frame.minX - srcBounds.minX) / srcBounds.width : 0
        let normY = srcBounds.height > 0 ? (frame.minY - srcBounds.minY) / srcBounds.height : 0
        let normW = srcBounds.width > 0 ? frame.width / srcBounds.width : 0.5
        let normH = srcBounds.height > 0 ? frame.height / srcBounds.height : 0.5
        return CGRect(
            x: dstBounds.minX + normX * dstBounds.width,
            y: dstBounds.minY + normY * dstBounds.height,
            width: max(1, normW * dstBounds.width),
            height: max(1, normH * dstBounds.height)
        )
    }

    private func ensureAccessibility() -> Bool {
        refreshAccessibilityStatus()
        guard hasAccessibilityAccess else {
            requestAccessibilityAccess()
            return false
        }
        return true
    }

    private func startPermissionPolling() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { [weak self] in
            var intervalSeconds: Double = 1.5
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(intervalSeconds))
                guard let self else { return }
                if AccessibilityPermissions.isTrusted {
                    self.hasAccessibilityAccess = true
                    self.permissionPollTask = nil
                    self.syncDragMonitorState()
                    self.syncObservedWindowRules()
                    return
                }
                intervalSeconds = min(intervalSeconds * 2.0, 10.0)
            }
        }
    }

    /// Flushes any pending debounced state save immediately (e.g., when releasing a Settings slider or quitting).
    func flushPendingPersist() {
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        guard hasPendingDeferredPersist else { return }
        hasPendingDeferredPersist = false
        saveStateToDisk()
    }

    private func persist(deferred: Bool = false) {
        if deferred {
            hasPendingDeferredPersist = true
            persistDebounceTask?.cancel()
            persistDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled else { return }
                self.flushPendingPersist()
            }
            return
        }
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        hasPendingDeferredPersist = false
        saveStateToDisk()
    }

    private func saveStateToDisk() {
        do {
            try store.save(state)
        } catch {
            Self.logger.error("Failed to persist workspace state: \(error.localizedDescription, privacy: .public)")
        }
    }
}
