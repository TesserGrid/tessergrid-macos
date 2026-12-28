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
    /// When `true`, displays the active workspace or custom macOS Space name next to the menu bar icon.
    public var showWorkspaceNameInMenuBar: Bool
    /// Whether to start TesserGrid automatically at macOS login.
    public var launchAtLogin: Bool
    /// Bundle identifiers ignored by drag-to-snap and shortcuts.
    public var excludedBundleIdentifiers: [String]
    /// Global keyboard shortcut bindings keyed by action raw value.
    public var shortcuts: [ShortcutAction: ShortcutBinding]

    public init(
        enableDragToSnap: Bool = true,
        dragTrigger: DragTriggerModifier = .command,
        sweepModifier: SweepModifier = .automatic,
        dividerSpanThreshold: Double = 24,
        enableDividerAutoSpan: Bool = true,
        enableLinkedWindowResizing: Bool = true,
        lockGridLayout: Bool = false,
        showWorkspaceNameInMenuBar: Bool = false,
        launchAtLogin: Bool = false,
        excludedBundleIdentifiers: [String] = [],
        shortcuts: [ShortcutAction: ShortcutBinding] = ShortcutBinding.defaults
    ) {
        self.enableDragToSnap = enableDragToSnap
        self.dragTrigger = dragTrigger
        self.sweepModifier = sweepModifier
        self.dividerSpanThreshold = dividerSpanThreshold.isFinite ? max(0, dividerSpanThreshold) : 24
        self.enableDividerAutoSpan = enableDividerAutoSpan
        self.enableLinkedWindowResizing = enableLinkedWindowResizing
        self.lockGridLayout = lockGridLayout
        self.showWorkspaceNameInMenuBar = showWorkspaceNameInMenuBar
        self.launchAtLogin = launchAtLogin
        self.excludedBundleIdentifiers = excludedBundleIdentifiers
        self.shortcuts = shortcuts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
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
    }
}
