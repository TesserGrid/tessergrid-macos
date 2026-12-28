import AppKit
import GridCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Bindable var model: AppModel
    var navigation: SettingsNavigationState

    @State private var manualBundleID: String = ""
    @State private var selectedDisplayID: String = ""
    @State private var selectedSpaceID: String = ""
    @State private var hasInitializedSpaceSelection: Bool = false
    @State private var transferStatusMessage: String?
    @State private var transferStatusIsError: Bool = false
    @State private var copiedBrewCommand: Bool = false
    @State private var showResetOptionsConfirmation: Bool = false
    @State private var pendingAssignedGridSelection: PendingAssignedGridSelection?
    @State private var assignedGridPickerResetToken: Int = 0
    @State private var cachedRunningApps: [(name: String, bundleID: String)] = []
    @State private var cachedAppNamesByBundleID: [String: String] = [:]
    @State private var cachedNeedingMissionControl: [Int] = []

    private struct PendingAssignedGridSelection {
        let layout: GridCore.GridLayout
        let display: DisplayInfo?
        let scope: LayoutAssignmentScope
    }

    var body: some View {
        Group {
            switch navigation.selectedTab {
            case .general:
                generalTab
            case .shortcuts:
                shortcutsTab
            case .grid:
                gridTab
            case .workspaces:
                workspacesTab
            case .excludedApps:
                excludedAppsTab
            case .about:
                aboutTab
            }
        }
        .frame(minWidth: 580, maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: navigation.selectedTab)
        .onAppear {
            syncDisplayAndSpaceSelection()
            refreshWorkspacesCaches()
        }
        .onChange(of: navigation.selectedTab) { _, newTab in
            if newTab == .grid || newTab == .workspaces {
                syncDisplayAndSpaceSelection()
                refreshWorkspacesCaches()
            }
        }
        .onChange(of: model.displays) { _, _ in
            syncDisplayAndSpaceSelection()
            refreshWorkspacesCaches()
        }
        .onChange(of: model.spaceManager.snapshot) { _, _ in
            syncDisplayAndSpaceSelection(refreshSpaces: false)
            refreshWorkspacesCaches()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshRunningAppsCache()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshRunningAppsCache()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if navigation.selectedTab == .workspaces {
                refreshWorkspacesCaches()
            }
        }
        .onChange(of: navigation.recordingAction) { _, _ in
            model.setHotkeysPaused(navigation.isRecordingAnyShortcut)
        }
        .onChange(of: navigation.recordingWorkspaceID) { _, _ in
            model.setHotkeysPaused(navigation.isRecordingAnyShortcut)
        }
        .onChange(of: navigation.recordingSpaceID) { _, _ in
            model.setHotkeysPaused(navigation.isRecordingAnyShortcut)
        }
        .onDisappear {
            navigation.clearRecording()
            model.setHotkeysPaused(false)
        }
        .alert("Reset All Options to Defaults?", isPresented: $showResetOptionsConfirmation) {
            Button("Reset Options", role: .destructive) {
                navigation.clearRecording()
                model.resetAllSettingsToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This resets General preferences, Drag-to-Snap & Resizing options, Launch at Login, keyboard shortcuts, and excluded apps to their defaults. Your custom grids will not be affected.")
        }
        .alert(
            "Unsaved Grid Editor Changes",
            isPresented: Binding(
                get: { pendingAssignedGridSelection != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingAssignedGridSelection = nil
                        assignedGridPickerResetToken &+= 1
                    }
                }
            ),
            presenting: pendingAssignedGridSelection
        ) { pending in
            Button("Discard & Apply", role: .destructive) {
                model.selectLayout(pending.layout, for: pending.display, scope: pending.scope)
                pendingAssignedGridSelection = nil
                assignedGridPickerResetToken &+= 1
            }
            Button("Cancel", role: .cancel) {
                pendingAssignedGridSelection = nil
                assignedGridPickerResetToken &+= 1
            }
        } message: { pending in
            let currentName = model.unsavedGridEditorLayoutName ?? "the current grid"
            Text("“\(currentName)” has unsaved edits in the Interactive Grid Editor. Applying “\(pending.layout.name)” will discard those unsaved changes.")
        }
    }

    private func syncDisplayAndSpaceSelection(refreshSpaces: Bool = true) {
        if refreshSpaces {
            model.spaceManager.refresh()
        }
        model.refreshCachedActiveDisplay()
        let displays = model.displays
        if selectedDisplayID.isEmpty || !displays.contains(where: { $0.id == selectedDisplayID }) {
            selectedDisplayID = model.activeDisplayID
            selectedSpaceID = model.defaultSelectedSpaceID(forDisplayID: selectedDisplayID)
            hasInitializedSpaceSelection = true
            return
        }
        let validSpaceIDs = Set(model.userSpaces(forDisplayID: selectedDisplayID).map(\.id))
        if !hasInitializedSpaceSelection {
            selectedSpaceID = model.defaultSelectedSpaceID(forDisplayID: selectedDisplayID)
            hasInitializedSpaceSelection = true
        } else if !selectedSpaceID.isEmpty && !validSpaceIDs.contains(selectedSpaceID) {
            selectedSpaceID = model.defaultSelectedSpaceID(forDisplayID: selectedDisplayID)
        }
    }

    // MARK: - General Tab

    private var generalTab: some View {
        Form {
            Section("Permissions") {
                HStack(spacing: 12) {
                    Image(systemName: model.hasAccessibilityAccess ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(model.hasAccessibilityAccess ? .green : .orange)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.hasAccessibilityAccess ? "Accessibility Permission Granted" : "Accessibility Permission Needed")
                            .fontWeight(.medium)
                        Text(
                            model.hasAccessibilityAccess
                                ? "TesserGrid can monitor drags, resize linked windows, and snap windows across displays."
                                : "Grant Accessibility access in System Settings to enable window snapping."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !model.hasAccessibilityAccess {
                        Button("Grant Access…") {
                            model.requestAccessibilityAccess()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Drag-to-Snap & Resizing") {
                Toggle("Enable Drag-to-Snap Overlay", isOn: $model.isDragToSnapEnabled)

                Picker("Activation Key", selection: $model.dragTrigger) {
                    ForEach(DragTriggerModifier.allCases, id: \.self) { trigger in
                        Text(trigger.displayName).tag(trigger)
                    }
                }

                Picker("Sweep-Span Key", selection: $model.sweepModifier) {
                    ForEach(SweepModifier.allCases, id: \.self) { modifier in
                        Text(modifier.displayName).tag(modifier)
                    }
                }
                .help("Hold this key while dragging with the snap overlay open to sweep across multiple tiles.")

                Toggle("Auto-Span Across Dividers & Corners", isOn: $model.enableDividerAutoSpan)

                if model.enableDividerAutoSpan {
                    HStack {
                        Text("Divider Span Sensitivity")
                            .accessibilityHidden(true)
                        Spacer()
                        Slider(value: $model.dividerSpanThreshold, in: 8...48, step: 2) {
                            Text("Divider Span Sensitivity")
                        }
                        .labelsHidden()
                        .accessibilityValue("\(Int(model.dividerSpanThreshold)) points")
                        .frame(width: 180)
                        Text("\(Int(model.dividerSpanThreshold)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                }

                Toggle("Linked Window Resizing", isOn: $model.enableLinkedWindowResizing)
                    .disabled(model.lockGridLayout)
                    .help("Resizing an interior edge of a snapped window automatically realigns neighboring snapped windows.")

                Toggle("Lock Grid Layout", isOn: $model.lockGridLayout)
                    .help("Blocks window resizes and drags from altering grid dividers outside the Grid Editor.")

                if model.lockGridLayout {
                    Text("Grid dividers are locked. Drag-to-snap and sweeping continue to work, while linked window resizing is paused.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Startup") {
                Toggle("Launch TesserGrid at Login", isOn: $model.launchAtLogin)

                if let error = model.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Updates") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")")
                            .fontWeight(.medium)
                        updateStatusLabel
                    }

                    Spacer()

                    Button {
                        model.checkForUpdates(presentAlert: false)
                    } label: {
                        if model.updateChecker.isBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Check Now")
                        }
                    }
                    .accessibilityLabel(model.updateChecker.isBusy ? "Checking for updates" : "Check Now")
                    .disabled(model.updateChecker.isBusy)
                }

                if case .downloading(_, let progress, _, _) = model.updateChecker.status {
                    if let progress {
                        ProgressView(value: progress)
                            .accessibilityLabel("Update download progress")
                            .accessibilityValue("\(Int((progress * 100).rounded())) percent")
                    } else {
                        ProgressView()
                            .accessibilityLabel("Downloading update")
                    }
                } else if case .installing = model.updateChecker.status {
                    ProgressView()
                        .accessibilityLabel("Installing update")
                } else if case .relaunching = model.updateChecker.status {
                    ProgressView()
                        .accessibilityLabel("Relaunching TesserGrid")
                } else if case .available(let release) = model.updateChecker.status {
                    HStack(spacing: 8) {
                        if release.canInstallDirectly && model.updateChecker.canInstallInPlace {
                            Button("Install & Relaunch") {
                                model.installAvailableUpdate(presentErrorAlert: true)
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Release Notes") {
                                model.updateChecker.openReleasePage()
                            }
                        } else {
                            Button("Open Release Page") {
                                model.updateChecker.openReleasePage()
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        Button(copiedBrewCommand ? "Copied!" : "Copy brew upgrade") {
                            model.updateChecker.copyBrewUpgradeCommand()
                            copiedBrewCommand = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(2))
                                copiedBrewCommand = false
                            }
                        }
                    }
                }
            }

            Section("Reset") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset All Options to Defaults")
                            .fontWeight(.medium)
                        Text("Restore General preferences, Drag-to-Snap options, shortcuts, and excluded apps to defaults.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Reset Options…", role: .destructive) {
                        showResetOptionsConfirmation = true
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var updateStatusLabel: some View {
        switch model.updateChecker.status {
        case .idle:
            Text("Check GitHub Releases on demand — no background tracking.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .checking:
            Text("Checking GitHub Releases…")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .upToDate(let current):
            Text("You're up to date (v\(current)).")
                .font(.caption)
                .foregroundStyle(.green)
        case .available(let release):
            Text("Update available: \(release.tagName) • Ready to install or update via Homebrew.")
                .font(.caption)
                .foregroundStyle(.orange)
        case .downloading:
            Text(UpdateChecker.progressMessage(for: model.updateChecker.status))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .installing:
            Text(UpdateChecker.progressMessage(for: model.updateChecker.status))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .relaunching:
            Text(UpdateChecker.progressMessage(for: model.updateChecker.status))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text("Update failed: \(message)")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    // MARK: - Shortcuts Tab

    private var shortcutsTab: some View {
        VStack(spacing: 0) {
            Form {
                if !model.failedShortcutActions.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                            Text("Some shortcuts could not be registered because macOS or another app is already using them. Record a different key combination to resolve conflicts.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                ForEach(ShortcutCategory.allCases) { category in
                    Section(category.rawValue) {
                        ForEach(category.actions) { action in
                            HStack(spacing: 8) {
                                Text(action.title)
                                Spacer()
                                if model.failedShortcutActions.contains(action) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .help("This shortcut conflicts with macOS or another application and could not be registered.")
                                        .accessibilityLabel("Shortcut conflict warning")
                                }
                                ShortcutRecorderButton(
                                    actionTitle: action.title,
                                    binding: model.shortcutBinding(for: action),
                                    isRecording: navigation.recordingAction == action,
                                    onStartRecording: {
                                        navigation.recordingWorkspaceID = nil
                                        navigation.recordingSpaceID = nil
                                        navigation.recordingAction = action
                                    },
                                    onStopRecording: {
                                        if navigation.recordingAction == action {
                                            navigation.recordingAction = nil
                                        }
                                    },
                                    onSelect: { newBinding in
                                        model.setShortcut(newBinding, for: action)
                                    }
                                )
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text("Click any shortcut to record • Press Esc to cancel • Delete to clear")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Defaults") {
                    model.resetShortcutsToDefaults()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }

    // MARK: - Grid & Spacing Tab

    private var gridTab: some View {
        let displays = model.displays
        let targetDisplay = displays.first(where: { $0.id == selectedDisplayID }) ?? model.activeDisplay
        let targetDisplayID = targetDisplay?.id ?? model.activeDisplayID
        let spaces = model.userSpaces(forDisplayID: targetDisplayID)
        let activeSpaceID = model.activeSpaceID(forDisplayID: targetDisplayID)
        let effectiveSpaceID: String? = (!selectedSpaceID.isEmpty && spaces.contains(where: { $0.id == selectedSpaceID }))
            ? selectedSpaceID
            : nil
        let assignmentScope: LayoutAssignmentScope = effectiveSpaceID.map { .workspace(spaceID: $0) } ?? .displayDefault
        let layout = model.layout(forDisplayID: targetDisplayID, spaceID: effectiveSpaceID)
        let hasWorkspaceOverride = model.hasExplicitWorkspaceLayout(forDisplayID: targetDisplayID, spaceID: effectiveSpaceID)
        let defaultLayouts = model.defaultLayouts
        let customLayouts = model.customLayouts

        return Form {
            Section("Display, Workspace & Preset") {
                if displays.count > 1 {
                    Picker("Monitor", selection: Binding(
                        get: { targetDisplayID },
                        set: { newDisplayID in
                            model.spaceManager.refresh()
                            selectedDisplayID = newDisplayID
                            selectedSpaceID = model.defaultSelectedSpaceID(forDisplayID: newDisplayID)
                        }
                    )) {
                        ForEach(displays) { display in
                            Text(display.disambiguatedName(in: displays)).tag(display.id)
                        }
                    }
                } else if let onlyDisplay = targetDisplay {
                    LabeledContent("Monitor", value: onlyDisplay.localizedName)
                }

                if !spaces.isEmpty {
                    Picker("Workspace", selection: Binding(
                        get: { effectiveSpaceID ?? "" },
                        set: { selectedSpaceID = $0 }
                    )) {
                        Text("All Workspaces (Monitor Default)").tag("")
                        ForEach(spaces) { space in
                            let isCurrent = space.id == activeSpaceID
                            let hasCustom = model.hasExplicitWorkspaceLayout(forDisplayID: targetDisplayID, spaceID: space.id)
                            let labelName = model.displayName(for: space)
                            let suffix = [
                                labelName != space.displayName ? space.displayName : nil,
                                isCurrent ? "Active" : nil,
                                hasCustom ? "Custom" : nil
                            ].compactMap { $0 }.joined(separator: " • ")
                            Text(suffix.isEmpty ? labelName : "\(labelName) (\(suffix))")
                                .tag(space.id)
                        }
                    }
                    .id(targetDisplayID)
                }

                Picker("Assigned Grid", selection: Binding(
                    get: { layout.id },
                    set: { newID in
                        guard newID != layout.id,
                              let found = model.layouts.first(where: { $0.id == newID }) else {
                            return
                        }
                        if model.hasUnsavedGridEditorChanges {
                            pendingAssignedGridSelection = PendingAssignedGridSelection(
                                layout: found,
                                display: targetDisplay,
                                scope: assignmentScope
                            )
                            assignedGridPickerResetToken &+= 1
                        } else {
                            model.selectLayout(found, for: targetDisplay, scope: assignmentScope)
                        }
                    }
                )) {
                    if !defaultLayouts.isEmpty {
                        Section("Default") {
                            ForEach(defaultLayouts) { preset in
                                Text("\(preset.name) (\(preset.summaryLabel))")
                                    .tag(preset.id)
                            }
                        }
                    }
                    if !customLayouts.isEmpty {
                        Section("Custom") {
                            ForEach(customLayouts) { preset in
                                Text("\(preset.name) (\(preset.summaryLabel))")
                                    .tag(preset.id)
                            }
                        }
                    }
                }
                .id("\(targetDisplayID)::\(effectiveSpaceID ?? "default")::\(assignedGridPickerResetToken)")

                if let effectiveSpaceID {
                    HStack {
                        Text(
                            hasWorkspaceOverride
                                ? "Using a custom grid for this workspace."
                                : "Inheriting this monitor's default grid."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Spacer()

                        if hasWorkspaceOverride {
                            Button("Use Monitor Default") {
                                model.clearWorkspaceAssignment(for: targetDisplay, spaceID: effectiveSpaceID)
                            }
                            .controlSize(.small)
                        }
                    }
                }

                if model.unusedWorkspaceAssignmentCount > 0 {
                    HStack {
                        Text("\(model.unusedWorkspaceAssignmentCount) saved override(s) belong to removed Spaces.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear Unused Overrides") {
                            _ = model.pruneUnusedWorkspaceAssignments()
                        }
                        .controlSize(.small)
                    }
                }

                GridMiniPreview(layout: layout)
                    .frame(height: 132)
                    .padding(.vertical, 4)

                HStack {
                    Spacer()
                    Button {
                        model.openGridEditor(for: targetDisplay, scope: assignmentScope)
                    } label: {
                        Label("Open Interactive Grid Editor…", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Section {
                HStack {
                    Text("Window Gap")
                        .accessibilityHidden(true)
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { layout.cellGap },
                            set: { model.setWindowGap($0, for: targetDisplay, scope: assignmentScope) }
                        ),
                        in: 0...48,
                        step: 2
                    ) {
                        Text("Window Gap")
                    }
                    .labelsHidden()
                    .accessibilityValue("\(Int(layout.cellGap)) points")
                    .frame(width: 190)
                    Text("\(Int(layout.cellGap)) pt")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                        .accessibilityHidden(true)
                }

                HStack {
                    Text("Screen Margin")
                        .accessibilityHidden(true)
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { layout.outerMargin },
                            set: { model.setOuterMargin($0, for: targetDisplay, scope: assignmentScope) }
                        ),
                        in: 0...48,
                        step: 2
                    ) {
                        Text("Screen Margin")
                    }
                    .labelsHidden()
                    .accessibilityValue("\(Int(layout.outerMargin)) points")
                    .frame(width: 190)
                    Text("\(Int(layout.outerMargin)) pt")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            } header: {
                Text("Spacing")
            } footer: {
                Text("Window Gap and Screen Margin are saved per grid preset (“\(layout.name)”) and apply to every monitor or workspace using it.")
            }

            Section {
                HStack(spacing: 10) {
                    Button {
                        exportLayoutsWithPanel()
                    } label: {
                        Label("Export Layouts…", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        importLayoutsWithPanel()
                    } label: {
                        Label("Import Layouts…", systemImage: "square.and.arrow.down")
                    }

                    Spacer()
                }

                if let message = transferStatusMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(transferStatusIsError ? .red : .secondary)
                }
            } header: {
                Text("Backup & Sync")
            } footer: {
                Text("Export or import custom grids as JSON to back up or share layouts across your Macs.")
            }
        }
        .formStyle(.grouped)
    }

    private func exportLayoutsWithPanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "TesserGrid-Layouts.json"
        panel.title = "Export TesserGrid Layouts"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportLayouts(to: url)
            transferStatusIsError = false
            transferStatusMessage = "Exported \(model.layouts.count) layout(s) to \(url.lastPathComponent)."
        } catch {
            transferStatusIsError = true
            transferStatusMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importLayoutsWithPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Import TesserGrid Layouts"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let count = try model.importLayouts(from: url)
            transferStatusIsError = false
            transferStatusMessage = "Imported \(count) layout(s) from \(url.lastPathComponent)."
        } catch {
            transferStatusIsError = true
            transferStatusMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Workspaces Tab (App Workspaces + Desktops)

    private var workspacesTab: some View {
        let displays = model.displays
        let targetDisplay = displays.first(where: { $0.id == selectedDisplayID }) ?? model.activeDisplay
        let targetDisplayID = targetDisplay?.id ?? model.activeDisplayID
        let spaces = model.userSpaces(forDisplayID: targetDisplayID)
        let activeSpaceID = model.activeSpaceID(forDisplayID: targetDisplayID)
        let runningApps = cachedRunningApps
        let needingMissionControl = cachedNeedingMissionControl

        return Form {
            Section {
                Toggle("Show Active Workspace Name in Menu Bar", isOn: $model.showWorkspaceNameInMenuBar)
                    .help("Displays the active App Workspace or Desktop names (e.g. “Work · Docs” across multiple monitors) next to TesserGrid's menu bar icon.")
            } header: {
                Text("Menu Bar Indicator")
            }

            Section {
                if !model.failedWorkspaceShortcutIDs.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text("One or more workspace shortcuts conflicted with macOS or another app. Record a different key combination to resolve.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if model.logicalWorkspaces.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Create named app workspaces (like Work, Comms, or Personal) with a grid layout, optional assigned apps, and a 1-keystroke shortcut like ⌥W.")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Button {
                                _ = model.createLogicalWorkspace(
                                    name: "Work",
                                    symbolName: "briefcase.fill",
                                    layoutID: model.activeLayout.id,
                                    shortcut: ShortcutBinding(keyCode: 13, modifiers: ShortcutModifiers(option: true))
                                )
                            } label: {
                                Label("Add “Work” (⌥W)", systemImage: "briefcase.fill")
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                _ = model.createLogicalWorkspace(
                                    name: "Comms",
                                    symbolName: "bubble.left.and.bubble.right.fill",
                                    layoutID: model.activeLayout.id,
                                    shortcut: ShortcutBinding(keyCode: 8, modifiers: ShortcutModifiers(option: true))
                                )
                            } label: {
                                Label("Add “Comms” (⌥C)", systemImage: "bubble.left.and.bubble.right.fill")
                            }

                            Button {
                                _ = model.createLogicalWorkspace(name: "New Workspace")
                            } label: {
                                Label("Blank Workspace", systemImage: "plus")
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(model.logicalWorkspaces) { workspace in
                        logicalWorkspaceRow(workspace, runningApps: runningApps)
                    }

                    HStack {
                        Button {
                            _ = model.createLogicalWorkspace(
                                name: "Workspace \(model.logicalWorkspaces.count + 1)",
                                layoutID: model.activeLayout.id
                            )
                        } label: {
                            Label("New App Workspace", systemImage: "plus")
                        }

                        Spacer()

                        if model.activeLogicalWorkspace != nil {
                            Button("Clear Active") {
                                model.clearActiveLogicalWorkspace()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("App Workspaces")
            } footer: {
                Text("Activating an app workspace applies its grid layout and instantly raises its assigned apps (optionally hiding other apps) with zero macOS Space animation delay.")
            }

            Section {
                if displays.count > 1 {
                    HStack(spacing: 10) {
                        Text("Monitor")
                            .foregroundStyle(.primary)
                            .accessibilityHidden(true)
                        Picker("Monitor", selection: Binding(
                            get: { targetDisplayID },
                            set: { newDisplayID in
                                model.spaceManager.refresh()
                                selectedDisplayID = newDisplayID
                                refreshMissionControlCache(forDisplayID: newDisplayID)
                            }
                        )) {
                            ForEach(displays) { display in
                                Text(display.disambiguatedName(in: displays)).tag(display.id)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Spacer()
                    }
                }

                if !model.failedSpaceShortcutIDs.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text("One or more Desktop shortcuts conflicted with macOS or another app. Record a different key combination to resolve.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if spaces.isEmpty {
                    Text("No macOS Desktops detected.")
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) {
                        Text("Desktop")
                            .frame(width: 124, alignment: .leading)
                        Text("Custom Name")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Shortcut")
                            .frame(width: 164, alignment: .leading)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                    ForEach(spaces) { space in
                        let isCurrent = space.id == activeSpaceID
                        let hasConflict = model.failedSpaceShortcutIDs.contains(space.id)
                        HStack(spacing: 10) {
                            HStack(spacing: 5) {
                                Text(space.displayName)
                                    .fontWeight(isCurrent ? .semibold : .regular)
                                if isCurrent {
                                    Text("Active")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule().fill(Color.accentColor.opacity(0.14))
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(
                                                Color.accentColor.opacity(colorSchemeContrast == .increased ? 0.75 : 0.25),
                                                lineWidth: 0.75
                                            )
                                        )
                                }
                            }
                            .frame(width: 124, alignment: .leading)

                            HStack(spacing: 6) {
                                BufferedTextField(
                                    persistedText: model.customSpaceName(forSpaceID: space.id),
                                    prompt: "e.g. Work",
                                    accessibilityLabel: "Custom name for \(space.displayName)",
                                    onCommit: { newName in
                                        model.setCustomSpaceName(newName, forSpaceID: space.id)
                                    }
                                )

                                if !model.customSpaceName(forSpaceID: space.id).isEmpty {
                                    Button {
                                        model.setCustomSpaceName("", forSpaceID: space.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Reset to \(space.displayName)")
                                    .accessibilityLabel("Reset custom name for \(space.displayName)")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 6) {
                                if hasConflict {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .help("This shortcut conflicts with macOS or another application and could not be registered.")
                                        .accessibilityLabel("Shortcut conflict for \(model.displayName(for: space))")
                                }

                                ShortcutRecorderButton(
                                    actionTitle: model.displayName(for: space),
                                    binding: model.shortcutBinding(forSpaceID: space.id),
                                    isRecording: navigation.recordingSpaceID == space.id,
                                    onStartRecording: {
                                        navigation.recordingAction = nil
                                        navigation.recordingWorkspaceID = nil
                                        navigation.recordingSpaceID = space.id
                                    },
                                    onStopRecording: {
                                        if navigation.recordingSpaceID == space.id {
                                            navigation.recordingSpaceID = nil
                                        }
                                    },
                                    onSelect: { newBinding in
                                        model.setShortcut(newBinding, forSpaceID: space.id)
                                        refreshMissionControlCache(forDisplayID: targetDisplayID)
                                    }
                                )
                            }
                            .frame(width: 164, alignment: .leading)
                        }
                    }

                    if !needingMissionControl.isEmpty {
                        let numbersLabel = needingMissionControl.map { "Desktop \($0)" }.joined(separator: ", ")
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text("For direct 1-hop jumps across monitors, enable “Switch to \(numbersLabel)” in System Settings → Keyboard → Keyboard Shortcuts → Mission Control.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Button("Keyboard Shortcuts…") {
                                model.openMissionControlKeyboardShortcuts()
                            }
                            .controlSize(.small)
                        }
                        .padding(.top, 2)
                    }
                }
            } header: {
                Text("Desktops")
            } footer: {
                Text("Rename your macOS desktops and assign optional shortcuts to jump straight to them. Custom names replace “Desktop 1 / Desktop 2” across the Menu Bar, Drag-to-Snap HUD, Grid Editor, and Settings.")
            }
        }
        .formStyle(.grouped)
    }

    private func logicalWorkspaceRow(
        _ workspace: LogicalWorkspace,
        runningApps: [(name: String, bundleID: String)]
    ) -> some View {
        let isActive = model.activeLogicalWorkspace?.id == workspace.id
        let hasShortcutConflict = model.failedWorkspaceShortcutIDs.contains(workspace.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(LogicalWorkspace.recommendedSymbols, id: \.self) { symbol in
                        Button {
                            var updated = workspace
                            updated.symbolName = symbol
                            model.updateLogicalWorkspace(updated)
                        } label: {
                            Label(LogicalWorkspace.symbolDisplayName(for: symbol), systemImage: symbol)
                        }
                    }
                } label: {
                    Image(systemName: workspace.symbolName)
                        .frame(width: 24, height: 22)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 30)
                .help("Change workspace icon")
                .accessibilityLabel("Workspace icon for \(workspace.displayName): \(LogicalWorkspace.symbolDisplayName(for: workspace.symbolName))")

                BufferedTextField(
                    persistedText: workspace.name,
                    prompt: "Workspace Name",
                    accessibilityLabel: "Name for workspace \(workspace.displayName)",
                    onCommit: { newName in
                        var updated = workspace
                        updated.name = newName
                        model.updateLogicalWorkspace(updated)
                    }
                )
                .frame(minWidth: 120)

                Spacer()

                if isActive {
                    Label("Active", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .accessibilityLabel("\(workspace.displayName) is active")
                } else {
                    Button("Switch") {
                        model.activateLogicalWorkspace(id: workspace.id, showFeedback: true)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Switch to \(workspace.displayName)")
                }

                Button(role: .destructive) {
                    if navigation.recordingWorkspaceID == workspace.id {
                        navigation.recordingWorkspaceID = nil
                    }
                    model.deleteLogicalWorkspace(id: workspace.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete workspace \(workspace.displayName)")
                .accessibilityLabel("Delete workspace \(workspace.displayName)")
            }

            HStack(spacing: 12) {
                Picker("Grid", selection: Binding(
                    get: { workspace.layoutID?.uuidString ?? "" },
                    set: { newValue in
                        var updated = workspace
                        updated.layoutID = UUID(uuidString: newValue)
                        model.updateLogicalWorkspace(updated)
                    }
                )) {
                    Text("Keep Current Grid").tag("")
                    ForEach(model.layouts) { preset in
                        Text("\(preset.name) (\(preset.summaryLabel))").tag(preset.id.uuidString)
                    }
                }
                .frame(maxWidth: 260)
                .accessibilityLabel("Grid layout for \(workspace.displayName)")

                Spacer()

                if hasShortcutConflict {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help("Shortcut conflict with macOS or another app.")
                        .accessibilityLabel("Shortcut conflict for \(workspace.displayName)")
                }

                ShortcutRecorderButton(
                    actionTitle: workspace.displayName,
                    binding: workspace.shortcut,
                    isRecording: navigation.recordingWorkspaceID == workspace.id,
                    onStartRecording: {
                        navigation.recordingAction = nil
                        navigation.recordingSpaceID = nil
                        navigation.recordingWorkspaceID = workspace.id
                    },
                    onStopRecording: {
                        if navigation.recordingWorkspaceID == workspace.id {
                            navigation.recordingWorkspaceID = nil
                        }
                    },
                    onSelect: { newBinding in
                        model.setShortcut(newBinding, forWorkspaceID: workspace.id)
                    }
                )
            }

            HStack(spacing: 10) {
                Menu("Assign App…") {
                    let available = runningApps.filter { !workspace.assignedBundleIdentifiers.contains($0.bundleID) }
                    if available.isEmpty {
                        Text("All running apps already assigned")
                    } else {
                        ForEach(available, id: \.bundleID) { app in
                            Button(app.name) {
                                var updated = workspace
                                updated.assignedBundleIdentifiers.append(app.bundleID)
                                updated.assignedBundleIdentifiers.sort()
                                model.updateLogicalWorkspace(updated)
                            }
                        }
                    }
                }
                .controlSize(.small)
                .frame(width: 125)
                .accessibilityLabel("Assign app to \(workspace.displayName)")

                if !workspace.assignedBundleIdentifiers.isEmpty {
                    Toggle("Hide other apps on switch", isOn: Binding(
                        get: { workspace.hideOtherApps },
                        set: { newValue in
                            var updated = workspace
                            updated.hideOtherApps = newValue
                            model.updateLogicalWorkspace(updated)
                        }
                    ))
                    .controlSize(.small)
                    .font(.caption)
                    .accessibilityLabel("Hide other apps when switching to \(workspace.displayName)")
                } else {
                    Text("Layout-only workspace (no apps pinned)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !workspace.assignedBundleIdentifiers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(workspace.assignedBundleIdentifiers, id: \.self) { bundleID in
                            let appTitle = resolvedAppName(forBundleID: bundleID)
                            HStack(spacing: 2) {
                                Text(appTitle)
                                    .font(.caption)
                                Button {
                                    var updated = workspace
                                    updated.assignedBundleIdentifiers.removeAll { $0 == bundleID }
                                    model.updateLogicalWorkspace(updated)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(4)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(appTitle) from \(workspace.displayName)")
                            }
                            .padding(.leading, 8)
                            .padding(.trailing, 4)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        Color.primary.opacity(colorSchemeContrast == .increased ? 0.5 : 0.14),
                                        lineWidth: 0.75
                                    )
                            )
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func refreshWorkspacesCaches() {
        refreshRunningAppsCache()
        let targetID = selectedDisplayID.isEmpty ? model.activeDisplayID : selectedDisplayID
        refreshMissionControlCache(forDisplayID: targetID)
    }

    private func refreshRunningAppsCache() {
        let ownBundle = Bundle.main.bundleIdentifier
        let list = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (name: String, bundleID: String)? in
                guard let bundleID = app.bundleIdentifier, bundleID != ownBundle else { return nil }
                return (app.localizedName ?? bundleID, bundleID)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        cachedRunningApps = list
        var map: [String: String] = [:]
        for item in list {
            map[item.bundleID] = item.name
        }
        cachedAppNamesByBundleID = map
    }

    private func refreshMissionControlCache(forDisplayID displayID: String) {
        let spaces = model.userSpaces(forDisplayID: displayID)
        cachedNeedingMissionControl = model.desktopNumbersNeedingMissionControlShortcut(in: spaces)
    }

    private func resolvedAppName(forBundleID bundleID: String) -> String {
        if let running = cachedAppNamesByBundleID[bundleID] {
            return running
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return appURL.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }

    // MARK: - Excluded Apps Tab

    private var excludedAppsTab: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Menu("Add Running App…") {
                        let runningApps = runningExternalApps()
                        if runningApps.isEmpty {
                            Text("No other running apps found")
                        } else {
                            ForEach(runningApps, id: \.bundleID) { item in
                                Button(item.name) {
                                    model.addExcludedBundleID(item.bundleID)
                                }
                            }
                        }
                    }
                    .frame(width: 170)

                    TextField("or enter bundle ID (e.g. com.apple.Chess)", text: $manualBundleID)
                        .textFieldStyle(.roundedBorder)

                    Button("Add") {
                        model.addExcludedBundleID(manualBundleID)
                        manualBundleID = ""
                    }
                    .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("Ignore Applications")
            } footer: {
                Text("Excluded apps are skipped by drag-to-snap, linked resizing, and global keyboard shortcuts.")
            }

            Section("Excluded Bundle Identifiers") {
                if model.excludedBundleIdentifierList.isEmpty {
                    Text("No excluded apps.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.excludedBundleIdentifierList, id: \.self) { bundleID in
                        HStack {
                            Text(bundleID)
                                .font(.system(.body, design: .monospaced))
                            Spacer()
                            Button(role: .destructive) {
                                model.removeExcludedBundleID(bundleID)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(bundleID)")
                            .help("Remove \(bundleID)")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func runningExternalApps() -> [(name: String, bundleID: String)] {
        let ownBundle = Bundle.main.bundleIdentifier
        let excluded = model.excludedBundleIDs
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let bundleID = app.bundleIdentifier,
                      bundleID != ownBundle,
                      !excluded.contains(bundleID) else {
                    return nil
                }
                return (app.localizedName ?? bundleID, bundleID)
            }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    // MARK: - About Tab

    private var appVersionLabel: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "Version \(shortVersion) (\(build))"
        }
        return "Version \(shortVersion)"
    }

    private var aboutTab: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 76, height: 76)
                        .accessibilityHidden(true)

                    VStack(spacing: 4) {
                        Text("TesserGrid")
                            .font(.title2.weight(.semibold))

                        Text(appVersionLabel)
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        Text("Native macOS menu bar window manager for regular and dynamic mosaic grids.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section("Links") {
                aboutLinkRow(
                    title: "Website",
                    displayURL: "tessergrid.app",
                    systemImage: "globe",
                    urlString: "https://tessergrid.app/"
                )
                aboutLinkRow(
                    title: "GitHub Repository",
                    displayURL: "TesserGrid/tessergrid-macos",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    urlString: "https://github.com/TesserGrid/tessergrid-macos"
                )
                aboutLinkRow(
                    title: "Release Notes",
                    displayURL: "GitHub Releases",
                    systemImage: "doc.text",
                    urlString: "https://github.com/TesserGrid/tessergrid-macos/releases"
                )
                aboutLinkRow(
                    title: "Report an Issue",
                    displayURL: "GitHub Issues",
                    systemImage: "exclamationmark.bubble",
                    urlString: "https://github.com/TesserGrid/tessergrid-macos/issues"
                )
                aboutLinkRow(
                    title: "Homebrew Tap",
                    displayURL: "TesserGrid/homebrew-tap",
                    systemImage: "shippingbox",
                    urlString: "https://github.com/TesserGrid/homebrew-tap"
                )
            }

            Section("Information & Legal") {
                LabeledContent("License") {
                    if let licenseURL = URL(string: "https://github.com/TesserGrid/tessergrid-macos/blob/main/LICENSE") {
                        Link(destination: licenseURL) {
                            HStack(spacing: 4) {
                                Text("GNU General Public License v3.0 (GPL-3.0)")
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("GNU General Public License v3.0 (GPL-3.0), opens license on GitHub")
                    } else {
                        Text("GNU General Public License v3.0 (GPL-3.0)")
                    }
                }

                LabeledContent("Compatibility", value: "macOS 15.0+ • Universal Apple Silicon & Intel")

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Software Updates")
                        updateStatusLabel
                    }

                    Spacer()

                    if case .available(let release) = model.updateChecker.status,
                       release.canInstallDirectly && model.updateChecker.canInstallInPlace {
                        Button("Install \(release.tagName)…") {
                            model.installAvailableUpdate(presentErrorAlert: true)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Check for Updates…") {
                            model.checkForUpdates(presentAlert: true)
                        }
                        .disabled(model.updateChecker.isBusy)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func aboutLinkRow(
        title: String,
        displayURL: String,
        systemImage: String,
        urlString: String
    ) -> some View {
        if let url = URL(string: urlString) {
            LabeledContent {
                Link(destination: url) {
                    HStack(spacing: 4) {
                        Text(displayURL)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("\(title), opens \(displayURL)")
            } label: {
                Label(title, systemImage: systemImage)
            }
        }
    }
}

/// Buffers text edits locally so users can type spaces naturally and commits on submit or focus loss.
private struct BufferedTextField: View {
    let persistedText: String
    let prompt: String
    let accessibilityLabel: String
    let onCommit: (String) -> Void

    @State private var draft: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $draft, prompt: Text(prompt))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .accessibilityLabel(accessibilityLabel)
            .onAppear {
                draft = persistedText
            }
            .onChange(of: persistedText) { _, newValue in
                if !isFocused && draft != newValue {
                    draft = newValue
                }
            }
            .onSubmit {
                commitIfNeeded()
            }
            .onChange(of: isFocused) { _, focused in
                if !focused {
                    commitIfNeeded()
                }
            }
    }

    private func commitIfNeeded() {
        if draft != persistedText {
            onCommit(draft)
        }
    }
}

/// Live miniature grid diagram rendered inside the Grid & Spacing settings tab.
private struct GridMiniPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let layout: GridCore.GridLayout
    private let theme = SystemThemeObserver.shared

    private var accentColor: Color {
        theme.accentColor
    }

    var body: some View {
        GeometryReader { geometry in
            let scaledLayout = GridCore.GridLayout(
                id: layout.id,
                name: layout.name,
                columnDividers: layout.columnDividers,
                rowDividers: layout.rowDividers,
                outerMargin: min(10, layout.outerMargin * 0.35),
                cellGap: min(8, layout.cellGap * 0.35),
                minTrackFraction: layout.minTrackFraction,
                mosaicRoot: layout.mosaicRoot
            )
            let container = CGRect(origin: .zero, size: geometry.size)
            let tiles = FrameCalculator.tiles(for: scaledLayout, in: container)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )

                ForEach(tiles) { tile in
                    let isFirst = tile.displayIndex == 1
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isFirst ? accentColor.opacity(0.28) : accentColor.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(
                                    isFirst ? accentColor : accentColor.opacity(0.42),
                                    lineWidth: isFirst ? 1.5 : 1
                                )
                        )
                        .frame(width: tile.rect.width, height: tile.rect.height)
                        .position(x: tile.rect.midX, y: tile.rect.midY)
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: layout)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Grid preview: \(layout.name), \(layout.summaryLabel)")
    }
}
