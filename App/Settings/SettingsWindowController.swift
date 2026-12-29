import AppKit
import GridCore
import SwiftUI

/// Tabs displayed in the native macOS Preferences toolbar of the TesserGrid Settings window.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case shortcuts
    case grid
    case workspaces
    case appRules
    case excludedApps
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .shortcuts: String(localized: "Shortcuts")
        case .grid: String(localized: "Grid & Spacing")
        case .workspaces: String(localized: "Workspaces")
        case .appRules: String(localized: "App Rules")
        case .excludedApps: String(localized: "Excluded Apps")
        case .about: String(localized: "About")
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .grid: "square.grid.2x2"
        case .workspaces: "square.stack.3d.up"
        case .appRules: "wand.and.stars"
        case .excludedApps: "hand.raised"
        case .about: "info.circle"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("com.tessergrid.settings.\(rawValue)")
    }

    init?(toolbarIdentifier: NSToolbarItem.Identifier) {
        guard let match = Self.allCases.first(where: { $0.toolbarIdentifier == toolbarIdentifier }) else {
            return nil
        }
        self = match
    }
}

@MainActor
@Observable
final class SettingsNavigationState {
    var selectedTab: SettingsTab = .general
    /// Tracks the single shortcut row currently recording, ensuring only one local key monitor is active.
    var recordingAction: ShortcutAction?
    /// Tracks an App Workspace row currently recording its global switch hotkey.
    var recordingWorkspaceID: UUID?
    /// Tracks an App Workspace row currently recording its "Send App" hotkey.
    var recordingWorkspaceMoveID: UUID?
    /// Tracks a Desktop row currently recording its global switch hotkey.
    var recordingSpaceID: String?
    /// Tracks a Desktop row currently recording its "Move Window" hotkey.
    var recordingSpaceMoveID: String?

    var isRecordingAnyShortcut: Bool {
        recordingAction != nil
            || recordingWorkspaceID != nil
            || recordingWorkspaceMoveID != nil
            || recordingSpaceID != nil
            || recordingSpaceMoveID != nil
    }

    func clearRecording() {
        recordingAction = nil
        recordingWorkspaceID = nil
        recordingWorkspaceMoveID = nil
        recordingSpaceID = nil
        recordingSpaceMoveID = nil
    }
}

/// Presents the native macOS Settings window with a `.preference`-style icon+label `NSToolbar`
/// so all tabs display cleanly with zero clipping in a menu bar (`LSUIElement`) app.
@MainActor
final class SettingsWindowController: NSObject, NSToolbarDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private weak var boundModel: AppModel?
    private let navigation = SettingsNavigationState()
    private static let toolbarIdentifier = NSToolbar.Identifier("com.tessergrid.settings.toolbar")

    func show(model: AppModel, initialTab: SettingsTab? = nil) {
        boundModel = model
        model.displayManager.refresh()
        model.spaceManager.refresh()
        model.refreshCachedActiveDisplay()

        if let initialTab {
            selectTab(initialTab)
        }

        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(nil)
            return
        }

        let hostingController = NSHostingController(
            rootView: SettingsView(model: model, navigation: navigation)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 680, height: 480)
        window.title = navigation.selectedTab.title
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = navigation.selectedTab.toolbarIdentifier
        window.toolbar = toolbar

        window.contentViewController = hostingController
        window.initialFirstResponder = hostingController.view
        window.setContentSize(NSSize(width: 760, height: 560))
        window.center()

        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func selectTab(_ tab: SettingsTab) {
        if tab != .shortcuts {
            navigation.recordingAction = nil
        }
        if tab != .workspaces {
            navigation.recordingWorkspaceID = nil
            navigation.recordingWorkspaceMoveID = nil
            navigation.recordingSpaceID = nil
            navigation.recordingSpaceMoveID = nil
        }
        navigation.selectedTab = tab
        window?.title = tab.title
        window?.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
    }

    func windowDidResignKey(_ notification: Notification) {
        navigation.clearRecording()
    }

    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        navigation.clearRecording()
        boundModel?.flushPendingPersist()
    }

    @objc private func handleToolbarItemClick(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab(toolbarIdentifier: sender.itemIdentifier) else { return }
        if let eventType = NSApp.currentEvent?.type,
           eventType == .leftMouseUp || eventType == .leftMouseDown {
            window?.makeFirstResponder(nil)
        }
        selectTab(tab)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab(toolbarIdentifier: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(
            systemSymbolName: tab.symbolName,
            accessibilityDescription: tab.title
        )
        item.target = self
        item.action = #selector(handleToolbarItemClick(_:))
        return item
    }
}
