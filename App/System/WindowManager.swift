import AppKit
import ApplicationServices
import CoreGraphics
import GridCore
import OSLog

/// Stable hash key identifying an Accessibility window for undo tracking.
struct WindowKey: Hashable, Sendable {
    let pid: pid_t
    let elementHash: UInt
}

/// Outcome of a directional window focus request.
enum FocusNeighborResult: Equatable, Sendable {
    /// Keyboard focus moved to a neighbor window.
    case focused
    /// No eligible visible neighbor window exists in the requested direction on the display.
    case noNeighbor
    /// A neighbor window was found, but macOS or the target app did not accept focus in time.
    case failed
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
    /// Original pre-snap window size preserved across consecutive snaps for Drag-to-Unsnap restoration.
    let originalSize: CGSize?
}

/// Dynamically resolves `_AXUIElementGetWindow` to map an `AXUIElement` window to its `CGWindowID`.
private enum AXWindowIDBridge {
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let fn: GetWindowFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(handle, "_AXUIElementGetWindow") else {
            return nil
        }
        return unsafeBitCast(sym, to: GetWindowFn.self)
    }()

    static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let fn else { return nil }
        var wid: CGWindowID = 0
        guard fn(element, &wid) == .success, wid != 0 else { return nil }
        return wid
    }
}

/// Bridges window lifecycle notifications back to `WindowManager`.
private final class WindowRuleObserverBridge: @unchecked Sendable {
    weak var manager: WindowManager?

    init(manager: WindowManager) {
        self.manager = manager
    }
}

private func axWindowLifecycleCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let bridge = Unmanaged<WindowRuleObserverBridge>.fromOpaque(refcon).takeUnretainedValue()
    if notification as String != kAXWindowCreatedNotification as String {
        // Destroyed elements may no longer have a readable PID.
        Task { @MainActor [weak manager = bridge.manager] in
            manager?.onWindowMembershipChanged?()
        }
        return
    }
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    guard pid != 0 else { return }
    nonisolated(unsafe) let createdElement = element
    Task { @MainActor [weak manager = bridge.manager] in
        manager?.handleAXWindowCreated(element: createdElement, pid: pid)
    }
}

/// Reads and repositions macOS windows using `AXUIElement`, with Electron workarounds,
/// snapped-window tracking, undo history, window swapping, auto-tiling, and per-app rule observation.
@MainActor
final class WindowManager {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tessergrid.app",
        category: "WindowManager"
    )
    private static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface" as CFString
    private static let fullScreenAttribute = "AXFullScreen" as CFString
    /// Short IPC timeout (200ms) so unresponsive/hung apps never freeze the main actor or disable CGEventTap.
    private static let axMessagingTimeoutSeconds: Float = 0.20
    /// Upper bound on remembered rule-applied window keys so long-running apps cannot grow unboundedly.
    private static let maxRuleAppliedWindowKeys = 512
    /// Upper bound on tracked snapped window entries before evicting oldest stale/overflow entries.
    private static let maxSnappedWindowEntries = 256

    private var frameHistory = WindowFrameHistory<WindowKey>(maxEntriesPerWindow: 20, maxTrackedWindows: 200)
    private var snappedWindows: [WindowKey: SnappedWindowEntry] = [:]
    private var snappedWindowOrder: [WindowKey] = []
    private var ruleAppliedWindowKeys: Set<WindowKey> = []
    private var ruleAppliedWindowKeyOrder: [WindowKey] = []
    private var observedRuleBundleIDs: Set<String> = []
    private nonisolated(unsafe) var axObserversByPID: [pid_t: AXObserver] = [:]
    private var focusFallbackObservedPIDs: Set<pid_t> = []
    private nonisolated(unsafe) var retainedObserverBridge: Unmanaged<WindowRuleObserverBridge>?
    private(set) var lastExternalApplication: NSRunningApplication?
    private nonisolated(unsafe) var appActivationObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appLaunchObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appTerminationObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appHideObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appUnhideObserver: NSObjectProtocol?
    var onWindowMembershipChanged: (@MainActor () -> Void)?
    private var automaticTilingExclusions: Set<String>?
    var onExternalAppActivated: (@MainActor () -> Void)?
    var onWindowCandidateForRule: (@MainActor (ManagedWindow) -> Void)?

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
                    if self.shouldObserve(app), self.axObserversByPID[app.processIdentifier] == nil {
                        self.attachAXObserverIfNeeded(for: app)
                        self.onWindowMembershipChanged?()
                    }
                    self.onExternalAppActivated?()
                }
            }
        }

        appLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let launched = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self, let app = launched else { return }
                self.handleApplicationLaunched(app)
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
                if self.axObserversByPID[pid] != nil { self.onWindowMembershipChanged?() }
                self.pruneTrackedWindows(forPID: pid)
            }
        }

        appHideObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didHideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let hidden = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self, let app = hidden, self.automaticTilingExclusions != nil, self.shouldObserve(app) else { return }
                self.onWindowMembershipChanged?()
            }
        }

        appUnhideObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let unhidden = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self, let app = unhidden, self.automaticTilingExclusions != nil, self.shouldObserve(app) else { return }
                if self.axObserversByPID[app.processIdentifier] == nil {
                    self.attachAXObserverIfNeeded(for: app)
                }
                self.onWindowMembershipChanged?()
            }
        }
    }

    deinit {
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
        }
        if let appLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appLaunchObserver)
        }
        if let appTerminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appTerminationObserver)
        }
        if let appHideObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appHideObserver)
        }
        if let appUnhideObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appUnhideObserver)
        }
        for observer in axObserversByPID.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        axObserversByPID.removeAll()
        retainedObserverBridge?.release()
    }

    /// Removes tracked snapped windows and undo history belonging to a terminated process.
    func pruneTrackedWindows(forPID pid: pid_t) {
        snappedWindows = snappedWindows.filter { $0.key.pid != pid }
        snappedWindowOrder.removeAll { $0.pid == pid }
        ruleAppliedWindowKeys = ruleAppliedWindowKeys.filter { $0.pid != pid }
        ruleAppliedWindowKeyOrder.removeAll { $0.pid == pid }
        frameHistory.clear { $0.pid == pid }
        detachAXObserver(forPID: pid)
        if lastExternalApplication?.processIdentifier == pid {
            lastExternalApplication = nil
        }
    }

    /// Removes tracked snapped windows for a bundle identifier (e.g., when added to Excluded Apps).
    func removeTrackedWindows(forBundleID bundleID: String) {
        let targetBundle = bundleID.lowercased()
        let matchingKeys = Set(
            snappedWindows.compactMap { key, entry in
                entry.window.bundleIdentifier?.lowercased() == targetBundle ? key : nil
            }
        )
        for key in matchingKeys {
            snappedWindows.removeValue(forKey: key)
            frameHistory.clear(for: key)
        }
        if !matchingKeys.isEmpty {
            snappedWindowOrder.removeAll { matchingKeys.contains($0) }
        }
    }

    private static func normalizedBundleIDs(_ bundleIDs: Set<String>) -> Set<String> {
        Set(bundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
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
        if !excluded.isEmpty,
           let bundleID = app.bundleIdentifier?.lowercased(),
           Self.normalizedBundleIDs(excluded).contains(bundleID) {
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
        if !excluded.isEmpty,
           let bundleID = runningApp?.bundleIdentifier?.lowercased(),
           Self.normalizedBundleIDs(excluded).contains(bundleID) {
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

    func title(of window: ManagedWindow) -> String? {
        stringAttribute(kAXTitleAttribute as CFString, on: window.element)
    }

    /// Enumerates visible, resizable standard windows currently on-screen on `display` in front-to-back z-order,
    /// placing the currently focused external window first when it lives on `display`.
    func visibleStandardWindows(
        on display: DisplayInfo,
        excludingBundleIDs excluded: Set<String> = []
    ) -> [ManagedWindow] {
        visibleStandardWindowsWithFrames(on: display, excludingBundleIDs: excluded).map(\.window)
    }

    /// Automatic tiling must leave dialogs and floating utility windows alone.
    func automaticTilingCandidates(excluding: Set<String>) -> [(window: ManagedWindow, frame: CGRect)] {
        visibleStandardWindowsWithFrames(on: nil, excludingBundleIDs: excluding, requireStandardSubrole: true)
    }

    /// Internal helper returning visible standard windows alongside their already-fetched AX frames
    /// and caching `NSRunningApplication` per PID to eliminate duplicate IPC/process lookups.
    private func visibleStandardWindowsWithFrames(
        on display: DisplayInfo?,
        excludingBundleIDs excluded: Set<String> = [],
        requireStandardSubrole: Bool = false
    ) -> [(window: ManagedWindow, frame: CGRect)] {
        guard AccessibilityPermissions.isTrusted else { return [] }

        let normalizedExcluded = Self.normalizedBundleIDs(excluded)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawInfo = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        // Collect on-screen standard windows (layer 0) overlapping `display` in z-order,
        // caching `NSRunningApplication` per PID across both passes.
        var appsByPID: [pid_t: NSRunningApplication?] = [:]
        var orderedCGEntries: [(pid: pid_t, windowID: CGWindowID, bounds: CGRect)] = []
        for entry in rawInfo {
            guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0,
                  let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  let widNum = entry[kCGWindowNumber as String] as? NSNumber,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 80, bounds.height >= 80 else {
                continue
            }
            let pid = pid_t(pidNum.int32Value)
            guard pid != 0, pid != ownPID else { continue }
            if let display {
                let center = CGPoint(x: bounds.midX, y: bounds.midY)
                let intersection = display.frameAX.intersection(bounds)
                let overlapsMajority = !intersection.isNull
                    && (intersection.width * intersection.height) >= (bounds.width * bounds.height) * 0.45
                guard display.frameAX.contains(center) || overlapsMajority else { continue }
            }

            let app: NSRunningApplication?
            if let cachedApp = appsByPID[pid] {
                app = cachedApp
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)
                appsByPID[pid] = resolved
                app = resolved
            }
            if let bundleID = app?.bundleIdentifier?.lowercased(), normalizedExcluded.contains(bundleID) {
                continue
            }
            orderedCGEntries.append((pid: pid, windowID: CGWindowID(widNum.uint32Value), bounds: bounds))
        }

        // Cache AX windows per PID so we only query each process once
        var axWindowsByPID: [pid_t: [(window: ManagedWindow, cgID: CGWindowID?, frame: CGRect)]] = [:]
        var result: [(window: ManagedWindow, frame: CGRect)] = []
        var seenKeys = Set<WindowKey>()

        for cgEntry in orderedCGEntries {
            let candidates: [(window: ManagedWindow, cgID: CGWindowID?, frame: CGRect)]
            if let cached = axWindowsByPID[cgEntry.pid] {
                candidates = cached
            } else {
                let app = appsByPID[cgEntry.pid] ?? nil
                let discovered = app.map {
                    standardResizableWindows(for: $0, requireStandardSubrole: requireStandardSubrole)
                } ?? []
                let mapped = discovered.compactMap { win -> (ManagedWindow, CGWindowID?, CGRect)? in
                    guard let winFrame = frame(of: win) else { return nil }
                    return (win, cgWindowID(for: win), winFrame)
                }
                axWindowsByPID[cgEntry.pid] = mapped
                candidates = mapped
            }

            let matched = candidates.first(where: { $0.cgID == cgEntry.windowID })
                ?? candidates.first(where: { Self.framesAlign($0.frame, cgEntry.bounds, tolerance: 12) })

            if let match = matched, seenKeys.insert(match.window.key).inserted {
                result.append((window: match.window, frame: match.frame))
            }
        }

        // Ensure the currently focused window is first (Tile 1) if it appears in the list
        if let front = frontmostWindow(excludingBundleIDs: excluded),
           let idx = result.firstIndex(where: { $0.window.key == front.key }),
           idx > 0 {
            let focused = result.remove(at: idx)
            result.insert(focused, at: 0)
        }

        return result
    }

    /// Arranges `windows` sequentially across `layout`'s resolved tiles on `display` (wrapping if windows > tiles).
    @discardableResult
    func tileWindows(
        _ windows: [ManagedWindow],
        in layout: GridLayout,
        on display: DisplayInfo,
        spaceID: String? = nil,
        trackSnappedState: Bool = true
    ) -> Int {
        let tiles = FrameCalculator.tiles(for: layout, in: display.visibleFrameAX)
        guard !tiles.isEmpty, !windows.isEmpty else { return 0 }

        var tiledCount = 0
        for (index, window) in windows.enumerated() {
            let tile = tiles[index % tiles.count]
            let target: SnapTarget
            if let leafID = tile.leafID {
                target = .mosaic([leafID])
            } else if let span = tile.cellSpan {
                target = .regular(span)
            } else {
                continue
            }
            if snap(window, to: target, in: layout, on: display, spaceID: spaceID, trackSnappedState: trackSnappedState) {
                tiledCount += 1
            }
        }
        return tiledCount
    }

    func focusNeighbor(
        of primary: ManagedWindow,
        direction: GridDirection,
        on display: DisplayInfo,
        excludingBundleIDs excluded: Set<String>
    ) async -> FocusNeighborResult {
        guard let origin = frame(of: primary) else { return .noNeighbor }
        let candidates = visibleStandardWindowsWithFrames(on: display, excludingBundleIDs: excluded)
            .filter { $0.window.key != primary.key }
        guard let index = FrameCalculator.neighborIndex(
            from: origin,
            direction: direction,
            frames: candidates.map(\.frame)
        ) else {
            return .noNeighbor
        }

        let target = candidates[index].window
        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else {
            return .failed
        }

        let application = AXUIElementCreateApplication(target.pid)
        applyShortTimeout(to: application)
        applyShortTimeout(to: target.element)
        let targetWindowID = cgWindowID(for: target)

        let raiseTargetWindow = {
            // Some apps expose AXFocusedWindow as read-only but support AXMain on the window.
            if AXUIElementSetAttributeValue(application, kAXFocusedWindowAttribute as CFString, target.element) != .success {
                AXUIElementSetAttributeValue(target.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            AXUIElementPerformAction(target.element, kAXRaiseAction as CFString)
        }

        let wasActive = app.isActive
        raiseTargetWindow()
        if !wasActive {
            _ = app.activate()
            // Assert AXFrontmost as well so background accessory activation works reliably on macOS 14+.
            AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }

        var didRaiseAfterActivation = wasActive
        for attempt in 0...8 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard !Task.isCancelled else { return .noNeighbor }
            let isAppFrontmost = app.isActive
                || NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
            guard isAppFrontmost else { continue }
            if isWindowFocused(target, on: application, targetWindowID: targetWindowID) {
                return .focused
            }
            // If activating a multi-window app initially brought another window to front, raise the target once settled.
            if !didRaiseAfterActivation {
                raiseTargetWindow()
                didRaiseAfterActivation = true
            }
        }
        return .failed
    }

    private func isWindowFocused(
        _ target: ManagedWindow,
        on application: AXUIElement,
        targetWindowID: CGWindowID?
    ) -> Bool {
        let candidate = elementAttribute(kAXFocusedWindowAttribute as CFString, on: application)
            ?? elementAttribute(kAXMainWindowAttribute as CFString, on: application)
        guard let candidate else { return false }
        if CFEqual(candidate, target.element) { return true }
        if let targetWindowID, AXWindowIDBridge.windowID(for: candidate) == targetWindowID {
            return true
        }
        return false
    }

    /// Swaps `primary`'s grid tile/span with the adjacent snapped or visible window in `direction`.
    /// Returns the destination `SnapTarget` that `primary` moved into, or `nil` if no adjacent neighbor exists.
    @discardableResult
    func swap(
        _ primary: ManagedWindow,
        direction: GridDirection,
        in layout: GridLayout,
        on display: DisplayInfo,
        spaceID: String? = nil,
        excludingBundleIDs excluded: Set<String> = []
    ) -> SnapTarget? {
        guard isResizable(primary), let primaryFrame = frame(of: primary) else { return nil }
        let bounds = display.visibleFrameAX
        let primaryTarget = resolvedSnappedTarget(
            for: primary,
            initialFrame: primaryFrame,
            on: display,
            spaceID: spaceID,
            layout: layout
        ) ?? FrameCalculator.nearestTarget(for: primaryFrame, in: layout, containerRect: bounds)
        let primaryRect = FrameCalculator.rect(for: primaryTarget, in: layout, containerRect: bounds)

        let desiredNeighborTarget = FrameCalculator.movedTarget(
            primaryTarget,
            direction: direction,
            in: layout,
            containerRect: bounds
        )
        guard desiredNeighborTarget != primaryTarget else { return nil }
        let desiredNeighborRect = FrameCalculator.rect(for: desiredNeighborTarget, in: layout, containerRect: bounds)

        // Gather candidate windows from tracked snapped entries + visible on-screen windows on this display,
        // filtering out non-resizable windows and windows occupying `primaryTarget` behind `primary`.
        var candidates: [(window: ManagedWindow, target: SnapTarget, rect: CGRect)] = []
        var seenKeys: Set<WindowKey> = [primary.key]

        for entry in alignedSnappedWindows(
            on: display,
            spaceID: spaceID,
            layout: layout,
            excluding: primary.key,
            excludingBundleIDs: excluded
        ) {
            guard seenKeys.insert(entry.window.key).inserted else { continue }
            let clamped = layout.clamped(entry.target)
            guard clamped != primaryTarget, isResizable(entry.window) else { continue }
            let rect = FrameCalculator.rect(for: clamped, in: layout, containerRect: bounds)
            candidates.append((entry.window, clamped, rect))
        }

        for (visible, winFrame) in visibleStandardWindowsWithFrames(on: display, excludingBundleIDs: excluded) {
            guard seenKeys.insert(visible.key).inserted else { continue }
            let target = FrameCalculator.nearestTarget(for: winFrame, in: layout, containerRect: bounds)
            guard target != primaryTarget, isResizable(visible) else { continue }
            let rect = FrameCalculator.rect(for: target, in: layout, containerRect: bounds)
            candidates.append((visible, target, rect))
        }

        let isStrictlyInDirection: (CGRect) -> Bool = { rect in
            switch direction {
            case .left: rect.midX < primaryRect.midX - 2
            case .right: rect.midX > primaryRect.midX + 2
            case .up: rect.midY < primaryRect.midY - 2
            case .down: rect.midY > primaryRect.midY + 2
            }
        }

        // Prefer exact or strongly overlapping directional match for `desiredNeighborTarget`, else nearest directional neighbor
        let chosen: (window: ManagedWindow, target: SnapTarget, rect: CGRect)? =
            candidates.first(where: { $0.target == desiredNeighborTarget && isStrictlyInDirection($0.rect) })
            ?? candidates.first(where: { candidate in
                guard isStrictlyInDirection(candidate.rect) else { return false }
                let inter = candidate.rect.intersection(desiredNeighborRect)
                guard !inter.isNull else { return false }
                let desiredArea = max(1, desiredNeighborRect.width * desiredNeighborRect.height)
                return (inter.width * inter.height) / desiredArea >= 0.40
            })
            ?? candidates.filter { candidate in
                switch direction {
                case .left: candidate.rect.midX < primaryRect.minX + 2
                case .right: candidate.rect.midX > primaryRect.maxX - 2
                case .up: candidate.rect.midY < primaryRect.minY + 2
                case .down: candidate.rect.midY > primaryRect.maxY - 2
                }
            }.min { lhs, rhs in
                Self.directionalDistanceScore(from: primaryRect, to: lhs.rect, direction: direction)
                    < Self.directionalDistanceScore(from: primaryRect, to: rhs.rect, direction: direction)
            }

        guard let neighbor = chosen, neighbor.target != primaryTarget else {
            return nil
        }

        let movedPrimary = snap(primary, to: neighbor.target, in: layout, on: display, spaceID: spaceID)
        let movedNeighbor = snap(neighbor.window, to: primaryTarget, in: layout, on: display, spaceID: spaceID)
        return (movedPrimary || movedNeighbor) ? neighbor.target : nil
    }

    // MARK: - Per-App Auto-Snap Rule Observation

    private func shouldObserve(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .regular, !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bundle = app.bundleIdentifier?.lowercased() else { return false }
        return observedRuleBundleIDs.contains(bundle) || automaticTilingExclusions?.contains(bundle) == false
    }

    func updateObservedRuleBundleIDs(_ bundleIDs: Set<String>, automaticExclusions: Set<String>? = nil) {
        let normalizedAutomaticExclusions = automaticExclusions.map {
            Set($0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        }
        if automaticTilingExclusions != normalizedAutomaticExclusions {
            for pid in Array(axObserversByPID.keys) { detachAXObserver(forPID: pid) }
            automaticTilingExclusions = normalizedAutomaticExclusions
        }
        let normalized = Set(bundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        observedRuleBundleIDs = normalized

        guard AccessibilityPermissions.isTrusted, !normalized.isEmpty || normalizedAutomaticExclusions != nil else {
            for pid in Array(axObserversByPID.keys) {
                detachAXObserver(forPID: pid)
            }
            return
        }

        var wantedPIDs = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications
        where shouldObserve(app) {
            wantedPIDs.insert(app.processIdentifier)
            attachAXObserverIfNeeded(for: app)
        }

        for pid in Array(axObserversByPID.keys) where !wantedPIDs.contains(pid) {
            detachAXObserver(forPID: pid)
        }
    }

    func handleAXWindowCreated(element: AXUIElement, pid: pid_t) {
        guard AccessibilityPermissions.isTrusted else { return }
        applyShortTimeout(to: element)
        if automaticTilingExclusions != nil, isStandardWindowSubrole(element) {
            if let observer = axObserversByPID[pid] {
                observeWindowLifecycle(element, observer: observer, pid: pid)
            }
            onWindowMembershipChanged?()
        }
        guard !observedRuleBundleIDs.isEmpty else { return }
        guard let app = NSRunningApplication(processIdentifier: pid),
              let bid = app.bundleIdentifier?.lowercased(),
              observedRuleBundleIDs.contains(bid) else {
            return
        }
        // Brief settle delay so newly created windows finish exposing title, role, and frame
        nonisolated(unsafe) let targetElement = element
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !app.isTerminated else { return }
            guard self.isStandardMovableWindow(targetElement) else { return }
            let managed = ManagedWindow(
                element: targetElement,
                pid: pid,
                bundleIdentifier: app.bundleIdentifier,
                appName: app.localizedName
            )
            self.emitRuleCandidateIfUnseen(managed)
        }
    }

    private func handleApplicationLaunched(_ app: NSRunningApplication) {
        guard AccessibilityPermissions.isTrusted, shouldObserve(app) else { return }
        attachAXObserverIfNeeded(for: app)

        // Poll briefly for the launched app's initial window and retry AXObserver attachment
        // for apps (e.g. Electron/Chromium) whose AX server initializes asynchronously after launch.
        Task { @MainActor [weak self] in
            var appliedAnyWindow = false
            for delayMs in [180, 350, 600, 1000] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self, self.shouldObserve(app) else { return }
                if self.axObserversByPID[app.processIdentifier] == nil {
                    self.attachAXObserverIfNeeded(for: app)
                }
                if !appliedAnyWindow {
                    let windows = self.standardResizableWindows(for: app)
                    if !windows.isEmpty {
                        appliedAnyWindow = true
                        self.onWindowMembershipChanged?()
                        for win in windows {
                            self.emitRuleCandidateIfUnseen(win)
                        }
                    }
                }
                if appliedAnyWindow && self.axObserversByPID[app.processIdentifier] != nil {
                    return
                }
            }
        }
    }

    private func emitRuleCandidateIfUnseen(_ window: ManagedWindow) {
        guard let bundle = window.bundleIdentifier, observedRuleBundleIDs.contains(bundle.lowercased()),
              isResizable(window), !isMinimized(window.element) else { return }
        let key = window.key
        guard ruleAppliedWindowKeys.insert(key).inserted else { return }
        ruleAppliedWindowKeyOrder.append(key)
        if ruleAppliedWindowKeyOrder.count > Self.maxRuleAppliedWindowKeys {
            let overflow = ruleAppliedWindowKeyOrder.count - Self.maxRuleAppliedWindowKeys
            for evicted in ruleAppliedWindowKeyOrder.prefix(overflow) {
                ruleAppliedWindowKeys.remove(evicted)
            }
            ruleAppliedWindowKeyOrder.removeFirst(overflow)
        }
        onWindowCandidateForRule?(window)
    }

    private func recordSnappedEntry(_ entry: SnappedWindowEntry, for key: WindowKey) {
        let isNew = snappedWindows[key] == nil
        snappedWindows[key] = entry
        if isNew {
            snappedWindowOrder.append(key)
            if snappedWindowOrder.count > Self.maxSnappedWindowEntries {
                let overflow = snappedWindowOrder.count - Self.maxSnappedWindowEntries
                for evicted in snappedWindowOrder.prefix(overflow) {
                    snappedWindows.removeValue(forKey: evicted)
                }
                snappedWindowOrder.removeFirst(overflow)
            }
        }
    }

    private func attachAXObserverIfNeeded(for app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != 0, pid != ProcessInfo.processInfo.processIdentifier, axObserversByPID[pid] == nil else {
            return
        }
        var observerRef: AXObserver?
        guard AXObserverCreate(pid, axWindowLifecycleCallback, &observerRef) == .success,
              let observer = observerRef else {
            return
        }
        if retainedObserverBridge == nil {
            retainedObserverBridge = Unmanaged.passRetained(WindowRuleObserverBridge(manager: self))
        }
        guard let refcon = retainedObserverBridge?.toOpaque() else { return }
        let appElement = AXUIElementCreateApplication(pid)
        applyShortTimeout(to: appElement)
        let status = AXObserverAddNotification(
            observer,
            appElement,
            kAXWindowCreatedNotification as CFString,
            refcon
        )
        if status != .success && status != .notificationAlreadyRegistered {
            guard automaticTilingExclusions != nil, status == .notificationUnsupported else { return }
            observeFocusChanges(observer, pid: pid)
        }
        if automaticTilingExclusions != nil {
            // Include already minimized standard windows so restoring them also triggers a reflow,
            // while skipping popovers/sheets/dialogs that do not support window lifecycle notifications.
            for window in windowElements(of: appElement) {
                applyShortTimeout(to: window)
                guard isStandardWindowSubrole(window) else { continue }
                observeWindowLifecycle(window, observer: observer, pid: pid)
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObserversByPID[pid] = observer
    }

    static func registerLifecycleNotifications(_ register: (String) -> AXError) -> Bool {
        var complete = true
        for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            let status = register(name)
            if status != .success && status != .notificationAlreadyRegistered { complete = false }
        }
        return complete
    }

    private func isStandardWindowSubrole(_ window: AXUIElement) -> Bool {
        stringAttribute(kAXSubroleAttribute as CFString, on: window) == (kAXStandardWindowSubrole as String)
    }

    private func observeWindowLifecycle(_ window: AXUIElement, observer: AXObserver, pid: pid_t) {
        guard let refcon = retainedObserverBridge?.toOpaque() else { return }
        let complete = Self.registerLifecycleNotifications { name in
            AXObserverAddNotification(observer, window, name as CFString, refcon)
        }
        if !complete { observeFocusChanges(observer, pid: pid) }
    }

    private func observeFocusChanges(_ observer: AXObserver, pid: pid_t) {
        guard let refcon = retainedObserverBridge?.toOpaque(),
              focusFallbackObservedPIDs.insert(pid).inserted else { return }
        // Some apps expose only application-level focus changes. Membership comparison ignores simple focus shifts.
        let app = AXUIElementCreateApplication(pid)
        applyShortTimeout(to: app)
        let fallback = AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, refcon)
        if fallback != .success && fallback != .notificationAlreadyRegistered {
            Self.logger.debug("Window lifecycle observation is incomplete for PID \(pid)")
        }
    }

    private func detachAXObserver(forPID pid: pid_t) {
        focusFallbackObservedPIDs.remove(pid)
        guard let observer = axObserversByPID.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func windowElements(of appElement: AXUIElement) -> [AXUIElement] {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let elements = windowsRef as? [AXUIElement] else {
            return []
        }
        return elements
    }

    private func standardResizableWindows(
        for app: NSRunningApplication,
        requireStandardSubrole: Bool = false
    ) -> [ManagedWindow] {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        applyShortTimeout(to: appElement)
        return windowElements(of: appElement).compactMap { element -> ManagedWindow? in
            applyShortTimeout(to: element)
            guard isStandardMovableWindow(element, requireStandardSubrole: requireStandardSubrole),
                  !isMinimized(element) else { return nil }
            let managed = ManagedWindow(
                element: element,
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                appName: app.localizedName
            )
            return isResizable(managed) ? managed : nil
        }
    }

    private func isMinimized(_ element: AXUIElement) -> Bool {
        booleanAttribute(kAXMinimizedAttribute as CFString, on: element) == true
    }

    private static func directionalDistanceScore(
        from origin: CGRect,
        to candidate: CGRect,
        direction: GridDirection
    ) -> CGFloat {
        switch direction {
        case .left:
            let primaryGap = max(0, origin.minX - candidate.maxX)
            let overlap = max(0, min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY))
            let perp = abs(origin.midY - candidate.midY)
            return primaryGap * 4.0 + (overlap > 0 ? perp * 0.25 : perp * 2.0 + 500)
        case .right:
            let primaryGap = max(0, candidate.minX - origin.maxX)
            let overlap = max(0, min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY))
            let perp = abs(origin.midY - candidate.midY)
            return primaryGap * 4.0 + (overlap > 0 ? perp * 0.25 : perp * 2.0 + 500)
        case .up:
            let primaryGap = max(0, origin.minY - candidate.maxY)
            let overlap = max(0, min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX))
            let perp = abs(origin.midX - candidate.midX)
            return primaryGap * 4.0 + (overlap > 0 ? perp * 0.25 : perp * 2.0 + 500)
        case .down:
            let primaryGap = max(0, candidate.minY - origin.maxY)
            let overlap = max(0, min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX))
            let perp = abs(origin.midX - candidate.midX)
            return primaryGap * 4.0 + (overlap > 0 ? perp * 0.25 : perp * 2.0 + 500)
        }
    }

    func canUndo(for window: ManagedWindow) -> Bool {
        frameHistory.canUndo(for: window.key)
    }

    func isSnapped(_ window: ManagedWindow) -> Bool {
        snappedWindows[window.key] != nil
    }

    func snappedEntry(for window: ManagedWindow) -> SnappedWindowEntry? {
        snappedWindows[window.key]
    }

    func clearSnappedState(for window: ManagedWindow) {
        let key = window.key
        if snappedWindows.removeValue(forKey: key) != nil {
            snappedWindowOrder.removeAll { $0 == key }
        }
    }

    func cgWindowID(for window: ManagedWindow) -> CGWindowID? {
        AXWindowIDBridge.windowID(for: window.element)
    }

    func isResizable(_ window: ManagedWindow) -> Bool {
        var isSizeSettable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(
            window.element,
            kAXSizeAttribute as CFString,
            &isSizeSettable
        )
        return status == .success && isSizeSettable.boolValue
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
        overrideUndoFrame: CGRect? = nil,
        trackSnappedState: Bool = true
    ) -> Bool {
        guard isResizable(window) else { return false }

        let priorOriginalSize = snappedWindows[window.key]?.originalSize
            ?? overrideUndoFrame?.size
            ?? frame(of: window)?.size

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
            if trackSnappedState {
                recordSnappedEntry(
                    SnappedWindowEntry(
                        window: window,
                        displayID: display.id,
                        spaceID: spaceID,
                        target: clampedTarget,
                        originalSize: priorOriginalSize
                    ),
                    for: window.key
                )
            } else {
                clearSnappedState(for: window)
            }
        }
        return applied
    }

    /// Centers `window` inside `display.visibleFrameAX` respecting `outerMargin`, keeping its current size
    /// (clamped only if larger than usable bounds). Works for both resizable and fixed-size windows.
    @discardableResult
    func center(
        _ window: ManagedWindow,
        on display: DisplayInfo,
        outerMargin: Double
    ) -> Bool {
        guard let currentFrame = frame(of: window) else { return false }
        let centered = FrameCalculator.centeredRect(
            for: currentFrame.size,
            in: display.visibleFrameAX,
            outerMargin: outerMargin
        )
        clearSnappedState(for: window)
        return setFrame(
            centered,
            for: window,
            recordUndo: true,
            overrideUndoFrame: currentFrame,
            constrainingTo: display.visibleFrameAX
        )
    }

    /// Restores a snapped window's pre-snap size when the user drags it away normally (without snap trigger),
    /// keeping the titlebar anchored near `pointerLocation` so the drag continues smoothly.
    @discardableResult
    func restoreSizeOnUnsnap(
        for window: ManagedWindow,
        pointerLocation: CGPoint,
        on display: DisplayInfo?
    ) -> Bool {
        guard let entry = snappedWindows.removeValue(forKey: window.key),
              let originalSize = entry.originalSize,
              let liveFrame = frame(of: window),
              isResizable(window) else {
            snappedWindowOrder.removeAll { $0 == window.key }
            return false
        }
        snappedWindowOrder.removeAll { $0 == window.key }

        var restoredSize = originalSize
        if let bounds = display?.visibleFrameAX {
            restoredSize.width = min(restoredSize.width, max(1, bounds.width))
            restoredSize.height = min(restoredSize.height, max(1, bounds.height))
        }

        let sizeDiffers = abs(liveFrame.width - restoredSize.width) > 4.0
            || abs(liveFrame.height - restoredSize.height) > 4.0
        guard sizeDiffers else { return false }

        // Keep horizontal grab proportion under the cursor so the window doesn't jump away from the pointer
        let fractionX: CGFloat = liveFrame.width > 1
            ? min(max((pointerLocation.x - liveFrame.minX) / liveFrame.width, 0.1), 0.9)
            : 0.5
        var newOriginX = (pointerLocation.x - fractionX * restoredSize.width).rounded()
        var newOriginY = liveFrame.minY.rounded()

        if let bounds = display?.visibleFrameAX {
            newOriginX = min(max(newOriginX, bounds.minX), max(bounds.minX, bounds.maxX - restoredSize.width))
            newOriginY = min(max(newOriginY, bounds.minY), max(bounds.minY, bounds.maxY - restoredSize.height))
        }

        let restoredFrame = CGRect(
            origin: CGPoint(x: newOriginX, y: newOriginY),
            size: restoredSize
        )
        return setFrame(
            restoredFrame,
            for: window,
            recordUndo: false,
            constrainingTo: display?.visibleFrameAX
        )
    }

    /// Updates a tracked snapped window's Space/display metadata (e.g., after moving it to another Desktop).
    func updateTrackedSpace(
        for window: ManagedWindow,
        displayID: String,
        spaceID: String?,
        target: SnapTarget? = nil
    ) {
        if let existing = snappedWindows[window.key] {
            snappedWindows[window.key] = SnappedWindowEntry(
                window: window,
                displayID: displayID,
                spaceID: spaceID,
                target: target ?? existing.target,
                originalSize: existing.originalSize
            )
        }
    }

    /// Realigns all tracked snapped windows belonging to `display` (and optional `spaceID`) to `display.visibleFrameAX`
    /// after screen parameters, resolution, or Dock geometry change.
    func realignAllTrackedWindows(
        on display: DisplayInfo,
        spaceID: String?,
        layout: GridLayout,
        excludingBundleIDs excludedBundles: Set<String> = []
    ) {
        let normalizedExcluded = Self.normalizedBundleIDs(excludedBundles)
        var staleKeys: [WindowKey] = []
        for (key, entry) in snappedWindows {
            guard entry.displayID == display.id else { continue }
            if let spaceID, let entrySpaceID = entry.spaceID, entrySpaceID != spaceID {
                continue
            }
            if let bundleID = entry.window.bundleIdentifier?.lowercased(), normalizedExcluded.contains(bundleID) {
                continue
            }
            guard frame(of: entry.window) != nil else {
                staleKeys.append(key)
                continue
            }
            if isMinimized(entry.window.element)
                || booleanAttribute(Self.fullScreenAttribute, on: entry.window.element) == true {
                continue
            }
            let clamped = layout.clamped(entry.target)
            let targetFrame = FrameCalculator.rect(
                for: clamped,
                in: layout,
                containerRect: display.visibleFrameAX
            )
            _ = setFrame(
                targetFrame,
                for: entry.window,
                recordUndo: false,
                constrainingTo: display.visibleFrameAX
            )
            snappedWindows[key] = SnappedWindowEntry(
                window: entry.window,
                displayID: display.id,
                spaceID: spaceID ?? entry.spaceID,
                target: clamped,
                originalSize: entry.originalSize
            )
        }
        if !staleKeys.isEmpty {
            let staleSet = Set(staleKeys)
            for key in staleKeys {
                snappedWindows.removeValue(forKey: key)
            }
            snappedWindowOrder.removeAll { staleSet.contains($0) }
        }
    }

    /// Restores the most recent pre-snap frame for `window`.
    @discardableResult
    func undoLastSnap(for window: ManagedWindow) -> Bool {
        guard let previousFrame = frameHistory.popLast(for: window.key) else {
            return false
        }
        clearSnappedState(for: window)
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
        let normalizedExcluded = Self.normalizedBundleIDs(excludedBundles)
        var result: [SnappedWindowEntry] = []
        var staleKeys: [WindowKey] = []

        for (key, entry) in snappedWindows {
            if key == excludedKey || entry.displayID != display.id {
                continue
            }
            if let spaceID, let entrySpaceID = entry.spaceID, entrySpaceID != spaceID {
                continue
            }
            if let bundleID = entry.window.bundleIdentifier?.lowercased(), normalizedExcluded.contains(bundleID) {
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

        if !staleKeys.isEmpty {
            let staleSet = Set(staleKeys)
            for key in staleKeys {
                snappedWindows.removeValue(forKey: key)
            }
            snappedWindowOrder.removeAll { staleSet.contains($0) }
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
                target: mappedTarget,
                originalSize: entry.originalSize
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
    /// Pass `verifyFrame: false` during high-frequency live linked-resize ticks to avoid extra readback IPC.
    @discardableResult
    func setFrame(
        _ targetFrame: CGRect,
        for window: ManagedWindow,
        recordUndo: Bool = true,
        overrideUndoFrame: CGRect? = nil,
        constrainingTo visibleBounds: CGRect? = nil,
        manageEnhancedUI: Bool = true,
        verifyFrame: Bool = true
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

        // Second pass: if a window crossed monitors (mixed DPI/bounds clamping) or enforces a minimum size,
        // re-apply size once if needed and then verify/constrain position inside visibleBounds.
        if verifyFrame, var actual = frame(of: window) {
            if sizeApplied && (abs(actual.width - target.width) > 2.0 || abs(actual.height - target.height) > 2.0) {
                _ = setSize(target.size, on: window.element)
                if let refreshed = frame(of: window) {
                    actual = refreshed
                }
            }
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

    private func isStandardMovableWindow(_ window: AXUIElement, requireStandardSubrole: Bool = false) -> Bool {
        if booleanAttribute(Self.fullScreenAttribute, on: window) == true {
            return false
        }
        let subrole = stringAttribute(kAXSubroleAttribute as CFString, on: window)
        if requireStandardSubrole {
            guard subrole == (kAXStandardWindowSubrole as String) else { return false }
        } else if let subrole {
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
