import AppKit
import CoreGraphics
import Darwin
import Foundation
import Observation

/// Represents a macOS Mission Control Space (virtual desktop / workspace) on a display.
struct SpaceInfo: Identifiable, Equatable, Hashable, Sendable {
    /// Persistent Space identifier (UUID string when available, or numeric `id64` fallback).
    let id: String
    /// Numeric CoreGraphics Space ID (`id64`).
    let cgSpaceID: UInt64
    /// Display UUID from macOS WindowServer, or `"Main"` when displays share Spaces.
    let displayID: String
    /// 1-based user Desktop number on this display (`Desktop 1`, `Desktop 2`, ...), or `nil` for full-screen Spaces.
    let desktopIndex: Int?
    /// 1-based global Mission Control Desktop number across all displays (`Switch to Desktop N`), or `nil` for full-screen Spaces.
    let globalDesktopIndex: Int?
    /// `true` for standard user Desktop spaces (`type == 0`); `false` for full-screen app Spaces.
    let isUserDesktop: Bool
    /// `true` if this Space is currently active on its display.
    let isCurrent: Bool

    init(
        id: String,
        cgSpaceID: UInt64,
        displayID: String,
        desktopIndex: Int?,
        globalDesktopIndex: Int? = nil,
        isUserDesktop: Bool,
        isCurrent: Bool
    ) {
        self.id = id
        self.cgSpaceID = cgSpaceID
        self.displayID = displayID
        self.desktopIndex = desktopIndex
        self.globalDesktopIndex = globalDesktopIndex ?? desktopIndex
        self.isUserDesktop = isUserDesktop
        self.isCurrent = isCurrent
    }

    var displayName: String {
        if let desktopIndex {
            return String(localized: "Desktop \(desktopIndex)", comment: "Default macOS Space name with 1-based desktop number")
        }
        return isUserDesktop
            ? String(localized: "Desktop", comment: "Fallback macOS Space name")
            : String(localized: "Full-Screen Space", comment: "Label for a macOS full-screen Space")
    }
}

/// A macOS Mission Control symbolic keyboard shortcut read from `com.apple.symbolichotkeys`.
struct MissionControlShortcut: Equatable, Sendable {
    let keyCode: CGKeyCode
    let flags: CGEventFlags
}

/// Outcome of attempting to switch to a specific macOS Desktop Space.
enum SpaceSwitchOutcome: Equatable, Sendable {
    case alreadyActive
    case switchedDirectly
    case steppedSpaces(steps: Int)
    case needsMissionControlShortcut(globalDesktopIndex: Int)
    case spaceNotFound
}

/// Outcome of attempting to move a window to a target macOS Desktop Space.
enum MoveWindowToSpaceOutcome: Equatable, Sendable {
    case alreadyOnTargetSpace
    case movedDirectly(followed: Bool)
    case movedViaDragAndSwitch(followed: Bool)
    case needsMissionControlShortcut(globalDesktopIndex: Int)
    case spaceNotFound
    case failed
}

/// Immutable parsed snapshot of all macOS Spaces grouped by display identifier.
struct SpaceSnapshot: Equatable, Sendable {
    let spacesByDisplayID: [String: [SpaceInfo]]
    let activeSpaceByDisplayID: [String: SpaceInfo]
    let sharedSpaces: [SpaceInfo]
    let sharedActiveSpace: SpaceInfo?

    static let empty = SpaceSnapshot(
        spacesByDisplayID: [:],
        activeSpaceByDisplayID: [:],
        sharedSpaces: [],
        sharedActiveSpace: nil
    )

    func activeSpace(forDisplayID displayID: String) -> SpaceInfo? {
        activeSpaceByDisplayID[displayID]
            ?? activeSpaceByDisplayID[displayID.uppercased()]
            ?? sharedActiveSpace
    }

    func spaces(forDisplayID displayID: String) -> [SpaceInfo] {
        if let direct = spacesByDisplayID[displayID] ?? spacesByDisplayID[displayID.uppercased()],
           !direct.isEmpty {
            return direct
        }
        return sharedSpaces
    }

    /// All Space identifiers currently known across every connected display (and shared Spaces).
    var allKnownSpaceIDs: Set<String> {
        var result = Set<String>()
        for spaces in spacesByDisplayID.values {
            for space in spaces {
                result.insert(space.id)
            }
        }
        for active in activeSpaceByDisplayID.values {
            result.insert(active.id)
        }
        for space in sharedSpaces {
            result.insert(space.id)
        }
        if let sharedActiveSpace {
            result.insert(sharedActiveSpace.id)
        }
        return result
    }
}

/// Dynamically resolves CoreGraphics private Space query symbols at runtime so the app builds
/// cleanly across all Xcode/macOS SDK versions and degrades gracefully if symbols ever change.
private enum CGSSpaceBridge {
    private typealias MainConnectionFn = @convention(c) () -> UInt32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private typealias MoveWindowsToManagedSpaceFn = @convention(c) (UInt32, CFArray, UInt64) -> Void
    private typealias CopySpacesForWindowsFn = @convention(c) (UInt32, UInt32, CFArray) -> Unmanaged<CFArray>?

    private struct Symbols {
        let mainConnection: MainConnectionFn
        let copyDisplaySpaces: CopyManagedDisplaySpacesFn
        let moveWindowsToManagedSpace: MoveWindowsToManagedSpaceFn?
        let copySpacesForWindows: CopySpacesForWindowsFn?
    }

    private static let symbols: Symbols? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let connSym = dlsym(handle, "CGSMainConnectionID"),
              let spacesSym = dlsym(handle, "CGSCopyManagedDisplaySpaces") else {
            return nil
        }
        let moveSym = dlsym(handle, "CGSMoveWindowsToManagedSpace")
        let windowSpacesSym = dlsym(handle, "CGSCopySpacesForWindows")
        return Symbols(
            mainConnection: unsafeBitCast(connSym, to: MainConnectionFn.self),
            copyDisplaySpaces: unsafeBitCast(spacesSym, to: CopyManagedDisplaySpacesFn.self),
            moveWindowsToManagedSpace: moveSym.map { unsafeBitCast($0, to: MoveWindowsToManagedSpaceFn.self) },
            copySpacesForWindows: windowSpacesSym.map { unsafeBitCast($0, to: CopySpacesForWindowsFn.self) }
        )
    }()

    static func copyManagedDisplaySpaces() -> [[String: Any]]? {
        guard let symbols else { return nil }
        let connection = symbols.mainConnection()
        guard let unmanaged = symbols.copyDisplaySpaces(connection) else { return nil }
        let array = unmanaged.takeRetainedValue()
        return array as? [[String: Any]]
    }

    /// Returns the numeric Space IDs currently containing `windowID`, or `nil` if unavailable.
    static func spaceIDs(forWindowID windowID: CGWindowID) -> Set<UInt64>? {
        guard let symbols, let copyFn = symbols.copySpacesForWindows else { return nil }
        let connection = symbols.mainConnection()
        let windowArray = [NSNumber(value: windowID)] as CFArray
        guard let unmanaged = copyFn(connection, 0x7, windowArray) else { return nil }
        let raw = unmanaged.takeRetainedValue() as? [NSNumber] ?? []
        return Set(raw.map(\.uint64Value))
    }

    /// Attempts to move `windowID` directly to `targetSpaceID` via `CGSMoveWindowsToManagedSpace`
    /// and verifies the move via `CGSCopySpacesForWindows`. Returns `true` only if verified.
    static func moveWindow(_ windowID: CGWindowID, toSpaceID targetSpaceID: UInt64) -> Bool {
        guard let symbols,
              let moveFn = symbols.moveWindowsToManagedSpace,
              windowID != 0,
              targetSpaceID != 0 else {
            return false
        }
        let connection = symbols.mainConnection()
        let windowArray = [NSNumber(value: windowID)] as CFArray
        moveFn(connection, windowArray, targetSpaceID)
        guard let afterSpaces = spaceIDs(forWindowID: windowID) else {
            return false
        }
        return afterSpaces.contains(targetSpaceID)
    }
}

/// Tracks active macOS Spaces (workspaces) per display and observes Space-switch notifications.
@MainActor
@Observable
final class SpaceManager {
    private(set) var snapshot: SpaceSnapshot = .empty

    @ObservationIgnored
    private let snapshotProvider: @MainActor () -> SpaceSnapshot
    @ObservationIgnored
    private nonisolated(unsafe) var spaceObserver: NSObjectProtocol?
    @ObservationIgnored
    var onActiveSpaceChanged: (@MainActor () -> Void)?

    init(
        observeSystemNotifications: Bool = true,
        snapshotProvider: (@MainActor () -> SpaceSnapshot)? = nil
    ) {
        self.snapshotProvider = snapshotProvider ?? {
            guard let raw = CGSSpaceBridge.copyManagedDisplaySpaces() else {
                return .empty
            }
            return Self.parseManagedDisplaySpaces(raw)
        }

        refresh()

        if observeSystemNotifications {
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refresh()
                    self?.onActiveSpaceChanged?()
                }
            }
        }
    }

    deinit {
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
    }

    func refresh() {
        let updated = snapshotProvider()
        if updated != snapshot {
            snapshot = updated
        }
    }

    func activeSpace(forDisplayID displayID: String) -> SpaceInfo? {
        snapshot.activeSpace(forDisplayID: displayID)
    }

    func activeSpaceID(forDisplayID displayID: String) -> String? {
        activeSpace(forDisplayID: displayID)?.id
    }

    /// Returns standard user Desktop Spaces for `displayID` (including the current space even if full-screen).
    func userSpaces(forDisplayID displayID: String) -> [SpaceInfo] {
        snapshot.spaces(forDisplayID: displayID).filter { $0.isUserDesktop }
    }

    func space(withID spaceID: String, onDisplayID displayID: String) -> SpaceInfo? {
        snapshot.spaces(forDisplayID: displayID).first { $0.id == spaceID }
    }

    /// Returns the next (`step = +1`) or previous (`step = -1`) user Desktop Space on `displayID` (clamped at ends).
    func adjacentUserSpace(fromSpaceID currentSpaceID: String?, onDisplayID displayID: String, step: Int) -> SpaceInfo? {
        let desktops = userSpaces(forDisplayID: displayID)
        guard desktops.count > 1 else { return nil }
        let currentIndex = currentSpaceID.flatMap { id in
            desktops.firstIndex(where: { $0.id == id })
        } ?? desktops.firstIndex(where: \.isCurrent) ?? 0
        let targetIndex = currentIndex + step
        guard desktops.indices.contains(targetIndex) else { return nil }
        return desktops[targetIndex]
    }

    /// Finds a Space across all displays (and shared Spaces) by its persistent `spaceID`.
    func space(withID spaceID: String) -> SpaceInfo? {
        for spaces in snapshot.spacesByDisplayID.values {
            if let match = spaces.first(where: { $0.id == spaceID }) {
                return match
            }
        }
        if let match = snapshot.sharedSpaces.first(where: { $0.id == spaceID }) {
            return match
        }
        for active in snapshot.activeSpaceByDisplayID.values where active.id == spaceID {
            return active
        }
        if let shared = snapshot.sharedActiveSpace, shared.id == spaceID {
            return shared
        }
        return nil
    }

    private var pendingSwitchTask: Task<Void, Never>?
    private var syntheticDragGeneration: UInt64 = 0

    /// Returns whether macOS Mission Control's built-in "Switch to Desktop N" shortcut is enabled
    /// for `space`, enabling 1-hop direct jumps across any monitor.
    func isDirectSwitchEnabled(for space: SpaceInfo) -> Bool {
        guard let globalIndex = space.globalDesktopIndex else { return false }
        return Self.directSwitchHotkey(forGlobalDesktopIndex: globalIndex) != nil
    }

    /// Reads `AppleSymbolicHotKeys` once and returns sorted global Desktop numbers among `spaces`
    /// that match `hasShortcut` while macOS's built-in "Switch to Desktop N" shortcut is disabled.
    func desktopNumbersNeedingMissionControlShortcut(
        in spaces: [SpaceInfo],
        hasShortcut: (SpaceInfo) -> Bool
    ) -> [Int] {
        let hotKeys = Self.readSymbolicHotKeysDictionary()
        return spaces.compactMap { space -> Int? in
            guard hasShortcut(space),
                  let globalIndex = space.globalDesktopIndex,
                  (1...16).contains(globalIndex),
                  Self.parseSymbolicHotkey(from: hotKeys, key: String(117 + globalIndex)) == nil else {
                return nil
            }
            return globalIndex
        }
        .sorted()
    }

    /// Switches macOS to the target Desktop Space using either:
    /// 1. macOS's enabled "Switch to Desktop N" Mission Control shortcut (1-hop direct jump), or
    /// 2. Stepping via "Move left/right a space" when on the active display.
    func switchToSpace(
        withID spaceID: String,
        activeDisplayID: String?,
        displayCount: Int
    ) -> SpaceSwitchOutcome {
        refresh()
        guard let target = space(withID: spaceID) else {
            return .spaceNotFound
        }
        if target.isCurrent {
            return .alreadyActive
        }

        if let globalIndex = target.globalDesktopIndex,
           let directHotkey = Self.directSwitchHotkey(forGlobalDesktopIndex: globalIndex) {
            postMissionControlShortcutAfterModifierRelease(directHotkey)
            return .switchedDirectly
        }

        // Fallback: step left/right using Mission Control's Move Left/Right shortcuts
        // when the target Desktop is on the currently active display (or single-monitor setup).
        let isSameDisplay = displayCount <= 1
            || target.displayID == "Main"
            || (activeDisplayID?.uppercased() == target.displayID.uppercased())

        if isSameDisplay,
           let targetIndex = target.desktopIndex,
           let currentSpace = snapshot.activeSpace(forDisplayID: target.displayID),
           let currentIndex = currentSpace.desktopIndex {
            let delta = targetIndex - currentIndex
            if delta == 0 {
                return .alreadyActive
            }
            let stepKey = delta < 0 ? "79" : "81"
            if let stepHotkey = Self.symbolicHotkey(forKey: stepKey) {
                let steps = abs(delta)
                postMissionControlShortcutAfterModifierRelease(stepHotkey, repeatCount: steps)
                return .steppedSpaces(steps: steps)
            }
        }

        if let globalIndex = target.globalDesktopIndex {
            return .needsMissionControlShortcut(globalDesktopIndex: globalIndex)
        }
        return .spaceNotFound
    }

    /// Computes a safe titlebar grab point (in AX/Quartz top-left coordinates) away from window traffic lights.
    static func titlebarGrabPoint(for windowFrame: CGRect) -> CGPoint {
        let rect = windowFrame.standardized
        let xOffset = min(max(92, rect.width * 0.35), max(16, rect.width - 24))
        let yOffset = min(12, max(4, rect.height * 0.15))
        return CGPoint(x: (rect.minX + xOffset).rounded(), y: (rect.minY + yOffset).rounded())
    }

    /// Moves a window to `targetSpaceID` using:
    /// 1. Verified `CGSMoveWindowsToManagedSpace` when supported by the running macOS build (zero mouse hijack), or
    /// 2. Public Accessibility / `CGEvent` titlebar drag-and-switch (works under SIP with only Accessibility permission).
    func moveWindow(
        windowID: CGWindowID?,
        windowFrame: CGRect,
        toSpaceID targetSpaceID: String,
        activeDisplayID: String?,
        displayCount: Int,
        followWindow: Bool,
        onSyntheticDragStateChanged: @escaping @MainActor (Bool) -> Void,
        onCompleted: @escaping @MainActor (MoveWindowToSpaceOutcome) -> Void
    ) {
        refresh()
        guard let target = space(withID: targetSpaceID) else {
            onCompleted(.spaceNotFound)
            return
        }

        let isSameDisplay = displayCount <= 1
            || target.displayID == "Main"
            || (activeDisplayID?.uppercased() == target.displayID.uppercased())

        // Verify whether the window is genuinely already on `target` (multi-monitor setups have
        // `isCurrent == true` on every connected display's active Space).
        if let wid = windowID,
           target.cgSpaceID > 0,
           let currentSpaces = CGSSpaceBridge.spaceIDs(forWindowID: wid),
           currentSpaces.contains(target.cgSpaceID) {
            onCompleted(.alreadyOnTargetSpace)
            return
        }
        if target.isCurrent {
            if isSameDisplay {
                onCompleted(.alreadyOnTargetSpace)
                return
            }
            // Target Space is already the visible active Space on another monitor: no Space switch needed;
            // caller can snap/move the window directly onto that display.
            onCompleted(.movedDirectly(followed: followWindow))
            return
        }

        // Strategy 1: Try verified CGS Space move (instant, preserves focus cleanly if followWindow == false)
        if let wid = windowID, target.cgSpaceID > 0, CGSSpaceBridge.moveWindow(wid, toSpaceID: target.cgSpaceID) {
            if followWindow {
                _ = switchToSpace(withID: targetSpaceID, activeDisplayID: activeDisplayID, displayCount: displayCount)
            }
            onCompleted(.movedDirectly(followed: followWindow))
            return
        }

        // Strategy 2: Accessibility / CGEvent titlebar drag + Mission Control Space switch
        guard let switchPlan = resolveSwitchPlan(
            to: target,
            activeDisplayID: activeDisplayID,
            displayCount: displayCount
        ) else {
            if let globalIndex = target.globalDesktopIndex {
                onCompleted(.needsMissionControlShortcut(globalDesktopIndex: globalIndex))
            } else {
                onCompleted(.failed)
            }
            return
        }

        let originSpace = snapshot.activeSpace(forDisplayID: target.displayID)
        let returnPlan: (shortcut: MissionControlShortcut, repeatCount: Int)? = {
            guard !followWindow, let originSpace else { return nil }
            return resolveSwitchPlan(
                to: originSpace,
                fromSpace: target,
                activeDisplayID: activeDisplayID,
                displayCount: displayCount
            )
        }()

        let grabPoint = Self.titlebarGrabPoint(for: windowFrame)
        let savedCursor = CGEvent(source: nil)?.location

        pendingSwitchTask?.cancel()
        syntheticDragGeneration &+= 1
        let generation = syntheticDragGeneration
        onSyntheticDragStateChanged(true)

        pendingSwitchTask = Task { @MainActor in
            var mouseIsDown = false
            defer {
                if mouseIsDown {
                    Self.postMouseEvent(type: .leftMouseUp, at: grabPoint)
                }
                if self.syntheticDragGeneration == generation {
                    onSyntheticDragStateChanged(false)
                }
            }

            // Wait briefly for physically held hotkey modifiers (e.g. ⇧⌥2) to release before grabbing titlebar
            let maxAttempts = 20
            for _ in 0..<maxAttempts {
                guard !Task.isCancelled else {
                    onCompleted(.failed)
                    return
                }
                if Self.currentModifierFlags().isEmpty {
                    break
                }
                try? await Task.sleep(for: .milliseconds(15))
            }

            guard !Task.isCancelled else {
                onCompleted(.failed)
                return
            }

            Self.postMouseEvent(type: .mouseMoved, at: grabPoint)
            try? await Task.sleep(for: .milliseconds(15))
            guard !Task.isCancelled else {
                onCompleted(.failed)
                return
            }

            Self.postMouseEvent(type: .leftMouseDown, at: grabPoint)
            mouseIsDown = true
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else {
                onCompleted(.failed)
                return
            }

            Self.postMouseEvent(
                type: .leftMouseDragged,
                at: CGPoint(x: grabPoint.x + 2, y: grabPoint.y)
            )
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else {
                onCompleted(.failed)
                return
            }

            let count = max(1, switchPlan.repeatCount)
            for idx in 0..<count {
                guard !Task.isCancelled else {
                    onCompleted(.failed)
                    return
                }
                Self.postKeyboardShortcut(switchPlan.shortcut)
                if idx + 1 < count {
                    try? await Task.sleep(for: .milliseconds(220))
                }
            }

            // Let Mission Control complete its Space transition before releasing the window
            try? await Task.sleep(for: .milliseconds(280))
            Self.postMouseEvent(type: .leftMouseUp, at: grabPoint)
            mouseIsDown = false
            if let savedCursor {
                try? await Task.sleep(for: .milliseconds(20))
                Self.postMouseEvent(type: .mouseMoved, at: savedCursor)
            }

            guard !Task.isCancelled else {
                onCompleted(.failed)
                return
            }

            if !followWindow, let returnPlan {
                try? await Task.sleep(for: .milliseconds(140))
                let retCount = max(1, returnPlan.repeatCount)
                for idx in 0..<retCount {
                    guard !Task.isCancelled else { break }
                    Self.postKeyboardShortcut(returnPlan.shortcut)
                    if idx + 1 < retCount {
                        try? await Task.sleep(for: .milliseconds(180))
                    }
                }
            }

            guard !Task.isCancelled else {
                onCompleted(.failed)
                return
            }

            self.refresh()
            onCompleted(.movedViaDragAndSwitch(followed: followWindow || returnPlan == nil))
        }
    }

    func resolveSwitchPlan(
        to target: SpaceInfo,
        fromSpace: SpaceInfo? = nil,
        activeDisplayID: String?,
        displayCount: Int
    ) -> (shortcut: MissionControlShortcut, repeatCount: Int)? {
        if let globalIndex = target.globalDesktopIndex,
           let directHotkey = Self.directSwitchHotkey(forGlobalDesktopIndex: globalIndex) {
            return (directHotkey, 1)
        }

        let isSameDisplay = displayCount <= 1
            || target.displayID == "Main"
            || (activeDisplayID?.uppercased() == target.displayID.uppercased())

        if isSameDisplay,
           let targetIndex = target.desktopIndex,
           let currentSpace = fromSpace ?? snapshot.activeSpace(forDisplayID: target.displayID),
           let currentIndex = currentSpace.desktopIndex {
            let delta = targetIndex - currentIndex
            guard delta != 0 else { return nil }
            let stepKey = delta < 0 ? "79" : "81"
            if let stepHotkey = Self.symbolicHotkey(forKey: stepKey) {
                return (stepHotkey, abs(delta))
            }
        }
        return nil
    }

    private static func postMouseEvent(type: CGEventType, at point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }
        event.flags = []
        event.post(tap: .cghidEventTap)
    }

    private static func readSymbolicHotKeysDictionary() -> [String: Any] {
        (CFPreferencesCopyAppValue(
            "AppleSymbolicHotKeys" as CFString,
            "com.apple.symbolichotkeys" as CFString
        ) as? [String: Any]) ?? [:]
    }

    private static func parseSymbolicHotkey(from allHotKeys: [String: Any], key: String) -> MissionControlShortcut? {
        guard let entry = allHotKeys[key] as? [String: Any],
              let enabled = entry["enabled"] as? NSNumber,
              enabled.boolValue,
              let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [Any],
              parameters.count >= 3,
              let keyCodeNum = parameters[1] as? NSNumber,
              let flagsNum = parameters[2] as? NSNumber else {
            return nil
        }

        let rawKeyCode = keyCodeNum.intValue
        guard rawKeyCode >= 0, rawKeyCode < 0xFFFF else { return nil }
        let allowedMask: CGEventFlags = [
            .maskControl,
            .maskAlternate,
            .maskShift,
            .maskCommand,
            .maskSecondaryFn,
            .maskNumericPad
        ]
        let flags = CGEventFlags(rawValue: UInt64(bitPattern: flagsNum.int64Value)).intersection(allowedMask)
        return MissionControlShortcut(keyCode: CGKeyCode(rawKeyCode), flags: flags)
    }

    /// Reads macOS's `com.apple.symbolichotkeys` dictionary for Mission Control shortcut `key`
    /// (`"118"`..`"133"` for Desktop 1..16, `"79"` for Move left, `"81"` for Move right).
    static func symbolicHotkey(forKey key: String) -> MissionControlShortcut? {
        parseSymbolicHotkey(from: readSymbolicHotKeysDictionary(), key: key)
    }

    static func directSwitchHotkey(forGlobalDesktopIndex index: Int) -> MissionControlShortcut? {
        guard (1...16).contains(index) else { return nil }
        return symbolicHotkey(forKey: String(117 + index))
    }

    /// Waits briefly for physically held trigger modifiers (e.g. Option from `⌥2`) to release
    /// so Mission Control receives the clean symbolic shortcut without modifier bleed.
    /// Cancels any previous in-flight switch to prevent interleaved synthetic keystrokes.
    private func postMissionControlShortcutAfterModifierRelease(
        _ shortcut: MissionControlShortcut,
        repeatCount: Int = 1
    ) {
        pendingSwitchTask?.cancel()
        let targetModifierBits = shortcut.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
        pendingSwitchTask = Task { @MainActor in
            let maxAttempts = 20 // ~300 ms cap
            for _ in 0..<maxAttempts {
                guard !Task.isCancelled else { return }
                let held = Self.currentModifierFlags()
                let conflicting = held.subtracting(targetModifierBits)
                if conflicting.isEmpty {
                    break
                }
                try? await Task.sleep(for: .milliseconds(15))
            }

            let count = max(1, repeatCount)
            for idx in 0..<count {
                guard !Task.isCancelled else { return }
                Self.postKeyboardShortcut(shortcut)
                if idx + 1 < count {
                    try? await Task.sleep(for: .milliseconds(180))
                }
            }
        }
    }

    private static func currentModifierFlags() -> CGEventFlags {
        let hidFlags = CGEventSource.flagsState(.hidSystemState)
        return hidFlags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
    }

    private static func postKeyboardShortcut(_ shortcut: MissionControlShortcut) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = shortcut.flags
        keyUp.flags = shortcut.flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    var allKnownSpaceIDs: Set<String> {
        snapshot.allKnownSpaceIDs
    }

    /// Parses the raw array returned by `CGSCopyManagedDisplaySpaces` into a strongly-typed `SpaceSnapshot`.
    static func parseManagedDisplaySpaces(_ rawDisplays: [[String: Any]]) -> SpaceSnapshot {
        var spacesByDisplayID: [String: [SpaceInfo]] = [:]
        var activeSpaceByDisplayID: [String: SpaceInfo] = [:]
        var sharedSpaces: [SpaceInfo] = []
        var sharedActiveSpace: SpaceInfo?
        var globalDesktopCounter = 0

        for displayDict in rawDisplays {
            guard let displayID = displayDict["Display Identifier"] as? String, !displayID.isEmpty else {
                continue
            }
            let currentSpaceDict = displayDict["Current Space"] as? [String: Any]
            let currentID = currentSpaceDict.flatMap(Self.extractSpaceIdentifier)
            let rawSpaces = displayDict["Spaces"] as? [[String: Any]] ?? []

            var parsedSpaces: [SpaceInfo] = []
            var desktopCounter = 0

            for spaceDict in rawSpaces {
                guard let id = Self.extractSpaceIdentifier(spaceDict) else { continue }
                let id64 = Self.extractNumericID(spaceDict) ?? 0
                let type = (spaceDict["type"] as? NSNumber)?.intValue ?? 0
                let isUserDesktop = (type == 0)
                let desktopIndex: Int?
                let globalDesktopIndex: Int?
                if isUserDesktop {
                    desktopCounter += 1
                    globalDesktopCounter += 1
                    desktopIndex = desktopCounter
                    globalDesktopIndex = globalDesktopCounter
                } else {
                    desktopIndex = nil
                    globalDesktopIndex = nil
                }
                let isCurrent = (id == currentID)
                parsedSpaces.append(
                    SpaceInfo(
                        id: id,
                        cgSpaceID: id64,
                        displayID: displayID,
                        desktopIndex: desktopIndex,
                        globalDesktopIndex: globalDesktopIndex,
                        isUserDesktop: isUserDesktop,
                        isCurrent: isCurrent
                    )
                )
            }

            let activeSpace = parsedSpaces.first(where: \.isCurrent)
                ?? currentSpaceDict.flatMap { dict -> SpaceInfo? in
                    guard let id = Self.extractSpaceIdentifier(dict) else { return nil }
                    let id64 = Self.extractNumericID(dict) ?? 0
                    let type = (dict["type"] as? NSNumber)?.intValue ?? 0
                    return SpaceInfo(
                        id: id,
                        cgSpaceID: id64,
                        displayID: displayID,
                        desktopIndex: type == 0 ? 1 : nil,
                        globalDesktopIndex: nil,
                        isUserDesktop: type == 0,
                        isCurrent: true
                    )
                }

            if displayID == "Main" {
                sharedSpaces = parsedSpaces
                sharedActiveSpace = activeSpace
            } else {
                let normalizedID = displayID.uppercased()
                spacesByDisplayID[normalizedID] = parsedSpaces
                if let activeSpace {
                    activeSpaceByDisplayID[normalizedID] = activeSpace
                }
            }
        }

        return SpaceSnapshot(
            spacesByDisplayID: spacesByDisplayID,
            activeSpaceByDisplayID: activeSpaceByDisplayID,
            sharedSpaces: sharedSpaces,
            sharedActiveSpace: sharedActiveSpace
        )
    }

    private static func extractSpaceIdentifier(_ dict: [String: Any]) -> String? {
        if let uuid = dict["uuid"] as? String {
            let trimmed = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let id64 = extractNumericID(dict), id64 > 0 {
            return "space-\(id64)"
        }
        return nil
    }

    private static func extractNumericID(_ dict: [String: Any]) -> UInt64? {
        if let num = dict["id64"] as? NSNumber {
            return num.uint64Value
        }
        if let num = dict["ManagedSpaceID"] as? NSNumber {
            return num.uint64Value
        }
        return nil
    }
}
