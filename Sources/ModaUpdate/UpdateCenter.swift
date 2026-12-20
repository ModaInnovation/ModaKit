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
    case willRelaunch
    case relaunchedAfterUpdate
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

    public static let didRelaunchAfterUpdateNotification = Notification.Name("ModaKit.didRelaunchAfterUpdate")
    internal static let pendingUpdateRelaunchTimestampKey = "ModaKit.UpdateCenter.pendingRelaunchTimestamp"
    internal static let pendingUpdateRelaunchVersionKey = "ModaKit.UpdateCenter.pendingRelaunchVersion"
    public static let defaultUpdateRelaunchTTL: TimeInterval = 120

    private let bundle: Bundle
    private let defaults: UserDefaults
    private var updater: SPUUpdater?
    private var cancellation: (() -> Void)?
    private var choice: ((SPUUserUpdateChoice) -> Void)?
    private var retryTermination: (() -> Void)?
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    private var pendingVersion: String?
    private var hasCheckedPendingRelaunch = false
    internal private(set) var autoInstallAfterManualClick = false
    internal var reopenAfterUpdateExecutor: (() -> Void)?

    public var defaultAutomaticChecks: Bool
    public var updateBlocker: (() -> String?)? = nil
    public var onEvent: ((UpdateEvent) -> Void)? = nil
    /// When `true` (default), automatically reopens the app's main/settings window via
    /// `NSApplicationDelegate.applicationShouldHandleReopen(_:hasVisibleWindows:)` after a
    /// Sparkle update relaunch if no regular window is already visible (critical for `.accessory` menu bar apps).
    public var reopenWindowAfterUpdate: Bool = true
    /// Optional custom callback invoked on the main actor when this launch immediately follows
    /// a Sparkle update relaunch. Overrides the default `applicationShouldHandleReopen` dispatch.
    public var onRelaunchedAfterUpdate: (() -> Void)? = nil

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var progress: Double?
    @Published public private(set) var blocker: String?
    @Published public private(set) var canCheck = false
    @Published public private(set) var lastCheck: Date?
    @Published public private(set) var automatic: Bool
    @Published public private(set) var releaseNotesHTML: String?
    @Published public private(set) var releaseNotesSummary: String?
    @Published public private(set) var didRelaunchAfterUpdate = false
    public private(set) var relaunchedFromVersion: String?

    public var version: String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? ModaUpdateLocalization.localized("开发版")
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

    public init(
        bundle: Bundle = .main,
        defaultAutomaticChecks: Bool = true,
        defaults: UserDefaults = .standard
    ) {
        ModaUpdateLocalization.register()
        self.bundle = bundle
        self.defaultAutomaticChecks = defaultAutomaticChecks
        self.defaults = defaults
        self.automatic = defaultAutomaticChecks
        super.init()
    }

    public func start() {
        _ = handlePendingUpdateRelaunchIfNeeded()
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

    public func cancel() {
        let cancelAction = cancellation
        let reply = choice
        dismissUpdateInstallation()
        cancelAction?()
        reply?(.dismiss)
    }

    // MARK: - SPUUpdaterDelegate

    public func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        // Sparkle invokes this after installation is already underway; returning `false` does NOT
        // cancel installation—it installs, terminates the app, and suppresses relaunch.
        // Update blockers are enforced earlier in `install()` before invoking `choice(.install)`.
        true
    }

    public func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        prepareForRelaunch()
    }

    internal func prepareForRelaunch(now: Date = Date()) {
        AppLaunch.markPendingRelaunch(defaults: defaults, now: now)
        AppLaunch.releaseAllLocks()
        defaults.set(now.timeIntervalSince1970, forKey: Self.pendingUpdateRelaunchTimestampKey)
        defaults.set(version, forKey: Self.pendingUpdateRelaunchVersionKey)
        onEvent?(.willRelaunch)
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
        onEvent?(.relaunchedAfterUpdate)
        NotificationCenter.default.post(name: Self.didRelaunchAfterUpdateNotification, object: self)

        if scheduleReopen {
            DispatchQueue.main.async { [weak self] in
                self?.performPostUpdateReopen()
            }
        }
        return true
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
        let hasVisibleNormalWindow = app.windows.contains { window in
            window.isVisible && !window.isMiniaturized && window.level == .normal && window.canBecomeMain
        }
        if !hasVisibleNormalWindow {
            _ = app.delegate?.applicationShouldHandleReopen?(app, hasVisibleWindows: false)
        }
        app.activate(ignoringOtherApps: true)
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
            let message = ModaUpdateLocalization.localized("请前往 GitHub 发布页查看此版本。")
            phase = .failed(message)
            onEvent?(.error(message))
            reply(.dismiss)
            return
        }
        choice = reply
        pendingVersion = version
        if let descriptionHTML, !descriptionHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            applyReleaseNotes(rawHTML: descriptionHTML)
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
            releaseNotesSummary = Self.summarizeReleaseNotes(plainText: rawText)
        }
    }

    public func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    public func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        cancellation = nil
        choice = nil
        autoInstallAfterManualClick = false
        pendingVersion = nil
        releaseNotesHTML = nil
        releaseNotesSummary = nil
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
        cancellation = nil
        choice = nil
        autoInstallAfterManualClick = false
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
        retryTermination = terminated ? nil : retryTerminatingApplication
        phase = .installing
    }

    public func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        autoInstallAfterManualClick = false
        retryTermination = nil
        pendingVersion = nil
        releaseNotesHTML = nil
        releaseNotesSummary = nil
        phase = .installed
        onEvent?(.installed)
        acknowledgement()
    }

    public func dismissUpdateInstallation() {
        choice = nil
        cancellation = nil
        retryTermination = nil
        progress = nil
        blocker = nil
        autoInstallAfterManualClick = false
        switch phase {
        case .current, .failed, .installed:
            break
        default:
            pendingVersion = nil
            releaseNotesHTML = nil
            releaseNotesSummary = nil
            phase = .idle
        }
    }

    internal func applyReleaseNotes(rawHTML: String?) {
        releaseNotesHTML = rawHTML
        releaseNotesSummary = Self.summarizeReleaseNotes(html: rawHTML)
    }

    // MARK: - Release Notes Sanitization & Summary

    private static let scriptOrStyleRegex = try! NSRegularExpression(
        pattern: #"<(script|style)\b[^>]*>[\s\S]*?</\1>"#,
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

    public static func summarizeReleaseNotes(
        html: String?,
        maxLines: Int = 6,
        maxCharacters: Int = 420
    ) -> String? {
        guard let html, !html.isEmpty else { return nil }
        var text = html
        text = scriptOrStyleRegex.stringByReplacingMatches(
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
        return summarizeReleaseNotes(plainText: text, maxLines: maxLines, maxCharacters: maxCharacters)
    }

    public static func summarizeReleaseNotes(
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

    private static func stringEncoding(fromIANAName name: String?) -> String.Encoding? {
        guard let name, !name.isEmpty else { return nil }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        let rawEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String.Encoding(rawValue: rawEncoding)
    }
}
