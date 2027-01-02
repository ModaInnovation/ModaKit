import AppKit
import Combine
import Foundation
import ModaAppCore
import os
import Sparkle
import Testing
@testable import ModaUpdate

private func makeLocale(_ language: ModaLanguage) -> ModaLocale {
    let suiteName = "ModaUpdateTests.locale.\(UUID().uuidString)"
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

@Suite("ModaUpdate")
struct ModaUpdateTests {
    @Test("Background ready update waits in .ready without force-installing, and respects blocker on explicit install")
    @MainActor
    func backgroundReadyDoesNotForceInstallAndRespectsBlocker() {
        let center = UpdateCenter(bundle: .main)
        var events: [UpdateEvent] = []
        center.onEvent = { events.append($0) }

        var cancelled = false
        center.showUserInitiatedUpdateCheck { cancelled = true }
        #expect(center.phase == .checking)

        center.showDownloadInitiated { cancelled = true }
        #expect(center.phase == .downloading)
        center.showDownloadDidReceiveExpectedContentLength(100)
        center.showDownloadDidReceiveData(ofLength: 25)
        #expect(center.progress == 0.25)
        center.showDownloadDidReceiveData(ofLength: 100)
        #expect(center.progress == 1.0)

        center.showDownloadDidStartExtractingUpdate()
        #expect(center.phase == .extracting)
        #expect(center.progress == nil)
        center.showExtractionReceivedProgress(0.6)
        #expect(center.progress == 0.6)

        // Reaching .ready without manual user trigger must NOT call choice(.install) even when unblocked.
        var installedChoice: SPUUserUpdateChoice?
        center.showReady { choice in installedChoice = choice }
        #expect(center.phase == .ready)
        #expect(installedChoice == nil)
        #expect(events.contains(.readyToInstall))
        #expect(!events.contains(.installing))

        // Blocker prevents explicit install() until cleared.
        center.updateBlocker = { "Recording in progress" }
        center.install()
        #expect(center.phase == .ready)
        #expect(center.blocker == "Recording in progress")
        #expect(installedChoice == nil)
        #expect(events.contains(.blocked("Recording in progress")))

        // Clearing blocker allows install() to proceed with the retained choice.
        center.updateBlocker = nil
        center.install()
        #expect(center.phase == .installing)
        #expect(center.blocker == nil)
        #expect(installedChoice == .install)

        center.showUpdateInstalledAndRelaunched(true) {}
        #expect(center.phase == .installed)
        #expect(!cancelled)
    }

    @Test("Manual update trigger chains into install when ready")
    @MainActor
    func manualUpdateChainsIntoInstallOnReady() async throws {
        let center = UpdateCenter(bundle: .main)
        var foundChoice: SPUUserUpdateChoice?
        center.applyFoundUpdate(
            version: "1.4.0",
            descriptionHTML: "<ul><li>Faster launch</li><li>Dark mode polish</li></ul>"
        ) {
            foundChoice = $0
        }
        #expect(center.phase == .available("1.4.0"))
        #expect(center.availableVersion == "1.4.0")
        #expect(center.hasPendingUpdate)
        let summarized = try await waitUntil {
            center.releaseNotesSummary?.contains("• Faster launch") == true
        }
        #expect(summarized)

        // User explicitly clicks "Update Now" -> sets autoInstallAfterManualClick.
        center.install()
        #expect(foundChoice == .install)
        #expect(center.autoInstallAfterManualClick)
        #expect(center.availableVersion == "1.4.0")

        // When download finishes and Sparkle calls showReady, it automatically chains into install().
        var readyChoice: SPUUserUpdateChoice?
        center.showReady { choice in readyChoice = choice }
        #expect(readyChoice == .install)
        #expect(center.phase == .installing)
        #expect(!center.autoInstallAfterManualClick)
    }

    @Test("First-time permission request enables automatic update checks by default and respects setAutomatic(false)")
    @MainActor
    func firstTimePermissionRespectsAutomaticPreference() {
        let center = UpdateCenter(bundle: .main)
        #expect(center.automatic)

        let request = SPUUpdatePermissionRequest(systemProfile: [])
        var response: SUUpdatePermissionResponse?
        center.show(request) { response = $0 }
        #expect(response?.automaticUpdateChecks == true)
        #expect(response?.sendSystemProfile == false)

        // If user explicitly disabled automatic checks before permission prompt, reply must respect false.
        center.setAutomatic(false)
        #expect(!center.automatic)
        var disabledResponse: SUUpdatePermissionResponse?
        center.show(request) { disabledResponse = $0 }
        #expect(disabledResponse?.automaticUpdateChecks == false)
        #expect(!center.automatic)
    }

    @Test("Extracts and sanitizes HTML and plain-text release notes summaries without double-decoding entities")
    @MainActor
    func releaseNotesSanitizationAndSummary() async throws {
        let html = """
        <style>body { color: red; }</style>
        <script>alert('xss')</script>
        <h3>What's New in 1.2.0</h3>
        <ul>
            <li>Improved dark mode &amp; high-contrast surfaces</li>
            <li>Fixed shortcut recorder focus handling &#8212; no ghost state</li>
            <li>Added lightweight update pill &quot;ready&quot; badge</li>
            <li>Escaped example: &amp;lt;tag&amp;gt; and &amp;#8212; stay escaped</li>
        </ul>
        """
        let summary = UpdateCenter.summarizeReleaseNotes(html: html)
        #expect(summary != nil)
        #expect(summary?.contains("color: red") == false)
        #expect(summary?.contains("alert") == false)
        #expect(summary?.contains("What's New in 1.2.0") == true)
        #expect(summary?.contains("• Improved dark mode & high-contrast surfaces") == true)
        #expect(summary?.contains("— no ghost state") == true)
        #expect(summary?.contains("\"ready\"") == true)
        // Double-escaped entities must NOT decode twice into literal <tag> or em-dash.
        #expect(summary?.contains("Escaped example: &lt;tag&gt; and &#8212; stay escaped") == true)
        #expect(summary?.contains("<tag>") == false)

        // Long notes truncate cleanly with ellipsis.
        let manyLines = (1...12).map { "<li>Change item \($0)</li>" }.joined()
        let truncated = UpdateCenter.summarizeReleaseNotes(html: "<ul>\(manyLines)</ul>", maxLines: 3)
        #expect(truncated?.hasSuffix("…") == true)
        #expect(truncated?.split(separator: "\n").count == 3)

        // Downloaded HTML release notes populate releaseNotesHTML & releaseNotesSummary.
        let center = UpdateCenter(bundle: .main)
        center.applyDownloadedReleaseNotes(
            data: Data(html.utf8),
            textEncodingName: "utf-8",
            mimeType: "text/html"
        )
        #expect(center.releaseNotesHTML == html)
        let htmlSummaryReady = try await waitUntil {
            center.releaseNotesSummary == summary
        }
        #expect(htmlSummaryReady)
        #expect(center.releaseNotesSummary == summary)

        // Plain-text release notes also work cleanly.
        center.applyDownloadedReleaseNotes(
            data: Data("Line one\n\nLine two".utf8),
            textEncodingName: "utf-8",
            mimeType: "text/plain"
        )
        #expect(center.releaseNotesHTML == nil)
        let plainSummaryReady = try await waitUntil {
            center.releaseNotesSummary == "Line one\nLine two"
        }
        #expect(plainSummaryReady)
        #expect(center.releaseNotesSummary == "Line one\nLine two")
    }

    @Test("Cancel dismisses active check and invokes cancellation handler")
    @MainActor
    func cancelResetsActivePhase() {
        let center = UpdateCenter(bundle: .main)
        var cancelled = false
        center.showUserInitiatedUpdateCheck { cancelled = true }
        #expect(center.phase == .checking)

        center.cancel()
        #expect(cancelled)
        #expect(center.phase == .idle)
    }

    @Test("Error phase persists across dismissUpdateInstallation for Retry UI")
    @MainActor
    func errorPhasePersistsForRetry() {
        let center = UpdateCenter(bundle: .main)
        var acknowledged = false
        let error = NSError(domain: "ModaUpdateTest", code: 42, userInfo: [NSLocalizedDescriptionKey: "Network offline"])
        center.showUpdaterError(error) { acknowledged = true }

        #expect(acknowledged)
        #expect(center.phase == .failed("Network offline"))

        center.dismissUpdateInstallation()
        #expect(center.phase == .failed("Network offline"))
    }

    @Test("Fallback version string reacts live to ModaLocale changes and ModaUpdateLocalization covers all keys")
    @MainActor
    func versionAndLocalizationAndReminderViews() {
        let original = ModaLocale.shared.preference
        defer { ModaLocale.shared.preference = original }

        let center = UpdateCenter(bundle: .main)
        ModaLocale.shared.preference = .chinese
        #expect(center.version == "开发版")

        ModaLocale.shared.preference = .english
        #expect(center.version == "Development")

        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)
        for (key, expected) in ModaUpdateLocalization.table.english {
            #expect(ModaUpdateLocalization.localized(key, in: zh) == key)
            #expect(ModaUpdateLocalization.localized(key, in: en) == expected)
            #expect(en.localized(key) == expected)
        }
        #expect(en.localized("检查更新") == "Check for Updates")
        #expect(en.localized("自动检查更新") == "Check for Updates Automatically")

        // ModaUpdatePill & ModaUpdateBanner hide when idle, show when ready.
        let pillIdle = ModaUpdatePill(center: center, locale: en) {}
        let bannerIdle = ModaUpdateBanner(center: center, locale: en)
        #expect(!pillIdle.isVisible)
        #expect(!bannerIdle.isVisible)

        center.showReady { _ in }
        let pillReady = ModaUpdatePill(center: center, locale: en) {}
        let bannerReady = ModaUpdateBanner(center: center, locale: zh)
        #expect(pillReady.isVisible)
        #expect(pillReady.labelText == "Ready to install")
        #expect(bannerReady.isVisible)
        _ = pillReady.body
        _ = bannerReady.body
    }

    @Test("UpdateCenter defers lock release and relaunch markers until willTerminate, cleans up on cancel, and reopens successor within TTL")
    @MainActor
    func updateRelaunchHandoffAndAutoReopen() throws {
        let suiteName = "ModaUpdateRelaunch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ModaUpdateLock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { AppLaunch.releaseAllLocks() }
        let lockURL = dir.appendingPathComponent("instance.lock")

        #expect(AppLaunch.interactive.claimInstance(at: lockURL) {})

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let customCenter = NotificationCenter()
        let oldCenter = UpdateCenter(bundle: .main, defaults: defaults, notificationCenter: customCenter)

        // 1. prepareForRelaunch() alone must NOT release locks or write markers before termination is confirmed.
        oldCenter.prepareForRelaunch()
        #expect(oldCenter.isRelaunchPending)
        #expect(!AppLaunch.hasPendingRelaunch(defaults: defaults, now: t0))
        #expect(defaults.object(forKey: UpdateCenter.pendingUpdateRelaunchTimestampKey) == nil)
        #expect(AppLaunch.background.acquireLock(at: lockURL) {} == nil)

        // 2. If termination is cancelled/dismissed, pending state clears with zero stale markers and lock stays held.
        oldCenter.dismissUpdateInstallation()
        #expect(!oldCenter.isRelaunchPending)
        #expect(!AppLaunch.hasPendingRelaunch(defaults: defaults, now: t0))
        #expect(defaults.object(forKey: UpdateCenter.pendingUpdateRelaunchTimestampKey) == nil)
        #expect(AppLaunch.background.acquireLock(at: lockURL) {} == nil)

        // 3. When termination IS confirmed via willTerminateNotification, markers are persisted and locks are released.
        oldCenter.prepareForRelaunch()
        oldCenter.commitPendingRelaunchOnTerminate(now: t0)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(!oldCenter.isRelaunchPending)
        #expect(AppLaunch.hasPendingRelaunch(defaults: defaults, now: t0.addingTimeInterval(2)))

        let successorFD = AppLaunch.interactive.acquireLock(at: lockURL) {
            Issue.record("Lock should be released when willTerminateNotification fires")
        }
        #expect(successorFD != nil)
        if let successorFD { AppLaunch.releaseLock(successorFD) }

        // 4. Successor instance detects relaunch, posts notification, and triggers reopen callback.
        let newCenter = UpdateCenter(bundle: .main, defaults: defaults, notificationCenter: customCenter)
        var reopenedCount = 0
        let receivedNotification = OSAllocatedUnfairLock(initialState: false)
        let notifToken = NotificationCenter.default.addObserver(
            forName: UpdateCenter.didRelaunchAfterUpdateNotification,
            object: newCenter,
            queue: nil
        ) { _ in
            receivedNotification.withLock { $0 = true }
        }
        defer { NotificationCenter.default.removeObserver(notifToken) }
        newCenter.reopenAfterUpdateExecutor = { reopenedCount += 1 }

        let handled = newCenter.handlePendingUpdateRelaunchIfNeeded(now: t0.addingTimeInterval(3), scheduleReopen: false)
        #expect(handled)
        #expect(receivedNotification.withLock { $0 })
        #expect(newCenter.didRelaunchAfterUpdate)
        #expect(newCenter.relaunchedFromVersion == oldCenter.version)

        newCenter.performPostUpdateReopen()
        #expect(reopenedCount == 1)

        // Custom onRelaunchedAfterUpdate callback overrides default executor.
        var customCallbackCount = 0
        newCenter.onRelaunchedAfterUpdate = { customCallbackCount += 1 }
        newCenter.performPostUpdateReopen()
        #expect(customCallbackCount == 1)
        #expect(reopenedCount == 1)

        // 5. Expired marker must not trigger post-update reopen.
        oldCenter.prepareForRelaunch()
        oldCenter.commitPendingRelaunchOnTerminate(now: t0)
        let staleCenter = UpdateCenter(bundle: .main, defaults: defaults, notificationCenter: customCenter)
        let staleHandled = staleCenter.handlePendingUpdateRelaunchIfNeeded(
            now: t0.addingTimeInterval(UpdateCenter.defaultUpdateRelaunchTTL + 10),
            scheduleReopen: false
        )
        #expect(!staleHandled)
        #expect(!staleCenter.didRelaunchAfterUpdate)
    }

    @Test("UpdateCenter.retryTermination retries Sparkle quit event and respects updateBlocker")
    @MainActor
    func retryTerminationFlow() {
        let suiteName = "ModaUpdateRetryTerm.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let center = UpdateCenter(bundle: .main, defaults: defaults)
        var retryCalls = 0
        var events: [UpdateEvent] = []
        center.onEvent = { events.append($0) }

        center.showInstallingUpdate(withApplicationTerminated: false) {
            retryCalls += 1
        }
        #expect(center.phase == .installing)
        #expect(center.canRetryTermination)

        // Blocker prevents retry until cleared.
        center.updateBlocker = { "Exporting recording" }
        center.retryTermination()
        #expect(retryCalls == 0)
        #expect(center.blocker == "Exporting recording")
        #expect(events.contains(.blocked("Exporting recording")))

        // Clearing blocker lets retryTermination invoke Sparkle's closure.
        center.updateBlocker = nil
        center.retryTermination()
        #expect(retryCalls == 1)
        #expect(center.blocker == nil)

        // Dismiss clears retry capability cleanly.
        center.dismissUpdateInstallation()
        #expect(!center.canRetryTermination)
        center.retryTermination()
        #expect(retryCalls == 1)
    }

    @Test("UpdateCenter.hasVisibleInteractiveWindow counts coordinator and interactive key windows while ignoring statusBar overlays")
    @MainActor
    func postUpdateInteractiveWindowDetection() {
        let normalWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        normalWindow.isReleasedWhenClosed = false

        // Hidden window + 0 coordinator count -> false
        #expect(!UpdateCenter.hasVisibleInteractiveWindow(windows: [normalWindow], activeCoordinatorCount: 0))

        // Active coordinator count -> true even without visible NSWindow
        #expect(UpdateCenter.hasVisibleInteractiveWindow(windows: [], activeCoordinatorCount: 1))

        // Non-keyable statusBar panel -> false even if shown
        let nonKeyPanel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 120, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        nonKeyPanel.level = .statusBar
        nonKeyPanel.isReleasedWhenClosed = false
        nonKeyPanel.orderFront(nil)
        defer { nonKeyPanel.orderOut(nil) }
        #expect(!UpdateCenter.hasVisibleInteractiveWindow(windows: [nonKeyPanel], activeCoordinatorCount: 0))
    }

    @Test("Already-staged update enters .ready directly and updaterShouldRelaunchApplication never suppresses relaunch")
    @MainActor
    func stagedUpdateReadyAndRelaunchNeverSuppressed() {
        let suiteName = "ModaUpdateStaged.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let center = UpdateCenter(bundle: .main, defaults: defaults)
        var events: [UpdateEvent] = []
        center.onEvent = { events.append($0) }

        var chosen: SPUUserUpdateChoice?
        center.applyFoundUpdate(
            version: "0.4.1",
            isReadyToInstall: true
        ) { chosen = $0 }

        #expect(center.phase == .ready)
        #expect(center.availableVersion == "0.4.1")
        #expect(events.contains(.readyToInstall))

        // Blocker prevents starting installation before choice(.install) is invoked.
        center.updateBlocker = { "Recording in progress" }
        center.install()
        #expect(chosen == nil)
        #expect(center.blocker == "Recording in progress")

        // Even with a blocker set, updaterShouldRelaunchApplication must remain true so Sparkle
        // never installs-and-quits without relaunching.
        let dummyUpdater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: center, delegate: center)
        #expect(center.updaterShouldRelaunchApplication(dummyUpdater))

        center.updateBlocker = nil
        center.install()
        #expect(chosen == .install)
        #expect(center.phase == .installing)
    }

    @Test("UpdateCenter propagates instance locale, translates lock error, configures default lock, disables profiling, and handles channels")
    @MainActor
    func localePropagationLockChannelsAndProfiling() throws {
        let original = ModaLocale.shared.preference
        defer { ModaLocale.shared.preference = original }
        ModaLocale.shared.preference = .chinese

        let en = makeLocale(.english)
        let zh = makeLocale(.chinese)
        #expect(ModaUpdateLocalization.localized("另一个更新操作正在进行", in: en) == "Another update operation is in progress")
        #expect(ModaUpdateLocalization.localized("无法创建更新锁，请检查权限后重试", in: en) == "Unable to acquire update lock. Check permissions and try again.")
        #expect(ModaUpdateLocalization.localized("无法创建更新锁，请检查权限后重试", in: zh) == "无法创建更新锁，请检查权限后重试")

        let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent("ModaLocaleLock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let holder = ModaUpdateOperationLock(fileURL: lockURL)
        let heldLease = try holder.acquire(owner: "hub:other")
        defer { try? holder.release(heldLease) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ModaLocaleBundle-\(UUID().uuidString)", isDirectory: true)
        let appURL = tempRoot.appendingPathComponent("BadConfig.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.modainnovation.test.badconfig",
            "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contentsURL.appendingPathComponent("Info.plist"))
        let badBundle = try #require(Bundle(url: appURL))

        let suiteName = "ModaUpdateHardening.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "SUEnableSystemProfiling")

        let center = UpdateCenter(
            bundle: badBundle,
            defaults: defaults,
            operationLock: ModaUpdateOperationLock(fileURL: lockURL),
            locale: en
        )
        #expect(center.version == "Development")

        center.start()
        #expect(center.errorMessage?.hasPrefix("Update configuration is missing or invalid:") == true)

        center.applyFoundUpdate(version: "3.0.0", isInformationOnly: true) { _ in }
        #expect(center.errorMessage == "Visit GitHub Releases to view this version.")

        center.applyFoundUpdate(version: "3.0.0") { _ in }
        center.install()
        #expect(center.blocker == "Another update operation is in progress")

        // .cannotCreateLock (EISDIR) surfaces a distinct localized error from .alreadyOwned.
        let dirLockURL = tempRoot.appendingPathComponent("dir.lock", isDirectory: true)
        try FileManager.default.createDirectory(at: dirLockURL, withIntermediateDirectories: true)
        center.operationLock = ModaUpdateOperationLock(fileURL: dirLockURL)
        center.install()
        #expect(center.blocker == "Unable to acquire update lock. Check permissions and try again.")

        let zhCenter = UpdateCenter(
            bundle: badBundle,
            defaults: defaults,
            operationLock: ModaUpdateOperationLock(fileURL: dirLockURL),
            locale: zh
        )
        zhCenter.applyFoundUpdate(version: "3.0.0") { _ in }
        zhCenter.install()
        #expect(zhCenter.blocker == "无法创建更新锁，请检查权限后重试")

        // Default lock helper derives sharedURL from target bundle ID.
        let defaultLock = try #require(UpdateCenter.defaultOperationLock(for: badBundle))
        #expect(defaultLock.fileURL == ModaUpdateOperationLock.sharedURL(forTargetBundleID: "com.modainnovation.test.badconfig"))
        if let mainBundleID = Bundle.main.bundleIdentifier, !mainBundleID.isEmpty {
            #expect(UpdateCenter.shared.operationLock?.fileURL == ModaUpdateOperationLock.sharedURL(forTargetBundleID: mainBundleID))
        }

        // makeUpdater explicitly sets sendsSystemProfile = false.
        let updater = center.makeUpdater()
        #expect(!updater.sendsSystemProfile)

        // allowedChannels(for:) defaults to [] and trims non-empty names from provider.
        #expect(center.allowedChannels(for: updater).isEmpty)
        center.allowedChannelsProvider = { [" beta ", "", "  ", "nightly"] }
        #expect(center.allowedChannels(for: updater) == ["beta", "nightly"])
    }

    @Test("UpdateCenter attaches X-Moda-Pulse on check, commits on load, and cancels on failed cycle")
    @MainActor
    func updateCenterPulseLifecycleAndGracePeriod() throws {
        let suiteName = "ModaUpdatePulseLifecycle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let suiteDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModaUpdatePulseDir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: suiteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: suiteDir) }

        final class MutableClock: @unchecked Sendable {
            var now: Date
            init(_ now: Date) { self.now = now }
        }
        let clock = MutableClock(Date(timeIntervalSince1970: 1_799_024_400)) // 2027-01-04 09:00 +08:00
        let tracker = ModaActivityTracker(
            defaults: defaults,
            suiteDirectoryURL: suiteDir,
            clock: { clock.now },
            launchDate: clock.now,
            coldStartGraceInterval: 3
        )
        let center = UpdateCenter(bundle: .main, defaults: defaults, activityTracker: tracker)
        let updater = center.makeUpdater()

        // Cold-start notification within 3s grace window is ignored.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try center.updater(updater, mayPerform: .updates)
        let firstHeader = try #require(updater.httpHeaders?[ModaPulseSnapshot.headerName])
        #expect(firstHeader.contains("d=1;w=1;m=1;ad=0;aw=0;am=0;"))
        #expect(center.pendingPulseSnapshot != nil)

        // Failed cycle cancels lease and does NOT advance local dates.
        center.updater(updater, didFinishUpdateCycleFor: .updates, error: NSError(domain: "test", code: 1))
        #expect(updater.httpHeaders == nil)
        #expect(center.pendingPulseSnapshot == nil)

        // After grace window, app activation records interaction and retry still reports d=1,ad=1.
        clock.now = clock.now.addingTimeInterval(5)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try center.updater(updater, mayPerform: .updates)
        let retryHeader = try #require(updater.httpHeaders?[ModaPulseSnapshot.headerName])
        #expect(retryHeader.contains("d=1;w=1;m=1;ad=1;aw=1;am=1;"))

        // Successful appcast load commits pulse and clears httpHeaders.
        center.handleAppcastLoaded(on: updater)
        #expect(updater.httpHeaders == nil)
        #expect(center.pendingPulseSnapshot == nil)

        // Subsequent check on same day reports all zeros.
        try center.updater(updater, mayPerform: .updates)
        let nextHeader = try #require(updater.httpHeaders?[ModaPulseSnapshot.headerName])
        #expect(nextHeader.contains("d=0;w=0;m=0;ad=0;aw=0;am=0;"))
        center.updater(updater, didFinishUpdateCycleFor: .updates, error: nil)
    }

    @Test("Strips head, title, and HTML comments and clears stale release notes when newer update omits them")
    @MainActor
    func releaseNotesHeadTitleCommentsAndStaleClear() async throws {
        let html = """
        <!DOCTYPE html>
        <!-- multi-line
             comment with > angle bracket -->
        <html>
        <head>
            <title>Should Not Appear</title>
            <meta charset="utf-8">
        </head>
        <body>
            <p>Actual release note line</p>
        </body>
        </html>
        """
        let summary = UpdateCenter.summarizeReleaseNotes(html: html)
        #expect(summary == "Actual release note line")
        #expect(summary?.contains("Should Not Appear") == false)
        #expect(summary?.contains("comment") == false)

        let center = UpdateCenter(bundle: .main)
        center.applyFoundUpdate(version: "1.0.0", descriptionHTML: "<p>Old notes</p>") { _ in }
        #expect(center.releaseNotesHTML == "<p>Old notes</p>")
        let oldNotesReady = try await waitUntil {
            center.releaseNotesSummary == "Old notes"
        }
        #expect(oldNotesReady)
        #expect(center.releaseNotesSummary == "Old notes")

        center.applyFoundUpdate(version: "1.1.0", descriptionHTML: "   \n  ") { _ in }
        #expect(center.releaseNotesHTML == nil)
        #expect(center.releaseNotesSummary == nil)

        center.applyFoundUpdate(version: "1.2.0", descriptionHTML: "<p>Temp notes</p>") { _ in }
        center.applyFoundUpdate(version: "1.3.0", descriptionHTML: nil) { _ in }
        #expect(center.releaseNotesHTML == nil)
        #expect(center.releaseNotesSummary == nil)

        center.applyFoundUpdate(version: "1.4.0", descriptionHTML: "<p>Info notes</p>") { _ in }
        center.applyFoundUpdate(version: "1.5.0", descriptionHTML: "<p>Ignored</p>", isInformationOnly: true) { _ in }
        #expect(center.availableVersion == nil)
        #expect(center.releaseNotesHTML == nil)
        #expect(center.releaseNotesSummary == nil)
    }

    @Test("Sparkle download and extraction progress coalesce small chunks while publishing 0% and 100% immediately")
    @MainActor
    func sparkleProgressUpdatesAreCoalesced() {
        let center = UpdateCenter(bundle: .main)
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        center.progressClock = { now }

        var published: [Double?] = []
        let cancellable = center.$progress.sink { published.append($0) }
        defer { cancellable.cancel() }

        center.showDownloadInitiated {}
        center.showDownloadDidReceiveExpectedContentLength(10_000)
        center.showDownloadDidReceiveData(ofLength: 0)
        #expect(center.progress == 0)

        let afterInitial = published.count
        for _ in 0..<40 {
            center.showDownloadDidReceiveData(ofLength: 1)
        }
        #expect(center.progress == 0)
        #expect(published.count == afterInitial)

        now = now.addingTimeInterval(0.08)
        center.showDownloadDidReceiveData(ofLength: 1)
        #expect(center.progress == 0.0041)

        center.showDownloadDidReceiveData(ofLength: 200)
        #expect(center.progress == 0.0241)

        center.showDownloadDidReceiveData(ofLength: 9_759)
        #expect(center.progress == 1.0)

        center.showDownloadDidStartExtractingUpdate()
        #expect(center.progress == nil)
        center.showExtractionReceivedProgress(0)
        #expect(center.progress == 0)

        now = now.addingTimeInterval(0.01)
        center.showExtractionReceivedProgress(0.004)
        #expect(center.progress == 0)

        now = now.addingTimeInterval(0.08)
        center.showExtractionReceivedProgress(0.006)
        #expect(center.progress == 0.006)

        center.showExtractionReceivedProgress(1)
        #expect(center.progress == 1)
    }
}

@Suite("ModaUpdateMultilingual")
struct ModaUpdateMultilingualTests {
    @Test("ModaUpdateLocalization has complete ja/hu translations with matching specifiers")
    func updateLocalizationCompleteness() {
        let regex = try! NSRegularExpression(pattern: #"%(?:[0-9]+\$)?(?:%%|ld|lld|lu|d|u|f|g|@|s)"#)
        func specs(_ s: String) -> [String] {
            regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
                Range($0.range, in: s).map { String(s[$0]) }
            }.sorted()
        }
        for lang in [ModaLanguage.japanese, .hungarian] {
            let table = ModaUpdateLocalization.table.translations[lang] ?? [:]
            for (key, enValue) in ModaUpdateLocalization.table.english {
                let value = table[key] ?? ""
                #expect(!value.isEmpty, "Missing \(lang.rawValue) for '\(key)'")
                #expect(specs(value) == specs(enValue), "Specifier mismatch \(lang.rawValue) for '\(key)'")
            }
        }
        let ja = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaUpdateTests.ja.\(UUID().uuidString)")!,
            preferredLanguages: { ["ja-JP"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        let hu = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaUpdateTests.hu.\(UUID().uuidString)")!,
            preferredLanguages: { ["hu-HU"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        #expect(ModaUpdateLocalization.format("发现新版本 %@", in: ja, "2.0.0") == "新バージョン 2.0.0 が利用可能です")
        #expect(ModaUpdateLocalization.format("发现新版本 %@", in: hu, "2.0.0") == "Új verzió érhető el: 2.0.0")
    }
}
