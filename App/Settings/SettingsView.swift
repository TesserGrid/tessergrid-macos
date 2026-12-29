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
    @State private var manualRuleBundleID: String = ""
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
            case .appRules:
                appRulesTab
            case .excludedApps:
                excludedAppsTab
            case .about:
                aboutTab
            }
        }
        .frame(minWidth: 660, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: navigation.selectedTab)
        .onAppear {
            syncDisplayAndSpaceSelection()
            refreshWorkspacesCaches()
        }
        .onChange(of: navigation.selectedTab) { _, newTab in
            if newTab == .grid || newTab == .workspaces || newTab == .appRules || newTab == .excludedApps {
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
        .onChange(of: navigation.recordingWorkspaceMoveID) { _, _ in
            model.setHotkeysPaused(navigation.isRecordingAnyShortcut)
        }
        .onChange(of: navigation.recordingSpaceID) { _, _ in
            model.setHotkeysPaused(navigation.isRecordingAnyShortcut)
        }
        .onChange(of: navigation.recordingSpaceMoveID) { _, _ in
            model.setHotkeysPaused(navigation.isRecordingAnyShortcut)
        }
        .onDisappear {
            navigation.clearRecording()
            model.setHotkeysPaused(false)
            model.flushPendingPersist()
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
            let currentName = model.unsavedGridEditorLayoutName
                ?? String(localized: "the current grid", comment: "Fallback grid name in unsaved changes alert")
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
                        Text(
                            model.hasAccessibilityAccess
                                ? String(localized: "Accessibility Permission Granted", comment: "Status title in Settings > General")
                                : String(localized: "Accessibility Permission Needed", comment: "Warning title in Settings > General")
                        )
                        .fontWeight(.medium)
                        Text(
                            model.hasAccessibilityAccess
                                ? String(localized: "TesserGrid can monitor drags, resize linked windows, and snap windows across displays.", comment: "Status subtitle when Accessibility permission is granted")
                                : String(localized: "Grant Accessibility access in System Settings to enable window snapping.", comment: "Status subtitle when Accessibility permission is missing")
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
                Toggle("Pause TesserGrid", isOn: $model.isPaused)
                    .help("Temporarily suspends drag-to-snap, linked resizing, and global shortcuts (except Pause / Resume).")

                Toggle("Enable Drag-to-Snap Overlay", isOn: $model.isDragToSnapEnabled)
                    .disabled(model.isPaused)

                Picker("Activation Key", selection: $model.dragTrigger) {
                    ForEach(DragTriggerModifier.allCases, id: \.self) { trigger in
                        Text(trigger.localizedDisplayName).tag(trigger)
                    }
                }
                .disabled(!model.isDragToSnapEnabled || model.isPaused)

                if model.dragTrigger == .none {
                    HStack {
                        Text("Overlay Activation Delay")
                            .accessibilityHidden(true)
                        Spacer()
                        Slider(
                            value: Binding(
                                get: { Double(model.dragActivationDelayMs) },
                                set: { model.setDragActivationDelayMs(Int($0.rounded()), deferPersist: true) }
                            ),
                            in: 0...500,
                            step: 25,
                            onEditingChanged: { editing in
                                if !editing {
                                    model.flushPendingPersist()
                                }
                            }
                        ) {
                            Text("Overlay Activation Delay")
                        }
                        .labelsHidden()
                        .accessibilityValue("\(model.dragActivationDelayMs) milliseconds")
                        .frame(width: 180)
                        Text("\(model.dragActivationDelayMs) ms")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                    .disabled(!model.isDragToSnapEnabled || model.isPaused)
                    .help("Wait before showing the grid overlay on unmodified drags so quick drags aren't interrupted.")
                }

                Toggle("Drag-to-Edge Snapping", isOn: $model.enableEdgeSnapping)
                    .disabled(!model.isDragToSnapEnabled || model.isPaused)
                    .help("Drag a window to the top screen edge to reveal the grid overlay, or to the left/right edges to snap to halves without holding a modifier key.")

                Picker("Sweep-Span Key", selection: $model.sweepModifier) {
                    ForEach(SweepModifier.allCases, id: \.self) { modifier in
                        Text(modifier.localizedDisplayName).tag(modifier)
                    }
                }
                .disabled(!model.isDragToSnapEnabled || model.isPaused)
                .help("Hold this key while dragging with the snap overlay open to sweep across multiple tiles.")

                Toggle("Auto-Span Across Dividers & Corners", isOn: $model.enableDividerAutoSpan)
                    .disabled(!model.isDragToSnapEnabled || model.isPaused)

                if model.enableDividerAutoSpan {
                    HStack {
                        Text("Divider Span Sensitivity")
                            .accessibilityHidden(true)
                        Spacer()
                        Slider(
                            value: Binding(
                                get: { model.dividerSpanThreshold },
                                set: { model.setDividerSpanThreshold($0, deferPersist: true) }
                            ),
                            in: 8...48,
                            step: 2,
                            onEditingChanged: { editing in
                                if !editing {
                                    model.flushPendingPersist()
                                }
                            }
                        ) {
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
                    .disabled(!model.isDragToSnapEnabled || model.isPaused)
                }

                Toggle("Restore Original Window Size on Drag (Unsnap)", isOn: $model.restoreSizeOnUnsnap)
                    .help("Automatically restores a snapped window's pre-snap size when you drag it away normally.")

                Toggle("Automatically Tile Windows", isOn: $model.automaticTiling)
                    .help("Keep the current arrangement until a window opens, closes, minimizes, or returns. Then use the current grid, leaving tiles occupied by app rules alone.")
                Toggle("Auto-Realign Windows on Display / Dock Change", isOn: $model.autoRealignOnDisplayChange)
                    .help("Realigns tracked snapped windows automatically when screen resolution, monitor arrangement, or Dock visibility changes.")

                Toggle("Linked Window Resizing", isOn: $model.enableLinkedWindowResizing)
                    .disabled(model.lockGridLayout || model.isPaused)
                    .help("Resizing an interior edge of a snapped window automatically realigns neighboring snapped windows.")

                Toggle("Lock Grid Layout", isOn: $model.lockGridLayout)
                    .help("Blocks window resizes and drags from altering grid dividers outside the Grid Editor.")

                if model.lockGridLayout {
                    Text("Grid dividers are locked. Drag-to-snap and sweeping continue to work, while linked window resizing is paused.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Appearance & Feedback") {
                Toggle("Show Snap Flash & Toast HUDs", isOn: $model.showVisualFeedback)
                    .help("Displays brief snap zone flashes and Liquid Glass confirmation pills for keyboard actions.")

                HStack {
                    Text("Overlay Opacity")
                        .accessibilityHidden(true)
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { model.overlayOpacity },
                            set: { model.setOverlayOpacity($0, deferPersist: true) }
                        ),
                        in: 0.4...1.0,
                        step: 0.05,
                        onEditingChanged: { editing in
                            if !editing {
                                model.flushPendingPersist()
                            }
                        }
                    ) {
                        Text("Overlay Opacity")
                    }
                    .labelsHidden()
                    .accessibilityValue("\(Int((model.overlayOpacity * 100).rounded())) percent")
                    .frame(width: 180)
                    Text("\(Int((model.overlayOpacity * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                        .accessibilityHidden(true)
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
                Toggle("Check for Updates Automatically (Daily)", isOn: $model.checkForUpdatesAutomatically)
                    .help("Silently checks GitHub Releases at most once per day on launch without interrupting your work.")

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
                    .accessibilityLabel(
                        model.updateChecker.isBusy
                            ? String(localized: "Checking for updates", comment: "Accessibility label when update check is running")
                            : String(localized: "Check Now", comment: "Button to check for updates immediately")
                    )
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

                        Button(
                            copiedBrewCommand
                                ? String(localized: "Copied!", comment: "Transient confirmation after copying Homebrew command")
                                : String(localized: "Copy brew upgrade", comment: "Button copying Homebrew upgrade command")
                        ) {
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
                    Section(category.localizedTitle) {
                        ForEach(category.actions) { action in
                            HStack(spacing: 8) {
                                Text(action.localizedTitle)
                                Spacer()
                                if model.failedShortcutActions.contains(action) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .help("This shortcut conflicts with macOS or another application and could not be registered.")
                                        .accessibilityLabel("Shortcut conflict warning")
                                }
                                ShortcutRecorderButton(
                                    actionTitle: action.localizedTitle,
                                    binding: model.shortcutBinding(for: action),
                                    isRecording: navigation.recordingAction == action,
                                    onStartRecording: {
                                        navigation.clearRecording()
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
                                isCurrent ? String(localized: "Active", comment: "Badge showing the currently active Desktop or App Workspace") : nil,
                                hasCustom ? String(localized: "Custom", comment: "Badge indicating a custom workspace grid override") : nil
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
                                Text("\(preset.name) (\(preset.localizedSummaryLabel))")
                                    .tag(preset.id)
                            }
                        }
                    }
                    if !customLayouts.isEmpty {
                        Section("Custom") {
                            ForEach(customLayouts) { preset in
                                Text("\(preset.name) (\(preset.localizedSummaryLabel))")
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
                                ? String(localized: "Using a custom grid for this workspace.", comment: "Hint shown when a Space has a custom grid override")
                                : String(localized: "Inheriting this monitor's default grid.", comment: "Hint shown when a Space uses the monitor default grid")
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
                        Text("\(model.unusedWorkspaceAssignmentCount) saved overrides belong to removed Spaces.")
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
                            set: { model.setWindowGap($0, for: targetDisplay, scope: assignmentScope, deferPersist: true) }
                        ),
                        in: 0...48,
                        step: 2,
                        onEditingChanged: { editing in
                            if !editing {
                                model.flushPendingPersist()
                            }
                        }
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
                            set: { model.setOuterMargin($0, for: targetDisplay, scope: assignmentScope, deferPersist: true) }
                        ),
                        in: 0...48,
                        step: 2,
                        onEditingChanged: { editing in
                            if !editing {
                                model.flushPendingPersist()
                            }
                        }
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
        panel.title = String(localized: "Export TesserGrid Layouts", comment: "Save panel title for exporting layouts")
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportLayouts(to: url)
            transferStatusIsError = false
            let count = model.layouts.count
            let filename = url.lastPathComponent
            transferStatusMessage = String(localized: "Exported \(count) layouts to \(filename).", comment: "Status message after exporting layouts to JSON")
        } catch {
            transferStatusIsError = true
            transferStatusMessage = String(localized: "Export failed: \(error.localizedDescription)", comment: "Error message when exporting layouts fails")
        }
    }

    private func importLayoutsWithPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = String(localized: "Import TesserGrid Layouts", comment: "Open panel title for importing layouts")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let count = try model.importLayouts(from: url)
            transferStatusIsError = false
            let filename = url.lastPathComponent
            transferStatusMessage = String(localized: "Imported \(count) layouts from \(filename).", comment: "Status message after importing layouts from JSON")
        } catch {
            transferStatusIsError = true
            transferStatusMessage = String(localized: "Import failed: \(error.localizedDescription)", comment: "Error message when importing layouts fails")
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
                Toggle("Follow window when moving to another Desktop", isOn: $model.followWindowToDesktop)
                    .help("Automatically switches focus to the destination Desktop after moving a window there.")

                Toggle("Re-snap window to destination Desktop's grid", isOn: $model.realignWindowOnDesktopMove)
                    .help("Automatically aligns the moved window onto the destination Desktop's active grid layout.")
            } header: {
                Text("Moving Windows Between Desktops")
            }

            Section {
                if !model.failedWorkspaceShortcutIDs.isEmpty || !model.failedWorkspaceMoveShortcutIDs.isEmpty {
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
                                    name: String(localized: "Work", comment: "Default quick-start App Workspace name"),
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
                                    name: String(localized: "Comms", comment: "Default quick-start App Workspace name"),
                                    symbolName: "bubble.left.and.bubble.right.fill",
                                    layoutID: model.activeLayout.id,
                                    shortcut: ShortcutBinding(keyCode: 8, modifiers: ShortcutModifiers(option: true))
                                )
                            } label: {
                                Label("Add “Comms” (⌥C)", systemImage: "bubble.left.and.bubble.right.fill")
                            }

                            Button {
                                _ = model.createLogicalWorkspace(
                                    name: String(localized: "New Workspace", comment: "Default name for a blank App Workspace")
                                )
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
                            let nextIndex = model.logicalWorkspaces.count + 1
                            _ = model.createLogicalWorkspace(
                                name: String(localized: "Workspace \(nextIndex)", comment: "Default numbered App Workspace name"),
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

                if !model.failedSpaceShortcutIDs.isEmpty || !model.failedSpaceMoveShortcutIDs.isEmpty {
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
                            .frame(width: 112, alignment: .leading)
                        Text("Custom Name")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Switch")
                            .frame(width: 146, alignment: .leading)
                        Text("Move Window")
                            .frame(width: 146, alignment: .leading)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                    ForEach(spaces) { space in
                        let isCurrent = space.id == activeSpaceID
                        let hasSwitchConflict = model.failedSpaceShortcutIDs.contains(space.id)
                        let hasMoveConflict = model.failedSpaceMoveShortcutIDs.contains(space.id)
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
                            .frame(width: 112, alignment: .leading)

                            HStack(spacing: 6) {
                                BufferedTextField(
                                    persistedText: model.customSpaceName(forSpaceID: space.id),
                                    prompt: String(localized: "e.g. Work", comment: "Placeholder for custom Desktop name text field"),
                                    accessibilityLabel: String(localized: "Custom name for \(space.displayName)", comment: "Accessibility label for custom Desktop name field"),
                                    onBeginEditing: { navigation.clearRecording() },
                                    onCommit: { newName in
                                        model.setCustomSpaceName(newName, forSpaceID: space.id)
                                    }
                                )

                                if !model.customSpaceName(forSpaceID: space.id).isEmpty {
                                    Button {
                                        NSApp.keyWindow?.makeFirstResponder(nil)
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

                            HStack(spacing: 4) {
                                if hasSwitchConflict {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .help("This switch shortcut conflicts with macOS or another application and could not be registered.")
                                        .accessibilityLabel("Switch shortcut conflict for \(model.displayName(for: space))")
                                }

                                let spaceLabel = model.displayName(for: space)
                                ShortcutRecorderButton(
                                    actionTitle: String(localized: "Switch to \(spaceLabel)", comment: "Shortcut action description for switching to a Desktop"),
                                    binding: model.shortcutBinding(forSpaceID: space.id),
                                    isRecording: navigation.recordingSpaceID == space.id,
                                    onStartRecording: {
                                        navigation.clearRecording()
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
                            .frame(width: 146, alignment: .leading)

                            HStack(spacing: 4) {
                                if hasMoveConflict {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .help("This move-window shortcut conflicts with macOS or another application and could not be registered.")
                                        .accessibilityLabel("Move window shortcut conflict for \(model.displayName(for: space))")
                                }

                                let spaceLabel = model.displayName(for: space)
                                ShortcutRecorderButton(
                                    actionTitle: String(localized: "Move Window to \(spaceLabel)", comment: "Shortcut action description for moving focused window to a Desktop"),
                                    binding: model.moveShortcutBinding(forSpaceID: space.id),
                                    isRecording: navigation.recordingSpaceMoveID == space.id,
                                    onStartRecording: {
                                        navigation.clearRecording()
                                        navigation.recordingSpaceMoveID = space.id
                                    },
                                    onStopRecording: {
                                        if navigation.recordingSpaceMoveID == space.id {
                                            navigation.recordingSpaceMoveID = nil
                                        }
                                    },
                                    onSelect: { newBinding in
                                        model.setMoveShortcut(newBinding, forSpaceID: space.id)
                                        refreshMissionControlCache(forDisplayID: targetDisplayID)
                                    }
                                )
                            }
                            .frame(width: 146, alignment: .leading)
                        }
                    }

                    if !needingMissionControl.isEmpty {
                        let numbersLabel = needingMissionControl
                            .map { String(localized: "Desktop \($0)", comment: "Default macOS Space name with 1-based desktop number") }
                            .joined(separator: ", ")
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
        let hasMoveShortcutConflict = model.failedWorkspaceMoveShortcutIDs.contains(workspace.id)
        let workspaceName = workspace.localizedDisplayName
        let iconLabel = LogicalWorkspace.localizedSymbolDisplayName(for: workspace.symbolName)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(LogicalWorkspace.recommendedSymbols, id: \.self) { symbol in
                        Button {
                            var updated = workspace
                            updated.symbolName = symbol
                            model.updateLogicalWorkspace(updated)
                        } label: {
                            Label(LogicalWorkspace.localizedSymbolDisplayName(for: symbol), systemImage: symbol)
                        }
                    }
                } label: {
                    Image(systemName: workspace.symbolName)
                        .frame(width: 24, height: 22)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 30)
                .help("Change workspace icon")
                .accessibilityLabel("Workspace icon for \(workspaceName): \(iconLabel)")

                BufferedTextField(
                    persistedText: workspace.name,
                    prompt: String(localized: "Workspace Name", comment: "Placeholder for App Workspace name field"),
                    accessibilityLabel: String(localized: "Name for workspace \(workspaceName)", comment: "Accessibility label for App Workspace name field"),
                    onBeginEditing: { navigation.clearRecording() },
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
                        .accessibilityLabel("\(workspaceName) is active")
                } else {
                    Button("Switch") {
                        model.activateLogicalWorkspace(id: workspace.id, showFeedback: true)
                    }
                    .controlSize(.small)
                    .disabled(model.isPaused)
                    .accessibilityLabel("Switch to \(workspaceName)")
                }

                Button(role: .destructive) {
                    if navigation.recordingWorkspaceID == workspace.id {
                        navigation.recordingWorkspaceID = nil
                    }
                    if navigation.recordingWorkspaceMoveID == workspace.id {
                        navigation.recordingWorkspaceMoveID = nil
                    }
                    model.deleteLogicalWorkspace(id: workspace.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete workspace \(workspaceName)")
                .accessibilityLabel("Delete workspace \(workspaceName)")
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
                        Text("\(preset.name) (\(preset.localizedSummaryLabel))").tag(preset.id.uuidString)
                    }
                }
                .frame(maxWidth: 240)
                .accessibilityLabel("Grid layout for \(workspaceName)")

                Spacer()

                HStack(spacing: 6) {
                    Text("Switch:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if hasShortcutConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help("Switch shortcut conflict with macOS or another app.")
                            .accessibilityLabel("Switch shortcut conflict for \(workspaceName)")
                    }
                    ShortcutRecorderButton(
                        actionTitle: String(localized: "Switch to \(workspaceName)", comment: "Shortcut action description for switching to an App Workspace"),
                        binding: workspace.shortcut,
                        isRecording: navigation.recordingWorkspaceID == workspace.id,
                        onStartRecording: {
                            navigation.clearRecording()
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
                    Divider()
                    Button("Choose Application…") {
                        if let bundleID = pickApplicationBundleIdentifier(),
                           !workspace.assignedBundleIdentifiers.contains(bundleID) {
                            var updated = workspace
                            updated.assignedBundleIdentifiers.append(bundleID)
                            updated.assignedBundleIdentifiers.sort()
                            model.updateLogicalWorkspace(updated)
                        }
                    }
                }
                .controlSize(.small)
                .frame(width: 125)
                .accessibilityLabel("Assign app to \(workspaceName)")

                if !workspace.assignedBundleIdentifiers.isEmpty {
                    Toggle("Hide others", isOn: Binding(
                        get: { workspace.hideOtherApps },
                        set: { newValue in
                            var updated = workspace
                            updated.hideOtherApps = newValue
                            model.updateLogicalWorkspace(updated)
                        }
                    ))
                    .controlSize(.small)
                    .font(.caption)
                    .help("Hide other regular applications when switching to this workspace.")
                    .accessibilityLabel("Hide other apps when switching to \(workspaceName)")
                } else {
                    Text("Layout-only")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("Send App:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if hasMoveShortcutConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help("Send-app shortcut conflict with macOS or another app.")
                            .accessibilityLabel("Send app shortcut conflict for \(workspaceName)")
                    }
                    ShortcutRecorderButton(
                        actionTitle: String(localized: "Send App to \(workspaceName)", comment: "Shortcut action description for sending focused app to an App Workspace"),
                        binding: workspace.moveWindowShortcut,
                        isRecording: navigation.recordingWorkspaceMoveID == workspace.id,
                        onStartRecording: {
                            navigation.clearRecording()
                            navigation.recordingWorkspaceMoveID = workspace.id
                        },
                        onStopRecording: {
                            if navigation.recordingWorkspaceMoveID == workspace.id {
                                navigation.recordingWorkspaceMoveID = nil
                            }
                        },
                        onSelect: { newBinding in
                            model.setMoveWindowShortcut(newBinding, forWorkspaceID: workspace.id)
                        }
                    )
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
                                .accessibilityLabel("Remove \(appTitle) from \(workspaceName)")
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
        return AppBundleMetadataCache.shared.appName(forBundleID: bundleID)
    }

    // MARK: - App Rules Tab (Per-App Auto-Snap Rules)

    private var appRulesTab: some View {
        let displays = model.displays
        let runningApps = cachedRunningApps
        let maxTileCount = max(12, model.layouts.map(\.tileCount).max() ?? 12)

        return Form {
            Section {
                HStack(spacing: 10) {
                    Menu("Add Running App…") {
                        if runningApps.isEmpty {
                            Text("No other running apps found")
                        } else {
                            ForEach(runningApps, id: \.bundleID) { item in
                                Button(item.name) {
                                    _ = model.createWindowRule(bundleIdentifier: item.bundleID)
                                }
                            }
                        }
                    }
                    .frame(width: 165)

                    Button("Choose App…") {
                        if let bundleID = pickApplicationBundleIdentifier() {
                            _ = model.createWindowRule(bundleIdentifier: bundleID)
                        }
                    }

                    TextField("or enter bundle ID", text: $manualRuleBundleID)
                        .textFieldStyle(.roundedBorder)

                    Button("Add Rule") {
                        if model.createWindowRule(bundleIdentifier: manualRuleBundleID) != nil {
                            manualRuleBundleID = ""
                        }
                    }
                    .disabled(manualRuleBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("Auto-Snap on Launch or New Window")
            } footer: {
                Text("Automatically snaps newly opened windows of matching apps into a preferred tile without fighting manual repositions afterward.")
            }

            Section("Configured App Rules") {
                if model.windowRules.isEmpty {
                    Text("No auto-snap rules yet. Add an application above to snap its windows automatically.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.windowRules) { rule in
                        windowRuleRow(rule, displays: displays, maxTileCount: maxTileCount)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func windowRuleRow(
        _ rule: WindowRule,
        displays: [DisplayInfo],
        maxTileCount: Int
    ) -> some View {
        let appName = resolvedAppName(forBundleID: rule.bundleIdentifier)
        let appIcon = resolvedAppIcon(forBundleID: rule.bundleIdentifier)
        let isExcluded = model.excludedBundleIDs.contains(rule.bundleIdentifier)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { rule.isEnabled },
                    set: { newValue in
                        var updated = rule
                        updated.isEnabled = newValue
                        model.updateWindowRule(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Enable auto-snap rule for \(appName)")

                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(appName)
                        .fontWeight(.medium)
                    if appName != rule.bundleIdentifier {
                        Text(rule.bundleIdentifier)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if isExcluded {
                    Label("Excluded", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .help("This app is currently in Excluded Apps, which takes precedence over auto-snap rules.")
                }

                Button(role: .destructive) {
                    model.deleteWindowRule(id: rule.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete rule for \(appName)")
                .accessibilityLabel("Delete rule for \(appName)")
            }

            let tileUpperBound = min(max(maxTileCount, rule.tileIndex), WindowRule.maxTileIndex)
            let hasDisconnectedDisplay = rule.displayID.map { wanted in
                !displays.contains(where: { $0.id == wanted })
            } ?? false

            HStack(spacing: 10) {
                Picker("Tile", selection: Binding(
                    get: { rule.tileIndex },
                    set: { newIndex in
                        var updated = rule
                        updated.tileIndex = newIndex
                        model.updateWindowRule(updated)
                    }
                )) {
                    ForEach(1...tileUpperBound, id: \.self) { idx in
                        Text("Tile \(idx)").tag(idx)
                    }
                }
                .frame(width: 130)

                Picker("Grid", selection: Binding(
                    get: { rule.layoutID?.uuidString ?? "" },
                    set: { newID in
                        var updated = rule
                        updated.layoutID = UUID(uuidString: newID)
                        model.updateWindowRule(updated)
                    }
                )) {
                    Text("Active Grid").tag("")
                    ForEach(model.layouts) { preset in
                        Text("\(preset.name)").tag(preset.id.uuidString)
                    }
                }
                .frame(width: 175)

                if displays.count > 1 || rule.displayID != nil {
                    Picker("Monitor", selection: Binding(
                        get: { rule.displayID ?? "" },
                        set: { newDisplayID in
                            var updated = rule
                            updated.displayID = newDisplayID.isEmpty ? nil : newDisplayID
                            model.updateWindowRule(updated)
                        }
                    )) {
                        Text("Active Monitor").tag("")
                        ForEach(displays) { display in
                            Text(display.disambiguatedName(in: displays)).tag(display.id)
                        }
                        if hasDisconnectedDisplay, let savedDisplayID = rule.displayID {
                            Text("Disconnected Monitor").tag(savedDisplayID)
                        }
                    }
                    .frame(width: 165)
                }
            }
            .controlSize(.small)

            HStack(spacing: 8) {
                Text("Title Filter:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                BufferedTextField(
                    persistedText: rule.windowTitleContains ?? "",
                    prompt: String(localized: "Optional (matches any window if empty)", comment: "Placeholder for per-app window title filter"),
                    accessibilityLabel: String(localized: "Window title filter for \(appName)", comment: "Accessibility label for window title filter field"),
                    onCommit: { newFilter in
                        var updated = rule
                        let trimmed = newFilter.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.windowTitleContains = trimmed.isEmpty ? nil : trimmed
                        model.updateWindowRule(updated)
                    }
                )
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Excluded Apps Tab

    private var excludedAppsTab: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Menu("Add Running App…") {
                        let excluded = model.excludedBundleIDs
                        let runningApps = cachedRunningApps.filter { !excluded.contains($0.bundleID) }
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
                    .frame(width: 165)

                    Button("Choose App…") {
                        if let bundleID = pickApplicationBundleIdentifier() {
                            model.addExcludedBundleID(bundleID)
                        }
                    }

                    TextField("or enter bundle ID", text: $manualBundleID)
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

            Section("Excluded Applications") {
                if model.excludedBundleIdentifierList.isEmpty {
                    Text("No excluded apps.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.excludedBundleIdentifierList, id: \.self) { bundleID in
                        let appName = resolvedAppName(forBundleID: bundleID)
                        let appIcon = resolvedAppIcon(forBundleID: bundleID)
                        HStack(spacing: 10) {
                            Image(nsImage: appIcon)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: 24, height: 24)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 1) {
                                if appName != bundleID {
                                    Text(appName)
                                        .fontWeight(.medium)
                                    Text(bundleID)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(bundleID)
                                        .font(.system(.body, design: .monospaced))
                                }
                            }

                            Spacer()

                            Button(role: .destructive) {
                                model.removeExcludedBundleID(bundleID)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(appName)")
                            .help("Remove \(appName)")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func pickApplicationBundleIdentifier() -> String? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Application", comment: "Open panel title for choosing an application")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        guard panel.runModal() == .OK,
              let appURL = panel.url,
              let bundleID = Bundle(url: appURL)?.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else {
            return nil
        }
        return bundleID
    }

    private func resolvedAppIcon(forBundleID bundleID: String) -> NSImage {
        AppBundleMetadataCache.shared.appIcon(forBundleID: bundleID)
    }

    // MARK: - About Tab

    private var appVersionLabel: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return String(localized: "Version \(shortVersion) (\(build))", comment: "App version and build number in About tab")
        }
        return String(localized: "Version \(shortVersion)", comment: "App version in About tab")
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
                    title: String(localized: "Website", comment: "About tab link title"),
                    displayURL: "tessergrid.app",
                    systemImage: "globe",
                    urlString: "https://tessergrid.app/"
                )
                aboutLinkRow(
                    title: String(localized: "GitHub Repository", comment: "About tab link title"),
                    displayURL: "TesserGrid/tessergrid-macos",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    urlString: "https://github.com/TesserGrid/tessergrid-macos"
                )
                aboutLinkRow(
                    title: String(localized: "Release Notes", comment: "About tab link title"),
                    displayURL: "GitHub Releases",
                    systemImage: "doc.text",
                    urlString: "https://github.com/TesserGrid/tessergrid-macos/releases"
                )
                aboutLinkRow(
                    title: String(localized: "Report an Issue", comment: "About tab link title"),
                    displayURL: "GitHub Issues",
                    systemImage: "exclamationmark.bubble",
                    urlString: "https://github.com/TesserGrid/tessergrid-macos/issues"
                )
                aboutLinkRow(
                    title: String(localized: "Homebrew Tap", comment: "About tab link title"),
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

                LabeledContent(
                    "Compatibility",
                    value: String(localized: "macOS 15.0+ • Universal Apple Silicon & Intel", comment: "Compatibility label in About tab")
                )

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

/// Memoizes LaunchServices app display names and file icons per bundle ID so SwiftUI Settings rows
/// do not hit disk/LaunchServices on every re-render. Bounded to avoid unbounded memory growth.
@MainActor
private final class AppBundleMetadataCache {
    static let shared = AppBundleMetadataCache()
    private static let maxEntries = 256

    private var namesByBundleID: [String: String] = [:]
    private var iconsByBundleID: [String: NSImage] = [:]

    func appName(forBundleID bundleID: String) -> String {
        if let cached = namesByBundleID[bundleID] {
            return cached
        }
        let resolved: String
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolved = appURL.deletingPathExtension().lastPathComponent
        } else {
            resolved = bundleID
        }
        if namesByBundleID.count >= Self.maxEntries {
            namesByBundleID.removeAll(keepingCapacity: true)
        }
        namesByBundleID[bundleID] = resolved
        return resolved
    }

    func appIcon(forBundleID bundleID: String) -> NSImage {
        if let cached = iconsByBundleID[bundleID] {
            return cached
        }
        let resolved: NSImage
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolved = NSWorkspace.shared.icon(forFile: appURL.path)
        } else {
            resolved = NSWorkspace.shared.icon(for: .applicationBundle)
        }
        if iconsByBundleID.count >= Self.maxEntries {
            iconsByBundleID.removeAll(keepingCapacity: true)
        }
        iconsByBundleID[bundleID] = resolved
        return resolved
    }
}

/// Buffers text edits locally so users can type spaces naturally and commits on submit, focus loss, or teardown.
private struct BufferedTextField: View {
    let persistedText: String
    let prompt: String
    let accessibilityLabel: String
    var onBeginEditing: (() -> Void)? = nil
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
                if (!isFocused && draft != newValue) || (newValue.isEmpty && !draft.isEmpty) {
                    draft = newValue
                }
            }
            .onSubmit {
                commitIfNeeded()
            }
            .onChange(of: isFocused) { _, focused in
                if focused {
                    onBeginEditing?()
                } else {
                    commitIfNeeded()
                }
            }
            .onDisappear {
                commitIfNeeded()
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
        .accessibilityLabel("Grid preview: \(layout.name), \(layout.localizedSummaryLabel)")
    }
}
