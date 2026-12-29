import Foundation

/// Full persisted application state: layouts, per-display/per-Space assignments, named workspaces, and preferences.
public struct WorkspaceState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 4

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
    /// Custom global keyboard shortcuts for moving the focused window to specific macOS Spaces keyed by `spaceID`.
    public var spaceMoveShortcuts: [String: ShortcutBinding]
    /// User-defined named app workspaces with optional grid layouts, assigned apps, and global hotkeys.
    public var logicalWorkspaces: [LogicalWorkspace]
    /// Currently active logical workspace ID, or `nil` when operating purely per macOS Space.
    public var activeLogicalWorkspaceID: UUID?
    /// Per-application auto-snap rules applied when apps launch or open new windows.
    public var windowRules: [WindowRule]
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
        spaceMoveShortcuts: [String: ShortcutBinding] = [:],
        logicalWorkspaces: [LogicalWorkspace] = [],
        activeLogicalWorkspaceID: UUID? = nil,
        windowRules: [WindowRule] = [],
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
        self.spaceMoveShortcuts = spaceMoveShortcuts.filter { !$0.key.isEmpty && !$0.value.modifiers.isEmpty }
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
        self.windowRules = windowRules.compactMap { rule in
            guard !rule.bundleIdentifier.isEmpty else { return nil }
            var copy = rule
            if let lid = copy.layoutID, !validIDs.contains(lid) {
                copy.layoutID = nil
            }
            return copy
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
        let spaceMoveShortcuts = try container.decodeIfPresent([String: ShortcutBinding].self, forKey: .spaceMoveShortcuts) ?? [:]
        let logicalWorkspaces = try container.decodeIfPresent([LogicalWorkspace].self, forKey: .logicalWorkspaces) ?? []
        let activeLogicalWorkspaceID = try container.decodeIfPresent(UUID.self, forKey: .activeLogicalWorkspaceID)
        let windowRules = try container.decodeIfPresent([WindowRule].self, forKey: .windowRules) ?? []
        let defaultLayoutID = try container.decodeIfPresent(UUID.self, forKey: .defaultLayoutID)
        let settings = try container.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        self.init(
            schemaVersion: max(schemaVersion, Self.currentSchemaVersion),
            layouts: layouts,
            displayAssignments: displayAssignments,
            workspaceAssignments: workspaceAssignments,
            spaceNames: spaceNames,
            spaceShortcuts: spaceShortcuts,
            spaceMoveShortcuts: spaceMoveShortcuts,
            logicalWorkspaces: logicalWorkspaces,
            activeLogicalWorkspaceID: activeLogicalWorkspaceID,
            windowRules: windowRules,
            defaultLayoutID: defaultLayoutID,
            settings: settings
        )
        // Automatically seed newly introduced default shortcuts (e.g. Quick Snap Overlay, Center Window,
        // Cycle Previous Layout) when migrating from older schema versions without clobbering user bindings.
        if schemaVersion < Self.currentSchemaVersion {
            self.seedMissingDefaultShortcuts()
        }
    }

    /// Seeds default bindings for actions that are absent from `settings.shortcuts`, were not explicitly
    /// cleared by the user, and do not collide with any existing shortcut across actions, workspaces, or Desktops.
    public mutating func seedMissingDefaultShortcuts() {
        var claimedBindings = Set(settings.shortcuts.values)
        for workspace in logicalWorkspaces {
            if let s = workspace.shortcut { claimedBindings.insert(s) }
            if let m = workspace.moveWindowShortcut { claimedBindings.insert(m) }
        }
        claimedBindings.formUnion(spaceShortcuts.values)
        claimedBindings.formUnion(spaceMoveShortcuts.values)

        for action in ShortcutAction.allCases {
            guard settings.shortcuts[action] == nil,
                  !settings.clearedShortcutActions.contains(action),
                  let defaultBinding = ShortcutBinding.defaults[action],
                  !claimedBindings.contains(defaultBinding) else {
                continue
            }
            settings.shortcuts[action] = defaultBinding
            claimedBindings.insert(defaultBinding)
        }
    }

    public static func initialDefault() -> WorkspaceState {
        let presets = GridLayout.starterPresets()
        return WorkspaceState(
            layouts: presets,
            displayAssignments: [:],
            workspaceAssignments: [:],
            spaceNames: [:],
            spaceShortcuts: [:],
            spaceMoveShortcuts: [:],
            logicalWorkspaces: [],
            activeLogicalWorkspaceID: nil,
            windowRules: [],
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

    /// Returns a custom keyboard shortcut for moving the focused window to `spaceID`, if any.
    public func moveShortcut(forSpaceID spaceID: String) -> ShortcutBinding? {
        spaceMoveShortcuts[spaceID]
    }

    /// Sets or clears a custom move-window keyboard shortcut for `spaceID`.
    public mutating func setMoveShortcut(_ binding: ShortcutBinding?, forSpaceID spaceID: String) {
        guard !spaceID.isEmpty else { return }
        if let binding, !binding.modifiers.isEmpty {
            spaceMoveShortcuts[spaceID] = binding
        } else {
            spaceMoveShortcuts.removeValue(forKey: spaceID)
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

    /// Inserts or updates a per-app auto-snap rule by ID.
    public mutating func upsertWindowRule(_ rule: WindowRule) {
        guard !rule.bundleIdentifier.isEmpty else { return }
        var sanitized = rule
        if let lid = sanitized.layoutID, !layouts.contains(where: { $0.id == lid }) {
            sanitized.layoutID = nil
        }
        if let idx = windowRules.firstIndex(where: { $0.id == sanitized.id }) {
            windowRules[idx] = sanitized
        } else {
            windowRules.append(sanitized)
        }
    }

    /// Deletes a per-app auto-snap rule by ID.
    @discardableResult
    public mutating func deleteWindowRule(id: UUID) -> Bool {
        guard let idx = windowRules.firstIndex(where: { $0.id == id }) else {
            return false
        }
        windowRules.remove(at: idx)
        return true
    }

    /// Returns the first enabled auto-snap rule matching `bundleIdentifier` and optional `windowTitle`
    /// (preferring more specific title-filtered rules before catch-all app rules).
    public func matchingWindowRule(bundleIdentifier: String, windowTitle: String?) -> WindowRule? {
        let matches = windowRules.filter { $0.matches(bundleIdentifier: bundleIdentifier, windowTitle: windowTitle) }
        return matches.first(where: { $0.windowTitleContains != nil }) ?? matches.first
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
        let staleMoveShortcuts = spaceMoveShortcuts.keys.reduce(into: 0) { count, spaceID in
            if !knownSpaceIDs.contains(spaceID) { count += 1 }
        }
        return staleAssignments + staleNames + staleShortcuts + staleMoveShortcuts
    }

    /// Removes persisted workspace overrides, stale custom Space names, and stale Space shortcuts whose `spaceID`
    /// is no longer in `keepingSpaceIDs`. No-ops and returns `0` when `keepingSpaceIDs` is empty.
    @discardableResult
    public mutating func pruneWorkspaceAssignments(keepingSpaceIDs: Set<String>) -> Int {
        guard !keepingSpaceIDs.isEmpty else { return 0 }
        let beforeAssignments = workspaceAssignments.count
        let beforeNames = spaceNames.count
        let beforeShortcuts = spaceShortcuts.count
        let beforeMoveShortcuts = spaceMoveShortcuts.count
        workspaceAssignments = workspaceAssignments.filter { key, _ in
            guard let spaceID = Self.extractSpaceID(fromWorkspaceKey: key) else { return false }
            return keepingSpaceIDs.contains(spaceID)
        }
        spaceNames = spaceNames.filter { keepingSpaceIDs.contains($0.key) }
        spaceShortcuts = spaceShortcuts.filter { keepingSpaceIDs.contains($0.key) }
        spaceMoveShortcuts = spaceMoveShortcuts.filter { keepingSpaceIDs.contains($0.key) }
        return (beforeAssignments - workspaceAssignments.count)
            + (beforeNames - spaceNames.count)
            + (beforeShortcuts - spaceShortcuts.count)
            + (beforeMoveShortcuts - spaceMoveShortcuts.count)
    }

    /// Inserts a new layout or replaces an existing one with the same `id`.
    public mutating func upsertLayout(_ layout: GridLayout) {
        if let idx = layouts.firstIndex(where: { $0.id == layout.id }) {
            layouts[idx] = layout
        } else {
            layouts.append(layout)
        }
    }

    /// Merges imported layouts while deduplicating built-in Default presets across installations
    /// (since each installation generates distinct UUIDs for starter presets).
    /// Returns the number of layouts imported or updated.
    @discardableResult
    public mutating func mergeImportedLayouts(_ imported: [GridLayout]) -> Int {
        var processedCount = 0
        for layout in imported {
            if let exactIndex = layouts.firstIndex(where: { $0.id == layout.id }) {
                layouts[exactIndex] = layout
                processedCount += 1
            } else if layout.isDefault,
                      let matchingDefaultIndex = layouts.firstIndex(where: { $0.isDefault && $0.name == layout.name }) {
                // Keep existing local UUID so existing monitor/workspace assignments remain intact,
                // while refreshing spacing/dividers if the imported default carried custom values.
                let existing = layouts[matchingDefaultIndex]
                layouts[matchingDefaultIndex] = GridLayout(
                    id: existing.id,
                    name: existing.name,
                    columnDividers: layout.columnDividers,
                    rowDividers: layout.rowDividers,
                    outerMargin: layout.outerMargin,
                    cellGap: layout.cellGap,
                    minTrackFraction: layout.minTrackFraction,
                    mosaicRoot: layout.mosaicRoot,
                    isDefault: true
                )
                processedCount += 1
            } else {
                layouts.append(layout)
                processedCount += 1
            }
        }
        return processedCount
    }

    /// Generates a unique layout name starting with `base` against all current layouts.
    public func uniqueLayoutName(startingWith base: String) -> String {
        let existing = Set(layouts.map(\.name))
        if !existing.contains(base) { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)") {
            suffix += 1
        }
        return "\(base) \(suffix)"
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
        for idx in windowRules.indices where windowRules[idx].layoutID == id {
            windowRules[idx].layoutID = nil
        }
        return true
    }

    /// Resets all grid layouts and display/workspace assignments back to the built-in starter presets,
    /// preserving `settings`, App Workspaces, and App Rules (clearing any layout references to deleted layouts).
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
        for idx in windowRules.indices {
            if let lid = windowRules[idx].layoutID, !validIDs.contains(lid) {
                windowRules[idx].layoutID = nil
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
            spaceMoveShortcuts: decoded.spaceMoveShortcuts,
            logicalWorkspaces: decoded.logicalWorkspaces,
            activeLogicalWorkspaceID: decoded.activeLogicalWorkspaceID,
            windowRules: decoded.windowRules,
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
