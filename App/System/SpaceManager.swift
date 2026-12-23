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
    /// `true` for standard user Desktop spaces (`type == 0`); `false` for full-screen app Spaces.
    let isUserDesktop: Bool
    /// `true` if this Space is currently active on its display.
    let isCurrent: Bool

    var displayName: String {
        if let desktopIndex {
            return "Desktop \(desktopIndex)"
        }
        return isUserDesktop ? "Desktop" : "Full-Screen Space"
    }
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

    private static let symbols: (mainConnection: MainConnectionFn, copyDisplaySpaces: CopyManagedDisplaySpacesFn)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let connSym = dlsym(handle, "CGSMainConnectionID"),
              let spacesSym = dlsym(handle, "CGSCopyManagedDisplaySpaces") else {
            return nil
        }
        return (
            unsafeBitCast(connSym, to: MainConnectionFn.self),
            unsafeBitCast(spacesSym, to: CopyManagedDisplaySpacesFn.self)
        )
    }()

    static func copyManagedDisplaySpaces() -> [[String: Any]]? {
        guard let symbols else { return nil }
        let connection = symbols.mainConnection()
        guard let unmanaged = symbols.copyDisplaySpaces(connection) else { return nil }
        let array = unmanaged.takeRetainedValue()
        return array as? [[String: Any]]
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
        snapshot = snapshotProvider()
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

    var allKnownSpaceIDs: Set<String> {
        snapshot.allKnownSpaceIDs
    }

    /// Parses the raw array returned by `CGSCopyManagedDisplaySpaces` into a strongly-typed `SpaceSnapshot`.
    static func parseManagedDisplaySpaces(_ rawDisplays: [[String: Any]]) -> SpaceSnapshot {
        var spacesByDisplayID: [String: [SpaceInfo]] = [:]
        var activeSpaceByDisplayID: [String: SpaceInfo] = [:]
        var sharedSpaces: [SpaceInfo] = []
        var sharedActiveSpace: SpaceInfo?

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
                if isUserDesktop {
                    desktopCounter += 1
                    desktopIndex = desktopCounter
                } else {
                    desktopIndex = nil
                }
                let isCurrent = (id == currentID)
                parsedSpaces.append(
                    SpaceInfo(
                        id: id,
                        cgSpaceID: id64,
                        displayID: displayID,
                        desktopIndex: desktopIndex,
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
