import ApplicationServices
import AppKit

/// Checks and requests macOS Accessibility permission required for reading and repositioning other apps' windows.
enum AccessibilityPermissions {
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Prompts macOS to show the Accessibility permission alert if not already trusted.
    @discardableResult
    static func requestAccessIfNeeded() -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Opens System Settings directly to Privacy & Security → Accessibility.
    static func openSystemSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
