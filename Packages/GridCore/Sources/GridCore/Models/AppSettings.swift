import Foundation

/// Modifier key required while dragging a window to activate the snap overlay.
public enum DragTriggerModifier: String, Codable, CaseIterable, Hashable, Sendable {
    /// Hold Command while dragging (default).
    case command
    /// Hold Shift while dragging.
    case shift
    /// Hold Option (Alt) while dragging.
    case option
    /// Hold Control while dragging.
    case control
    /// Always activate the snap overlay when dragging a window (no modifier needed).
    case none

    public var displayName: String {
        switch self {
        case .shift: "Shift (⇧)"
        case .option: "Option (⌥)"
        case .control: "Control (⌃)"
        case .command: "Command (⌘)"
        case .none: "None (Always on Drag)"
        }
    }
}

/// Secondary modifier key held while dragging to sweep across multiple grid tiles.
public enum SweepModifier: String, Codable, CaseIterable, Hashable, Sendable {
    /// Automatically chooses Option (⌥), or Shift (⇧) when Option is the drag activation key.
    case automatic
    case option
    case shift
    case control
    case command

    public var displayName: String {
        switch self {
        case .automatic: "Automatic (⌥ / ⇧)"
        case .option: "Option (⌥)"
        case .shift: "Shift (⇧)"
        case .control: "Control (⌃)"
        case .command: "Command (⌘)"
        }
    }
}

/// User-configurable preferences persisted alongside grid layouts.
public struct AppSettings: Codable, Equatable, Hashable, Sendable {
    /// Master pause switch suspending drag-to-snap, linked resizing, and global hotkeys (except `togglePause`).
    public var isPaused: Bool
    /// Whether the Drag-to-Snap overlay is enabled when dragging windows.
    public var enableDragToSnap: Bool
    /// Key held during window drag to reveal the snap overlay (`command` by default).
    public var dragTrigger: DragTriggerModifier
    /// Secondary key held while dragging to sweep across multi-tile rectangles (`automatic` by default).
    public var sweepModifier: SweepModifier
    /// Distance in points from a divider that triggers multi-cell auto-spanning.
    public var dividerSpanThreshold: Double
    /// Whether hovering near a divider/intersection automatically spans neighboring cells.
    public var enableDividerAutoSpan: Bool
    /// Whether resizing a snapped window's edge automatically realigns adjacent snapped windows.
    public var enableLinkedWindowResizing: Bool
    /// When `true`, blocks all automatic grid divider resizing outside the Grid Editor (including during drags/sweeps).
    public var lockGridLayout: Bool
    /// When `true`, restores a snapped window's pre-snap size when dragged away normally (unsnap).
    public var restoreSizeOnUnsnap: Bool
    /// When `true`, dragging a window to the top screen edge shows the snap grid, and left/right edges snap to halves.
    public var enableEdgeSnapping: Bool
    /// Optional activation delay in milliseconds (`0...500`) before showing the overlay when `dragTrigger == .none`.
    public var dragActivationDelayMs: Int
    /// Whether to show snap flash & Liquid Glass toast HUDs for keyboard actions.
    public var showVisualFeedback: Bool
    /// Opacity multiplier (`0.4...1.0`) applied to the drag-to-snap overlay.
    public var overlayOpacity: Double
    /// Whether to automatically realign snapped windows when display resolution, arrangement, or Dock visibility changes.
    public var autoRealignOnDisplayChange: Bool
    /// Whether to automatically tile standard windows on each affected display when windows open, close, minimize, or return.
    public var automaticTiling: Bool
    /// Opt-in automatic update checks against GitHub Releases (at most once per 24 hours; off by default).
    public var checkForUpdatesAutomatically: Bool
    /// When `true`, focus switches to the destination Desktop after moving a window to another macOS Space.
    public var followWindowToDesktop: Bool
    /// When `true`, re-snaps a window moved to another Desktop onto that Desktop's active grid layout.
    public var realignWindowOnDesktopMove: Bool
    /// When `true`, displays the active workspace or custom macOS Space name next to the menu bar icon.
    public var showWorkspaceNameInMenuBar: Bool
    /// Whether to start TesserGrid automatically at macOS login.
    public var launchAtLogin: Bool
    /// Bundle identifiers ignored by drag-to-snap and shortcuts.
    public var excludedBundleIdentifiers: [String]
    /// Global keyboard shortcut bindings keyed by action raw value.
    public var shortcuts: [ShortcutAction: ShortcutBinding]
    /// Actions explicitly cleared by the user so future schema migrations will not re-seed their defaults.
    public var clearedShortcutActions: Set<ShortcutAction>

    public init(
        isPaused: Bool = false,
        enableDragToSnap: Bool = true,
        dragTrigger: DragTriggerModifier = .command,
        sweepModifier: SweepModifier = .automatic,
        dividerSpanThreshold: Double = 24,
        enableDividerAutoSpan: Bool = true,
        enableLinkedWindowResizing: Bool = true,
        lockGridLayout: Bool = false,
        restoreSizeOnUnsnap: Bool = true,
        enableEdgeSnapping: Bool = false,
        dragActivationDelayMs: Int = 0,
        showVisualFeedback: Bool = true,
        overlayOpacity: Double = 1.0,
        autoRealignOnDisplayChange: Bool = true,
        automaticTiling: Bool = false,
        checkForUpdatesAutomatically: Bool = false,
        followWindowToDesktop: Bool = true,
        realignWindowOnDesktopMove: Bool = true,
        showWorkspaceNameInMenuBar: Bool = false,
        launchAtLogin: Bool = false,
        excludedBundleIdentifiers: [String] = [],
        shortcuts: [ShortcutAction: ShortcutBinding] = ShortcutBinding.defaults,
        clearedShortcutActions: Set<ShortcutAction> = []
    ) {
        self.isPaused = isPaused
        self.enableDragToSnap = enableDragToSnap
        self.dragTrigger = dragTrigger
        self.sweepModifier = sweepModifier
        self.dividerSpanThreshold = dividerSpanThreshold.isFinite ? max(0, dividerSpanThreshold) : 24
        self.enableDividerAutoSpan = enableDividerAutoSpan
        self.enableLinkedWindowResizing = enableLinkedWindowResizing
        self.lockGridLayout = lockGridLayout
        self.restoreSizeOnUnsnap = restoreSizeOnUnsnap
        self.enableEdgeSnapping = enableEdgeSnapping
        self.dragActivationDelayMs = min(max(dragActivationDelayMs, 0), 500)
        self.showVisualFeedback = showVisualFeedback
        self.overlayOpacity = overlayOpacity.isFinite ? min(max(overlayOpacity, 0.4), 1.0) : 1.0
        self.autoRealignOnDisplayChange = autoRealignOnDisplayChange
        self.automaticTiling = automaticTiling
        self.checkForUpdatesAutomatically = checkForUpdatesAutomatically
        self.followWindowToDesktop = followWindowToDesktop
        self.realignWindowOnDesktopMove = realignWindowOnDesktopMove
        self.showWorkspaceNameInMenuBar = showWorkspaceNameInMenuBar
        self.launchAtLogin = launchAtLogin
        self.excludedBundleIdentifiers = excludedBundleIdentifiers
        self.shortcuts = shortcuts
        self.clearedShortcutActions = clearedShortcutActions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        self.enableDragToSnap = try container.decodeIfPresent(Bool.self, forKey: .enableDragToSnap) ?? true
        self.dragTrigger = try container.decodeIfPresent(DragTriggerModifier.self, forKey: .dragTrigger) ?? .command
        self.sweepModifier = try container.decodeIfPresent(SweepModifier.self, forKey: .sweepModifier) ?? .automatic
        let rawThreshold = try container.decodeIfPresent(Double.self, forKey: .dividerSpanThreshold) ?? 24
        self.dividerSpanThreshold = rawThreshold.isFinite ? max(0, rawThreshold) : 24
        self.enableDividerAutoSpan = try container.decodeIfPresent(Bool.self, forKey: .enableDividerAutoSpan) ?? true
        self.enableLinkedWindowResizing = try container.decodeIfPresent(
            Bool.self,
            forKey: .enableLinkedWindowResizing
        ) ?? true
        self.lockGridLayout = try container.decodeIfPresent(Bool.self, forKey: .lockGridLayout) ?? false
        self.restoreSizeOnUnsnap = try container.decodeIfPresent(Bool.self, forKey: .restoreSizeOnUnsnap) ?? true
        self.enableEdgeSnapping = try container.decodeIfPresent(Bool.self, forKey: .enableEdgeSnapping) ?? false
        let rawDelay = try container.decodeIfPresent(Int.self, forKey: .dragActivationDelayMs) ?? 0
        self.dragActivationDelayMs = min(max(rawDelay, 0), 500)
        self.showVisualFeedback = try container.decodeIfPresent(Bool.self, forKey: .showVisualFeedback) ?? true
        let rawOpacity = try container.decodeIfPresent(Double.self, forKey: .overlayOpacity) ?? 1.0
        self.overlayOpacity = rawOpacity.isFinite ? min(max(rawOpacity, 0.4), 1.0) : 1.0
        self.autoRealignOnDisplayChange = try container.decodeIfPresent(
            Bool.self,
            forKey: .autoRealignOnDisplayChange
        ) ?? true
        self.automaticTiling = try container.decodeIfPresent(Bool.self, forKey: .automaticTiling) ?? false
        self.checkForUpdatesAutomatically = try container.decodeIfPresent(
            Bool.self,
            forKey: .checkForUpdatesAutomatically
        ) ?? false
        self.followWindowToDesktop = try container.decodeIfPresent(Bool.self, forKey: .followWindowToDesktop) ?? true
        self.realignWindowOnDesktopMove = try container.decodeIfPresent(
            Bool.self,
            forKey: .realignWindowOnDesktopMove
        ) ?? true
        self.showWorkspaceNameInMenuBar = try container.decodeIfPresent(
            Bool.self,
            forKey: .showWorkspaceNameInMenuBar
        ) ?? false
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.excludedBundleIdentifiers = try container.decodeIfPresent(
            [String].self,
            forKey: .excludedBundleIdentifiers
        ) ?? []
        self.shortcuts = try container.decodeIfPresent(
            [ShortcutAction: ShortcutBinding].self,
            forKey: .shortcuts
        ) ?? ShortcutBinding.defaults
        self.clearedShortcutActions = try container.decodeIfPresent(
            Set<ShortcutAction>.self,
            forKey: .clearedShortcutActions
        ) ?? []
    }
}
