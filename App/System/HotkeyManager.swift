import Carbon.HIToolbox
import Foundation
import GridCore
import OSLog

private let tesserGridHotKeySignature: OSType = 0x54475244 // "TGRD"

private final class HotkeyBridge: @unchecked Sendable {
    weak var manager: HotkeyManager?

    init(manager: HotkeyManager) {
        self.manager = manager
    }
}

private func carbonHotKeyHandler(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr, hotKeyID.signature == tesserGridHotKeySignature else {
        return OSStatus(eventNotHandledErr)
    }

    let bridge = Unmanaged<HotkeyBridge>.fromOpaque(userData).takeUnretainedValue()
    let id = hotKeyID.id
    Task { @MainActor [weak manager = bridge.manager] in
        manager?.handleHotKeyPressed(id: id)
    }
    return noErr
}

/// Registers and dispatches system-wide keyboard shortcuts using Carbon `RegisterEventHotKey`
/// (requires no Input Monitoring permission).
@MainActor
final class HotkeyManager {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tessergrid.app",
        category: "HotkeyManager"
    )

    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private nonisolated(unsafe) var retainedBridge: Unmanaged<HotkeyBridge>?
    private nonisolated(unsafe) var registeredRefs: [EventHotKeyRef] = []
    private var idToAction: [UInt32: ShortcutAction] = [:]
    private var idToWorkspaceID: [UInt32: UUID] = [:]
    private var idToSpaceID: [UInt32: String] = [:]
    private var activeBindings: [ShortcutAction: ShortcutBinding] = [:]
    private var activeWorkspaceBindings: [UUID: ShortcutBinding] = [:]
    private var activeSpaceBindings: [String: ShortcutBinding] = [:]
    private var isPaused: Bool = false
    private(set) var failedActions: Set<ShortcutAction> = []
    private(set) var failedWorkspaceIDs: Set<UUID> = []
    private(set) var failedSpaceIDs: Set<String> = []

    var onAction: (@MainActor (ShortcutAction) -> Void)?
    var onWorkspaceShortcut: (@MainActor (UUID) -> Void)?
    var onSpaceShortcut: (@MainActor (String) -> Void)?

    init() {
        installHandlerIfNeeded()
    }

    deinit {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
        retainedBridge?.release()
    }

    func register(
        bindings: [ShortcutAction: ShortcutBinding],
        workspaceBindings: [UUID: ShortcutBinding] = [:],
        spaceBindings: [String: ShortcutBinding] = [:]
    ) {
        activeBindings = bindings
        activeWorkspaceBindings = workspaceBindings
        activeSpaceBindings = spaceBindings
        guard !isPaused else { return }
        applyRegistrations(
            bindings,
            workspaceBindings: workspaceBindings,
            spaceBindings: spaceBindings
        )
    }

    /// Temporarily suspends all global hotkeys (e.g., while recording a new shortcut in Settings).
    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            unregisterAll()
        } else {
            applyRegistrations(
                activeBindings,
                workspaceBindings: activeWorkspaceBindings,
                spaceBindings: activeSpaceBindings
            )
        }
    }

    func handleHotKeyPressed(id: UInt32) {
        guard !isPaused else { return }
        if let action = idToAction[id] {
            onAction?(action)
        } else if let workspaceID = idToWorkspaceID[id] {
            onWorkspaceShortcut?(workspaceID)
        } else if let spaceID = idToSpaceID[id] {
            onSpaceShortcut?(spaceID)
        }
    }

    // MARK: - Private

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let bridge = HotkeyBridge(manager: self)
        let retained = Unmanaged.passRetained(bridge)
        let userData = retained.toOpaque()
        var handlerRef: EventHandlerRef?

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyHandler,
            1,
            &eventSpec,
            userData,
            &handlerRef
        )

        if status == noErr, let handlerRef {
            self.retainedBridge = retained
            self.eventHandlerRef = handlerRef
        } else {
            retained.release()
            Self.logger.error("Failed to install Carbon hotkey event handler: \(status)")
        }
    }

    private func applyRegistrations(
        _ bindings: [ShortcutAction: ShortcutBinding],
        workspaceBindings: [UUID: ShortcutBinding],
        spaceBindings: [String: ShortcutBinding]
    ) {
        unregisterAll()
        var failed: Set<ShortcutAction> = []
        var failedWorkspaces: Set<UUID> = []
        var failedSpaces: Set<String> = []

        var nextID: UInt32 = 1
        for action in ShortcutAction.allCases {
            guard let binding = bindings[action], !binding.modifiers.isEmpty else { continue }
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: nextID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.keyCode,
                carbonModifiers(for: binding.modifiers),
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                registeredRefs.append(ref)
                idToAction[nextID] = action
                nextID += 1
            } else {
                failed.insert(action)
                Self.logger.warning(
                    "Could not register shortcut \(binding.displayString, privacy: .public) for \(action.rawValue, privacy: .public): \(status)"
                )
            }
        }

        for workspaceID in workspaceBindings.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let binding = workspaceBindings[workspaceID], !binding.modifiers.isEmpty else { continue }
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: nextID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.keyCode,
                carbonModifiers(for: binding.modifiers),
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                registeredRefs.append(ref)
                idToWorkspaceID[nextID] = workspaceID
                nextID += 1
            } else {
                failedWorkspaces.insert(workspaceID)
                Self.logger.warning(
                    "Could not register workspace shortcut \(binding.displayString, privacy: .public) for \(workspaceID.uuidString, privacy: .public): \(status)"
                )
            }
        }

        for spaceID in spaceBindings.keys.sorted() {
            guard let binding = spaceBindings[spaceID], !binding.modifiers.isEmpty else { continue }
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: nextID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.keyCode,
                carbonModifiers(for: binding.modifiers),
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                registeredRefs.append(ref)
                idToSpaceID[nextID] = spaceID
                nextID += 1
            } else {
                failedSpaces.insert(spaceID)
                Self.logger.warning(
                    "Could not register Desktop shortcut \(binding.displayString, privacy: .public) for \(spaceID, privacy: .public): \(status)"
                )
            }
        }

        failedActions = failed
        failedWorkspaceIDs = failedWorkspaces
        failedSpaceIDs = failedSpaces
    }

    private func unregisterAll() {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        idToAction.removeAll()
        idToWorkspaceID.removeAll()
        idToSpaceID.removeAll()
    }

    private func carbonModifiers(for modifiers: ShortcutModifiers) -> UInt32 {
        var flags: UInt32 = 0
        if modifiers.control { flags |= UInt32(controlKey) }
        if modifiers.option { flags |= UInt32(optionKey) }
        if modifiers.shift { flags |= UInt32(shiftKey) }
        if modifiers.command { flags |= UInt32(cmdKey) }
        return flags
    }
}
