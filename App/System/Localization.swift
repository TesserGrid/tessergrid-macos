import Foundation
import GridCore

// MARK: - Localized Display Labels for GridCore Models

extension DragTriggerModifier {
    var localizedDisplayName: String {
        switch self {
        case .shift:
            String(localized: "Shift (⇧)", comment: "Drag-to-snap activation modifier key")
        case .option:
            String(localized: "Option (⌥)", comment: "Drag-to-snap activation modifier key")
        case .control:
            String(localized: "Control (⌃)", comment: "Drag-to-snap activation modifier key")
        case .command:
            String(localized: "Command (⌘)", comment: "Drag-to-snap activation modifier key")
        case .none:
            String(localized: "None (Always on Drag)", comment: "Drag-to-snap activation mode with no modifier key")
        }
    }
}

extension SweepModifier {
    var localizedDisplayName: String {
        switch self {
        case .automatic:
            String(localized: "Automatic (⌥ / ⇧)", comment: "Automatic sweep-span modifier choice")
        case .option:
            String(localized: "Option (⌥)", comment: "Sweep-span modifier key")
        case .shift:
            String(localized: "Shift (⇧)", comment: "Sweep-span modifier key")
        case .control:
            String(localized: "Control (⌃)", comment: "Sweep-span modifier key")
        case .command:
            String(localized: "Command (⌘)", comment: "Sweep-span modifier key")
        }
    }
}

extension ShortcutCategory {
    var localizedTitle: String {
        switch self {
        case .focus:
            String(localized: "Focus Window", comment: "Shortcuts settings section header")
        case .move:
            String(localized: "Move Window", comment: "Shortcuts settings section header")
        case .expand:
            String(localized: "Expand Span", comment: "Shortcuts settings section header")
        case .shrink:
            String(localized: "Shrink Span", comment: "Shortcuts settings section header")
        case .quickSnap:
            String(localized: "Quick Snap", comment: "Shortcuts settings section header")
        case .workspace:
            String(localized: "Workspace & Editor", comment: "Shortcuts settings section header")
        }
    }
}

extension ShortcutAction {
    var localizedTitle: String {
        switch self {
        case .moveLeft:
            String(localized: "Move Window Left", comment: "Global shortcut action name")
        case .moveRight:
            String(localized: "Move Window Right", comment: "Global shortcut action name")
        case .moveUp:
            String(localized: "Move Window Up", comment: "Global shortcut action name")
        case .moveDown:
            String(localized: "Move Window Down", comment: "Global shortcut action name")
        case .moveToNextDisplay:
            String(localized: "Move Window to Next Display", comment: "Global shortcut action name")
        case .moveToPreviousDisplay:
            String(localized: "Move Window to Previous Display", comment: "Global shortcut action name")
        case .moveToNextDesktop:
            String(localized: "Move Window to Next Desktop", comment: "Global shortcut action name")
        case .moveToPreviousDesktop:
            String(localized: "Move Window to Previous Desktop", comment: "Global shortcut action name")
        case .focusLeft:
            String(localized: "Focus Window Left", comment: "Global shortcut action name")
        case .focusRight:
            String(localized: "Focus Window Right", comment: "Global shortcut action name")
        case .focusUp:
            String(localized: "Focus Window Up", comment: "Global shortcut action name")
        case .focusDown:
            String(localized: "Focus Window Down", comment: "Global shortcut action name")
        case .swapLeft:
            String(localized: "Swap Window Left", comment: "Global shortcut action name")
        case .swapRight:
            String(localized: "Swap Window Right", comment: "Global shortcut action name")
        case .swapUp:
            String(localized: "Swap Window Up", comment: "Global shortcut action name")
        case .swapDown:
            String(localized: "Swap Window Down", comment: "Global shortcut action name")
        case .expandLeft:
            String(localized: "Expand Span Left", comment: "Global shortcut action name")
        case .expandRight:
            String(localized: "Expand Span Right", comment: "Global shortcut action name")
        case .expandUp:
            String(localized: "Expand Span Up", comment: "Global shortcut action name")
        case .expandDown:
            String(localized: "Expand Span Down", comment: "Global shortcut action name")
        case .shrinkLeft:
            String(localized: "Shrink Span from Right", comment: "Global shortcut action name")
        case .shrinkRight:
            String(localized: "Shrink Span from Left", comment: "Global shortcut action name")
        case .shrinkUp:
            String(localized: "Shrink Span from Bottom", comment: "Global shortcut action name")
        case .shrinkDown:
            String(localized: "Shrink Span from Top", comment: "Global shortcut action name")
        case .snapLeftHalf:
            String(localized: "Snap to Left Half", comment: "Global shortcut action name")
        case .snapRightHalf:
            String(localized: "Snap to Right Half", comment: "Global shortcut action name")
        case .snapTopHalf:
            String(localized: "Snap to Top Half", comment: "Global shortcut action name")
        case .snapBottomHalf:
            String(localized: "Snap to Bottom Half", comment: "Global shortcut action name")
        case .snapTopLeftQuarter:
            String(localized: "Snap to Top-Left Quarter", comment: "Global shortcut action name")
        case .snapTopRightQuarter:
            String(localized: "Snap to Top-Right Quarter", comment: "Global shortcut action name")
        case .snapBottomLeftQuarter:
            String(localized: "Snap to Bottom-Left Quarter", comment: "Global shortcut action name")
        case .snapBottomRightQuarter:
            String(localized: "Snap to Bottom-Right Quarter", comment: "Global shortcut action name")
        case .centerWindow:
            String(localized: "Center Window", comment: "Global shortcut action name")
        case .quickSnapOverlay:
            String(localized: "Quick Snap Overlay", comment: "Global shortcut action name")
        case .tileAllWindows:
            String(localized: "Tile All Open Windows", comment: "Global shortcut action name")
        case .tileDwindle:
            String(localized: "Tile Windows with Dwindle", comment: "Global shortcut action name")
        case .snapFullGrid:
            String(localized: "Snap to Full Grid", comment: "Global shortcut action name")
        case .undoLastSnap:
            String(localized: "Undo Last Snap", comment: "Global shortcut action name")
        case .toggleGridEditor:
            String(localized: "Open Grid Layout Editor", comment: "Global shortcut action name")
        case .cycleNextLayout:
            String(localized: "Cycle Next Grid Layout", comment: "Global shortcut action name")
        case .cyclePreviousLayout:
            String(localized: "Cycle Previous Grid Layout", comment: "Global shortcut action name")
        case .toggleLockGridLayout:
            String(localized: "Toggle Lock Grid Layout", comment: "Global shortcut action name")
        case .togglePause:
            String(localized: "Pause / Resume TesserGrid", comment: "Global shortcut action name")
        }
    }
}

extension LogicalWorkspace {
    var localizedDisplayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? String(localized: "Workspace", comment: "Fallback name when an App Workspace has no custom name")
            : trimmed
    }

    static func localizedSymbolDisplayName(for symbolName: String) -> String {
        switch symbolName {
        case "briefcase.fill":
            String(localized: "Work (Briefcase)", comment: "App Workspace icon menu item")
        case "bubble.left.and.bubble.right.fill":
            String(localized: "Comms (Chat)", comment: "App Workspace icon menu item")
        case "house.fill":
            String(localized: "Personal (Home)", comment: "App Workspace icon menu item")
        case "hammer.fill":
            String(localized: "Build (Tools)", comment: "App Workspace icon menu item")
        case "terminal.fill":
            String(localized: "Code (Terminal)", comment: "App Workspace icon menu item")
        case "sparkles":
            String(localized: "Focus (Sparkles)", comment: "App Workspace icon menu item")
        case "paintbrush.fill":
            String(localized: "Design (Brush)", comment: "App Workspace icon menu item")
        case "book.fill":
            String(localized: "Reading (Book)", comment: "App Workspace icon menu item")
        case "music.note":
            String(localized: "Media (Music)", comment: "App Workspace icon menu item")
        case "globe":
            String(localized: "Web (Globe)", comment: "App Workspace icon menu item")
        default:
            symbolName
        }
    }
}

extension GridLayout {
    var localizedSummaryLabel: String {
        if let root = mosaicRoot {
            let count = root.leafCount
            return String(localized: "\(count) tiles", comment: "Dynamic mosaic grid tile count summary")
        }
        return "\(rowCount) × \(columnCount)"
    }
}
