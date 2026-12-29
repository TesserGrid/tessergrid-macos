import Foundation

/// A per-application auto-snap rule that automatically places newly opened windows
/// into a preferred tile (and optional display/layout) on launch or window creation.
public struct WindowRule: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let maxTileIndex = 36

    public var id: UUID
    /// Target application bundle identifier (e.g. `"com.apple.Terminal"`).
    public var bundleIdentifier: String
    /// Optional case-insensitive substring matched against the window's title (`nil` matches any title).
    public var windowTitleContains: String?
    /// 1-based tile index (`1...36`) in the resolved grid layout.
    public var tileIndex: Int
    /// Optional `GridLayout.id` used when snapping this rule (`nil` uses the display/Space's active layout).
    public var layoutID: UUID?
    /// Optional stable display identifier (`nil` uses whichever display the window opens on).
    public var displayID: String?
    /// Whether this rule is currently active.
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        windowTitleContains: String? = nil,
        tileIndex: Int = 1,
        layoutID: UUID? = nil,
        displayID: String? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = windowTitleContains?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.windowTitleContains = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        self.tileIndex = min(max(tileIndex, 1), Self.maxTileIndex)
        self.layoutID = layoutID
        let trimmedDisplay = displayID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayID = (trimmedDisplay?.isEmpty == false) ? trimmedDisplay : nil
        self.isEnabled = isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        let windowTitleContains = try container.decodeIfPresent(String.self, forKey: .windowTitleContains)
        let tileIndex = try container.decodeIfPresent(Int.self, forKey: .tileIndex) ?? 1
        let layoutID = try container.decodeIfPresent(UUID.self, forKey: .layoutID)
        let displayID = try container.decodeIfPresent(String.self, forKey: .displayID)
        let isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.init(
            id: id,
            bundleIdentifier: bundleIdentifier,
            windowTitleContains: windowTitleContains,
            tileIndex: tileIndex,
            layoutID: layoutID,
            displayID: displayID,
            isEnabled: isEnabled
        )
    }

    /// Returns `true` when this rule is enabled and matches `bundleIdentifier` and optional `windowTitle`.
    public func matches(bundleIdentifier candidateBundleID: String, windowTitle: String?) -> Bool {
        guard isEnabled, !bundleIdentifier.isEmpty else { return false }
        guard candidateBundleID.caseInsensitiveCompare(bundleIdentifier) == .orderedSame else {
            return false
        }
        if let filter = windowTitleContains, !filter.isEmpty {
            guard let title = windowTitle,
                  title.localizedCaseInsensitiveContains(filter) else {
                return false
            }
        }
        return true
    }
}
