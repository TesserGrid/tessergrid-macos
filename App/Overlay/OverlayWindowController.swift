import AppKit
import GridCore
import SwiftUI

/// Borderless panel that stays non-activating and click-through during drag/toast overlays,
/// and temporarily accepts key focus when the interactive Quick Snap Overlay is open.
private final class KeyableOverlayPanel: NSPanel {
    var allowKeyFocus: Bool = false

    override var canBecomeKey: Bool { allowKeyFocus }
    override var canBecomeMain: Bool { false }
}

/// Click-through, non-activating borderless panel that displays the snap grid, keyboard feedback HUD,
/// and interactive Quick Snap Overlay over the active monitor with smooth fade/scale transitions.
@MainActor
final class OverlayWindowController {
    private let panel: KeyableOverlayPanel
    private let hostingView: NSHostingView<GridOverlayView>
    private let viewModel = OverlayViewModel()
    private(set) var currentDisplayID: String?
    private(set) var isVisible: Bool = false
    private(set) var isQuickSnapPickerOpen: Bool = false

    private var hideGeneration: UInt64 = 0
    private var autoHideTask: Task<Void, Never>?
    private var quickSnapDisplay: DisplayInfo?
    private var quickSnapSelectHandler: (@MainActor (SnapTarget) -> Void)?
    private var quickSnapCancelHandler: (@MainActor () -> Void)?
    private nonisolated(unsafe) var quickSnapKeyMonitor: Any?
    private nonisolated(unsafe) var quickSnapResignObserver: NSObjectProtocol?
    private nonisolated(unsafe) var quickSnapWindowResignObserver: NSObjectProtocol?
    private var quickSnapOpeningMouseLocation: CGPoint?
    private var quickSnapPointerHasMoved: Bool = false
    private var quickSnapIsShiftSpanning: Bool = false

    init() {
        let panel = KeyableOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ]

        let hostingView = NSHostingView(rootView: GridOverlayView(viewModel: viewModel))
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView

        self.panel = panel
        self.hostingView = hostingView
    }

    deinit {
        if let quickSnapKeyMonitor {
            NSEvent.removeMonitor(quickSnapKeyMonitor)
        }
        if let quickSnapResignObserver {
            NotificationCenter.default.removeObserver(quickSnapResignObserver)
        }
        if let quickSnapWindowResignObserver {
            NotificationCenter.default.removeObserver(quickSnapWindowResignObserver)
        }
    }

    func show(
        on display: DisplayInfo,
        layout: GridCore.GridLayout,
        highlightedTarget: SnapTarget?,
        isSweepSpanning: Bool,
        triggerModifier: DragTriggerModifier,
        sweepModifierSymbol: String,
        workspaceName: String? = nil,
        isGridLocked: Bool = false,
        overlayOpacity: Double = 1.0
    ) {
        let clampedOpacity = min(max(overlayOpacity, 0.4), 1.0)
        if isQuickSnapPickerOpen {
            teardownQuickSnapSession(invokeCancel: false)
        }
        // Avoid redundant @Observable writes and SwiftUI re-renders when drag stays in the same zone
        if isVisible,
           viewModel.mode == .interactiveDrag,
           currentDisplayID == display.id,
           viewModel.layout == layout,
           viewModel.highlightedTarget == highlightedTarget,
           viewModel.isSweepSpanning == isSweepSpanning,
           viewModel.triggerModifier == triggerModifier,
           viewModel.sweepModifierSymbol == sweepModifierSymbol,
           viewModel.workspaceName == workspaceName,
           viewModel.isGridLocked == isGridLocked,
           abs(viewModel.overlayOpacity - clampedOpacity) < 0.001 {
            return
        }

        autoHideTask?.cancel()
        autoHideTask = nil
        hideGeneration &+= 1

        if viewModel.mode != .interactiveDrag { viewModel.mode = .interactiveDrag }
        if viewModel.layout != layout { viewModel.layout = layout }
        if viewModel.highlightedTarget != highlightedTarget { viewModel.highlightedTarget = highlightedTarget }
        if viewModel.isSweepSpanning != isSweepSpanning { viewModel.isSweepSpanning = isSweepSpanning }
        if viewModel.triggerModifier != triggerModifier { viewModel.triggerModifier = triggerModifier }
        if viewModel.sweepModifierSymbol != sweepModifierSymbol { viewModel.sweepModifierSymbol = sweepModifierSymbol }
        if viewModel.displayName != display.localizedName { viewModel.displayName = display.localizedName }
        if viewModel.workspaceName != workspaceName { viewModel.workspaceName = workspaceName }
        if viewModel.isGridLocked != isGridLocked { viewModel.isGridLocked = isGridLocked }
        if abs(viewModel.overlayOpacity - clampedOpacity) >= 0.001 { viewModel.overlayOpacity = clampedOpacity }

        positionPanel(on: display)
        presentPanel()
    }

    /// Briefly flashes the target snapped tile(s) after a keyboard shortcut snap.
    func flashSnapFeedback(
        on display: DisplayInfo,
        layout: GridCore.GridLayout,
        target: SnapTarget
    ) {
        if isQuickSnapPickerOpen {
            teardownQuickSnapSession(invokeCancel: false)
        }
        autoHideTask?.cancel()
        hideGeneration &+= 1

        viewModel.mode = .snapFlash
        viewModel.layout = layout
        viewModel.highlightedTarget = target
        viewModel.isSweepSpanning = false
        viewModel.displayName = display.localizedName

        positionPanel(on: display)
        presentPanel()
        announceForVoiceOver(snapAnnouncement(for: target, in: layout))

        let generation = hideGeneration
        autoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(340))
            guard let self, !Task.isCancelled, self.hideGeneration == generation else { return }
            self.hide()
        }
    }

    /// Briefly displays a sleek glass toast pill (e.g., Undo Last Snap or Cycle Layout).
    func flashToast(
        on display: DisplayInfo,
        title: String,
        subtitle: String
    ) {
        if isQuickSnapPickerOpen {
            teardownQuickSnapSession(invokeCancel: false)
        }
        autoHideTask?.cancel()
        hideGeneration &+= 1

        viewModel.mode = .toast(title: title, subtitle: subtitle)
        viewModel.highlightedTarget = nil
        viewModel.isSweepSpanning = false
        viewModel.displayName = display.localizedName

        positionPanel(on: display)
        presentPanel()
        announceForVoiceOver(subtitle.isEmpty ? title : "\(title), \(subtitle)")

        let generation = hideGeneration
        autoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard let self, !Task.isCancelled, self.hideGeneration == generation else { return }
            self.hide()
        }
    }

    /// Presents the interactive Quick Snap Overlay over `display` so the user can press any tile key
    /// (`1`–`9`, `0`, `A`–`Z`), use Arrow keys + Return (or `Shift + Arrow` to span), or click any tile to snap.
    func showQuickSnapPicker(
        on display: DisplayInfo,
        layout: GridCore.GridLayout,
        initialTarget: SnapTarget?,
        workspaceName: String?,
        windowAppName: String?,
        overlayOpacity: Double = 1.0,
        onSelectTarget: @escaping @MainActor (SnapTarget) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        teardownQuickSnapSession(invokeCancel: false)
        autoHideTask?.cancel()
        autoHideTask = nil
        hideGeneration &+= 1

        isQuickSnapPickerOpen = true
        quickSnapDisplay = display
        quickSnapSelectHandler = onSelectTarget
        quickSnapCancelHandler = onCancel
        quickSnapOpeningMouseLocation = NSEvent.mouseLocation
        quickSnapPointerHasMoved = false
        quickSnapIsShiftSpanning = false

        viewModel.mode = .quickSnapPicker(windowAppName: windowAppName)
        viewModel.layout = layout
        viewModel.highlightedTarget = initialTarget
        viewModel.isSweepSpanning = false
        viewModel.displayName = display.localizedName
        viewModel.workspaceName = workspaceName
        viewModel.overlayOpacity = min(max(overlayOpacity, 0.4), 1.0)
        viewModel.onQuickSnapTileHovered = { [weak self] target in
            guard let self, self.isQuickSnapPickerOpen else { return }
            if !self.quickSnapPointerHasMoved, let origin = self.quickSnapOpeningMouseLocation {
                let current = NSEvent.mouseLocation
                guard hypot(current.x - origin.x, current.y - origin.y) >= 4.0 else {
                    return
                }
                self.quickSnapPointerHasMoved = true
            }
            // Do not let minor pointer drift overwrite an active Shift+Arrow / Shift+Key multi-tile span
            if self.quickSnapIsShiftSpanning || NSEvent.modifierFlags.contains(.shift) {
                return
            }
            self.viewModel.highlightedTarget = target
        }
        viewModel.onQuickSnapTileSelected = { [weak self] target in
            self?.commitQuickSnapSelection(target)
        }
        viewModel.onQuickSnapCancel = { [weak self] in
            self?.dismissQuickSnapPicker(invokeCancel: true)
        }

        panel.allowKeyFocus = true
        panel.ignoresMouseEvents = false

        positionPanel(on: display)
        presentPanel()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)

        installQuickSnapMonitors()
        announceForVoiceOver(String(localized: "Quick Snap Overlay open for \(layout.name). Press a tile key, arrow keys and Return, or Escape to cancel.", comment: "VoiceOver announcement when Quick Snap Overlay opens"))
    }

    func dismissQuickSnapPicker(invokeCancel: Bool = true) {
        guard isQuickSnapPickerOpen else { return }
        teardownQuickSnapSession(invokeCancel: invokeCancel)
        hide()
    }

    private func commitQuickSnapSelection(_ target: SnapTarget) {
        guard isQuickSnapPickerOpen else { return }
        let handler = quickSnapSelectHandler
        teardownQuickSnapSession(invokeCancel: false)
        hide()
        handler?(target)
    }

    private func teardownQuickSnapSession(invokeCancel: Bool) {
        let cancelHandler = quickSnapCancelHandler
        isQuickSnapPickerOpen = false
        quickSnapDisplay = nil
        quickSnapSelectHandler = nil
        quickSnapCancelHandler = nil
        quickSnapOpeningMouseLocation = nil
        quickSnapPointerHasMoved = false
        quickSnapIsShiftSpanning = false
        viewModel.onQuickSnapTileHovered = nil
        viewModel.onQuickSnapTileSelected = nil
        viewModel.onQuickSnapCancel = nil

        if let monitor = quickSnapKeyMonitor {
            NSEvent.removeMonitor(monitor)
            quickSnapKeyMonitor = nil
        }
        if let observer = quickSnapResignObserver {
            NotificationCenter.default.removeObserver(observer)
            quickSnapResignObserver = nil
        }
        if let windowObserver = quickSnapWindowResignObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            quickSnapWindowResignObserver = nil
        }
        panel.allowKeyFocus = false
        panel.ignoresMouseEvents = true

        if invokeCancel {
            cancelHandler?()
        }
    }

    private func installQuickSnapMonitors() {
        quickSnapKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isQuickSnapPickerOpen else { return event }
            return self.handleQuickSnapKeyDown(event) ? nil : event
        }

        quickSnapResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isQuickSnapPickerOpen else { return }
                self.dismissQuickSnapPicker(invokeCancel: false)
            }
        }

        quickSnapWindowResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isQuickSnapPickerOpen else { return }
                self.dismissQuickSnapPicker(invokeCancel: false)
            }
        }
    }

    private func handleQuickSnapKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let code = event.keyCode
        let layout = viewModel.layout
        let bounds = quickSnapDisplay?.visibleFrameAX ?? CGRect(x: 0, y: 0, width: 1000, height: 800)

        // Esc cancels
        if code == 53 {
            dismissQuickSnapPicker(invokeCancel: true)
            return true
        }

        // Return / Numpad Enter / bare Space commits highlighted target
        if (code == 36 || code == 76 || (code == 49 && flags.isEmpty)) {
            if let target = viewModel.highlightedTarget
                ?? FrameCalculator.tileTarget(atOneBasedIndex: 1, in: layout, containerRect: bounds) {
                commitQuickSnapSelection(target)
            } else {
                dismissQuickSnapPicker(invokeCancel: true)
            }
            return true
        }

        // Arrow keys navigate tiles (Shift + Arrow expands the span!)
        let arrowDirection: GridDirection? = switch code {
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        default: nil
        }
        if let direction = arrowDirection {
            let current = viewModel.highlightedTarget
                ?? FrameCalculator.tileTarget(atOneBasedIndex: 1, in: layout, containerRect: bounds)
                ?? layout.fullGridTarget
            let updated: SnapTarget
            if flags.contains(.shift) {
                quickSnapIsShiftSpanning = true
                updated = FrameCalculator.expandedTarget(
                    current,
                    direction: direction,
                    in: layout,
                    containerRect: bounds
                )
            } else {
                quickSnapIsShiftSpanning = false
                updated = FrameCalculator.movedTarget(
                    current,
                    direction: direction,
                    in: layout,
                    containerRect: bounds
                )
            }
            viewModel.highlightedTarget = updated
            announceForVoiceOver(snapAnnouncement(for: updated, in: layout))
            return true
        }

        // Direct key press (`1`–`9`, `0`, `A`–`Z`, plus Numpad `0`–`9` and AZERTY top-row digits):
        // Resolve unshifted key from keyCode so `Shift + 1..0` spanning works (`⇧2` -> `2`, not `@`).
        let disallowedMods = flags.intersection([.command, .control, .option])
        if disallowedMods.isEmpty,
           let tileIndex = Self.resolveQuickSnapTileIndex(
               keyCode: UInt32(code),
               fallbackCharacters: event.charactersIgnoringModifiers,
               fallbackActualCharacters: event.characters
           ),
           let target = FrameCalculator.tileTarget(atOneBasedIndex: tileIndex, in: layout, containerRect: bounds) {
            if flags.contains(.shift), let anchor = viewModel.highlightedTarget {
                quickSnapIsShiftSpanning = true
                let updated = FrameCalculator.unionTarget(
                    from: anchor,
                    to: target,
                    in: layout,
                    containerRect: bounds
                )
                viewModel.highlightedTarget = updated
                announceForVoiceOver(snapAnnouncement(for: updated, in: layout))
            } else {
                commitQuickSnapSelection(target)
            }
            return true
        }

        return false
    }

    /// Resolves a physical key code (including Numpad `0`–`9`, shifted number keys like `⇧2`, and AZERTY digits)
    /// to a 1-based Quick Snap tile index (`1...36`).
    static func resolveQuickSnapTileIndex(
        keyCode: UInt32,
        fallbackCharacters: String? = nil,
        fallbackActualCharacters: String? = nil
    ) -> Int? {
        let translated = KeyboardLayoutTranslator.keyLabel(for: keyCode)
        if translated.hasPrefix("Num ") {
            let suffix = String(translated.dropFirst(4))
            if let index = FrameCalculator.oneBasedTileIndex(forQuickSnapKey: suffix) {
                return index
            }
        }
        if let index = FrameCalculator.oneBasedTileIndex(forQuickSnapKey: translated) {
            return index
        }
        if let fallbackActualCharacters,
           let index = FrameCalculator.oneBasedTileIndex(forQuickSnapKey: fallbackActualCharacters) {
            return index
        }
        if let fallbackCharacters,
           let index = FrameCalculator.oneBasedTileIndex(forQuickSnapKey: fallbackCharacters) {
            return index
        }
        // Fallback to physical ANSI digit/letter mapping (handles AZERTY top-row `1`–`0` keys when unshifted)
        let canonical = ShortcutBinding.keyLabel(for: keyCode)
        if let index = FrameCalculator.oneBasedTileIndex(forQuickSnapKey: canonical) {
            return index
        }
        return nil
    }

    func hide() {
        if isQuickSnapPickerOpen {
            teardownQuickSnapSession(invokeCancel: false)
        }
        autoHideTask?.cancel()
        autoHideTask = nil

        guard isVisible else { return }
        isVisible = false
        hideGeneration &+= 1
        let generation = hideGeneration

        viewModel.isPresented = false
        let fadeDelayMs: UInt64 = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 145

        if fadeDelayMs == 0 {
            finishOrderOut()
            return
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(fadeDelayMs))
            guard let self, self.hideGeneration == generation, !self.isVisible else { return }
            self.finishOrderOut()
        }
    }

    // MARK: - Private Helpers

    private func positionPanel(on display: DisplayInfo) {
        let targetFrame = display.visibleFrameAppKit
        if currentDisplayID != display.id || panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
            hostingView.frame = CGRect(origin: .zero, size: targetFrame.size)
            currentDisplayID = display.id
        }
    }

    private func presentPanel() {
        let wasVisible = isVisible
        let generation = hideGeneration

        if !wasVisible {
            SystemThemeObserver.shared.refresh()
            panel.alphaValue = 1
            viewModel.isPresented = false
            panel.orderFrontRegardless()
            isVisible = true

            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                viewModel.isPresented = true
            } else {
                // Allow SwiftUI to render the initial opacity=0 frame before animating to presented.
                Task { @MainActor [weak self] in
                    guard let self, self.isVisible, self.hideGeneration == generation else { return }
                    self.viewModel.isPresented = true
                }
            }
        } else if !viewModel.isPresented {
            viewModel.isPresented = true
        }
    }

    private func announceForVoiceOver(_ message: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, !message.isEmpty else { return }
        let userInfo: [NSAccessibility.NotificationUserInfoKey: Any] = [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.high.rawValue
        ]
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: userInfo
        )
    }

    private func snapAnnouncement(for target: SnapTarget, in layout: GridCore.GridLayout) -> String {
        switch target {
        case .regular(let span):
            if span.isSingleCell {
                return String(localized: "Snapped to Row \(span.rowStart + 1), Column \(span.colStart + 1)", comment: "VoiceOver announcement after snapping to a single regular grid cell")
            }
            return String(localized: "Snapped to rows \(span.rowStart + 1) to \(span.rowEnd + 1), columns \(span.colStart + 1) to \(span.colEnd + 1)", comment: "VoiceOver announcement after snapping across multiple regular grid cells")
        case .mosaic(let ids):
            if ids.count == 1, let onlyID = ids.first, let leafIDs = layout.mosaicRoot?.leafIDs,
               let idx = leafIDs.firstIndex(of: onlyID) {
                return String(localized: "Snapped to Tile \(idx + 1)", comment: "VoiceOver announcement after snapping to a mosaic tile")
            }
            return String(localized: "Snapped across \(ids.count) tiles", comment: "VoiceOver announcement after snapping across multiple mosaic tiles")
        }
    }

    private func finishOrderOut() {
        currentDisplayID = nil
        viewModel.highlightedTarget = nil
        viewModel.isSweepSpanning = false
        panel.orderOut(nil)
    }
}
