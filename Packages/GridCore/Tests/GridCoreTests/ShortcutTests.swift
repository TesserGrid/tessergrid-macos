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
}
