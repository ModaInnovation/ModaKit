import AppKit
import Carbon.HIToolbox
import Foundation
import ModaAppCore

public protocol HotKeyAction: Hashable, Codable, Sendable {
    var title: String { get }
    var defaultCombo: KeyCombo? { get }
}

public extension HotKeyAction {
    var defaultCombo: KeyCombo? { nil }
}

public enum HotKeyFailureReason: Error, Equatable, Sendable {
    case handlerInstallFailed(OSStatus)
    case reservedBySystem
    case registrationFailed(OSStatus)
}

public struct HotKeyRegistrationToken: Hashable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

public protocol HotKeyRegistrationBackend: AnyObject {
    @MainActor func installHandler(onHotKey: @escaping @MainActor (UInt32) -> Void) -> OSStatus
    @MainActor func removeHandler()
    @MainActor func isReservedBySystem(_ combo: KeyCombo) -> Bool
    @MainActor func register(_ combo: KeyCombo) -> Result<HotKeyRegistrationToken, HotKeyFailureReason>
    @MainActor func unregister(_ token: HotKeyRegistrationToken)
}

public final class CarbonHotKeyBackend: HotKeyRegistrationBackend {
    private final class CallbackBox {
        let signature: OSType
        var onHotKey: (@MainActor (UInt32) -> Void)?

        init(signature: OSType, onHotKey: @escaping @MainActor (UInt32) -> Void) {
            self.signature = signature
            self.onHotKey = onHotKey
        }
    }

    private struct CleanupTransfer: @unchecked Sendable {
        let handler: EventHandlerRef?
        let hotKeys: [EventHotKeyRef]
        let callbackBox: CallbackBox?

        var isEmpty: Bool {
            handler == nil && hotKeys.isEmpty && callbackBox == nil
        }

        func performOnMainThread() {
            if let handler {
                RemoveEventHandler(handler)
            }
            for ref in hotKeys {
                UnregisterEventHotKey(ref)
            }
            callbackBox?.onHotKey = nil
            withExtendedLifetime(callbackBox) {}
        }
    }

    public let signature: OSType
    private var handler: EventHandlerRef?
    private var callbackBox: CallbackBox?
    private var nextTokenID: UInt64 = 1
    private var hotKeys: [UInt64: EventHotKeyRef] = [:]

    public init(signature: OSType = 0x4D44_4B59) {
        self.signature = signature
    }

    deinit {
        let transfer = takeCleanupTransfer()
        guard !transfer.isEmpty else { return }
        if Thread.isMainThread {
            transfer.performOnMainThread()
        } else {
            DispatchQueue.main.async {
                transfer.performOnMainThread()
            }
        }
    }

    @MainActor
    public func installHandler(onHotKey: @escaping @MainActor (UInt32) -> Void) -> OSStatus {
        guard handler == nil else { return noErr }
        let box = CallbackBox(signature: signature, onHotKey: onHotKey)
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                var identity = EventHotKeyID()
                guard let event, let context,
                      GetEventParameter(
                          event,
                          EventParamName(kEventParamDirectObject),
                          EventParamType(typeEventHotKeyID),
                          nil,
                          MemoryLayout<EventHotKeyID>.size,
                          nil,
                          &identity
                      ) == noErr else {
                    return OSStatus(eventNotHandledErr)
                }
                let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
                guard identity.signature == box.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = identity.id
                MainActor.assumeIsolated {
                    box.onHotKey?(id)
                }
                return noErr
            },
            1,
            &spec,
            Unmanaged.passUnretained(box).toOpaque(),
            &handler
        )
        if status == noErr {
            callbackBox = box
        }
        return status
    }

    @MainActor
    public func removeHandler() {
        let transfer = takeCleanupTransfer()
        transfer.performOnMainThread()
    }

    @MainActor
    public func isReservedBySystem(_ combo: KeyCombo) -> Bool {
        combo.isReservedBySystem
    }

    @MainActor
    public func register(_ combo: KeyCombo) -> Result<HotKeyRegistrationToken, HotKeyFailureReason> {
        let hotKeyID = EventHotKeyID(signature: signature, id: combo.id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.code,
            combo.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            UInt32(kEventHotKeyExclusive),
            &ref
        )
        guard status == noErr, let ref else {
            return .failure(.registrationFailed(status == noErr ? OSStatus(eventInternalErr) : status))
        }
        let tokenID = nextTokenID
        nextTokenID += 1
        hotKeys[tokenID] = ref
        return .success(HotKeyRegistrationToken(rawValue: tokenID))
    }

    @MainActor
    public func unregister(_ token: HotKeyRegistrationToken) {
        guard let ref = hotKeys.removeValue(forKey: token.rawValue) else { return }
        UnregisterEventHotKey(ref)
    }

    private func takeCleanupTransfer() -> CleanupTransfer {
        let transfer = CleanupTransfer(
            handler: handler,
            hotKeys: Array(hotKeys.values),
            callbackBox: callbackBox
        )
        handler = nil
        hotKeys.removeAll()
        callbackBox = nil
        return transfer
    }
}

internal final class LocalKeyEventMonitor {
    private var token: Any?

    @MainActor
    var isActive: Bool {
        token != nil
    }

    @MainActor
    func start(handler: @escaping @MainActor (NSEvent) -> NSEvent?) {
        stop()
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
        }
    }

    @MainActor
    func stop() {
        guard let token else { return }
        NSEvent.removeMonitor(token)
        self.token = nil
    }

    deinit {
        guard let token else { return }
        if Thread.isMainThread {
            NSEvent.removeMonitor(token)
        } else {
            nonisolated(unsafe) let captured = token
            DispatchQueue.main.async {
                NSEvent.removeMonitor(captured)
            }
        }
    }
}

@MainActor
public final class HotKeyCenter<Action: HotKeyAction>: ObservableObject {
    @Published public private(set) var bindings: [Action: KeyCombo]
    @Published public private(set) var failed: Set<Action> = []
    @Published public var editing: Action?
    @Published public var message: String = ""

    public var perform: ((Action) -> Void)?
    public var onFailure: ((Action?, KeyCombo?, HotKeyFailureReason) -> Void)?
    public var validationPolicy: HotKeyValidationPolicy
    public let locale: ModaLocale

    private let defaults: UserDefaults
    private let storageKey: String
    private let defaultBindings: [Action: KeyCombo]
    private let backend: any HotKeyRegistrationBackend
    private let monitor = LocalKeyEventMonitor()

    private var isActionActive: (Action) -> Bool
    private var registrations: [UInt32: HotKeyRegistrationToken] = [:]
    private var isStarted = false
    private var handlerFailed = false

    internal var isMonitoringLocalEvents: Bool {
        monitor.isActive
    }

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "shortcuts",
        signature: OSType = 0x4D44_4B59,
        defaultBindings: [Action: KeyCombo] = [:],
        validationPolicy: HotKeyValidationPolicy = .standard,
        locale: ModaLocale = .shared,
        isActionActive: @escaping (Action) -> Bool = { _ in true },
        backend: (any HotKeyRegistrationBackend)? = nil,
        migrateLoaded: ((inout [Action: KeyCombo], UserDefaults) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.defaultBindings = defaultBindings
        self.validationPolicy = validationPolicy
        self.locale = locale
        self.isActionActive = isActionActive
        self.backend = backend ?? CarbonHotKeyBackend(signature: signature)

        var loaded: [Action: KeyCombo]
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([Action: KeyCombo].self, from: data) {
            loaded = decoded
        } else {
            loaded = defaultBindings
        }
        migrateLoaded?(&loaded, defaults)
        self.bindings = loaded
    }

    public convenience init(
        defaults: UserDefaults = .standard,
        storageKey: String = "shortcuts",
        signature: OSType = 0x4D44_4B59,
        validationPolicy: HotKeyValidationPolicy = .standard,
        locale: ModaLocale = .shared,
        isActionActive: @escaping (Action) -> Bool = { _ in true },
        backend: (any HotKeyRegistrationBackend)? = nil,
        migrateLoaded: ((inout [Action: KeyCombo], UserDefaults) -> Void)? = nil
    ) where Action: CaseIterable {
        var standard: [Action: KeyCombo] = [:]
        for action in Action.allCases {
            if let combo = action.defaultCombo {
                standard[action] = combo
            }
        }
        self.init(
            defaults: defaults,
            storageKey: storageKey,
            signature: signature,
            defaultBindings: standard,
            validationPolicy: validationPolicy,
            locale: locale,
            isActionActive: isActionActive,
            backend: backend,
            migrateLoaded: migrateLoaded
        )
    }

    deinit {
        // LocalKeyEventMonitor and CarbonHotKeyBackend clean up their own resources safely in deinit.
    }

    public func start() {
        guard !isStarted else { return }
        let status = backend.installHandler { [weak self] comboID in
            self?.receive(comboID)
        }
        guard status == noErr else {
            handlerFailed = true
            failed = Set(bindings.keys.filter(isActionActive))
            onFailure?(nil, nil, .handlerInstallFailed(status))
            return
        }
        isStarted = true
        handlerFailed = false
        refreshRegistrations()
    }

    public func unregisterAll() {
        cancelRecording()
        for token in registrations.values {
            backend.unregister(token)
        }
        registrations.removeAll()
        if isStarted {
            backend.removeHandler()
        }
        isStarted = false
        handlerFailed = false
        failed.removeAll()
    }

    public func stop() {
        unregisterAll()
    }

    public func setActiveFilter(_ filter: @escaping (Action) -> Bool) {
        isActionActive = filter
        if isStarted {
            refreshRegistrations()
        }
    }

    public func refreshRegistrations() {
        guard isStarted else { return }
        let active = bindings.filter { isActionActive($0.key) }
        let wanted = Set(active.values.map(\.id))

        for id in Array(registrations.keys) where !wanted.contains(id) {
            if let token = registrations.removeValue(forKey: id) {
                backend.unregister(token)
            }
        }

        var unavailable: Set<Action> = []
        for (action, combo) in active where registrations[combo.id] == nil {
            switch registerCombo(combo) {
            case .success(let token):
                registrations[combo.id] = token
            case .failure(let reason):
                unavailable.insert(action)
                onFailure?(action, combo, reason)
            }
        }
        failed = unavailable
    }

    public func beginRecording(_ action: Action) {
        cancelRecording()
        editing = action
        monitor.start { [weak self] event in
            guard let self, self.editing != nil else { return event }
            return self.handleRecordedEvent(event) ? nil : event
        }
    }

    public func cancelRecording() {
        monitor.stop()
        editing = nil
        message = ""
    }

    @discardableResult
    public func handleRecordedEvent(_ event: NSEvent) -> Bool {
        guard let editing else { return false }
        guard !event.isARepeat else { return true }

        let keyCode = Int(event.keyCode)
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

        if keyCode == kVK_Escape {
            cancelRecording()
            return true
        }
        if (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) && mods.isEmpty {
            assign(nil, to: editing)
            return true
        }

        do {
            let combo = try KeyCombo.from(
                event: event,
                policy: validationPolicy,
                systemReservedChecker: { [weak self] candidate in
                    self?.backend.isReservedBySystem(candidate) ?? candidate.isReservedBySystem
                }
            )
            assign(combo, to: editing)
        } catch let error as HotKeyValidationError {
            message = error.localizedMessage(in: locale)
        } catch {
            message = error.localizedDescription
        }
        return true
    }

    @discardableResult
    public func assign(_ combo: KeyCombo?, to action: Action) -> Bool {
        if let combo, let conflict = conflictingAction(for: combo, excluding: action) {
            message = HotKeyValidationError.alreadyAssigned(combo, actionTitle: conflict.title)
                .localizedMessage(in: locale)
            return false
        }
        if bindings[action] == combo && !failed.contains(action) {
            cancelRecording()
            return true
        }
        var updated = bindings
        updated[action] = combo
        return apply(updated, retrying: action)
    }

    @discardableResult
    public func apply(_ updated: [Action: KeyCombo]) -> Bool {
        apply(updated, retrying: editing)
    }

    @discardableResult
    private func apply(_ updated: [Action: KeyCombo], retrying targetAction: Action?) -> Bool {
        if let conflict = firstDuplicateConflict(in: updated) {
            message = HotKeyValidationError.alreadyAssigned(conflict.combo, actionTitle: conflict.other.title)
                .localizedMessage(in: locale)
            return false
        }

        if handlerFailed {
            message = locale.string(
                "全局快捷键服务不可用。",
                "Global shortcut service is unavailable."
            )
            return false
        }

        if isStarted {
            var pending: [UInt32: HotKeyRegistrationToken] = [:]
            for (action, combo) in updated where registrations[combo.id] == nil && pending[combo.id] == nil {
                if bindings[action] == combo && action != targetAction {
                    continue
                }
                switch registerCombo(combo) {
                case .success(let token):
                    pending[combo.id] = token
                case .failure(let reason):
                    for token in pending.values {
                        backend.unregister(token)
                    }
                    let display = combo.display(in: locale)
                    message = locale.string(
                        "\(display) 已被系统或其他应用占用。",
                        "\(display) is already in use by the system or another app."
                    )
                    onFailure?(action, combo, reason)
                    return false
                }
            }
            registrations.merge(pending) { existing, _ in existing }
        }

        bindings = updated
        persist()
        if isStarted {
            refreshRegistrations()
        } else {
            failed.removeAll()
        }
        cancelRecording()
        return true
    }

    @discardableResult
    public func reset(
        keeping predicate: ((Action) -> Bool)? = nil,
        transactional: Bool = false
    ) -> Bool {
        var target: [Action: KeyCombo] = [:]
        if let predicate {
            for (action, combo) in bindings where predicate(action) {
                target[action] = combo
            }
        }
        for (action, combo) in defaultBindings {
            guard target[action] == nil else { continue }
            guard !target.values.contains(where: { $0.id == combo.id }) else { continue }
            target[action] = combo
        }

        if transactional {
            return apply(target)
        }

        bindings = target
        persist()
        cancelRecording()
        if isStarted {
            refreshRegistrations()
        } else {
            failed.removeAll()
        }
        return failed.isEmpty
    }

    public func migrate(_ changes: [Action: Action]) {
        var mutated = false
        for (source, destination) in changes where source != destination {
            guard let combo = bindings[source], bindings[destination] == nil else { continue }
            bindings[source] = nil
            bindings[destination] = combo
            if failed.remove(source) != nil {
                failed.insert(destination)
            }
            if editing == source {
                editing = destination
            }
            mutated = true
        }
        if mutated {
            persist()
            if isStarted {
                refreshRegistrations()
            }
        }
    }

    public func conflictingAction(for combo: KeyCombo, excluding action: Action? = nil) -> Action? {
        bindings.first { $0.key != action && $0.value.id == combo.id }?.key
    }

    public func hint(for action: Action) -> String {
        guard let combo = bindings[action] else { return "" }
        let suffix = failed.contains(action) ? locale.string("（已占用）", " (In use)") : ""
        return combo.display(in: locale) + suffix
    }

    public func receive(_ comboID: UInt32) {
        guard registrations[comboID] != nil,
              let action = bindings.first(where: { $0.value.id == comboID && isActionActive($0.key) })?.key else {
            return
        }
        if let editing {
            assign(bindings[action], to: editing)
        } else {
            perform?(action)
        }
    }

    private func registerCombo(_ combo: KeyCombo) -> Result<HotKeyRegistrationToken, HotKeyFailureReason> {
        if validationPolicy.checkSystemReservedHotKeys && backend.isReservedBySystem(combo) {
            return .failure(.reservedBySystem)
        }
        return backend.register(combo)
    }

    private func firstDuplicateConflict(in map: [Action: KeyCombo]) -> (combo: KeyCombo, other: Action)? {
        var seen: [UInt32: Action] = [:]
        for (action, combo) in map {
            if let existing = seen[combo.id] {
                return (combo, existing)
            }
            seen[combo.id] = action
        }
        return nil
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(bindings) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
