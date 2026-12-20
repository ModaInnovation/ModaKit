import AppKit
import Carbon.HIToolbox
import Foundation
import ModaAppCore
import ModaDesign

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

/// Coordinates active shortcut recording sessions across all `HotKeyCenter` instances
/// (including standalone `ShortcutRecorder` controls) so global Carbon hotkeys are
/// suspended and `ModaSettingsWindow.isCapturingShortcut` stays accurately synchronized.
@MainActor
internal final class HotKeyRecordingCoordinator {
    static let shared = HotKeyRecordingCoordinator()

    private struct CenterEntry {
        let isAlive: () -> Bool
        let suspend: () -> Void
        let resume: () -> Void
    }

    private var centers: [ObjectIdentifier: CenterEntry] = [:]
    private var activeSessions: [UUID: [ObjectIdentifier]] = [:]

    func register(
        id: ObjectIdentifier,
        isAlive: @escaping () -> Bool,
        suspend: @escaping () -> Void,
        resume: @escaping () -> Void
    ) {
        pruneDeadCenters()
        centers[id] = CenterEntry(isAlive: isAlive, suspend: suspend, resume: resume)
    }

    func unregister(id: ObjectIdentifier) {
        centers.removeValue(forKey: id)
        for sessionID in Array(activeSessions.keys) {
            activeSessions[sessionID]?.removeAll { $0 == id }
        }
    }

    func beginSession() -> UUID {
        pruneDeadCenters()
        let sessionID = UUID()
        var suspendedIDs: [ObjectIdentifier] = []
        for (id, entry) in centers where entry.isAlive() {
            entry.suspend()
            suspendedIDs.append(id)
        }
        activeSessions[sessionID] = suspendedIDs
        ModaSettingsWindow.isCapturingShortcut = !activeSessions.isEmpty
        return sessionID
    }

    func endSession(_ sessionID: UUID) {
        guard let suspendedIDs = activeSessions.removeValue(forKey: sessionID) else { return }
        for id in suspendedIDs {
            if let entry = centers[id], entry.isAlive() {
                entry.resume()
            }
        }
        pruneDeadCenters()
        ModaSettingsWindow.isCapturingShortcut = !activeSessions.isEmpty
    }

    private func pruneDeadCenters() {
        let dead = centers.compactMap { $0.value.isAlive() ? nil : $0.key }
        for id in dead {
            centers.removeValue(forKey: id)
        }
    }
}

@MainActor
internal func isMouseEventInsideAnchor(_ event: NSEvent, anchorView: NSView?) -> Bool {
    guard let anchor = anchorView,
          let eventWindow = event.window,
          eventWindow === anchor.window else {
        return false
    }
    let localPoint = anchor.convert(event.locationInWindow, from: nil)
    return anchor.bounds.contains(localPoint)
}

internal final class LocalKeyEventMonitor {
    private var token: Any?
    private var observers: [NSObjectProtocol] = []
    private let notificationCenter: NotificationCenter

    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    @MainActor
    var isActive: Bool {
        token != nil || !observers.isEmpty
    }

    @MainActor
    var observerCount: Int {
        observers.count
    }

    @MainActor
    func start(
        onFocusLost: (@MainActor () -> Void)? = nil,
        handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) {
        stop()
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]
        token = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            handler(event)
        }

        if let onFocusLost {
            let resignKey = notificationCenter.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    onFocusLost()
                }
            }
            let resignActive = notificationCenter.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    onFocusLost()
                }
            }
            observers = [resignKey, resignActive]
        }
    }

    @MainActor
    func stop() {
        if let token {
            NSEvent.removeMonitor(token)
            self.token = nil
        }
        if !observers.isEmpty {
            for observer in observers {
                notificationCenter.removeObserver(observer)
            }
            observers.removeAll()
        }
    }

    deinit {
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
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
    @Published public private(set) var messageAction: Action?
    @Published public private(set) var recordingModifiers: NSEvent.ModifierFlags = []

    public var perform: ((Action) -> Void)?
    public var onFailure: ((Action?, KeyCombo?, HotKeyFailureReason) -> Void)?
    public var validationPolicy: HotKeyValidationPolicy
    public let locale: ModaLocale

    private let defaults: UserDefaults
    private let storageKey: String
    private let defaultBindings: [Action: KeyCombo]
    private let backend: any HotKeyRegistrationBackend
    private let monitor: LocalKeyEventMonitor

    private var isActionActive: (Action) -> Bool
    private var registrations: [UInt32: HotKeyRegistrationToken] = [:]
    private var isStarted = false
    private var handlerFailed = false
    private var suspensionCount = 0
    private var recordingSessionID: UUID?
    private weak var recordingAnchorView: NSView?

    public var isSuspended: Bool {
        suspensionCount > 0
    }

    internal var isMonitoringLocalEvents: Bool {
        monitor.isActive
    }

    internal var localMonitorObserverCount: Int {
        monitor.observerCount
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
        notificationCenter: NotificationCenter = .default,
        migrateLoaded: ((inout [Action: KeyCombo], UserDefaults) -> Void)? = nil
    ) {
        ModaHotKeyLocalization.register()
        self.defaults = defaults
        self.storageKey = storageKey
        self.defaultBindings = defaultBindings
        self.validationPolicy = validationPolicy
        self.locale = locale
        self.isActionActive = isActionActive
        self.backend = backend ?? CarbonHotKeyBackend(signature: signature)
        self.monitor = LocalKeyEventMonitor(notificationCenter: notificationCenter)

        var loaded: [Action: KeyCombo]
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([Action: KeyCombo].self, from: data) {
            loaded = decoded
        } else {
            loaded = defaultBindings
        }
        migrateLoaded?(&loaded, defaults)
        self.bindings = loaded

        let id = ObjectIdentifier(self)
        HotKeyRecordingCoordinator.shared.register(
            id: id,
            isAlive: { [weak self] in self != nil },
            suspend: { [weak self] in self?.suspendRegistrations() },
            resume: { [weak self] in self?.resumeRegistrations() }
        )
    }

    public convenience init(
        defaults: UserDefaults = .standard,
        storageKey: String = "shortcuts",
        signature: OSType = 0x4D44_4B59,
        validationPolicy: HotKeyValidationPolicy = .standard,
        locale: ModaLocale = .shared,
        isActionActive: @escaping (Action) -> Bool = { _ in true },
        backend: (any HotKeyRegistrationBackend)? = nil,
        notificationCenter: NotificationCenter = .default,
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
            notificationCenter: notificationCenter,
            migrateLoaded: migrateLoaded
        )
    }

    deinit {
        let id = ObjectIdentifier(self)
        let session = recordingSessionID
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if let session {
                    HotKeyRecordingCoordinator.shared.endSession(session)
                }
                HotKeyRecordingCoordinator.shared.unregister(id: id)
            }
        } else {
            DispatchQueue.main.async {
                if let session {
                    HotKeyRecordingCoordinator.shared.endSession(session)
                }
                HotKeyRecordingCoordinator.shared.unregister(id: id)
            }
        }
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
        if !isSuspended {
            refreshRegistrations()
        }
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

    /// Reference-counted suspension of active global hotkey registrations (e.g. while recording).
    public func suspendRegistrations() {
        suspensionCount += 1
        guard suspensionCount == 1, isStarted else { return }
        for token in registrations.values {
            backend.unregister(token)
        }
        registrations.removeAll()
    }

    /// Matches a prior `suspendRegistrations()` call and restores registrations when the count reaches zero.
    public func resumeRegistrations() {
        guard suspensionCount > 0 else { return }
        suspensionCount -= 1
        guard suspensionCount == 0, isStarted else { return }
        refreshRegistrations()
    }

    public func setActiveFilter(_ filter: @escaping (Action) -> Bool) {
        isActionActive = filter
        if isStarted && !isSuspended {
            refreshRegistrations()
        }
    }

    public func refreshRegistrations() {
        guard isStarted, !isSuspended else { return }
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

    public func defaultCombo(for action: Action) -> KeyCombo? {
        defaultBindings[action]
    }

    public func isModified(_ action: Action) -> Bool {
        bindings[action] != defaultBindings[action]
    }

    public func beginRecording(_ action: Action) {
        beginRecording(action, anchorView: nil)
    }

    internal func beginRecording(_ action: Action, anchorView: NSView?) {
        cancelRecording()
        editing = action
        recordingModifiers = []
        recordingAnchorView = anchorView
        recordingSessionID = HotKeyRecordingCoordinator.shared.beginSession()
        monitor.start(
            onFocusLost: { [weak self] in
                self?.cancelRecording()
            },
            handler: { [weak self] event in
                self?.handleMonitoredEvent(event) ?? event
            }
        )
    }

    @discardableResult
    internal func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
        guard editing != nil else { return event }
        switch event.type {
        case .flagsChanged:
            recordingModifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            return event
        case .leftMouseDown, .rightMouseDown:
            if isMouseEventInsideAnchor(event, anchorView: recordingAnchorView) {
                return event
            }
            cancelRecording()
            return event
        case .keyDown:
            return handleRecordedEvent(event) ? nil : event
        default:
            return event
        }
    }

    public func clearMessage() {
        message = ""
        messageAction = nil
    }

    public func cancelRecording() {
        monitor.stop()
        editing = nil
        message = ""
        messageAction = nil
        recordingModifiers = []
        recordingAnchorView = nil
        if let session = recordingSessionID {
            recordingSessionID = nil
            HotKeyRecordingCoordinator.shared.endSession(session)
        }
    }

    @discardableResult
    public func handleRecordedEvent(_ event: NSEvent) -> Bool {
        guard let editing else { return false }

        if event.type == .flagsChanged {
            recordingModifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            return true
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            cancelRecording()
            return false
        }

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
            messageAction = editing
        } catch {
            message = error.localizedDescription
            messageAction = editing
        }
        return true
    }

    @discardableResult
    public func assign(_ combo: KeyCombo?, to action: Action) -> Bool {
        if let combo, let conflict = conflictingAction(for: combo, excluding: action) {
            message = HotKeyValidationError.alreadyAssigned(combo, actionTitle: conflict.title)
                .localizedMessage(in: locale)
            messageAction = action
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
    public func reset(_ action: Action) -> Bool {
        assign(defaultBindings[action], to: action)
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
            messageAction = targetAction
            return false
        }

        if handlerFailed {
            message = ModaHotKeyLocalization.localized("全局快捷键服务不可用。", in: locale)
            messageAction = targetAction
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
                    message = ModaHotKeyLocalization.format(
                        "%@ 已被系统或其他应用占用。",
                        in: locale,
                        display
                    )
                    messageAction = targetAction ?? action
                    onFailure?(action, combo, reason)
                    return false
                }
            }
            registrations.merge(pending) { existing, _ in existing }
        }

        bindings = updated
        persist()
        cancelRecording()

        if isStarted {
            if isSuspended {
                for token in registrations.values {
                    backend.unregister(token)
                }
                registrations.removeAll()
            } else {
                refreshRegistrations()
            }
        } else {
            failed.removeAll()
        }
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
        if isStarted && !isSuspended {
            refreshRegistrations()
        } else if !isStarted {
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
            if isStarted && !isSuspended {
                refreshRegistrations()
            }
        }
    }

    public func conflictingAction(for combo: KeyCombo, excluding action: Action? = nil) -> Action? {
        bindings.first { $0.key != action && $0.value.id == combo.id }?.key
    }

    public func hint(for action: Action) -> String {
        guard let combo = bindings[action] else { return "" }
        let suffix = failed.contains(action) ? ModaHotKeyLocalization.localized("（已占用）", in: locale) : ""
        return combo.display(in: locale) + suffix
    }

    public func receive(_ comboID: UInt32) {
        guard !isSuspended,
              registrations[comboID] != nil,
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
