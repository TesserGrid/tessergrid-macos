import Foundation
import Testing
@testable import GridCore

@Suite("ShortcutBinding & Settings Migration")
struct ShortcutTests {
    @Test("Directional focus skips empty space, tolerates minor edge overlap, preserves frontmost ties and leaves shortcuts unbound")
    func directionalFocus() {
        let origin = CGRect(x: 0, y: 0, width: 100, height: 100)
        let frames = [origin.offsetBy(dx: -110, dy: 0), origin.offsetBy(dx: 110, dy: 0),
                      origin.offsetBy(dx: 0, dy: -110), origin.offsetBy(dx: 0, dy: 110)]
        for (index, direction) in [GridDirection.left, .right, .up, .down].enumerated() {
            #expect(FrameCalculator.neighborIndex(from: origin, direction: direction, frames: frames + frames) == index)
            #expect(FrameCalculator.neighborIndex(from: origin, direction: direction, frames: [origin]) == nil)
        }
        // Substantially overlapping background window is deprioritized behind a separate adjacent window
        let overlapping = CGRect(x: 10, y: 0, width: 200, height: 100)
        #expect(FrameCalculator.neighborIndex(from: origin, direction: .right, frames: [overlapping, frames[1]]) == 1)
        // Touching edge (cellGap == 0) and minor 2pt rounding overlap still beat a distant window
        let touching = CGRect(x: 100, y: 0, width: 100, height: 100)
        let minorOverlap = CGRect(x: 98, y: 0, width: 100, height: 100)
        let distant = origin.offsetBy(dx: 220, dy: 0)
        #expect(FrameCalculator.neighborIndex(from: origin, direction: .right, frames: [distant, touching]) == 1)
        #expect(FrameCalculator.neighborIndex(from: origin, direction: .right, frames: [distant, minorOverlap]) == 1)
        // Gaps are bridged cleanly when only a distant window exists
        #expect(FrameCalculator.neighborIndex(from: origin, direction: .right, frames: [frames[0], distant]) == 1)
        // Focus category follows Move Window so Settings → Shortcuts leads with default shortcuts
        #expect(ShortcutCategory.allCases.first == .move)
        #expect(ShortcutCategory.allCases.dropFirst().first == .focus)
        for action in [ShortcutAction.focusLeft, .focusRight, .focusUp, .focusDown] {
            #expect(action.category == .focus)
            #expect(ShortcutBinding.defaults[action] == nil)
        }
        #expect(ShortcutAction.tileDwindle.category == .quickSnap)
        #expect(ShortcutBinding.defaults[.tileDwindle] == nil)
    }

    @Test("Default shortcuts cover core actions with readable macOS display strings")
    func defaultShortcutsAndFormatting() {
        let requiredDefaults: [ShortcutAction] = [
            .moveLeft, .moveRight, .moveUp, .moveDown,
            .moveToNextDisplay, .moveToPreviousDisplay,
            .expandLeft, .expandRight, .expandUp, .expandDown,
            .shrinkLeft, .shrinkRight, .shrinkUp, .shrinkDown,
            .centerWindow, .quickSnapOverlay, .snapFullGrid, .undoLastSnap,
            .toggleGridEditor, .cycleNextLayout, .cyclePreviousLayout,
            .toggleLockGridLayout
        ]
        for action in requiredDefaults {
            #expect(ShortcutBinding.defaults[action] != nil, "Missing default binding for \(action)")
        }
        #expect(ShortcutBinding.defaults[.moveLeft]?.displayString == "⌃⌥←")
        #expect(ShortcutBinding.defaults[.moveToNextDisplay]?.displayString == "⌃⌥⌘→")
        #expect(ShortcutBinding.defaults[.moveToPreviousDisplay]?.displayString == "⌃⌥⌘←")
        #expect(ShortcutBinding.defaults[.expandRight]?.displayString == "⌃⌥⇧→")
        #expect(ShortcutBinding.defaults[.centerWindow]?.displayString == "⌃⌥C")
        #expect(ShortcutBinding.defaults[.quickSnapOverlay]?.displayString == "⌃⌥Space")
        #expect(ShortcutBinding.defaults[.snapFullGrid]?.displayString == "⌃⌥↩")
        #expect(ShortcutBinding.defaults[.undoLastSnap]?.displayString == "⌃⌥Z")
        #expect(ShortcutBinding.defaults[.toggleGridEditor]?.displayString == "⌃⌥G")
        #expect(ShortcutBinding.defaults[.cyclePreviousLayout]?.displayString == "⌃⌥[")
        #expect(ShortcutBinding.defaults[.toggleLockGridLayout]?.displayString == "⌃⌥L")
    }

    @Test("Legacy AppSettings JSON decodes cleanly with default shortcuts and linked resizing")
    func legacySettingsMigration() throws {
        let legacyJSON = """
        {
            "dragTrigger": "option",
            "dividerSpanThreshold": 20,
            "enableDividerAutoSpan": false,
            "launchAtLogin": true,
            "excludedBundleIdentifiers": ["com.example.game"]
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.enableDragToSnap == true)
        #expect(decoded.dragTrigger == .option)
        #expect(decoded.sweepModifier == .automatic)
        #expect(decoded.dividerSpanThreshold == 20)
        #expect(!decoded.enableDividerAutoSpan)
        #expect(decoded.enableLinkedWindowResizing == true)
        #expect(decoded.lockGridLayout == false)
        #expect(decoded.shortcuts == ShortcutBinding.defaults)
        #expect(decoded.excludedBundleIdentifiers == ["com.example.game"])
    }

    @Test("Shortcut actions partition cleanly into categories with unique non-colliding defaults")
    func shortcutCatalogCompletenessAndFormatting() {
        // Every category's actions partition ShortcutAction.allCases exactly once
        let partitioned = ShortcutCategory.allCases.flatMap(\.actions)
        #expect(partitioned.count == ShortcutAction.allCases.count)
        #expect(Set(partitioned) == Set(ShortcutAction.allCases))
        for action in ShortcutAction.allCases {
            #expect(!action.title.isEmpty)
            #expect(action.id == action.rawValue)
        }

        // No two default actions share the same ShortcutBinding
        let defaultBindings = Array(ShortcutBinding.defaults.values)
        #expect(Set(defaultBindings).count == defaultBindings.count)

        // ShortcutModifiers empty check & symbol ordering (⌃⌥⇧⌘)
        let empty = ShortcutModifiers()
        #expect(empty.isEmpty)
        #expect(empty.displaySymbols == "")
        let allMods = ShortcutModifiers(control: true, option: true, shift: true, command: true)
        #expect(!allMods.isEmpty)
        #expect(allMods.displaySymbols == "⌃⌥⇧⌘")

        // Key labels cover special keys, function keys, numpad, navigation keys, and fallback cleanly
        #expect(ShortcutBinding.keyLabel(for: 48) == "⇥")
        #expect(ShortcutBinding.keyLabel(for: 49) == "Space")
        #expect(ShortcutBinding.keyLabel(for: 51) == "⌫")
        #expect(ShortcutBinding.keyLabel(for: 53) == "⎋")
        #expect(ShortcutBinding.keyLabel(for: 117) == "⌦")
        #expect(ShortcutBinding.keyLabel(for: 122) == "F1")
        #expect(ShortcutBinding.keyLabel(for: 111) == "F12")
        #expect(ShortcutBinding.keyLabel(for: 90) == "F20")
        #expect(ShortcutBinding.keyLabel(for: 82) == "Num 0")
        #expect(ShortcutBinding.keyLabel(for: 92) == "Num 9")
        #expect(ShortcutBinding.keyLabel(for: 76) == "⌤")
        #expect(ShortcutBinding.keyLabel(for: 115) == "↖")
        #expect(ShortcutBinding.keyLabel(for: 119) == "↘")
        #expect(ShortcutBinding.keyLabel(for: 116) == "⇞")
        #expect(ShortcutBinding.keyLabel(for: 121) == "⇟")
        #expect(ShortcutBinding.keyLabel(for: 999) == "Key 999")

        // Custom label provider overrides character formatting cleanly
        let sample = ShortcutBinding(keyCode: 0, modifiers: ShortcutModifiers(option: true))
        #expect(sample.displayString(usingKeyLabel: { _ in "Q" }) == "⌥Q")
    }

    @Test("AppSettings sanitizes invalid thresholds, decodes empty JSON, and round-trips all fields")
    func appSettingsValidationAndRoundTrip() throws {
        // Every DragTriggerModifier and SweepModifier has a non-empty displayName
        for trigger in DragTriggerModifier.allCases {
            #expect(!trigger.displayName.isEmpty)
        }
        for sweep in SweepModifier.allCases {
            #expect(!sweep.displayName.isEmpty)
        }

        // Negative, NaN, and Infinity thresholds / opacities / delays are sanitized
        #expect(AppSettings(dividerSpanThreshold: -15).dividerSpanThreshold == 0)
        #expect(AppSettings(dividerSpanThreshold: .nan).dividerSpanThreshold == 24)
        #expect(AppSettings(dividerSpanThreshold: .infinity).dividerSpanThreshold == 24)
        #expect(AppSettings(overlayOpacity: 0.1).overlayOpacity == 0.4)
        #expect(AppSettings(overlayOpacity: 5.0).overlayOpacity == 1.0)
        #expect(AppSettings(overlayOpacity: .nan).overlayOpacity == 1.0)
        #expect(AppSettings(dragActivationDelayMs: -50).dragActivationDelayMs == 0)
        #expect(AppSettings(dragActivationDelayMs: 9999).dragActivationDelayMs == 500)

        // Empty JSON decodes to factory defaults
        let fromEmpty = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(fromEmpty == AppSettings())
        #expect(!fromEmpty.automaticTiling)

        // Negative threshold in JSON decodes clamped to 0
        let negativeJSON = Data(#"{"dividerSpanThreshold": -42}"#.utf8)
        let decodedNeg = try JSONDecoder().decode(AppSettings.self, from: negativeJSON)
        #expect(decodedNeg.dividerSpanThreshold == 0)

        // Full custom settings round-trip
        let custom = AppSettings(
            isPaused: true,
            enableDragToSnap: false,
            dragTrigger: .control,
            sweepModifier: .shift,
            dividerSpanThreshold: 36,
            enableDividerAutoSpan: false,
            enableLinkedWindowResizing: false,
            lockGridLayout: true,
            restoreSizeOnUnsnap: false,
            enableEdgeSnapping: true,
            dragActivationDelayMs: 175,
            showVisualFeedback: false,
            overlayOpacity: 0.75,
            autoRealignOnDisplayChange: false,
            automaticTiling: true,
            checkForUpdatesAutomatically: true,
            followWindowToDesktop: false,
            realignWindowOnDesktopMove: false,
            showWorkspaceNameInMenuBar: true,
            launchAtLogin: true,
            excludedBundleIdentifiers: ["com.apple.Terminal", "com.example.IDE"],
            shortcuts: [.moveLeft: ShortcutBinding(keyCode: 0, modifiers: ShortcutModifiers(shift: true, command: true))]
        )
        let data = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(roundTripped == custom)
    }
}
