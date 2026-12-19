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
            return locale.string("需要授权", "Access needed")
        case .limited:
            return locale.string("仅部分 App", "Selected apps")
        case .full:
            return locale.string("已完整授权", "All apps")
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

    @MainActor
    @discardableResult
    public static func openSettings(
        promptScope: TargetScope? = .allApplications,
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        let access = current()
        if access != .full, let promptScope {
            if #available(macOS 27.3, *) {
                switch promptScope {
                case .allApplications:
                    _ = check(target: allApplications, prompt: true)
                case .bundleIdentifier(let bundleID):
                    if !bundleID.isEmpty, !access.permits(bundleID) {
                        _ = check(target: bundleID, prompt: true)
                    }
                }
            } else {
                let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
            }
        }
        return opener(AccessPane.current.settingsURL)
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
