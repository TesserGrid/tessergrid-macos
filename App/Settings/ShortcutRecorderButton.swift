import AppKit
import GridCore
import SwiftUI

/// Interactive macOS keycap control that records a modifier + key shortcut combination.
/// Recording state is coordinated by the parent so at most one keyDown monitor is active at a time.
struct ShortcutRecorderButton: View {
    let actionTitle: String
    let binding: ShortcutBinding?
    let isRecording: Bool
    let onStartRecording: () -> Void
    let onStopRecording: () -> Void
    let onSelect: (ShortcutBinding?) -> Void

    @FocusState private var isFocused: Bool
    @State private var keyMonitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    onStopRecording()
                } else {
                    onStartRecording()
                }
            } label: {
                HStack(spacing: 5) {
                    if isRecording {
                        Circle()
                            .fill(Color(nsColor: .controlAccentColor))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text("Press Shortcut…")
                            .foregroundStyle(Color(nsColor: .controlAccentColor))
                    } else if let binding {
                        Text(KeyboardLayoutTranslator.displayString(for: binding))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                    } else {
                        Text("Not Set")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .frame(minWidth: 112)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isRecording
                                ? Color(nsColor: .controlAccentColor).opacity(0.14)
                                : Color(nsColor: .controlBackgroundColor)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    isRecording || isFocused
                                        ? Color(nsColor: .controlAccentColor)
                                        : Color.primary.opacity(0.16),
                                    lineWidth: isRecording || isFocused ? 1.75 : 1
                                )
                        )
                )
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .accessibilityLabel(String(localized: "\(actionTitle) shortcut", comment: "Accessibility label for shortcut recorder button"))
            .accessibilityValue(
                isRecording
                    ? String(localized: "Recording shortcut", comment: "Accessibility value when recording a shortcut")
                    : (binding.map { KeyboardLayoutTranslator.displayString(for: $0) }
                        ?? String(localized: "Not set", comment: "Accessibility value when no shortcut is assigned"))
            )
            .accessibilityHint(
                isRecording
                    ? String(localized: "Press a modifier key combination, Escape to cancel, or Delete to clear", comment: "Accessibility hint while recording a shortcut")
                    : String(localized: "Activate to record a keyboard shortcut", comment: "Accessibility hint for shortcut recorder button")
            )

            if binding != nil && !isRecording {
                Button {
                    onSelect(nil)
                    announce(String(localized: "Cleared \(actionTitle) shortcut", comment: "VoiceOver announcement after clearing a shortcut"))
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear \(actionTitle) shortcut", comment: "Accessibility label for clear shortcut button"))
                .help("Clear shortcut")
            }
        }
        .onChange(of: isRecording) { _, nowRecording in
            if nowRecording {
                installMonitor()
                announce(String(localized: "Recording shortcut for \(actionTitle). Press a modifier key combination, Escape to cancel, or Delete to clear.", comment: "VoiceOver announcement when starting shortcut recording"))
            } else {
                removeMonitor()
            }
        }
        .onDisappear {
            removeMonitor()
            if isRecording {
                onStopRecording()
            }
        }
    }

    private func installMonitor() {
        removeMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let modifiers = ShortcutModifiers(
                control: flags.contains(.control),
                option: flags.contains(.option),
                shift: flags.contains(.shift),
                command: flags.contains(.command)
            )
            let code = UInt32(event.keyCode)

            // Esc cancels recording
            if code == 53 && modifiers.isEmpty {
                announce(String(localized: "Cancelled recording \(actionTitle) shortcut", comment: "VoiceOver announcement when cancelling shortcut recording"))
                onStopRecording()
                return nil
            }

            // Backspace / Forward Delete clears binding
            if (code == 51 || code == 117) && modifiers.isEmpty {
                onSelect(nil)
                announce(String(localized: "Cleared \(actionTitle) shortcut", comment: "VoiceOver announcement after clearing a shortcut"))
                onStopRecording()
                return nil
            }

            // Ignore bare keys without modifiers so typing isn't accidentally captured
            guard !modifiers.isEmpty else {
                NSSound.beep()
                return nil
            }

            let newBinding = ShortcutBinding(keyCode: code, modifiers: modifiers)
            onSelect(newBinding)
            let shortcutDisplay = KeyboardLayoutTranslator.displayString(for: newBinding)
            announce(String(localized: "Set \(actionTitle) shortcut to \(shortcutDisplay)", comment: "VoiceOver announcement after assigning a shortcut"))
            onStopRecording()
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func announce(_ message: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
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
}
