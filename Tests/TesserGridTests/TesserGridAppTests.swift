import AppKit
import CoreGraphics
import Foundation
import GridCore
import Testing
@testable import TesserGrid

@MainActor
@Suite("TesserGrid App Layer")
struct TesserGridAppTests {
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
        let existingMoveLeft = try #require(model.shortcutBinding(for: .moveLeft))
        model.setShortcut(existingMoveLeft, for: .cycleNextLayout)
        #expect(model.shortcutBinding(for: .cycleNextLayout) == existingMoveLeft)
        #expect(model.shortcutBinding(for: .moveLeft) == nil)

        // Reloading from disk preserves persisted toggle, grid lock, and excluded apps
        let reloaded = AppModel(store: store, enableOnboardingPrompt: false)
        #expect(reloaded.isDragToSnapEnabled == false)
        #expect(reloaded.lockGridLayout == true)
        #expect(reloaded.excludedBundleIdentifierList == ["com.example.App"])
        #expect(reloaded.shortcutBinding(for: .cycleNextLayout) == existingMoveLeft)

        reloaded.removeExcludedBundleID("com.example.App")
        #expect(reloaded.excludedBundleIdentifierList.isEmpty)

        reloaded.resetShortcutsToDefaults()
        #expect(reloaded.shortcutBinding(for: .moveLeft) == ShortcutBinding.defaults[.moveLeft])
    }

    @Test("AppModel exports and imports layouts as JSON cleanly")
    func appModelExportAndImport() throws {
        let (storeA, dirA) = makeTempStore()
        let (storeB, dirB) = makeTempStore()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let modelA = AppModel(store: storeA, enableOnboardingPrompt: false)
        modelA.setWindowGap(16)
        modelA.setOuterMargin(20)

        let exportURL = dirA.appendingPathComponent("exported-layouts.json")
        try modelA.exportLayouts(to: exportURL)

        let modelB = AppModel(store: storeB, enableOnboardingPrompt: false)
        let importedCount = try modelB.importLayouts(from: exportURL)
        #expect(importedCount == modelA.layouts.count)
        #expect(modelB.layouts.contains(where: { $0.cellGap == 16 && $0.outerMargin == 20 }))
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
        var activeSpaceUUID = "SPACE-DESK-1"

        let spaceManager = SpaceManager(observeSystemNotifications: false) {
            let s1 = SpaceInfo(
                id: "SPACE-DESK-1",
                cgSpaceID: 1,
                displayID: displayID,
                desktopIndex: 1,
                isUserDesktop: true,
                isCurrent: activeSpaceUUID == "SPACE-DESK-1"
            )
            let s2 = SpaceInfo(
                id: "SPACE-DESK-2",
                cgSpaceID: 2,
                displayID: displayID,
                desktopIndex: 2,
                isUserDesktop: true,
                isCurrent: activeSpaceUUID == "SPACE-DESK-2"
            )
            let active = activeSpaceUUID == "SPACE-DESK-1" ? s1 : s2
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
        activeSpaceUUID = "SPACE-DESK-2"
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
    }
}
