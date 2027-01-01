import AppKit
import Foundation
import ModaAppCore
import SwiftUI
import Testing
import UserNotifications
@testable import ModaPermissions

private final class PermissionStatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ModaPermissionKind: ModaPermissionStatus]

    init(_ values: [ModaPermissionKind: ModaPermissionStatus]) {
        self.values = values
    }

    subscript(_ kind: ModaPermissionKind) -> ModaPermissionStatus {
        get {
            lock.lock()
            defer { lock.unlock() }
            return values[kind] ?? .denied
        }
        set {
            lock.lock()
            values[kind] = newValue
            lock.unlock()
        }
    }
}

private final class ThreadRecordingChecker: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var mainThreadCalls = 0
    private(set) var backgroundThreadCalls = 0
    var status: ModaPermissionStatus = .denied

    func check(_ kind: ModaPermissionKind) -> ModaPermissionStatus {
        lock.lock()
        if Thread.isMainThread {
            mainThreadCalls += 1
        } else {
            backgroundThreadCalls += 1
        }
        let current = status
        lock.unlock()
        return current
    }

    func setStatus(_ status: ModaPermissionStatus) {
        lock.lock()
        self.status = status
        lock.unlock()
    }

    func snapshot() -> (main: Int, background: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (mainThreadCalls, backgroundThreadCalls)
    }
}

private func makeLocale(_ language: ModaLanguage) -> ModaLocale {
    let suiteName = "ModaPermissionsTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    return ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
}

@MainActor
private func waitUntil(
    timeout: TimeInterval = 2.0,
    pollIntervalNanoseconds: UInt64 = 10_000_000,
    condition: @MainActor () -> Bool
) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() >= deadline {
            return false
        }
        try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
    }
    return true
}

@Suite("ModaPermissions", .serialized)
struct ModaPermissionsTests {
    @Test("Resolves AccessPane across macOS 15, 26, 27.0, and 27.3+ with localized titles and URLs")
    func accessPaneVersionResolutionAndLocalization() {
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)

        #expect(AccessPane.resolve(major: 15, minor: 4) == .accessibility)
        #expect(AccessPane.resolve(major: 26, minor: 2) == .accessibility)
        #expect(AccessPane.resolve(major: 27, minor: 0) == .deviceControl)
        #expect(AccessPane.resolve(major: 27, minor: 2) == .deviceControl)
        #expect(AccessPane.resolve(major: 27, minor: 3) == .protection)
        #expect(AccessPane.resolve(major: 28, minor: 0) == .protection)

        let version273 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        #expect(AccessPane.resolve(for: version273) == .protection)

        #expect(AccessPane.accessibility.title(in: zh) == "辅助功能")
        #expect(AccessPane.accessibility.title(in: en) == "Accessibility")
        #expect(AccessPane.deviceControl.title(in: zh) == "设备控制和数据访问")
        #expect(AccessPane.deviceControl.title(in: en) == "Device Control & Data Access")
        #expect(AccessPane.protection.title(in: zh) == "系统与 App 保护覆盖")
        #expect(AccessPane.protection.title(in: en) == "System & App Protection Override")

        #expect(AccessPane.protection.shortPath(in: zh) == "隐私与安全 → 系统与 App 保护覆盖")
        #expect(AccessPane.protection.fullPath(in: en) == "System Settings → Privacy & Security → System & App Protection Override")

        for pane in AccessPane.allCases {
            #expect(pane.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }

        // Steps include removal step only for `.limited` on macOS 27.3+ `.protection`.
        #expect(AccessPane.accessibility.steps(for: .basic, appName: "modaBar", locale: zh).count == 2)
        #expect(AccessPane.protection.steps(for: .basic, appName: "modaBar", locale: en).count == 3)
        let limitedSteps = AccessPane.protection.steps(for: .limited, appName: "modaBar", locale: en)
        #expect(limitedSteps.count == 4)
        #expect(limitedSteps[0].contains("modaBar"))
    }

    @Test("Maps 3-state AccessibilityAccess and handles per-app checks and dlsym fallback safely")
    func accessibilityAccessResolutionAndFallback() {
        #expect(AccessibilityAccess.resolve(trusted: false, allApps: nil) == .basic)
        #expect(AccessibilityAccess.resolve(trusted: true, allApps: nil) == .full)
        #expect(AccessibilityAccess.resolve(trusted: false, allApps: false) == .basic)
        #expect(AccessibilityAccess.resolve(trusted: true, allApps: false) == .limited)
        #expect(AccessibilityAccess.resolve(trusted: true, allApps: true) == .full)
        #expect(AccessibilityAccess.resolve(trusted: false, allApps: true) == .full)

        // When runtime dlsym returns nil on 27.3+, fallback preserves trusted state rather than falsely degrading.
        let fallbackFull = AccessibilityAccess.resolveCurrent(
            isTrusted: { true },
            supportsPerAppTrust: true,
            checkAllApplications: { nil }
        )
        #expect(fallbackFull == .full)

        let perAppLimited = AccessibilityAccess.resolveCurrent(
            isTrusted: { true },
            supportsPerAppTrust: true,
            checkAllApplications: { false }
        )
        #expect(perAppLimited == .limited)

        // Per-bundle permission checks.
        #expect(!AccessibilityAccess.permits("com.apple.Safari", given: .basic, targetChecker: { _ in true }))
        #expect(AccessibilityAccess.permits("com.apple.Safari", given: .full, targetChecker: { _ in false }))
        #expect(AccessibilityAccess.permits("com.apple.Safari", given: .limited, targetChecker: { $0 == "com.apple.Safari" }))
        #expect(!AccessibilityAccess.permits("com.apple.Finder", given: .limited, targetChecker: { $0 == "com.apple.Safari" }))
        #expect(!AccessibilityAccess.permits(nil, given: .limited, targetChecker: { _ in true }))
        #expect(!AccessibilityAccess.permits("", given: .limited, targetChecker: { _ in true }))
        #expect(!AccessibilityAccess.permits("com.apple.Safari", given: .limited, targetChecker: { _ in nil }))

        // Runtime symbol loader safely returns nil for missing symbol.
        #expect(AccessibilityAccess.loadRuntimeCFStringSymbol("kModaNonExistentAXSymbolForTest") == nil)
    }

    @Test("ScreenCaptureAccess opens Privacy_ScreenCapture only when denied")
    @MainActor
    func screenCaptureAccessBehavior() {
        #expect(
            ScreenCaptureAccess.settingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )

        var opened: [URL] = []
        let alreadyGranted = ScreenCaptureAccess.requestOrOpenSettings(
            preflight: { true },
            request: { false },
            opener: { opened.append($0); return true }
        )
        #expect(alreadyGranted)
        #expect(opened.isEmpty)

        let denied = ScreenCaptureAccess.requestOrOpenSettings(
            preflight: { false },
            request: { false },
            opener: { opened.append($0); return true }
        )
        #expect(!denied)
        #expect(opened == [ScreenCaptureAccess.settingsURL])

        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)
        #expect(ScreenCaptureAccess.guidance(appName: "modaShot", locale: zh).contains("录屏与系统录音"))
        #expect(ScreenCaptureAccess.guidance(appName: "modaShot", locale: en).contains("Screen & System Audio Recording"))
    }

    @Test("PostEventAccess tries accessibility and privacy root fallback URLs")
    @MainActor
    func postEventAccessFallbackChain() {
        let urls = PostEventAccess.settingsURLs(for: .protection)
        #expect(urls == [
            PostEventAccess.accessibilitySettingsURL,
            PostEventAccess.privacyRootSettingsURL,
        ])

        // Falls back to the Privacy root when first URL fails.
        var attempted: [URL] = []
        let openedSecond = PostEventAccess.openSettings(pane: .protection) { url in
            attempted.append(url)
            return url == PostEventAccess.privacyRootSettingsURL
        }
        #expect(openedSecond)
        #expect(attempted == [
            PostEventAccess.accessibilitySettingsURL,
            PostEventAccess.privacyRootSettingsURL,
        ])

        // Returns false safely if all URLs fail.
        var allAttempted: [URL] = []
        let allFailed = PostEventAccess.openSettings(pane: .accessibility) { url in
            allAttempted.append(url)
            return false
        }
        #expect(!allFailed)
        #expect(allAttempted.count == 2)

        // requestOrOpenSettings opens fallback when request still denied.
        var openedAfterRequest: [URL] = []
        let granted = PostEventAccess.requestOrOpenSettings(
            pane: .protection,
            preflight: { false },
            request: { false },
            opener: { openedAfterRequest.append($0); return true }
        )
        #expect(!granted)
        #expect(openedAfterRequest == [PostEventAccess.accessibilitySettingsURL])

        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)
        #expect(PostEventAccess.guidance(appName: "modaPaste", pane: .protection, locale: zh).contains("系统与 App 保护覆盖"))
        #expect(PostEventAccess.guidance(appName: "modaPaste", pane: .protection, locale: en).contains("Override System Protections"))
    }

    @Test("ModaPermissionStatus maps Bool and AccessibilityAccess to localized labels")
    func permissionStatusMapping() {
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)

        #expect(ModaPermissionStatus(granted: true) == .granted)
        #expect(ModaPermissionStatus(granted: false) == .notGranted)
        #expect(ModaPermissionStatus(accessibility: .full) == .granted)
        #expect(ModaPermissionStatus(accessibility: .limited) == .limited)
        #expect(ModaPermissionStatus(accessibility: .basic) == .notGranted)

        #expect(ModaPermissionStatus.granted.defaultLabel(in: zh) == "已允许")
        #expect(ModaPermissionStatus.granted.defaultLabel(in: en) == "Allowed")
        #expect(ModaPermissionStatus.limited.defaultLabel(in: zh) == "仅部分 App")
        #expect(ModaPermissionStatus.limited.defaultLabel(in: en) == "Selected apps")
        #expect(ModaPermissionStatus.notGranted.defaultLabel(in: zh) == "需要授权")
        #expect(ModaPermissionStatus.notGranted.defaultLabel(in: en) == "Access needed")
        #expect(ModaPermissionStatus.waitingForGrant.defaultLabel(in: zh) == "等待授权…")
        #expect(ModaPermissionStatus.waitingForGrant.defaultLabel(in: en) == "Waiting for access…")
        #expect(ModaPermissionStatus.needsRelaunch.defaultLabel(in: zh) == "需重新打开应用")
        #expect(ModaPermissionStatus.needsRelaunch.defaultLabel(in: en) == "Relaunch required")
    }

    @Test("AccessibilityAccess separates openSettings from requestAccess to prevent dual-popup collision")
    @MainActor
    func accessibilityNoDualPopup() {
        var promptCalls = 0
        var openedURLs: [URL] = []

        // Default openSettings() must NOT invoke the AX prompt dialog.
        let opened = AccessibilityAccess.openSettings(
            currentAccess: { .basic },
            prompter: { _, _ in promptCalls += 1; return false },
            opener: { openedURLs.append($0); return true }
        )
        #expect(opened)
        #expect(promptCalls == 0)
        #expect(openedURLs == [AccessPane.current.settingsURL])

        // Explicit prompt: true invokes prompter when access != .full.
        _ = AccessibilityAccess.openSettings(
            prompt: true,
            currentAccess: { .basic },
            prompter: { _, _ in promptCalls += 1; return false },
            opener: { openedURLs.append($0); return true }
        )
        #expect(promptCalls == 1)

        // requestAccess() prompts without opening System Settings simultaneously.
        openedURLs.removeAll()
        let prompted = AccessibilityAccess.requestAccess(
            promptScope: .allApplications,
            currentAccess: { .basic },
            prompter: { _, _ in promptCalls += 1; return true }
        )
        #expect(prompted)
        #expect(promptCalls == 2)
        #expect(openedURLs.isEmpty)
    }

    @Test("PermissionMonitor polls in waitingForGrant, stops on grant, fires callback, activates app, and handles timeout/relaunch")
    @MainActor
    func permissionMonitorReactiveLifecycle() async throws {
        let liveStatuses = PermissionStatusBox([
            .accessibility: .denied,
            .screenCapture: .denied,
        ])
        var grantedEvents: [ModaPermissionKind] = []
        var relaunchEvents: [ModaPermissionKind] = []
        var activateCount = 0
        var relaunchCount = 0
        var requestedKinds: [ModaPermissionKind] = []
        let nc = NotificationCenter()

        let monitor = PermissionMonitor(
            kinds: [.accessibility, .screenCapture],
            activateAppOnGrant: true,
            screenCaptureRequiresRelaunch: true,
            checker: { liveStatuses[$0] },
            requester: { kind in
                requestedKinds.append(kind)
                return false
            },
            settingsOpener: { _ in true },
            appActivator: { activateCount += 1 },
            relaunchHandler: { relaunchCount += 1; return true },
            notificationCenter: nc
        )
        monitor.onGranted = { grantedEvents.append($0) }
        monitor.onNeedsRelaunch = { relaunchEvents.append($0) }

        #expect(monitor.status(for: .accessibility) == .denied)
        #expect(!monitor.isPolling)
        #expect(activateCount == 0)

        // Requesting denied permission enters .waitingForGrant and starts polling.
        let statusAfterRequest = monitor.request(.accessibility, interval: 0.03, timeout: 5)
        #expect(requestedKinds == [.accessibility])
        #expect(statusAfterRequest == .waitingForGrant)
        #expect(monitor.status(for: .accessibility) == .waitingForGrant)
        #expect(monitor.isPolling)

        // Granting permission is picked up automatically by polling -> stops polling, fires callback & activates app.
        liveStatuses[.accessibility] = .granted
        let grantedObserved = try await waitUntil(timeout: 2.0) {
            monitor.status(for: .accessibility) == .granted && !monitor.isPolling
        }
        #expect(grantedObserved)

        #expect(monitor.status(for: .accessibility) == .granted)
        #expect(!monitor.isPolling)
        #expect(grantedEvents == [.accessibility])
        #expect(activateCount == 1)

        // didBecomeActiveNotification refreshes immediately while polling screenCapture -> transitions to .needsRelaunch.
        monitor.startPolling(for: .screenCapture, interval: 5.0, timeout: 30)
        #expect(monitor.status(for: .screenCapture) == .waitingForGrant)
        #expect(monitor.isPolling)

        liveStatuses[.screenCapture] = .granted
        nc.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        let relaunchObserved = try await waitUntil(timeout: 2.0) {
            monitor.status(for: .screenCapture) == .needsRelaunch && !monitor.isPolling
        }
        #expect(relaunchObserved)
        #expect(monitor.status(for: .screenCapture) == .needsRelaunch)
        #expect(!monitor.isPolling)
        #expect(relaunchEvents == [.screenCapture])
        #expect(activateCount == 2)

        // relaunchApplication invokes injectable handler.
        #expect(monitor.relaunchApplication())
        #expect(relaunchCount == 1)

        // Polling timeout cleanly reverts .waitingForGrant to .denied and stops polling.
        liveStatuses[.postEvent] = .denied
        monitor.startPolling(for: .postEvent, interval: 0.02, timeout: 0.06)
        #expect(monitor.status(for: .postEvent) == .waitingForGrant)
        #expect(monitor.isPolling)

        let timeoutObserved = try await waitUntil(timeout: 2.0) {
            !monitor.isPolling && monitor.status(for: .postEvent) == .denied
        }
        #expect(timeoutObserved)
        #expect(!monitor.isPolling)
        #expect(monitor.status(for: .postEvent) == .denied)
    }

    @Test("ModaPermissionsLocalization covers all keys and views instantiate cleanly")
    @MainActor
    func permissionsLocalizationAndViews() {
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)

        for (key, expected) in ModaPermissionsLocalization.table.english {
            #expect(ModaPermissionsLocalization.localized(key, in: zh) == key)
            #expect(ModaPermissionsLocalization.localized(key, in: en) == expected)
            #expect(en.localized(key) == expected)
        }

        let monitor = PermissionMonitor(
            kinds: [.accessibility, .screenCapture],
            checker: { $0 == .accessibility ? .waitingForGrant : .needsRelaunch }
        )
        let monitoredRow = ModaPermissionRow(kind: .accessibility, monitor: monitor, locale: en)
        let relaunchRow = ModaPermissionRow(kind: .screenCapture, monitor: monitor, locale: zh)
        let legacyRow = ModaPermissionRow("Legacy", status: .notGranted, locale: en, onAction: {}, onRefresh: {})
        let guideCard = ModaAccessGuideCard(
            appName: "modaBar",
            access: .basic,
            isWaiting: true,
            onPrimaryAction: {},
            locale: en
        )
        _ = monitoredRow.body
        _ = relaunchRow.body
        _ = legacyRow.body
        _ = guideCard.body
    }

    @Test("PermissionMonitor.defaultRelaunchApplication defers marker and relaunch script until willTerminateNotification")
    @MainActor
    func defaultRelaunchDefersUntilWillTerminate() {
        let suiteName = "ModaPermRelaunch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { PermissionMonitor.clearPendingRelaunchObserver() }

        let center = NotificationCenter()
        let appURL = URL(fileURLWithPath: "/Applications/Sample.app")
        var terminatedRequested = 0
        var spawnedCount = 0

        let started = PermissionMonitor.defaultRelaunchApplication(
            bundleURL: appURL,
            currentPID: 12345,
            notificationCenter: center,
            defaults: defaults,
            spawnRelaunchScript: { _, _ in
                spawnedCount += 1
                return true
            },
            requestTerminate: {
                terminatedRequested += 1
            }
        )
        #expect(started)
        #expect(terminatedRequested == 1)

        // Before willTerminateNotification (e.g. if user cancels termination): no marker and no script spawned.
        #expect(spawnedCount == 0)
        #expect(!AppLaunch.hasPendingRelaunch(defaults: defaults))

        // Once willTerminateNotification fires: marker is recorded and relaunch script runs exactly once.
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(spawnedCount == 1)
        #expect(AppLaunch.hasPendingRelaunch(defaults: defaults))

        // Subsequent notifications must not spawn duplicates.
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(spawnedCount == 1)
    }

    @Test("Cancelled termination disarms pending relaunch, while .terminateLater survives until bounded delay")
    @MainActor
    func cancelledTerminationDoesNotGhostRelaunch() async throws {
        let suiteName = "ModaPermCancelRelaunch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName); PermissionMonitor.clearPendingRelaunchObserver() }
        let center = NotificationCenter()
        let appURL = URL(fileURLWithPath: "/Applications/Sample.app")
        var spawnedCount = 0

        // 1. .terminateLater survives past next main-queue turn until willTerminate fires.
        #expect(PermissionMonitor.defaultRelaunchApplication(bundleURL: appURL, currentPID: 23456, notificationCenter: center, defaults: defaults, spawnRelaunchScript: { _, _ in spawnedCount += 1; return true }, requestTerminate: {}, disarmDelay: 1.0))
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        try await Task.sleep(nanoseconds: 20_000_000)
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(spawnedCount == 1 && AppLaunch.consumePendingRelaunch(defaults: defaults))

        // 2. Explicit cancelPendingRelaunch() immediately disarms before disarmDelay expires.
        spawnedCount = 0
        #expect(PermissionMonitor.defaultRelaunchApplication(bundleURL: appURL, currentPID: 23456, notificationCenter: center, defaults: defaults, spawnRelaunchScript: { _, _ in spawnedCount += 1; return true }, requestTerminate: {}, disarmDelay: 1.0))
        PermissionMonitor.cancelPendingRelaunch()
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(spawnedCount == 0 && !AppLaunch.hasPendingRelaunch(defaults: defaults))

        // 3. Bounded fallback delay automatically disarms stale observers.
        #expect(PermissionMonitor.defaultRelaunchApplication(bundleURL: appURL, currentPID: 23456, notificationCenter: center, defaults: defaults, spawnRelaunchScript: { _, _ in spawnedCount += 1; return true }, requestTerminate: {}, disarmDelay: 0.03))
        try await Task.sleep(nanoseconds: 80_000_000)
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(spawnedCount == 0 && !AppLaunch.hasPendingRelaunch(defaults: defaults))
    }

    @Test("PermissionMonitor refreshes .notifications only on status transitions")
    @MainActor
    func notificationsTransitionObserverRefreshesWithoutLooping() async throws {
        ModaPermissionKind.resetNotificationCacheForTesting()
        defer { ModaPermissionKind.resetNotificationCacheForTesting() }

        var checkCount = 0
        let monitor = PermissionMonitor(
            kinds: [.notifications],
            checker: { _ in
                checkCount += 1
                return checkCount == 1 ? .denied : .granted
            }
        )
        #expect(monitor.status(for: .notifications) == .denied && checkCount == 1)

        ModaPermissionKind.applyNotificationStatusForTesting(.authorized)
        let observed = try await waitUntil(timeout: 1.0) {
            monitor.status(for: .notifications) == .granted
        }
        #expect(observed && checkCount == 2)

        // Repeated identical status must not re-fire observer or loop.
        ModaPermissionKind.applyNotificationStatusForTesting(.authorized)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(checkCount == 2)
    }

    @Test("Wake and activation re-check already granted permissions to catch silent revocation")
    @MainActor
    func wakeAndActivationCatchSilentRevocation() async throws {
        let live = PermissionStatusBox([.accessibility: .granted, .screenCapture: .granted])
        var transitions: [(ModaPermissionKind, ModaPermissionStatus, ModaPermissionStatus)] = []
        let appNC = NotificationCenter(), wsNC = NotificationCenter()
        let monitor = PermissionMonitor(kinds: [.accessibility, .screenCapture], checker: { live[$0] }, notificationCenter: appNC, workspaceNotificationCenter: wsNC)
        monitor.onStatusChanged = { transitions.append(($0, $1, $2)) }
        #expect(monitor.allGranted)

        live[.accessibility] = .denied
        appNC.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        let revokedOnActivate = try await waitUntil(timeout: 2.0) {
            monitor.status(for: .accessibility) == .denied && !monitor.allGranted
        }
        #expect(revokedOnActivate)

        live[.screenCapture] = .denied
        wsNC.post(name: NSWorkspace.didWakeNotification, object: nil)
        let revokedOnWake = try await waitUntil(timeout: 2.0) {
            monitor.status(for: .screenCapture) == .denied && transitions.count == 2
        }
        #expect(revokedOnWake)
        #expect(transitions[0].0 == .accessibility && transitions[0].2 == .denied && transitions[1].0 == .screenCapture && transitions[1].2 == .denied)
    }

    @Test("Notifications and Full Disk Access kinds expose localized titles, settings URLs, and safe status probes")
    @MainActor
    func notificationsAndFullDiskAccessKinds() {
        let zh = makeLocale(.chinese), en = makeLocale(.english)
        #expect(ModaPermissionKind.notifications.symbol == "bell.badge" && ModaPermissionKind.fullDiskAccess.symbol == "internaldrive")
        #expect(ModaPermissionKind.notifications.title(in: zh) == "通知" && ModaPermissionKind.notifications.title(in: en) == "Notifications")
        #expect(ModaPermissionKind.fullDiskAccess.title(in: zh) == "完全磁盘访问权限" && ModaPermissionKind.fullDiskAccess.title(in: en) == "Full Disk Access")
        #expect(ModaPermissionKind.notifications.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        #expect(ModaPermissionKind.fullDiskAccess.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")

        var opened: [URL] = []
        #expect(ModaPermissionKind.notifications.openSettings { opened.append($0); return true })
        #expect(ModaPermissionKind.fullDiskAccess.openSettings { opened.append($0); return true })
        #expect(opened == [ModaPermissionKind.notifications.settingsURL, ModaPermissionKind.fullDiskAccess.settingsURL])
        #expect(ModaPermissionKind.notifications.currentStatus() == .unknown)
        let fda = ModaPermissionKind.fullDiskAccess.currentStatus()
        #expect(fda == .granted || fda == .denied || fda == .unknown)
    }

    @Test("PermissionMonitor polls TCC/AX-style checkers off the main thread and skips redundant waiting updates")
    @MainActor
    func permissionMonitorProbesOffMainThreadAndDeduplicates() async throws {
        let recorder = ThreadRecordingChecker()
        var statusChanges = 0
        let monitor = PermissionMonitor(
            kinds: [.accessibility, .fullDiskAccess],
            checker: { recorder.check($0) }
        )
        monitor.onStatusChanged = { _, _, _ in statusChanges += 1 }
        #expect(recorder.snapshot().background == 0)

        monitor.startPolling(for: .accessibility, interval: 0.03, timeout: 5)
        #expect(monitor.status(for: .accessibility) == .waitingForGrant)
        let changesAfterStart = statusChanges

        let probedOffMain = try await waitUntil(timeout: 2.0) {
            recorder.snapshot().background >= 2
        }
        #expect(probedOffMain)
        #expect(recorder.snapshot().background >= 2)
        #expect(monitor.status(for: .accessibility) == .waitingForGrant)
        #expect(statusChanges == changesAfterStart)

        recorder.setStatus(.granted)
        let granted = try await waitUntil(timeout: 2.0) {
            monitor.status(for: .accessibility) == .granted && !monitor.isPolling
        }
        #expect(granted)
        monitor.stopPolling()
    }

    @Test("didBecomeActive coalesces redundant full-kind refreshes when nothing is waiting")
    @MainActor
    func activationRefreshIsCoalescedWhenIdle() async throws {
        let recorder = ThreadRecordingChecker()
        recorder.setStatus(.granted)
        let nc = NotificationCenter()
        let monitor = PermissionMonitor(
            kinds: [.accessibility, .screenCapture],
            checker: { recorder.check($0) },
            notificationCenter: nc
        )
        #expect(monitor.allGranted)
        let baseline = recorder.snapshot()

        nc.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        nc.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        nc.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        let firstRefresh = try await waitUntil(timeout: 2.0) {
            recorder.snapshot().background > baseline.background
        }
        #expect(firstRefresh)
        try await Task.sleep(nanoseconds: 80_000_000)
        let afterBurst = recorder.snapshot().background
        #expect(afterBurst - baseline.background <= 4)

        nc.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(recorder.snapshot().background == afterBurst)
        #expect(monitor.allGranted)
    }

    @Test("notifications.currentStatus coalesces in-flight refreshes and respects the cooldown window")
    @MainActor
    func notificationStatusRefreshStormIsCoalesced() async throws {
        ModaPermissionKind.resetNotificationCacheForTesting()
        defer { ModaPermissionKind.resetNotificationCacheForTesting() }

        final class FetchCounter: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var count = 0
            func increment() {
                lock.lock()
                count += 1
                lock.unlock()
            }
        }

        let counter = FetchCounter()
        ModaPermissionKind.setTreatAsBundledAppForTesting(true)
        ModaPermissionKind.setNotificationRefreshMinimumIntervalForTesting(0.2)
        ModaPermissionKind.setNotificationSettingsFetcherForTesting { completion in
            counter.increment()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.05) {
                completion(.denied)
            }
        }

        for _ in 0..<40 {
            _ = ModaPermissionKind.notifications.currentStatus()
        }
        #expect(ModaPermissionKind.notificationRefreshRequestCountForTesting() == 1)
        #expect(counter.count == 1)

        let settled = try await waitUntil(timeout: 1.0) {
            ModaPermissionKind.notifications.currentStatus() == .denied
        }
        #expect(settled)

        for _ in 0..<20 {
            _ = ModaPermissionKind.notifications.currentStatus()
        }
        #expect(ModaPermissionKind.notificationRefreshRequestCountForTesting() == 1)

        try await Task.sleep(nanoseconds: 250_000_000)
        _ = ModaPermissionKind.notifications.currentStatus()
        #expect(ModaPermissionKind.notificationRefreshRequestCountForTesting() == 2)
    }
}

@Suite("ModaPermissionsMultilingual")
struct ModaPermissionsMultilingualTests {
    @Test("ModaPermissionsLocalization has complete ja/hu translations and guidance helpers localize cleanly")
    func permissionsMultilingualCompleteness() {
        let regex = try! NSRegularExpression(pattern: #"%(?:[0-9]+\$)?(?:%%|ld|lld|lu|d|u|f|g|@|s)"#)
        func specs(_ s: String) -> [String] {
            regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
                guard let r = Range($0.range, in: s) else { return nil }
                let token = String(s[r])
                if let dollar = token.firstIndex(of: "$") {
                    return "%" + token[token.index(after: dollar)...]
                }
                return token
            }.sorted()
        }
        for lang in [ModaLanguage.japanese, .hungarian] {
            let table = ModaPermissionsLocalization.table.translations[lang] ?? [:]
            for (key, enValue) in ModaPermissionsLocalization.table.english {
                let value = table[key] ?? ""
                #expect(!value.isEmpty, "Missing \(lang.rawValue) for '\(key)'")
                #expect(specs(value) == specs(enValue), "Specifier mismatch \(lang.rawValue) for '\(key)'")
            }
        }
        let ja = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaPermissionsTests.ja.\(UUID().uuidString)")!,
            preferredLanguages: { ["ja-JP"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        let hu = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaPermissionsTests.hu.\(UUID().uuidString)")!,
            preferredLanguages: { ["hu-HU"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        #expect(AccessPane.protection.fullPath(in: ja) == "システム設定 → プライバシーとセキュリティ → システムおよびアプリ保護の上書き")
        #expect(AccessPane.protection.fullPath(in: hu) == "Rendszerbeállítások → Adatvédelem és biztonság → Rendszer- és appvédelem felülbírálása")
        #expect(ScreenCaptureAccess.guidance(appName: "modaShot", locale: ja).contains("画面収録とシステムオーディオ録音"))
        #expect(ScreenCaptureAccess.guidance(appName: "modaShot", locale: hu).contains("Képernyő- és rendszerhang-felvétel"))
        #expect(PostEventAccess.guidance(appName: "modaPaste", pane: .protection, locale: ja).contains("システム保護を上書き"))
        #expect(PostEventAccess.guidance(appName: "modaPaste", pane: .protection, locale: hu).contains("Rendszervédelem felülbírálása"))
    }
}
