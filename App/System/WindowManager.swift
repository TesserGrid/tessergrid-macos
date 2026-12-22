import AppKit
import ApplicationServices
import CoreGraphics
import GridCore

/// Stable hash key identifying an Accessibility window for undo tracking.
struct WindowKey: Hashable, Sendable {
    let pid: pid_t
    let elementHash: UInt
}

/// Reference to a macOS window managed through the Accessibility API.
struct ManagedWindow {
    let element: AXUIElement
    let pid: pid_t
    let bundleIdentifier: String?
    let appName: String?

    var key: WindowKey {
        WindowKey(pid: pid, elementHash: CFHash(element))
    }
}

/// Tracks a window that was snapped into a specific grid cell span or dynamic mosaic tile(s) on a display & Space.
struct SnappedWindowEntry {
    let window: ManagedWindow
    let displayID: String
    let spaceID: String?
    let target: SnapTarget
}

/// Reads and repositions macOS windows using `AXUIElement`, with Electron workarounds,
/// snapped-window tracking, and undo history.
@MainActor
final class WindowManager {
    private static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface" as CFString
    /// Short IPC timeout (200ms) so unresponsive/hung apps never freeze the main actor or disable CGEventTap.
    private static let axMessagingTimeoutSeconds: Float = 0.20

    private var frameHistory = WindowFrameHistory<WindowKey>(maxEntriesPerWindow: 20, maxTrackedWindows: 200)
    private var snappedWindows: [WindowKey: SnappedWindowEntry] = [:]
    private(set) var lastExternalApplication: NSRunningApplication?
    private nonisolated(unsafe) var appActivationObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appTerminationObserver: NSObjectProtocol?
    var onExternalAppActivated: (@MainActor () -> Void)?

    init() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            lastExternalApplication = front
        }

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self, let app = activated else { return }
                if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    self.lastExternalApplication = app
                    self.onExternalAppActivated?()
                }
            }
        }

        appTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let terminated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let terminatedPID = terminated?.processIdentifier
            Task { @MainActor in
                guard let self, let pid = terminatedPID else { return }
                self.pruneTrackedWindows(forPID: pid)
            }
        }
    }

    deinit {
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
        }
        if let appTerminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appTerminationObserver)
        }
    }

    /// Removes tracked snapped windows and undo history belonging to a terminated process.
    func pruneTrackedWindows(forPID pid: pid_t) {
        snappedWindows = snappedWindows.filter { $0.key.pid != pid }
        frameHistory.clear { $0.pid == pid }
        if lastExternalApplication?.processIdentifier == pid {
            lastExternalApplication = nil
        }
    }

    /// Removes tracked snapped windows for a bundle identifier (e.g., when added to Excluded Apps).
    func removeTrackedWindows(forBundleID bundleID: String) {
        let matchingKeys = Set(
            snappedWindows.compactMap { key, entry in
                entry.window.bundleIdentifier == bundleID ? key : nil
            }
        )
        for key in matchingKeys {
            snappedWindows.removeValue(forKey: key)
            frameHistory.clear(for: key)
        }
    }

    // MARK: - Window Discovery

    /// Returns the frontmost standard window of the active external application.
    func frontmostWindow(excludingBundleIDs excluded: Set<String> = []) -> ManagedWindow? {
        guard AccessibilityPermissions.isTrusted else { return nil }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let targetApp: NSRunningApplication?
        if let currentFront = NSWorkspace.shared.frontmostApplication,
           currentFront.processIdentifier != ownPID {
            targetApp = currentFront
        } else {
            targetApp = lastExternalApplication
        }

        guard let app = targetApp, !app.isTerminated else { return nil }
        if let bundleID = app.bundleIdentifier, excluded.contains(bundleID) {
            return nil
        }

        return focusedWindow(for: app)
    }

    /// Resolves the window containing `axPoint` (top-left AX/Quartz coordinates).
    func window(atAXPoint axPoint: CGPoint, excludingBundleIDs excluded: Set<String> = []) -> ManagedWindow? {
        guard AccessibilityPermissions.isTrusted else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        applyShortTimeout(to: systemWide)
        var hitElement: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(
            systemWide,
            Float(axPoint.x),
            Float(axPoint.y),
            &hitElement
        )
        guard status == .success, let element = hitElement else { return nil }
        applyShortTimeout(to: element)

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }

        let runningApp = NSRunningApplication(processIdentifier: pid)
        if let bundleID = runningApp?.bundleIdentifier, excluded.contains(bundleID) {
            return nil
        }

        guard let windowElement = enclosingWindow(for: element) else { return nil }
        applyShortTimeout(to: windowElement)
        return ManagedWindow(
            element: windowElement,
            pid: pid,
            bundleIdentifier: runningApp?.bundleIdentifier,
            appName: runningApp?.localizedName
        )
    }

    // MARK: - Frame Read / Write

    func frame(of window: ManagedWindow) -> CGRect? {
        guard let position = position(of: window.element),
              let size = size(of: window.element) else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    func canUndo(for window: ManagedWindow) -> Bool {
        frameHistory.canUndo(for: window.key)
    }

    /// Snaps `window` into `span` of a regular `layout` on `display`.
    @discardableResult
    func snap(
        _ window: ManagedWindow,
        to span: CellSpan,
        in layout: GridLayout,
        on display: DisplayInfo,
        spaceID: String? = nil,
        overrideUndoFrame: CGRect? = nil
    ) -> Bool {
        snap(
            window,
            to: .regular(span),
            in: layout,
            on: display,
            spaceID: spaceID,
            overrideUndoFrame: overrideUndoFrame
        )
    }

    /// Snaps `window` into any `SnapTarget` (regular or dynamic mosaic) of `layout` on `display`.
    @discardableResult
    func snap(
        _ window: ManagedWindow,
        to target: SnapTarget,
        in layout: GridLayout,
        on display: DisplayInfo,
        spaceID: String? = nil,
        overrideUndoFrame: CGRect? = nil
    ) -> Bool {
        let clampedTarget = layout.clamped(target)
        let targetFrame = FrameCalculator.rect(
            for: clampedTarget,
            in: layout,
            containerRect: display.visibleFrameAX
        )
        let applied = setFrame(
            targetFrame,
            for: window,
            recordUndo: true,
            overrideUndoFrame: overrideUndoFrame,
            constrainingTo: display.visibleFrameAX
        )
        if applied {
            snappedWindows[window.key] = SnappedWindowEntry(
                window: window,
                displayID: display.id,
                spaceID: spaceID,
                target: clampedTarget
            )
        }
        return applied
    }

    /// Restores the most recent pre-snap frame for `window`.
    @discardableResult
    func undoLastSnap(for window: ManagedWindow) -> Bool {
        guard let previousFrame = frameHistory.popLast(for: window.key) else {
            return false
        }
        snappedWindows.removeValue(forKey: window.key)
        return setFrame(previousFrame, for: window, recordUndo: false, constrainingTo: nil)
    }

    /// Resolves the `SnapTarget` for `window` on `display` (and optional `spaceID`) if it was snapped
    /// (or matches a tile within tolerance).
    func resolvedSnappedTarget(
        for window: ManagedWindow,
        initialFrame: CGRect,
        on display: DisplayInfo,
        spaceID: String? = nil,
        layout: GridLayout,
        tolerance: CGFloat = 24
    ) -> SnapTarget? {
        if let entry = snappedWindows[window.key],
           entry.displayID == display.id,
           (spaceID == nil || entry.spaceID == nil || entry.spaceID == spaceID) {
            let clamped = layout.clamped(entry.target)
            let expected = FrameCalculator.rect(
                for: clamped,
                in: layout,
                containerRect: display.visibleFrameAX
            )
            if Self.framesAlign(initialFrame, expected, tolerance: tolerance) {
                return clamped
            }
        }

        // Fallback: infer target if the window already hugs grid/tile boundaries closely
        let inferred = FrameCalculator.nearestTarget(
            for: initialFrame,
            in: layout,
            containerRect: display.visibleFrameAX
        )
        let expected = FrameCalculator.rect(
            for: inferred,
            in: layout,
            containerRect: display.visibleFrameAX
        )
        if Self.framesAlign(initialFrame, expected, tolerance: min(tolerance, 16)) {
            return inferred
        }
        return nil
    }

    /// Returns all currently tracked snapped windows on `display` (scoped to `spaceID` when provided)
    /// whose live frames still align with `layout`.
    func alignedSnappedWindows(
        on display: DisplayInfo,
        spaceID: String? = nil,
        layout: GridLayout,
        excluding excludedKey: WindowKey? = nil,
        excludingBundleIDs excludedBundles: Set<String> = [],
        tolerance: CGFloat = 28
    ) -> [SnappedWindowEntry] {
        var result: [SnappedWindowEntry] = []
        var staleKeys: [WindowKey] = []

        for (key, entry) in snappedWindows {
            if key == excludedKey || entry.displayID != display.id {
                continue
            }
            if let spaceID, let entrySpaceID = entry.spaceID, entrySpaceID != spaceID {
                continue
            }
            if let bundleID = entry.window.bundleIdentifier, excludedBundles.contains(bundleID) {
                continue
            }
            guard let liveFrame = frame(of: entry.window) else {
                staleKeys.append(key)
                continue
            }
            let expected = FrameCalculator.rect(
                for: entry.target,
                in: layout,
                containerRect: display.visibleFrameAX
            )
            if Self.framesAlign(liveFrame, expected, tolerance: tolerance) {
                result.append(entry)
            }
        }

        for key in staleKeys {
            snappedWindows.removeValue(forKey: key)
        }
        return result
    }

    /// Realigns all currently snapped windows on `display` (scoped to `spaceID` when provided)
    /// after `layout` spacing, dividers, or mode change.
    func realignSnappedWindows(
        on display: DisplayInfo,
        spaceID: String? = nil,
        from previousLayout: GridLayout,
        to updatedLayout: GridLayout,
        excluding excludedKey: WindowKey? = nil,
        excludingBundleIDs excludedBundles: Set<String> = []
    ) {
        let aligned = alignedSnappedWindows(
            on: display,
            spaceID: spaceID,
            layout: previousLayout,
            excluding: excludedKey,
            excludingBundleIDs: excludedBundles
        )
        let kindChanged = previousLayout.kind != updatedLayout.kind
        for entry in aligned {
            let mappedTarget: SnapTarget
            if kindChanged, let liveFrame = frame(of: entry.window) {
                mappedTarget = FrameCalculator.nearestTarget(
                    for: liveFrame,
                    in: updatedLayout,
                    containerRect: display.visibleFrameAX
                )
            } else {
                mappedTarget = updatedLayout.clamped(entry.target)
            }
            let target = FrameCalculator.rect(
                for: mappedTarget,
                in: updatedLayout,
                containerRect: display.visibleFrameAX
            )
            _ = setFrame(
                target,
                for: entry.window,
                recordUndo: false,
                constrainingTo: display.visibleFrameAX
            )
            snappedWindows[entry.window.key] = SnappedWindowEntry(
                window: entry.window,
                displayID: display.id,
                spaceID: spaceID ?? entry.spaceID,
                target: mappedTarget
            )
        }
    }

    /// Temporarily suspends `AXEnhancedUserInterface` once per PID for a continuous resize session,
    /// returning the PIDs that had it enabled so the caller can restore them once when the session ends.
    /// Skipped whenever VoiceOver is active so assistive technologies are never disrupted.
    func suspendEnhancedUI(forPIDs pids: Set<pid_t>) -> Set<pid_t> {
        guard AccessibilityPermissions.isTrusted, !NSWorkspace.shared.isVoiceOverEnabled else {
            return []
        }
        var suspended = Set<pid_t>()
        for pid in pids {
            let appElement = AXUIElementCreateApplication(pid)
            applyShortTimeout(to: appElement)
            if booleanAttribute(Self.enhancedUserInterfaceAttribute, on: appElement) == true {
                AXUIElementSetAttributeValue(appElement, Self.enhancedUserInterfaceAttribute, kCFBooleanFalse)
                suspended.insert(pid)
            }
        }
        return suspended
    }

    /// Restores `AXEnhancedUserInterface` for PIDs previously returned by `suspendEnhancedUI(forPIDs:)`.
    func restoreEnhancedUI(forPIDs pids: Set<pid_t>) {
        guard AccessibilityPermissions.isTrusted, !pids.isEmpty else { return }
        for pid in pids {
            let appElement = AXUIElementCreateApplication(pid)
            applyShortTimeout(to: appElement)
            AXUIElementSetAttributeValue(appElement, Self.enhancedUserInterfaceAttribute, kCFBooleanTrue)
        }
    }

    private static func framesAlign(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        let a = lhs.standardized
        let b = rhs.standardized
        return abs(a.minX - b.minX) <= tolerance
            && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance
            && abs(a.maxY - b.maxY) <= tolerance
    }

    /// Applies `targetFrame` (in AX top-left coordinates) to `window`.
    ///
    /// Uses a move → resize → verify-position sequence and temporarily suspends
    /// `AXEnhancedUserInterface` on Chromium/Electron apps so transitions stay crisp and accurate.
    @discardableResult
    func setFrame(
        _ targetFrame: CGRect,
        for window: ManagedWindow,
        recordUndo: Bool = true,
        overrideUndoFrame: CGRect? = nil,
        constrainingTo visibleBounds: CGRect? = nil,
        manageEnhancedUI: Bool = true
    ) -> Bool {
        guard AccessibilityPermissions.isTrusted else { return false }

        if recordUndo, let priorFrame = overrideUndoFrame ?? frame(of: window) {
            frameHistory.record(priorFrame, for: window.key)
        }

        let appElement = AXUIElementCreateApplication(window.pid)
        applyShortTimeout(to: appElement)
        applyShortTimeout(to: window.element)

        let shouldToggleEnhancedUI = manageEnhancedUI && !NSWorkspace.shared.isVoiceOverEnabled
        let hadEnhancedUI = shouldToggleEnhancedUI
            && booleanAttribute(Self.enhancedUserInterfaceAttribute, on: appElement) == true
        if hadEnhancedUI {
            AXUIElementSetAttributeValue(appElement, Self.enhancedUserInterfaceAttribute, kCFBooleanFalse)
        }
        defer {
            if hadEnhancedUI {
                AXUIElementSetAttributeValue(appElement, Self.enhancedUserInterfaceAttribute, kCFBooleanTrue)
            }
        }

        let target = targetFrame.standardized
        let posApplied = setPosition(target.origin, on: window.element)
        let sizeApplied = setSize(target.size, on: window.element)

        // Second pass: if a window enforces a minimum size or crossed monitors during the move,
        // re-apply position (keeping it inside visibleBounds if provided) so it stays aligned cleanly.
        if let actual = frame(of: window) {
            var adjustedOrigin = target.origin
            if let bounds = visibleBounds {
                if actual.width > target.width {
                    adjustedOrigin.x = min(adjustedOrigin.x, bounds.maxX - actual.width)
                    adjustedOrigin.x = max(adjustedOrigin.x, bounds.minX)
                }
                if actual.height > target.height {
                    adjustedOrigin.y = min(adjustedOrigin.y, bounds.maxY - actual.height)
                    adjustedOrigin.y = max(adjustedOrigin.y, bounds.minY)
                }
            }
            if abs(actual.origin.x - adjustedOrigin.x) > 1.0 || abs(actual.origin.y - adjustedOrigin.y) > 1.0 {
                _ = setPosition(adjustedOrigin, on: window.element)
            }
        }

        return posApplied || sizeApplied
    }

    // MARK: - Private AX Helpers

    private func applyShortTimeout(to element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, Self.axMessagingTimeoutSeconds)
    }

    private func focusedWindow(for app: NSRunningApplication) -> ManagedWindow? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        applyShortTimeout(to: appElement)

        if let focused = elementAttribute(kAXFocusedWindowAttribute as CFString, on: appElement),
           isStandardMovableWindow(focused) {
            applyShortTimeout(to: focused)
            return ManagedWindow(
                element: focused,
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                appName: app.localizedName
            )
        }

        if let main = elementAttribute(kAXMainWindowAttribute as CFString, on: appElement),
           isStandardMovableWindow(main) {
            applyShortTimeout(to: main)
            return ManagedWindow(
                element: main,
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                appName: app.localizedName
            )
        }

        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement],
           let candidate = windows.first(where: { isStandardMovableWindow($0) }) {
            applyShortTimeout(to: candidate)
            return ManagedWindow(
                element: candidate,
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                appName: app.localizedName
            )
        }

        return nil
    }

    private func enclosingWindow(for element: AXUIElement) -> AXUIElement? {
        if stringAttribute(kAXRoleAttribute as CFString, on: element) == (kAXWindowRole as String) {
            return isStandardMovableWindow(element) ? element : nil
        }
        if let window = elementAttribute(kAXWindowAttribute as CFString, on: element),
           isStandardMovableWindow(window) {
            return window
        }

        // Walk up the parent chain for custom titlebars (e.g. Electron, SwiftUI, Xcode)
        // whose inner elements don't expose kAXWindowAttribute directly.
        var current = element
        for _ in 0..<12 {
            guard let parent = elementAttribute(kAXParentAttribute as CFString, on: current) else {
                break
            }
            if stringAttribute(kAXRoleAttribute as CFString, on: parent) == (kAXWindowRole as String) {
                return isStandardMovableWindow(parent) ? parent : nil
            }
            current = parent
        }
        return nil
    }

    private func isStandardMovableWindow(_ window: AXUIElement) -> Bool {
        if let subrole = stringAttribute(kAXSubroleAttribute as CFString, on: window) {
            let allowedSubroles: Set<String> = [
                kAXStandardWindowSubrole as String,
                kAXDialogSubrole as String,
                kAXSystemDialogSubrole as String,
                kAXFloatingWindowSubrole as String
            ]
            if !allowedSubroles.contains(subrole) {
                return false
            }
        }
        var isPositionSettable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(
            window,
            kAXPositionAttribute as CFString,
            &isPositionSettable
        )
        return status == .success && isPositionSettable.boolValue
    }

    private func position(of element: AXUIElement) -> CGPoint? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &valueRef) == .success,
              let raw = valueRef,
              CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = raw as! AXValue
        var point = CGPoint.zero
        return AXValueGetValue(axValue, .cgPoint, &point) ? point : nil
    }

    private func size(of element: AXUIElement) -> CGSize? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &valueRef) == .success,
              let raw = valueRef,
              CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = raw as! AXValue
        var size = CGSize.zero
        return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
    }

    @discardableResult
    private func setPosition(_ point: CGPoint, on element: AXUIElement) -> Bool {
        var mutablePoint = point
        guard let value = AXValueCreate(.cgPoint, &mutablePoint) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    private func setSize(_ size: CGSize, on element: AXUIElement) -> Bool {
        var mutableSize = size
        guard let value = AXValueCreate(.cgSize, &mutableSize) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    private func elementAttribute(_ attribute: CFString, on element: AXUIElement) -> AXUIElement? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &valueRef) == .success,
              let raw = valueRef,
              CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        return (raw as! AXUIElement)
    }

    private func stringAttribute(_ attribute: CFString, on element: AXUIElement) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &valueRef) == .success else {
            return nil
        }
        return valueRef as? String
    }

    private func booleanAttribute(_ attribute: CFString, on element: AXUIElement) -> Bool? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &valueRef) == .success else {
            return nil
        }
        return valueRef as? Bool
    }
}
