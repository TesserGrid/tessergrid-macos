import AppKit
import CoreGraphics
import Foundation
import GridCore
import os
import OSLog

/// Configuration snapshot provided to `DragMonitor` by `AppModel`.
struct DragMonitorConfiguration: Sendable {
    let isEnabled: Bool
    let settings: AppSettings
    let excludedBundleIDs: Set<String>
    let layoutForDisplay: @MainActor (String) -> GridLayout
    let activeSpaceIDForDisplay: @MainActor (String) -> String?
    let activeSpaceNameForDisplay: @MainActor (String) -> String?
    let onLiveLayoutUpdated: @MainActor (GridLayout, DisplayInfo, String?, Bool) -> Void

    init(
        isEnabled: Bool,
        settings: AppSettings,
        excludedBundleIDs: Set<String>? = nil,
        layoutForDisplay: @escaping @MainActor (String) -> GridLayout,
        activeSpaceIDForDisplay: @escaping @MainActor (String) -> String?,
        activeSpaceNameForDisplay: @escaping @MainActor (String) -> String?,
        onLiveLayoutUpdated: @escaping @MainActor (GridLayout, DisplayInfo, String?, Bool) -> Void
    ) {
        self.isEnabled = isEnabled
        self.settings = settings
        self.excludedBundleIDs = excludedBundleIDs ?? Set(settings.excludedBundleIdentifiers)
        self.layoutForDisplay = layoutForDisplay
        self.activeSpaceIDForDisplay = activeSpaceIDForDisplay
        self.activeSpaceNameForDisplay = activeSpaceNameForDisplay
        self.onLiveLayoutUpdated = onLiveLayoutUpdated
    }
}

private struct RawDragEvent: Sendable {
    let type: CGEventType
    let location: CGPoint
    let flags: CGEventFlags
    let keyCode: Int64
}

/// Bridges the C-function `CGEventTap` callback safely to an ordered `AsyncStream` without blocking input.
/// Tracks left-mouse-down state atomically so modifier/Escape events never wake the MainActor when idle.
private final class EventTapBridge: @unchecked Sendable {
    private let stateLock = OSAllocatedUnfairLock()
    private var _machPort: CFMachPort?
    private var _isMouseDown: Bool = false
    let continuation: AsyncStream<RawDragEvent>.Continuation

    init(continuation: AsyncStream<RawDragEvent>.Continuation) {
        self.continuation = continuation
    }

    var machPort: CFMachPort? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _machPort
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            _machPort = newValue
        }
    }

    var isMouseDown: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isMouseDown
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            _isMouseDown = newValue
        }
    }
}

private func dragMonitorEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let bridge = Unmanaged<EventTapBridge>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let port = bridge.machPort {
            CGEvent.tapEnable(tap: port, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }

    switch type {
    case .leftMouseDown:
        bridge.isMouseDown = true
        bridge.continuation.yield(
            RawDragEvent(type: type, location: event.location, flags: event.flags, keyCode: 0)
        )
    case .leftMouseUp:
        bridge.isMouseDown = false
        bridge.continuation.yield(
            RawDragEvent(type: type, location: event.location, flags: event.flags, keyCode: 0)
        )
    case .leftMouseDragged:
        guard bridge.isMouseDown else { return Unmanaged.passUnretained(event) }
        bridge.continuation.yield(
            RawDragEvent(type: type, location: event.location, flags: event.flags, keyCode: 0)
        )
    case .flagsChanged, .rightMouseDown:
        // Only wake the MainActor when a mouse drag is potentially in progress.
        guard bridge.isMouseDown else { return Unmanaged.passUnretained(event) }
        bridge.continuation.yield(
            RawDragEvent(type: type, location: event.location, flags: event.flags, keyCode: 0)
        )
    case .keyDown:
        guard bridge.isMouseDown else { return Unmanaged.passUnretained(event) }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Only forward Escape (53) so normal typing never adds traffic to the drag event stream.
        if keyCode == 53 {
            bridge.continuation.yield(
                RawDragEvent(type: type, location: event.location, flags: event.flags, keyCode: keyCode)
            )
        }
    default:
        break
    }

    return Unmanaged.passUnretained(event)
}

/// Monitors global mouse drags and modifier keys to:
/// 1. Detect real window moves, show the snap overlay, and snap windows on drop.
/// 2. Detect edge resizes on snapped windows and realign neighboring snapped windows in real time.
@MainActor
final class DragMonitor {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tessergrid.app",
        category: "DragMonitor"
    )

    private struct LinkedResizeSession {
        let display: DisplayInfo
        let spaceID: String?
        let baseLayout: GridLayout
        var latestLayout: GridLayout
        let windowTarget: SnapTarget
        let neighbors: [SnappedWindowEntry]
        var suspendedEnhancedUIPIDs: Set<pid_t> = []
        var movedColumnDivider: Int?
        var movedRowDivider: Int?
        var movedSplitIDs: Set<UUID> = []
    }

    private struct DragSession {
        var window: ManagedWindow?
        var initialFrame: CGRect?
        let mouseDownLocation: CGPoint
        let mouseDownFlags: CGEventFlags
        var latestLocation: CGPoint
        var latestFlags: CGEventFlags
        var isConfirmedWindowDrag: Bool = false
        var dragConfirmedTime: TimeInterval?
        var linkedResize: LinkedResizeSession?
        var isCancelled: Bool = false
        var isEdgeOverlayTriggered: Bool = false
        var edgeSnapDirection: GridDirection?
        var sweepAnchorTarget: SnapTarget?
        var activeDisplay: DisplayInfo?
        var activeTarget: SnapTarget?
        var isOverlayShowing: Bool = false
        /// Per-display layout & workspace label cached for the duration of this drag session.
        var cachedDisplayID: String?
        var cachedLayout: GridLayout?
        var cachedWorkspaceName: String?
    }

    private let displayManager: DisplayManager
    private let windowManager: WindowManager
    private let overlayController: OverlayWindowController
    private let configurationProvider: @MainActor () -> DragMonitorConfiguration

    private nonisolated(unsafe) var retainedBridge: Unmanaged<EventTapBridge>?
    private nonisolated(unsafe) var eventTapPort: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    private nonisolated(unsafe) var fallbackGlobalMonitor: Any?
    private nonisolated(unsafe) var eventConsumerTask: Task<Void, Never>?
    private nonisolated(unsafe) var eventContinuation: AsyncStream<RawDragEvent>.Continuation?
    private nonisolated(unsafe) var pendingSettleTask: Task<Void, Never>?
    private nonisolated(unsafe) var activationDelayTask: Task<Void, Never>?

    private var session: DragSession?
    private var lastFrameCheckTime: TimeInterval = 0
    private var lastLinkedResizeUpdateTime: TimeInterval = 0
    private var lastOverlayUpdateTime: TimeInterval = 0
    private var lastOverlayLocation: CGPoint = .zero
    private var lastOverlayFlags: CGEventFlags = []

    private(set) var isRunning: Bool = false
    private(set) var monitorMode: String = "Stopped"
    /// Temporarily suppresses event processing during programmatic drag-and-switch Space moves.
    var isSyntheticDragInProgress: Bool = false {
        didSet {
            if isSyntheticDragInProgress {
                cancelSession()
            }
        }
    }

    init(
        displayManager: DisplayManager,
        windowManager: WindowManager,
        overlayController: OverlayWindowController,
        configurationProvider: @escaping @MainActor () -> DragMonitorConfiguration
    ) {
        self.displayManager = displayManager
        self.windowManager = windowManager
        self.overlayController = overlayController
        self.configurationProvider = configurationProvider
    }

    deinit {
        pendingSettleTask?.cancel()
        activationDelayTask?.cancel()
        eventContinuation?.finish()
        eventConsumerTask?.cancel()
        if let fallbackGlobalMonitor {
            NSEvent.removeMonitor(fallbackGlobalMonitor)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let port = eventTapPort {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        retainedBridge?.release()
    }

    /// Cancels any queued post-drop settle verification (e.g., when the user immediately triggers Undo).
    func cancelPendingSettle() {
        pendingSettleTask?.cancel()
        pendingSettleTask = nil
    }

    /// Starts global drag monitoring using an Accessibility-backed `CGEventTap` (`.defaultTap`),
    /// falling back to `NSEvent.addGlobalMonitorForEvents` if needed.
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard AccessibilityPermissions.isTrusted else {
            Self.logger.notice("DragMonitor not started: Accessibility permission not granted.")
            return false
        }

        let (stream, continuation) = AsyncStream.makeStream(
            of: RawDragEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        self.eventContinuation = continuation
        self.eventConsumerTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                self.handleEvent(type: event.type, location: event.location, flags: event.flags, keyCode: event.keyCode)
            }
        }

        if startCGEventTap(continuation: continuation) {
            isRunning = true
            monitorMode = "CGEventTap"
            Self.logger.info("DragMonitor started using CGEventTap (.defaultTap).")
            return true
        }

        if startGlobalNSEventFallback(continuation: continuation) {
            isRunning = true
            monitorMode = "NSEvent"
            Self.logger.info("DragMonitor started using NSEvent global monitor fallback.")
            return true
        }

        stop()
        Self.logger.error("DragMonitor failed to start.")
        return false
    }

    func stop() {
        cancelSession()
        cancelPendingSettle()
        eventContinuation?.finish()
        eventContinuation = nil
        eventConsumerTask?.cancel()
        eventConsumerTask = nil

        if let fallbackGlobalMonitor {
            NSEvent.removeMonitor(fallbackGlobalMonitor)
            self.fallbackGlobalMonitor = nil
        }

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let port = eventTapPort {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
            eventTapPort = nil
        }
        if let retained = retainedBridge {
            retained.release()
            retainedBridge = nil
        }
        isRunning = false
        monitorMode = "Stopped"
    }

    // MARK: - Tap Setup

    private func startCGEventTap(continuation: AsyncStream<RawDragEvent>.Continuation) -> Bool {
        let eventMask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)

        let bridge = EventTapBridge(continuation: continuation)
        let retained = Unmanaged.passRetained(bridge)
        let userInfo = retained.toOpaque()

        // Use `.defaultTap` (Accessibility permission) rather than `.listenOnly` (which requires
        // a separate Input Monitoring permission on macOS 15+). We pass every event through unchanged.
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: dragMonitorEventTapCallback,
            userInfo: userInfo
        ) else {
            retained.release()
            return false
        }

        bridge.machPort = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        self.retainedBridge = retained
        self.eventTapPort = port
        self.runLoopSource = source
        return true
    }

    private func startGlobalNSEventFallback(continuation: AsyncStream<RawDragEvent>.Continuation) -> Bool {
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
            .rightMouseDown,
            .flagsChanged,
            .keyDown
        ]
        let mouseDownState = OSAllocatedUnfairLock(initialState: false)
        fallbackGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            guard let cgEvent = event.cgEvent else { return }
            switch cgEvent.type {
            case .leftMouseDown:
                mouseDownState.withLock { $0 = true }
                continuation.yield(
                    RawDragEvent(type: cgEvent.type, location: cgEvent.location, flags: cgEvent.flags, keyCode: 0)
                )
            case .leftMouseUp:
                mouseDownState.withLock { $0 = false }
                continuation.yield(
                    RawDragEvent(type: cgEvent.type, location: cgEvent.location, flags: cgEvent.flags, keyCode: 0)
                )
            case .leftMouseDragged, .flagsChanged, .rightMouseDown:
                guard mouseDownState.withLock({ $0 }) else { return }
                continuation.yield(
                    RawDragEvent(type: cgEvent.type, location: cgEvent.location, flags: cgEvent.flags, keyCode: 0)
                )
            case .keyDown:
                guard mouseDownState.withLock({ $0 }) else { return }
                let code = cgEvent.getIntegerValueField(.keyboardEventKeycode)
                guard code == 53 else { return }
                continuation.yield(
                    RawDragEvent(type: cgEvent.type, location: cgEvent.location, flags: cgEvent.flags, keyCode: code)
                )
            default:
                break
            }
        }
        return fallbackGlobalMonitor != nil
    }

    // MARK: - Event Handling

    func handleEvent(type: CGEventType, location: CGPoint, flags: CGEventFlags, keyCode: Int64 = 0) {
        guard !isSyntheticDragInProgress else { return }

        // Fast path: when no drag session is active, only `leftMouseDown` can start one.
        // Avoids calling `configurationProvider()` and `AXIsProcessTrusted()` on idle events.
        if type != .leftMouseDown && session == nil {
            return
        }

        let config = configurationProvider()
        guard AccessibilityPermissions.isTrusted, !config.settings.isPaused else {
            if session != nil {
                cancelSession()
            }
            return
        }

        let linkedResizeAllowed = config.settings.enableLinkedWindowResizing && !config.settings.lockGridLayout
        let unsnapAllowed = config.settings.restoreSizeOnUnsnap
        guard config.isEnabled || linkedResizeAllowed || unsnapAllowed else {
            if session != nil {
                cancelSession()
            }
            return
        }

        switch type {
        case .leftMouseDown:
            handleLeftMouseDown(at: location, flags: flags, config: config)
        case .leftMouseDragged:
            handleLeftMouseDragged(at: location, flags: flags, config: config)
        case .flagsChanged:
            handleFlagsChanged(at: location, flags: flags, config: config)
        case .rightMouseDown:
            if session != nil {
                cancelActiveDragOverlayOrSession()
            }
        case .keyDown:
            if keyCode == 53, session?.isOverlayShowing == true {
                cancelActiveDragOverlayOrSession()
            }
        case .leftMouseUp:
            handleLeftMouseUp(at: location, flags: flags, config: config)
        default:
            break
        }
    }

    private func handleLeftMouseDown(
        at location: CGPoint,
        flags: CGEventFlags,
        config: DragMonitorConfiguration
    ) {
        cancelSession()
        cancelPendingSettle()

        let excluded = config.excludedBundleIDs
        var candidate = windowManager.window(atAXPoint: location, excludingBundleIDs: excluded)
        if candidate == nil,
           let front = windowManager.frontmostWindow(excludingBundleIDs: excluded),
           let frontFrame = windowManager.frame(of: front),
           frontFrame.insetBy(dx: -8, dy: -8).contains(location) {
            candidate = front
        }

        let initialFrame = candidate.flatMap { windowManager.frame(of: $0) }
        session = DragSession(
            window: candidate,
            initialFrame: initialFrame,
            mouseDownLocation: location,
            mouseDownFlags: flags,
            latestLocation: location,
            latestFlags: flags
        )
        lastFrameCheckTime = ProcessInfo.processInfo.systemUptime
        lastLinkedResizeUpdateTime = 0
        lastOverlayUpdateTime = 0
        lastOverlayLocation = location
        lastOverlayFlags = flags
    }

    private func handleLeftMouseDragged(
        at location: CGPoint,
        flags: CGEventFlags,
        config: DragMonitorConfiguration
    ) {
        guard var currentSession = session, !currentSession.isCancelled else { return }
        currentSession.latestLocation = location
        currentSession.latestFlags = flags
        session = currentSession

        // Branch 1: Active linked window resize (blocked if grid is locked or sweep/trigger modifiers are pressed)
        if currentSession.linkedResize != nil {
            if config.settings.lockGridLayout
                || Self.shouldSuppressLinkedResize(
                    flags: flags,
                    dragTrigger: config.settings.dragTrigger,
                    sweepModifier: config.settings.sweepModifier,
                    isDragToSnapEnabled: config.isEnabled
                ) {
                return
            }
            updateLinkedResize(config: config, force: false)
            return
        }

        // Branch 2: Classify drag into either a window move OR a window edge resize
        if !currentSession.isConfirmedWindowDrag {
            let dragDistance = hypot(
                location.x - currentSession.mouseDownLocation.x,
                location.y - currentSession.mouseDownLocation.y
            )
            guard dragDistance >= 4.0 else { return }

            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastFrameCheckTime >= 0.025 else { return }
            lastFrameCheckTime = now

            guard classifyDragGesture(at: location, flags: flags, config: config) else { return }

            // Re-read after classification
            if session?.linkedResize != nil {
                updateLinkedResize(config: config, force: true)
                return
            }
        }

        guard config.isEnabled, let activeSession = session, activeSession.isConfirmedWindowDrag else { return }

        // Throttle high-frequency (120Hz+) mouse drag updates when modifier flags haven't changed
        // and the overlay is already showing, while keeping initial reveal and modifier toggles instant.
        let now = ProcessInfo.processInfo.systemUptime
        if activeSession.isOverlayShowing && flags == lastOverlayFlags {
            let moved = hypot(location.x - lastOverlayLocation.x, location.y - lastOverlayLocation.y)
            if moved < 2.0 || (now - lastOverlayUpdateTime) < 0.014 {
                return
            }
        }
        lastOverlayUpdateTime = now
        lastOverlayLocation = location
        lastOverlayFlags = flags

        updateOverlay(at: location, flags: flags, config: config)
    }

    private func handleFlagsChanged(
        at location: CGPoint,
        flags: CGEventFlags,
        config: DragMonitorConfiguration
    ) {
        guard config.isEnabled, var currentSession = session, !currentSession.isCancelled else { return }
        currentSession.latestLocation = location
        currentSession.latestFlags = flags
        session = currentSession
        guard currentSession.linkedResize == nil else { return }
        if !currentSession.isConfirmedWindowDrag {
            guard classifyDragGesture(at: location, flags: flags, config: config) else { return }
            guard session?.isConfirmedWindowDrag == true else { return }
        }
        updateOverlay(at: location, flags: flags, config: config)
    }

    /// Returns `true` only when `live` changed size relative to `initial` while keeping the
    /// opposite edge anchored along each resized axis AND keeping any non-resized axis stationary.
    /// Prevents false resize detection during mixed-DPI moves or translations with minor size jitter.
    static func isAnchoredEdgeResize(
        initial: CGRect,
        live: CGRect,
        tolerance: CGFloat = 2.5
    ) -> Bool {
        let a = initial.standardized
        let b = live.standardized
        let widthChanged = abs(b.width - a.width) > tolerance
        let heightChanged = abs(b.height - a.height) > tolerance
        guard widthChanged || heightChanged else { return false }

        let minXAnchored = abs(b.minX - a.minX) <= tolerance
        let maxXAnchored = abs(b.maxX - a.maxX) <= tolerance
        let minYAnchored = abs(b.minY - a.minY) <= tolerance
        let maxYAnchored = abs(b.maxY - a.maxY) <= tolerance

        if widthChanged {
            guard minXAnchored || maxXAnchored else { return false }
        } else {
            guard minXAnchored && maxXAnchored else { return false }
        }

        if heightChanged {
            guard minYAnchored || maxYAnchored else { return false }
        } else {
            guard minYAnchored && maxYAnchored else { return false }
        }

        return true
    }

    /// Verifies that the initial mouse-down point was actually near the window edge(s) being resized,
    /// preventing titlebar drags with transient size adjustments from triggering linked resize.
    static func isPointerNearResizedEdge(
        mouseDownLocation: CGPoint,
        initial: CGRect,
        live: CGRect,
        edgeMargin: CGFloat = 10.0,
        tolerance: CGFloat = 2.5
    ) -> Bool {
        let a = initial.standardized
        let b = live.standardized
        guard a.insetBy(dx: -edgeMargin, dy: -edgeMargin).contains(mouseDownLocation) else {
            return false
        }

        var checkedAnyAxis = false
        if abs(b.width - a.width) > tolerance {
            checkedAnyAxis = true
            let leftMoved = abs(b.minX - a.minX) > tolerance
            let rightMoved = abs(b.maxX - a.maxX) > tolerance
            let nearLeft = leftMoved && abs(mouseDownLocation.x - a.minX) <= edgeMargin
            let nearRight = rightMoved && abs(mouseDownLocation.x - a.maxX) <= edgeMargin
            guard nearLeft || nearRight else { return false }
        }

        if abs(b.height - a.height) > tolerance {
            checkedAnyAxis = true
            let topMoved = abs(b.minY - a.minY) > tolerance
            let bottomMoved = abs(b.maxY - a.maxY) > tolerance
            let nearTop = topMoved && abs(mouseDownLocation.y - a.minY) <= edgeMargin
            let nearBottom = bottomMoved && abs(mouseDownLocation.y - a.maxY) <= edgeMargin
            guard nearTop || nearBottom else { return false }
        }

        return checkedAnyAxis
    }

    /// Returns `true` when active modifier flags or the grid lock setting block linked grid resizing.
    static func shouldSuppressLinkedResize(
        flags: CGEventFlags,
        dragTrigger: DragTriggerModifier,
        sweepModifier: SweepModifier = .automatic,
        isDragToSnapEnabled: Bool,
        lockGridLayout: Bool = false
    ) -> Bool {
        if lockGridLayout {
            return true
        }
        let (sweepFlag, _) = secondarySweepModifier(for: dragTrigger, preferred: sweepModifier)
        if flags.contains(sweepFlag) {
            return true
        }
        if isDragToSnapEnabled, dragTrigger != .none, isTriggerActive(dragTrigger, in: flags) {
            return true
        }
        return false
    }

    /// Inspects how the window under drag changed relative to `initialFrame` and enters either
    /// move-to-snap mode or linked-resize mode.
    private func classifyDragGesture(
        at location: CGPoint,
        flags: CGEventFlags,
        config: DragMonitorConfiguration
    ) -> Bool {
        guard var currentSession = session else { return false }

        if currentSession.window == nil {
            let excluded = config.excludedBundleIDs
            if let resolved = windowManager.window(atAXPoint: location, excludingBundleIDs: excluded)
                ?? windowManager.frontmostWindow(excludingBundleIDs: excluded),
               let frame = windowManager.frame(of: resolved) {
                currentSession.window = resolved
                currentSession.initialFrame = frame
                session = currentSession
                return false
            }
        }

        guard let window = currentSession.window,
              let initialFrame = currentSession.initialFrame,
              let liveFrame = windowManager.frame(of: window) else {
            return false
        }

        let originMoved = abs(liveFrame.origin.x - initialFrame.origin.x) > 1.5
            || abs(liveFrame.origin.y - initialFrame.origin.y) > 1.5
        let isTrueEdgeResize = Self.isAnchoredEdgeResize(initial: initialFrame, live: liveFrame)
            && Self.isPointerNearResizedEdge(
                mouseDownLocation: currentSession.mouseDownLocation,
                initial: initialFrame,
                live: liveFrame
            )

        if isTrueEdgeResize {
            guard config.settings.enableLinkedWindowResizing, !config.settings.lockGridLayout else { return false }
            let combinedFlags = flags.union(currentSession.mouseDownFlags)
            guard !Self.shouldSuppressLinkedResize(
                flags: combinedFlags,
                dragTrigger: config.settings.dragTrigger,
                sweepModifier: config.settings.sweepModifier,
                isDragToSnapEnabled: config.isEnabled,
                lockGridLayout: config.settings.lockGridLayout
            ) else {
                return false
            }
            guard let display = displayManager.display(forAXWindowFrame: initialFrame) else { return false }
            let spaceID = config.activeSpaceIDForDisplay(display.id)
            let layout = config.layoutForDisplay(display.id)
            guard let target = windowManager.resolvedSnappedTarget(
                for: window,
                initialFrame: initialFrame,
                on: display,
                spaceID: spaceID,
                layout: layout
            ) else {
                return false
            }

            let excluded = config.excludedBundleIDs
            let neighbors = windowManager.alignedSnappedWindows(
                on: display,
                spaceID: spaceID,
                layout: layout,
                excluding: window.key,
                excludingBundleIDs: excluded
            )
            let neighborPIDs = Set(neighbors.map(\.window.pid))
            let suspendedPIDs = windowManager.suspendEnhancedUI(forPIDs: neighborPIDs)

            currentSession.linkedResize = LinkedResizeSession(
                display: display,
                spaceID: spaceID,
                baseLayout: layout,
                latestLayout: layout,
                windowTarget: target,
                neighbors: neighbors,
                suspendedEnhancedUIPIDs: suspendedPIDs
            )
            session = currentSession
            Self.logger.debug(
                "Started linked resize for \(window.appName ?? "window", privacy: .private) with \(neighbors.count) neighbor(s)."
            )
            return true
        }

        guard originMoved else { return false }
        currentSession.isConfirmedWindowDrag = true
        currentSession.dragConfirmedTime = ProcessInfo.processInfo.systemUptime
        session = currentSession
        Self.logger.debug("Confirmed window drag for \(window.appName ?? "window", privacy: .private).")
        return true
    }

    private func updateLinkedResize(config: DragMonitorConfiguration, force: Bool) {
        guard var currentSession = session,
              var linked = currentSession.linkedResize,
              let window = currentSession.window,
              let initialFrame = currentSession.initialFrame else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - lastLinkedResizeUpdateTime) < 0.020 {
            return
        }
        lastLinkedResizeUpdateTime = now

        guard let liveFrame = windowManager.frame(of: window) else { return }
        guard let result = LinkedResizeCalculator.applyTargetResize(
            initialFrame: initialFrame,
            liveFrame: liveFrame,
            target: linked.windowTarget,
            in: linked.baseLayout,
            containerRect: linked.display.visibleFrameAX
        ) else {
            return
        }

        guard result.updatedLayout != linked.latestLayout || force else { return }

        linked.latestLayout = result.updatedLayout
        linked.movedColumnDivider = result.movedColumnDivider ?? linked.movedColumnDivider
        linked.movedRowDivider = result.movedRowDivider ?? linked.movedRowDivider
        linked.movedSplitIDs.formUnion(result.movedSplitIDs)
        currentSession.linkedResize = linked
        session = currentSession

        let aggregateResult = LinkedResizeResult(
            updatedLayout: result.updatedLayout,
            movedColumnDivider: linked.movedColumnDivider,
            movedRowDivider: linked.movedRowDivider,
            movedSplitIDs: linked.movedSplitIDs
        )

        // Realign neighboring snapped windows that border the moving divider(s).
        // Never call setFrame on the window currently being dragged by the user!
        for neighbor in linked.neighbors {
            if LinkedResizeCalculator.targetAffectedByResize(
                neighbor.target,
                result: aggregateResult,
                in: linked.baseLayout
            ) {
                let targetFrame = FrameCalculator.rect(
                    for: neighbor.target,
                    in: result.updatedLayout,
                    containerRect: linked.display.visibleFrameAX
                )
                _ = windowManager.setFrame(
                    targetFrame,
                    for: neighbor.window,
                    recordUndo: false,
                    constrainingTo: linked.display.visibleFrameAX,
                    manageEnhancedUI: false,
                    verifyFrame: force
                )
            }
        }

        config.onLiveLayoutUpdated(result.updatedLayout, linked.display, linked.spaceID, false)
    }

    private func handleLeftMouseUp(
        at location: CGPoint,
        flags: CGEventFlags,
        config: DragMonitorConfiguration
    ) {
        guard let finishedSession = session else { return }

        // Finalize linked window resize if active
        if finishedSession.linkedResize != nil {
            let blockedByLockOrModifier = config.settings.lockGridLayout
                || Self.shouldSuppressLinkedResize(
                    flags: flags,
                    dragTrigger: config.settings.dragTrigger,
                    sweepModifier: config.settings.sweepModifier,
                    isDragToSnapEnabled: config.isEnabled,
                    lockGridLayout: config.settings.lockGridLayout
                )
            if !blockedByLockOrModifier {
                updateLinkedResize(config: config, force: true)
            }
            if let finalLinked = session?.linkedResize {
                windowManager.restoreEnhancedUI(forPIDs: finalLinked.suspendedEnhancedUIPIDs)
                if !config.settings.lockGridLayout, finalLinked.latestLayout != finalLinked.baseLayout {
                    config.onLiveLayoutUpdated(finalLinked.latestLayout, finalLinked.display, finalLinked.spaceID, true)
                }
            }
            session = nil
            return
        }

        activationDelayTask?.cancel()
        activationDelayTask = nil
        session = nil
        overlayController.hide()

        let canCommitSnap = Self.isTriggerActive(config.settings.dragTrigger, in: flags)
            || finishedSession.isEdgeOverlayTriggered
            || finishedSession.edgeSnapDirection != nil

        guard config.isEnabled,
              !finishedSession.isCancelled,
              finishedSession.isConfirmedWindowDrag,
              finishedSession.isOverlayShowing,
              canCommitSnap,
              let window = finishedSession.window,
              let display = finishedSession.activeDisplay,
              let target = finishedSession.activeTarget else {
            // If the user dragged a snapped window normally without snapping it into a new zone,
            // restore its pre-snap size cleanly on drop (skipping unsnap resize when explicitly cancelled via Esc/Right-click)
            // and clear stale snapped tracking so future layout realignments won't pull it back.
            if finishedSession.isConfirmedWindowDrag, let window = finishedSession.window {
                if !finishedSession.isCancelled && config.settings.restoreSizeOnUnsnap && windowManager.isSnapped(window) {
                    let dropDisplay = displayManager.display(containingAXPoint: location)
                        ?? displayManager.primaryDisplay
                    _ = windowManager.restoreSizeOnUnsnap(
                        for: window,
                        pointerLocation: location,
                        on: dropDisplay
                    )
                } else {
                    windowManager.clearSnappedState(for: window)
                }
            }
            return
        }

        let spaceID = config.activeSpaceIDForDisplay(display.id)
        let layout = config.layoutForDisplay(display.id)
        let targetFrame = FrameCalculator.rect(
            for: target,
            in: layout,
            containerRect: display.visibleFrameAX
        )

        // Snap immediately; if rejected (e.g., non-resizable window), skip the post-drop settle verification.
        let snapped = windowManager.snap(
            window,
            to: target,
            in: layout,
            on: display,
            spaceID: spaceID,
            overrideUndoFrame: finishedSession.initialFrame
        )
        guard snapped else { return }

        cancelPendingSettle()
        pendingSettleTask = Task { @MainActor [weak self, weak windowManager] in
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled,
                  let windowManager,
                  let settledFrame = windowManager.frame(of: window) else {
                return
            }
            let drifted = abs(settledFrame.origin.x - targetFrame.origin.x) > 2.0
                || abs(settledFrame.origin.y - targetFrame.origin.y) > 2.0
                || abs(settledFrame.size.width - targetFrame.size.width) > 2.0
                || abs(settledFrame.size.height - targetFrame.size.height) > 2.0
            if drifted {
                _ = windowManager.setFrame(
                    targetFrame,
                    for: window,
                    recordUndo: false,
                    constrainingTo: display.visibleFrameAX
                )
            }
            self?.pendingSettleTask = nil
        }
    }

    private func updateOverlay(
        at location: CGPoint,
        flags: CGEventFlags,
        config: DragMonitorConfiguration
    ) {
        guard var currentSession = session else { return }

        guard let display = displayManager.display(containingAXPoint: location) ?? displayManager.primaryDisplay else {
            return
        }

        let modifierTriggerActive = Self.isTriggerActive(config.settings.dragTrigger, in: flags)

        // Optional activation delay when dragTrigger == .none so quick micro-drags don't flash the overlay.
        // Schedule a one-shot timer for the remaining delay so pausing the mouse still reveals the overlay.
        if modifierTriggerActive,
           config.settings.dragTrigger == .none,
           config.settings.dragActivationDelayMs > 0,
           !currentSession.isOverlayShowing,
           let confirmedAt = currentSession.dragConfirmedTime {
            let elapsedMs = (ProcessInfo.processInfo.systemUptime - confirmedAt) * 1000.0
            let remainingMs = Double(config.settings.dragActivationDelayMs) - elapsedMs
            if remainingMs > 0 {
                if activationDelayTask == nil {
                    let waitMs = max(1, Int(remainingMs.rounded(.up)))
                    activationDelayTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(waitMs))
                        guard let self, !Task.isCancelled else { return }
                        self.activationDelayTask = nil
                        guard let active = self.session,
                              !active.isCancelled,
                              active.isConfirmedWindowDrag,
                              !active.isOverlayShowing else {
                            return
                        }
                        let latestConfig = self.configurationProvider()
                        guard latestConfig.isEnabled, !latestConfig.settings.isPaused else { return }
                        self.updateOverlay(
                            at: active.latestLocation,
                            flags: active.latestFlags,
                            config: latestConfig
                        )
                    }
                }
                return
            }
        }
        activationDelayTask?.cancel()
        activationDelayTask = nil

        // Optional screen-edge snapping when modifier trigger isn't held
        var edgeTriggeredMode: Bool = false
        var activeEdgeDirection: GridDirection? = nil
        if !modifierTriggerActive && config.settings.enableEdgeSnapping {
            let edgeMargin: CGFloat = 8.0
            let bounds = display.visibleFrameAX
            if location.y <= bounds.minY + edgeMargin {
                currentSession.isEdgeOverlayTriggered = true
            }
            if currentSession.isEdgeOverlayTriggered {
                edgeTriggeredMode = true
            } else if location.x <= bounds.minX + edgeMargin {
                activeEdgeDirection = .left
            } else if location.x >= bounds.maxX - edgeMargin {
                activeEdgeDirection = .right
            }
        } else if modifierTriggerActive {
            currentSession.isEdgeOverlayTriggered = false
        }

        currentSession.edgeSnapDirection = activeEdgeDirection

        guard modifierTriggerActive || edgeTriggeredMode || activeEdgeDirection != nil else {
            if currentSession.isOverlayShowing {
                overlayController.hide()
                currentSession.isOverlayShowing = false
                currentSession.activeTarget = nil
                currentSession.sweepAnchorTarget = nil
                session = currentSession
            }
            return
        }

        let layout: GridLayout
        let workspaceName: String?
        if currentSession.cachedDisplayID == display.id, let cachedLayout = currentSession.cachedLayout {
            layout = cachedLayout
            workspaceName = currentSession.cachedWorkspaceName
        } else {
            layout = config.layoutForDisplay(display.id)
            workspaceName = config.activeSpaceNameForDisplay(display.id)
            currentSession.cachedDisplayID = display.id
            currentSession.cachedLayout = layout
            currentSession.cachedWorkspaceName = workspaceName
        }

        if currentSession.activeDisplay?.id != display.id {
            currentSession.sweepAnchorTarget = nil
        }

        let (sweepFlag, sweepSymbol) = Self.secondarySweepModifier(
            for: config.settings.dragTrigger,
            preferred: config.settings.sweepModifier
        )
        let isSweeping = (modifierTriggerActive || edgeTriggeredMode) && flags.contains(sweepFlag)

        let resolvedTarget: SnapTarget?
        if let edgeDir = activeEdgeDirection {
            currentSession.sweepAnchorTarget = nil
            resolvedTarget = FrameCalculator.halfTarget(
                edgeDir,
                in: layout,
                containerRect: display.visibleFrameAX
            )
        } else if isSweeping {
            let singleTile = ZoneHitTester.hitTestTarget(
                point: location,
                in: layout,
                containerRect: display.visibleFrameAX,
                dividerSpanThreshold: 0,
                clampToBounds: true
            )
            if currentSession.sweepAnchorTarget == nil {
                currentSession.sweepAnchorTarget = currentSession.activeTarget ?? singleTile
            }
            if let anchor = currentSession.sweepAnchorTarget, let current = singleTile {
                resolvedTarget = FrameCalculator.unionTarget(
                    from: anchor,
                    to: current,
                    in: layout,
                    containerRect: display.visibleFrameAX
                )
            } else {
                resolvedTarget = singleTile
            }
        } else {
            currentSession.sweepAnchorTarget = nil
            let threshold = config.settings.enableDividerAutoSpan
                ? CGFloat(config.settings.dividerSpanThreshold)
                : 0
            resolvedTarget = ZoneHitTester.hitTestTarget(
                point: location,
                in: layout,
                containerRect: display.visibleFrameAX,
                dividerSpanThreshold: threshold,
                clampToBounds: true
            )
        }

        currentSession.activeDisplay = display
        currentSession.activeTarget = resolvedTarget
        currentSession.isOverlayShowing = true
        session = currentSession

        overlayController.show(
            on: display,
            layout: layout,
            highlightedTarget: resolvedTarget,
            isSweepSpanning: isSweeping,
            triggerModifier: edgeTriggeredMode || activeEdgeDirection != nil ? .none : config.settings.dragTrigger,
            sweepModifierSymbol: sweepSymbol,
            workspaceName: workspaceName,
            isGridLocked: config.settings.lockGridLayout,
            overlayOpacity: config.settings.overlayOpacity
        )
    }

    /// Cancels an active snap overlay while keeping the drag session alive until mouse-up so stale snapped
    /// state is still cleared when the user finishes moving the window.
    private func cancelActiveDragOverlayOrSession() {
        activationDelayTask?.cancel()
        activationDelayTask = nil
        if var active = session, active.isConfirmedWindowDrag, active.linkedResize == nil {
            active.isCancelled = true
            active.isOverlayShowing = false
            active.activeTarget = nil
            active.sweepAnchorTarget = nil
            active.isEdgeOverlayTriggered = false
            active.edgeSnapDirection = nil
            session = active
            overlayController.hide()
            return
        }
        cancelSession()
    }

    private func cancelSession() {
        activationDelayTask?.cancel()
        activationDelayTask = nil
        if let suspendedPIDs = session?.linkedResize?.suspendedEnhancedUIPIDs, !suspendedPIDs.isEmpty {
            windowManager.restoreEnhancedUI(forPIDs: suspendedPIDs)
        }
        session = nil
        overlayController.hide()
    }

    static func isTriggerActive(_ trigger: DragTriggerModifier, in flags: CGEventFlags) -> Bool {
        switch trigger {
        case .none: true
        case .shift: flags.contains(.maskShift)
        case .option: flags.contains(.maskAlternate)
        case .control: flags.contains(.maskControl)
        case .command: flags.contains(.maskCommand)
        }
    }

    static func secondarySweepModifier(
        for trigger: DragTriggerModifier,
        preferred: SweepModifier = .automatic
    ) -> (CGEventFlags, String) {
        let collidesWithTrigger: Bool = switch (preferred, trigger) {
        case (.option, .option), (.shift, .shift), (.control, .control), (.command, .command):
            true
        default:
            false
        }

        if preferred != .automatic && !collidesWithTrigger {
            switch preferred {
            case .automatic: break
            case .option: return (.maskAlternate, "⌥")
            case .shift: return (.maskShift, "⇧")
            case .control: return (.maskControl, "⌃")
            case .command: return (.maskCommand, "⌘")
            }
        }

        switch trigger {
        case .option: return (.maskShift, "⇧")
        case .shift, .control, .command, .none: return (.maskAlternate, "⌥")
        }
    }
}
