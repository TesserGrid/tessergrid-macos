import Foundation

/// A user-defined logical workspace (e.g. "Work", "Comms", "Personal") pairing a name,
/// optional grid layout, optional assigned applications, and an optional global hotkey.
public struct LogicalWorkspace: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let recommendedSymbols: [String] = [
        "briefcase.fill",
        "bubble.left.and.bubble.right.fill",
        "house.fill",
        "hammer.fill",
        "terminal.fill",
        "sparkles",
        "paintbrush.fill",
        "book.fill",
        "music.note",
        "globe"
    ]

    /// Human-readable labels for `recommendedSymbols` used in menus and VoiceOver.
    public static func symbolDisplayName(for symbolName: String) -> String {
        switch symbolName {
        case "briefcase.fill": "Work (Briefcase)"
        case "bubble.left.and.bubble.right.fill": "Comms (Chat)"
        case "house.fill": "Personal (Home)"
        case "hammer.fill": "Build (Tools)"
        case "terminal.fill": "Code (Terminal)"
        case "sparkles": "Focus (Sparkles)"
        case "paintbrush.fill": "Design (Brush)"
        case "book.fill": "Reading (Book)"
        case "music.note": "Media (Music)"
        case "globe": "Web (Globe)"
        default: symbolName
        }
    }

    public var id: UUID
    public var name: String
    public var symbolName: String
    /// Optional `GridLayout.id` automatically applied when activating this workspace.
    public var layoutID: UUID?
    /// Bundle identifiers of applications belonging to this workspace.
    public var assignedBundleIdentifiers: [String]
    /// When `true` and `assignedBundleIdentifiers` is non-empty, hides other regular apps on switch.
    public var hideOtherApps: Bool
    /// Optional global keyboard shortcut (e.g., `⌥W`) to switch straight to this workspace.
    public var shortcut: ShortcutBinding?
    /// Optional global keyboard shortcut (e.g., `⇧⌥W`) to send the focused window's app into this workspace.
    public var moveWindowShortcut: ShortcutBinding?

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = "briefcase.fill",
        layoutID: UUID? = nil,
        assignedBundleIdentifiers: [String] = [],
        hideOtherApps: Bool = true,
        shortcut: ShortcutBinding? = nil,
        moveWindowShortcut: ShortcutBinding? = nil
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName.isEmpty ? "briefcase.fill" : symbolName
        self.layoutID = layoutID
        self.assignedBundleIdentifiers = Array(Set(assignedBundleIdentifiers.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty })).sorted()
        self.hideOtherApps = hideOtherApps
        self.shortcut = shortcut
        self.moveWindowShortcut = moveWindowShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let name = try container.decode(String.self, forKey: .name)
        let symbolName = try container.decodeIfPresent(String.self, forKey: .symbolName) ?? "briefcase.fill"
        let layoutID = try container.decodeIfPresent(UUID.self, forKey: .layoutID)
        let assignedBundleIdentifiers = try container.decodeIfPresent([String].self, forKey: .assignedBundleIdentifiers) ?? []
        let hideOtherApps = try container.decodeIfPresent(Bool.self, forKey: .hideOtherApps) ?? true
        let shortcut = try container.decodeIfPresent(ShortcutBinding.self, forKey: .shortcut)
        let moveWindowShortcut = try container.decodeIfPresent(ShortcutBinding.self, forKey: .moveWindowShortcut)
        self.init(
            id: id,
            name: name,
            symbolName: symbolName,
            layoutID: layoutID,
            assignedBundleIdentifiers: assignedBundleIdentifiers,
            hideOtherApps: hideOtherApps,
            shortcut: shortcut,
            moveWindowShortcut: moveWindowShortcut
        )
    }

    /// Trimmed display name with a clean fallback if the user cleared the text field.
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Workspace" : trimmed
    }
}
