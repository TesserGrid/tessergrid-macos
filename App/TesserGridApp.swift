import AppKit
import GridCore
import SwiftUI

@main
struct TesserGridApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(model: model)
        } label: {
            let workspaceLabel = model.showWorkspaceNameInMenuBar ? model.menuBarWorkspaceLabel : nil
            HStack(spacing: 4) {
                Image(model.hasAccessibilityAccess ? "MenuBarIcon" : "MenuBarIconBadge")
                if let workspaceLabel {
                    Text(workspaceLabel)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                model.hasAccessibilityAccess
                    ? (workspaceLabel.map { "TesserGrid — \($0)" } ?? "TesserGrid")
                    : "TesserGrid — Accessibility Permission Required"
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
        let sectionTitle = activeSpaceName.map { "\(active.name) (\(active.summaryLabel)) — \($0)" }
            ?? "\(active.name) (\(active.summaryLabel))"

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
                model.activeLogicalWorkspace.map { "Workspace: \($0.displayName)" } ?? "Workspaces"
            ) {
                ForEach(model.logicalWorkspaces) { workspace in
                    let isActive = model.activeLogicalWorkspace?.id == workspace.id
                    let shortcutSuffix = workspace.shortcut.map { "  \($0.displayString)" } ?? ""
                    Button {
                        model.activateLogicalWorkspace(id: workspace.id, showFeedback: true)
                    } label: {
                        if isActive {
                            Label("\(workspace.displayName)\(shortcutSuffix)", systemImage: "checkmark")
                        } else {
                            Label("\(workspace.displayName)\(shortcutSuffix)", systemImage: workspace.symbolName)
                        }
                    }
                }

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
            Button("Edit Grid Layout…") {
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
                                    Label("\(layout.name) (\(layout.summaryLabel))", systemImage: "checkmark")
                                } else {
                                    Text("\(layout.name) (\(layout.summaryLabel))")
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
                                    Label("\(layout.name) (\(layout.summaryLabel))", systemImage: "checkmark")
                                } else {
                                    Text("\(layout.name) (\(layout.summaryLabel))")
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
                        Button("Use Monitor Default on \(activeSpaceName ?? "Workspace")") {
                            model.clearWorkspaceAssignment()
                        }
                    }
                }
            }

            Menu("Window Gap: \(Int(active.cellGap)) pt") {
                ForEach([0, 4, 8, 12, 16, 24, 32], id: \.self) { gap in
                    Button {
                        model.setWindowGap(Double(gap))
                    } label: {
                        let label = gap == 0 ? "0 pt (No Gap)" : "\(gap) pt"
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
                        let label = margin == 0 ? "0 pt (Flush)" : "\(margin) pt"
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
            Button("Full Grid") {
                model.snapFrontWindowFullGrid(showFeedback: true)
            }

            if active.isMosaic, let root = active.mosaicRoot {
                Divider()
                ForEach(Array(root.leafIDs.enumerated()), id: \.element) { index, leafID in
                    Button("Tile \(index + 1)") {
                        model.snapFrontWindow(to: .mosaic([leafID]), showFeedback: true)
                    }
                }
            } else {
                Section("Quick Spans") {
                    if active.columnCount >= 2 {
                        let midCol = (active.columnCount / 2) - 1
                        Button("Left Half (Cols 1–\(midCol + 1))") {
                            model.snapFrontWindow(
                                to: CellSpan(
                                    rowStart: 0,
                                    rowEnd: active.rowCount - 1,
                                    colStart: 0,
                                    colEnd: midCol
                                ),
                                showFeedback: true
                            )
                        }
                        Button("Right Half (Cols \(midCol + 2)–\(active.columnCount))") {
                            model.snapFrontWindow(
                                to: CellSpan(
                                    rowStart: 0,
                                    rowEnd: active.rowCount - 1,
                                    colStart: midCol + 1,
                                    colEnd: active.columnCount - 1
                                ),
                                showFeedback: true
                            )
                        }
                    }

                    if active.rowCount >= 2 {
                        Button("Top Row") {
                            model.snapFrontWindow(
                                to: CellSpan(rowStart: 0, rowEnd: 0, colStart: 0, colEnd: active.columnCount - 1),
                                showFeedback: true
                            )
                        }
                        Button("Bottom Row") {
                            model.snapFrontWindow(
                                to: CellSpan(
                                    rowStart: active.rowCount - 1,
                                    rowEnd: active.rowCount - 1,
                                    colStart: 0,
                                    colEnd: active.columnCount - 1
                                ),
                                showFeedback: true
                            )
                        }
                    }
                }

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
                Button("Move Left") { model.moveFrontWindow(.left, showFeedback: true) }
                Button("Move Right") { model.moveFrontWindow(.right, showFeedback: true) }
                Button("Move Up") { model.moveFrontWindow(.up, showFeedback: true) }
                Button("Move Down") { model.moveFrontWindow(.down, showFeedback: true) }
                Divider()
                Button("Move to Next Display") {
                    model.moveFrontWindowToAdjacentDisplay(step: 1, showFeedback: true)
                }
                .disabled(model.displays.count < 2)
                Button("Move to Previous Display") {
                    model.moveFrontWindowToAdjacentDisplay(step: -1, showFeedback: true)
                }
                .disabled(model.displays.count < 2)
            }

            Menu("Expand Span") {
                Button("Expand Left") { model.expandFrontWindow(.left, showFeedback: true) }
                Button("Expand Right") { model.expandFrontWindow(.right, showFeedback: true) }
                Button("Expand Up") { model.expandFrontWindow(.up, showFeedback: true) }
                Button("Expand Down") { model.expandFrontWindow(.down, showFeedback: true) }
            }

            Menu("Shrink Span") {
                Button("Shrink from Right") { model.shrinkFrontWindow(.left, showFeedback: true) }
                Button("Shrink from Left") { model.shrinkFrontWindow(.right, showFeedback: true) }
                Button("Shrink from Bottom") { model.shrinkFrontWindow(.up, showFeedback: true) }
                Button("Shrink from Top") { model.shrinkFrontWindow(.down, showFeedback: true) }
            }
        }
        .disabled(!model.hasAccessibilityAccess)

        Button("Undo Last Snap") {
            model.undoLastSnap(showFeedback: true)
        }
        .disabled(!model.hasAccessibilityAccess)

        Divider()

        Toggle("Drag-to-Snap Overlay", isOn: $model.isDragToSnapEnabled)
            .disabled(!model.hasAccessibilityAccess)

        Toggle("Linked Window Resizing", isOn: $model.enableLinkedWindowResizing)
            .disabled(!model.hasAccessibilityAccess || model.lockGridLayout)

        Toggle("Lock Grid Layout", isOn: $model.lockGridLayout)
            .disabled(!model.hasAccessibilityAccess)

        Menu("Drag Trigger: \(model.dragTrigger.displayName)") {
            ForEach(DragTriggerModifier.allCases, id: \.self) { trigger in
                Button {
                    model.dragTrigger = trigger
                } label: {
                    if trigger == model.dragTrigger {
                        Label(trigger.displayName, systemImage: "checkmark")
                    } else {
                        Text(trigger.displayName)
                    }
                }
            }
        }

        if model.hasAccessibilityAccess && (model.isDragToSnapEnabled || (model.enableLinkedWindowResizing && !model.lockGridLayout)) {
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

    private func selectLayoutFromMenuBar(_ layout: GridCore.GridLayout) {
        guard model.hasUnsavedGridEditorChanges else {
            model.selectLayout(layout, scope: .activeWorkspace)
            return
        }

        let currentName = model.unsavedGridEditorLayoutName ?? "the current grid"
        Task { @MainActor in
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Unsaved Grid Editor Changes"
            alert.informativeText = "“\(currentName)” has unsaved edits in the Interactive Grid Editor. Switching to “\(layout.name)” will discard those unsaved changes."
            alert.addButton(withTitle: "Discard & Apply")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
            alert.window.level = .modalPanel
            if alert.runModal() == .alertFirstButtonReturn {
                model.selectLayout(layout, scope: .activeWorkspace)
            }
        }
    }
}
