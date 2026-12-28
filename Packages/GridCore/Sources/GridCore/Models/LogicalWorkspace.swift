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

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = "briefcase.fill",
        layoutID: UUID? = nil,
        assignedBundleIdentifiers: [String] = [],
        hideOtherApps: Bool = true,
        shortcut: ShortcutBinding? = nil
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
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decode(String.self, forKey: .name)
        self.symbolName = try container.decodeIfPresent(String.self, forKey: .symbolName) ?? "briefcase.fill"
        self.layoutID = try container.decodeIfPresent(UUID.self, forKey: .layoutID)
        self.assignedBundleIdentifiers = try container.decodeIfPresent([String].self, forKey: .assignedBundleIdentifiers) ?? []
        self.hideOtherApps = try container.decodeIfPresent(Bool.self, forKey: .hideOtherApps) ?? true
        self.shortcut = try container.decodeIfPresent(ShortcutBinding.self, forKey: .shortcut)
    }

    /// Trimmed display name with a clean fallback if the user cleared the text field.
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Workspace" : trimmed
    }
}
