import AppKit
import Observation
import SwiftUI

/// Tracks the live macOS Appearance Accent / Theme Color and resolves it to a concrete color
/// so non-activating overlay panels and editors always reflect System Settings → Appearance immediately.
@MainActor
@Observable
final class SystemThemeObserver {
    static let shared = SystemThemeObserver()

    private(set) var accentColor: Color = SystemThemeObserver.resolveAccentColor()

    @ObservationIgnored
    private nonisolated(unsafe) var localObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var colorPrefsObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var interfaceThemeObserver: NSObjectProtocol?

    private init() {
        localObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        colorPrefsObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleColorPreferencesChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        interfaceThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    deinit {
        if let localObserver {
            NotificationCenter.default.removeObserver(localObserver)
        }
        if let colorPrefsObserver {
            DistributedNotificationCenter.default().removeObserver(colorPrefsObserver)
        }
        if let interfaceThemeObserver {
            DistributedNotificationCenter.default().removeObserver(interfaceThemeObserver)
        }
    }

    func refresh() {
        let resolved = Self.resolveAccentColor()
        if resolved != accentColor {
            accentColor = resolved
        }
    }

    private static func resolveAccentColor() -> Color {
        var resolved = NSColor.controlAccentColor
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance {
            if let converted = NSColor.controlAccentColor.usingColorSpace(.displayP3)
                ?? NSColor.controlAccentColor.usingColorSpace(.sRGB) {
                resolved = converted
            }
        }
        return Color(nsColor: resolved)
    }
}
