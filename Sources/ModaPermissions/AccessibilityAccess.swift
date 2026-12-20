import AppKit
import ApplicationServices
import Darwin
import Foundation
import ModaAppCore

public enum AccessibilityAccess: Equatable, Hashable, Sendable {
    case basic
    case limited
    case full

    public enum TargetScope: Equatable, Sendable {
        case allApplications
        case bundleIdentifier(String)
    }

    public static let targetBundleIdentifierOptionName = "kAXTrustedCheckOptionTargetBundleIdentifier"
    public static let allApplicationsTargetName = "kAXTrustedCheckTargetAllApplications"

    public var isGranted: Bool {
        self == .full
    }

    public var title: String {
        title(in: .shared)
    }

    public func title(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .basic:
            return ModaPermissionsLocalization.localized("需要授权", in: locale)
        case .limited:
            return ModaPermissionsLocalization.localized("仅部分 App", in: locale)
        case .full:
            return ModaPermissionsLocalization.localized("已完整授权", in: locale)
        }
    }

    /// Resolves the 3-state accessibility trust model.
    /// Starting in macOS 27.3, `AXIsProcessTrusted()` can return `true` when only
    /// a single target app has been granted; `allApps` disambiguates `.limited` vs `.full`.
    public static func resolve(trusted: Bool, allApps: Bool?) -> AccessibilityAccess {
        if allApps ?? trusted {
            return .full
        }
        return trusted ? .limited : .basic
    }

    public static func resolveCurrent(
        isTrusted: () -> Bool,
        supportsPerAppTrust: Bool,
        checkAllApplications: () -> Bool?
    ) -> AccessibilityAccess {
        let trusted = isTrusted()
        guard supportsPerAppTrust else {
            return resolve(trusted: trusted, allApps: nil)
        }
        return resolve(trusted: trusted, allApps: checkAllApplications())
    }

    public static func current() -> AccessibilityAccess {
        if #available(macOS 27.3, *) {
            return resolveCurrent(
                isTrusted: { AXIsProcessTrusted() },
                supportsPerAppTrust: true,
                checkAllApplications: { check(target: allApplications, prompt: false) }
            )
        }
        return resolveCurrent(
            isTrusted: { AXIsProcessTrusted() },
            supportsPerAppTrust: false,
            checkAllApplications: { nil }
        )
    }

    public func permits(_ bundleID: String?) -> Bool {
        Self.permits(bundleID, given: self, targetChecker: { Self.check(target: $0, prompt: false) })
    }

    public static func permits(
        _ bundleID: String?,
        given access: AccessibilityAccess,
        targetChecker: ((String) -> Bool?)? = nil
    ) -> Bool {
        switch access {
        case .basic:
            return false
        case .full:
            return true
        case .limited:
            guard let bundleID, !bundleID.isEmpty else { return false }
            return targetChecker?(bundleID) ?? false
        }
    }

    /// Prompts the system Accessibility dialog without opening System Settings simultaneously.
    @MainActor
    @discardableResult
    public static func requestAccess(
        promptScope: TargetScope = .allApplications
    ) -> Bool {
        requestAccess(
            promptScope: promptScope,
            currentAccess: current,
            prompter: { triggerSystemPrompt(scope: $0, currentAccess: $1) }
        )
    }

    @MainActor
    @discardableResult
    internal static func requestAccess(
        promptScope: TargetScope = .allApplications,
        currentAccess: () -> AccessibilityAccess,
        prompter: (TargetScope, AccessibilityAccess) -> Bool
    ) -> Bool {
        let access = currentAccess()
        guard access != .full else { return true }
        return prompter(promptScope, access)
    }

    /// Opens the Accessibility pane in System Settings.
    ///
    /// `prompt` defaults to `false` to prevent the system AX permission prompt from colliding
    /// with the System Settings window. Call `requestAccess()` when you explicitly want the
    /// system prompt instead.
    @MainActor
    @discardableResult
    public static func openSettings(
        prompt: Bool = false,
        promptScope: TargetScope? = .allApplications,
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        openSettings(
            prompt: prompt,
            promptScope: promptScope,
            currentAccess: current,
            prompter: { triggerSystemPrompt(scope: $0, currentAccess: $1) },
            opener: opener
        )
    }

    @MainActor
    @discardableResult
    internal static func openSettings(
        prompt: Bool = false,
        promptScope: TargetScope? = .allApplications,
        currentAccess: () -> AccessibilityAccess,
        prompter: (TargetScope, AccessibilityAccess) -> Bool,
        opener: (URL) -> Bool
    ) -> Bool {
        if prompt, let promptScope {
            let access = currentAccess()
            if access != .full {
                _ = prompter(promptScope, access)
            }
        }
        return opener(AccessPane.current.settingsURL)
    }

    private static func triggerSystemPrompt(scope: TargetScope, currentAccess: AccessibilityAccess) -> Bool {
        if #available(macOS 27.3, *) {
            switch scope {
            case .allApplications:
                return check(target: allApplications, prompt: true) ?? false
            case .bundleIdentifier(let bundleID):
                guard !bundleID.isEmpty else { return false }
                if currentAccess.permits(bundleID) {
                    return true
                }
                return check(target: bundleID, prompt: true) ?? false
            }
        } else {
            let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            return AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        }
    }

    /// Loads a macOS 27.3+ `CFString` symbol dynamically via `dlsym` so binaries built with
    /// older SDKs can still use per-app / all-apps trust checks without hardcoding private values.
    public static func loadRuntimeCFStringSymbol(_ name: String) -> String? {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, name) else { return nil }
        return symbol.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue() as String
    }

    private static let targetKey: String? = loadRuntimeCFStringSymbol(targetBundleIdentifierOptionName)
    private static let allApplications: String? = loadRuntimeCFStringSymbol(allApplicationsTargetName)

    private static func check(target: String?, prompt: Bool = false) -> Bool? {
        guard let target, !target.isEmpty, let targetKey else { return nil }
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options: [String: Any] = [
            targetKey: target,
            promptKey: prompt,
        ]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}
