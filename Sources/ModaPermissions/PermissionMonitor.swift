import AppKit
import CoreGraphics
import Darwin
import Foundation
import ModaAppCore
import Observation
import os
import UserNotifications

public enum ModaPermissionKind: String, CaseIterable, Hashable, Sendable, Identifiable {
    case accessibility
    case screenCapture
    case postEvent
    case inputMonitoring
    case notifications
    case fullDiskAccess

    public static let notificationsSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
    public static let fullDiskAccessSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    internal static let notificationRefreshMinimumInterval: TimeInterval = 1.0
    private static let notificationCache = OSAllocatedUnfairLock<(status: ModaPermissionStatus, auth: UNAuthorizationStatus?)>(initialState: (.unknown, nil))
    private struct NotificationStatusObserver: @unchecked Sendable {
        let handler: @MainActor () -> Void
    }

    private static let notificationObservers = OSAllocatedUnfairLock<[UUID: NotificationStatusObserver]>(initialState: [:])
    private static let notificationRefreshState = OSAllocatedUnfairLock<NotificationRefreshState>(initialState: NotificationRefreshState())
    private static let notificationTestingOverrides = OSAllocatedUnfairLock<NotificationTestingOverrides>(initialState: NotificationTestingOverrides())
    private static var isBundledApp: Bool {
        if notificationTestingOverrides.withLock({ $0.treatAsBundledApp }) { return true }
        return Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private struct NotificationRefreshState: Sendable {
        var inFlight = false
        var lastStartedAt: Date?
        var requestCount = 0
    }

    private struct NotificationTestingOverrides: @unchecked Sendable {
        var treatAsBundledApp = false
        var fetcher: @Sendable (@escaping @Sendable (UNAuthorizationStatus) -> Void) -> Void = { completion in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                completion(settings.authorizationStatus)
            }
        }
        var minimumInterval: TimeInterval = ModaPermissionKind.notificationRefreshMinimumInterval
    }

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screenCapture: "rectangle.dashed.badge.record"
        case .postEvent: "keyboard"
        case .inputMonitoring: "eye"
        case .notifications: "bell.badge"
        case .fullDiskAccess: "internaldrive"
        }
    }

    public var settingsURL: URL {
        switch self {
        case .accessibility: AccessPane.current.settingsURL
        case .screenCapture: ScreenCaptureAccess.settingsURL
        case .postEvent: PostEventAccess.accessibilitySettingsURL
        case .inputMonitoring: PostEventAccess.inputMonitoringSettingsURL
        case .notifications: Self.notificationsSettingsURL
        case .fullDiskAccess: Self.fullDiskAccessSettingsURL
        }
    }

    public func title(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .accessibility:
            return AccessPane.current.title(in: locale)
        case .screenCapture:
            return ScreenCaptureAccess.paneTitle(in: locale)
        case .postEvent:
            return ModaPermissionsLocalization.localized("键盘事件发送", in: locale)
        case .inputMonitoring:
            return ModaPermissionsLocalization.localized("输入监控", in: locale)
        case .notifications:
            return ModaPermissionsLocalization.localized("通知", in: locale)
        case .fullDiskAccess:
            return ModaPermissionsLocalization.localized("完全磁盘访问权限", in: locale)
        }
    }

    public func currentStatus() -> ModaPermissionStatus {
        switch self {
        case .accessibility:
            return ModaPermissionStatus(accessibility: AccessibilityAccess.current())
        case .screenCapture:
            return ModaPermissionStatus(granted: ScreenCaptureAccess.preflight())
        case .postEvent:
            return ModaPermissionStatus(granted: PostEventAccess.preflight())
        case .inputMonitoring:
            return ModaPermissionStatus(granted: CGPreflightListenEventAccess())
        case .notifications:
            guard Self.isBundledApp else { return .unknown }
            Self.refreshNotificationStatusAsync()
            return Self.notificationCache.withLock { $0.status }
        case .fullDiskAccess:
            return Self.probeFullDiskAccess()
        }
    }

    @MainActor
    @discardableResult
    public func openSettings(opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        switch self {
        case .accessibility:
            return AccessibilityAccess.openSettings(prompt: false, opener: opener)
        case .screenCapture:
            return ScreenCaptureAccess.openSettings(opener: opener)
        case .postEvent:
            return PostEventAccess.openSettings(opener: opener)
        case .inputMonitoring:
            return opener(PostEventAccess.inputMonitoringSettingsURL)
        case .notifications:
            return opener(Self.notificationsSettingsURL)
        case .fullDiskAccess:
            return opener(Self.fullDiskAccessSettingsURL)
        }
    }

    @MainActor
    @discardableResult
    public func requestAccess(opener: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        switch self {
        case .accessibility:
            if AccessibilityAccess.current() == .full {
                return true
            }
            _ = AccessibilityAccess.openSettings(prompt: false, opener: opener)
            return false
        case .screenCapture:
            return ScreenCaptureAccess.requestOrOpenSettings(opener: opener)
        case .postEvent:
            return PostEventAccess.requestOrOpenSettings(opener: opener)
        case .inputMonitoring:
            if CGPreflightListenEventAccess() || CGRequestListenEventAccess() {
                return true
            }
            _ = opener(PostEventAccess.inputMonitoringSettingsURL)
            return false
        case .notifications:
            guard Self.isBundledApp else { _ = opener(Self.notificationsSettingsURL); return false }
            let cached = Self.notificationCache.withLock { $0 }
            if cached.status == .granted { return true }
            if let auth = cached.auth {
                if auth == .notDetermined {
                    Self.requestNotificationAuthorization()
                } else {
                    _ = opener(Self.notificationsSettingsURL)
                }
                return false
            }
            let openerBox = NotificationSettingsOpener(opener)
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let auth = settings.authorizationStatus
                let mapped = Self.mapNotificationStatus(auth)
                Self.updateNotificationCache(status: mapped, auth: auth)
                Task { @MainActor in
                    switch auth {
                    case .authorized, .provisional, .ephemeral: break
                    case .notDetermined: Self.requestNotificationAuthorization()
                    case .denied: _ = openerBox.opener(Self.notificationsSettingsURL)
                    @unknown default: _ = openerBox.opener(Self.notificationsSettingsURL)
                    }
                }
            }
            return false
        case .fullDiskAccess:
            if Self.probeFullDiskAccess() == .granted { return true }
            _ = opener(Self.fullDiskAccessSettingsURL); return false
        }
    }

    internal static func addNotificationStatusObserver(_ handler: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        let observer = NotificationStatusObserver(handler: handler)
        notificationObservers.withLock { $0[id] = observer }
        return id
    }

    internal static func removeNotificationStatusObserver(_ id: UUID) {
        notificationObservers.withLock { _ = $0.removeValue(forKey: id) }
    }

    internal static func applyNotificationStatusForTesting(_ auth: UNAuthorizationStatus) {
        updateNotificationCache(status: mapNotificationStatus(auth), auth: auth)
    }

    internal static func resetNotificationCacheForTesting() {
        notificationCache.withLock { $0 = (.unknown, nil) }
        notificationRefreshState.withLock { $0 = NotificationRefreshState() }
        notificationTestingOverrides.withLock { $0 = NotificationTestingOverrides() }
    }

    internal static func setTreatAsBundledAppForTesting(_ enabled: Bool) {
        notificationTestingOverrides.withLock { $0.treatAsBundledApp = enabled }
    }

    internal static func setNotificationSettingsFetcherForTesting(
        _ fetcher: @escaping @Sendable (@escaping @Sendable (UNAuthorizationStatus) -> Void) -> Void
    ) {
        notificationTestingOverrides.withLock { $0.fetcher = fetcher }
    }

    internal static func setNotificationRefreshMinimumIntervalForTesting(_ interval: TimeInterval) {
        notificationTestingOverrides.withLock { $0.minimumInterval = max(0, interval) }
    }

    internal static func notificationRefreshRequestCountForTesting() -> Int {
        notificationRefreshState.withLock { $0.requestCount }
    }

    private static func mapNotificationStatus(_ auth: UNAuthorizationStatus) -> ModaPermissionStatus {
        switch auth {
        case .authorized, .provisional, .ephemeral: .granted
        case .denied, .notDetermined: .denied
        @unknown default: .unknown
        }
    }

    private static func updateNotificationCache(status: ModaPermissionStatus, auth: UNAuthorizationStatus?) {
        let didChange = notificationCache.withLock { cache in
            let changed = cache.status != status
            cache = (status, auth)
            return changed
        }
        guard didChange else { return }
        let callbacks = notificationObservers.withLock { Array($0.values) }
        guard !callbacks.isEmpty else { return }
        Task { @MainActor in
            for callback in callbacks { callback.handler() }
        }
    }

    private static func requestNotificationAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            updateNotificationCache(status: granted ? .granted : .denied, auth: granted ? .authorized : .denied)
        }
    }

    private static func refreshNotificationStatusAsync() {
        let shouldStart = notificationRefreshState.withLock { state -> Bool in
            if state.inFlight { return false }
            let minimumInterval = notificationTestingOverrides.withLock { $0.minimumInterval }
            if let lastStartedAt = state.lastStartedAt,
               Date().timeIntervalSince(lastStartedAt) < minimumInterval {
                return false
            }
            state.inFlight = true
            state.lastStartedAt = Date()
            state.requestCount += 1
            return true
        }
        guard shouldStart else { return }

        let fetcher = notificationTestingOverrides.withLock { $0.fetcher }
        fetcher { auth in
            updateNotificationCache(status: mapNotificationStatus(auth), auth: auth)
            notificationRefreshState.withLock { $0.inFlight = false }
        }
    }

    private static func probeFullDiskAccess() -> ModaPermissionStatus {
        for path in [NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", "/Library/Application Support/com.apple.TCC/TCC.db"] {
            let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
            if fd >= 0 { Darwin.close(fd); return .granted }
            if errno == EPERM || errno == EACCES { return .denied }
        }
        return .unknown
    }
}

public enum ModaPermissionStatus: Equatable, Hashable, Sendable {
    case unknown
    case denied
    case limited
    case waitingForGrant
    case granted
    case needsRelaunch

    /// Backward-compatible alias for `.denied`.
    public static var notGranted: ModaPermissionStatus { .denied }

    public init(granted: Bool) {
        self = granted ? .granted : .denied
    }

    public init(accessibility: AccessibilityAccess) {
        switch accessibility {
        case .full:
            self = .granted
        case .limited:
            self = .limited
        case .basic:
            self = .denied
        }
    }

    public var isGranted: Bool {
        self == .granted
    }

    public var isWaiting: Bool {
        self == .waitingForGrant
    }

    public func defaultLabel(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .unknown:
            return ModaPermissionsLocalization.localized("检测中…", in: locale)
        case .denied:
            return ModaPermissionsLocalization.localized("需要授权", in: locale)
        case .limited:
            return ModaPermissionsLocalization.localized("仅部分 App", in: locale)
        case .waitingForGrant:
            return ModaPermissionsLocalization.localized("等待授权…", in: locale)
        case .granted:
            return ModaPermissionsLocalization.localized("已允许", in: locale)
        case .needsRelaunch:
            return ModaPermissionsLocalization.localized("需重新打开应用", in: locale)
        }
    }
}

private final class PermissionCheckerBox: @unchecked Sendable {
    let checker: (ModaPermissionKind) -> ModaPermissionStatus

    init(_ checker: @escaping (ModaPermissionKind) -> ModaPermissionStatus) {
        self.checker = checker
    }
}

private final class PermissionPollingResources {
    let notificationCenter: NotificationCenter
    let workspaceNotificationCenter: NotificationCenter
    var pollingTask: Task<Void, Never>?
    var lifecycleTask: Task<Void, Never>?
    var activeObserver: NSObjectProtocol?
    var wakeObserver: NSObjectProtocol?
    var notificationObserverID: UUID?

    init(
        notificationCenter: NotificationCenter,
        workspaceNotificationCenter: NotificationCenter
    ) {
        self.notificationCenter = notificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
    }

    func stopPollingTask() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    func stopLifecycleTask() {
        lifecycleTask?.cancel()
        lifecycleTask = nil
    }

    func tearDownAll() {
        stopPollingTask()
        stopLifecycleTask()
        if let activeObserver {
            notificationCenter.removeObserver(activeObserver)
            self.activeObserver = nil
        }
        if let wakeObserver {
            workspaceNotificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let notificationObserverID {
            ModaPermissionKind.removeNotificationStatusObserver(notificationObserverID)
            self.notificationObserverID = nil
        }
    }

    deinit {
        tearDownAll()
    }
}

@Observable
@MainActor
public final class PermissionMonitor {
    public private(set) var kinds: [ModaPermissionKind]
    public private(set) var statuses: [ModaPermissionKind: ModaPermissionStatus]
    public private(set) var pollingKinds: Set<ModaPermissionKind> = []

    public var activateAppOnGrant: Bool
    public var screenCaptureRequiresRelaunch: Bool
    @ObservationIgnored public var onGranted: ((ModaPermissionKind) -> Void)?
    @ObservationIgnored public var onNeedsRelaunch: ((ModaPermissionKind) -> Void)?
    @ObservationIgnored public var onStatusChanged: ((ModaPermissionKind, ModaPermissionStatus, ModaPermissionStatus) -> Void)?

    @ObservationIgnored private let checker: (ModaPermissionKind) -> ModaPermissionStatus
    @ObservationIgnored private let checkerBox: PermissionCheckerBox
    @ObservationIgnored private let requester: (ModaPermissionKind) -> Bool
    @ObservationIgnored private let settingsOpener: (ModaPermissionKind) -> Bool
    @ObservationIgnored private let appActivator: () -> Void
    @ObservationIgnored private let relaunchHandler: () -> Bool
    @ObservationIgnored private let resources: PermissionPollingResources

    @ObservationIgnored private var initialUngrantedKinds: Set<ModaPermissionKind> = []
    @ObservationIgnored private var pollingDeadlines: [ModaPermissionKind: Date] = [:]
    @ObservationIgnored private var pollingInterval: TimeInterval = 1.5
    @ObservationIgnored private var pollProbeInFlight = false
    @ObservationIgnored private var pollProbeGeneration = 0
    @ObservationIgnored private var lifecycleRecheckInFlight = false
    @ObservationIgnored private var lifecycleRecheckPending = false
    @ObservationIgnored private var lastLifecycleRecheckAt: Date?
    @ObservationIgnored private var lifecycleRecheckGeneration = 0

    internal static let lifecycleRecheckMinimumInterval: TimeInterval = 1.0
    private static let probeQueue = DispatchQueue(
        label: "com.modainnovation.ModaPermissions.PermissionMonitor.probe",
        qos: .utility
    )

    public var isPolling: Bool {
        !pollingKinds.isEmpty
    }

    public var allGranted: Bool {
        !kinds.isEmpty && kinds.allSatisfy { statuses[$0] == .granted }
    }

    public init<S: Sequence>(
        kinds: S,
        activateAppOnGrant: Bool = true,
        screenCaptureRequiresRelaunch: Bool = false,
        checker: ((ModaPermissionKind) -> ModaPermissionStatus)? = nil,
        requester: ((ModaPermissionKind) -> Bool)? = nil,
        settingsOpener: ((ModaPermissionKind) -> Bool)? = nil,
        appActivator: (() -> Void)? = nil,
        relaunchHandler: (() -> Bool)? = nil,
        notificationCenter: NotificationCenter = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) where S.Element == ModaPermissionKind {
        ModaPermissionsLocalization.register()
        var uniqueKinds: [ModaPermissionKind] = []
        for kind in kinds where !uniqueKinds.contains(kind) {
            uniqueKinds.append(kind)
        }
        self.kinds = uniqueKinds
        self.activateAppOnGrant = activateAppOnGrant
        self.screenCaptureRequiresRelaunch = screenCaptureRequiresRelaunch
        let resolvedChecker = checker ?? { $0.currentStatus() }
        self.checker = resolvedChecker
        self.checkerBox = PermissionCheckerBox(resolvedChecker)
        self.requester = requester ?? { $0.requestAccess() }
        self.settingsOpener = settingsOpener ?? { $0.openSettings() }
        self.appActivator = appActivator ?? { NSApp?.activate(ignoringOtherApps: true) }
        self.relaunchHandler = relaunchHandler ?? { Self.defaultRelaunchApplication() }
        self.resources = PermissionPollingResources(
            notificationCenter: notificationCenter,
            workspaceNotificationCenter: workspaceNotificationCenter
        )

        var initial: [ModaPermissionKind: ModaPermissionStatus] = [:]
        for kind in uniqueKinds {
            let status = self.checker(kind)
            initial[kind] = status
            if status != .granted {
                self.initialUngrantedKinds.insert(kind)
            }
        }
        self.statuses = initial
        installLifecycleObservers()
        if uniqueKinds.contains(.notifications) {
            installNotificationObserverIfNeeded()
        }
    }

    deinit {
        // PermissionPollingResources cleans up pollingTask and activeObserver deterministically in its deinit.
    }

    public func status(for kind: ModaPermissionKind) -> ModaPermissionStatus {
        statuses[kind] ?? .unknown
    }

    @discardableResult
    public func refresh() -> [ModaPermissionKind: ModaPermissionStatus] {
        for kind in kinds {
            _ = refresh(kind)
        }
        return statuses
    }

    @discardableResult
    public func refresh(_ kind: ModaPermissionKind) -> ModaPermissionStatus {
        applyRefresh(kind, raw: checker(kind))
    }

    @discardableResult
    private func applyRefresh(_ kind: ModaPermissionKind, raw: ModaPermissionStatus) -> ModaPermissionStatus {
        ensureTracked(kind)
        let previous = statuses[kind] ?? .unknown
        let resolved = resolveStatus(raw, for: kind, previous: previous)

        // While actively polling, stay in `.waitingForGrant` until granted, needsRelaunch, or timeout.
        if pollingKinds.contains(kind), resolved != .granted, resolved != .needsRelaunch {
            if previous != .waitingForGrant {
                statuses[kind] = .waitingForGrant
                onStatusChanged?(kind, previous, .waitingForGrant)
            }
            return .waitingForGrant
        }

        if resolved != previous {
            statuses[kind] = resolved
            onStatusChanged?(kind, previous, resolved)
        }

        let becameGranted = previous != .granted && resolved == .granted
        let becameNeedsRelaunch = previous != .needsRelaunch && resolved == .needsRelaunch
        if becameGranted || becameNeedsRelaunch {
            let wasWaiting = pollingKinds.remove(kind) != nil
            pollingDeadlines.removeValue(forKey: kind)
            if pollingKinds.isEmpty {
                tearDownPollingResources()
            }
            if becameGranted {
                onGranted?(kind)
            }
            if becameNeedsRelaunch {
                onNeedsRelaunch?(kind)
            }
            if activateAppOnGrant && (wasWaiting || previous == .denied || previous == .limited || previous == .waitingForGrant) {
                appActivator()
            }
        }

        return resolved
    }

    @discardableResult
    public func request(
        _ kind: ModaPermissionKind,
        startPolling shouldPoll: Bool = true,
        interval: TimeInterval = 1.5,
        timeout: TimeInterval = 90
    ) -> ModaPermissionStatus {
        ensureTracked(kind)
        let current = refresh(kind)
        if current == .granted || current == .needsRelaunch {
            return current
        }

        let grantedImmediately = requester(kind)
        if grantedImmediately {
            return refresh(kind)
        }

        let afterRequest = refresh(kind)
        if afterRequest == .granted || afterRequest == .needsRelaunch {
            return afterRequest
        }

        if shouldPoll {
            startPolling(for: kind, interval: interval, timeout: timeout)
        }
        return status(for: kind)
    }

    @discardableResult
    public func openSettings(
        _ kind: ModaPermissionKind,
        startPolling shouldPoll: Bool = true,
        interval: TimeInterval = 1.5,
        timeout: TimeInterval = 90
    ) -> Bool {
        ensureTracked(kind)
        let opened = settingsOpener(kind)
        let current = refresh(kind)
        if shouldPoll, current != .granted, current != .needsRelaunch {
            startPolling(for: kind, interval: interval, timeout: timeout)
        }
        return opened
    }

    public func startPolling(
        for kind: ModaPermissionKind,
        interval: TimeInterval = 1.5,
        timeout: TimeInterval = 90
    ) {
        ensureTracked(kind)
        let live = resolveStatus(checker(kind), for: kind, previous: statuses[kind] ?? .unknown)
        if live == .granted || live == .needsRelaunch {
            _ = refresh(kind)
            return
        }

        let previous = statuses[kind] ?? .unknown
        pollingKinds.insert(kind)
        pollingDeadlines[kind] = Date().addingTimeInterval(max(0.05, timeout))
        pollingInterval = max(0.02, interval)

        if previous != .waitingForGrant {
            statuses[kind] = .waitingForGrant
            onStatusChanged?(kind, previous, .waitingForGrant)
        }

        installActiveObserverIfNeeded()
        restartPollingLoop()
    }

    public func stopPolling(for kind: ModaPermissionKind? = nil) {
        if let kind {
            let removed = pollingKinds.remove(kind) != nil
            pollingDeadlines.removeValue(forKey: kind)
            if removed && statuses[kind] == .waitingForGrant {
                let live = resolveStatus(checker(kind), for: kind, previous: .waitingForGrant)
                statuses[kind] = live
                onStatusChanged?(kind, .waitingForGrant, live)
            }
            if pollingKinds.isEmpty {
                tearDownPollingResources()
            }
            return
        }

        let active = pollingKinds
        pollingKinds.removeAll()
        pollingDeadlines.removeAll()
        tearDownPollingResources()

        for item in active where statuses[item] == .waitingForGrant {
            let live = resolveStatus(checker(item), for: item, previous: .waitingForGrant)
            statuses[item] = live
            onStatusChanged?(item, .waitingForGrant, live)
        }
    }

    public func markNeedsRelaunch(_ kind: ModaPermissionKind) {
        ensureTracked(kind)
        let previous = statuses[kind] ?? .unknown
        pollingKinds.remove(kind)
        pollingDeadlines.removeValue(forKey: kind)
        if pollingKinds.isEmpty {
            tearDownPollingResources()
        }
        if previous != .needsRelaunch {
            statuses[kind] = .needsRelaunch
            onStatusChanged?(kind, previous, .needsRelaunch)
            onNeedsRelaunch?(kind)
        }
    }

    @discardableResult
    public func relaunchApplication() -> Bool {
        stopPolling()
        return relaunchHandler()
    }

    private struct PendingRelaunchRequest {
        let id: UUID, center: NotificationCenter, token: NSObjectProtocol, defaults: UserDefaults
        let bundleURL: URL, currentPID: pid_t, spawnRelaunchScript: (URL, pid_t) -> Bool
        var cancellationWorkItem: DispatchWorkItem?
    }

    private static var pendingRelaunchRequest: PendingRelaunchRequest?

    public static func defaultRelaunchApplication(
        bundleURL: URL = Bundle.main.bundleURL,
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        guard let app = NSApp else { return false }
        return defaultRelaunchApplication(bundleURL: bundleURL, currentPID: currentPID, notificationCenter: .default, defaults: .standard, spawnRelaunchScript: { spawnRelaunchProcess(bundleURL: $0, currentPID: $1) }, requestTerminate: { app.terminate(nil) })
    }

    public static func cancelPendingRelaunch() { clearPendingRelaunchObserver() }

    nonisolated public static let defaultPendingRelaunchDisarmDelay: TimeInterval = 5.0

    internal static func defaultRelaunchApplication(
        bundleURL: URL,
        currentPID: pid_t,
        notificationCenter: NotificationCenter,
        defaults: UserDefaults,
        spawnRelaunchScript: @escaping (URL, pid_t) -> Bool,
        requestTerminate: () -> Void,
        disarmDelay: TimeInterval = defaultPendingRelaunchDisarmDelay
    ) -> Bool {
        guard bundleURL.pathExtension == "app" else { return false }
        clearPendingRelaunchObserver()
        let requestID = UUID()
        let token = notificationCenter.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                guard let request = pendingRelaunchRequest, request.id == requestID else { return }
                clearPendingRelaunchObserver()
                AppLaunch.markPendingRelaunch(defaults: request.defaults)
                _ = request.spawnRelaunchScript(request.bundleURL, request.currentPID)
            }
        }
        pendingRelaunchRequest = PendingRelaunchRequest(id: requestID, center: notificationCenter, token: token, defaults: defaults, bundleURL: bundleURL, currentPID: currentPID, spawnRelaunchScript: spawnRelaunchScript, cancellationWorkItem: nil)
        requestTerminate()
        // Keep the observer alive briefly for .terminateLater async approvals; callers cancelling termination should call cancelPendingRelaunch().
        if pendingRelaunchRequest?.id == requestID {
            let workItem = DispatchWorkItem { MainActor.assumeIsolated { guard pendingRelaunchRequest?.id == requestID else { return }; clearPendingRelaunchObserver() } }
            pendingRelaunchRequest?.cancellationWorkItem = workItem
            if disarmDelay <= 0 {
                DispatchQueue.main.async(execute: workItem)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + disarmDelay, execute: workItem)
            }
        }
        return true
    }

    internal static func clearPendingRelaunchObserver() {
        guard let existing = pendingRelaunchRequest else { return }
        existing.cancellationWorkItem?.cancel()
        existing.center.removeObserver(existing.token)
        pendingRelaunchRequest = nil
    }

    private static func spawnRelaunchProcess(bundleURL: URL, currentPID: pid_t) -> Bool {
        let script = """
        i=0
        while kill -0 "$2" 2>/dev/null; do
            i=$((i + 1))
            if [ "$i" -ge 100 ]; then exit 0; fi
            sleep 0.1
        done
        /usr/bin/open -n "$1"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "_", bundleURL.path, String(currentPID)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Private

    private func ensureTracked(_ kind: ModaPermissionKind) {
        if !kinds.contains(kind) {
            kinds.append(kind)
            if statuses[kind] == nil {
                statuses[kind] = .unknown
            }
            if kind == .notifications {
                installNotificationObserverIfNeeded()
            }
        }
    }

    private func installNotificationObserverIfNeeded() {
        guard resources.notificationObserverID == nil else { return }
        resources.notificationObserverID = ModaPermissionKind.addNotificationStatusObserver { [weak self] in
            self?.refresh(.notifications)
        }
    }

    private func resolveStatus(
        _ raw: ModaPermissionStatus,
        for kind: ModaPermissionKind,
        previous: ModaPermissionStatus
    ) -> ModaPermissionStatus {
        if raw == .needsRelaunch {
            return .needsRelaunch
        }
        if kind == .screenCapture && raw == .granted && screenCaptureRequiresRelaunch {
            if previous == .needsRelaunch || initialUngrantedKinds.contains(.screenCapture) {
                return .needsRelaunch
            }
        }
        return raw
    }

    private func installLifecycleObservers() {
        installActiveObserverIfNeeded()
        guard resources.wakeObserver == nil else { return }
        resources.wakeObserver = resources.workspaceNotificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.handleWakeRecheck() } }
    }

    private func installActiveObserverIfNeeded() {
        guard resources.activeObserver == nil else { return }
        resources.activeObserver = resources.notificationCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.handleActivationRecheck() } }
    }

    private func handleActivationRecheck() {
        scheduleLifecycleRecheck(force: !pollingKinds.isEmpty)
    }

    private func handleWakeRecheck() {
        scheduleLifecycleRecheck(force: true)
    }

    private func scheduleLifecycleRecheck(force: Bool) {
        if lifecycleRecheckInFlight {
            lifecycleRecheckPending = true
            return
        }
        if !force,
           pollingKinds.isEmpty,
           let lastLifecycleRecheckAt,
           Date().timeIntervalSince(lastLifecycleRecheckAt) < Self.lifecycleRecheckMinimumInterval {
            return
        }
        startLifecycleRecheck()
    }

    private func startLifecycleRecheck() {
        lifecycleRecheckInFlight = true
        lifecycleRecheckPending = false
        lastLifecycleRecheckAt = Date()
        lifecycleRecheckGeneration += 1
        let generation = lifecycleRecheckGeneration
        let kindsToProbe = kinds
        resources.lifecycleTask = Task { [weak self] in
            guard let self else { return }
            let probed = await self.probeStatusesOffMain(kindsToProbe)
            guard self.lifecycleRecheckGeneration == generation else { return }
            self.applyLifecycleProbeResults(probed)
            self.lifecycleRecheckInFlight = false
            if self.lifecycleRecheckPending {
                self.scheduleLifecycleRecheck(force: !self.pollingKinds.isEmpty)
            }
        }
    }

    private func applyLifecycleProbeResults(_ probed: [ModaPermissionKind: ModaPermissionStatus]) {
        let polled = pollingKinds
        if !polled.isEmpty {
            applyPollResults(probed, now: Date(), kinds: Array(polled))
        }
        for kind in kinds where !polled.contains(kind) {
            if let raw = probed[kind] {
                _ = applyRefresh(kind, raw: raw)
            }
        }
    }

    private func restartPollingLoop() {
        resources.pollingTask?.cancel()
        pollProbeGeneration += 1
        pollProbeInFlight = false
        let sleepNanos = UInt64(max(0.02, pollingInterval) * 1_000_000_000)
        resources.pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: sleepNanos)
                } catch {
                    break
                }
                guard let self, !Task.isCancelled else { break }
                await self.pollTick()
                if self.pollingKinds.isEmpty {
                    break
                }
            }
        }
    }

    internal func pollTick(now: Date = Date()) async {
        guard !pollingKinds.isEmpty else {
            tearDownPollingResources()
            return
        }
        if pollProbeInFlight {
            return
        }
        pollProbeInFlight = true
        let generation = pollProbeGeneration
        let kindsToProbe = Array(pollingKinds)
        let probed = await probeStatusesOffMain(kindsToProbe)
        guard pollProbeGeneration == generation else { return }
        pollProbeInFlight = false
        applyPollResults(probed, now: now, kinds: kindsToProbe)
    }

    private func applyPollResults(
        _ probed: [ModaPermissionKind: ModaPermissionStatus],
        now: Date,
        kinds: [ModaPermissionKind]
    ) {
        guard !pollingKinds.isEmpty else {
            tearDownPollingResources()
            return
        }
        for kind in kinds where pollingKinds.contains(kind) {
            guard let raw = probed[kind] else { continue }
            let status = applyRefresh(kind, raw: raw)
            if status == .granted || status == .needsRelaunch {
                continue
            }
            if let deadline = pollingDeadlines[kind], now >= deadline {
                stopPolling(for: kind)
            }
        }
    }

    private func probeStatusesOffMain(
        _ kinds: [ModaPermissionKind]
    ) async -> [ModaPermissionKind: ModaPermissionStatus] {
        let box = checkerBox
        return await withCheckedContinuation { continuation in
            Self.probeQueue.async {
                var results: [ModaPermissionKind: ModaPermissionStatus] = [:]
                results.reserveCapacity(kinds.count)
                for kind in kinds {
                    results[kind] = box.checker(kind)
                }
                continuation.resume(returning: results)
            }
        }
    }

    private func tearDownPollingResources() {
        resources.stopPollingTask()
        pollProbeGeneration += 1
        pollProbeInFlight = false
    }
}

private struct NotificationSettingsOpener: @unchecked Sendable {
    let opener: @MainActor (URL) -> Bool

    init(_ opener: @escaping @MainActor (URL) -> Bool) {
        self.opener = opener
    }
}
