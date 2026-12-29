import Carbon.HIToolbox
import Foundation
import GridCore
import os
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

/// Translates macOS virtual key codes into localized character labels for the user's current keyboard layout
/// (AZERTY, QWERTZ, Dvorak, ABNT2, etc.), falling back to `ShortcutBinding.keyLabel(for:)` for special keys.
/// Caches translated key labels per active input source and invalidates automatically on keyboard layout switch.
enum KeyboardLayoutTranslator {
    /// Virtual key codes whose canonical symbol/name should always come from `ShortcutBinding.keyLabel(for:)`.
    private static let nonCharacterKeyCodes: Set<UInt32> = [
        36, 48, 49, 51, 53,
        64, 65, 67, 69, 71, 75, 76, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92,
        96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113, 114, 115, 116, 117, 118, 119,
        120, 121, 122, 123, 124, 125, 126
    ]

    private final class CacheState: @unchecked Sendable {
        let lock = OSAllocatedUnfairLock()
        var labelsByKeyCode: [UInt32: String] = [:]
        var observer: NSObjectProtocol?

        init() {
            observer = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.clear()
            }
        }

        func clear() {
            lock.lock()
            labelsByKeyCode.removeAll(keepingCapacity: true)
            lock.unlock()
        }
    }

    private static let cache = CacheState()

    static func invalidateCache() {
        cache.clear()
    }

    static func displayString(for binding: ShortcutBinding) -> String {
        binding.displayString(usingKeyLabel: keyLabel(for:))
    }

    static func keyLabel(for keyCode: UInt32) -> String {
        if nonCharacterKeyCodes.contains(keyCode) {
            return ShortcutBinding.keyLabel(for: keyCode)
        }
        if let cached = cache.lock.withLock({ cache.labelsByKeyCode[keyCode] }) {
            return cached
        }
        let resolved: String
        if let code16 = UInt16(exactly: keyCode),
           let translated = translateWithCurrentLayout(keyCode: code16),
           !translated.isEmpty {
            resolved = translated
        } else {
            resolved = ShortcutBinding.keyLabel(for: keyCode)
        }
        cache.lock.withLock {
            cache.labelsByKeyCode[keyCode] = resolved
        }
        return resolved
    }

    private static func translateWithCurrentLayout(keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(rawPtr).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status: OSStatus = data.withUnsafeBytes { rawBuffer in
            guard let ptr = rawBuffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                ptr,
                keyCode,
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let string = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty else { return nil }
        return string.uppercased()
    }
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
    /// Monotonically increasing Carbon hotkey ID to prevent stale async callbacks from firing newly registered actions.
    private var nextHotKeyID: UInt32 = 1
    private var idToAction: [UInt32: ShortcutAction] = [:]
    private var idToWorkspaceID: [UInt32: UUID] = [:]
    private var idToWorkspaceMoveID: [UInt32: UUID] = [:]
    private var idToSpaceID: [UInt32: String] = [:]
    private var idToSpaceMoveID: [UInt32: String] = [:]
    private var activeBindings: [ShortcutAction: ShortcutBinding] = [:]
    private var activeWorkspaceBindings: [UUID: ShortcutBinding] = [:]
    private var activeWorkspaceMoveBindings: [UUID: ShortcutBinding] = [:]
    private var activeSpaceBindings: [String: ShortcutBinding] = [:]
    private var activeSpaceMoveBindings: [String: ShortcutBinding] = [:]
    private var isPaused: Bool = false
    private var isAppPaused: Bool = false
    private(set) var failedActions: Set<ShortcutAction> = []
    private(set) var failedWorkspaceIDs: Set<UUID> = []
    private(set) var failedWorkspaceMoveIDs: Set<UUID> = []
    private(set) var failedSpaceIDs: Set<String> = []
    private(set) var failedSpaceMoveIDs: Set<String> = []

    var onAction: (@MainActor (ShortcutAction) -> Void)?
    var onWorkspaceShortcut: (@MainActor (UUID) -> Void)?
    var onWorkspaceMoveShortcut: (@MainActor (UUID) -> Void)?
    var onSpaceShortcut: (@MainActor (String) -> Void)?
    var onSpaceMoveShortcut: (@MainActor (String) -> Void)?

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
        workspaceMoveBindings: [UUID: ShortcutBinding] = [:],
        spaceBindings: [String: ShortcutBinding] = [:],
        spaceMoveBindings: [String: ShortcutBinding] = [:]
    ) {
        activeBindings = bindings
        activeWorkspaceBindings = workspaceBindings
        activeWorkspaceMoveBindings = workspaceMoveBindings
        activeSpaceBindings = spaceBindings
        activeSpaceMoveBindings = spaceMoveBindings
        guard !isPaused else { return }
        applyCurrentRegistrations()
    }

    /// Temporarily suspends all global hotkeys (e.g., while recording a new shortcut in Settings).
    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            unregisterAll()
        } else {
            applyCurrentRegistrations()
        }
    }

    /// Master Pause mode: when paused, keeps only `ShortcutAction.togglePause` active so the user can resume.
    func setAppPaused(_ appPaused: Bool) {
        guard isAppPaused != appPaused else { return }
        isAppPaused = appPaused
        guard !isPaused else { return }
        applyCurrentRegistrations()
    }

    func handleHotKeyPressed(id: UInt32) {
        guard !isPaused else { return }
        if isAppPaused {
            guard idToAction[id] == .togglePause else { return }
            onAction?(.togglePause)
            return
        }
        if let action = idToAction[id] {
            onAction?(action)
        } else if let workspaceID = idToWorkspaceID[id] {
            onWorkspaceShortcut?(workspaceID)
        } else if let workspaceMoveID = idToWorkspaceMoveID[id] {
            onWorkspaceMoveShortcut?(workspaceMoveID)
        } else if let spaceID = idToSpaceID[id] {
            onSpaceShortcut?(spaceID)
        } else if let spaceMoveID = idToSpaceMoveID[id] {
            onSpaceMoveShortcut?(spaceMoveID)
        }
    }

    private func allocateHotKeyID() -> UInt32 {
        let allocated = nextHotKeyID
        nextHotKeyID &+= 1
        if nextHotKeyID == 0 {
            nextHotKeyID = 1
        }
        return allocated
    }

    // MARK: - Private

    private func applyCurrentRegistrations() {
        if isAppPaused {
            let pauseOnly: [ShortcutAction: ShortcutBinding] = activeBindings[.togglePause].map {
                [.togglePause: $0]
            } ?? [:]
            applyRegistrations(
                pauseOnly,
                workspaceBindings: [:],
                workspaceMoveBindings: [:],
                spaceBindings: [:],
                spaceMoveBindings: [:]
            )
        } else {
            applyRegistrations(
                activeBindings,
                workspaceBindings: activeWorkspaceBindings,
                workspaceMoveBindings: activeWorkspaceMoveBindings,
                spaceBindings: activeSpaceBindings,
                spaceMoveBindings: activeSpaceMoveBindings
            )
        }
    }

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
        workspaceMoveBindings: [UUID: ShortcutBinding],
        spaceBindings: [String: ShortcutBinding],
        spaceMoveBindings: [String: ShortcutBinding]
    ) {
        unregisterAll()
        var failed: Set<ShortcutAction> = []
        var failedWorkspaces: Set<UUID> = []
        var failedWorkspaceMoves: Set<UUID> = []
        var failedSpaces: Set<String> = []
        var failedSpaceMoves: Set<String> = []

        for action in ShortcutAction.allCases {
            guard let binding = bindings[action], !binding.modifiers.isEmpty else { continue }
            let id = allocateHotKeyID()
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: id)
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
                idToAction[id] = action
            } else {
                failed.insert(action)
                Self.logger.warning(
                    "Could not register shortcut \(binding.displayString, privacy: .public) for \(action.rawValue, privacy: .public): \(status)"
                )
            }
        }

        for workspaceID in workspaceBindings.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let binding = workspaceBindings[workspaceID], !binding.modifiers.isEmpty else { continue }
            let id = allocateHotKeyID()
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: id)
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
                idToWorkspaceID[id] = workspaceID
            } else {
                failedWorkspaces.insert(workspaceID)
                Self.logger.warning(
                    "Could not register workspace shortcut \(binding.displayString, privacy: .public) for \(workspaceID.uuidString, privacy: .public): \(status)"
                )
            }
        }

        for workspaceID in workspaceMoveBindings.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let binding = workspaceMoveBindings[workspaceID], !binding.modifiers.isEmpty else { continue }
            let id = allocateHotKeyID()
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: id)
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
                idToWorkspaceMoveID[id] = workspaceID
            } else {
                failedWorkspaceMoves.insert(workspaceID)
                Self.logger.warning(
                    "Could not register workspace move shortcut \(binding.displayString, privacy: .public) for \(workspaceID.uuidString, privacy: .public): \(status)"
                )
            }
        }

        for spaceID in spaceBindings.keys.sorted() {
            guard let binding = spaceBindings[spaceID], !binding.modifiers.isEmpty else { continue }
            let id = allocateHotKeyID()
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: id)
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
                idToSpaceID[id] = spaceID
            } else {
                failedSpaces.insert(spaceID)
                Self.logger.warning(
                    "Could not register Desktop shortcut \(binding.displayString, privacy: .public) for \(spaceID, privacy: .public): \(status)"
                )
            }
        }

        for spaceID in spaceMoveBindings.keys.sorted() {
            guard let binding = spaceMoveBindings[spaceID], !binding.modifiers.isEmpty else { continue }
            let id = allocateHotKeyID()
            let hotKeyID = EventHotKeyID(signature: tesserGridHotKeySignature, id: id)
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
                idToSpaceMoveID[id] = spaceID
            } else {
                failedSpaceMoves.insert(spaceID)
                Self.logger.warning(
                    "Could not register Desktop move shortcut \(binding.displayString, privacy: .public) for \(spaceID, privacy: .public): \(status)"
                )
            }
        }

        failedActions = failed
        failedWorkspaceIDs = failedWorkspaces
        failedWorkspaceMoveIDs = failedWorkspaceMoves
        failedSpaceIDs = failedSpaces
        failedSpaceMoveIDs = failedSpaceMoves
    }

    private func unregisterAll() {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        idToAction.removeAll()
        idToWorkspaceID.removeAll()
        idToWorkspaceMoveID.removeAll()
        idToSpaceID.removeAll()
        idToSpaceMoveID.removeAll()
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
