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
    private var activeBindings: [ShortcutAction: ShortcutBinding] = [:]
    private var isPaused: Bool = false
    private(set) var failedActions: Set<ShortcutAction> = []

    var onAction: (@MainActor (ShortcutAction) -> Void)?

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

    func register(bindings: [ShortcutAction: ShortcutBinding]) {
        activeBindings = bindings
        guard !isPaused else { return }
        applyRegistrations(bindings)
    }

    /// Temporarily suspends all global hotkeys (e.g., while recording a new shortcut in Settings).
    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            unregisterAll()
        } else {
            applyRegistrations(activeBindings)
        }
    }

    func handleHotKeyPressed(id: UInt32) {
        guard !isPaused, let action = idToAction[id] else { return }
        onAction?(action)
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

    private func applyRegistrations(_ bindings: [ShortcutAction: ShortcutBinding]) {
        unregisterAll()
        var failed: Set<ShortcutAction> = []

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
        failedActions = failed
    }

    private func unregisterAll() {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        idToAction.removeAll()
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
