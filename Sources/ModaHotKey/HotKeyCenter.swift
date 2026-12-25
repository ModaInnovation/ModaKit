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

/// Multiplexes Carbon `kEventHotKeyPressed` events across multiple `CarbonHotKeyBackend`
/// instances so sibling `HotKeyCenter`s never swallow each other's or external hotkeys.
@MainActor
internal final class CarbonHotKeyDispatcher {
    static let shared = CarbonHotKeyDispatcher()

    typealias HandlerInstaller = (@escaping (OSType, UInt32) -> OSStatus) -> (OSStatus, EventHandlerRef?)
    typealias HandlerRemover = (EventHandlerRef?) -> Void

    private struct Entry {
        let signature: OSType
        let ownsComboID: (UInt32) -> Bool
        let onHotKey: @MainActor (UInt32) -> Void
    }

    private let installEventHandler: HandlerInstaller
    private let removeEventHandler: HandlerRemover
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var handlerInstalled = false
    private var handlerRef: EventHandlerRef?

    internal var hasInstalledHandler: Bool { handlerInstalled }
    internal var registeredBackendCount: Int { entries.count }

    init(installEventHandler: HandlerInstaller? = nil, removeEventHandler: HandlerRemover? = nil) {
        var boxHolder: AnyObject?
        self.installEventHandler = installEventHandler ?? { callback in
            final class Box { let cb: (OSType, UInt32) -> OSStatus; init(_ cb: @escaping (OSType, UInt32) -> OSStatus) { self.cb = cb } }
            let box = Box(callback)
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            var ref: EventHandlerRef?
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                var id = EventHotKeyID()
                guard let event, let context,
                      GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else {
                    return OSStatus(eventNotHandledErr)
                }
                return Unmanaged<Box>.fromOpaque(context).takeUnretainedValue().cb(id.signature, id.id)
            }, 1, &spec, Unmanaged.passUnretained(box).toOpaque(), &ref)
            if status == noErr { boxHolder = box }
            return (status, ref)
        }
        self.removeEventHandler = removeEventHandler ?? { ref in
            if let ref { RemoveEventHandler(ref) }
            boxHolder = nil
        }
        _ = boxHolder
    }

    func register(id: ObjectIdentifier, signature: OSType, ownsComboID: @escaping (UInt32) -> Bool, onHotKey: @escaping @MainActor (UInt32) -> Void) -> OSStatus {
        if !handlerInstalled {
            let (status, ref) = installEventHandler { [weak self] sig, comboID in
                MainActor.assumeIsolated { self?.dispatch(signature: sig, id: comboID) ?? OSStatus(eventNotHandledErr) }
            }
            guard status == noErr else { return status }
            handlerInstalled = true; handlerRef = ref
        }
        entries[id] = Entry(signature: signature, ownsComboID: ownsComboID, onHotKey: onHotKey)
        return noErr
    }

    func unregister(id: ObjectIdentifier) {
        entries.removeValue(forKey: id)
        if entries.isEmpty && handlerInstalled {
            removeEventHandler(handlerRef); handlerRef = nil; handlerInstalled = false
        }
    }

    @discardableResult
    func dispatch(signature: OSType, id: UInt32) -> OSStatus {
        let matches = entries.values.filter { $0.signature == signature && $0.ownsComboID(id) }
        guard !matches.isEmpty else { return OSStatus(eventNotHandledErr) }
        matches.forEach { $0.onHotKey(id) }
        return noErr
    }
}

public final class CarbonHotKeyBackend: HotKeyRegistrationBackend {
    typealias HotKeyRegistrar = (KeyCombo, OSType) -> (OSStatus, EventHotKeyRef?)
    typealias HotKeyUnregistrar = (EventHotKeyRef?) -> Void

    private struct CleanupTransfer: @unchecked Sendable {
        let backendID: ObjectIdentifier, dispatcher: CarbonHotKeyDispatcher?
        let hotKeys: [EventHotKeyRef?], unregisterHotKey: HotKeyUnregistrar, shouldUnregisterDispatcher: Bool
        var isEmpty: Bool { !shouldUnregisterDispatcher && hotKeys.isEmpty }
        func performOnMainThread() {
            hotKeys.forEach(unregisterHotKey)
            if shouldUnregisterDispatcher { MainActor.assumeIsolated { (dispatcher ?? .shared).unregister(id: backendID) } }
        }
    }

    public let signature: OSType
    private let dispatcher: CarbonHotKeyDispatcher?
    private let registerHotKey: HotKeyRegistrar
    private let unregisterHotKey: HotKeyUnregistrar
    private var isInstalled = false, nextTokenID: UInt64 = 1
    private var hotKeys: [UInt64: (ref: EventHotKeyRef?, comboID: UInt32)] = [:]
    private var comboIDCounts: [UInt32: Int] = [:]

    public convenience init(signature: OSType = 0x4D44_4B59) { self.init(signature: signature, dispatcher: nil) }

    internal init(signature: OSType = 0x4D44_4B59, dispatcher: CarbonHotKeyDispatcher?, registerHotKey: HotKeyRegistrar? = nil, unregisterHotKey: HotKeyUnregistrar? = nil) {
        self.signature = signature; self.dispatcher = dispatcher
        self.registerHotKey = registerHotKey ?? { combo, sig in
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(combo.code, combo.modifiers, EventHotKeyID(signature: sig, id: combo.id), GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
            return (status == noErr && ref == nil ? OSStatus(eventInternalErr) : status, ref)
        }
        self.unregisterHotKey = unregisterHotKey ?? { if let ref = $0 { UnregisterEventHotKey(ref) } }
    }

    deinit {
        let transfer = takeCleanupTransfer()
        guard !transfer.isEmpty else { return }
        if Thread.isMainThread { transfer.performOnMainThread() } else { DispatchQueue.main.async { transfer.performOnMainThread() } }
    }

    @MainActor
    public func installHandler(onHotKey: @escaping @MainActor (UInt32) -> Void) -> OSStatus {
        guard !isInstalled else { return noErr }
        let status = (dispatcher ?? .shared).register(id: ObjectIdentifier(self), signature: signature, ownsComboID: { [weak self] in self?.ownsComboID($0) ?? false }, onHotKey: onHotKey)
        if status == noErr { isInstalled = true }
        return status
    }

    @MainActor public func removeHandler() { takeCleanupTransfer().performOnMainThread() }
    @MainActor public func isReservedBySystem(_ combo: KeyCombo) -> Bool { combo.isReservedBySystem }

    @MainActor
    public func register(_ combo: KeyCombo) -> Result<HotKeyRegistrationToken, HotKeyFailureReason> {
        let (status, ref) = registerHotKey(combo, signature)
        guard status == noErr else { return .failure(.registrationFailed(status)) }
        let tokenID = nextTokenID; nextTokenID += 1
        hotKeys[tokenID] = (ref, combo.id)
        comboIDCounts[combo.id, default: 0] += 1
        return .success(HotKeyRegistrationToken(rawValue: tokenID))
    }

    @MainActor
    public func unregister(_ token: HotKeyRegistrationToken) {
        guard let entry = hotKeys.removeValue(forKey: token.rawValue) else { return }
        if let rem = comboIDCounts[entry.comboID] {
            if rem <= 1 { comboIDCounts.removeValue(forKey: entry.comboID) } else { comboIDCounts[entry.comboID] = rem - 1 }
        }
        unregisterHotKey(entry.ref)
    }

    private func ownsComboID(_ comboID: UInt32) -> Bool { (comboIDCounts[comboID] ?? 0) > 0 }

    private func takeCleanupTransfer() -> CleanupTransfer {
        let transfer = CleanupTransfer(backendID: ObjectIdentifier(self), dispatcher: dispatcher, hotKeys: hotKeys.values.map(\.ref), unregisterHotKey: unregisterHotKey, shouldUnregisterDispatcher: isInstalled)
        isInstalled = false; hotKeys.removeAll(); comboIDCounts.removeAll()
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

private final class HotKeySystemObserverBox {
    let workspaceNotificationCenter: NotificationCenter, inputSourceNotificationCenter: NotificationCenter
    var wakeObserver: NSObjectProtocol?, inputSourceObserver: NSObjectProtocol?

    init(workspaceNotificationCenter: NotificationCenter, inputSourceNotificationCenter: NotificationCenter) {
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.inputSourceNotificationCenter = inputSourceNotificationCenter
    }

    func start(onWake: @escaping @MainActor () -> Void, onInputSourceChanged: @escaping @MainActor () -> Void) {
        if wakeObserver == nil {
            wakeObserver = workspaceNotificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated(onWake) }
        }
        if inputSourceObserver == nil {
            inputSourceObserver = inputSourceNotificationCenter.addObserver(forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { _ in MainActor.assumeIsolated(onInputSourceChanged) }
        }
    }

    func stop() {
        if let wakeObserver { workspaceNotificationCenter.removeObserver(wakeObserver); self.wakeObserver = nil }
        if let inputSourceObserver { inputSourceNotificationCenter.removeObserver(inputSourceObserver); self.inputSourceObserver = nil }
    }

    deinit { stop() }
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
    private let systemObservers: HotKeySystemObserverBox
    private let keyNameTranslator: (UInt32) -> String?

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
        migrateLoaded: ((inout [Action: KeyCombo], UserDefaults) -> Void)? = nil,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        inputSourceNotificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        keyNameTranslator: ((UInt32) -> String?)? = nil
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
        self.systemObservers = HotKeySystemObserverBox(
            workspaceNotificationCenter: workspaceNotificationCenter,
            inputSourceNotificationCenter: inputSourceNotificationCenter
        )
        self.keyNameTranslator = keyNameTranslator ?? { KeyCombo.translatedKeyName(for: Int($0)) }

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
        migrateLoaded: ((inout [Action: KeyCombo], UserDefaults) -> Void)? = nil,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        inputSourceNotificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        keyNameTranslator: ((UInt32) -> String?)? = nil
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
            migrateLoaded: migrateLoaded,
            workspaceNotificationCenter: workspaceNotificationCenter,
            inputSourceNotificationCenter: inputSourceNotificationCenter,
            keyNameTranslator: keyNameTranslator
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
        systemObservers.start(
            onWake: { [weak self] in self?.reregisterActiveHotKeys() },
            onInputSourceChanged: { [weak self] in self?.handleKeyboardLayoutChanged() }
        )
        if !isSuspended {
            refreshRegistrations()
        }
    }

    public func unregisterAll() {
        cancelRecording()
        systemObservers.stop()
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

    public func reregisterActiveHotKeys() {
        guard isStarted, !isSuspended else { return }
        for token in registrations.values {
            backend.unregister(token)
        }
        registrations.removeAll()
        refreshRegistrations()
    }

    private func handleKeyboardLayoutChanged() {
        var updated = bindings
        var changed = false
        for (action, combo) in bindings {
            if let translated = keyNameTranslator(combo.code), !translated.isEmpty, translated != combo.name {
                updated[action] = KeyCombo(code: combo.code, modifiers: combo.modifiers, name: translated)
                changed = true
            }
        }
        if changed {
            bindings = updated
        }
        reregisterActiveHotKeys()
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
