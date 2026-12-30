import AppKit
import CoreGraphics
import Foundation
import GridCore
import Testing
@testable import TesserGrid

@MainActor
@Suite("TesserGrid App Layer")
struct TesserGridAppTests {
    @Test
    func automaticTilingTracksMembershipWithinOneSpace() {
        let a = WindowKey(pid: 2, elementHash: 1)
        let b = WindowKey(pid: 2, elementHash: 2)
        let one = AppModel.AutomaticMembership(spaceID: "1", keys: [a])
        let both = AppModel.AutomaticMembership(spaceID: "1", keys: [a, b])
        let reordered = AppModel.AutomaticMembership(spaceID: "1", keys: [b, a])
        let other = AppModel.AutomaticMembership(spaceID: "2", keys: [b])
        let empty = AppModel.AutomaticMembership(spaceID: "1", keys: [])
        #expect(!empty.shouldTile(after: nil))
        #expect(one.shouldTile(after: empty))
        #expect(!one.shouldTile(after: nil))
        #expect(both.shouldTile(after: one))
        #expect(one.shouldTile(after: both))
        #expect(!reordered.shouldTile(after: both))
        #expect(!other.shouldTile(after: both))
    }

    @Test
    func lifecycleRegistrationAttemptsAllEventsAndReportsFallback() {
        var requested: [String] = []
        let complete = WindowManager.registerLifecycleNotifications { name in
            requested.append(name)
            return name == kAXWindowMiniaturizedNotification ? .notificationUnsupported : .success
        }
        #expect(!complete)
        #expect(requested == [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification])
        #expect(WindowManager.registerLifecycleNotifications { _ in .notificationAlreadyRegistered })
    }

    @Test
    func automaticTilingReservesOnlyOverlappingTilesForAppRules() {
        let bounds = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let tiles = FrameCalculator.tiles(for: .defaultTwoByFour(), in: bounds)
        #expect(AppModel.availableTiles(tiles, reserving: [tiles[0].rect]) == Array(tiles.dropFirst()))
        #expect(AppModel.availableTiles(tiles, reserving: [bounds]).isEmpty)
        #expect(AppModel.availableTiles(tiles, reserving: []) == tiles)

        // Touching edges (cellGap == 0) and 2pt spillover into a neighbor must not reserve the adjacent tile.
        let flushLayout = GridLayout.uniform(name: "Flush", rows: 1, columns: 2, outerMargin: 0, cellGap: 0)
        let flushTiles = FrameCalculator.tiles(for: flushLayout, in: bounds)
        let slightSpillover = CGRect(
            x: flushTiles[0].rect.minX,
            y: flushTiles[0].rect.minY,
            width: flushTiles[0].rect.width + 2,
            height: flushTiles[0].rect.height
        )
        #expect(AppModel.availableTiles(flushTiles, reserving: [flushTiles[0].rect]) == [flushTiles[1]])
        #expect(AppModel.availableTiles(flushTiles, reserving: [slightSpillover]) == [flushTiles[1]])
    }

    @Test("AppModel persists automaticTiling toggle and resets it with settings reset")
    func automaticTilingPersistenceAndReset() {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(!model.automaticTiling)

        model.automaticTiling = true
        let reloaded = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(reloaded.automaticTiling)

        reloaded.resetAllSettingsToDefaults()
        #expect(!reloaded.automaticTiling)
    }

    private func makeTempStore() -> (PresetStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TesserGridAppTests-\(UUID().uuidString)", isDirectory: true)
        return (PresetStore(fileURL: dir.appendingPathComponent("state.json")), dir)
    }

    private func sampleDisplays() -> [DisplayInfo] {
        [
            DisplayInfo(
                id: "right-display",
                cgDisplayID: 2,
                localizedName: "External 4K",
                isPrimary: false,
                frameAppKit: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
                visibleFrameAppKit: CGRect(x: 1920, y: 0, width: 2560, height: 1415),
                frameAX: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
                visibleFrameAX: CGRect(x: 1920, y: 25, width: 2560, height: 1415)
            ),
            DisplayInfo(
                id: "left-display",
                cgDisplayID: 1,
                localizedName: "Built-in Retina",
                isPrimary: true,
                frameAppKit: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                frameAX: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                visibleFrameAX: CGRect(x: 0, y: 25, width: 1920, height: 1055)
            )
        ]
    }

    @Test("Rapid focus commands wait for activation and pause cancels both in-flight and queued commands")
    func focusOrder() async {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(store: store, enableOnboardingPrompt: false)
        var position = 0
        model.enqueueFocus {
            await Task.yield()
            position = 1
        }
        await model.enqueueFocus { position += 1 }.value
        #expect(position == 2)

        // Pause must cancel an already-running in-flight focus task AND discard queued followers.
        var inFlightStarted = false
        var inFlightSawCancellation = false
        let inFlight = model.enqueueFocus {
            inFlightStarted = true
            try? await Task.sleep(for: .seconds(5))
            inFlightSawCancellation = Task.isCancelled
            if !Task.isCancelled {
                position += 10
            }
        }
        let queued = model.enqueueFocus { position += 1 }

        // Let the first task begin and suspend in Task.sleep before pausing.
        for _ in 0..<20 where !inFlightStarted {
            await Task.yield()
        }
        #expect(inFlightStarted)

        model.isPaused = true
        model.isPaused = false
        await inFlight.value
        await queued.value
        #expect(inFlightSawCancellation)
        #expect(position == 2)

        // Subsequent focus commands after resuming still execute normally.
        await model.enqueueFocus { position += 1 }.value
        #expect(position == 3)
    }

    @Test("AppModel persists drag-to-snap toggle, excluded apps, and deduplicates shortcuts")
    func appModelPersistenceAndShortcuts() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(model.isDragToSnapEnabled == true)

        model.isDragToSnapEnabled = false
        model.lockGridLayout = true
        model.addExcludedBundleID("  com.example.App  ")
        model.addExcludedBundleID("com.example.App") // duplicate ignored
        #expect(model.excludedBundleIdentifierList == ["com.example.App"])

        // Reassigning an existing shortcut removes the collision from the previous action
        let focusLeft = ShortcutBinding(keyCode: 123, modifiers: ShortcutModifiers(option: true))
        model.setShortcut(focusLeft, for: .focusLeft)
        let existingMoveLeft = try #require(model.shortcutBinding(for: .moveLeft))
        model.setShortcut(existingMoveLeft, for: .cycleNextLayout)
        #expect(model.shortcutBinding(for: .cycleNextLayout) == existingMoveLeft)
        #expect(model.shortcutBinding(for: .moveLeft) == nil)

        // Reloading from disk preserves persisted toggle, grid lock, and excluded apps
        let reloaded = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(reloaded.shortcutBinding(for: .focusLeft) == focusLeft)
        #expect(reloaded.isDragToSnapEnabled == false)
        #expect(reloaded.lockGridLayout == true)
        #expect(reloaded.excludedBundleIdentifierList == ["com.example.App"])
        #expect(reloaded.shortcutBinding(for: .cycleNextLayout) == existingMoveLeft)

        reloaded.removeExcludedBundleID("com.example.App")
        #expect(reloaded.excludedBundleIdentifierList.isEmpty)

        reloaded.resetShortcutsToDefaults()
        #expect(reloaded.shortcutBinding(for: .moveLeft) == ShortcutBinding.defaults[.moveLeft])
    }

    @Test("AppModel exports and imports layouts as JSON without duplicating built-in defaults")
    func appModelExportAndImport() throws {
        let (storeA, dirA) = makeTempStore()
        let (storeB, dirB) = makeTempStore()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let modelA = AppModel(store: storeA, enableOnboardingPrompt: false)
        let starterCount = modelA.defaultLayouts.count
        // Editing gap/margin on a Default preset forks a Custom preset so factory defaults stay intact
        modelA.setWindowGap(16)
        modelA.setOuterMargin(20)
        #expect(modelA.defaultLayouts.count == starterCount)
        #expect(modelA.customLayouts.count == 1)
        #expect(modelA.defaultLayouts.allSatisfy { $0.cellGap == 8 && $0.outerMargin == 8 })

        let exportURL = dirA.appendingPathComponent("exported-layouts.json")
        try modelA.exportLayouts(to: exportURL)

        let modelB = AppModel(store: storeB, enableOnboardingPrompt: false)
        let importedCount = try modelB.importLayouts(from: exportURL)
        #expect(importedCount == modelA.layouts.count)
        // Built-in defaults were matched & deduplicated rather than doubled
        #expect(modelB.defaultLayouts.count == starterCount)
        #expect(modelB.customLayouts.count == 1)
        #expect(modelB.layouts.contains(where: { !$0.isDefault && $0.cellGap == 16 && $0.outerMargin == 20 }))
    }

    @Test("GridEditorViewModel manages presets, nudges dividers, and sanitizes blank names")
    func gridEditorViewModelOperations() {
        let displays = sampleDisplays()
        let initial = GridCore.GridLayout.defaultTwoByFour()
        var savedLayout: GridCore.GridLayout?

        let vm = GridEditorViewModel(
            displays: displays,
            targetDisplay: displays[1],
            allLayouts: [initial],
            initialLayout: initial,
            onSelectDisplay: { _ in },
            onSaveAndApply: { layout, _ in savedLayout = layout },
            onCreateLayout: { _, _ in },
            onDeleteLayout: { _ in true },
            onCancel: {}
        )

        #expect(!vm.canDeleteCurrentLayout)

        // Nudge first column divider by +5%
        let originalDivider = vm.draftLayout.columnDividers[0]
        vm.nudgeDivider(axis: .column, index: 0, delta: 0.05)
        #expect(abs(vm.draftLayout.columnDividers[0] - (originalDivider + 0.05)) < 1e-6)

        // Create a mosaic preset and verify split/nudge
        vm.createNewPreset(.mosaicFocusAndStack)
        #expect(vm.draftLayout.isMosaic)
        #expect(vm.canDeleteCurrentLayout)

        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let dividers = FrameCalculator.mosaicDividers(for: vm.draftLayout, in: screen)
        #expect(dividers.count == 2)
        vm.nudgeMosaicDivider(dividers[0], delta: 0.05)
        let updatedDividers = FrameCalculator.mosaicDividers(for: vm.draftLayout, in: screen)
        #expect(abs(updatedDividers[0].ratio - (dividers[0].ratio + 0.05)) < 1e-6)

        // Blank names are replaced with a readable fallback on save
        vm.draftLayout.name = "   "
        vm.saveAndClose()
        #expect(savedLayout?.name == "Dynamic 3 tiles")
    }

    @Test("DragMonitor distinguishes true anchored edge resizes from mixed-DPI moves")
    func anchoredEdgeResizeDetection() {
        let initial = CGRect(x: 100, y: 100, width: 800, height: 600)

        // Dragging right edge wider (minX stays anchored) -> true
        let rightResize = CGRect(x: 100, y: 100, width: 860, height: 600)
        #expect(DragMonitor.isAnchoredEdgeResize(initial: initial, live: rightResize))

        // Dragging top-left corner (maxX and maxY stay anchored) -> true
        let topLeftResize = CGRect(x: 60, y: 70, width: 840, height: 630)
        #expect(DragMonitor.isAnchoredEdgeResize(initial: initial, live: topLeftResize))

        // Mixed-DPI multi-monitor move: window shifts across screens AND macOS tweaks width by 4pt
        // Neither minX nor maxX stays anchored -> false (classified as window drag, not resize)
        let mixedDPIMove = CGRect(x: 1650, y: 120, width: 804, height: 600)
        #expect(!DragMonitor.isAnchoredEdgeResize(initial: initial, live: mixedDPIMove))

        // Pure translation with no size change -> false
        let pureMove = CGRect(x: 240, y: 180, width: 800, height: 600)
        #expect(!DragMonitor.isAnchoredEdgeResize(initial: initial, live: pureMove))

        // Horizontal window move with minor height jitter (e.g. menu bar/notch clamp) -> false
        let horizontalMoveWithHeightJitter = CGRect(x: 150, y: 100, width: 800, height: 594)
        #expect(!DragMonitor.isAnchoredEdgeResize(initial: initial, live: horizontalMoveWithHeightJitter))

        // Vertical window move with minor width jitter -> false
        let verticalMoveWithWidthJitter = CGRect(x: 100, y: 160, width: 794, height: 600)
        #expect(!DragMonitor.isAnchoredEdgeResize(initial: initial, live: verticalMoveWithWidthJitter))
    }

    @Test("DragMonitor verifies edge proximity and suppresses linked resize during drag-to-snap or sweep modifiers")
    func edgeProximityAndSweepSuppression() {
        let initial = CGRect(x: 100, y: 100, width: 800, height: 600)
        let rightResize = CGRect(x: 100, y: 100, width: 860, height: 600)
        let topResize = CGRect(x: 100, y: 80, width: 800, height: 620)
        let topLeftResize = CGRect(x: 80, y: 80, width: 820, height: 620)

        // Clicking near right edge -> true; clicking in titlebar interior -> false
        #expect(DragMonitor.isPointerNearResizedEdge(
            mouseDownLocation: CGPoint(x: 898, y: 350),
            initial: initial,
            live: rightResize
        ))
        #expect(!DragMonitor.isPointerNearResizedEdge(
            mouseDownLocation: CGPoint(x: 450, y: 116),
            initial: initial,
            live: rightResize
        ))

        // Clicking near top resize border -> true; clicking middle of 28pt titlebar -> false
        #expect(DragMonitor.isPointerNearResizedEdge(
            mouseDownLocation: CGPoint(x: 450, y: 102),
            initial: initial,
            live: topResize
        ))
        #expect(!DragMonitor.isPointerNearResizedEdge(
            mouseDownLocation: CGPoint(x: 450, y: 116),
            initial: initial,
            live: topResize
        ))

        // Corner resize requires pointer near both moved edges
        #expect(DragMonitor.isPointerNearResizedEdge(
            mouseDownLocation: CGPoint(x: 102, y: 103),
            initial: initial,
            live: topLeftResize
        ))
        #expect(!DragMonitor.isPointerNearResizedEdge(
            mouseDownLocation: CGPoint(x: 102, y: 400),
            initial: initial,
            live: topLeftResize
        ))

        // Sweep modifier (⌥ when trigger is ⌘) and trigger modifier (⌘) both suppress linked resize
        #expect(DragMonitor.shouldSuppressLinkedResize(
            flags: [.maskAlternate],
            dragTrigger: .command,
            isDragToSnapEnabled: true
        ))
        #expect(DragMonitor.shouldSuppressLinkedResize(
            flags: [.maskCommand],
            dragTrigger: .command,
            isDragToSnapEnabled: true
        ))
        #expect(DragMonitor.shouldSuppressLinkedResize(
            flags: [.maskCommand, .maskAlternate],
            dragTrigger: .command,
            isDragToSnapEnabled: true
        ))
        // When trigger is Option, Shift is the sweep modifier
        #expect(DragMonitor.shouldSuppressLinkedResize(
            flags: [.maskShift],
            dragTrigger: .option,
            isDragToSnapEnabled: true
        ))
        // Plain unmodified edge resize is allowed
        #expect(!DragMonitor.shouldSuppressLinkedResize(
            flags: [],
            dragTrigger: .command,
            isDragToSnapEnabled: true
        ))
        // When dragTrigger == .none, plain unmodified edge resize is still allowed, while sweep modifier suppresses it
        #expect(!DragMonitor.shouldSuppressLinkedResize(
            flags: [],
            dragTrigger: .none,
            isDragToSnapEnabled: true
        ))
        #expect(DragMonitor.shouldSuppressLinkedResize(
            flags: [.maskAlternate],
            dragTrigger: .none,
            isDragToSnapEnabled: true
        ))
        // When Lock Grid Layout is enabled, linked resize is always blocked even without modifiers
        #expect(DragMonitor.shouldSuppressLinkedResize(
            flags: [],
            dragTrigger: .command,
            isDragToSnapEnabled: true,
            lockGridLayout: true
        ))
    }

    @Test("UpdateChecker evaluates GitHub release responses accurately")
    func updateCheckerResponseEvaluation() {
        let newerJSON = Data("""
        {
          "tag_name": "v0.2.0",
          "name": "TesserGrid v0.2.0",
          "html_url": "https://github.com/TesserGrid/tessergrid-macos/releases/tag/v0.2.0",
          "draft": false
        }
        """.utf8)
        let available = UpdateChecker.evaluateResponseData(newerJSON, currentVersionString: "0.1.0")
        if case .available(let info) = available {
            #expect(info.tagName == "v0.2.0")
            #expect(info.version == SemanticVersion(major: 0, minor: 2, patch: 0))
        } else {
            Issue.record("Expected .available, got \(available)")
        }

        let sameJSON = Data("""
        {
          "tag_name": "v0.1.0",
          "name": "TesserGrid v0.1.0",
          "html_url": "https://github.com/TesserGrid/tessergrid-macos/releases/tag/v0.1.0",
          "draft": false
        }
        """.utf8)
        #expect(
            UpdateChecker.evaluateResponseData(sameJSON, currentVersionString: "0.1.0")
                == .upToDate(currentVersion: "0.1.0")
        )

        let draftJSON = Data("""
        {
          "tag_name": "v9.0.0",
          "html_url": "https://github.com/TesserGrid/tessergrid-macos/releases/tag/v9.0.0",
          "draft": true
        }
        """.utf8)
        if case .failed = UpdateChecker.evaluateResponseData(draftJSON, currentVersionString: "0.1.0") {
            // Expected
        } else {
            Issue.record("Draft releases should not be offered as updates")
        }
    }

    @Test("DisplayManager orders displays left-to-right and wraps adjacent selection")
    func displayOrderingAndAdjacentSelection() {
        let displays = sampleDisplays()
        let ordered = DisplayManager.ordered(displays)
        #expect(ordered.map(\.id) == ["left-display", "right-display"])

        let next = DisplayManager.adjacentDisplay(in: displays, from: ordered[0], step: 1)
        #expect(next?.id == "right-display")

        let wrappedNext = DisplayManager.adjacentDisplay(in: displays, from: ordered[1], step: 1)
        #expect(wrappedNext?.id == "left-display")

        let prev = DisplayManager.adjacentDisplay(in: displays, from: ordered[0], step: -1)
        #expect(prev?.id == "right-display")
    }

    @Test("SettingsTab.about defines expected title, symbol, and toolbarIdentifier round-trip")
    func settingsTabAboutRoundTrip() {
        #expect(SettingsTab.allCases.contains(.about))
        #expect(SettingsTab.about.title == "About")
        #expect(SettingsTab.about.symbolName == "info.circle")
        #expect(
            SettingsTab.about.toolbarIdentifier
                == NSToolbarItem.Identifier("com.tessergrid.settings.about")
        )
        #expect(SettingsTab(toolbarIdentifier: SettingsTab.about.toolbarIdentifier) == .about)

        for tab in SettingsTab.allCases {
            #expect(SettingsTab(toolbarIdentifier: tab.toolbarIdentifier) == tab)
        }
        #expect(SettingsTab(toolbarIdentifier: NSToolbarItem.Identifier("com.tessergrid.settings.unknown")) == nil)
    }

    @Test("SpaceManager parses separate-display and shared-Main managed spaces cleanly")
    func spaceManagerParsing() {
        let separateRaw: [[String: Any]] = [
            [
                "Display Identifier": "DISP-UUID-1",
                "Current Space": ["uuid": "SPACE-2", "id64": NSNumber(value: 20), "type": NSNumber(value: 0)],
                "Spaces": [
                    ["uuid": "SPACE-1", "id64": NSNumber(value: 10), "type": NSNumber(value: 0)],
                    ["uuid": "SPACE-2", "id64": NSNumber(value: 20), "type": NSNumber(value: 0)],
                    ["uuid": "FULLSCREEN-1", "id64": NSNumber(value: 30), "type": NSNumber(value: 4)]
                ]
            ]
        ]
        let separate = SpaceManager.parseManagedDisplaySpaces(separateRaw)
        #expect(separate.activeSpace(forDisplayID: "DISP-UUID-1")?.id == "SPACE-2")
        #expect(separate.activeSpace(forDisplayID: "DISP-UUID-1")?.displayName == "Desktop 2")
        let allSpaces = separate.spaces(forDisplayID: "DISP-UUID-1")
        #expect(allSpaces.count == 3)
        #expect(allSpaces[0].desktopIndex == 1)
        #expect(allSpaces[1].desktopIndex == 2)
        #expect(allSpaces[2].isUserDesktop == false)
        #expect(allSpaces[2].desktopIndex == nil)

        // Shared Spaces mode ("Main") falls back for any display ID
        let sharedRaw: [[String: Any]] = [
            [
                "Display Identifier": "Main",
                "Current Space": ["uuid": "", "id64": NSNumber(value: 42), "type": NSNumber(value: 0)],
                "Spaces": [
                    ["uuid": "", "id64": NSNumber(value: 41), "type": NSNumber(value: 0)],
                    ["uuid": "", "id64": NSNumber(value: 42), "type": NSNumber(value: 0)]
                ]
            ]
        ]
        let shared = SpaceManager.parseManagedDisplaySpaces(sharedRaw)
        #expect(shared.activeSpace(forDisplayID: "ANY-MONITOR")?.id == "space-42")
        #expect(shared.activeSpace(forDisplayID: "ANY-MONITOR")?.displayName == "Desktop 2")
    }

    @Test("AppModel assigns and switches different grids per workspace on the same monitor")
    func appModelPerWorkspaceLayouts() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let displayID = DisplayManager().primaryDisplay?.id ?? "primary"
        @MainActor
        final class SpaceSelectionBox {
            var activeSpaceUUID = "SPACE-DESK-1"
        }
        let box = SpaceSelectionBox()

        let spaceManager = SpaceManager(observeSystemNotifications: false) {
            let currentUUID = box.activeSpaceUUID
            let s1 = SpaceInfo(
                id: "SPACE-DESK-1",
                cgSpaceID: 1,
                displayID: displayID,
                desktopIndex: 1,
                isUserDesktop: true,
                isCurrent: currentUUID == "SPACE-DESK-1"
            )
            let s2 = SpaceInfo(
                id: "SPACE-DESK-2",
                cgSpaceID: 2,
                displayID: displayID,
                desktopIndex: 2,
                isUserDesktop: true,
                isCurrent: currentUUID == "SPACE-DESK-2"
            )
            let active = currentUUID == "SPACE-DESK-1" ? s1 : s2
            return SpaceSnapshot(
                spacesByDisplayID: [displayID: [s1, s2]],
                activeSpaceByDisplayID: [displayID: active],
                sharedSpaces: [],
                sharedActiveSpace: nil
            )
        }

        let model = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        let layouts = model.layouts
        #expect(layouts.count >= 2)
        let layoutA = layouts[0]
        let layoutB = layouts[1]

        // Monitor default = layoutA, Desktop 2 override = layoutB
        model.selectLayout(layoutA, scope: .displayDefault)
        model.selectLayout(layoutB, scope: .workspace(spaceID: "SPACE-DESK-2"))

        // While on Desktop 1 -> inherits layoutA
        #expect(model.activeLayout.id == layoutA.id)
        #expect(!model.hasExplicitActiveWorkspaceLayout)

        // Switch to Desktop 2 -> resolves layoutB
        box.activeSpaceUUID = "SPACE-DESK-2"
        spaceManager.refresh()
        #expect(model.activeLayout.id == layoutB.id)
        #expect(model.hasExplicitActiveWorkspaceLayout)

        // Reloading from disk preserves per-workspace assignments
        let reloaded = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        #expect(reloaded.activeLayout.id == layoutB.id)

        // Clearing workspace override restores monitor default (layoutA)
        reloaded.clearWorkspaceAssignment()
        #expect(reloaded.activeLayout.id == layoutA.id)
        #expect(!reloaded.hasExplicitActiveWorkspaceLayout)
    }

    @Test("LiquidGlassSupport respects Reduce Transparency and OS availability")
    func liquidGlassSupportChecks() {
        // Reduce Transparency must always disable Liquid Glass regardless of OS version
        #expect(!LiquidGlassSupport.shouldUseLiquidGlass(reduceTransparency: true))
        #expect(
            LiquidGlassSupport.shouldUseLiquidGlass(reduceTransparency: false)
                == LiquidGlassSupport.isAvailableOnCurrentOS
        )
    }

    @Test("DragMonitor honors custom sweep modifier and avoids collisions with drag trigger")
    func customSweepModifierResolution() {
        let customShift = DragMonitor.secondarySweepModifier(for: .command, preferred: .shift)
        #expect(customShift.0 == .maskShift)
        #expect(customShift.1 == "⇧")

        let customControl = DragMonitor.secondarySweepModifier(for: .command, preferred: .control)
        #expect(customControl.0 == .maskControl)
        #expect(customControl.1 == "⌃")

        // When preferred collides with dragTrigger, falls back to non-conflicting automatic modifier
        let collidingCommand = DragMonitor.secondarySweepModifier(for: .command, preferred: .command)
        #expect(collidingCommand.0 == .maskAlternate)
        #expect(collidingCommand.1 == "⌥")

        let collidingOption = DragMonitor.secondarySweepModifier(for: .option, preferred: .option)
        #expect(collidingOption.0 == .maskShift)
        #expect(collidingOption.1 == "⇧")
    }

    @Test("AppModel toggles grid lock, persists custom sweep modifier, and prunes unused workspace overrides")
    func appModelLockToggleSweepModifierAndPruning() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let displayID = DisplayManager().primaryDisplay?.id ?? "primary"
        let spaceManager = SpaceManager(observeSystemNotifications: false) {
            let s1 = SpaceInfo(
                id: "ACTIVE-SPACE-1",
                cgSpaceID: 1,
                displayID: displayID,
                desktopIndex: 1,
                isUserDesktop: true,
                isCurrent: true
            )
            return SpaceSnapshot(
                spacesByDisplayID: [displayID: [s1]],
                activeSpaceByDisplayID: [displayID: s1],
                sharedSpaces: [],
                sharedActiveSpace: nil
            )
        }

        let model = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        #expect(model.lockGridLayout == false)
        model.toggleLockGridLayout(showFeedback: false)
        #expect(model.lockGridLayout == true)

        model.sweepModifier = .shift
        let layoutB = try #require(model.layouts.last)
        model.selectLayout(layoutB, scope: .workspace(spaceID: "ACTIVE-SPACE-1"))
        model.selectLayout(layoutB, scope: .workspace(spaceID: "STALE-SPACE-99"))
        #expect(model.unusedWorkspaceAssignmentCount == 1)

        let pruned = model.pruneUnusedWorkspaceAssignments()
        #expect(pruned == 1)
        #expect(model.unusedWorkspaceAssignmentCount == 0)
        #expect(model.hasExplicitWorkspaceLayout(forDisplayID: displayID, spaceID: "ACTIVE-SPACE-1"))

        let reloaded = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        #expect(reloaded.lockGridLayout == true)
        #expect(reloaded.sweepModifier == .shift)
        #expect(reloaded.unusedWorkspaceAssignmentCount == 0)
    }

    @Test("UpdateChecker parses universal zip asset, validates download URL & SHA-256, and checks bundle location")
    func updateCheckerAssetParsingAndVerification() throws {
        let validSHA = "43787fc2344382e148feafb9ff1df3dccd4e369a552edb536e9744fb09edea1f"
        let releaseJSON = Data("""
        {
          "tag_name": "v0.2.0",
          "name": "TesserGrid v0.2.0",
          "html_url": "https://github.com/TesserGrid/tessergrid-macos/releases/tag/v0.2.0",
          "draft": false,
          "assets": [
            {
              "name": "TesserGrid-0.2.0-macos-universal.zip",
              "browser_download_url": "https://github.com/TesserGrid/tessergrid-macos/releases/download/v0.2.0/TesserGrid-0.2.0-macos-universal.zip",
              "size": 2205024,
              "digest": "sha256:\(validSHA)"
            }
          ]
        }
        """.utf8)

        let result = UpdateChecker.evaluateResponseData(releaseJSON, currentVersionString: "0.1.5")
        if case .available(let info) = result {
            #expect(info.canInstallDirectly)
            #expect(info.downloadURL?.absoluteString == "https://github.com/TesserGrid/tessergrid-macos/releases/download/v0.2.0/TesserGrid-0.2.0-macos-universal.zip")
            #expect(info.expectedSHA256 == validSHA)
            #expect(info.assetSizeBytes == 2205024)
        } else {
            Issue.record("Expected .available with direct download asset, got \(result)")
        }

        // Untrusted download host must be rejected
        let evilJSON = Data("""
        {
          "tag_name": "v0.2.0",
          "html_url": "https://github.com/TesserGrid/tessergrid-macos/releases/tag/v0.2.0",
          "draft": false,
          "assets": [
            {
              "name": "TesserGrid-0.2.0-macos-universal.zip",
              "browser_download_url": "https://evil.example.com/TesserGrid.zip",
              "digest": "sha256:not-a-valid-hash"
            }
          ]
        }
        """.utf8)
        if case .available(let info) = UpdateChecker.evaluateResponseData(evilJSON, currentVersionString: "0.1.5") {
            #expect(!info.canInstallDirectly)
            #expect(info.downloadURL == nil)
            #expect(info.expectedSHA256 == nil)
        } else {
            Issue.record("Expected .available with nil downloadURL for untrusted host")
        }

        // CryptoKit SHA-256 helper matches standard digest for "tessergrid"
        let sha = UpdateChecker.sha256Hex(of: Data("hello".utf8))
        #expect(sha == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")

        // Installable bundle location check rejects AppTranslocation, /Volumes, and non-.app paths
        #expect(!UpdateChecker.isInstallableAppBundleURL(URL(fileURLWithPath: "/Volumes/TesserGrid/TesserGrid.app")))
        #expect(!UpdateChecker.isInstallableAppBundleURL(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/123/d/TesserGrid.app")))
        #expect(!UpdateChecker.isInstallableAppBundleURL(URL(fileURLWithPath: "/tmp/TesserGrid")))

        let writableTempApp = FileManager.default.temporaryDirectory.appendingPathComponent("TesserGrid.app")
        #expect(UpdateChecker.isInstallableAppBundleURL(writableTempApp))

        // Progress message formatting across download, install, and relaunch phases
        let sampleRelease = ReleaseInfo(
            tagName: "v0.2.1",
            version: SemanticVersion(major: 0, minor: 2, patch: 1),
            title: "TesserGrid v0.2.1",
            releaseURL: UpdateChecker.releasesPageURL
        )
        let dlMsg = UpdateChecker.progressMessage(
            for: .downloading(sampleRelease, progress: 0.5, downloadedBytes: 1_000_000, totalBytes: 2_000_000)
        )
        #expect(dlMsg.contains("Downloading v0.2.1…"))
        #expect(dlMsg.contains("50%"))

        let dlUnknownTotal = UpdateChecker.progressMessage(
            for: .downloading(sampleRelease, progress: nil, downloadedBytes: 512_000, totalBytes: nil)
        )
        #expect(dlUnknownTotal.contains("Downloading v0.2.1…"))

        let installMsg = UpdateChecker.progressMessage(for: .installing(sampleRelease))
        #expect(installMsg == "Verifying & installing v0.2.1…")

        let relaunchMsg = UpdateChecker.progressMessage(for: .relaunching(sampleRelease))
        #expect(relaunchMsg == "Relaunching TesserGrid…")
    }

    @Test("Multi-monitor Settings selection resolves each display's active space and assigned grid")
    func multiMonitorSpaceAndAssignedGridResolution() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let displays = sampleDisplays()
        let left = displays[1]   // id: "left-display"
        let right = displays[0]  // id: "right-display"

        let spaceManager = SpaceManager(observeSystemNotifications: false) {
            SpaceManager.parseManagedDisplaySpaces([
                [
                    "Display Identifier": "LEFT-DISPLAY", // mixed/uppercase vs lowercase display ID
                    "Current Space": ["uuid": "SPACE-LEFT-1", "id64": NSNumber(value: 1), "type": NSNumber(value: 0)],
                    "Spaces": [
                        ["uuid": "SPACE-LEFT-1", "id64": NSNumber(value: 1), "type": NSNumber(value: 0)]
                    ]
                ],
                [
                    "Display Identifier": "RIGHT-DISPLAY",
                    "Current Space": ["uuid": "SPACE-RIGHT-2", "id64": NSNumber(value: 2), "type": NSNumber(value: 0)],
                    "Spaces": [
                        ["uuid": "SPACE-RIGHT-1", "id64": NSNumber(value: 3), "type": NSNumber(value: 0)],
                        ["uuid": "SPACE-RIGHT-2", "id64": NSNumber(value: 2), "type": NSNumber(value: 0)]
                    ]
                ]
            ])
        }

        let model = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        let layoutA = model.layouts[0]
        let layoutB = model.layouts[1]

        model.selectLayout(layoutA, for: left, scope: .activeWorkspace)
        model.selectLayout(layoutB, for: right, scope: .activeWorkspace)

        let leftSpaceID = model.defaultSelectedSpaceID(forDisplayID: left.id)
        let rightSpaceID = model.defaultSelectedSpaceID(forDisplayID: right.id)
        #expect(leftSpaceID == "SPACE-LEFT-1")
        #expect(rightSpaceID == "SPACE-RIGHT-2")

        #expect(model.layout(forDisplayID: left.id, spaceID: leftSpaceID).id == layoutA.id)
        #expect(model.layout(forDisplayID: right.id, spaceID: rightSpaceID).id == layoutB.id)

        // Disambiguating identical display names appends 1-based suffixes
        let dupA = DisplayInfo(
            id: "dup-a",
            cgDisplayID: 10,
            localizedName: "Studio Display",
            isPrimary: true,
            frameAppKit: .zero,
            visibleFrameAppKit: .zero,
            frameAX: .zero,
            visibleFrameAX: .zero
        )
        let dupB = DisplayInfo(
            id: "dup-b",
            cgDisplayID: 11,
            localizedName: "Studio Display",
            isPrimary: false,
            frameAppKit: .zero,
            visibleFrameAppKit: .zero,
            frameAX: .zero,
            visibleFrameAX: .zero
        )
        #expect(dupA.disambiguatedName(in: [dupA, dupB]) == "Studio Display (1)")
        #expect(dupB.disambiguatedName(in: [dupA, dupB]) == "Studio Display (2)")
        #expect(left.disambiguatedName(in: displays) == "Built-in Retina")
    }

    @Test("AppModel resets all options without wiping custom grids, and resets all grids without wiping options")
    func appModelResetOptionsAndResetGrids() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel(store: store, enableOnboardingPrompt: false)
        // Customize options
        model.isDragToSnapEnabled = false
        model.dragTrigger = .option
        model.sweepModifier = .control
        model.enableDividerAutoSpan = false
        model.dividerSpanThreshold = 40
        model.enableLinkedWindowResizing = false
        model.lockGridLayout = true
        model.addExcludedBundleID("com.example.Ignored")
        model.setShortcut(nil, for: .moveLeft)

        // Add a custom layout via import so we verify Default vs Custom grouping
        let customLayout = GridLayout.uniform(name: "Custom Lab", rows: 3, columns: 3)
        let exportURL = dir.appendingPathComponent("custom.json")
        try PresetStore.exportLayoutsData([customLayout]).write(to: exportURL)
        _ = try model.importLayouts(from: exportURL)

        #expect(model.defaultLayouts.count == GridLayout.starterPresets().count)
        #expect(model.customLayouts.map(\.name) == ["Custom Lab"])

        // Reset all options -> restores AppSettings defaults, keeps custom grid
        model.resetAllSettingsToDefaults()
        #expect(model.isDragToSnapEnabled == true)
        #expect(model.dragTrigger == .command)
        #expect(model.sweepModifier == .automatic)
        #expect(model.enableDividerAutoSpan == true)
        #expect(model.dividerSpanThreshold == 24)
        #expect(model.enableLinkedWindowResizing == true)
        #expect(model.lockGridLayout == false)
        #expect(model.excludedBundleIdentifierList.isEmpty)
        #expect(model.shortcutBinding(for: .moveLeft) == ShortcutBinding.defaults[.moveLeft])
        #expect(model.customLayouts.map(\.name) == ["Custom Lab"])

        // Modify an option again, then reset all grids -> restores starter grids only, keeps option
        model.dragTrigger = .shift
        let fresh = model.resetAllLayoutsToDefaults()
        #expect(fresh.count == GridLayout.starterPresets().count)
        #expect(model.customLayouts.isEmpty)
        #expect(model.defaultLayouts.count == GridLayout.starterPresets().count)
        #expect(model.dragTrigger == .shift)
    }

    @Test("GridEditorViewModel guards unsaved changes before switching grids, displays, or creating presets")
    func gridEditorUnsavedChangesConfirmationAndReset() {
        let displays = sampleDisplays()
        let first = GridCore.GridLayout.defaultTwoByFour()
        let second = GridCore.GridLayout.uniform(name: "Halves", rows: 1, columns: 2, isDefault: true)
        var savedInPlace: [GridCore.GridLayout] = []
        var switchedDisplays: [String] = []
        var resetCalled = false

        let vm = GridEditorViewModel(
            displays: displays,
            targetDisplay: displays[1],
            allLayouts: [first, second],
            initialLayout: first,
            onSelectDisplay: { display in switchedDisplays.append(display.id) },
            onSaveAndApply: { _, _ in },
            onSaveLayoutOnly: { layout, _ in savedInPlace.append(layout) },
            onCreateLayout: { _, _ in },
            onDeleteLayout: { _ in true },
            onResetAllLayouts: {
                resetCalled = true
                return GridCore.GridLayout.starterPresets()
            },
            onCancel: {}
        )

        #expect(!vm.hasUnsavedChanges)

        // Switching presets while clean applies immediately with no confirmation
        vm.requestSelectPreset(id: second.id)
        #expect(vm.pendingUnsavedAction == nil)
        #expect(vm.draftLayout.id == second.id)
        #expect(!vm.hasUnsavedChanges)

        // Edit the current grid -> becomes dirty
        vm.draftLayout.cellGap = 24
        #expect(vm.hasUnsavedChanges)

        // Requesting another preset defers to pendingUnsavedAction
        vm.requestSelectPreset(id: first.id)
        #expect(vm.pendingUnsavedAction == .selectPreset(first.id))
        #expect(vm.draftLayout.id == second.id)

        // Cancelling keeps the current edited grid intact
        vm.cancelPendingAction()
        #expect(vm.pendingUnsavedAction == nil)
        #expect(vm.draftLayout.id == second.id)
        #expect(vm.draftLayout.cellGap == 24)
        #expect(vm.hasUnsavedChanges)

        // Confirming with saveFirst: true forks modified Default into a Custom grid, preserving original Default
        vm.requestSelectPreset(id: first.id)
        vm.confirmPendingAction(saveFirst: true)
        #expect(savedInPlace.count == 1)
        #expect(savedInPlace[0].id != second.id)
        #expect(!savedInPlace[0].isDefault)
        #expect(savedInPlace[0].name == "Halves Custom")
        #expect(savedInPlace[0].cellGap == 24)
        #expect(vm.allLayouts.contains(where: { $0.id == second.id && $0.isDefault && $0.cellGap == 8 }))
        #expect(vm.draftLayout.id == first.id)
        #expect(!vm.hasUnsavedChanges)

        // Edit first, then discard when switching display
        vm.draftLayout.outerMargin = 32
        #expect(vm.hasUnsavedChanges)
        vm.requestSelectDisplay(displays[0])
        #expect(vm.pendingUnsavedAction == .selectDisplay(displays[0]))
        vm.confirmPendingAction(saveFirst: false)
        #expect(savedInPlace.count == 1) // no extra save
        #expect(switchedDisplays == [displays[0].id])

        // Duplicating marks copy as Custom (isDefault == false)
        vm.duplicateCurrentPreset()
        #expect(!vm.draftLayout.isDefault)
        #expect(vm.customLayouts.count == 2)

        // Resetting all layouts restores defaults and clears dirty state
        vm.draftLayout.name = "Modified Unsaved"
        #expect(vm.hasUnsavedChanges)
        vm.resetAllLayouts()
        #expect(resetCalled)
        #expect(!vm.hasUnsavedChanges)
        #expect(vm.customLayouts.isEmpty)
        #expect(vm.defaultLayouts.count == GridCore.GridLayout.starterPresets().count)
    }

    @Test("Changing primary monitor default does not alter unassigned secondary monitor layout")
    func primaryMonitorDefaultIsolation() {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let displays = sampleDisplays()
        let primary = displays[1]
        let secondary = displays[0]

        let model = AppModel(store: store, enableOnboardingPrompt: false)
        let defaultLayout = model.layouts[0]
        let alternateLayout = model.layouts[1]

        model.selectLayout(alternateLayout, for: primary, scope: .displayDefault)

        #expect(model.layout(forDisplayID: primary.id, spaceID: nil).id == alternateLayout.id)
        #expect(model.layout(forDisplayID: secondary.id, spaceID: nil).id == defaultLayout.id)
    }

    @Test("GridEditorViewModel supports Undo/Redo across discrete and continuous edits and guards Cancel")
    func gridEditorUndoRedoCancelAndDefaultFork() {
        let displays = sampleDisplays()
        let starter = GridCore.GridLayout.defaultTwoByFour()
        let custom = GridCore.GridLayout.uniform(name: "My Custom", rows: 2, columns: 2, isDefault: false)
        var savedAndApplied: [GridCore.GridLayout] = []
        var cancelCount = 0

        let vm = GridEditorViewModel(
            displays: displays,
            targetDisplay: displays[1],
            allLayouts: [starter, custom],
            initialLayout: starter,
            onSelectDisplay: { _ in },
            onSaveAndApply: { layout, _ in savedAndApplied.append(layout) },
            onCreateLayout: { _, _ in },
            onDeleteLayout: { _ in true },
            onCancel: { cancelCount += 1 }
        )

        #expect(!vm.canUndo)
        #expect(!vm.canRedo)

        // Clean cancel closes immediately
        vm.requestCancel()
        #expect(cancelCount == 1)
        #expect(vm.pendingUnsavedAction == nil)

        // Discrete edits push undo history
        vm.addTrack(.column)
        #expect(vm.draftLayout.columnCount == 5)
        #expect(vm.canUndo)
        #expect(!vm.canRedo)

        // Continuous drag coalesces into a single undo step
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        vm.dragDivider(axis: .column, index: 0, to: 180, in: screen)
        vm.dragDivider(axis: .column, index: 0, to: 250, in: screen)
        vm.endDividerDrag()
        #expect(vm.undoStack.count == 2)

        // Undo reverts the entire drag in one step, then reverts addTrack
        vm.undo()
        #expect(vm.draftLayout.columnCount == 5)
        #expect(abs(vm.draftLayout.columnDividers[0] - 0.2) < 1e-6)
        #expect(vm.canRedo)

        vm.undo()
        #expect(vm.draftLayout.columnCount == 4)
        #expect(!vm.canUndo)
        #expect(!vm.hasUnsavedChanges)

        // Redo restores both steps
        vm.redo()
        #expect(vm.draftLayout.columnCount == 5)
        vm.redo()
        #expect(abs(vm.draftLayout.columnDividers[0] - 0.25) < 0.02)
        #expect(!vm.canRedo)

        // New edit clears redo stack
        vm.undo()
        #expect(vm.canRedo)
        vm.addTrack(.row)
        #expect(!vm.canRedo)
        #expect(vm.draftLayout.rowCount == 3)

        // Dirty cancel defers to .cancelEditor and supports Save & Close
        vm.requestCancel()
        #expect(vm.pendingUnsavedAction == .cancelEditor)
        #expect(cancelCount == 1)
        vm.confirmPendingAction(saveFirst: false)
        #expect(cancelCount == 2)

        // Saving unmodified Default applies it directly without forking
        vm.selectPreset(id: starter.id)
        vm.saveAndClose()
        #expect(savedAndApplied.last?.id == starter.id)
        #expect(savedAndApplied.last?.isDefault == true)

        // Editing a Custom layout updates it in place (same ID, stays Custom)
        vm.selectPreset(id: custom.id)
        vm.addTrack(.column)
        vm.saveAndClose()
        #expect(savedAndApplied.last?.id == custom.id)
        #expect(savedAndApplied.last?.isDefault == false)
        #expect(savedAndApplied.last?.columnCount == 3)

        // Editing a Default layout with a custom name forks it into Custom with that name
        vm.selectPreset(id: starter.id)
        vm.draftLayout.name = "Ultrawide Coding"
        vm.saveAndClose()
        #expect(savedAndApplied.last?.id != starter.id)
        #expect(savedAndApplied.last?.isDefault == false)
        #expect(savedAndApplied.last?.name == "Ultrawide Coding")
    }

    @Test("AppModel manages custom Space names, logical workspaces, shortcut deduplication, and activation")
    func appModelHybridWorkspacesAndSpaceNames() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let displayID = DisplayManager().primaryDisplay?.id ?? "primary"
        let spaceManager = SpaceManager(observeSystemNotifications: false) {
            let s1 = SpaceInfo(
                id: "SPACE-1",
                cgSpaceID: 1,
                displayID: displayID,
                desktopIndex: 1,
                isUserDesktop: true,
                isCurrent: true
            )
            return SpaceSnapshot(
                spacesByDisplayID: [displayID: [s1]],
                activeSpaceByDisplayID: [displayID: s1],
                sharedSpaces: [],
                sharedActiveSpace: nil
            )
        }

        let model = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        #expect(model.activeWorkspaceDisplayName == "Desktop 1")

        // Custom Space name overrides "Desktop 1"
        model.setCustomSpaceName("Engineering", forSpaceID: "SPACE-1")
        #expect(model.activeWorkspaceDisplayName == "Engineering")

        // Creating & activating a Logical Workspace switches layout, sets active label, and deduplicates shortcuts
        let layouts = model.layouts
        #expect(layouts.count >= 2)
        let targetLayout = layouts[1]
        let optionW = ShortcutBinding(keyCode: 13, modifiers: ShortcutModifiers(option: true))

        let work = model.createLogicalWorkspace(
            name: "Work",
            symbolName: "briefcase.fill",
            layoutID: targetLayout.id,
            shortcut: optionW
        )
        let comms = model.createLogicalWorkspace(
            name: "Comms",
            symbolName: "bubble.left.and.bubble.right.fill",
            shortcut: optionW // collides with Work -> steals from Work
        )
        #expect(model.logicalWorkspaces.first(where: { $0.id == work.id })?.shortcut == nil)
        #expect(model.logicalWorkspaces.first(where: { $0.id == comms.id })?.shortcut == optionW)

        model.activateLogicalWorkspace(id: work.id, showFeedback: false)
        #expect(model.activeLogicalWorkspace?.id == work.id)
        #expect(model.activeWorkspaceDisplayName == "Work")
        #expect(model.activeLayout.id == targetLayout.id)

        // Clearing active logical workspace falls back to custom Space name
        model.clearActiveLogicalWorkspace()
        #expect(model.activeLogicalWorkspace == nil)
        #expect(model.activeWorkspaceDisplayName == "Engineering")

        // Desktop shortcut assignment deduplicates against App Workspaces and persists
        model.setShortcut(optionW, forSpaceID: "SPACE-1")
        #expect(model.shortcutBinding(forSpaceID: "SPACE-1") == optionW)
        #expect(model.logicalWorkspaces.first(where: { $0.id == comms.id })?.shortcut == nil)

        // Persistence round-trip
        model.showWorkspaceNameInMenuBar = true
        let reloaded = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        #expect(reloaded.showWorkspaceNameInMenuBar == true)
        #expect(reloaded.customSpaceName(forSpaceID: "SPACE-1") == "Engineering")
        #expect(reloaded.shortcutBinding(forSpaceID: "SPACE-1") == optionW)
        #expect(reloaded.logicalWorkspaces.count == 2)

        // Global desktop numbering spans displays sequentially in SpaceManager.parseManagedDisplaySpaces
        let multiRaw: [[String: Any]] = [
            [
                "Display Identifier": "DISP-A",
                "Current Space": ["uuid": "A-1", "id64": 1, "type": 0],
                "Spaces": [
                    ["uuid": "A-1", "id64": 1, "type": 0],
                    ["uuid": "A-2", "id64": 2, "type": 0]
                ]
            ],
            [
                "Display Identifier": "DISP-B",
                "Current Space": ["uuid": "B-1", "id64": 3, "type": 0],
                "Spaces": [
                    ["uuid": "B-1", "id64": 3, "type": 0],
                    ["uuid": "B-FS", "id64": 4, "type": 4],
                    ["uuid": "B-2", "id64": 5, "type": 0]
                ]
            ]
        ]
        let parsed = SpaceManager.parseManagedDisplaySpaces(multiRaw)
        #expect(parsed.spaces(forDisplayID: "DISP-A").map(\.globalDesktopIndex) == [1, 2])
        #expect(parsed.spaces(forDisplayID: "DISP-B").map(\.globalDesktopIndex) == [3, nil, 4])
        #expect(parsed.spaces(forDisplayID: "DISP-B").map(\.desktopIndex) == [1, nil, 2])

        // SettingsTab.workspaces round-trip
        #expect(SettingsTab.allCases.contains(.workspaces))
        #expect(SettingsTab(toolbarIdentifier: SettingsTab.workspaces.toolbarIdentifier) == .workspaces)
    }

    @Test("AppModel supports Issue #6 move-to-Desktop/Workspace shortcuts, cross-category deduplication, and sending apps")
    func appModelMoveToDesktopAndWorkspaceShortcuts() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let displayID = DisplayManager().primaryDisplay?.id ?? "primary"
        let spaceManager = SpaceManager(observeSystemNotifications: false) {
            let s1 = SpaceInfo(id: "SPACE-1", cgSpaceID: 1, displayID: displayID, desktopIndex: 1, isUserDesktop: true, isCurrent: true)
            let s2 = SpaceInfo(id: "SPACE-2", cgSpaceID: 2, displayID: displayID, desktopIndex: 2, isUserDesktop: true, isCurrent: false)
            let s3 = SpaceInfo(id: "SPACE-3", cgSpaceID: 3, displayID: displayID, desktopIndex: 3, isUserDesktop: true, isCurrent: false)
            return SpaceSnapshot(
                spacesByDisplayID: [displayID: [s1, s2, s3]],
                activeSpaceByDisplayID: [displayID: s1],
                sharedSpaces: [],
                sharedActiveSpace: nil
            )
        }

        let model = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        let shiftOpt2 = ShortcutBinding(keyCode: 19, modifiers: ShortcutModifiers(option: true, shift: true))
        let shiftOptW = ShortcutBinding(keyCode: 13, modifiers: ShortcutModifiers(option: true, shift: true))

        // Assign move shortcut to Desktop 2
        model.setMoveShortcut(shiftOpt2, forSpaceID: "SPACE-2")
        #expect(model.moveShortcutBinding(forSpaceID: "SPACE-2") == shiftOpt2)

        // Assigning the same shortcut to a Workspace's moveWindowShortcut steals it from Desktop 2
        let work = model.createLogicalWorkspace(name: "Work", moveWindowShortcut: shiftOpt2)
        #expect(model.moveShortcutBinding(forSpaceID: "SPACE-2") == nil)
        #expect(model.logicalWorkspaces.first(where: { $0.id == work.id })?.moveWindowShortcut == shiftOpt2)

        // Reassigning Desktop 2 move shortcut steals it back from Work's moveWindowShortcut
        model.setMoveShortcut(shiftOpt2, forSpaceID: "SPACE-2")
        #expect(model.moveShortcutBinding(forSpaceID: "SPACE-2") == shiftOpt2)
        #expect(model.logicalWorkspaces.first(where: { $0.id == work.id })?.moveWindowShortcut == nil)

        // Setting moveWindowShortcut on Work to shiftOptW, then setting switch shortcut on Work to same binding clears moveWindowShortcut
        model.setMoveWindowShortcut(shiftOptW, forWorkspaceID: work.id)
        #expect(model.logicalWorkspaces.first(where: { $0.id == work.id })?.moveWindowShortcut == shiftOptW)
        model.setShortcut(shiftOptW, forWorkspaceID: work.id)
        #expect(model.logicalWorkspaces.first(where: { $0.id == work.id })?.shortcut == shiftOptW)
        #expect(model.logicalWorkspaces.first(where: { $0.id == work.id })?.moveWindowShortcut == nil)

        // Sending an app to another App Workspace pins it there and removes it from the currently active workspace
        let comms = model.createLogicalWorkspace(
            name: "Comms",
            assignedBundleIdentifiers: ["com.example.Chat"]
        )
        model.activateLogicalWorkspace(id: comms.id, showFeedback: false)
        let sent = model.sendFrontWindowAppToLogicalWorkspace(
            id: work.id,
            bundleIDOverride: "com.example.Chat",
            appNameOverride: "Chat",
            showFeedback: false
        )
        #expect(sent)
        #expect(model.logicalWorkspaces.first(where: { $0.id == work.id })?.assignedBundleIdentifiers.contains("com.example.Chat") == true)
        #expect(model.logicalWorkspaces.first(where: { $0.id == comms.id })?.assignedBundleIdentifiers.contains("com.example.Chat") == false)

        // Adjacent user Desktop lookup respects boundaries
        #expect(spaceManager.adjacentUserSpace(fromSpaceID: "SPACE-1", onDisplayID: displayID, step: -1) == nil)
        #expect(spaceManager.adjacentUserSpace(fromSpaceID: "SPACE-1", onDisplayID: displayID, step: 1)?.id == "SPACE-2")
        #expect(spaceManager.adjacentUserSpace(fromSpaceID: "SPACE-2", onDisplayID: displayID, step: 1)?.id == "SPACE-3")
        #expect(spaceManager.adjacentUserSpace(fromSpaceID: "SPACE-3", onDisplayID: displayID, step: 1) == nil)

        // Titlebar grab point stays clear of window traffic lights and inside window frame
        let grab = SpaceManager.titlebarGrabPoint(for: CGRect(x: 200, y: 100, width: 900, height: 600))
        #expect(grab.x >= 290 && grab.x <= 1080)
        #expect(grab.y >= 104 && grab.y <= 120)

        // Persist & reload preserves spaceMoveShortcuts, workspace moveWindowShortcut, and Desktop-move settings
        model.setMoveWindowShortcut(shiftOptW, forWorkspaceID: comms.id)
        model.followWindowToDesktop = false
        model.realignWindowOnDesktopMove = false

        let reloaded = AppModel(store: store, spaceManager: spaceManager, enableOnboardingPrompt: false)
        #expect(reloaded.moveShortcutBinding(forSpaceID: "SPACE-2") == shiftOpt2)
        #expect(reloaded.logicalWorkspaces.first(where: { $0.id == comms.id })?.moveWindowShortcut == shiftOptW)
        #expect(reloaded.followWindowToDesktop == false)
        #expect(reloaded.realignWindowOnDesktopMove == false)

        // SettingsNavigationState tracks all 5 recording states cleanly
        let nav = SettingsNavigationState()
        #expect(!nav.isRecordingAnyShortcut)
        nav.recordingSpaceMoveID = "SPACE-2"
        #expect(nav.isRecordingAnyShortcut)
        nav.clearRecording()
        #expect(!nav.isRecordingAnyShortcut)
        nav.recordingWorkspaceMoveID = work.id
        #expect(nav.isRecordingAnyShortcut)
        nav.clearRecording()
        #expect(!nav.isRecordingAnyShortcut)
    }

    @Test("AppModel forks Default presets on quick edits, supports Pause mode, and cycles previous layout")
    func appModelPauseCyclePreviousAndDefaultFork() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel(store: store, enableOnboardingPrompt: false)
        let originalDefault = model.activeLayout
        #expect(originalDefault.isDefault)
        let originalDefaultCount = model.defaultLayouts.count

        // Quick track edit on a Default preset forks into a new Custom preset without mutating the factory Default
        model.addTrack(axis: .column)
        #expect(!model.activeLayout.isDefault)
        #expect(model.activeLayout.id != originalDefault.id)
        #expect(model.activeLayout.columnCount == originalDefault.columnCount + 1)
        #expect(model.defaultLayouts.count == originalDefaultCount)
        #expect(model.defaultLayouts.first(where: { $0.id == originalDefault.id })?.columnCount == originalDefault.columnCount)

        // Cycle Next and Cycle Previous are exact inverses
        let beforeCycle = model.activeLayout.id
        model.cycleNextLayout(showFeedback: false)
        #expect(model.activeLayout.id != beforeCycle)
        model.cyclePreviousLayout(showFeedback: false)
        #expect(model.activeLayout.id == beforeCycle)

        // Pause toggle persists and updates state cleanly
        #expect(!model.isPaused)
        model.togglePause(showFeedback: false)
        #expect(model.isPaused)
        let reloaded = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(reloaded.isPaused)

        // Quick Snap key resolution handles shifted number keys (`⇧2` -> "@") and Numpad keys
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 19, fallbackCharacters: "@") == 2)
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 29, fallbackCharacters: ")") == 10)
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 83, fallbackCharacters: nil) == 1)
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 87, fallbackCharacters: nil) == 5)
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 82, fallbackCharacters: nil) == 10)
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 0, fallbackCharacters: nil) == 11)
    }

    @Test("AppModel manages Per-App Auto-Snap Rules, SettingsTab.appRules, and Swap/Auto-Tile shortcuts")
    func appModelWindowRulesAndNewActions() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(model.windowRules.isEmpty)

        // Create, update, persist, and delete a WindowRule
        let created = try #require(model.createWindowRule(
            bundleIdentifier: "com.apple.Terminal",
            windowTitleContains: "Build",
            tileIndex: 3,
            layoutID: model.layouts[0].id
        ))
        #expect(model.windowRules.count == 1)
        #expect(created.tileIndex == 3)

        var updated = created
        updated.tileIndex = 4
        updated.isEnabled = false
        model.updateWindowRule(updated)

        let reloaded = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(reloaded.windowRules.count == 1)
        #expect(reloaded.windowRules[0].tileIndex == 4)
        #expect(reloaded.windowRules[0].isEnabled == false)

        reloaded.deleteWindowRule(id: created.id)
        #expect(reloaded.windowRules.isEmpty)

        // SettingsTab.appRules round-trip and Swap/Auto-Tile shortcut categories
        #expect(SettingsTab.allCases.contains(.appRules))
        #expect(SettingsTab(toolbarIdentifier: SettingsTab.appRules.toolbarIdentifier) == .appRules)
        #expect(ShortcutAction.swapLeft.category == .move)
        #expect(ShortcutAction.swapRight.category == .move)
        #expect(ShortcutAction.swapUp.category == .move)
        #expect(ShortcutAction.swapDown.category == .move)
        #expect(ShortcutAction.tileAllWindows.category == .quickSnap)
    }

    @Test("Localized GridCore labels, String Catalog plurals, and pt-BR bundle resources resolve cleanly")
    func localizationCoverageAndBundleResolution() throws {
        // Every GridCore enum display label resolves via App localization helpers
        for action in ShortcutAction.allCases {
            #expect(!action.localizedTitle.isEmpty)
        }
        for category in ShortcutCategory.allCases {
            #expect(!category.localizedTitle.isEmpty)
        }
        for trigger in DragTriggerModifier.allCases {
            #expect(!trigger.localizedDisplayName.isEmpty)
        }
        for sweep in SweepModifier.allCases {
            #expect(!sweep.localizedDisplayName.isEmpty)
        }
        for symbol in LogicalWorkspace.recommendedSymbols {
            #expect(!LogicalWorkspace.localizedSymbolDisplayName(for: symbol).isEmpty)
        }

        // Dynamic mosaic pluralized summaryLabel resolves singular and plural cleanly
        let singleTile = GridLayout.mosaic(name: "Single", root: .leaf(id: UUID()))
        let multiTile = GridLayout.mosaic(name: "Multi", root: .focusAndStack())
        #expect(singleTile.localizedSummaryLabel == "1 tile")
        #expect(multiTile.localizedSummaryLabel == "3 tiles")

        // Compiled pt-BR localization bundle ships inside TesserGrid.app and translates UI/alert/GridCore keys
        let ptBundlePath = try #require(Bundle.main.path(forResource: "pt-BR", ofType: "lproj"))
        let ptBundle = try #require(Bundle(path: ptBundlePath))
        #expect(ptBundle.localizedString(forKey: "Unsaved Grid Editor Changes", value: nil, table: nil) == "Alterações Não Salvas no Editor da Grade")
        #expect(ptBundle.localizedString(forKey: "Could Not Install Update", value: nil, table: nil) == "Não Foi Possível Instalar a Atualização")
        #expect(ptBundle.localizedString(forKey: "Move Window Left", value: nil, table: nil) == "Mover Janela à Esquerda")
        #expect(ptBundle.localizedString(forKey: "None (Always on Drag)", value: nil, table: nil) == "Nenhuma (Sempre ao Arrastar)")

        // Pluralized stringsdict resolves both singular and plural in pt-BR
        let ptTiledFmt = ptBundle.localizedString(forKey: "Tiled %lld Windows", value: nil, table: nil)
        #expect(String(format: ptTiledFmt, locale: Locale(identifier: "pt_BR"), 1) == "1 Janela Organizada")
        #expect(String(format: ptTiledFmt, locale: Locale(identifier: "pt_BR"), 4) == "4 Janelas Organizadas")
    }

    @Test("Performance optimizations: KeyboardLayoutTranslator cache, DragMonitor idle fast-path, and debounced persistence")
    func performanceOptimizationsInvariants() throws {
        // 1. KeyboardLayoutTranslator cache returns identical labels before/after invalidation
        KeyboardLayoutTranslator.invalidateCache()
        let firstA = KeyboardLayoutTranslator.keyLabel(for: 0)
        let cachedA = KeyboardLayoutTranslator.keyLabel(for: 0)
        #expect(!firstA.isEmpty)
        #expect(firstA == cachedA)
        KeyboardLayoutTranslator.invalidateCache()
        #expect(KeyboardLayoutTranslator.keyLabel(for: 0) == firstA)

        // 2. DragMonitor short-circuits idle non-mouseDown events without calling configurationProvider
        var providerCallCount = 0
        let monitor = DragMonitor(
            displayManager: DisplayManager(),
            windowManager: WindowManager(),
            overlayController: OverlayWindowController()
        ) {
            providerCallCount += 1
            return DragMonitorConfiguration(
                isEnabled: true,
                settings: AppSettings(),
                layoutForDisplay: { _ in .defaultTwoByFour() },
                activeSpaceIDForDisplay: { _ in nil },
                activeSpaceNameForDisplay: { _ in nil },
                onLiveLayoutUpdated: { _, _, _, _ in }
            )
        }
        monitor.handleEvent(type: .flagsChanged, location: .zero, flags: .maskCommand)
        monitor.handleEvent(type: .leftMouseDragged, location: CGPoint(x: 100, y: 100), flags: .maskCommand)
        monitor.handleEvent(type: .keyDown, location: .zero, flags: [], keyCode: 53)
        monitor.handleEvent(type: .rightMouseDown, location: .zero, flags: [])
        #expect(providerCallCount == 0)

        // 3. Deferred slider persistence + explicit flush + cached excludedBundleIDs
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel(store: store, enableOnboardingPrompt: false)
        model.setOverlayOpacity(0.75, deferPersist: true)
        model.setDragActivationDelayMs(125, deferPersist: true)
        model.setDividerSpanThreshold(32, deferPersist: true)
        model.flushPendingPersist()

        let reloaded = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(abs(reloaded.overlayOpacity - 0.75) < 0.001)
        #expect(reloaded.dragActivationDelayMs == 125)
        #expect(abs(reloaded.dividerSpanThreshold - 32) < 0.001)

        model.addExcludedBundleID("com.example.TestApp")
        #expect(model.excludedBundleIDs.contains("com.example.TestApp"))
        model.removeExcludedBundleID("com.example.TestApp")
        #expect(!model.excludedBundleIDs.contains("com.example.TestApp"))
    }

    @Test("Pre-release review regression guards: URL traversal, keyCode bounds, AZERTY Quick Snap, cross-display moves, and Pause")
    func preReleaseRegressionGuards() throws {
        // 1. UpdateChecker rejects dot-segment path traversal & untrusted release page hosts
        let traversalURL = try #require(URL(string: "https://github.com/TesserGrid/tessergrid-macos/releases/download/../../../../OtherOrg/repo/releases/download/v1.0/app.zip"))
        #expect(!UpdateChecker.isAllowedDownloadURL(traversalURL))
        let validDownloadURL = try #require(URL(string: "https://github.com/TesserGrid/tessergrid-macos/releases/download/v0.2.2/TesserGrid-0.2.2-macos-universal.zip"))
        #expect(UpdateChecker.isAllowedDownloadURL(validDownloadURL))
        let untrustedReleaseURL = try #require(URL(string: "https://evil.example.com/TesserGrid/tessergrid-macos/releases/tag/v0.2.2"))
        #expect(!UpdateChecker.isAllowedReleasePageURL(untrustedReleaseURL))
        let validReleaseURL = try #require(URL(string: "https://github.com/TesserGrid/tessergrid-macos/releases/tag/v0.2.2"))
        #expect(UpdateChecker.isAllowedReleasePageURL(validReleaseURL))

        // 2. Out-of-range UInt32 keyCode never traps in KeyboardLayoutTranslator
        #expect(KeyboardLayoutTranslator.keyLabel(for: 70_000) == "Key 70000")

        // 3. AZERTY Quick Snap resolution falls back cleanly to physical digit keys and actual characters
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 19, fallbackCharacters: "é", fallbackActualCharacters: "é") == 2)
        #expect(OverlayWindowController.resolveQuickSnapTileIndex(keyCode: 29, fallbackCharacters: "à", fallbackActualCharacters: "0") == 10)

        // 4. Cross-display proportional frame projection maps coordinates into target display bounds
        let srcBounds = CGRect(x: 0, y: 25, width: 2000, height: 1000)
        let dstBounds = CGRect(x: 2000, y: 25, width: 1000, height: 500)
        let windowOnSrc = CGRect(x: 1000, y: 25, width: 1000, height: 500)
        let projected = AppModel.projectFrame(windowOnSrc, from: srcBounds, to: dstBounds)
        #expect(projected == CGRect(x: 2500, y: 25, width: 500, height: 250))

        // 5. Multi-monitor moveWindow to another display's active Space moves directly instead of reporting alreadyOnTargetSpace
        let spaceManager = SpaceManager(observeSystemNotifications: false) {
            let s1 = SpaceInfo(id: "SPACE-D1", cgSpaceID: 10, displayID: "DISP-1", desktopIndex: 1, globalDesktopIndex: 1, isUserDesktop: true, isCurrent: true)
            let s2 = SpaceInfo(id: "SPACE-D2", cgSpaceID: 20, displayID: "DISP-2", desktopIndex: 1, globalDesktopIndex: 2, isUserDesktop: true, isCurrent: true)
            return SpaceSnapshot(
                spacesByDisplayID: ["DISP-1": [s1], "DISP-2": [s2]],
                activeSpaceByDisplayID: ["DISP-1": s1, "DISP-2": s2],
                sharedSpaces: [],
                sharedActiveSpace: nil
            )
        }
        var capturedOutcome: MoveWindowToSpaceOutcome?
        spaceManager.moveWindow(
            windowID: nil,
            windowFrame: CGRect(x: 100, y: 100, width: 800, height: 600),
            toSpaceID: "SPACE-D2",
            activeDisplayID: "DISP-1",
            displayCount: 2,
            followWindow: true,
            onSyntheticDragStateChanged: { _ in },
            onCompleted: { outcome in capturedOutcome = outcome }
        )
        #expect(capturedOutcome == .movedDirectly(followed: true))

        // 6. Pause mode gates workspace activation and send-app-to-workspace
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(store: store, enableOnboardingPrompt: false)
        let ws = model.createLogicalWorkspace(name: "Focus", layoutID: model.layouts[0].id)
        model.isPaused = true
        model.activateLogicalWorkspace(id: ws.id, showFeedback: false)
        #expect(model.activeLogicalWorkspace == nil)
        let sentWhilePaused = model.sendFrontWindowAppToLogicalWorkspace(
            id: ws.id,
            bundleIDOverride: "com.apple.Terminal",
            appNameOverride: "Terminal",
            showFeedback: false
        )
        #expect(!sentWhilePaused)
    }
}
