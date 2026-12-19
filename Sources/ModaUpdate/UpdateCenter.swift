import AppKit
import Combine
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
    public static let shared = UpdateCenter()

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

    private let bundle: Bundle
    private var updater: SPUUpdater?
    private var cancellation: (() -> Void)?
    private var choice: ((SPUUserUpdateChoice) -> Void)?
    private var expected: UInt64 = 0
    private var received: UInt64 = 0

    public var updateBlocker: (() -> String?)? = nil
    public var onEvent: ((UpdateEvent) -> Void)? = nil

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var progress: Double?
    @Published public private(set) var blocker: String?
    @Published public private(set) var canCheck = false
    @Published public private(set) var lastCheck: Date?
    @Published public private(set) var automatic = false

    public var version: String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? tr("开发版")
    }

    public var availableVersion: String? {
        if case .available(let version) = phase { return version }
        return nil
    }

    public init(bundle: Bundle = .main) {
        self.bundle = bundle
        super.init()
    }

    public func start() {
        guard updater == nil, bundle.bundleURL.pathExtension == "app" else { return }
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: self, delegate: self)
        do {
            try updater.start()
            self.updater = updater
            updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
            updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
            updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)
            onEvent?(.started)
        } catch {
            let message = error.localizedDescription
            phase = .failed(message)
            onEvent?(.startFailed(message))
        }
    }

    public func check() {
        guard let updater, updater.canCheckForUpdates, choice == nil, cancellation == nil else { return }
        blocker = nil
        updater.checkForUpdates()
    }

    public func setAutomatic(_ value: Bool) {
        updater?.automaticallyChecksForUpdates = value
    }

    public func install() {
        guard let choice else { return }
        if let reason = updateBlocker?() {
            blocker = reason
            onEvent?(.blocked(reason))
            return
        }
        blocker = nil
        self.choice = nil
        phase = .installing
        onEvent?(.installing)
        choice(.install)
    }

    public func cancel() {
        let cancelAction = cancellation
        let reply = choice
        dismissUpdateInstallation()
        cancelAction?()
        reply?(.dismiss)
    }

    // MARK: - SPUUpdaterDelegate

    public func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        guard let reason = updateBlocker?() else { return true }
        blocker = reason
        phase = .failed(reason)
        onEvent?(.blocked(reason))
        return false
    }

    // MARK: - SPUUserDriver

    public func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: automatic, sendSystemProfile: false))
    }

    public func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        blocker = nil
        phase = .checking
        onEvent?(.checkStarted)
    }

    public func showUpdateFound(
        with item: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        cancellation = nil
        blocker = nil
        guard !item.isInformationOnlyUpdate else {
            let message = tr("请前往 GitHub 发布页查看此版本。")
            phase = .failed(message)
            onEvent?(.error(message))
            reply(.dismiss)
            return
        }
        choice = reply
        let found = item.displayVersionString
        phase = .available(found)
        onEvent?(.updateAvailable(found))
    }

    public func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    public func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    public func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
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
        let message = error.localizedDescription
        phase = .failed(message)
        onEvent?(.error(message))
        acknowledgement()
    }

    public func showDownloadInitiated(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        expected = 0
        received = 0
        progress = nil
        phase = .downloading
        onEvent?(.downloadStarted)
    }

    public func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        expected = length
    }

    public func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        if expected > 0 {
            progress = min(1, Double(received) / Double(expected))
        }
    }

    public func showDownloadDidStartExtractingUpdate() {
        cancellation = nil
        progress = nil
        phase = .extracting
        onEvent?(.extracting)
    }

    public func showExtractionReceivedProgress(_ progress: Double) {
        self.progress = progress
    }

    public func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        progress = nil
        choice = reply
        phase = .ready
        onEvent?(.readyToInstall)
        install()
    }

    public func showInstallingUpdate(
        withApplicationTerminated terminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        phase = .installing
    }

    public func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        phase = .installed
        onEvent?(.installed)
        acknowledgement()
    }

    public func dismissUpdateInstallation() {
        choice = nil
        cancellation = nil
        progress = nil
        blocker = nil
        switch phase {
        case .current, .failed, .installed: break
        default: phase = .idle
        }
    }
}
