import AppKit
import GridCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        }
        .onChange(of: navigation.selectedTab) { _, newTab in
            if newTab == .grid {
                syncDisplayAndSpaceSelection()
            }
        }
        .onChange(of: model.displays) { _, _ in
            syncDisplayAndSpaceSelection()
        }
        .onChange(of: model.spaceManager.snapshot) { _, _ in
            syncDisplayAndSpaceSelection(refreshSpaces: false)
        }
        .onChange(of: navigation.recordingAction) { _, activeAction in
            model.setHotkeysPaused(activeAction != nil)
        }
        .onDisappear {
            navigation.recordingAction = nil
            model.setHotkeysPaused(false)
        }
        .alert("Reset All Options to Defaults?", isPresented: $showResetOptionsConfirmation) {
            Button("Reset Options", role: .destructive) {
                navigation.recordingAction = nil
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
                    .disabled(model.updateChecker.isBusy)
                }

                if case .downloading(_, let progress) = model.updateChecker.status {
                    if let progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                    }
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
        case .downloading(let release, let progress):
            if let progress {
                Text("Downloading \(release.tagName)… \(Int((progress * 100).rounded()))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Downloading \(release.tagName)…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .installing(let release):
            Text("Verifying & installing \(release.tagName)…")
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
                            let suffix = [
                                isCurrent ? "Active" : nil,
                                hasCustom ? "Custom" : nil
                            ].compactMap { $0 }.joined(separator: " • ")
                            Text(suffix.isEmpty ? space.displayName : "\(space.displayName) (\(suffix))")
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
