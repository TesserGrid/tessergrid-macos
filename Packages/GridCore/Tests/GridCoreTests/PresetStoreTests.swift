import Foundation
import Testing
@testable import GridCore

@Suite("PresetStore & WorkspaceState")
struct PresetStoreTests {
    @Test("Fresh store loads default 2x4 preset and Command drag trigger")
    func freshStoreDefaults() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(fileURL: tempDir.appendingPathComponent("state.json"))
        let state = try store.load()

        #expect(!state.layouts.isEmpty)
        let defaultLayout = state.layout(forDisplayID: "unknown-display")
        #expect(defaultLayout.rowCount == 2)
        #expect(defaultLayout.columnCount == 4)
        #expect(state.settings.dragTrigger == .command)
    }

    @Test("Save and reload preserves custom layouts, display mappings, and settings")
    func roundTripPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(fileURL: tempDir.appendingPathComponent("nested/state.json"))
        var state = WorkspaceState.initialDefault()

        let ultrawide = GridLayout(
            name: "Ultrawide Focus",
            columnDividers: [0.2, 0.8],
            rowDividers: [0.6],
            outerMargin: 12,
            cellGap: 10
        )
        state.upsertLayout(ultrawide)
        let assigned = state.assign(layoutID: ultrawide.id, toDisplayID: "DISPLAY-UUID-1")
        #expect(assigned)
        state.settings.dragTrigger = .none
        state.settings.dividerSpanThreshold = 30

        try store.save(state)
        let reloaded = try store.load()

        #expect(reloaded == state)
        #expect(reloaded.layout(forDisplayID: "DISPLAY-UUID-1") == ultrawide)
        #expect(reloaded.settings.dragTrigger == .none)
    }

    @Test("Deleting layouts reassigns displays and refuses to delete the last layout")
    func deleteLayoutInvariants() {
        let first = GridLayout.defaultTwoByFour()
        let second = GridLayout.uniform(name: "Halves", rows: 1, columns: 2)
        var state = WorkspaceState(
            layouts: [first, second],
            displayAssignments: ["DISP-A": second.id],
            defaultLayoutID: first.id
        )

        let deletedSecond = state.deleteLayout(id: second.id)
        #expect(deletedSecond)
        #expect(state.layouts.count == 1)
        #expect(state.layout(forDisplayID: "DISP-A").id == first.id)

        // Last remaining layout cannot be deleted
        let deletedFirst = state.deleteLayout(id: first.id)
        #expect(!deletedFirst)
        #expect(state.layouts.count == 1)
    }

    @Test("Corrupt state file throws on load and can be backed up without losing original bytes")
    func corruptStateBackup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let stateURL = tempDir.appendingPathComponent("state.json")
        let corruptPayload = Data("{not valid json".utf8)
        try corruptPayload.write(to: stateURL)

        let store = PresetStore(fileURL: stateURL)
        #expect(throws: Error.self) {
            _ = try store.load()
        }

        let backupURL = store.backupCorruptFile(timestamp: 12345)
        #expect(backupURL != nil)
        #expect(backupURL?.lastPathComponent == "state.corrupt-12345.json")
        #expect(try Data(contentsOf: backupURL!) == corruptPayload)
    }

    @Test("Export and import layouts bundle preserves regular and mosaic presets")
    func exportAndImportLayouts() throws {
        let regular = GridLayout.uniform(name: "Work 2x3", rows: 2, columns: 3, outerMargin: 10, cellGap: 6)
        let mosaic = GridLayout.mosaic(name: "Ultrawide Bento", root: .ultrawideBento(), outerMargin: 8, cellGap: 8)

        let data = try PresetStore.exportLayoutsData([regular, mosaic])
        let imported = try PresetStore.importLayouts(from: data)

        #expect(imported == [regular, mosaic])

        // Rejects empty imports
        let emptyData = try PresetStore.exportLayoutsData([])
        #expect(throws: PresetStoreError.self) {
            _ = try PresetStore.importLayouts(from: emptyData)
        }
    }

    @Test("Workspace assignments override display defaults per Space and migrate cleanly from schema v1")
    func workspaceAssignmentsAndV1Migration() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(fileURL: tempDir.appendingPathComponent("state.json"))
        let base = GridLayout.defaultTwoByFour()
        let focus = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack())
        let halves = GridLayout.uniform(name: "Halves", rows: 1, columns: 2)

        var state = WorkspaceState(
            layouts: [base, focus, halves],
            displayAssignments: ["DISP-1": base.id],
            defaultLayoutID: base.id
        )

        // Assign distinct grids to Space A and Space B on the same display
        let assignedA = state.assign(layoutID: focus.id, toDisplayID: "DISP-1", spaceID: "SPACE-A")
        let assignedB = state.assign(layoutID: halves.id, toDisplayID: "DISP-1", spaceID: "SPACE-B")
        #expect(assignedA)
        #expect(assignedB)

        #expect(state.hasWorkspaceAssignment(forDisplayID: "DISP-1", spaceID: "SPACE-A"))
        #expect(state.layout(forDisplayID: "DISP-1", spaceID: "SPACE-A").id == focus.id)
        #expect(state.layout(forDisplayID: "DISP-1", spaceID: "SPACE-B").id == halves.id)
        // Unassigned Space C falls back to display assignment
        #expect(!state.hasWorkspaceAssignment(forDisplayID: "DISP-1", spaceID: "SPACE-C"))
        #expect(state.layout(forDisplayID: "DISP-1", spaceID: "SPACE-C").id == base.id)

        // Persist and reload
        try store.save(state)
        var reloaded = try store.load()
        #expect(reloaded.layout(forDisplayID: "DISP-1", spaceID: "SPACE-A").id == focus.id)
        #expect(reloaded.layout(forDisplayID: "DISP-1", spaceID: "SPACE-B").id == halves.id)

        // Clearing workspace override falls back to display assignment
        reloaded.clearWorkspaceAssignment(forDisplayID: "DISP-1", spaceID: "SPACE-A")
        #expect(!reloaded.hasWorkspaceAssignment(forDisplayID: "DISP-1", spaceID: "SPACE-A"))
        #expect(reloaded.layout(forDisplayID: "DISP-1", spaceID: "SPACE-A").id == base.id)

        // Deleting a layout removes workspace overrides targeting it
        let deletedHalves = reloaded.deleteLayout(id: halves.id)
        #expect(deletedHalves)
        #expect(!reloaded.hasWorkspaceAssignment(forDisplayID: "DISP-1", spaceID: "SPACE-B"))
        #expect(reloaded.layout(forDisplayID: "DISP-1", spaceID: "SPACE-B").id == base.id)

        // Schema v1 JSON without `workspaceAssignments` decodes cleanly
        let v1JSON = """
        {
          "schemaVersion": 1,
          "layouts": \(String(decoding: try JSONEncoder().encode([base]), as: UTF8.self)),
          "displayAssignments": { "DISP-1": "\(base.id.uuidString)" },
          "defaultLayoutID": "\(base.id.uuidString)",
          "settings": {}
        }
        """
        let migrated = try JSONDecoder().decode(WorkspaceState.self, from: Data(v1JSON.utf8))
        #expect(migrated.schemaVersion == WorkspaceState.currentSchemaVersion)
        #expect(migrated.workspaceAssignments.isEmpty)
        #expect(migrated.layout(forDisplayID: "DISP-1", spaceID: "SPACE-X").id == base.id)
    }

    @Test("Pruning unused workspace assignments removes only deleted Spaces and guards empty active sets")
    func pruneUnusedWorkspaceAssignments() {
        let base = GridLayout.defaultTwoByFour()
        let focus = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack())
        var state = WorkspaceState(layouts: [base, focus], defaultLayoutID: base.id)

        _ = state.assign(layoutID: focus.id, toDisplayID: "DISP-1", spaceID: "LIVE-1")
        _ = state.assign(layoutID: focus.id, toDisplayID: "DISP-1", spaceID: "DELETED-2")
        _ = state.assign(layoutID: focus.id, toDisplayID: "DISP-2", spaceID: "DELETED-3")

        // Empty known set must never wipe assignments
        #expect(state.unusedWorkspaceAssignmentCount(knownSpaceIDs: []) == 0)
        let prunedWithEmpty = state.pruneWorkspaceAssignments(keepingSpaceIDs: [])
        #expect(prunedWithEmpty == 0)
        #expect(state.workspaceAssignments.count == 3)

        // Known set containing only LIVE-1 prunes the two deleted Spaces
        #expect(state.unusedWorkspaceAssignmentCount(knownSpaceIDs: ["LIVE-1"]) == 2)
        let pruned = state.pruneWorkspaceAssignments(keepingSpaceIDs: ["LIVE-1"])
        #expect(pruned == 2)
        #expect(state.hasWorkspaceAssignment(forDisplayID: "DISP-1", spaceID: "LIVE-1"))
        #expect(!state.hasWorkspaceAssignment(forDisplayID: "DISP-1", spaceID: "DELETED-2"))
        #expect(!state.hasWorkspaceAssignment(forDisplayID: "DISP-2", spaceID: "DELETED-3"))
    }

    @Test("GridLayout tracks isDefault for starter vs custom layouts and migrates legacy JSON")
    func defaultVsCustomClassificationAndMigration() throws {
        let starters = GridLayout.starterPresets()
        #expect(starters.allSatisfy { $0.isDefault })

        let customRegular = GridLayout.uniform(name: "My 3x3", rows: 3, columns: 3)
        let customMosaic = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack())
        #expect(!customRegular.isDefault)
        #expect(!customMosaic.isDefault)

        // Explicit isDefault: false is preserved even when the name matches a starter preset
        let encodedCustom = try JSONEncoder().encode(customMosaic)
        let decodedCustom = try JSONDecoder().decode(GridLayout.self, from: encodedCustom)
        #expect(!decodedCustom.isDefault)

        // Legacy JSON without `isDefault` infers built-in starter presets by name
        let legacyStarterJSON = """
        {
          "id": "\(UUID().uuidString)",
          "name": "Focus + Stack",
          "columnDividers": [],
          "rowDividers": []
        }
        """
        let decodedLegacyStarter = try JSONDecoder().decode(GridLayout.self, from: Data(legacyStarterJSON.utf8))
        #expect(decodedLegacyStarter.isDefault)

        let legacyCustomJSON = """
        {
          "id": "\(UUID().uuidString)",
          "name": "Ultrawide Work",
          "columnDividers": [0.25, 0.75],
          "rowDividers": []
        }
        """
        let decodedLegacyCustom = try JSONDecoder().decode(GridLayout.self, from: Data(legacyCustomJSON.utf8))
        #expect(!decodedLegacyCustom.isDefault)
    }

    @Test("WorkspaceState.resetLayoutsToDefaults restores starter presets and clears assignments while keeping settings")
    func resetLayoutsToDefaultsPreservesSettings() {
        var state = WorkspaceState.initialDefault()
        state.settings.dragTrigger = .option
        state.settings.lockGridLayout = true
        state.settings.excludedBundleIdentifiers = ["com.example.App"]

        let custom = GridLayout.uniform(name: "Custom Studio", rows: 3, columns: 3)
        state.upsertLayout(custom)
        _ = state.assign(layoutID: custom.id, toDisplayID: "DISP-1")
        _ = state.assign(layoutID: custom.id, toDisplayID: "DISP-1", spaceID: "SPACE-1")

        state.resetLayoutsToDefaults()

        #expect(state.layouts.count == GridLayout.starterPresets().count)
        #expect(state.layouts.allSatisfy { $0.isDefault })
        #expect(!state.layouts.contains(where: { $0.id == custom.id }))
        #expect(state.displayAssignments.isEmpty)
        #expect(state.workspaceAssignments.isEmpty)
        #expect(state.defaultLayoutID == state.layouts[0].id)
        // Preferences remain intact
        #expect(state.settings.dragTrigger == .option)
        #expect(state.settings.lockGridLayout == true)
        #expect(state.settings.excludedBundleIdentifiers == ["com.example.App"])
    }
}
