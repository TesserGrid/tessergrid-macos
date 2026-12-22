import AppKit
import GridCore
import SwiftUI

/// Borderless `NSWindow` that can become key & main so TextFields and keyboard shortcuts work.
private final class KeyableBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Presents the interactive full-screen Grid Layout Editor over the chosen display with smooth transitions.
@MainActor
final class GridEditorController {
    private var window: KeyableBorderlessWindow?
    private var viewModel: GridEditorViewModel?
    private var onDidClose: (@MainActor () -> Void)?
    private var closeGeneration: UInt64 = 0

    var isOpen: Bool {
        window?.isVisible ?? false
    }

    func open(
        displays: [DisplayInfo],
        targetDisplay: DisplayInfo,
        allLayouts: [GridCore.GridLayout],
        layoutForDisplay: @escaping @MainActor (DisplayInfo) -> GridCore.GridLayout,
        workspaceLabelForDisplay: @escaping @MainActor (DisplayInfo) -> String? = { _ in nil },
        onSaveAndApply: @escaping @MainActor (GridCore.GridLayout, DisplayInfo) -> Void,
        onCreateLayout: @escaping @MainActor (GridCore.GridLayout, DisplayInfo) -> Void,
        onDeleteLayout: @escaping @MainActor (UUID) -> Bool,
        onClose: @escaping @MainActor () -> Void
    ) {
        SystemThemeObserver.shared.refresh()
        closeGeneration &+= 1

        if isOpen {
            viewModel?.isPresented = true
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        self.onDidClose = onClose
        let initialLayout = layoutForDisplay(targetDisplay)

        let vm = GridEditorViewModel(
            displays: displays,
            targetDisplay: targetDisplay,
            workspaceLabel: workspaceLabelForDisplay(targetDisplay),
            allLayouts: allLayouts,
            initialLayout: initialLayout,
            onSelectDisplay: { [weak self] newDisplay in
                self?.switchDisplay(
                    to: newDisplay,
                    layout: layoutForDisplay(newDisplay),
                    workspaceLabel: workspaceLabelForDisplay(newDisplay)
                )
            },
            onSaveAndApply: { [weak self] savedLayout, display in
                onSaveAndApply(savedLayout, display)
                self?.close()
            },
            onCreateLayout: onCreateLayout,
            onDeleteLayout: onDeleteLayout,
            onCancel: { [weak self] in
                self?.close()
            }
        )
        self.viewModel = vm

        let editorWindow = KeyableBorderlessWindow(
            contentRect: targetDisplay.visibleFrameAppKit,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        editorWindow.level = .floating
        editorWindow.isOpaque = false
        editorWindow.backgroundColor = .clear
        editorWindow.hasShadow = false
        editorWindow.isMovable = false
        editorWindow.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let hostingView = NSHostingView(rootView: GridEditorView(viewModel: vm))
        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = CGRect(origin: .zero, size: targetDisplay.visibleFrameAppKit.size)
        editorWindow.contentView = hostingView
        editorWindow.setFrame(targetDisplay.visibleFrameAppKit, display: true)

        self.window = editorWindow
        NSApp.activate()
        editorWindow.makeKeyAndOrderFront(nil)

        // Trigger smooth fade/scale entrance on the next runloop tick
        Task { @MainActor [weak vm] in
            vm?.isPresented = true
        }
    }

    func close() {
        guard let window, let vm = viewModel else { return }
        NSCursor.arrow.set()
        SystemThemeObserver.shared.refresh()
        closeGeneration &+= 1
        let generation = closeGeneration

        vm.isPresented = false
        let fadeDelayMs: UInt64 = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 155

        if fadeDelayMs == 0 {
            finishClose(window: window)
            return
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(fadeDelayMs))
            guard let self, self.closeGeneration == generation else { return }
            self.finishClose(window: window)
        }
    }

    private func finishClose(window: KeyableBorderlessWindow) {
        window.orderOut(nil)
        self.window = nil
        self.viewModel = nil
        let callback = onDidClose
        self.onDidClose = nil
        callback?()
    }

    func updateDisplays(_ displays: [DisplayInfo]) {
        guard let viewModel, !displays.isEmpty else { return }
        viewModel.displays = displays
        if let updatedCurrent = displays.first(where: { $0.id == viewModel.targetDisplay.id }) {
            viewModel.targetDisplay = updatedCurrent
            window?.setFrame(updatedCurrent.visibleFrameAppKit, display: true)
            window?.contentView?.frame = CGRect(origin: .zero, size: updatedCurrent.visibleFrameAppKit.size)
        } else if let fallback = displays.first(where: \.isPrimary) ?? displays.first {
            viewModel.onSelectDisplay(fallback)
        }
    }

    private func switchDisplay(to display: DisplayInfo, layout: GridCore.GridLayout, workspaceLabel: String?) {
        guard let window, let viewModel else { return }
        viewModel.targetDisplay = display
        viewModel.workspaceLabel = workspaceLabel
        viewModel.draftLayout = layout
        window.setFrame(display.visibleFrameAppKit, display: true)
        window.contentView?.frame = CGRect(origin: .zero, size: display.visibleFrameAppKit.size)
    }
}
