import Foundation

/// Global keyboard shortcut actions supported by TesserGrid.
public enum ShortcutAction: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case moveLeft
    case moveRight
    case moveUp
    case moveDown
    case moveToNextDisplay
    case moveToPreviousDisplay
    case moveToNextDesktop
    case moveToPreviousDesktop
    case focusLeft
    case focusRight
    case focusUp
    case focusDown
    case swapLeft
    case swapRight
    case swapUp
    case swapDown

    case expandLeft
    case expandRight
    case expandUp
    case expandDown

    case shrinkLeft
    case shrinkRight
    case shrinkUp
    case shrinkDown

    case snapLeftHalf
    case snapRightHalf
    case snapTopHalf
    case snapBottomHalf
    case snapTopLeftQuarter
    case snapTopRightQuarter
    case snapBottomLeftQuarter
    case snapBottomRightQuarter
    case centerWindow
    case quickSnapOverlay
    case tileAllWindows
    case tileDwindle

    case snapFullGrid
    case undoLastSnap
    case toggleGridEditor
    case cycleNextLayout
    case cyclePreviousLayout
    case toggleLockGridLayout
    case togglePause

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .moveLeft: "Move Window Left"
        case .moveRight: "Move Window Right"
        case .moveUp: "Move Window Up"
        case .moveDown: "Move Window Down"
        case .moveToNextDisplay: "Move Window to Next Display"
        case .moveToPreviousDisplay: "Move Window to Previous Display"
        case .moveToNextDesktop: "Move Window to Next Desktop"
        case .moveToPreviousDesktop: "Move Window to Previous Desktop"
        case .focusLeft: "Focus Window Left"
        case .focusRight: "Focus Window Right"
        case .focusUp: "Focus Window Up"
        case .focusDown: "Focus Window Down"
        case .swapLeft: "Swap Window Left"
        case .swapRight: "Swap Window Right"
        case .swapUp: "Swap Window Up"
        case .swapDown: "Swap Window Down"
        case .expandLeft: "Expand Span Left"
        case .expandRight: "Expand Span Right"
        case .expandUp: "Expand Span Up"
        case .expandDown: "Expand Span Down"
        case .shrinkLeft: "Shrink Span from Right"
        case .shrinkRight: "Shrink Span from Left"
        case .shrinkUp: "Shrink Span from Bottom"
        case .shrinkDown: "Shrink Span from Top"
        case .snapLeftHalf: "Snap to Left Half"
        case .snapRightHalf: "Snap to Right Half"
        case .snapTopHalf: "Snap to Top Half"
        case .snapBottomHalf: "Snap to Bottom Half"
        case .snapTopLeftQuarter: "Snap to Top-Left Quarter"
        case .snapTopRightQuarter: "Snap to Top-Right Quarter"
        case .snapBottomLeftQuarter: "Snap to Bottom-Left Quarter"
        case .snapBottomRightQuarter: "Snap to Bottom-Right Quarter"
        case .centerWindow: "Center Window"
        case .quickSnapOverlay: "Quick Snap Overlay"
        case .tileAllWindows: "Tile All Open Windows"
        case .tileDwindle: "Tile Windows with Dwindle"
        case .snapFullGrid: "Snap to Full Grid"
        case .undoLastSnap: "Undo Last Snap"
        case .toggleGridEditor: "Open Grid Layout Editor"
        case .cycleNextLayout: "Cycle Next Grid Layout"
        case .cyclePreviousLayout: "Cycle Previous Grid Layout"
        case .toggleLockGridLayout: "Toggle Lock Grid Layout"
        case .togglePause: "Pause / Resume TesserGrid"
        }
    }

    public var category: ShortcutCategory {
        switch self {
        case .focusLeft, .focusRight, .focusUp, .focusDown:
            .focus
        case .moveLeft, .moveRight, .moveUp, .moveDown,
             .moveToNextDisplay, .moveToPreviousDisplay,
             .moveToNextDesktop, .moveToPreviousDesktop,
             .swapLeft, .swapRight, .swapUp, .swapDown:
            .move
        case .expandLeft, .expandRight, .expandUp, .expandDown:
            .expand
        case .shrinkLeft, .shrinkRight, .shrinkUp, .shrinkDown:
            .shrink
        case .snapLeftHalf, .snapRightHalf, .snapTopHalf, .snapBottomHalf,
             .snapTopLeftQuarter, .snapTopRightQuarter, .snapBottomLeftQuarter, .snapBottomRightQuarter,
             .centerWindow, .quickSnapOverlay, .tileAllWindows, .tileDwindle:
            .quickSnap
        case .snapFullGrid, .undoLastSnap, .toggleGridEditor,
             .cycleNextLayout, .cyclePreviousLayout, .toggleLockGridLayout, .togglePause:
            .workspace
        }
    }
}

public enum ShortcutCategory: String, CaseIterable, Identifiable, Sendable {
    case focus = "Focus Window"
    case move = "Move Window"
    case expand = "Expand Span"
    case shrink = "Shrink Span"
    case quickSnap = "Quick Snap"
    case workspace = "Workspace & Editor"

    public var id: String { rawValue }

    public var actions: [ShortcutAction] {
        ShortcutAction.allCases.filter { $0.category == self }
    }
}

/// Modifier flags stored independently of AppKit/Carbon types for pure Swift portability.
public struct ShortcutModifiers: Codable, Hashable, Equatable, Sendable {
    public var control: Bool
    public var option: Bool
    public var shift: Bool
    public var command: Bool

    public init(
        control: Bool = false,
        option: Bool = false,
        shift: Bool = false,
        command: Bool = false
    ) {
        self.control = control
        self.option = option
        self.shift = shift
        self.command = command
    }

    public var isEmpty: Bool {
        !control && !option && !shift && !command
    }

    public var displaySymbols: String {
        var result = ""
        if control { result += "⌃" }
        if option { result += "⌥" }
        if shift { result += "⇧" }
        if command { result += "⌘" }
        return result
    }
}

/// A persisted global keyboard shortcut combining a virtual macOS key code and modifiers.
public struct ShortcutBinding: Codable, Hashable, Equatable, Sendable {
    /// macOS virtual key code (matching Carbon `kVK_*` constants).
    public var keyCode: UInt32
    public var modifiers: ShortcutModifiers

    public init(keyCode: UInt32, modifiers: ShortcutModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String {
        displayString(usingKeyLabel: Self.keyLabel(for:))
    }

    /// Formats the shortcut using a custom key-code label provider (e.g., localized keyboard layout translation).
    public func displayString(usingKeyLabel labelProvider: (UInt32) -> String) -> String {
        modifiers.displaySymbols + labelProvider(keyCode)
    }

    /// Standard non-conflicting default bindings (`⌃⌥` for move/workspace, `⌃⌥⇧` for expand, `⌃⌘` for shrink).
    /// Optional quick-snap tile/half/quarter and adjacent-Desktop actions remain unbound by default so users
    /// only claim the extra global hotkeys they want.
    public static let defaults: [ShortcutAction: ShortcutBinding] = [
        .moveLeft: ShortcutBinding(keyCode: 123, modifiers: ShortcutModifiers(control: true, option: true)),
        .moveRight: ShortcutBinding(keyCode: 124, modifiers: ShortcutModifiers(control: true, option: true)),
        .moveDown: ShortcutBinding(keyCode: 125, modifiers: ShortcutModifiers(control: true, option: true)),
        .moveUp: ShortcutBinding(keyCode: 126, modifiers: ShortcutModifiers(control: true, option: true)),
        .moveToNextDisplay: ShortcutBinding(keyCode: 124, modifiers: ShortcutModifiers(control: true, option: true, command: true)),
        .moveToPreviousDisplay: ShortcutBinding(keyCode: 123, modifiers: ShortcutModifiers(control: true, option: true, command: true)),

        .expandLeft: ShortcutBinding(keyCode: 123, modifiers: ShortcutModifiers(control: true, option: true, shift: true)),
        .expandRight: ShortcutBinding(keyCode: 124, modifiers: ShortcutModifiers(control: true, option: true, shift: true)),
        .expandDown: ShortcutBinding(keyCode: 125, modifiers: ShortcutModifiers(control: true, option: true, shift: true)),
        .expandUp: ShortcutBinding(keyCode: 126, modifiers: ShortcutModifiers(control: true, option: true, shift: true)),

        .shrinkLeft: ShortcutBinding(keyCode: 123, modifiers: ShortcutModifiers(control: true, command: true)),
        .shrinkRight: ShortcutBinding(keyCode: 124, modifiers: ShortcutModifiers(control: true, command: true)),
        .shrinkDown: ShortcutBinding(keyCode: 125, modifiers: ShortcutModifiers(control: true, command: true)),
        .shrinkUp: ShortcutBinding(keyCode: 126, modifiers: ShortcutModifiers(control: true, command: true)),

        .centerWindow: ShortcutBinding(keyCode: 8, modifiers: ShortcutModifiers(control: true, option: true)),
        .quickSnapOverlay: ShortcutBinding(keyCode: 49, modifiers: ShortcutModifiers(control: true, option: true)),
        .snapFullGrid: ShortcutBinding(keyCode: 36, modifiers: ShortcutModifiers(control: true, option: true)),
        .undoLastSnap: ShortcutBinding(keyCode: 6, modifiers: ShortcutModifiers(control: true, option: true)),
        .toggleGridEditor: ShortcutBinding(keyCode: 5, modifiers: ShortcutModifiers(control: true, option: true)),
        .cycleNextLayout: ShortcutBinding(keyCode: 30, modifiers: ShortcutModifiers(control: true, option: true)),
        .cyclePreviousLayout: ShortcutBinding(keyCode: 33, modifiers: ShortcutModifiers(control: true, option: true)),
        .toggleLockGridLayout: ShortcutBinding(keyCode: 37, modifiers: ShortcutModifiers(control: true, option: true))
    ]

    public static func keyLabel(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: "A"
        case 1: "S"
        case 2: "D"
        case 3: "F"
        case 4: "H"
        case 5: "G"
        case 6: "Z"
        case 7: "X"
        case 8: "C"
        case 9: "V"
        case 10: "§"
        case 11: "B"
        case 12: "Q"
        case 13: "W"
        case 14: "E"
        case 15: "R"
        case 16: "Y"
        case 17: "T"
        case 18: "1"
        case 19: "2"
        case 20: "3"
        case 21: "4"
        case 22: "6"
        case 23: "5"
        case 24: "="
        case 25: "9"
        case 26: "7"
        case 27: "-"
        case 28: "8"
        case 29: "0"
        case 30: "]"
        case 31: "O"
        case 32: "U"
        case 33: "["
        case 34: "I"
        case 35: "P"
        case 36: "↩"
        case 37: "L"
        case 38: "J"
        case 39: "'"
        case 40: "K"
        case 41: ";"
        case 42: "\\"
        case 43: ","
        case 44: "/"
        case 45: "N"
        case 46: "M"
        case 47: "."
        case 48: "⇥"
        case 49: "Space"
        case 50: "`"
        case 51: "⌫"
        case 53: "⎋"
        // Function keys
        case 64: "F17"
        case 79: "F18"
        case 80: "F19"
        case 90: "F20"
        case 96: "F5"
        case 97: "F6"
        case 98: "F7"
        case 99: "F3"
        case 100: "F8"
        case 101: "F9"
        case 103: "F11"
        case 105: "F13"
        case 106: "F16"
        case 107: "F14"
        case 109: "F10"
        case 111: "F12"
        case 113: "F15"
        case 118: "F4"
        case 120: "F2"
        case 122: "F1"
        // Numpad keys
        case 65: "Num ."
        case 67: "Num *"
        case 69: "Num +"
        case 71: "Clear"
        case 75: "Num /"
        case 76: "⌤"
        case 78: "Num -"
        case 81: "Num ="
        case 82: "Num 0"
        case 83: "Num 1"
        case 84: "Num 2"
        case 85: "Num 3"
        case 86: "Num 4"
        case 87: "Num 5"
        case 88: "Num 6"
        case 89: "Num 7"
        case 91: "Num 8"
        case 92: "Num 9"
        // Navigation keys
        case 114: "Help"
        case 115: "↖"
        case 116: "⇞"
        case 117: "⌦"
        case 119: "↘"
        case 121: "⇟"
        case 123: "←"
        case 124: "→"
        case 125: "↓"
        case 126: "↑"
        default: "Key \(keyCode)"
        }
    }
}
