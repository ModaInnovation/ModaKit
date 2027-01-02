import AppKit
import Combine
import Foundation
import ModaAppCore
import Sparkle

public enum UpdateEvent: Equatable, Sendable {
    case started
    case startFailed(String)
    case checkStarted
    case upToDate
    case updateAvailable(String)
    case downloadStarted
    case extracting
    case readyToInstall
    case blocked(String)
    case installing
    case installed
    case error(String)
}

@MainActor
public final class UpdateCenter: NSObject, ObservableObject, SPUUpdaterDelegate, SPUUserDriver {
    public static let shared = UpdateCenter(
        operationLock: UpdateCenter.defaultOperationLock(for: .main)
    )

    internal static func defaultOperationLock(for bundle: Bundle) -> ModaUpdateOperationLock? {
        guard let bundleIdentifier = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleIdentifier.isEmpty else {
            return nil
        }
        return ModaUpdateOperationLock(
            fileURL: ModaUpdateOperationLock.sharedURL(forTargetBundleID: bundleIdentifier)
        )
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case checking
        case current
        case available(String)
        case downloading
        case extracting
        case ready
        case installing
        case installed
        case failed(String)
    }

    public static let didRelaunchAfterUpdateNotification = Notification.Name("ModaKit.didRelaunchAfterUpdate")
    internal static let pendingUpdateRelaunchTimestampKey = "ModaKit.UpdateCenter.pendingRelaunchTimestamp"
    internal static let pendingUpdateRelaunchVersionKey = "ModaKit.UpdateCenter.pendingRelaunchVersion"
    public static let defaultUpdateRelaunchTTL: TimeInterval = 120
    internal static let progressPublishMinimumInterval: TimeInterval = 0.075
    internal static let progressPublishMinimumDelta: Double = 0.01

    private final class NotificationObserverBox {
        let notificationCenter: NotificationCenter
        var observer: NSObjectProtocol?

        init(notificationCenter: NotificationCenter) {
            self.notificationCenter = notificationCenter
        }

        deinit {
            if let observer {
                notificationCenter.removeObserver(observer)
            }
        }
    }

    private let bundle: Bundle
    private let defaults: UserDefaults
    private let locale: ModaLocale
    private let activityTracker: ModaActivityTracker
    private let terminateObserverBox: NotificationObserverBox
    private let localeObserverBox: NotificationObserverBox
    private let activeObserverBox: NotificationObserverBox
    private var updater: SPUUpdater?
    internal private(set) var pendingPulseSnapshot: ModaPulseSnapshot?
    private var cancellation: (() -> Void)?
    private var choice: ((SPUUserUpdateChoice) -> Void)?
    private var retryTerminationHandler: (() -> Void)?
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    private var lastPublishedProgress: Double?
    private var lastProgressPublishAt: Date?
    private var releaseNotesSummaryGeneration = 0
    private var pendingVersion: String?
    private var hasCheckedPendingRelaunch = false
    internal private(set) var isRelaunchPending = false
    internal private(set) var autoInstallAfterManualClick = false
    internal var reopenAfterUpdateExecutor: (() -> Void)?
    private var operationLease: ModaUpdateOperationLease?
    private var operationLockForLease: ModaUpdateOperationLock?

    public var defaultAutomaticChecks: Bool
    public var updateBlocker: (() -> String?)? = nil
    public var onEvent: ((UpdateEvent) -> Void)? = nil
    /// Shared lock used by Moda Hub and Sparkle integrations. Configure the same lock file for
    /// both paths so only one installer can own an update operation at a time.
    public var operationLock: ModaUpdateOperationLock?
    /// Unique operation owner included in lock metadata for diagnostics and history.
    public var updateOwner: String
    /// When `true` (default), automatically reopens the app's main/settings window via
    /// `NSApplicationDelegate.applicationShouldHandleReopen(_:hasVisibleWindows:)` after a
    /// Sparkle update relaunch if no interactive window is already visible (critical for `.accessory` menu bar apps).
    /// Apps with incomplete onboarding or custom post-update flows should set this to `false` or
    /// assign `onRelaunchedAfterUpdate` before calling `start()`.
    public var reopenWindowAfterUpdate: Bool = true
    /// Optional custom callback invoked on the main actor when this launch immediately follows
    /// a Sparkle update relaunch. Overrides the default `applicationShouldHandleReopen` dispatch;
    /// configure before calling `start()` if you want custom post-update or onboarding routing.
    public var onRelaunchedAfterUpdate: (() -> Void)? = nil
    /// Optional provider returning allowed Sparkle update channel names (empty set = default channel only).
    public var allowedChannelsProvider: (() -> Set<String>)? = nil

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var progress: Double?
    @Published public private(set) var blocker: String?
    @Published public private(set) var canCheck = false
    @Published public private(set) var canRetryTermination = false
    @Published public private(set) var lastCheck: Date?
    @Published public private(set) var automatic: Bool
    @Published public private(set) var releaseNotesHTML: String?
    @Published public private(set) var releaseNotesSummary: String?
    @Published public private(set) var didRelaunchAfterUpdate = false
    public private(set) var relaunchedFromVersion: String?

    internal var progressClock: () -> Date = Date.init

    public var version: String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? ModaUpdateLocalization.localized("开发版", in: locale)
    }

    public var availableVersion: String? {
        switch phase {
        case .available(let version):
            return version
        case .downloading, .extracting, .ready:
            return pendingVersion
        default:
            return nil
        }
    }

    public var hasPendingUpdate: Bool {
        switch phase {
        case .available, .downloading, .extracting, .ready:
            return true
        default:
            return false
        }
    }

    public var errorMessage: String? {
        if case .failed(let message) = phase {
            return message
        }
        return nil
    }

    public init(
        bundle: Bundle = .main,
        defaultAutomaticChecks: Bool = true,
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default,
        operationLock: ModaUpdateOperationLock? = nil,
        locale: ModaLocale = .shared,
        activityTracker: ModaActivityTracker = .shared,
        allowedChannelsProvider: (() -> Set<String>)? = nil
    ) {
        ModaUpdateLocalization.register()
        self.bundle = bundle
        self.defaultAutomaticChecks = defaultAutomaticChecks
        self.defaults = defaults
        self.locale = locale
        self.activityTracker = activityTracker
        self.terminateObserverBox = NotificationObserverBox(notificationCenter: notificationCenter)
        self.localeObserverBox = NotificationObserverBox(notificationCenter: .default)
        self.activeObserverBox = NotificationObserverBox(notificationCenter: notificationCenter)
        self.automatic = defaultAutomaticChecks
        self.operationLock = operationLock
        self.allowedChannelsProvider = allowedChannelsProvider
        self.updateOwner = "sparkle:\(bundle.bundleIdentifier ?? "unknown"):\(UUID().uuidString)"
        super.init()
        self.terminateObserverBox.observer = notificationCenter.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.commitPendingRelaunchOnTerminate()
            }
        }
        self.localeObserverBox.observer = NotificationCenter.default.addObserver(
            forName: ModaLocale.changedNotification,
            object: locale,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.refreshUserAgent()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.refreshUserAgent()
                }
            }
        }
        self.activeObserverBox.observer = notificationCenter.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [activityTracker] _ in
            activityTracker.recordWindowInteraction()
        }
    }

    internal var configuredUserAgentString: String? {
        updater?.userAgentString
    }

    internal var configuredSendsSystemProfile: Bool? {
        updater?.sendsSystemProfile
    }

    internal func refreshUserAgent() {
        updater?.userAgentString = ModaUpdateUserAgent.makeSparkleUserAgent(
            bundle: bundle,
            locale: locale
        )
    }

    internal func makeUpdater() -> SPUUpdater {
        let updater = SPUUpdater(
            hostBundle: bundle,
            applicationBundle: bundle,
            userDriver: self,
            delegate: self
        )
        updater.sendsSystemProfile = false
        updater.userAgentString = ModaUpdateUserAgent.makeSparkleUserAgent(
            bundle: bundle,
            locale: locale
        )
        return updater
    }

    public func start() {
        _ = handlePendingUpdateRelaunchIfNeeded()
        guard updater == nil, bundle.bundleURL.pathExtension == "app" else { return }
        let configIssues = ModaUpdateConfigurationValidator.validateStartup(infoDictionary: bundle.infoDictionary)
        if !configIssues.isEmpty {
            let summary = configIssues.map(\.description).joined(separator: "; ")
            let message = ModaUpdateLocalization.format("更新配置缺失或无效：%@", in: locale, summary)
            canCheck = false
            if phase != .failed(message) {
                phase = .failed(message)
                onEvent?(.startFailed(message))
            }
            return
        }
        let updater = makeUpdater()
        do {
            try updater.start()
            self.updater = updater
            if case .failed = phase {
                phase = .idle
            }
            updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
            updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
            updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)
            onEvent?(.started)
        } catch {
            canCheck = false
            let message = error.localizedDescription
            phase = .failed(message)
            onEvent?(.startFailed(message))
        }
    }

    public func check() {
        guard let updater, updater.canCheckForUpdates, choice == nil, cancellation == nil else { return }
        activityTracker.recordInteraction()
        blocker = nil
        updater.checkForUpdates()
    }

    public func setAutomatic(_ value: Bool) {
        automatic = value
        updater?.automaticallyChecksForUpdates = value
    }

    /// Triggers downloading an `.available` update (marking it to chain into installation once ready)
    /// or installs and relaunches a `.ready` update immediately.
    public func install() {
        guard let choice else { return }
        if let reason = updateBlocker?() {
            blocker = reason
            onEvent?(.blocked(reason))
            return
        }
        if operationLease == nil, let operationLock {
            do {
                let lease = try operationLock.acquire(owner: updateOwner)
                operationLease = lease
                operationLockForLease = operationLock
            } catch ModaUpdateOperationLockError.cannotCreateLock {
                let reason = ModaUpdateLocalization.localized("无法创建更新锁，请检查权限后重试", in: locale)
                blocker = reason
                onEvent?(.blocked(reason))
                return
            } catch {
                let reason = ModaUpdateLocalization.localized("另一个更新操作正在进行", in: locale)
                blocker = reason
                onEvent?(.blocked(reason))
                return
            }
        }
        blocker = nil
        self.choice = nil

        if case .available = phase {
            autoInstallAfterManualClick = true
            phase = .downloading
            choice(.install)
            return
        }

        autoInstallAfterManualClick = false
        phase = .installing
        onEvent?(.installing)
        choice(.install)
    }

    public func downloadAndInstall() {
        install()
    }

    /// Retries sending Sparkle's quit event when application termination was delayed or cancelled
    /// during `.installing`. Respects `updateBlocker` before retrying.
    public func retryTermination() {
        guard let handler = retryTerminationHandler else { return }
        if let reason = updateBlocker?() {
            blocker = reason
            onEvent?(.blocked(reason))
            return
        }
        blocker = nil
        handler()
    }

    public func cancel() {
        guard phase != .installing else { return }
        let cancelAction = cancellation
        let reply = choice
        dismissUpdateInstallation()
        releaseOperationLease()
        cancelAction?()
        reply?(.dismiss)
    }

    // MARK: - SPUUpdaterDelegate

    public func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if let stale = pendingPulseSnapshot {
            activityTracker.cancelPulse(stale)
            pendingPulseSnapshot = nil
        }
        refreshUserAgent()
        let snapshot = activityTracker.preparePulse()
        pendingPulseSnapshot = snapshot
        updater.httpHeaders = [ModaPulseSnapshot.headerName: snapshot.headerValue]
    }

    public func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        handleAppcastLoaded(on: updater)
    }

    internal func handleAppcastLoaded(on updater: SPUUpdater) {
        if let snapshot = pendingPulseSnapshot {
            activityTracker.commitPulse(snapshot)
            pendingPulseSnapshot = nil
        }
        updater.httpHeaders = nil
    }

    public func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if let snapshot = pendingPulseSnapshot {
            activityTracker.cancelPulse(snapshot)
            pendingPulseSnapshot = nil
        }
        updater.httpHeaders = nil
    }

    public func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        guard let channels = allowedChannelsProvider?() else { return [] }
        return Set(channels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    public func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        // Sparkle invokes this after installation is already underway; returning `false` does NOT
        // cancel installation—it installs, terminates the app, and suppresses relaunch.
        // Update blockers are enforced earlier in `install()` before invoking `choice(.install)`.
        true
    }

    public func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        prepareForRelaunch()
    }

    internal func prepareForRelaunch() {
        // Defer lock release and relaunch markers until NSApplication.willTerminateNotification
        // confirms irreversible termination; if applicationShouldTerminate cancels exit, the
        // running process keeps its single-instance lock and leaves no stale relaunch markers.
        isRelaunchPending = true
    }

    internal func commitPendingRelaunchOnTerminate(now: Date = Date()) {
        guard isRelaunchPending else { return }
        isRelaunchPending = false
        AppLaunch.markPendingRelaunch(defaults: defaults, now: now)
        defaults.set(now.timeIntervalSince1970, forKey: Self.pendingUpdateRelaunchTimestampKey)
        defaults.set(version, forKey: Self.pendingUpdateRelaunchVersionKey)
    }

    private func clearPendingRelaunchState() {
        isRelaunchPending = false
        if defaults.object(forKey: Self.pendingUpdateRelaunchTimestampKey) != nil {
            defaults.removeObject(forKey: Self.pendingUpdateRelaunchTimestampKey)
        }
        if defaults.object(forKey: Self.pendingUpdateRelaunchVersionKey) != nil {
            defaults.removeObject(forKey: Self.pendingUpdateRelaunchVersionKey)
        }
        if defaults.object(forKey: AppLaunch.pendingRelaunchTimestampKey) != nil {
            defaults.removeObject(forKey: AppLaunch.pendingRelaunchTimestampKey)
        }
    }

    @discardableResult
    internal func handlePendingUpdateRelaunchIfNeeded(
        now: Date = Date(),
        scheduleReopen: Bool = true
    ) -> Bool {
        guard !hasCheckedPendingRelaunch else { return false }
        hasCheckedPendingRelaunch = true

        let timestamp = defaults.double(forKey: Self.pendingUpdateRelaunchTimestampKey)
        let previousVersion = defaults.string(forKey: Self.pendingUpdateRelaunchVersionKey)
        if defaults.object(forKey: Self.pendingUpdateRelaunchTimestampKey) != nil {
            defaults.removeObject(forKey: Self.pendingUpdateRelaunchTimestampKey)
        }
        if defaults.object(forKey: Self.pendingUpdateRelaunchVersionKey) != nil {
            defaults.removeObject(forKey: Self.pendingUpdateRelaunchVersionKey)
        }

        guard timestamp > 0 else { return false }
        let age = now.timeIntervalSince1970 - timestamp
        guard age >= -5 && age <= Self.defaultUpdateRelaunchTTL else { return false }

        didRelaunchAfterUpdate = true
        relaunchedFromVersion = previousVersion
        NotificationCenter.default.post(name: Self.didRelaunchAfterUpdateNotification, object: self)

        if scheduleReopen {
            DispatchQueue.main.async { [weak self] in
                self?.performPostUpdateReopen()
            }
        }
        return true
    }

    internal static func hasVisibleInteractiveWindow(
        windows: [NSWindow],
        activeCoordinatorCount: Int
    ) -> Bool {
        if activeCoordinatorCount > 0 {
            return true
        }
        let interactiveLevels: Set<NSWindow.Level> = [.normal, .floating, .modalPanel]
        return windows.contains { window in
            window.isVisible
                && !window.isMiniaturized
                && interactiveLevels.contains(window.level)
                && window.canBecomeKey
        }
    }

    internal func performPostUpdateReopen() {
        if let onRelaunchedAfterUpdate {
            onRelaunchedAfterUpdate()
            return
        }
        guard reopenWindowAfterUpdate else { return }
        if let reopenAfterUpdateExecutor {
            reopenAfterUpdateExecutor()
            return
        }
        guard let app = NSApp else { return }
        let hasVisibleWindow = Self.hasVisibleInteractiveWindow(
            windows: app.windows,
            activeCoordinatorCount: WindowActivationCoordinator.shared.activeWindowCount
        )
        let shouldActivate: Bool
        if hasVisibleWindow {
            shouldActivate = true
        } else {
            shouldActivate = app.delegate?.applicationShouldHandleReopen?(app, hasVisibleWindows: false) ?? false
        }
        if shouldActivate {
            app.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - SPUUserDriver

    public func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        let enableAutomatic = automatic
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: enableAutomatic, sendSystemProfile: false))
    }

    public func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        blocker = nil
        autoInstallAfterManualClick = false
        phase = .checking
        onEvent?(.checkStarted)
    }

    public func showUpdateFound(
        with item: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        applyFoundUpdate(
            version: item.displayVersionString,
            descriptionHTML: item.itemDescription,
            isInformationOnly: item.isInformationOnlyUpdate,
            isReadyToInstall: state.stage == .installing,
            reply: reply
        )
    }

    internal func applyFoundUpdate(
        version: String,
        descriptionHTML: String? = nil,
        isInformationOnly: Bool = false,
        isReadyToInstall: Bool = false,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        cancellation = nil
        blocker = nil
        autoInstallAfterManualClick = false
        guard !isInformationOnly else {
            pendingVersion = nil
            clearReleaseNotes()
            let message = ModaUpdateLocalization.localized("请前往 GitHub 发布页查看此版本。", in: locale)
            phase = .failed(message)
            onEvent?(.error(message))
            reply(.dismiss)
            return
        }
        choice = reply
        pendingVersion = version
        if let descriptionHTML, !descriptionHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            applyReleaseNotes(rawHTML: descriptionHTML)
        } else {
            clearReleaseNotes()
        }
        if isReadyToInstall {
            phase = .ready
            onEvent?(.readyToInstall)
        } else {
            phase = .available(version)
            onEvent?(.updateAvailable(version))
        }
    }

    public func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        applyDownloadedReleaseNotes(
            data: downloadData.data,
            textEncodingName: downloadData.textEncodingName,
            mimeType: downloadData.mimeType
        )
    }

    internal func applyDownloadedReleaseNotes(
        data: Data,
        textEncodingName: String?,
        mimeType: String?
    ) {
        let encoding = Self.stringEncoding(fromIANAName: textEncodingName) ?? .utf8
        let rawText = String(data: data, encoding: encoding)
            ?? String(decoding: data, as: UTF8.self)
        let mime = mimeType?.lowercased() ?? ""
        let looksHTML = mime.contains("html") || (rawText.contains("<") && rawText.contains(">"))
        if looksHTML {
            applyReleaseNotes(rawHTML: rawText)
        } else {
            releaseNotesHTML = nil
            scheduleReleaseNotesSummary(html: nil, plainText: rawText)
        }
    }

    public func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    public func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        releaseOperationLease()
        cancellation = nil
        choice = nil
        retryTerminationHandler = nil
        canRetryTermination = false
        isRelaunchPending = false
        autoInstallAfterManualClick = false
        pendingVersion = nil
        clearReleaseNotes()
        let info = (error as NSError).userInfo
        let code = info[SPUNoUpdateFoundReasonKey] as? Int32
        switch code.flatMap(SPUNoUpdateFoundReason.init(rawValue:)) {
        case .onLatestVersion, .onNewerThanLatestVersion:
            phase = .current
            onEvent?(.upToDate)
        default:
            let message = (error as NSError).localizedRecoverySuggestion ?? error.localizedDescription
            phase = .failed(message)
            onEvent?(.error(message))
        }
        acknowledgement()
    }

    public func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        releaseOperationLease()
        cancellation = nil
        choice = nil
        retryTerminationHandler = nil
        canRetryTermination = false
        autoInstallAfterManualClick = false
        clearPendingRelaunchState()
        let message = error.localizedDescription
        phase = .failed(message)
        onEvent?(.error(message))
        acknowledgement()
    }

    public func showDownloadInitiated(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        expected = 0
        received = 0
        resetPublishedProgress()
        phase = .downloading
        onEvent?(.downloadStarted)
    }

    public func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        expected = length
    }

    public func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        if expected > 0 {
            publishProgress(min(1, Double(received) / Double(expected)))
        }
    }

    public func showDownloadDidStartExtractingUpdate() {
        cancellation = nil
        resetPublishedProgress()
        phase = .extracting
        onEvent?(.extracting)
    }

    public func showExtractionReceivedProgress(_ progress: Double) {
        publishProgress(progress)
    }

    public func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        resetPublishedProgress()
        choice = reply
        phase = .ready
        onEvent?(.readyToInstall)

        // Never force-install/relaunch silently after a background download.
        // Only chain into install() when the user explicitly clicked Update/Install in this session.
        if autoInstallAfterManualClick {
            autoInstallAfterManualClick = false
            install()
        }
    }

    public func showInstallingUpdate(
        withApplicationTerminated terminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        retryTerminationHandler = terminated ? nil : retryTerminatingApplication
        canRetryTermination = !terminated
        phase = .installing
    }

    public func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        releaseOperationLease()
        autoInstallAfterManualClick = false
        retryTerminationHandler = nil
        canRetryTermination = false
        isRelaunchPending = false
        pendingVersion = nil
        clearReleaseNotes()
        phase = .installed
        onEvent?(.installed)
        acknowledgement()
    }

    /// Sparkle-initiated `SPUUserDriver` teardown. Do not invoke directly from user UI during
    /// `.installing`; only Sparkle may dismiss an armed installation once `choice(.install)` is sent.
    public func dismissUpdateInstallation() {
        let wasRetryableTermination = (phase == .installing && canRetryTermination)
        choice = nil
        cancellation = nil
        retryTerminationHandler = nil
        canRetryTermination = false
        resetPublishedProgress()
        blocker = nil
        autoInstallAfterManualClick = false
        clearPendingRelaunchState()
        switch phase {
        case .installing:
            guard wasRetryableTermination else {
                // Sparkle has already accepted the install request and termination is underway.
                // Keep its lock until Sparkle reports completion or failure.
                return
            }
            releaseOperationLease()
            pendingVersion = nil
            clearReleaseNotes()
            phase = .idle
        case .current, .failed, .installed:
            releaseOperationLease()
            break
        default:
            releaseOperationLease()
            pendingVersion = nil
            clearReleaseNotes()
            phase = .idle
        }
    }

    private func releaseOperationLease() {
        guard let operationLease else { return }
        try? operationLockForLease?.release(operationLease)
        self.operationLease = nil
        self.operationLockForLease = nil
    }

    internal func applyReleaseNotes(rawHTML: String?) {
        releaseNotesHTML = rawHTML
        scheduleReleaseNotesSummary(html: rawHTML, plainText: nil)
    }

    private func clearReleaseNotes() {
        releaseNotesHTML = nil
        scheduleReleaseNotesSummary(html: nil, plainText: nil)
    }

    private func scheduleReleaseNotesSummary(html: String?, plainText: String?) {
        releaseNotesSummaryGeneration += 1
        let generation = releaseNotesSummaryGeneration
        let trimmedHTML = html?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedPlain = plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedHTML.isEmpty || !trimmedPlain.isEmpty else {
            releaseNotesSummary = nil
            return
        }
        releaseNotesSummary = nil
        Task.detached(priority: .utility) {
            let summary: String?
            if !trimmedHTML.isEmpty {
                summary = UpdateReleaseNotesSummarizer.summarize(html: html)
            } else {
                summary = UpdateReleaseNotesSummarizer.summarize(plainText: plainText)
            }
            await MainActor.run { [weak self] in
                guard let self, self.releaseNotesSummaryGeneration == generation else { return }
                self.releaseNotesSummary = summary
            }
        }
    }

    private func resetPublishedProgress() {
        progress = nil
        lastPublishedProgress = nil
        lastProgressPublishAt = nil
    }

    private func publishProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        let now = progressClock()
        let isInitial = lastPublishedProgress == nil
        let isBoundary = clamped <= 0 || clamped >= 1
        if !isInitial && !isBoundary, let lastPublishedProgress {
            let delta = abs(clamped - lastPublishedProgress)
            let elapsed = lastProgressPublishAt.map { now.timeIntervalSince($0) } ?? .infinity
            if delta < Self.progressPublishMinimumDelta && elapsed < Self.progressPublishMinimumInterval {
                return
            }
        }
        if progress != clamped {
            progress = clamped
        }
        lastPublishedProgress = clamped
        lastProgressPublishAt = now
    }

    // MARK: - Release Notes Sanitization & Summary

    public static func summarizeReleaseNotes(
        html: String?,
        maxLines: Int = 6,
        maxCharacters: Int = 420
    ) -> String? {
        UpdateReleaseNotesSummarizer.summarize(html: html, maxLines: maxLines, maxCharacters: maxCharacters)
    }

    public static func summarizeReleaseNotes(
        plainText: String?,
        maxLines: Int = 6,
        maxCharacters: Int = 420
    ) -> String? {
        UpdateReleaseNotesSummarizer.summarize(plainText: plainText, maxLines: maxLines, maxCharacters: maxCharacters)
    }

    private static func stringEncoding(fromIANAName name: String?) -> String.Encoding? {
        guard let name, !name.isEmpty else { return nil }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        let rawEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String.Encoding(rawValue: rawEncoding)
    }
}

/// HTML/plain-text release-notes summarizer that can run off the main actor.
enum UpdateReleaseNotesSummarizer {
    private static let htmlCommentRegex = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->"#,
        options: []
    )
    private static let ignoredBlockRegex = try! NSRegularExpression(
        pattern: #"<(script|style|head|title)\b[^>]*>[\s\S]*?</\1\s*>"#,
        options: [.caseInsensitive]
    )
    private static let listItemOpenRegex = try! NSRegularExpression(
        pattern: #"<li\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let blockBreakRegex = try! NSRegularExpression(
        pattern: #"(?:<br\s*/?>|</(?:p|div|li|h[1-6]|tr|ul|ol|blockquote)>)"#,
        options: [.caseInsensitive]
    )
    private static let htmlTagRegex = try! NSRegularExpression(
        pattern: #"<[^>]+>"#,
        options: []
    )
    private static let numericEntityRegex = try! NSRegularExpression(
        pattern: #"&#(?:x([0-9a-fA-F]+)|([0-9]+));"#,
        options: []
    )
    private static let inlineSpacesRegex = try! NSRegularExpression(
        pattern: #"[ \t\u00A0]+"#,
        options: []
    )

    static func summarize(
        html: String?,
        maxLines: Int = 6,
        maxCharacters: Int = 420
    ) -> String? {
        guard let html, !html.isEmpty else { return nil }
        var text = html
        text = htmlCommentRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: ""
        )
        text = ignoredBlockRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: ""
        )
        text = listItemOpenRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: "\n• "
        )
        text = blockBreakRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: "\n"
        )
        text = htmlTagRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: ""
        )
        text = decodeHTMLEntities(text)
        return summarize(plainText: text, maxLines: maxLines, maxCharacters: maxCharacters)
    }

    static func summarize(
        plainText: String?,
        maxLines: Int = 6,
        maxCharacters: Int = 420
    ) -> String? {
        guard let plainText, !plainText.isEmpty else { return nil }
        let normalized = plainText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var cleanedLines: [String] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineString = String(rawLine)
            let collapsed = inlineSpacesRegex.stringByReplacingMatches(
                in: lineString,
                range: NSRange(lineString.startIndex..., in: lineString),
                withTemplate: " "
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !collapsed.isEmpty && collapsed != "•" {
                cleanedLines.append(collapsed)
            }
        }

        guard !cleanedLines.isEmpty else { return nil }

        let effectiveMaxLines = max(1, maxLines)
        var truncated = cleanedLines.count > effectiveMaxLines
        var joined = cleanedLines.prefix(effectiveMaxLines).joined(separator: "\n")

        if maxCharacters > 0, joined.count > maxCharacters {
            joined = String(joined.prefix(maxCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
            truncated = true
        }

        if truncated && !joined.hasSuffix("…") {
            joined += "…"
        }
        return joined
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")

        let nsText = result as NSString
        let matches = numericEntityRegex.matches(in: result, range: NSRange(location: 0, length: nsText.length))
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result) else { continue }
            let codePoint: UInt32?
            if match.range(at: 1).location != NSNotFound,
               let hexRange = Range(match.range(at: 1), in: result) {
                codePoint = UInt32(result[hexRange], radix: 16)
            } else if match.range(at: 2).location != NSNotFound,
                      let decRange = Range(match.range(at: 2), in: result) {
                codePoint = UInt32(result[decRange], radix: 10)
            } else {
                codePoint = nil
            }
            if let codePoint, let scalar = UnicodeScalar(codePoint) {
                result.replaceSubrange(fullRange, with: String(scalar))
            }
        }

        // Decode &amp; last so double-escaped entities like &amp;lt;tag&amp;gt; are never decoded twice.
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }
}
