import AppKit
import CoreGraphics
import GridCore
import Observation

/// Snapshot of a connected macOS display in both AppKit and AX coordinate spaces.
struct DisplayInfo: Identifiable, Equatable, Sendable {
    /// Stable display identifier (CGDisplay UUID string, or numeric fallback).
    let id: String
    let cgDisplayID: CGDirectDisplayID
    let localizedName: String
    let isPrimary: Bool
    /// Full screen frame in AppKit coordinates (bottom-left origin).
    let frameAppKit: CGRect
    /// Usable screen frame excluding menu bar & Dock, in AppKit coordinates.
    let visibleFrameAppKit: CGRect
    /// Full screen frame in AX/Quartz coordinates (top-left origin).
    let frameAX: CGRect
    /// Usable screen frame excluding menu bar & Dock, in AX/Quartz coordinates.
    let visibleFrameAX: CGRect

    /// Returns `localizedName`, appending a 1-based index when multiple connected displays share the same name.
    func disambiguatedName(in displays: [DisplayInfo]) -> String {
        let matching = displays.filter { $0.localizedName == localizedName }
        guard matching.count > 1,
              let index = matching.firstIndex(where: { $0.id == id }) else {
            return localizedName
        }
        return "\(localizedName) (\(index + 1))"
    }
}

/// Discovers connected screens and resolves display geometry in both AppKit and AX coordinate spaces.
@MainActor
@Observable
final class DisplayManager {
    private(set) var displays: [DisplayInfo] = []
    @ObservationIgnored
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?
    @ObservationIgnored
    var onDisplaysChanged: (@MainActor () -> Void)?

    init() {
        refresh()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
                self?.onDisplaysChanged?()
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    func refresh() {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else {
            displays = []
            return
        }

        let converter = CoordinateConverter(primaryDisplayHeight: primaryHeight)
        let mainDisplayID = CGMainDisplayID()

        displays = screens.compactMap { screen -> DisplayInfo? in
            guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let cgID = CGDirectDisplayID(screenNumber.uint32Value)
            let identifier = Self.stableIdentifier(for: cgID)
            return DisplayInfo(
                id: identifier,
                cgDisplayID: cgID,
                localizedName: screen.localizedName,
                isPrimary: cgID == mainDisplayID,
                frameAppKit: screen.frame,
                visibleFrameAppKit: screen.visibleFrame,
                frameAX: converter.appKitToAX(screen.frame),
                visibleFrameAX: converter.appKitToAX(screen.visibleFrame)
            )
        }
    }

    var primaryDisplay: DisplayInfo? {
        displays.first(where: \.isPrimary) ?? displays.first
    }

    /// Connected displays sorted deterministically left-to-right (then top-to-bottom) in AX space.
    var orderedDisplays: [DisplayInfo] {
        Self.ordered(displays)
    }

    static func ordered(_ displays: [DisplayInfo]) -> [DisplayInfo] {
        displays.sorted { lhs, rhs in
            if abs(lhs.frameAX.minX - rhs.frameAX.minX) > 1 {
                return lhs.frameAX.minX < rhs.frameAX.minX
            }
            if abs(lhs.frameAX.minY - rhs.frameAX.minY) > 1 {
                return lhs.frameAX.minY < rhs.frameAX.minY
            }
            return lhs.id < rhs.id
        }
    }

    /// Returns the next (`step = +1`) or previous (`step = -1`) connected display, wrapping around.
    func adjacentDisplay(from current: DisplayInfo, step: Int) -> DisplayInfo? {
        Self.adjacentDisplay(in: displays, from: current, step: step)
    }

    static func adjacentDisplay(in displays: [DisplayInfo], from current: DisplayInfo, step: Int) -> DisplayInfo? {
        let sorted = ordered(displays)
        guard sorted.count > 1,
              let index = sorted.firstIndex(where: { $0.id == current.id }) else {
            return nil
        }
        let nextIndex = (index + step % sorted.count + sorted.count) % sorted.count
        return sorted[nextIndex]
    }

    /// Finds the display containing `axPoint` (in AX/CG top-left coordinates).
    func display(containingAXPoint axPoint: CGPoint) -> DisplayInfo? {
        displays.first { $0.frameAX.contains(axPoint) }
    }

    /// Finds the display that overlaps `axFrame` the most, falling back to center-point or primary display.
    func display(forAXWindowFrame axFrame: CGRect) -> DisplayInfo? {
        let standardized = axFrame.standardized
        var bestDisplay: DisplayInfo?
        var bestArea: CGFloat = 0

        for display in displays {
            let intersection = display.frameAX.intersection(standardized)
            if !intersection.isNull {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    bestDisplay = display
                }
            }
        }

        if let bestDisplay {
            return bestDisplay
        }

        let center = CGPoint(x: standardized.midX, y: standardized.midY)
        return display(containingAXPoint: center) ?? primaryDisplay
    }

    /// Returns the `NSScreen` corresponding to a `DisplayInfo`.
    func nsScreen(for display: DisplayInfo) -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDirectDisplayID(num.uint32Value) == display.cgDisplayID
        }
    }

    private static func stableIdentifier(for displayID: CGDirectDisplayID) -> String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return String(displayID)
    }
}
