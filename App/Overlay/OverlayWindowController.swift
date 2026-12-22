import AppKit
import GridCore
import SwiftUI

/// Click-through, non-activating borderless panel that displays the snap grid and keyboard feedback HUD
/// over the active monitor with smooth fade/scale transitions.
@MainActor
final class OverlayWindowController {
    private let panel: NSPanel
    private let hostingView: NSHostingView<GridOverlayView>
    private let viewModel = OverlayViewModel()
    private(set) var currentDisplayID: String?
    private(set) var isVisible: Bool = false

    private var hideGeneration: UInt64 = 0
    private var autoHideTask: Task<Void, Never>?

    init() {
        let panel = NSPanel(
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

    func show(
        on display: DisplayInfo,
        layout: GridCore.GridLayout,
        highlightedTarget: SnapTarget?,
        isSweepSpanning: Bool,
        triggerModifier: DragTriggerModifier,
        sweepModifierSymbol: String,
        workspaceName: String? = nil,
        isGridLocked: Bool = false
    ) {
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
           viewModel.isGridLocked == isGridLocked {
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

        positionPanel(on: display)
        presentPanel()
    }

    /// Briefly flashes the target snapped tile(s) after a keyboard shortcut snap.
    func flashSnapFeedback(
        on display: DisplayInfo,
        layout: GridCore.GridLayout,
        target: SnapTarget
    ) {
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

    func hide() {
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
                return "Snapped to Row \(span.rowStart + 1), Column \(span.colStart + 1)"
            }
            return "Snapped to rows \(span.rowStart + 1) to \(span.rowEnd + 1), columns \(span.colStart + 1) to \(span.colEnd + 1)"
        case .mosaic(let ids):
            if ids.count == 1, let onlyID = ids.first, let leafIDs = layout.mosaicRoot?.leafIDs,
               let idx = leafIDs.firstIndex(of: onlyID) {
                return "Snapped to Tile \(idx + 1)"
            }
            return "Snapped across \(ids.count) tiles"
        }
    }

    private func finishOrderOut() {
        currentDisplayID = nil
        viewModel.highlightedTarget = nil
        viewModel.isSweepSpanning = false
        panel.orderOut(nil)
    }
}
