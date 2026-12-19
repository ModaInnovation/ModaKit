import Foundation
import ServiceManagement
import Testing
@testable import ModaAppCore

@Suite("ModaAppCore")
struct ModaAppCoreTests {
    @Test("Resolves system language from preferred languages")
    func resolvesSystemLanguage() {
        #expect(ModaLanguage.system.resolved(preferences: ["zh-Hans-CN", "en-US"]) == .chinese)
        #expect(ModaLanguage.system.resolved(preferences: ["en-US", "zh-Hans"]) == .english)
        #expect(ModaLanguage.system.resolved(preferences: ["ja-JP", "fr-FR"]) == .english)
        #expect(ModaLanguage.chinese.resolved(preferences: ["en-US"]) == .chinese)
        #expect(ModaLanguage.english.resolved(preferences: ["zh-Hans"]) == .english)
    }

    @Test("Persists language preference and translates built-in strings")
    func persistsPreferenceAndTranslates() {
        let suiteName = "ModaKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let locale = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] })
        #expect(locale.preference == .system)
        #expect(locale.language == .chinese)
        #expect(locale.string("通用", "General") == "通用")
        #expect(locale.localized("通用") == "通用")

        locale.preference = .english
        #expect(defaults.string(forKey: ModaLocale.defaultsKey) == "en")
        #expect(locale.language == .english)
        #expect(locale.string("通用", "General") == "General")
        #expect(locale.localized("通用") == "General")
        #expect(locale.localized("重试") == "Retry")

        let restored = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] })
        #expect(restored.preference == .english)
        #expect(restored.language == .english)
    }

    @Test("AppLaunch single-instance lock blocks duplicates and invokes reopen only when interactive")
    func singleInstanceLockBehavior() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ModaKitLock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let lockURL = dir.appendingPathComponent("instance.lock")
        let firstFD = AppLaunch.interactive.acquireLock(at: lockURL) {
            Issue.record("First instance should not trigger reopen")
        }
        #expect(firstFD != nil)
        defer {
            if let firstFD { AppLaunch.releaseLock(firstFD) }
        }

        var interactiveReopened = false
        let duplicateInteractive = AppLaunch.interactive.acquireLock(at: lockURL) {
            interactiveReopened = true
        }
        #expect(duplicateInteractive == nil)
        #expect(interactiveReopened)

        var backgroundReopened = false
        let duplicateBackground = AppLaunch.background.acquireLock(at: lockURL) {
            backgroundReopened = true
        }
        #expect(duplicateBackground == nil)
        #expect(!backgroundReopened)
    }

    @Test("LoginItemController updates status and records registration errors")
    @MainActor
    func loginItemControllerLifecycle() {
        var currentStatus: SMAppService.Status = .notRegistered
        var shouldFail = false
        var openedSettings = false

        let service = LoginItemController.Service(
            status: { currentStatus },
            register: {
                if shouldFail { throw NSError(domain: "ModaKitTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "denied"]) }
                currentStatus = .enabled
            },
            unregister: {
                currentStatus = .notRegistered
            },
            openSettings: {
                openedSettings = true
            }
        )

        let controller = LoginItemController(service: service, isAvailable: true)
        #expect(!controller.isEnabled)

        controller.setEnabled(true)
        #expect(controller.isEnabled)
        #expect(controller.lastError == nil)

        controller.setEnabled(false)
        #expect(!controller.isEnabled)

        shouldFail = true
        controller.setEnabled(true)
        #expect(controller.lastError == "denied")

        controller.openSystemSettings()
        #expect(openedSettings)
    }
}
