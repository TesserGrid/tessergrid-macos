import Foundation
import Testing
@testable import GridCore

@Suite("ShortcutBinding & Settings Migration")
struct ShortcutTests {
    @Test("Default shortcuts cover every action with readable macOS display strings")
    func defaultShortcutsAndFormatting() {
        for action in ShortcutAction.allCases {
            #expect(ShortcutBinding.defaults[action] != nil)
        }
        #expect(ShortcutBinding.defaults[.moveLeft]?.displayString == "⌃⌥←")
        #expect(ShortcutBinding.defaults[.moveToNextDisplay]?.displayString == "⌃⌥⌘→")
        #expect(ShortcutBinding.defaults[.moveToPreviousDisplay]?.displayString == "⌃⌥⌘←")
        #expect(ShortcutBinding.defaults[.expandRight]?.displayString == "⌃⌥⇧→")
        #expect(ShortcutBinding.defaults[.snapFullGrid]?.displayString == "⌃⌥↩")
        #expect(ShortcutBinding.defaults[.undoLastSnap]?.displayString == "⌃⌥Z")
        #expect(ShortcutBinding.defaults[.toggleGridEditor]?.displayString == "⌃⌥G")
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

        // Key labels cover special keys and fallback cleanly for unknown key codes
        #expect(ShortcutBinding.keyLabel(for: 48) == "⇥")
        #expect(ShortcutBinding.keyLabel(for: 49) == "Space")
        #expect(ShortcutBinding.keyLabel(for: 51) == "⌫")
        #expect(ShortcutBinding.keyLabel(for: 53) == "⎋")
        #expect(ShortcutBinding.keyLabel(for: 117) == "⌦")
        #expect(ShortcutBinding.keyLabel(for: 999) == "Key 999")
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

        // Negative, NaN, and Infinity thresholds are sanitized
        #expect(AppSettings(dividerSpanThreshold: -15).dividerSpanThreshold == 0)
        #expect(AppSettings(dividerSpanThreshold: .nan).dividerSpanThreshold == 24)
        #expect(AppSettings(dividerSpanThreshold: .infinity).dividerSpanThreshold == 24)

        // Empty JSON decodes to factory defaults
        let fromEmpty = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(fromEmpty == AppSettings())

        // Negative threshold in JSON decodes clamped to 0
        let negativeJSON = Data(#"{"dividerSpanThreshold": -42}"#.utf8)
        let decodedNeg = try JSONDecoder().decode(AppSettings.self, from: negativeJSON)
        #expect(decodedNeg.dividerSpanThreshold == 0)

        // Full custom settings round-trip
        let custom = AppSettings(
            enableDragToSnap: false,
            dragTrigger: .control,
            sweepModifier: .shift,
            dividerSpanThreshold: 36,
            enableDividerAutoSpan: false,
            enableLinkedWindowResizing: false,
            lockGridLayout: true,
            launchAtLogin: true,
            excludedBundleIdentifiers: ["com.apple.Terminal", "com.example.IDE"],
            shortcuts: [.moveLeft: ShortcutBinding(keyCode: 0, modifiers: ShortcutModifiers(shift: true, command: true))]
        )
        let data = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(roundTripped == custom)
    }
}
