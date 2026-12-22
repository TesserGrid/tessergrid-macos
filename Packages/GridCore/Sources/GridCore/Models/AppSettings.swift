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

/// User-configurable preferences persisted alongside grid layouts.
public struct AppSettings: Codable, Equatable, Hashable, Sendable {
    /// Whether the Drag-to-Snap overlay is enabled when dragging windows.
    public var enableDragToSnap: Bool
    /// Key held during window drag to reveal the snap overlay (`command` by default).
    public var dragTrigger: DragTriggerModifier
    /// Distance in points from a divider that triggers multi-cell auto-spanning.
    public var dividerSpanThreshold: Double
    /// Whether hovering near a divider/intersection automatically spans neighboring cells.
    public var enableDividerAutoSpan: Bool
    /// Whether resizing a snapped window's edge automatically realigns adjacent snapped windows.
    public var enableLinkedWindowResizing: Bool
    /// When `true`, blocks all automatic grid divider resizing outside the Grid Editor (including during drags/sweeps).
    public var lockGridLayout: Bool
    /// Whether to start TesserGrid automatically at macOS login.
    public var launchAtLogin: Bool
    /// Bundle identifiers ignored by drag-to-snap and shortcuts.
    public var excludedBundleIdentifiers: [String]
    /// Global keyboard shortcut bindings keyed by action raw value.
    public var shortcuts: [ShortcutAction: ShortcutBinding]

    public init(
        enableDragToSnap: Bool = true,
        dragTrigger: DragTriggerModifier = .command,
        dividerSpanThreshold: Double = 24,
        enableDividerAutoSpan: Bool = true,
        enableLinkedWindowResizing: Bool = true,
        lockGridLayout: Bool = false,
        launchAtLogin: Bool = false,
        excludedBundleIdentifiers: [String] = [],
        shortcuts: [ShortcutAction: ShortcutBinding] = ShortcutBinding.defaults
    ) {
        self.enableDragToSnap = enableDragToSnap
        self.dragTrigger = dragTrigger
        self.dividerSpanThreshold = max(0, dividerSpanThreshold)
        self.enableDividerAutoSpan = enableDividerAutoSpan
        self.enableLinkedWindowResizing = enableLinkedWindowResizing
        self.lockGridLayout = lockGridLayout
        self.launchAtLogin = launchAtLogin
        self.excludedBundleIdentifiers = excludedBundleIdentifiers
        self.shortcuts = shortcuts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enableDragToSnap = try container.decodeIfPresent(Bool.self, forKey: .enableDragToSnap) ?? true
        self.dragTrigger = try container.decodeIfPresent(DragTriggerModifier.self, forKey: .dragTrigger) ?? .command
        self.dividerSpanThreshold = max(
            0,
            try container.decodeIfPresent(Double.self, forKey: .dividerSpanThreshold) ?? 24
        )
        self.enableDividerAutoSpan = try container.decodeIfPresent(Bool.self, forKey: .enableDividerAutoSpan) ?? true
        self.enableLinkedWindowResizing = try container.decodeIfPresent(
            Bool.self,
            forKey: .enableLinkedWindowResizing
        ) ?? true
        self.lockGridLayout = try container.decodeIfPresent(Bool.self, forKey: .lockGridLayout) ?? false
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
