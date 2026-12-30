import AppKit
import GridCore
import SwiftUI

/// Installs a minimal standard macOS Edit & Window menu on `NSApp.mainMenu` so `⌘C`/`⌘V`/`⌘X`/`⌘A`/`⌘Z`
/// work inside TextFields and `⌘W` closes the Settings window in this `LSUIElement` menu bar app.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        installStandardMainMenu()
    }

    private func installStandardMainMenu() {
        let mainMenu = NSMenu()

        // Application menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "Quit TesserGrid", comment: "Application menu item"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (enables Copy/Cut/Paste/Select All/Undo/Redo in Settings & Grid Editor TextFields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: String(localized: "Edit", comment: "Standard Edit menu title"))
        editMenu.addItem(withTitle: String(localized: "Undo", comment: "Edit menu item"), action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: String(localized: "Redo", comment: "Edit menu item"), action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "Cut", comment: "Edit menu item"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "Copy", comment: "Edit menu item"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "Paste", comment: "Edit menu item"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "Select All", comment: "Edit menu item"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu (enables ⌘W to close Settings window)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: String(localized: "Window", comment: "Standard Window menu title"))
        windowMenu.addItem(withTitle: String(localized: "Close Window", comment: "Window menu item"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: String(localized: "Minimize", comment: "Window menu item"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

@main
struct TesserGridApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(model: model)
        } label: {
            let workspaceLabel = model.showWorkspaceNameInMenuBar ? model.menuBarWorkspaceLabel : nil
            HStack(spacing: 4) {
                Image(model.hasAccessibilityAccess ? "MenuBarIcon" : "MenuBarIconBadge")
                    .opacity(model.isPaused ? 0.45 : 1.0)
                if model.isPaused {
                    Text("Paused")
                        .lineLimit(1)
                } else if let workspaceLabel {
                    Text(workspaceLabel)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                !model.hasAccessibilityAccess
                    ? String(localized: "TesserGrid — Accessibility Permission Required", comment: "Menu bar icon accessibility label without permission")
                    : (model.isPaused
                        ? String(localized: "TesserGrid — Paused", comment: "Menu bar icon accessibility label when paused")
                        : (workspaceLabel.map { String(localized: "TesserGrid — \($0)", comment: "Menu bar icon accessibility label with active workspace") }
                            ?? String(localized: "TesserGrid", comment: "Menu bar icon accessibility label")))
            )
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MenuBarContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        let active = model.activeLayout
        let activeSpaceName = model.activeWorkspaceDisplayName
        let sectionTitle = activeSpaceName.map { "\(active.name) (\(active.localizedSummaryLabel)) — \($0)" }
            ?? "\(active.name) (\(active.localizedSummaryLabel))"

        if !model.hasAccessibilityAccess {
            Button("Grant Accessibility Permission…") {
                model.requestAccessibilityAccess()
            }
            Button("Recheck Permission") {
                model.refreshAccessibilityStatus()
            }
            Divider()
        }

        if !model.logicalWorkspaces.isEmpty {
            Menu(
                model.activeLogicalWorkspace.map {
                    String(localized: "Workspace: \($0.localizedDisplayName)", comment: "Menu bar Workspaces submenu label when a workspace is active")
                } ?? String(localized: "Workspaces", comment: "Menu bar Workspaces submenu label")
            ) {
                ForEach(model.logicalWorkspaces) { workspace in
                    let isActive = model.activeLogicalWorkspace?.id == workspace.id
                    let shortcutSuffix = workspace.shortcut.map { "  \(KeyboardLayoutTranslator.displayString(for: $0))" } ?? ""
                    Button {
                        model.activateLogicalWorkspace(id: workspace.id, showFeedback: true)
                    } label: {
                        if isActive {
                            Label("\(workspace.localizedDisplayName)\(shortcutSuffix)", systemImage: "checkmark")
                        } else {
                            Label("\(workspace.localizedDisplayName)\(shortcutSuffix)", systemImage: workspace.symbolName)
                        }
                    }
                    .disabled(model.isPaused)
                }

                Divider()
                Menu("Send Front App to Workspace") {
                    ForEach(model.logicalWorkspaces) { workspace in
                        let moveHint = workspace.moveWindowShortcut.map {
                            "  \(KeyboardLayoutTranslator.displayString(for: $0))"
                        } ?? ""
                        Button {
                            model.sendFrontWindowAppToLogicalWorkspace(id: workspace.id, showFeedback: true)
                        } label: {
                            Label("\(workspace.localizedDisplayName)\(moveHint)", systemImage: workspace.symbolName)
                        }
                    }
                }
                .disabled(!model.hasAccessibilityAccess || model.isPaused)

                if model.activeLogicalWorkspace != nil {
                    Divider()
                    Button("Clear Active App Workspace") {
                        model.clearActiveLogicalWorkspace()
                    }
                }

                Divider()
                Button("Manage Workspaces…") {
                    model.openSettings(initialTab: .workspaces)
                }
            }
            Divider()
        }

        Section(sectionTitle) {
            Button(menuLabel("Edit Grid Layout…", action: .toggleGridEditor)) {
                model.openGridEditor()
            }

            if model.logicalWorkspaces.isEmpty {
                Button("Configure Workspaces…") {
                    model.openSettings(initialTab: .workspaces)
                }
            }

            Menu("Switch Layout") {
                let defaultLayouts = model.defaultLayouts
                let customLayouts = model.customLayouts

                if !defaultLayouts.isEmpty {
                    Section("Default") {
                        ForEach(defaultLayouts) { layout in
                            Button {
                                selectLayoutFromMenuBar(layout)
                            } label: {
                                if layout.id == active.id {
                                    Label("\(layout.name) (\(layout.localizedSummaryLabel))", systemImage: "checkmark")
                                } else {
                                    Text("\(layout.name) (\(layout.localizedSummaryLabel))")
                                }
                            }
                        }
                    }
                }

                if !customLayouts.isEmpty {
                    Section("Custom") {
                        ForEach(customLayouts) { layout in
                            Button {
                                selectLayoutFromMenuBar(layout)
                            } label: {
                                if layout.id == active.id {
                                    Label("\(layout.name) (\(layout.localizedSummaryLabel))", systemImage: "checkmark")
                                } else {
                                    Text("\(layout.name) (\(layout.localizedSummaryLabel))")
                                }
                            }
                        }
                    }
                }

                if model.activeSpace != nil {
                    Divider()

                    Button("Set Current Layout as Monitor Default") {
                        model.selectLayout(active, scope: .displayDefault)
                    }

                    if model.hasExplicitActiveWorkspaceLayout {
                        let spaceLabel = activeSpaceName ?? String(localized: "Workspace", comment: "Fallback workspace name")
                        Button("Use Monitor Default on \(spaceLabel)") {
                            model.clearWorkspaceAssignment()
                        }
                    }
                }
            }

            if model.displays.count > 1 {
                let defaultLayouts = model.defaultLayouts
                let customLayouts = model.customLayouts
                Menu("Monitors") {
                    ForEach(model.displayManager.orderedDisplays) { display in
                        let displayName = display.disambiguatedName(in: model.displays)
                        let displayLayout = model.activeLayout(forDisplayID: display.id)
                        Menu("\(displayName) — \(displayLayout.name)") {
                            Button("Edit Grid Layout…") {
                                model.openGridEditor(for: display, scope: .activeWorkspace)
                            }
                            Divider()
                            if !defaultLayouts.isEmpty {
                                Section("Default") {
                                    ForEach(defaultLayouts) { layout in
                                        Button {
                                            selectLayoutFromMenuBar(layout, for: display)
                                        } label: {
                                            if layout.id == displayLayout.id {
                                                Label("\(layout.name) (\(layout.localizedSummaryLabel))", systemImage: "checkmark")
                                            } else {
                                                Text("\(layout.name) (\(layout.localizedSummaryLabel))")
                                            }
                                        }
                                    }
                                }
                            }
                            if !customLayouts.isEmpty {
                                Section("Custom") {
                                    ForEach(customLayouts) { layout in
                                        Button {
                                            selectLayoutFromMenuBar(layout, for: display)
                                        } label: {
                                            if layout.id == displayLayout.id {
                                                Label("\(layout.name) (\(layout.localizedSummaryLabel))", systemImage: "checkmark")
                                            } else {
                                                Text("\(layout.name) (\(layout.localizedSummaryLabel))")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Menu("Window Gap: \(Int(active.cellGap)) pt") {
                ForEach([0, 4, 8, 12, 16, 24, 32], id: \.self) { gap in
                    Button {
                        model.setWindowGap(Double(gap))
                    } label: {
                        let label = gap == 0
                            ? String(localized: "0 pt (No Gap)", comment: "Zero window gap menu option")
                            : String(localized: "\(gap) pt", comment: "Spacing value in points")
                        if Int(active.cellGap.rounded()) == gap {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
                Divider()
                Button("Increase Gap (+2 pt)") {
                    model.setWindowGap(active.cellGap + 2)
                }
                Button("Decrease Gap (−2 pt)") {
                    model.setWindowGap(active.cellGap - 2)
                }
                .disabled(active.cellGap <= 0)
            }

            Menu("Screen Margin: \(Int(active.outerMargin)) pt") {
                ForEach([0, 4, 8, 12, 16, 24], id: \.self) { margin in
                    Button {
                        model.setOuterMargin(Double(margin))
                    } label: {
                        let label = margin == 0
                            ? String(localized: "0 pt (Flush)", comment: "Zero screen margin menu option")
                            : String(localized: "\(margin) pt", comment: "Spacing value in points")
                        if Int(active.outerMargin.rounded()) == margin {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }

            if active.isMosaic {
                Button("Equalize Dynamic Splits") {
                    model.equalizeActiveLayout()
                }
            } else {
                Menu("Adjust Rows & Columns") {
                    Button("Add Column (\(active.columnCount) → \(active.columnCount + 1))") {
                        model.addTrack(axis: .column)
                    }
                    Button("Remove Column") {
                        model.removeTrack(axis: .column)
                    }
                    .disabled(active.columnCount <= 1)

                    Divider()

                    Button("Add Row (\(active.rowCount) → \(active.rowCount + 1))") {
                        model.addTrack(axis: .row)
                    }
                    Button("Remove Row") {
                        model.removeTrack(axis: .row)
                    }
                    .disabled(active.rowCount <= 1)

                    Divider()

                    Button("Equalize Columns & Rows") {
                        model.equalizeActiveLayout()
                    }
                }
            }
        }

        Divider()

        Menu("Snap Front Window") {
            Button(menuLabel("Quick Snap Overlay…", action: .quickSnapOverlay)) {
                model.toggleQuickSnapOverlay()
            }
            Button(menuLabel("Tile All Open Windows", action: .tileAllWindows)) {
                _ = model.tileAllOpenWindows(showFeedback: true)
            }
            Button(menuLabel("Tile Windows with Dwindle", action: .tileDwindle)) {
                _ = model.tileAllOpenWindows(dwindle: true, showFeedback: true)
            }
            Divider()
            Button(menuLabel("Full Grid", action: .snapFullGrid)) {
                model.snapFrontWindowFullGrid(showFeedback: true)
            }
            Button(menuLabel("Center Window", action: .centerWindow)) {
                model.centerFrontWindow(showFeedback: true)
            }

            Section("Halves & Quarters") {
                Button(menuLabel("Left Half", action: .snapLeftHalf)) {
                    model.snapFrontWindowHalf(.left, showFeedback: true)
                }
                Button(menuLabel("Right Half", action: .snapRightHalf)) {
                    model.snapFrontWindowHalf(.right, showFeedback: true)
                }
                Button(menuLabel("Top Half", action: .snapTopHalf)) {
                    model.snapFrontWindowHalf(.up, showFeedback: true)
                }
                Button(menuLabel("Bottom Half", action: .snapBottomHalf)) {
                    model.snapFrontWindowHalf(.down, showFeedback: true)
                }
                Menu("Quarters") {
                    Button(menuLabel("Top-Left Quarter", action: .snapTopLeftQuarter)) {
                        model.snapFrontWindowQuarter(horizontal: .left, vertical: .up, showFeedback: true)
                    }
                    Button(menuLabel("Top-Right Quarter", action: .snapTopRightQuarter)) {
                        model.snapFrontWindowQuarter(horizontal: .right, vertical: .up, showFeedback: true)
                    }
                    Button(menuLabel("Bottom-Left Quarter", action: .snapBottomLeftQuarter)) {
                        model.snapFrontWindowQuarter(horizontal: .left, vertical: .down, showFeedback: true)
                    }
                    Button(menuLabel("Bottom-Right Quarter", action: .snapBottomRightQuarter)) {
                        model.snapFrontWindowQuarter(horizontal: .right, vertical: .down, showFeedback: true)
                    }
                }
            }

            if active.isMosaic, let root = active.mosaicRoot {
                Divider()
                ForEach(Array(root.leafIDs.enumerated()), id: \.element) { index, leafID in
                    Button("Tile \(index + 1)") {
                        model.snapFrontWindow(to: .mosaic([leafID]), showFeedback: true)
                    }
                }
            } else {
                Divider()

                ForEach(0..<active.rowCount, id: \.self) { row in
                    Menu("Row \(row + 1)") {
                        ForEach(0..<active.columnCount, id: \.self) { col in
                            Button("Row \(row + 1), Col \(col + 1)") {
                                model.snapFrontWindow(to: CellSpan(row: row, column: col), showFeedback: true)
                            }
                        }
                    }
                }
            }

            Divider()

            Menu("Move Window") {
                Button(menuLabel("Move Left", action: .moveLeft)) { model.moveFrontWindow(.left, showFeedback: true) }
                Button(menuLabel("Move Right", action: .moveRight)) { model.moveFrontWindow(.right, showFeedback: true) }
                Button(menuLabel("Move Up", action: .moveUp)) { model.moveFrontWindow(.up, showFeedback: true) }
                Button(menuLabel("Move Down", action: .moveDown)) { model.moveFrontWindow(.down, showFeedback: true) }
                Divider()
                Button(menuLabel("Move to Next Display", action: .moveToNextDisplay)) {
                    model.moveFrontWindowToAdjacentDisplay(step: 1, showFeedback: true)
                }
                .disabled(model.displays.count < 2)
                Button(menuLabel("Move to Previous Display", action: .moveToPreviousDisplay)) {
                    model.moveFrontWindowToAdjacentDisplay(step: -1, showFeedback: true)
                }
                .disabled(model.displays.count < 2)
                Divider()
                Button(menuLabel("Move to Previous Desktop", action: .moveToPreviousDesktop)) {
                    model.moveFrontWindowToAdjacentDesktop(step: -1, showFeedback: true)
                }
                Button(menuLabel("Move to Next Desktop", action: .moveToNextDesktop)) {
                    model.moveFrontWindowToAdjacentDesktop(step: 1, showFeedback: true)
                }
            }

            moveWindowToDesktopOrWorkspaceMenu

            Menu("Focus Window") {
                Button(menuLabel("Focus Left", action: .focusLeft)) { model.focusNeighbor(.left) }
                Button(menuLabel("Focus Right", action: .focusRight)) { model.focusNeighbor(.right) }
                Button(menuLabel("Focus Up", action: .focusUp)) { model.focusNeighbor(.up) }
                Button(menuLabel("Focus Down", action: .focusDown)) { model.focusNeighbor(.down) }
            }
            Menu("Swap Window") {
                Button(menuLabel("Swap Left", action: .swapLeft)) { _ = model.swapFrontWindow(.left, showFeedback: true) }
                Button(menuLabel("Swap Right", action: .swapRight)) { _ = model.swapFrontWindow(.right, showFeedback: true) }
                Button(menuLabel("Swap Up", action: .swapUp)) { _ = model.swapFrontWindow(.up, showFeedback: true) }
                Button(menuLabel("Swap Down", action: .swapDown)) { _ = model.swapFrontWindow(.down, showFeedback: true) }
            }

            Menu("Expand Span") {
                Button(menuLabel("Expand Left", action: .expandLeft)) { model.expandFrontWindow(.left, showFeedback: true) }
                Button(menuLabel("Expand Right", action: .expandRight)) { model.expandFrontWindow(.right, showFeedback: true) }
                Button(menuLabel("Expand Up", action: .expandUp)) { model.expandFrontWindow(.up, showFeedback: true) }
                Button(menuLabel("Expand Down", action: .expandDown)) { model.expandFrontWindow(.down, showFeedback: true) }
            }

            Menu("Shrink Span") {
                Button(menuLabel("Shrink from Right", action: .shrinkLeft)) { model.shrinkFrontWindow(.left, showFeedback: true) }
                Button(menuLabel("Shrink from Left", action: .shrinkRight)) { model.shrinkFrontWindow(.right, showFeedback: true) }
                Button(menuLabel("Shrink from Bottom", action: .shrinkUp)) { model.shrinkFrontWindow(.up, showFeedback: true) }
                Button(menuLabel("Shrink from Top", action: .shrinkDown)) { model.shrinkFrontWindow(.down, showFeedback: true) }
            }
        }
        .disabled(!model.hasAccessibilityAccess || model.isPaused)

        Button(menuLabel("Undo Last Snap", action: .undoLastSnap)) {
            model.undoLastSnap(showFeedback: true)
        }
        .disabled(!model.hasAccessibilityAccess || model.isPaused)

        Divider()

        Toggle(menuLabel("Pause TesserGrid", action: .togglePause), isOn: $model.isPaused)

        Toggle("Drag-to-Snap Overlay", isOn: $model.isDragToSnapEnabled)
            .disabled(!model.hasAccessibilityAccess || model.isPaused)

        Toggle("Automatically Tile Windows", isOn: $model.automaticTiling)
            .disabled(!model.hasAccessibilityAccess || model.isPaused)

        Toggle("Linked Window Resizing", isOn: $model.enableLinkedWindowResizing)
            .disabled(!model.hasAccessibilityAccess || model.lockGridLayout || model.isPaused)

        Toggle(menuLabel("Lock Grid Layout", action: .toggleLockGridLayout), isOn: $model.lockGridLayout)
            .disabled(!model.hasAccessibilityAccess || model.isPaused)

        Menu("Drag Trigger: \(model.dragTrigger.localizedDisplayName)") {
            ForEach(DragTriggerModifier.allCases, id: \.self) { trigger in
                Button {
                    model.dragTrigger = trigger
                } label: {
                    if trigger == model.dragTrigger {
                        Label(trigger.localizedDisplayName, systemImage: "checkmark")
                    } else {
                        Text(trigger.localizedDisplayName)
                    }
                }
            }
        }

        if model.hasAccessibilityAccess
            && !model.isPaused
            && (model.isDragToSnapEnabled || (model.enableLinkedWindowResizing && !model.lockGridLayout)) {
            if !model.isDragMonitorActive {
                Button("Drag Monitor Inactive — Retry") {
                    model.refreshAccessibilityStatus()
                }
            }
        }

        Divider()

        switch model.updateChecker.status {
        case .downloading(let release, _, _, _):
            Button("Downloading \(release.tagName)…") {}
                .disabled(true)
        case .installing(let release):
            Button("Installing \(release.tagName)…") {}
                .disabled(true)
        case .relaunching:
            Button("Relaunching TesserGrid…") {}
                .disabled(true)
        case .available(let release):
            if release.canInstallDirectly && model.updateChecker.canInstallInPlace {
                Button("Install Update (\(release.tagName)) & Relaunch") {
                    model.installAvailableUpdate(presentErrorAlert: true)
                }
            } else {
                Button("Update Available (\(release.tagName))…") {
                    model.updateChecker.openReleasePage()
                }
            }
        default:
            Button("Check for Updates…") {
                model.checkForUpdates(presentAlert: true)
            }
        }

        Button("About TesserGrid") {
            model.openSettings(initialTab: .about)
        }

        Button("Settings…") {
            model.openSettings()
        }
        .keyboardShortcut(",")

        Button("Quit TesserGrid") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func menuLabel(_ title: LocalizedStringResource, action: ShortcutAction) -> String {
        let localizedTitle = String(localized: title)
        guard let binding = model.shortcutBinding(for: action) else {
            return localizedTitle
        }
        return "\(localizedTitle)  \(KeyboardLayoutTranslator.displayString(for: binding))"
    }

    @ViewBuilder
    private var moveWindowToDesktopOrWorkspaceMenu: some View {
        let displays = model.displayManager.orderedDisplays
        let activeDisplayID = model.activeDisplayID
        let spacesOnActiveDisplay = model.userSpaces(forDisplayID: activeDisplayID)

        Menu("Move to Desktop / Workspace") {
            if !spacesOnActiveDisplay.isEmpty {
                Section("Desktops") {
                    ForEach(spacesOnActiveDisplay) { space in
                        let name = model.displayName(for: space)
                        let hint = model.moveShortcutBinding(forSpaceID: space.id).map {
                            "  \(KeyboardLayoutTranslator.displayString(for: $0))"
                        } ?? ""
                        Button {
                            model.moveFrontWindowToDesktopSpace(id: space.id, showFeedback: true)
                        } label: {
                            if space.isCurrent {
                                Label("\(name)\(hint)", systemImage: "checkmark")
                            } else {
                                Text("\(name)\(hint)")
                            }
                        }
                        .disabled(space.isCurrent)
                    }
                }
            }

            if displays.count > 1 {
                let seenPrimarySpaceIDs = Set(spacesOnActiveDisplay.map(\.id))
                let otherDisplays = displays.filter { $0.id != activeDisplayID }
                ForEach(otherDisplays) { display in
                    // Deduplicate Spaces when "Displays have separate Spaces" is disabled (shared Spaces)
                    let otherSpaces = model.userSpaces(forDisplayID: display.id)
                        .filter { !seenPrimarySpaceIDs.contains($0.id) }
                    if !otherSpaces.isEmpty {
                        Section(display.disambiguatedName(in: displays)) {
                            ForEach(otherSpaces) { space in
                                let name = model.displayName(for: space)
                                let hint = model.moveShortcutBinding(forSpaceID: space.id).map {
                                    "  \(KeyboardLayoutTranslator.displayString(for: $0))"
                                } ?? ""
                                Button("\(name)\(hint)") {
                                    model.moveFrontWindowToDesktopSpace(id: space.id, showFeedback: true)
                                }
                            }
                        }
                    }
                }
            }

            if !model.logicalWorkspaces.isEmpty {
                Section("App Workspaces (Send App)") {
                    ForEach(model.logicalWorkspaces) { workspace in
                        let hint = workspace.moveWindowShortcut.map {
                            "  \(KeyboardLayoutTranslator.displayString(for: $0))"
                        } ?? ""
                        Button {
                            model.sendFrontWindowAppToLogicalWorkspace(id: workspace.id, showFeedback: true)
                        } label: {
                            Label("\(workspace.localizedDisplayName)\(hint)", systemImage: workspace.symbolName)
                        }
                    }
                }
            }
        }
    }

    private func selectLayoutFromMenuBar(_ layout: GridCore.GridLayout, for display: DisplayInfo? = nil) {
        guard model.hasUnsavedGridEditorChanges else {
            model.selectLayout(layout, for: display, scope: .activeWorkspace)
            return
        }

        let currentName = model.unsavedGridEditorLayoutName ?? String(localized: "the current grid", comment: "Fallback grid name in unsaved changes alert")
        Task { @MainActor in
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Unsaved Grid Editor Changes", comment: "Alert title when switching grids with unsaved editor edits")
            alert.informativeText = String(localized: "“\(currentName)” has unsaved edits in the Interactive Grid Editor. Switching to “\(layout.name)” will discard those unsaved changes.", comment: "Alert message when switching grids with unsaved editor edits")
            alert.addButton(withTitle: String(localized: "Discard & Apply", comment: "Destructive alert action discarding unsaved grid edits"))
            alert.addButton(withTitle: String(localized: "Cancel", comment: "Standard cancel button"))
            alert.buttons.first?.hasDestructiveAction = true
            alert.window.level = .modalPanel
            if alert.runModal() == .alertFirstButtonReturn {
                model.selectLayout(layout, for: display, scope: .activeWorkspace)
            }
        }
    }
}
