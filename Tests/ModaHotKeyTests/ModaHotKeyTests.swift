import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import ModaAppCore
import ModaDesign
import os
import Testing
@testable import ModaHotKey

private enum SampleAction: String, CaseIterable, HotKeyAction {
    case capture
    case pause
    case stop
    case itemA
    case itemB

    var title: String {
        switch self {
        case .capture: "Capture"
        case .pause: "Pause"
        case .stop: "Stop"
        case .itemA: "Item A"
        case .itemB: "Item B"
        }
    }

    var isRecordingOnly: Bool {
        self == .pause || self == .stop
    }

    var defaultCombo: KeyCombo? {
        switch self {
        case .capture:
            KeyCombo(code: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey), name: "A")
        case .pause:
            KeyCombo(code: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey | optionKey), name: "P")
        case .stop:
            KeyCombo(code: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey), name: "S")
        case .itemA, .itemB:
            nil
        }
    }
}

private enum LegacyBarAction: Hashable, Codable, Sendable {
    case toggle
    case find
    case item(String)

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "toggle": self = .toggle
        case "find": self = .find
        default: self = .item(value)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .toggle: try container.encode("toggle")
        case .find: try container.encode("find")
        case .item(let key): try container.encode(key)
        }
    }
}

private final class MockHotKeyBackend: HotKeyRegistrationBackend {
    var installStatus: OSStatus = noErr
    var handlerInstalled = false
    var onHotKey: (@MainActor (UInt32) -> Void)?
    var reservedCombos: Set<KeyCombo> = []
    var failingCombos: [KeyCombo: OSStatus] = [:]
    var activeRegistrations: [HotKeyRegistrationToken: KeyCombo] = [:]
    var registerCalls: [KeyCombo] = []
    var unregisterCalls: [HotKeyRegistrationToken] = []
    private var nextToken: UInt64 = 1

    @MainActor
    func installHandler(onHotKey: @escaping @MainActor (UInt32) -> Void) -> OSStatus {
        guard installStatus == noErr else { return installStatus }
        handlerInstalled = true
        self.onHotKey = onHotKey
        return noErr
    }

    @MainActor
    func removeHandler() {
        handlerInstalled = false
        onHotKey = nil
    }

    @MainActor
    func isReservedBySystem(_ combo: KeyCombo) -> Bool {
        reservedCombos.contains(combo)
    }

    @MainActor
    func register(_ combo: KeyCombo) -> Result<HotKeyRegistrationToken, HotKeyFailureReason> {
        registerCalls.append(combo)
        if let status = failingCombos[combo] {
            return .failure(.registrationFailed(status))
        }
        let token = HotKeyRegistrationToken(rawValue: nextToken)
        nextToken += 1
        activeRegistrations[token] = combo
        return .success(token)
    }

    @MainActor
    func unregister(_ token: HotKeyRegistrationToken) {
        unregisterCalls.append(token)
        activeRegistrations.removeValue(forKey: token)
    }
}

private func makeLocale(_ language: ModaLanguage) -> ModaLocale {
    let suiteName = "ModaHotKeyTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    return ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
}

@Suite("ModaHotKey")
struct ModaHotKeyTests {
    @Test("Decodes legacy modaBar, modaTile, and modaShot JSON and preserves exact schema on encode")
    func legacyJSONCompatibility() throws {
        let ctrlOpt = UInt32(controlKey | optionKey)

        // modaBar format: [Action: KeyCombo] encodes as alternating array when Action is not String RawRepresentable,
        // and Space was stored with Chinese name "空格".
        let modaBarJSON = """
        [
          "toggle", {"code": \(kVK_ANSI_B), "modifiers": \(ctrlOpt), "name": "B"},
          "find", {"code": \(kVK_Space), "modifiers": \(ctrlOpt), "name": "空格"},
          "com.apple.controlcenter/WiFi", {"code": \(kVK_ANSI_W), "modifiers": \(ctrlOpt), "name": "W"}
        ]
        """
        let barMap = try JSONDecoder().decode([LegacyBarAction: KeyCombo].self, from: Data(modaBarJSON.utf8))
        #expect(barMap[.toggle] == KeyCombo(code: UInt32(kVK_ANSI_B), modifiers: ctrlOpt, name: "B"))
        #expect(barMap[.find] == KeyCombo(code: UInt32(kVK_Space), modifiers: ctrlOpt, name: "Space"))
        #expect(barMap[.item("com.apple.controlcenter/WiFi")]?.name == "W")

        // modaTile / modaShot format: Swift's JSONEncoder encodes `[Enum: KeyCombo]` as an alternating JSON array
        // when the enum does not conform to `CodingKeyRepresentable`, with Space stored as "Space" or "空格".
        let modaTileJSON = """
        [
          "capture", {"code": \(kVK_ANSI_T), "modifiers": \(ctrlOpt), "name": "T"},
          "pause", {"code": \(kVK_Space), "modifiers": \(ctrlOpt), "name": "Space"}
        ]
        """
        let tileMap = try JSONDecoder().decode([SampleAction: KeyCombo].self, from: Data(modaTileJSON.utf8))
        #expect(tileMap[.capture]?.display(in: makeLocale(.english)) == "⌃⌥T")
        #expect(tileMap[.pause]?.display(in: makeLocale(.chinese)) == "⌃⌥空格")
        #expect(tileMap[.pause]?.display(in: makeLocale(.english)) == "⌃⌥Space")

        // String-keyed JSON object also decodes cleanly.
        let stringKeyedJSON = """
        {
          "screenshot": {"code": \(kVK_ANSI_A), "modifiers": \(ctrlOpt), "name": "A"},
          "space": {"code": \(kVK_Space), "modifiers": \(ctrlOpt), "name": "空格"}
        }
        """
        let stringMap = try JSONDecoder().decode([String: KeyCombo].self, from: Data(stringKeyedJSON.utf8))
        #expect(stringMap["screenshot"]?.display(in: makeLocale(.english)) == "⌃⌥A")
        #expect(stringMap["space"]?.display(in: makeLocale(.english)) == "⌃⌥Space")

        // Missing or empty `name` falls back safely to keyCode-derived name.
        let minimalJSON = #"{"code": \#(kVK_F5), "modifiers": 0}"#
        let f5 = try JSONDecoder().decode(KeyCombo.self, from: Data(minimalJSON.utf8))
        #expect(f5.name == "F5")
        #expect(f5.labels(in: makeLocale(.english)) == ["F5"])

        // Round-trip encodes exact legacy field names (`code`, `modifiers`, `name`).
        let encoded = try JSONEncoder().encode(f5)
        let raw = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(raw.keys) == Set(["code", "modifiers", "name"]))
        #expect((raw["code"] as? NSNumber)?.uint32Value == UInt32(kVK_F5))
        #expect((raw["modifiers"] as? NSNumber)?.uint32Value == 0)
        #expect(raw["name"] as? String == "F5")
    }

    @Test("Renders modifier order ⌃⌥⇧⌘ and localized key caps in Chinese and English")
    func rendersKeyCapsAndLocales() {
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)

        let allMods = UInt32(cmdKey | shiftKey | optionKey | controlKey)
        let spaceCombo = KeyCombo(code: UInt32(kVK_Space), modifiers: allMods, name: "空格")
        #expect(spaceCombo.labels(in: zh) == ["⌃", "⌥", "⇧", "⌘", "空格"])
        #expect(spaceCombo.display(in: zh) == "⌃⌥⇧⌘空格")
        #expect(spaceCombo.labels(in: en) == ["⌃", "⌥", "⇧", "⌘", "Space"])
        #expect(spaceCombo.display(in: en) == "⌃⌥⇧⌘Space")

        let arrowCombo = KeyCombo(code: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey | optionKey), name: "Left")
        #expect(arrowCombo.labels(in: en) == ["⌃", "⌥", "←"])

        let returnCombo = KeyCombo(code: UInt32(kVK_Return), modifiers: UInt32(cmdKey), name: "Return")
        #expect(returnCombo.labels(in: zh) == ["⌘", "↩"])

        let deleteCombo = KeyCombo(code: UInt32(kVK_Delete), modifiers: UInt32(optionKey), name: "Delete")
        #expect(deleteCombo.labels(in: en) == ["⌥", "⌫"])
    }

    @Test("Validates editing blacklist, custom blocked combos, modifiers, and system symbolic hotkeys")
    func validationPoliciesAndSystemHotKeys() {
        let cmdC = KeyCombo(code: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey), name: "C")
        let cmdShiftZ = KeyCombo(code: UInt32(kVK_ANSI_Z), modifiers: UInt32(cmdKey | shiftKey), name: "Z")
        let cmdShiftC = KeyCombo(code: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | shiftKey), name: "C")
        let bareA = KeyCombo(code: UInt32(kVK_ANSI_A), modifiers: 0, name: "A")
        let f8 = KeyCombo(code: UInt32(kVK_F8), modifiers: 0, name: "F8")

        let standard = HotKeyValidationPolicy.standard
        #expect(throws: HotKeyValidationError.reservedForEditing(cmdC)) {
            try standard.validate(cmdC, systemReservedChecker: { _ in false })
        }
        #expect(throws: HotKeyValidationError.reservedForEditing(cmdShiftZ)) {
            try standard.validate(cmdShiftZ, systemReservedChecker: { _ in false })
        }
        #expect(throws: HotKeyValidationError.missingModifier) {
            try standard.validate(bareA, systemReservedChecker: { _ in false })
        }
        #expect(throws: Never.self) {
            try standard.validate(f8, systemReservedChecker: { _ in false })
            try standard.validate(cmdShiftC, systemReservedChecker: { _ in false })
        }

        // Custom extension & opt-out
        var custom = HotKeyValidationPolicy(
            blockStandardEditingShortcuts: false,
            allowFunctionKeysWithoutModifiers: false,
            checkSystemReservedHotKeys: true,
            additionalBlockedCombos: [cmdShiftC]
        )
        #expect(throws: Never.self) {
            try custom.validate(cmdC, systemReservedChecker: { _ in false })
        }
        #expect(throws: HotKeyValidationError.reservedForEditing(cmdShiftC)) {
            try custom.validate(cmdShiftC, systemReservedChecker: { _ in false })
        }
        #expect(throws: HotKeyValidationError.missingModifier) {
            try custom.validate(f8, systemReservedChecker: { _ in false })
        }

        // System symbolic hotkeys matching
        let symbolic: [[String: Any]] = [
            [
                kHISymbolicHotKeyEnabled: true,
                kHISymbolicHotKeyCode: NSNumber(value: kVK_Space),
                kHISymbolicHotKeyModifiers: NSNumber(value: cmdKey),
            ],
            [
                kHISymbolicHotKeyEnabled: false,
                kHISymbolicHotKeyCode: NSNumber(value: kVK_ANSI_K),
                kHISymbolicHotKeyModifiers: NSNumber(value: controlKey | optionKey),
            ],
        ]
        let spotlight = KeyCombo(code: UInt32(kVK_Space), modifiers: UInt32(cmdKey), name: "Space")
        let disabledKey = KeyCombo(code: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey), name: "K")
        #expect(spotlight.isReservedBySystem(in: symbolic))
        #expect(!disabledKey.isReservedBySystem(in: symbolic))

        custom.blockStandardEditingShortcuts = false
        #expect(throws: HotKeyValidationError.reservedBySystem(spotlight)) {
            try custom.validate(spotlight, systemReservedChecker: { $0.isReservedBySystem(in: symbolic) })
        }
    }

    @Test("HotKeyCenter supports same-app conflict checks, transactional rollback, conditional subsets, migration, and cleanup")
    @MainActor
    func centerLifecycleAndTransactions() {
        let suiteName = "ModaHotKeyTests.center.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockHotKeyBackend()
        let en = makeLocale(.english)
        var recordingActive = false
        var failures: [(SampleAction?, KeyCombo?, HotKeyFailureReason)] = []

        let center = HotKeyCenter<SampleAction>(
            defaults: defaults,
            storageKey: "globalShortcuts",
            locale: en,
            isActionActive: { !recordingActive ? !$0.isRecordingOnly : true },
            backend: backend
        )
        center.onFailure = { action, combo, reason in
            failures.append((action, combo, reason))
        }

        center.start()
        #expect(backend.handlerInstalled)
        // Only `.capture` is active while not recording; `.pause` and `.stop` stay deferred.
        #expect(Set(backend.activeRegistrations.values) == Set([SampleAction.capture.defaultCombo!]))

        // Enable recording subset -> pause & stop register immediately.
        recordingActive = true
        center.setActiveFilter { !recordingActive ? !$0.isRecordingOnly : true }
        #expect(backend.activeRegistrations.count == 3)

        // Same-app conflict check.
        let pauseCombo = SampleAction.pause.defaultCombo!
        let conflictOK = center.assign(pauseCombo, to: .capture)
        #expect(!conflictOK)
        #expect(center.message.contains("Pause"))

        // Transactional apply rollback: first combo succeeds, second fails -> first is unregistered and original bindings remain.
        let newCapture = KeyCombo(code: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey), name: "K")
        let blockedPause = KeyCombo(code: UInt32(kVK_ANSI_L), modifiers: UInt32(controlKey | optionKey), name: "L")
        backend.failingCombos[blockedPause] = OSStatus(-9876)

        let beforeBindings = center.bindings
        let beforeActive = Set(backend.activeRegistrations.values)
        var candidate = center.bindings
        candidate[.capture] = newCapture
        candidate[.pause] = blockedPause

        let applied = center.apply(candidate)
        #expect(!applied)
        #expect(center.bindings == beforeBindings)
        #expect(Set(backend.activeRegistrations.values) == beforeActive)
        #expect(failures.last?.2 == .registrationFailed(OSStatus(-9876)))

        // Assign itemA and migrate itemA -> itemB cleanly.
        let itemCombo = KeyCombo(code: UInt32(kVK_ANSI_J), modifiers: UInt32(controlKey | optionKey), name: "J")
        #expect(center.assign(itemCombo, to: .itemA))
        #expect(center.bindings[.itemA] == itemCombo)

        center.migrate([.itemA: .itemB])
        #expect(center.bindings[.itemA] == nil)
        #expect(center.bindings[.itemB] == itemCombo)

        // Dispatch hotkey triggers perform callback.
        var performed: [SampleAction] = []
        center.perform = { performed.append($0) }
        backend.onHotKey?(itemCombo.id)
        #expect(performed == [.itemB])

        // Reset builtins while keeping itemB.
        #expect(center.reset(keeping: { $0 == .itemB }))
        #expect(center.bindings[.itemB] == itemCombo)
        #expect(center.bindings[.capture] == SampleAction.capture.defaultCombo)

        // Clean teardown unregisters everything and removes Carbon handler.
        center.unregisterAll()
        #expect(!backend.handlerInstalled)
        #expect(backend.activeRegistrations.isEmpty)
    }

    @Test("Managed ShortcutRecorder cancels active recording and removes local monitor on disappear")
    @MainActor
    func managedRecorderCancelsRecordingOnDisappear() {
        let suiteName = "ModaHotKeyTests.disappear.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockHotKeyBackend()
        let center = HotKeyCenter<SampleAction>(
            defaults: defaults,
            storageKey: "shortcuts",
            locale: makeLocale(.english),
            backend: backend
        )
        var performed: [SampleAction] = []
        center.perform = { performed.append($0) }
        center.start()

        let captureRecorder = ShortcutRecorder(action: .capture, center: center)
        let pauseRecorder = ShortcutRecorder(action: .pause, center: center)

        center.beginRecording(.capture)
        #expect(center.editing == .capture)
        #expect(center.isMonitoringLocalEvents)

        // Disappearance of an unrelated row must not cancel `.capture` recording.
        pauseRecorder.handleDisappear()
        #expect(center.editing == .capture)
        #expect(center.isMonitoringLocalEvents)

        // Disappearance of the recording row cancels recording and removes the local monitor.
        captureRecorder.handleDisappear()
        #expect(center.editing == nil)
        #expect(center.message.isEmpty)
        #expect(!center.isMonitoringLocalEvents)

        // Global hotkey dispatch works normally once recording is cancelled.
        let captureCombo = SampleAction.capture.defaultCombo!
        backend.onHotKey?(captureCombo.id)
        #expect(performed == [.capture])

        center.unregisterAll()
    }

    @Test("Unchanged failed binding does not block updating unrelated shortcuts while preserving rollback")
    @MainActor
    func unchangedFailedBindingDoesNotBlockUnrelatedUpdates() {
        let suiteName = "ModaHotKeyTests.failedBypass.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockHotKeyBackend()
        let captureDefault = SampleAction.capture.defaultCombo!
        backend.failingCombos[captureDefault] = OSStatus(-9876)

        let center = HotKeyCenter<SampleAction>(
            defaults: defaults,
            storageKey: "shortcuts",
            locale: makeLocale(.english),
            backend: backend
        )
        center.start()

        #expect(center.failed == [.capture])
        #expect(Set(backend.activeRegistrations.values) == Set([SampleAction.pause.defaultCombo!, SampleAction.stop.defaultCombo!]))

        // Updating an unrelated action succeeds even though `.capture` remains failed.
        let newPause = KeyCombo(code: UInt32(kVK_ANSI_U), modifiers: UInt32(controlKey | optionKey), name: "U")
        #expect(center.assign(newPause, to: .pause))
        #expect(center.bindings[.pause] == newPause)
        #expect(center.failed == [.capture])
        #expect(backend.activeRegistrations.values.contains(newPause))

        // Direct apply() of another unrelated action also succeeds.
        let newItemA = KeyCombo(code: UInt32(kVK_ANSI_I), modifiers: UInt32(controlKey | optionKey), name: "I")
        var updated = center.bindings
        updated[.itemA] = newItemA
        #expect(center.apply(updated))
        #expect(center.bindings[.itemA] == newItemA)
        #expect(center.failed == [.capture])

        // Transactional rollback still triggers when a newly modified combo fails.
        let nextItemA = KeyCombo(code: UInt32(kVK_ANSI_O), modifiers: UInt32(controlKey | optionKey), name: "O")
        let blockedItemB = KeyCombo(code: UInt32(kVK_ANSI_L), modifiers: UInt32(controlKey | optionKey), name: "L")
        backend.failingCombos[blockedItemB] = OSStatus(-9877)

        let bindingsBeforeRollback = center.bindings
        let activeBeforeRollback = Set(backend.activeRegistrations.values)
        var badBatch = center.bindings
        badBatch[.itemA] = nextItemA
        badBatch[.itemB] = blockedItemB
        #expect(!center.apply(badBatch))
        #expect(center.bindings == bindingsBeforeRollback)
        #expect(Set(backend.activeRegistrations.values) == activeBeforeRollback)

        // Explicitly retrying the failed action reports failure while occupied, then recovers once free.
        #expect(!center.assign(captureDefault, to: .capture))
        #expect(center.failed.contains(.capture))
        #expect(!center.message.isEmpty)

        backend.failingCombos.removeValue(forKey: captureDefault)
        #expect(center.assign(captureDefault, to: .capture))
        #expect(center.failed.isEmpty)
        #expect(backend.activeRegistrations.values.contains(captureDefault))

        center.unregisterAll()
    }

    @Test("HotKeyCenter supports ref-counted suspend/resume, recording isolation, single-key reset, focus-loss cancel, and live modifier preview")
    @MainActor
    func suspendResumeSingleResetFocusLossAndModifiers() throws {
        let suiteName = "ModaHotKeyTests.wave0b2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockHotKeyBackend()
        let nc = NotificationCenter()
        let en = makeLocale(.english)
        let center = HotKeyCenter<SampleAction>(
            defaults: defaults,
            storageKey: "shortcuts",
            locale: en,
            backend: backend,
            notificationCenter: nc
        )
        center.start()
        #expect(backend.activeRegistrations.count == 3)

        // Nested suspendRegistrations / resumeRegistrations uses reference counting.
        center.suspendRegistrations()
        #expect(center.isSuspended)
        #expect(backend.activeRegistrations.isEmpty)

        center.suspendRegistrations()
        #expect(center.isSuspended)
        #expect(backend.activeRegistrations.isEmpty)

        center.resumeRegistrations()
        #expect(center.isSuspended)
        #expect(backend.activeRegistrations.isEmpty)

        center.resumeRegistrations()
        #expect(!center.isSuspended)
        #expect(backend.activeRegistrations.count == 3)

        // Entering recording suspends Carbon registrations and sets ModaSettingsWindow.isCapturingShortcut.
        center.beginRecording(.capture)
        #expect(center.isSuspended)
        #expect(backend.activeRegistrations.isEmpty)
        #expect(ModaSettingsWindow.isCapturingShortcut)
        #expect(center.localMonitorObserverCount == 2)

        // Live modifier preview updates via .flagsChanged.
        let flagsEvent = try #require(
            NSEvent.keyEvent(
                with: .flagsChanged,
                location: .zero,
                modifierFlags: [.command, .shift],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: UInt16(kVK_Command)
            )
        )
        #expect(center.handleRecordedEvent(flagsEvent))
        #expect(center.recordingModifiers == [.command, .shift])
        #expect(KeyCombo.modifierLabels(for: center.recordingModifiers) == ["⇧", "⌘"])

        // Window resign-key immediately cancels ghost recording and removes all observers.
        nc.post(name: NSWindow.didResignKeyNotification, object: nil)
        #expect(center.editing == nil)
        #expect(center.recordingModifiers.isEmpty)
        #expect(!center.isMonitoringLocalEvents)
        #expect(center.localMonitorObserverCount == 0)
        #expect(!center.isSuspended)
        #expect(!ModaSettingsWindow.isCapturingShortcut)
        #expect(backend.activeRegistrations.count == 3)

        // App resign-active also cancels recording cleanly.
        center.beginRecording(.pause)
        #expect(center.editing == .pause)
        nc.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(center.editing == nil)
        #expect(center.localMonitorObserverCount == 0)
        #expect(backend.activeRegistrations.count == 3)

        // Standalone recording session via HotKeyRecordingCoordinator also suspends active HotKeyCenter.
        let standaloneToken = HotKeyRecordingCoordinator.shared.beginSession()
        #expect(center.isSuspended)
        #expect(backend.activeRegistrations.isEmpty)
        #expect(ModaSettingsWindow.isCapturingShortcut)
        HotKeyRecordingCoordinator.shared.endSession(standaloneToken)
        #expect(!center.isSuspended)
        #expect(backend.activeRegistrations.count == 3)
        #expect(!ModaSettingsWindow.isCapturingShortcut)

        // Single-key reset restores only the targeted action to its default.
        let customCapture = KeyCombo(code: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey), name: "K")
        let customPause = KeyCombo(code: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey), name: "M")
        #expect(center.assign(customCapture, to: .capture))
        #expect(center.assign(customPause, to: .pause))
        #expect(center.isModified(.capture))
        #expect(center.isModified(.pause))

        #expect(center.reset(.capture))
        #expect(center.bindings[.capture] == SampleAction.capture.defaultCombo)
        #expect(!center.isModified(.capture))
        #expect(center.bindings[.pause] == customPause)

        // Single-key reset reports conflict when another action holds the default combo.
        let pauseDefault = SampleAction.pause.defaultCombo!
        #expect(center.assign(pauseDefault, to: .itemA))
        #expect(!center.reset(.pause))
        #expect(center.messageAction == .pause)
        #expect(center.message.contains("Item A"))

        // Verify ModaHotKeyLocalization bilingual table.
        let zh = makeLocale(.chinese)
        for (key, expected) in ModaHotKeyLocalization.table.english {
            #expect(ModaHotKeyLocalization.localized(key, in: zh) == key)
            #expect(ModaHotKeyLocalization.localized(key, in: en) == expected)
            #expect(en.localized(key) == expected)
        }

        // Verify ModaHotKeyRow defaults showsInlineError = true.
        let row = ModaHotKeyRow(action: .capture, center: center)
        #expect(row.showsInlineError)
        _ = row.body

        center.unregisterAll()
    }

    @Test("Clicking cancel (x) inside recorder anchor cancels recording without clearing existing shortcut")
    @MainActor
    func clickingCancelInsideAnchorPreservesExistingShortcut() throws {
        let suiteName = "ModaHotKeyTests.cancelX.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockHotKeyBackend()
        let center = HotKeyCenter<SampleAction>(
            defaults: defaults,
            storageKey: "shortcuts",
            locale: makeLocale(.english),
            backend: backend
        )
        center.start()
        defer { center.unregisterAll() }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let contentView = try #require(window.contentView)
        // Anchor spans the full outer HStack covering both the recorder button and the trailing x button.
        let anchorView = NSView(frame: NSRect(x: 40, y: 40, width: 160, height: 26))
        contentView.addSubview(anchorView)

        let originalCapture = try #require(center.bindings[.capture])
        center.beginRecording(.capture, anchorView: anchorView)
        #expect(center.editing == .capture)

        // Mouse down on the trailing x button (inside anchorView bounds) must NOT cancel prematurely.
        let clickOnX = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 188, y: 53),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )
        _ = center.handleMonitoredEvent(clickOnX)
        #expect(center.editing == .capture)

        // Button's onClear action sees center.editing == .capture and cancels without deleting the existing combo.
        if center.editing == .capture {
            center.cancelRecording()
        } else {
            center.assign(nil, to: .capture)
        }
        #expect(center.editing == nil)
        #expect(center.bindings[.capture] == originalCapture)

        // Clicking outside anchorView bounds immediately cancels recording.
        center.beginRecording(.capture, anchorView: anchorView)
        #expect(center.editing == .capture)
        let clickOutside = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 10, y: 10),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 1
            )
        )
        _ = center.handleMonitoredEvent(clickOutside)
        #expect(center.editing == nil)
        #expect(center.bindings[.capture] == originalCapture)

        // Same invariant holds for StandaloneRecorderController.
        var standaloneCombo: KeyCombo? = originalCapture
        let controller = StandaloneRecorderController()
        controller.anchorBox.view = anchorView
        controller.startRecording(
            allowClear: true,
            policy: .standard,
            locale: makeLocale(.english),
            onComboChanged: { standaloneCombo = $0 },
            validate: nil,
            onError: nil
        )
        #expect(controller.isRecording)
        _ = controller.handleMonitoredEvent(clickOnX)
        #expect(controller.isRecording)
        if controller.isRecording {
            controller.stopRecording(clearError: true)
        } else {
            standaloneCombo = nil
        }
        #expect(!controller.isRecording)
        #expect(standaloneCombo == originalCapture)
    }

    @Test("StandaloneRecorderController deallocates without retain cycle and restores HotKeyCenter registrations")
    @MainActor
    func standaloneControllerDeallocatesCleanlyAndResumesHotKeys() {
        let suiteName = "ModaHotKeyTests.standaloneDeinit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockHotKeyBackend()
        let center = HotKeyCenter<SampleAction>(
            defaults: defaults,
            storageKey: "shortcuts",
            locale: makeLocale(.english),
            backend: backend
        )
        center.start()
        defer { center.unregisterAll() }
        #expect(backend.activeRegistrations.count == 3)

        weak var weakController: StandaloneRecorderController?
        do {
            let controller = StandaloneRecorderController()
            weakController = controller
            controller.startRecording(
                allowClear: true,
                policy: .standard,
                locale: makeLocale(.english),
                onComboChanged: { _ in },
                validate: nil,
                onError: nil
            )
            #expect(controller.isRecording)
            #expect(controller.isMonitoringLocalEvents)
            #expect(center.isSuspended)
            #expect(backend.activeRegistrations.isEmpty)
            #expect(ModaSettingsWindow.isCapturingShortcut)
            // Intentionally drop controller without calling stopRecording() (simulating abrupt window close).
        }

        #expect(weakController == nil)
        #expect(!center.isSuspended)
        #expect(backend.activeRegistrations.count == 3)
        #expect(!ModaSettingsWindow.isCapturingShortcut)
    }

    @Test("Multiple CarbonHotKeyBackends share one dispatcher without swallowing sibling or external keys")
    @MainActor
    func multiCenterCarbonDispatcherDoesNotSwallowKeys() throws {
        let installCount = OSAllocatedUnfairLock(initialState: 0)
        let removeCount = OSAllocatedUnfairLock(initialState: 0)
        let dispatcher = CarbonHotKeyDispatcher(
            installEventHandler: { _ in installCount.withLock { $0 += 1 }; return (noErr, nil) },
            removeEventHandler: { _ in removeCount.withLock { $0 += 1 } }
        )
        let backendA = CarbonHotKeyBackend(signature: 0x4D44_4B59, dispatcher: dispatcher, registerHotKey: { _, _, _ in (noErr, nil) }, unregisterHotKey: { _ in })
        let backendB = CarbonHotKeyBackend(signature: 0x4D44_4B59, dispatcher: dispatcher, registerHotKey: { _, _, _ in (noErr, nil) }, unregisterHotKey: { _ in })
        let suiteA = "ModaHotKeyTests.multiA.\(UUID().uuidString)", suiteB = "ModaHotKeyTests.multiB.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!, defaultsB = UserDefaults(suiteName: suiteB)!
        defer { defaultsA.removePersistentDomain(forName: suiteA); defaultsB.removePersistentDomain(forName: suiteB) }

        let comboA = SampleAction.capture.defaultCombo!, comboB = SampleAction.pause.defaultCombo!
        let centerA = HotKeyCenter<SampleAction>(defaults: defaultsA, defaultBindings: [.capture: comboA], backend: backendA)
        let centerB = HotKeyCenter<SampleAction>(defaults: defaultsB, defaultBindings: [.pause: comboB], backend: backendB)
        var firedA: [SampleAction] = [], firedB: [SampleAction] = []
        centerA.perform = { firedA.append($0) }; centerB.perform = { firedB.append($0) }
        centerA.start(); centerB.start()

        let carbonIDA = try #require(backendA.registeredCarbonID(for: comboA.id))
        let carbonIDB = try #require(backendB.registeredCarbonID(for: comboB.id))
        #expect(installCount.withLock { $0 } == 1 && dispatcher.registeredBackendCount == 2 && carbonIDA != carbonIDB)
        #expect(dispatcher.dispatch(signature: 0x4D44_4B59, id: carbonIDA) == noErr)
        #expect(dispatcher.dispatch(signature: 0x4D44_4B59, id: carbonIDB) == noErr)
        #expect(firedA == [.capture] && firedB == [.pause])
        #expect(dispatcher.dispatch(signature: 0x4D44_4B59, id: 999_999) == OSStatus(eventNotHandledErr))
        #expect(dispatcher.dispatch(signature: 0x4F54_4852, id: carbonIDA) == OSStatus(eventNotHandledErr))

        centerB.unregisterAll()
        #expect(removeCount.withLock { $0 } == 0 && dispatcher.hasInstalledHandler)
        #expect(dispatcher.dispatch(signature: 0x4D44_4B59, id: carbonIDA) == noErr && firedA == [.capture, .capture])
        centerA.unregisterAll()
        #expect(removeCount.withLock { $0 } == 1 && !dispatcher.hasInstalledHandler)
    }

    @Test("KeyCombo.translatedKeyName guards UInt16 range and returns valid key caps")
    @MainActor
    func translatedKeyNameGuardsAndResolves() {
        #expect(KeyCombo.translatedKeyName(for: -1) == nil)
        #expect(KeyCombo.translatedKeyName(for: 70_000) == nil)
        #expect(KeyCombo.translatedKeyName(for: kVK_Space) == "Space")
        #expect(KeyCombo.translatedKeyName(for: kVK_F5) == "F5")
        #expect(KeyCombo.translatedKeyName(for: kVK_Return) == "↩")
        let keyA = KeyCombo.translatedKeyName(for: kVK_ANSI_A)
        #expect(keyA?.count == 1 && keyA?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    }

    @Test("CarbonHotKeyBackend deinit cleans up hotkeys and handler, and HotKeyCenter keeps trailing closure")
    @MainActor
    func carbonBackendDeinitAndTrailingClosure() {
        let removeCount = OSAllocatedUnfairLock(initialState: 0)
        var unregisterCount = 0
        let dispatcher = CarbonHotKeyDispatcher(
            installEventHandler: { _ in (noErr, nil) },
            removeEventHandler: { _ in removeCount.withLock { $0 += 1 } }
        )
        weak var weakBackend: CarbonHotKeyBackend?
        do {
            let backend = CarbonHotKeyBackend(
                signature: 0x4D44_4B59,
                dispatcher: dispatcher,
                registerHotKey: { _, _, _ in (noErr, nil) },
                unregisterHotKey: { _ in unregisterCount += 1 }
            )
            weakBackend = backend
            #expect(backend.installHandler(onHotKey: { _ in }) == noErr)
            _ = backend.register(SampleAction.capture.defaultCombo!)
            #expect(dispatcher.registeredBackendCount == 1 && dispatcher.hasInstalledHandler)
        }
        #expect(weakBackend == nil && unregisterCount == 1 && removeCount.withLock { $0 } == 1)
        #expect(dispatcher.registeredBackendCount == 0 && !dispatcher.hasInstalledHandler)

        let suite = "ModaHotKeyTests.trailing.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var migrated = false
        _ = HotKeyCenter<SampleAction>(defaults: defaults, migrateLoaded: { _, _ in migrated = true })
        #expect(migrated)
    }

    @Test("HotKeyCenter re-registers on wake and re-translates key names on keyboard layout change")
    @MainActor
    func wakeAndKeyboardLayoutChangeReregisterAndRetranslate() {
        let suiteName = "ModaHotKeyTests.sysObservers.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let backend = MockHotKeyBackend(), wsNC = NotificationCenter(), inputNC = NotificationCenter()
        let combo = SampleAction.capture.defaultCombo!
        let layoutLabel = OSAllocatedUnfairLock(initialState: "A")
        let center = HotKeyCenter<SampleAction>(
            defaults: defaults, defaultBindings: [.capture: combo], backend: backend,
            workspaceNotificationCenter: wsNC, inputSourceNotificationCenter: inputNC,
            keyNameTranslator: { Int($0) == kVK_ANSI_A ? layoutLabel.withLock { $0 } : nil }
        )
        center.start(); defer { center.unregisterAll() }
        #expect(backend.registerCalls.count == 1 && backend.unregisterCalls.isEmpty)

        wsNC.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(backend.unregisterCalls.count == 1 && backend.registerCalls.count == 2)

        layoutLabel.withLock { $0 = "Q" }
        inputNC.post(name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        #expect(center.bindings[.capture]?.name == "Q" && backend.unregisterCalls.count == 2 && backend.registerCalls.count == 3)

        center.suspendRegistrations()
        let regWhileSuspended = backend.registerCalls.count
        wsNC.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(backend.registerCalls.count == regWhileSuspended)
        center.resumeRegistrations()
        #expect(backend.registerCalls.count == regWhileSuspended + 1)
    }

    @Test("Live recording modifier updates stay off HotKeyCenter.objectWillChange")
    @MainActor
    func recordingModifierUpdatesDoNotInvalidateHotKeyCenter() throws {
        let suiteName = "ModaHotKeyTests.recordingIsolation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockHotKeyBackend()
        let center = HotKeyCenter<SampleAction>(
            defaults: defaults,
            storageKey: "shortcuts",
            locale: makeLocale(.english),
            backend: backend
        )
        center.start()
        defer { center.unregisterAll() }

        var centerChangeCount = 0
        var recordingChangeCount = 0
        let centerSink = center.objectWillChange.sink { _ in
            centerChangeCount += 1
        }
        let recordingSink = center.recordingState.objectWillChange.sink { _ in
            recordingChangeCount += 1
        }
        defer {
            centerSink.cancel()
            recordingSink.cancel()
        }

        center.beginRecording(.capture)
        #expect(center.editing == .capture)
        let changesAfterBegin = centerChangeCount
        #expect(changesAfterBegin > 0)

        let flagsEvent = try #require(
            NSEvent.keyEvent(
                with: .flagsChanged,
                location: .zero,
                modifierFlags: [.command, .option],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: UInt16(kVK_Command)
            )
        )
        #expect(center.handleRecordedEvent(flagsEvent))
        #expect(center.recordingModifiers == [.command, .option])
        #expect(center.recordingState.modifiers == [.command, .option])
        #expect(centerChangeCount == changesAfterBegin)
        #expect(recordingChangeCount > 0)

        let recordingChangesAfterFlags = recordingChangeCount
        #expect(center.handleRecordedEvent(flagsEvent))
        #expect(centerChangeCount == changesAfterBegin)
        #expect(recordingChangeCount == recordingChangesAfterFlags)

        center.cancelRecording()
        #expect(center.recordingModifiers.isEmpty)
        #expect(center.editing == nil)
        #expect(centerChangeCount > changesAfterBegin)
    }
}

@Suite("ModaHotKeyMultilingual")
struct ModaHotKeyMultilingualTests {
    @Test("ModaHotKeyLocalization has complete ja/hu translations with matching specifiers")
    func hotKeyLocalizationCompleteness() {
        let regex = try! NSRegularExpression(pattern: #"%(?:[0-9]+\$)?(?:%%|ld|lld|lu|d|u|f|g|@|s)"#)
        func specs(_ s: String) -> [String] {
            regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
                Range($0.range, in: s).map { String(s[$0]) }
            }.sorted()
        }
        for lang in [ModaLanguage.japanese, .hungarian] {
            let table = ModaHotKeyLocalization.table.translations[lang] ?? [:]
            for (key, enValue) in ModaHotKeyLocalization.table.english {
                let value = table[key] ?? ""
                #expect(!value.isEmpty, "Missing \(lang.rawValue) for '\(key)'")
                #expect(specs(value) == specs(enValue), "Specifier mismatch \(lang.rawValue) for '\(key)'")
            }
        }
        let ja = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaHotKeyTests.ja.\(UUID().uuidString)")!,
            preferredLanguages: { ["ja-JP"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        let hu = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaHotKeyTests.hu.\(UUID().uuidString)")!,
            preferredLanguages: { ["hu-HU"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        #expect(ModaHotKeyLocalization.format("清除%@快捷键", in: ja, "キャプチャ") == "キャプチャ のショートカットをクリア")
        #expect(ModaHotKeyLocalization.format("清除%@快捷键", in: hu, "Képernyőkép") == "Képernyőkép billentyűparancs törlése")
    }
}
