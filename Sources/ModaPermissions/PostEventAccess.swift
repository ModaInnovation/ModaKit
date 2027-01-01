import AppKit
import CoreGraphics
import Foundation
import ModaAppCore

public enum PostEventAccess: Sendable {
    public static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!
    public static let inputMonitoringSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
    )!
    public static let privacyRootSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security"
    )!

    public static func preflight() -> Bool {
        CGPreflightPostEventAccess()
    }

    @discardableResult
    public static func request() -> Bool {
        CGRequestPostEventAccess()
    }

    public static func settingsURLs(for pane: AccessPane = .current) -> [URL] {
        [
            pane.settingsURL,
            privacyRootSettingsURL,
        ]
    }

    @MainActor
    @discardableResult
    public static func openSettings(
        pane: AccessPane = .current,
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        for url in settingsURLs(for: pane) {
            if opener(url) {
                return true
            }
        }
        return false
    }

    @MainActor
    @discardableResult
    public static func requestOrOpenSettings(
        pane: AccessPane = .current,
        preflight: () -> Bool = preflight,
        request: () -> Bool = request,
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        if preflight() {
            return true
        }
        if request() || preflight() {
            return true
        }
        _ = openSettings(pane: pane, opener: opener)
        return false
    }

    public static func guidance(
        appName: String,
        pane: AccessPane = .current,
        locale: ModaLocale = .shared
    ) -> String {
        let paneTitle = pane.title(in: locale)
        switch pane {
        case .protection:
            return ModaPermissionsLocalization.format(
                "在「%@」中点「＋」添加 %@，再选「覆盖系统保护」。",
                in: locale,
                paneTitle,
                appName
            )
        case .deviceControl, .accessibility:
            return ModaPermissionsLocalization.format(
                "在「%@」中允许 %@。",
                in: locale,
                paneTitle,
                appName
            )
        }
    }
}
