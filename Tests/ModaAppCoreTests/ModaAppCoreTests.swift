import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import Testing
@testable import ModaAppCore

@Suite("ModaAppCore", .serialized)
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
        #expect(locale.localized("外观") == "Appearance")
        #expect(locale.localized("浅色") == "Light")
        #expect(locale.localized("深色") == "Dark")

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

    @Test("AppLaunch retries lock acquisition during relaunch handoff and releaseAllLocks frees held descriptors")
    func relaunchLockRetryAndReleaseAll() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ModaKitRelaunchLock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let lockURL = dir.appendingPathComponent("instance.lock")
        let holderFD = try #require(AppLaunch.interactive.acquireLock(at: lockURL) {})

        // Simulate an exiting predecessor releasing its lock shortly after the new process starts.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.08) {
            AppLaunch.releaseLock(holderFD)
        }

        var reopened = false
        let successorFD = AppLaunch.interactive.acquireLock(
            at: lockURL,
            retryTimeout: 1.0,
            retryInterval: 0.02
        ) {
            reopened = true
        }
        #expect(successorFD != nil)
        #expect(!reopened)
        if let successorFD {
            AppLaunch.releaseLock(successorFD)
        }

        // claimInstance(at:) + releaseAllLocks() hands off cleanly to the next instance.
        let claimed = AppLaunch.interactive.claimInstance(at: lockURL) {
            Issue.record("Initial claim should not reopen")
        }
        #expect(claimed)
        #expect(AppLaunch.heldLockCount >= 1)

        AppLaunch.releaseAllLocks()
        #expect(AppLaunch.heldLockCount == 0)

        let nextFD = AppLaunch.interactive.acquireLock(at: lockURL) {
            Issue.record("Lock should be free after releaseAllLocks()")
        }
        #expect(nextFD != nil)
        if let nextFD {
            AppLaunch.releaseLock(nextFD)
        }
    }

    @Test("AppLaunch pending relaunch marker honors TTL and single consumption")
    func pendingRelaunchMarkerLifecycle() {
        let suiteName = "ModaKitRelaunchMarker.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(!AppLaunch.hasPendingRelaunch(defaults: defaults, now: t0))

        AppLaunch.markPendingRelaunch(defaults: defaults, now: t0)
        #expect(AppLaunch.hasPendingRelaunch(defaults: defaults, now: t0.addingTimeInterval(5)))
        #expect(!AppLaunch.hasPendingRelaunch(defaults: defaults, now: t0.addingTimeInterval(60), ttl: 30))

        #expect(AppLaunch.consumePendingRelaunch(defaults: defaults, now: t0.addingTimeInterval(10), ttl: 30))
        // Second consumption returns false.
        #expect(!AppLaunch.consumePendingRelaunch(defaults: defaults, now: t0.addingTimeInterval(10), ttl: 30))
    }

    @Test("AppLaunch releases held locks on NSApplication.willTerminateNotification and not before")
    @MainActor
    func willTerminateNotificationReleasesHeldLocks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ModaKitWillTerminate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { AppLaunch.releaseAllLocks() }

        let lockURL = dir.appendingPathComponent("instance.lock")
        #expect(AppLaunch.interactive.claimInstance(at: lockURL) {})
        #expect(AppLaunch.heldLockCount >= 1)

        // Lock remains exclusively held while app is alive.
        #expect(AppLaunch.background.acquireLock(at: lockURL) {} == nil)

        // Posting willTerminateNotification releases all held locks cleanly.
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(AppLaunch.heldLockCount == 0)

        let reacquired = AppLaunch.interactive.acquireLock(at: lockURL) {
            Issue.record("Lock should be free after willTerminateNotification")
        }
        #expect(reacquired != nil)
        if let reacquired { AppLaunch.releaseLock(reacquired) }
    }

    @Test("AppLaunch.claimInstance does not block 3s on healthy peer reopen failure and suppresses onReopenFailure when retry succeeds")
    @MainActor
    func claimInstanceRetryAndDeferredReopenFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ModaKitClaimRetry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { AppLaunch.releaseAllLocks() }

        let suiteName = "ModaKitClaimRetry.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let lockURL = dir.appendingPathComponent("instance.lock")
        let holderFD = try #require(AppLaunch.interactive.acquireLock(at: lockURL) {})
        var holderOpen = true
        defer {
            if holderOpen { AppLaunch.releaseLock(holderFD) }
        }

        // 1. Healthy live peer whose AppleEvent fails with non-procNotFound error (-1712 timeout):
        //    must NOT stall for retryTimeout (3.0s) and must deliver onReopenFailure.
        let timeoutError = NSError(domain: NSOSStatusErrorDomain, code: Int(errAETimeout))
        var reportedErrors: [NSError] = []
        let start = Date()
        let claimedDuringHealthyPeer = AppLaunch.interactive.claimInstance(
            at: lockURL,
            bundleIdentifier: "com.modainnovation.test.healthy",
            defaults: defaults,
            runningCopiesProvider: { _ in [NSRunningApplication.current] },
            reopenCopy: { _, onFailure in onFailure?(timeoutError) },
            retryTimeout: 3.0,
            retryInterval: 0.05,
            onReopenFailure: { reportedErrors.append($0 as NSError) }
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(!claimedDuringHealthyPeer)
        #expect(elapsed < 0.5)
        #expect(reportedErrors.count == 1)
        #expect(reportedErrors.first?.code == Int(errAETimeout))

        // 2. Exiting peer whose AppleEvent fails with procNotFound (-600) and frees lock shortly after:
        //    must retry, claim the lock, and NOT falsely report onReopenFailure.
        let procNotFoundError = NSError(domain: NSOSStatusErrorDomain, code: Int(procNotFound))
        reportedErrors.removeAll()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) {
            AppLaunch.releaseLock(holderFD)
        }
        holderOpen = false
        let claimedAfterProcNotFound = AppLaunch.interactive.claimInstance(
            at: lockURL,
            bundleIdentifier: "com.modainnovation.test.exiting",
            defaults: defaults,
            runningCopiesProvider: { _ in [NSRunningApplication.current] },
            reopenCopy: { _, onFailure in onFailure?(procNotFoundError) },
            retryTimeout: 1.0,
            retryInterval: 0.02,
            onReopenFailure: { reportedErrors.append($0 as NSError) }
        )
        #expect(claimedAfterProcNotFound)
        #expect(reportedErrors.isEmpty)
        AppLaunch.releaseAllLocks()

        // 3. Injected defaults pending relaunch marker enables retry without touching UserDefaults.standard.
        let holder2 = try #require(AppLaunch.interactive.acquireLock(at: lockURL) {})
        AppLaunch.markPendingRelaunch(defaults: defaults)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) {
            AppLaunch.releaseLock(holder2)
        }
        let claimedWithMarker = AppLaunch.interactive.claimInstance(
            at: lockURL,
            bundleIdentifier: "com.modainnovation.test.marker",
            defaults: defaults,
            runningCopiesProvider: { _ in [NSRunningApplication.current] },
            reopenCopy: { _, _ in Issue.record("Should not forward reopen when pending relaunch retry succeeds") },
            retryTimeout: 1.0,
            retryInterval: 0.02,
            onReopenFailure: { _ in Issue.record("Should not report reopen failure on successful retry") }
        )
        #expect(claimedWithMarker)
        #expect(!AppLaunch.hasPendingRelaunch(defaults: defaults))
    }

    @Test("claimInstanceAsync waits out lock contention without blocking the main actor")
    @MainActor
    func claimInstanceAsyncDoesNotBlockMainActorDuringContention() async throws {
        let bundleID = "com.modainnovation.test.asyncclaim.\(UUID().uuidString)"
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let lockDirectory = caches.appendingPathComponent(bundleID, isDirectory: true)
        let lockURL = lockDirectory.appendingPathComponent("instance.lock")
        try FileManager.default.createDirectory(at: lockDirectory, withIntermediateDirectories: true)
        defer {
            AppLaunch.releaseAllLocks()
            try? FileManager.default.removeItem(at: lockDirectory)
        }

        let suite = "ModaLaunchAsyncClaim.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let holderFD = try #require(AppLaunch.interactive.acquireLock(at: lockURL) {})
        AppLaunch.markPendingRelaunch(defaults: defaults)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) {
            AppLaunch.releaseLock(holderFD)
        }

        var mainTicks = 0
        let ticker = Task { @MainActor in
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 20_000_000)
                mainTicks += 1
            }
        }
        let started = ContinuousClock.now
        let claimed = await AppLaunch.interactive.claimInstanceAsync(
            bundleIdentifier: bundleID,
            defaults: defaults,
            retryTimeout: 1.0,
            retryInterval: 0.02
        )
        let elapsed = started.duration(to: .now)
        await ticker.value

        #expect(claimed)
        #expect(mainTicks >= 3, "Main actor stalled while claimInstanceAsync waited on the lock")
        #expect(elapsed < .seconds(1))
        #expect(!AppLaunch.hasPendingRelaunch(defaults: defaults))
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

    @Test("ModaAppearancePreference persists mode and maps NSAppearance and ColorScheme")
    @MainActor
    func appearancePreferenceLifecycle() {
        let suiteName = "ModaKitAppearanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var appliedNames: [NSAppearance.Name?] = []
        let preference = ModaAppearancePreference(
            defaults: defaults,
            appliesToApplication: true,
            applyHandler: { appearance in
                appliedNames.append(appearance?.name)
            }
        )

        #expect(preference.mode == .system)
        #expect(preference.nsAppearance == nil)
        #expect(preference.colorScheme == nil)

        preference.mode = .dark
        #expect(defaults.string(forKey: ModaAppearancePreference.defaultsKey) == "dark")
        #expect(preference.nsAppearance?.name == .darkAqua)
        #expect(preference.colorScheme == .dark)
        #expect(appliedNames == [.darkAqua])

        // Setting the same mode again should be a no-op
        preference.mode = .dark
        #expect(appliedNames.count == 1)

        preference.mode = .light
        #expect(preference.nsAppearance?.name == .aqua)
        #expect(preference.colorScheme == .light)
        #expect(appliedNames == [.darkAqua, .aqua])

        let restored = ModaAppearancePreference(
            defaults: defaults,
            appliesToApplication: false
        )
        #expect(restored.mode == .light)
        #expect(restored.colorScheme == .light)

        preference.mode = .system
        #expect(preference.nsAppearance == nil)
        #expect(preference.colorScheme == nil)
        #expect(appliedNames == [.darkAqua, .aqua, nil])
    }

    @Test("Follow System refreshes an existing SwiftUI host after either manual appearance", arguments: [true, false])
    @MainActor
    func followSystemAppearance(appliesToApplication: Bool) {
        struct SchemeProbe: View {
            @Environment(\.colorScheme) private var scheme
            let record: (ColorScheme) -> Void

            var body: some View {
                Color.clear.onChange(of: scheme, initial: true) { _, value in record(value) }
            }
        }

        _ = NSApplication.shared
        let suiteName = "ModaKitAppearanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Model system → app → window without changing the process-wide appearance.
        let system = NSView()
        let app = NSView()
        system.addSubview(app)
        system.appearance = NSAppearance(named: .aqua)
        let preference = ModaAppearancePreference(defaults: defaults, appliesToApplication: appliesToApplication) {
            app.appearance = $0
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.appearanceSource = app
        var rendered: ColorScheme?
        let host = NSHostingView(rootView: SchemeProbe { rendered = $0 }.modaAppearance(preference))
        window.contentView = host
        defer { window.contentView = nil }

        func renderedScheme() -> ColorScheme? {
            host.layoutSubtreeIfNeeded()
            return rendered
        }

        #expect(renderedScheme() == .light)
        preference.mode = .dark
        #expect(renderedScheme() == .dark)
        #expect(app.appearance?.name == (appliesToApplication ? .darkAqua : nil))
        preference.mode = .system
        #expect(renderedScheme() == .light)
        #expect(window.appearance == nil)

        system.appearance = NSAppearance(named: .darkAqua)
        #expect(renderedScheme() == .dark)
        preference.mode = .light
        #expect(renderedScheme() == .light)
        #expect(app.appearance?.name == (appliesToApplication ? .aqua : nil))
        preference.mode = .system
        #expect(renderedScheme() == .dark)
        #expect(window.appearance == nil)

        system.appearance = NSAppearance(named: .aqua)
        #expect(renderedScheme() == .light)
    }

    @Test("WindowActivationCoordinator keeps regular policy until last managed window closes")
    @MainActor
    func windowActivationCoordinatorRefCounting() {
        var policyChanges: [NSApplication.ActivationPolicy] = []
        var activateCount = 0

        let coordinator = WindowActivationCoordinator(
            setActivationPolicy: { policyChanges.append($0) },
            activateApplication: { activateCount += 1 }
        )

        #expect(coordinator.activeWindowCount == 0)
        #expect(coordinator.currentPolicy == .accessory)

        coordinator.register(token: "settings", activate: true)
        #expect(coordinator.activeWindowCount == 1)
        #expect(coordinator.currentPolicy == .regular)
        #expect(policyChanges == [.regular])
        #expect(activateCount == 1)

        // Duplicate registration is idempotent
        coordinator.register(token: "settings", activate: false)
        #expect(coordinator.activeWindowCount == 1)
        #expect(policyChanges == [.regular])
        #expect(activateCount == 1)

        // Register second visible window (e.g., editor / feedback / onboarding)
        coordinator.register(token: "feedback", activate: true)
        #expect(coordinator.activeWindowCount == 2)
        #expect(policyChanges == [.regular])
        #expect(activateCount == 2)

        // Closing settings must NOT drop activation policy to accessory while feedback is still open
        coordinator.unregister(token: "settings")
        #expect(coordinator.activeWindowCount == 1)
        #expect(coordinator.currentPolicy == .regular)
        #expect(policyChanges == [.regular])

        // Closing last window returns to accessory
        coordinator.unregister(token: "feedback")
        #expect(coordinator.activeWindowCount == 0)
        #expect(coordinator.currentPolicy == .accessory)
        #expect(policyChanges == [.regular, .accessory])

        // Extra unregister is a no-op
        coordinator.unregister(token: "feedback")
        #expect(policyChanges == [.regular, .accessory])
    }

    @Test("WindowActivationCoordinator unregisters real NSWindow synchronously on willClose without reopen race")
    @MainActor
    func windowActivationCoordinatorSyncCloseAndReopen() async {
        var policyChanges: [NSApplication.ActivationPolicy] = []
        let coordinator = WindowActivationCoordinator(
            setActivationPolicy: { policyChanges.append($0) },
            activateApplication: {}
        )

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false

        coordinator.register(window, activate: false)
        #expect(coordinator.activeWindowCount == 1)
        #expect(coordinator.currentPolicy == .regular)

        // Closing posts NSWindow.willCloseNotification synchronously on main thread.
        window.close()
        #expect(coordinator.activeWindowCount == 0)
        #expect(coordinator.currentPolicy == .accessory)
        #expect(policyChanges == [.regular, .accessory])

        // Immediate reopen right after close must stay .regular with no delayed Task demoting it.
        coordinator.register(window, activate: false)
        await Task.yield()
        #expect(coordinator.activeWindowCount == 1)
        #expect(coordinator.currentPolicy == .regular)
        #expect(policyChanges == [.regular, .accessory, .regular])

        coordinator.unregister(window)
        #expect(coordinator.activeWindowCount == 0)
        #expect(coordinator.currentPolicy == .accessory)
    }

    @Test("ModaLocale decouples module translations and supports dynamic module registration")
    func localeDecouplesModuleTranslations() {
        let suiteName = "ModaKitLocaleDecouple.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Feature-module strings must not pollute ModaAppCore's built-in core table.
        #expect(ModaLocale.builtInEnglish["提交 GitHub Issue"] == nil)
        #expect(ModaLocale.builtInEnglish["正在下载更新…"] == nil)
        #expect(ModaLocale.builtInEnglish["检查更新"] == nil)

        // Core strings (including legacy alias "界面") remain in ModaAppCore.
        #expect(ModaLocale.builtInEnglish["通用"] == "General")
        #expect(ModaLocale.builtInEnglish["外观"] == "Appearance")
        #expect(ModaLocale.builtInEnglish["界面"] == "Appearance")
        #expect(ModaLocale.builtInEnglish["取消"] == "Cancel")
        #expect(ModaLocale.builtInEnglish["关闭"] == "Close")

        let domainA = "000_ModaTestModuleA.\(UUID().uuidString)"
        let domainB = "zzz_ModaTestModuleB.\(UUID().uuidString)"
        defer {
            ModaLocale.clearRegisteredTranslations(for: domainA)
            ModaLocale.clearRegisteredTranslations(for: domainB)
        }

        let moduleA = ModaModuleLocalization(
            domain: domainA,
            english: [
                "自定义模块文案": "Custom Module Copy",
                "进度 %ld%%": "Progress %ld%%",
                "共享键": "From Domain A",
            ]
        )
        let moduleB = ModaModuleLocalization(
            domain: domainB,
            english: [
                "共享键": "From Domain B",
            ]
        )
        ModaLocale.registerModuleLocalizations([moduleB, moduleA])

        let zh = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] })
        #expect(moduleA.localized("自定义模块文案", in: zh) == "自定义模块文案")
        #expect(moduleA.format("进度 %ld%%", in: zh, 42) == "进度 42%")

        zh.preference = .english
        #expect(moduleA.localized("自定义模块文案", in: zh) == "Custom Module Copy")
        #expect(zh.localized("自定义模块文案") == "Custom Module Copy")
        #expect(moduleA.format("进度 %ld%%", in: zh, 42) == "Progress 42%")
        // Sorted domain order makes cross-module lookup deterministic.
        #expect(zh.localized("共享键") == "From Domain A")
    }

    @Test("ModaLocale merged lookup preserves precedence, overwrite, and cache invalidation")
    func localeMergedLookupCachingAndPrecedence() {
        let suiteName = "ModaKitLocaleCache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let domainEarly = "aaa_ModaLocaleCache.\(UUID().uuidString)"
        let domainLate = "zzz_ModaLocaleCache.\(UUID().uuidString)"
        defer {
            ModaLocale.clearRegisteredTranslations(for: domainEarly)
            ModaLocale.clearRegisteredTranslations(for: domainLate)
        }

        ModaLocale.registerTranslations(
            [
                "缓存共享键": "From Early Domain",
                "仅早期域": "Early Only",
                "通用": "Should Not Override Built-in",
            ],
            for: domainEarly
        )
        ModaLocale.registerTranslations(
            [
                "缓存共享键": "From Late Domain",
                "仅晚期域": "Late Only",
            ],
            for: domainLate
        )

        let locale = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] }, observeSystemLocaleChanges: false)
        locale.preference = .english

        #expect(locale.localized("缓存共享键") == "From Early Domain")
        #expect(locale.localized("仅早期域") == "Early Only")
        #expect(locale.localized("仅晚期域") == "Late Only")
        #expect(locale.localized("通用") == "General")
        #expect(locale.localized("缓存共享键", table: ["缓存共享键": "From Explicit Table"]) == "From Explicit Table")
        #expect(locale.localized("缺失键") == "缺失键")

        locale.preference = .chinese
        #expect(locale.localized("缓存共享键") == "缓存共享键")
        locale.preference = .english

        ModaLocale.registerTranslations(
            ["缓存共享键": "Ignored Without Overwrite"],
            for: domainEarly,
            overwrite: false
        )
        #expect(locale.localized("缓存共享键") == "From Early Domain")

        ModaLocale.registerTranslations(
            [
                "缓存共享键": "Early Domain Overwritten",
                "仅早期域": "Early Only Updated",
            ],
            for: domainEarly,
            overwrite: true
        )
        #expect(locale.localized("缓存共享键") == "Early Domain Overwritten")
        #expect(locale.localized("仅早期域") == "Early Only Updated")
        #expect(locale.localized("仅晚期域") == "Late Only")

        ModaLocale.clearRegisteredTranslations(for: domainEarly)
        #expect(locale.localized("缓存共享键") == "From Late Domain")
        #expect(locale.localized("仅早期域") == "仅早期域")
        #expect(locale.localized("仅晚期域") == "Late Only")

        #expect(locale.localized("缓存共享键") == "From Late Domain")
        #expect(tr("通用") == ModaLocale.shared.localized("通用"))
    }

    @Test("ModaClientUserAgent builds low-entropy client UAs without importing ModaUpdate or Sparkle")
    func clientUserAgentReuseFromAppCore() throws {
        let suiteName = "ModaAppCoreTests.ua.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let locale = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans-CN", "en-US"] })
        let os = OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 1)

        #expect(ModaClientUserAgent.resolvedLanguageCode(locale: locale) == "zh-CN")
        let suffix = ModaClientUserAgent.environmentSuffix(
            osVersion: os,
            architecture: "arm64",
            locale: locale
        )
        #expect(suffix == "(macOS/26.2; arm64; zh-CN)")

        let hubUA = ModaClientUserAgent.makeClientUserAgent(
            name: "Moda Hub",
            version: "1.2.0+456",
            osVersion: os,
            architecture: "arm64",
            locale: locale
        )
        #expect(hubUA == "ModaHub/1.2.0 (macOS/26.2; arm64; zh-CN)")
        #expect(!hubUA.contains("26.2.1"))
        #expect(!hubUA.contains("456"))
        #expect(!hubUA.contains("Sparkle/"))

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModaAppCoreUA-\(UUID().uuidString)", isDirectory: true)
        let appURL = root.appendingPathComponent("HubApp.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.modainnovation.modahub.test",
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": "ModaHub",
            "CFBundleShortVersionString": "1.2.0",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
        let bundle = try #require(Bundle(url: appURL))

        #expect(
            ModaClientUserAgent.makeClientUserAgent(
                bundle: bundle,
                nameOverride: "...",
                osVersion: os,
                architecture: "arm64",
                locale: locale
            ) == "ModaHub/1.2.0 (macOS/26.2; arm64; zh-CN)"
        )

        locale.preference = .english
        #expect(ModaClientUserAgent.resolvedLanguageCode(locale: locale) == "en")
        #expect(
            ModaClientUserAgent.makeClientUserAgent(
                bundle: bundle,
                nameOverride: "",
                osVersion: os,
                architecture: "arm64",
                locale: locale
            ) == "ModaHub/1.2.0 (macOS/26.2; arm64; en)"
        )
    }

    @Test("ModaUpdateOperationLock computes sharedURL safely, rejects symlinks and non-contention errors, and preserves contention semantics")
    func updateOperationLockHardening() throws {
        let fm = FileManager.default
        let shared = ModaUpdateOperationLock.sharedURL(forTargetBundleID: "com.modainnovation.modabar", fileManager: fm)
        let defaultURL = ModaUpdateOperationLock.defaultFileURL(fileManager: fm, bundleIdentifier: "com.modainnovation.modabar")
        #expect(shared == defaultURL)
        #expect(shared.lastPathComponent == ModaUpdateOperationLock.defaultFileName)
        #expect(shared.deletingLastPathComponent().lastPathComponent == "com.modainnovation.modabar")

        let traversal = ModaUpdateOperationLock.sharedURL(forTargetBundleID: "../evil/path", fileManager: fm)
        #expect(!traversal.path.contains(".."))
        #expect(traversal.deletingLastPathComponent().lastPathComponent != "path")

        let empty = ModaUpdateOperationLock.sharedURL(forTargetBundleID: "   ", fileManager: fm)
        #expect(empty.deletingLastPathComponent().lastPathComponent == "com.modainnovation.unknown")

        let root = fm.temporaryDirectory.appendingPathComponent("ModaUpdateLockHardening-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // O_NOFOLLOW rejects symlink without touching target file.
        let target = root.appendingPathComponent("target.txt")
        let link = root.appendingPathComponent("symlink.lock")
        try Data("keep-me".utf8).write(to: target)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let symlinkLock = ModaUpdateOperationLock(fileURL: link)
        do {
            _ = try symlinkLock.acquire(owner: "hub:symlink")
            Issue.record("Symlink lock should have failed")
        } catch ModaUpdateOperationLockError.cannotCreateLock {
        }
        #expect(try String(contentsOf: target, encoding: .utf8) == "keep-me")

        // EISDIR classifies as .cannotCreateLock, not .alreadyOwned.
        let dirURL = root.appendingPathComponent("dir.lock", isDirectory: true)
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let dirLock = ModaUpdateOperationLock(fileURL: dirURL)
        do {
            _ = try dirLock.acquire(owner: "hub:dir")
            Issue.record("Directory lock should have failed")
        } catch ModaUpdateOperationLockError.cannotCreateLock {
        }

        // EACCES classifies as .cannotCreateLock, not .alreadyOwned.
        let readonlyURL = root.appendingPathComponent("readonly.lock")
        try Data("ro".utf8).write(to: readonlyURL)
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: readonlyURL.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: readonlyURL.path) }
        if geteuid() != 0 {
            let readonlyLock = ModaUpdateOperationLock(fileURL: readonlyURL)
            do {
                _ = try readonlyLock.acquire(owner: "hub:readonly")
                Issue.record("Read-only lock should have failed")
            } catch ModaUpdateOperationLockError.cannotCreateLock {
            }
        }

        // Real contention still throws .alreadyOwned.
        let validURL = root.appendingPathComponent("valid.lock")
        let first = ModaUpdateOperationLock(fileURL: validURL)
        let second = ModaUpdateOperationLock(fileURL: validURL)
        let lease = try first.acquire(owner: "hub:one")
        do {
            _ = try second.acquire(owner: "sparkle:two")
            Issue.record("Contended lock should have thrown alreadyOwned")
        } catch ModaUpdateOperationLockError.alreadyOwned {
        }
        try first.release(lease)
    }
}
