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

    @Test("Rejects oversized (>2MB) state files and import payloads, plus empty/malformed imports")
    func oversizedAndMalformedPersistenceGuards() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // > 2 MB payload rejected in memory by importLayouts
        let oversizedData = Data(repeating: 0x20, count: PresetStore.maxFileSizeBytes + 1)
        do {
            _ = try PresetStore.importLayouts(from: oversizedData)
            Issue.record("Expected PresetStoreError.fileTooLarge")
        } catch let error as PresetStoreError {
            if case .fileTooLarge(let bytes, let limit) = error {
                #expect(bytes == PresetStore.maxFileSizeBytes + 1)
                #expect(limit == PresetStore.maxFileSizeBytes)
                #expect(error.errorDescription?.contains("exceeds safety limit") == true)
            } else {
                Issue.record("Expected .fileTooLarge, got \(error)")
            }
        }

        // > 2 MB file rejected on disk by load()
        let bigURL = tempDir.appendingPathComponent("huge-state.json")
        try oversizedData.write(to: bigURL)
        let bigStore = PresetStore(fileURL: bigURL)
        do {
            _ = try bigStore.load()
            Issue.record("Expected PresetStoreError.fileTooLarge from load()")
        } catch let error as PresetStoreError {
            if case .fileTooLarge = error {
                // Expected
            } else {
                Issue.record("Expected .fileTooLarge, got \(error)")
            }
        }

        // Empty bare array rejected with .emptyImport
        do {
            _ = try PresetStore.importLayouts(from: Data("[]".utf8))
            Issue.record("Expected PresetStoreError.emptyImport")
        } catch let error as PresetStoreError {
            if case .emptyImport = error {
                #expect(error.errorDescription?.contains("does not contain any grid layouts") == true)
            } else {
                Issue.record("Expected .emptyImport, got \(error)")
            }
        }

        // Unrecognized JSON throws decoding error
        #expect(throws: Error.self) {
            _ = try PresetStore.importLayouts(from: Data(#"{"unrelated": true}"#.utf8))
        }
    }

    @Test("Corrupt backup handles missing files, extensionless names, duplicate timestamps, and recovery")
    func corruptBackupEdgeCasesAndRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Missing file returns nil
        let missingStore = PresetStore(fileURL: tempDir.appendingPathComponent("does-not-exist.json"))
        #expect(missingStore.backupCorruptFile(timestamp: 100) == nil)

        // Extensionless filename omits trailing dot in backup name
        let noExtURL = tempDir.appendingPathComponent("state")
        let corruptV1 = Data("{corrupt-v1".utf8)
        try corruptV1.write(to: noExtURL)
        let noExtStore = PresetStore(fileURL: noExtURL)

        let firstBackup = noExtStore.backupCorruptFile(timestamp: 777)
        #expect(firstBackup?.lastPathComponent == "state.corrupt-777")
        #expect(try Data(contentsOf: firstBackup!) == corruptV1)

        // Re-running backup with the same timestamp overwrites cleanly
        let corruptV2 = Data("{corrupt-v2".utf8)
        try corruptV2.write(to: noExtURL)
        let secondBackup = noExtStore.backupCorruptFile(timestamp: 777)
        #expect(secondBackup == firstBackup)
        #expect(try Data(contentsOf: secondBackup!) == corruptV2)

        // Recovery: saving fresh default state restores healthy load while backup stays intact
        let fresh = WorkspaceState.initialDefault()
        try noExtStore.save(fresh)
        let recovered = try noExtStore.load()
        #expect(recovered == fresh)
        #expect(try Data(contentsOf: secondBackup!) == corruptV2)

        // Default URL points to TesserGrid/state.json
        let defaultURL = PresetStore.defaultFileURL()
        #expect(defaultURL.lastPathComponent == "state.json")
        #expect(defaultURL.deletingLastPathComponent().lastPathComponent == "TesserGrid")
    }

    @Test("WorkspaceState enforces invariants on empty layouts, dangling assignments, deletion, and key parsing")
    func workspaceStateInvariantsAndEdgeCases() throws {
        // Empty layouts falls back to starterPresets, dangling assignments are stripped
        let ghostID = UUID()
        let fallbackState = WorkspaceState(
            layouts: [],
            displayAssignments: ["DISP-1": ghostID],
            workspaceAssignments: ["DISP-1::SPACE-1": ghostID],
            defaultLayoutID: ghostID
        )
        #expect(fallbackState.layouts.count == GridLayout.starterPresets().count)
        #expect(fallbackState.defaultLayoutID == fallbackState.layouts[0].id)
        #expect(fallbackState.displayAssignments.isEmpty)
        #expect(fallbackState.workspaceAssignments.isEmpty)

        // extractSpaceID handles standard keys, embedded "::" in display ID, and malformed keys
        #expect(WorkspaceState.extractSpaceID(fromWorkspaceKey: "DISP-1::SPACE-9") == "SPACE-9")
        #expect(WorkspaceState.extractSpaceID(fromWorkspaceKey: "PCI::0000::DISP::SPACE-2") == "SPACE-2")
        #expect(WorkspaceState.extractSpaceID(fromWorkspaceKey: "DISP-1::") == nil)
        #expect(WorkspaceState.extractSpaceID(fromWorkspaceKey: "NO-SEPARATOR") == nil)
        #expect(WorkspaceState.extractSpaceID(fromWorkspaceKey: "") == nil)

        // Schema version upgrades from <2 and preserves >2; minimal legacy JSON decodes cleanly
        let first = GridLayout.defaultTwoByFour()
        let second = GridLayout.uniform(name: "Halves", rows: 1, columns: 2)
        let futureJSON = """
        {
          "schemaVersion": 99,
          "layouts": \(String(decoding: try JSONEncoder().encode([first, second]), as: UTF8.self))
        }
        """
        let futureState = try JSONDecoder().decode(WorkspaceState.self, from: Data(futureJSON.utf8))
        #expect(futureState.schemaVersion == 99)
        #expect(futureState.defaultLayoutID == first.id)

        // Primary-monitor default isolation & empty spaceID handling
        var state = WorkspaceState(layouts: [first, second], defaultLayoutID: first.id)
        let unknownAssigned = state.assign(layoutID: UUID(), toDisplayID: "PRIMARY")
        #expect(!unknownAssigned)

        // Empty spaceID assigns to display default instead of workspace override
        let emptySpaceAssigned = state.assign(layoutID: second.id, toDisplayID: "PRIMARY", spaceID: "")
        #expect(emptySpaceAssigned)
        #expect(state.workspaceAssignments.isEmpty)
        #expect(state.layout(forDisplayID: "PRIMARY", spaceID: "").id == second.id)
        #expect(state.layout(forDisplayID: "PRIMARY", spaceID: nil).id == second.id)
        // Secondary unassigned monitor remains isolated on defaultLayoutID
        #expect(state.layout(forDisplayID: "SECONDARY", spaceID: nil).id == first.id)

        // upsertLayout replaces existing layout in-place without duplicating
        var renamedSecond = second
        renamedSecond.name = "Renamed Halves"
        state.upsertLayout(renamedSecond)
        #expect(state.layouts.count == 2)
        #expect(state.layouts[1].name == "Renamed Halves")

        // Deleting unknown ID returns false
        let deletedUnknown = state.deleteLayout(id: UUID())
        #expect(!deletedUnknown)

        // Deleting defaultLayoutID promotes layouts[0].id and updates display/workspace assignments
        _ = state.assign(layoutID: first.id, toDisplayID: "SECONDARY")
        _ = state.assign(layoutID: first.id, toDisplayID: "SECONDARY", spaceID: "SPACE-A")
        let deletedDefault = state.deleteLayout(id: first.id)
        #expect(deletedDefault)
        #expect(state.defaultLayoutID == second.id)
        #expect(state.layout(forDisplayID: "SECONDARY").id == second.id)
        #expect(!state.hasWorkspaceAssignment(forDisplayID: "SECONDARY", spaceID: "SPACE-A"))

        // Malformed workspace keys are pruned when keepingSpaceIDs is non-empty
        state.workspaceAssignments["MALFORMED-KEY"] = second.id
        #expect(state.unusedWorkspaceAssignmentCount(knownSpaceIDs: ["LIVE"]) == 0)
        let prunedMalformed = state.pruneWorkspaceAssignments(keepingSpaceIDs: ["LIVE"])
        #expect(prunedMalformed == 1)
        #expect(state.workspaceAssignments.isEmpty)
    }

    @Test("Independent settings reset vs layouts reset and starter isDefault migration across all built-in names")
    func independentResetsAndAllStarterNamesMigration() throws {
        // Every starter preset name without explicit `isDefault` migrates to `isDefault == true`
        for starterName in GridLayout.starterPresetNames {
            let legacyJSON = """
            {
              "id": "\(UUID().uuidString)",
              "name": "\(starterName)",
              "columnDividers": [0.5],
              "rowDividers": []
            }
            """
            let decoded = try JSONDecoder().decode(GridLayout.self, from: Data(legacyJSON.utf8))
            #expect(decoded.isDefault, "Expected '\(starterName)' to migrate as isDefault == true")
        }

        // Independent settings reset preserves custom layouts & monitor/space assignments
        var state = WorkspaceState.initialDefault()
        let custom = GridLayout.uniform(name: "Custom Studio", rows: 3, columns: 3)
        state.upsertLayout(custom)
        _ = state.assign(layoutID: custom.id, toDisplayID: "DISP-1")
        _ = state.assign(layoutID: custom.id, toDisplayID: "DISP-1", spaceID: "SPACE-1")
        state.settings.dragTrigger = .control
        state.settings.lockGridLayout = true
        state.settings.excludedBundleIdentifiers = ["com.example.Test"]

        // Reset settings only
        state.settings = AppSettings()
        #expect(state.settings == AppSettings())
        #expect(state.layouts.contains(where: { $0.id == custom.id }))
        #expect(state.layout(forDisplayID: "DISP-1", spaceID: "SPACE-1").id == custom.id)

        // Re-customize settings, then reset layouts only
        state.settings.dragTrigger = .shift
        state.resetLayoutsToDefaults()
        #expect(state.settings.dragTrigger == .shift)
        #expect(!state.layouts.contains(where: { $0.id == custom.id }))
        #expect(state.displayAssignments.isEmpty)
        #expect(state.workspaceAssignments.isEmpty)
    }

    @Test("Imports LayoutsExportBundle, full WorkspaceState, and bare [GridLayout] plus verbatim Linux & Windows bundles")
    func crossPlatformImportExportInterop() throws {
        // 1. Verbatim tessergrid-linux LayoutsExportBundle v1 payload (exportLayoutsJson output)
        let linuxBundleJSON = """
        {
          "formatVersion": 1,
          "exportedAt": "2026-12-22T12:00:00Z",
          "layouts": [
            {
              "id": "11111111-1111-4111-8111-111111111111",
              "name": "Linux Ultrawide 3-Col",
              "columnDividers": [0.25, 0.75],
              "rowDividers": [0.5],
              "outerMargin": 10,
              "cellGap": 6,
              "minTrackFraction": 0.08,
              "isDefault": false
            },
            {
              "id": "22222222-2222-4222-8222-222222222222",
              "name": "Focus + Stack",
              "columnDividers": [],
              "rowDividers": [],
              "outerMargin": 8,
              "cellGap": 8,
              "minTrackFraction": 0.12,
              "mosaicRoot": {
                "split": {
                  "id": "33333333-3333-4333-8333-333333333333",
                  "axis": "column",
                  "ratio": 0.62,
                  "first": { "leaf": { "id": "44444444-4444-4444-8444-444444444444" } },
                  "second": {
                    "split": {
                      "id": "55555555-5555-4555-8555-555555555555",
                      "axis": "row",
                      "ratio": 0.5,
                      "first": { "leaf": { "id": "66666666-6666-4666-8666-666666666666" } },
                      "second": { "leaf": { "id": "77777777-7777-4777-8777-777777777777" } }
                    }
                  }
                }
              }
            }
          ]
        }
        """

        let linuxImported = try PresetStore.importLayouts(from: Data(linuxBundleJSON.utf8))
        #expect(linuxImported.count == 2)
        #expect(linuxImported[0].id == UUID(uuidString: "11111111-1111-4111-8111-111111111111"))
        #expect(linuxImported[0].columnDividers == [0.25, 0.75])
        #expect(linuxImported[0].isDefault == false)
        #expect(linuxImported[1].isMosaic)
        #expect(linuxImported[1].tileCount == 3)
        // Missing `isDefault` on "Focus + Stack" migrated cleanly to true
        #expect(linuxImported[1].isDefault == true)

        // Round-trip through macOS exporter stays structurally identical
        let linuxReexported = try PresetStore.exportLayoutsData(linuxImported)
        let linuxRoundTripped = try PresetStore.importLayouts(from: linuxReexported)
        #expect(linuxRoundTripped == linuxImported)

        // 2. Verbatim tessergrid-windows LayoutsExportBundle v1 payload (PresetSerializer.ExportLayoutsJson output)
        let windowsBundleJSON = """
        {
          "formatVersion": 1,
          "exportedAt": "2026-04-10T18:30:45Z",
          "layouts": [
            {
              "id": "A1B2C3D4-0000-4000-8000-000000000001",
              "name": "2 × 4 Default",
              "columnDividers": [0.25, 0.5, 0.75],
              "rowDividers": [0.5],
              "outerMargin": 8,
              "cellGap": 8,
              "minTrackFraction": 0.08,
              "isDefault": true
            },
            {
              "id": "A1B2C3D4-0000-4000-8000-000000000002",
              "name": "Windows Custom Bento",
              "columnDividers": [],
              "rowDividers": [],
              "outerMargin": 12,
              "cellGap": 10,
              "minTrackFraction": 0.12,
              "mosaicRoot": {
                "split": {
                  "id": "B1B2C3D4-0000-4000-8000-000000000010",
                  "axis": "column",
                  "ratio": 0.25,
                  "first": {
                    "split": {
                      "id": "B1B2C3D4-0000-4000-8000-000000000011",
                      "axis": "row",
                      "ratio": 0.5,
                      "first": { "leaf": { "id": "C1B2C3D4-0000-4000-8000-000000000001" } },
                      "second": { "leaf": { "id": "C1B2C3D4-0000-4000-8000-000000000002" } }
                    }
                  },
                  "second": {
                    "split": {
                      "id": "B1B2C3D4-0000-4000-8000-000000000012",
                      "axis": "column",
                      "ratio": 0.6666666666666666,
                      "first": { "leaf": { "id": "C1B2C3D4-0000-4000-8000-000000000003" } },
                      "second": {
                        "split": {
                          "id": "B1B2C3D4-0000-4000-8000-000000000013",
                          "axis": "row",
                          "ratio": 0.5,
                          "first": { "leaf": { "id": "C1B2C3D4-0000-4000-8000-000000000004" } },
                          "second": { "leaf": { "id": "C1B2C3D4-0000-4000-8000-000000000005" } }
                        }
                      }
                    }
                  }
                }
              },
              "isDefault": false
            }
          ]
        }
        """

        let windowsImported = try PresetStore.importLayouts(from: Data(windowsBundleJSON.utf8))
        #expect(windowsImported.count == 2)
        #expect(windowsImported[0].isDefault == true)
        #expect(windowsImported[0].rowCount == 2 && windowsImported[0].columnCount == 4)
        #expect(windowsImported[1].isMosaic)
        #expect(windowsImported[1].tileCount == 5)
        #expect(windowsImported[1].outerMargin == 12 && windowsImported[1].cellGap == 10)
        #expect(windowsImported[1].isDefault == false)

        let windowsReexported = try PresetStore.exportLayoutsData(windowsImported)
        let windowsRoundTripped = try PresetStore.importLayouts(from: windowsReexported)
        #expect(windowsRoundTripped == windowsImported)

        // 3. Full WorkspaceState JSON and bare [GridLayout] array both import cleanly
        let stateData = try JSONEncoder().encode(WorkspaceState(layouts: windowsImported))
        #expect(try PresetStore.importLayouts(from: stateData) == windowsImported)

        let bareArrayData = try JSONEncoder().encode(linuxImported)
        #expect(try PresetStore.importLayouts(from: bareArrayData) == linuxImported)
    }

    @Test("Schema v3 persists custom Space names and logical workspaces with safe layout deletion")
    func logicalWorkspacesAndSpaceNamesPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(fileURL: tempDir.appendingPathComponent("state.json"))
        let base = GridLayout.defaultTwoByFour()
        let focus = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack())
        let workShortcut = ShortcutBinding(keyCode: 13, modifiers: ShortcutModifiers(option: true))

        var state = WorkspaceState(layouts: [base, focus], defaultLayoutID: base.id)
        let desktopShortcut = ShortcutBinding(keyCode: 18, modifiers: ShortcutModifiers(option: true))
        state.setCustomName("  Work Desk  ", forSpaceID: "SPACE-1")
        state.setCustomName("   ", forSpaceID: "SPACE-EMPTY")
        state.setShortcut(desktopShortcut, forSpaceID: "SPACE-1")
        state.setShortcut(desktopShortcut, forSpaceID: "SPACE-STALE")
        #expect(state.customName(forSpaceID: "SPACE-1") == "Work Desk")
        #expect(state.customName(forSpaceID: "SPACE-EMPTY") == nil)
        #expect(state.shortcut(forSpaceID: "SPACE-1") == desktopShortcut)

        let work = LogicalWorkspace(
            name: "Work",
            symbolName: "briefcase.fill",
            layoutID: focus.id,
            assignedBundleIdentifiers: ["com.apple.dt.Xcode", "com.apple.Terminal", "com.apple.dt.Xcode"],
            hideOtherApps: true,
            shortcut: workShortcut
        )
        state.upsertLogicalWorkspace(work)
        state.activeLogicalWorkspaceID = work.id
        state.settings.showWorkspaceNameInMenuBar = true

        try store.save(state)
        var reloaded = try store.load()
        #expect(reloaded.schemaVersion == WorkspaceState.currentSchemaVersion)
        #expect(reloaded.customName(forSpaceID: "SPACE-1") == "Work Desk")
        #expect(reloaded.shortcut(forSpaceID: "SPACE-1") == desktopShortcut)
        #expect(reloaded.logicalWorkspaces.count == 1)
        #expect(reloaded.logicalWorkspaces[0].assignedBundleIdentifiers == ["com.apple.Terminal", "com.apple.dt.Xcode"])
        #expect(reloaded.logicalWorkspaces[0].shortcut == workShortcut)
        #expect(reloaded.activeLogicalWorkspaceID == work.id)
        #expect(reloaded.settings.showWorkspaceNameInMenuBar == true)

        // Pruning removes stale spaceShortcuts alongside stale spaceNames
        _ = reloaded.pruneWorkspaceAssignments(keepingSpaceIDs: ["SPACE-1"])
        #expect(reloaded.shortcut(forSpaceID: "SPACE-1") == desktopShortcut)
        #expect(reloaded.shortcut(forSpaceID: "SPACE-STALE") == nil)

        // Deleting a layout clears layoutID on referencing logical workspaces without deleting the workspace
        let deletedFocus = reloaded.deleteLayout(id: focus.id)
        #expect(deletedFocus)
        #expect(reloaded.logicalWorkspaces.count == 1)
        #expect(reloaded.logicalWorkspaces[0].layoutID == nil)

        // Deleting the active logical workspace clears activeLogicalWorkspaceID
        let deletedWork = reloaded.deleteLogicalWorkspace(id: work.id)
        #expect(deletedWork)
        #expect(reloaded.activeLogicalWorkspaceID == nil)
    }

    @Test("Schema v3 persists spaceMoveShortcuts and LogicalWorkspace.moveWindowShortcut with backwards compatibility and pruning")
    func moveWindowToWorkspaceAndDesktopPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(fileURL: tempDir.appendingPathComponent("state.json"))
        let base = GridLayout.defaultTwoByFour()
        let switchShortcut = ShortcutBinding(keyCode: 13, modifiers: ShortcutModifiers(option: true))
        let moveWorkspaceShortcut = ShortcutBinding(keyCode: 13, modifiers: ShortcutModifiers(option: true, shift: true))
        let moveDesktopShortcut = ShortcutBinding(keyCode: 19, modifiers: ShortcutModifiers(option: true, shift: true))

        var state = WorkspaceState(layouts: [base], defaultLayoutID: base.id)
        state.setMoveShortcut(moveDesktopShortcut, forSpaceID: "SPACE-2")
        state.setMoveShortcut(moveDesktopShortcut, forSpaceID: "SPACE-STALE")

        let work = LogicalWorkspace(
            name: "Work",
            shortcut: switchShortcut,
            moveWindowShortcut: moveWorkspaceShortcut
        )
        state.upsertLogicalWorkspace(work)

        try store.save(state)
        var reloaded = try store.load()
        #expect(reloaded.moveShortcut(forSpaceID: "SPACE-2") == moveDesktopShortcut)
        #expect(reloaded.logicalWorkspaces.first?.moveWindowShortcut == moveWorkspaceShortcut)
        #expect(reloaded.unusedWorkspaceAssignmentCount(knownSpaceIDs: ["SPACE-2"]) == 1)

        let pruned = reloaded.pruneWorkspaceAssignments(keepingSpaceIDs: ["SPACE-2"])
        #expect(pruned == 1)
        #expect(reloaded.moveShortcut(forSpaceID: "SPACE-2") == moveDesktopShortcut)
        #expect(reloaded.moveShortcut(forSpaceID: "SPACE-STALE") == nil)

        // Backwards-compatible decoding of schema v3 JSON without spaceMoveShortcuts or moveWindowShortcut
        let legacyV3JSON = """
        {
          "schemaVersion": 3,
          "layouts": \(String(decoding: try JSONEncoder().encode([base]), as: UTF8.self)),
          "logicalWorkspaces": [
            { "name": "Legacy Work" }
          ],
          "defaultLayoutID": "\(base.id.uuidString)"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(WorkspaceState.self, from: Data(legacyV3JSON.utf8))
        #expect(decodedLegacy.spaceMoveShortcuts.isEmpty)
        #expect(decodedLegacy.logicalWorkspaces.count == 1)
        #expect(decodedLegacy.logicalWorkspaces[0].moveWindowShortcut == nil)
    }

    @Test("mergeImportedLayouts deduplicates built-in Default presets across installations while keeping custom layouts")
    func mergeImportedLayoutsDeduplicatesDefaults() {
        var macBState = WorkspaceState.initialDefault()
        let originalDefaultIDs = Set(macBState.layouts.map(\.id))
        let initialCount = macBState.layouts.count

        // Simulate export from another Mac (fresh random UUIDs for all 7 built-in defaults + 1 custom layout)
        var macALayouts = GridLayout.starterPresets()
        let custom = GridLayout.uniform(name: "Studio 3 × 3", rows: 3, columns: 3, outerMargin: 12, cellGap: 14, isDefault: false)
        macALayouts.append(custom)

        let processed = macBState.mergeImportedLayouts(macALayouts)
        #expect(processed == macALayouts.count)
        #expect(macBState.layouts.count == initialCount + 1)
        #expect(macBState.layouts.filter(\.isDefault).count == initialCount)
        #expect(Set(macBState.layouts.filter(\.isDefault).map(\.id)) == originalDefaultIDs)
        #expect(macBState.layouts.contains(where: { $0.id == custom.id && !$0.isDefault }))
    }

    @Test("Migrating from schema v2/v3 seeds newly added default shortcuts without overwriting user bindings")
    func migrationSeedsMissingDefaultShortcutsSafely() throws {
        let base = GridLayout.defaultTwoByFour()
        // Simulate an older v2/v3 state.json whose shortcuts dict predates quickSnapOverlay, centerWindow, cyclePreviousLayout
        // and where the user bound ⌃⌥C to a workspace (so centerWindow must not collide with it!)
        let userWorkspaceBinding = ShortcutBinding(keyCode: 8, modifiers: ShortcutModifiers(control: true, option: true))
        let legacyJSON = """
        {
          "schemaVersion": 2,
          "layouts": \(String(decoding: try JSONEncoder().encode([base]), as: UTF8.self)),
          "logicalWorkspaces": [
            {
              "name": "Custom",
              "shortcut": \(String(decoding: try JSONEncoder().encode(userWorkspaceBinding), as: UTF8.self))
            }
          ],
          "settings": {
            "shortcuts": [
              "moveLeft", \(String(decoding: try JSONEncoder().encode(ShortcutBinding.defaults[.moveLeft]!), as: UTF8.self))
            ]
          },
          "defaultLayoutID": "\(base.id.uuidString)"
        }
        """

        let migrated = try JSONDecoder().decode(WorkspaceState.self, from: Data(legacyJSON.utf8))
        #expect(migrated.schemaVersion == WorkspaceState.currentSchemaVersion)
        #expect(migrated.settings.shortcuts[.quickSnapOverlay] == ShortcutBinding.defaults[.quickSnapOverlay])
        #expect(migrated.settings.shortcuts[.cyclePreviousLayout] == ShortcutBinding.defaults[.cyclePreviousLayout])
        // centerWindow's default (⌃⌥C) collided with the user's workspace shortcut, so it must NOT steal/collide
        #expect(migrated.settings.shortcuts[.centerWindow] == nil)
        #expect(migrated.logicalWorkspaces.first?.shortcut == userWorkspaceBinding)
    }

    @Test("WindowRule persists, matches case-insensitively with title specificity, clamps tileIndex, and clears deleted layouts")
    func windowRulePersistenceAndMatching() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GridCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(fileURL: tempDir.appendingPathComponent("state.json"))
        let base = GridLayout.defaultTwoByFour()
        let focus = GridLayout.mosaic(name: "Focus + Stack", root: .focusAndStack())

        var state = WorkspaceState(layouts: [base, focus], defaultLayoutID: base.id)
        let generalRule = WindowRule(
            bundleIdentifier: "  com.apple.Terminal  ",
            windowTitleContains: nil,
            tileIndex: 0, // clamped to 1
            layoutID: focus.id,
            isEnabled: true
        )
        let specificRule = WindowRule(
            bundleIdentifier: "com.apple.Terminal",
            windowTitleContains: "Logs",
            tileIndex: 99, // clamped to maxTileIndex (36)
            layoutID: focus.id,
            displayID: "DISP-1",
            isEnabled: true
        )
        let disabledRule = WindowRule(
            bundleIdentifier: "com.apple.Safari",
            tileIndex: 2,
            isEnabled: false
        )

        #expect(generalRule.bundleIdentifier == "com.apple.Terminal")
        #expect(generalRule.tileIndex == 1)
        #expect(specificRule.tileIndex == WindowRule.maxTileIndex)

        state.upsertWindowRule(generalRule)
        state.upsertWindowRule(specificRule)
        state.upsertWindowRule(disabledRule)

        // Specific title-filtered rule takes priority over general app rule
        #expect(
            state.matchingWindowRule(bundleIdentifier: "COM.APPLE.TERMINAL", windowTitle: "Server logs - zsh")?.id
                == specificRule.id
        )
        // Non-matching title falls back to general rule
        #expect(
            state.matchingWindowRule(bundleIdentifier: "com.apple.Terminal", windowTitle: "Editor")?.id
                == generalRule.id
        )
        // Disabled rules never match
        #expect(state.matchingWindowRule(bundleIdentifier: "com.apple.Safari", windowTitle: "Home") == nil)

        try store.save(state)
        var reloaded = try store.load()
        #expect(reloaded.windowRules.count == 3)
        #expect(reloaded.matchingWindowRule(bundleIdentifier: "com.apple.Terminal", windowTitle: "Logs")?.id == specificRule.id)

        // Deleting referenced layout clears layoutID without deleting the rule
        _ = reloaded.deleteLayout(id: focus.id)
        #expect(reloaded.windowRules.count == 3)
        #expect(reloaded.windowRules.allSatisfy { $0.layoutID == nil })

        // Deleting a rule removes only that rule
        let deletedRule = reloaded.deleteWindowRule(id: specificRule.id)
        #expect(deletedRule)
        #expect(reloaded.windowRules.count == 2)
    }
}
