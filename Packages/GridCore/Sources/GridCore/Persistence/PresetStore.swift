import Foundation

/// Full persisted application state: layouts, per-display/per-Space assignments, named workspaces, and preferences.
public struct WorkspaceState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 3

    public var schemaVersion: Int
    public var layouts: [GridLayout]
    /// Maps a stable display identifier (e.g., CGDisplay UUID string) to a `GridLayout.id`.
    public var displayAssignments: [String: UUID]
    /// Maps a composite `(displayID, spaceID)` workspace key (`"<displayID>::<spaceID>"`) to a `GridLayout.id`.
    public var workspaceAssignments: [String: UUID]
    /// Custom user-defined names for macOS Spaces keyed by `spaceID` (e.g. `"SPACE-UUID": "Work"`).
    public var spaceNames: [String: String]
    /// Custom global keyboard shortcuts for switching to specific macOS Spaces keyed by `spaceID`.
    public var spaceShortcuts: [String: ShortcutBinding]
    /// User-defined named app workspaces with optional grid layouts, assigned apps, and global hotkeys.
    public var logicalWorkspaces: [LogicalWorkspace]
    /// Currently active logical workspace ID, or `nil` when operating purely per macOS Space.
    public var activeLogicalWorkspaceID: UUID?
    /// Fallback layout used for displays without an explicit assignment.
    public var defaultLayoutID: UUID
    public var settings: AppSettings

    public static func workspaceAssignmentKey(displayID: String, spaceID: String) -> String {
        "\(displayID)::\(spaceID)"
    }

    public static func extractSpaceID(fromWorkspaceKey key: String) -> String? {
        guard let range = key.range(of: "::", options: .backwards) else { return nil }
        let suffix = String(key[range.upperBound...])
        return suffix.isEmpty ? nil : suffix
    }

    public init(
        schemaVersion: Int = WorkspaceState.currentSchemaVersion,
        layouts: [GridLayout],
        displayAssignments: [String: UUID] = [:],
        workspaceAssignments: [String: UUID] = [:],
        spaceNames: [String: String] = [:],
        spaceShortcuts: [String: ShortcutBinding] = [:],
        logicalWorkspaces: [LogicalWorkspace] = [],
        activeLogicalWorkspaceID: UUID? = nil,
        defaultLayoutID: UUID? = nil,
        settings: AppSettings = AppSettings()
    ) {
        let nonEmptyLayouts = layouts.isEmpty ? GridLayout.starterPresets() : layouts
        self.schemaVersion = schemaVersion
        self.layouts = nonEmptyLayouts
        if let requestedDefault = defaultLayoutID,
           nonEmptyLayouts.contains(where: { $0.id == requestedDefault }) {
            self.defaultLayoutID = requestedDefault
        } else {
            self.defaultLayoutID = nonEmptyLayouts[0].id
        }

        let validIDs = Set(nonEmptyLayouts.map(\.id))
        self.displayAssignments = displayAssignments.filter { validIDs.contains($0.value) }
        self.workspaceAssignments = workspaceAssignments.filter { validIDs.contains($0.value) }
        self.spaceNames = spaceNames.reduce(into: [:]) { result, pair in
            let trimmed = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pair.key.isEmpty && !trimmed.isEmpty {
                result[pair.key] = trimmed
            }
        }
        self.spaceShortcuts = spaceShortcuts.filter { !$0.key.isEmpty && !$0.value.modifiers.isEmpty }
        self.logicalWorkspaces = logicalWorkspaces.map { workspace in
            var copy = workspace
            if let lid = copy.layoutID, !validIDs.contains(lid) {
                copy.layoutID = nil
            }
            return copy
        }
        if let activeID = activeLogicalWorkspaceID,
           self.logicalWorkspaces.contains(where: { $0.id == activeID }) {
            self.activeLogicalWorkspaceID = activeID
        } else {
            self.activeLogicalWorkspaceID = nil
        }
        self.settings = settings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        let layouts = try container.decode([GridLayout].self, forKey: .layouts)
        let displayAssignments = try container.decodeIfPresent([String: UUID].self, forKey: .displayAssignments) ?? [:]
        let workspaceAssignments = try container.decodeIfPresent([String: UUID].self, forKey: .workspaceAssignments) ?? [:]
        let spaceNames = try container.decodeIfPresent([String: String].self, forKey: .spaceNames) ?? [:]
        let spaceShortcuts = try container.decodeIfPresent([String: ShortcutBinding].self, forKey: .spaceShortcuts) ?? [:]
        let logicalWorkspaces = try container.decodeIfPresent([LogicalWorkspace].self, forKey: .logicalWorkspaces) ?? []
        let activeLogicalWorkspaceID = try container.decodeIfPresent(UUID.self, forKey: .activeLogicalWorkspaceID)
        let defaultLayoutID = try container.decodeIfPresent(UUID.self, forKey: .defaultLayoutID)
        let settings = try container.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        self.init(
            schemaVersion: max(schemaVersion, Self.currentSchemaVersion),
            layouts: layouts,
            displayAssignments: displayAssignments,
            workspaceAssignments: workspaceAssignments,
            spaceNames: spaceNames,
            spaceShortcuts: spaceShortcuts,
            logicalWorkspaces: logicalWorkspaces,
            activeLogicalWorkspaceID: activeLogicalWorkspaceID,
            defaultLayoutID: defaultLayoutID,
            settings: settings
        )
    }

    public static func initialDefault() -> WorkspaceState {
        let presets = GridLayout.starterPresets()
        return WorkspaceState(
            layouts: presets,
            displayAssignments: [:],
            workspaceAssignments: [:],
            spaceNames: [:],
            spaceShortcuts: [:],
            logicalWorkspaces: [],
            activeLogicalWorkspaceID: nil,
            defaultLayoutID: presets[0].id,
            settings: AppSettings()
        )
    }

    /// Returns a custom name assigned to `spaceID`, if any.
    public func customName(forSpaceID spaceID: String) -> String? {
        guard let name = spaceNames[spaceID] else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Sets or clears a custom name for `spaceID`.
    public mutating func setCustomName(_ rawName: String?, forSpaceID spaceID: String) {
        guard !spaceID.isEmpty else { return }
        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            spaceNames.removeValue(forKey: spaceID)
        } else {
            spaceNames[spaceID] = trimmed
        }
    }

    /// Returns a custom keyboard shortcut assigned to `spaceID`, if any.
    public func shortcut(forSpaceID spaceID: String) -> ShortcutBinding? {
        spaceShortcuts[spaceID]
    }

    /// Sets or clears a custom keyboard shortcut for `spaceID`.
    public mutating func setShortcut(_ binding: ShortcutBinding?, forSpaceID spaceID: String) {
        guard !spaceID.isEmpty else { return }
        if let binding, !binding.modifiers.isEmpty {
            spaceShortcuts[spaceID] = binding
        } else {
            spaceShortcuts.removeValue(forKey: spaceID)
        }
    }

    /// Inserts or updates a logical workspace by ID.
    public mutating func upsertLogicalWorkspace(_ workspace: LogicalWorkspace) {
        var sanitized = workspace
        if let lid = sanitized.layoutID, !layouts.contains(where: { $0.id == lid }) {
            sanitized.layoutID = nil
        }
        if let idx = logicalWorkspaces.firstIndex(where: { $0.id == sanitized.id }) {
            logicalWorkspaces[idx] = sanitized
        } else {
            logicalWorkspaces.append(sanitized)
        }
    }

    /// Deletes a logical workspace by ID and clears `activeLogicalWorkspaceID` if it was active.
    @discardableResult
    public mutating func deleteLogicalWorkspace(id: UUID) -> Bool {
        guard let idx = logicalWorkspaces.firstIndex(where: { $0.id == id }) else {
            return false
        }
        logicalWorkspaces.remove(at: idx)
        if activeLogicalWorkspaceID == id {
            activeLogicalWorkspaceID = nil
        }
        return true
    }

    /// Returns whether `(displayID, spaceID)` has an explicit workspace-level grid assignment.
    public func hasWorkspaceAssignment(forDisplayID displayID: String, spaceID: String) -> Bool {
        let key = Self.workspaceAssignmentKey(displayID: displayID, spaceID: spaceID)
        guard let assignedID = workspaceAssignments[key] else { return false }
        return layouts.contains(where: { $0.id == assignedID })
    }

    /// Returns the assigned layout for `(displayID, spaceID)`, falling back to `displayID` and then `defaultLayoutID`.
    public func layout(forDisplayID displayID: String, spaceID: String? = nil) -> GridLayout {
        if let spaceID, !spaceID.isEmpty {
            let key = Self.workspaceAssignmentKey(displayID: displayID, spaceID: spaceID)
            if let workspaceLayoutID = workspaceAssignments[key],
               let found = layouts.first(where: { $0.id == workspaceLayoutID }) {
                return found
            }
        }
        if let assignedID = displayAssignments[displayID],
           let found = layouts.first(where: { $0.id == assignedID }) {
            return found
        }
        if let fallback = layouts.first(where: { $0.id == defaultLayoutID }) {
            return fallback
        }
        return layouts[0]
    }

    /// Assigns `layoutID` to `(displayID, spaceID)` when `spaceID` is provided, or to `displayID` otherwise.
    @discardableResult
    public mutating func assign(layoutID: UUID, toDisplayID displayID: String, spaceID: String? = nil) -> Bool {
        guard layouts.contains(where: { $0.id == layoutID }) else { return false }
        if let spaceID, !spaceID.isEmpty {
            let key = Self.workspaceAssignmentKey(displayID: displayID, spaceID: spaceID)
            workspaceAssignments[key] = layoutID
        } else {
            displayAssignments[displayID] = layoutID
        }
        return true
    }

    /// Clears a workspace-specific override so `(displayID, spaceID)` inherits the display's assigned layout.
    public mutating func clearWorkspaceAssignment(forDisplayID displayID: String, spaceID: String) {
        let key = Self.workspaceAssignmentKey(displayID: displayID, spaceID: spaceID)
        workspaceAssignments.removeValue(forKey: key)
    }

    /// Counts persisted workspace overrides, custom names, and shortcuts whose `spaceID` is no longer in `knownSpaceIDs`.
    /// Returns `0` when `knownSpaceIDs` is empty to guard against transient Space query unavailability.
    public func unusedWorkspaceAssignmentCount(knownSpaceIDs: Set<String>) -> Int {
        guard !knownSpaceIDs.isEmpty else { return 0 }
        let staleAssignments = workspaceAssignments.keys.reduce(into: 0) { count, key in
            if let spaceID = Self.extractSpaceID(fromWorkspaceKey: key), !knownSpaceIDs.contains(spaceID) {
                count += 1
            }
        }
        let staleNames = spaceNames.keys.reduce(into: 0) { count, spaceID in
            if !knownSpaceIDs.contains(spaceID) { count += 1 }
        }
        let staleShortcuts = spaceShortcuts.keys.reduce(into: 0) { count, spaceID in
            if !knownSpaceIDs.contains(spaceID) { count += 1 }
        }
        return staleAssignments + staleNames + staleShortcuts
    }

    /// Removes persisted workspace overrides, stale custom Space names, and stale Space shortcuts whose `spaceID`
    /// is no longer in `keepingSpaceIDs`. No-ops and returns `0` when `keepingSpaceIDs` is empty.
    @discardableResult
    public mutating func pruneWorkspaceAssignments(keepingSpaceIDs: Set<String>) -> Int {
        guard !keepingSpaceIDs.isEmpty else { return 0 }
        let beforeAssignments = workspaceAssignments.count
        let beforeNames = spaceNames.count
        let beforeShortcuts = spaceShortcuts.count
        workspaceAssignments = workspaceAssignments.filter { key, _ in
            guard let spaceID = Self.extractSpaceID(fromWorkspaceKey: key) else { return false }
            return keepingSpaceIDs.contains(spaceID)
        }
        spaceNames = spaceNames.filter { keepingSpaceIDs.contains($0.key) }
        spaceShortcuts = spaceShortcuts.filter { keepingSpaceIDs.contains($0.key) }
        return (beforeAssignments - workspaceAssignments.count)
            + (beforeNames - spaceNames.count)
            + (beforeShortcuts - spaceShortcuts.count)
    }

    /// Inserts a new layout or replaces an existing one with the same `id`.
    public mutating func upsertLayout(_ layout: GridLayout) {
        if let idx = layouts.firstIndex(where: { $0.id == layout.id }) {
            layouts[idx] = layout
        } else {
            layouts.append(layout)
        }
    }

    /// Deletes a layout by ID. Refuses to delete the last remaining layout.
    @discardableResult
    public mutating func deleteLayout(id: UUID) -> Bool {
        guard layouts.count > 1,
              let idx = layouts.firstIndex(where: { $0.id == id }) else {
            return false
        }
        layouts.remove(at: idx)
        if defaultLayoutID == id {
            defaultLayoutID = layouts[0].id
        }
        for (displayID, assignedID) in displayAssignments where assignedID == id {
            displayAssignments[displayID] = defaultLayoutID
        }
        workspaceAssignments = workspaceAssignments.filter { $0.value != id }
        for idx in logicalWorkspaces.indices where logicalWorkspaces[idx].layoutID == id {
            logicalWorkspaces[idx].layoutID = nil
        }
        return true
    }

    /// Resets all grid layouts and display/workspace assignments back to the built-in starter presets,
    /// preserving `settings` and App Workspaces (clearing any layout references to deleted layouts).
    public mutating func resetLayoutsToDefaults() {
        let presets = GridLayout.starterPresets()
        let validIDs = Set(presets.map(\.id))
        layouts = presets
        defaultLayoutID = presets[0].id
        displayAssignments = [:]
        workspaceAssignments = [:]
        for idx in logicalWorkspaces.indices {
            if let lid = logicalWorkspaces[idx].layoutID, !validIDs.contains(lid) {
                logicalWorkspaces[idx].layoutID = nil
            }
        }
    }
}

/// Portable JSON bundle used when exporting/importing grid layouts across Macs.
public struct LayoutsExportBundle: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let exportedAt: Date
    public let layouts: [GridLayout]

    public init(
        formatVersion: Int = LayoutsExportBundle.currentFormatVersion,
        exportedAt: Date = Date(),
        layouts: [GridLayout]
    ) {
        self.formatVersion = formatVersion
        self.exportedAt = exportedAt
        self.layouts = layouts
    }
}

/// Errors raised when reading or validating persisted workspace state.
public enum PresetStoreError: Error, LocalizedError, Sendable {
    case fileTooLarge(bytes: Int, limit: Int)
    case emptyImport

    public var errorDescription: String? {
        switch self {
        case .fileTooLarge(let bytes, let limit):
            "State file size (\(bytes) bytes) exceeds safety limit (\(limit) bytes)."
        case .emptyImport:
            "The selected file does not contain any grid layouts."
        }
    }
}

/// JSON file store for `WorkspaceState`.
public struct PresetStore: Sendable {
    /// Safety cap (2 MB) preventing malformed or unexpectedly massive files from exhausting memory.
    public static let maxFileSizeBytes = 2 * 1024 * 1024

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Encodes `layouts` as pretty-printed JSON suitable for sharing across Macs.
    public static func exportLayoutsData(_ layouts: [GridLayout]) throws -> Data {
        let bundle = LayoutsExportBundle(layouts: layouts)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(bundle)
    }

    /// Decodes layouts from an exported `LayoutsExportBundle`, a full `WorkspaceState`, or a bare `[GridLayout]` array.
    public static func importLayouts(from data: Data) throws -> [GridLayout] {
        if data.count > Self.maxFileSizeBytes {
            throw PresetStoreError.fileTooLarge(bytes: data.count, limit: Self.maxFileSizeBytes)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let decodedLayouts: [GridLayout]
        if let bundle = try? decoder.decode(LayoutsExportBundle.self, from: data) {
            decodedLayouts = bundle.layouts
        } else if let state = try? decoder.decode(WorkspaceState.self, from: data) {
            decodedLayouts = state.layouts
        } else {
            decodedLayouts = try decoder.decode([GridLayout].self, from: data)
        }

        guard !decodedLayouts.isEmpty else {
            throw PresetStoreError.emptyImport
        }
        return decodedLayouts
    }

    /// Default storage path: `~/Library/Application Support/TesserGrid/state.json`.
    public static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("TesserGrid", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
    }

    public static func `default`() -> PresetStore {
        PresetStore(fileURL: defaultFileURL())
    }

    /// Loads persisted state, returning `WorkspaceState.initialDefault()` if the file does not exist yet.
    public func load() throws -> WorkspaceState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return .initialDefault()
        }
        let attributes = try fm.attributesOfItem(atPath: fileURL.path)
        if let size = (attributes[.size] as? NSNumber)?.intValue, size > Self.maxFileSizeBytes {
            throw PresetStoreError.fileTooLarge(bytes: size, limit: Self.maxFileSizeBytes)
        }
        let data = try Data(contentsOf: fileURL)
        if data.count > Self.maxFileSizeBytes {
            throw PresetStoreError.fileTooLarge(bytes: data.count, limit: Self.maxFileSizeBytes)
        }
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(WorkspaceState.self, from: data)
        // Re-validate invariants through designated initializer
        return WorkspaceState(
            schemaVersion: decoded.schemaVersion,
            layouts: decoded.layouts,
            displayAssignments: decoded.displayAssignments,
            workspaceAssignments: decoded.workspaceAssignments,
            spaceNames: decoded.spaceNames,
            spaceShortcuts: decoded.spaceShortcuts,
            logicalWorkspaces: decoded.logicalWorkspaces,
            activeLogicalWorkspaceID: decoded.activeLogicalWorkspaceID,
            defaultLayoutID: decoded.defaultLayoutID,
            settings: decoded.settings
        )
    }

    /// Copies a corrupt state file aside with a timestamped filename so subsequent saves do not destroy it.
    @discardableResult
    public func backupCorruptFile(timestamp: Int = Int(Date().timeIntervalSince1970)) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return nil }
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension
        let backupName = ext.isEmpty ? "\(stem).corrupt-\(timestamp)" : "\(stem).corrupt-\(timestamp).\(ext)"
        let backupURL = fileURL.deletingLastPathComponent().appendingPathComponent(backupName)
        do {
            if fm.fileExists(atPath: backupURL.path) {
                try fm.removeItem(at: backupURL)
            }
            try fm.copyItem(at: fileURL, to: backupURL)
            return backupURL
        } catch {
            return nil
        }
    }

    /// Atomically writes `state` as pretty-printed JSON, creating parent directories if needed.
    public func save(_ state: WorkspaceState) throws {
        let fm = FileManager.default
        let parentDir = fileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parentDir.path) {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: .atomic)
    }
}
