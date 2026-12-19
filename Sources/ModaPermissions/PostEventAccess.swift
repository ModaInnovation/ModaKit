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
            inputMonitoringSettingsURL,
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
        let path = pane.shortPath(in: locale)
        switch pane {
        case .protection:
            return locale.string(
                "在「\(path)」中添加或允许 \(appName)，以便向原应用发送键盘事件；若仍受限，请一并检查「输入监控」。",
                "Add or allow \(appName) in \(path) so it can send keyboard events to other apps. If it remains blocked, also check Input Monitoring."
            )
        case .deviceControl:
            return locale.string(
                "在「\(path)」中允许 \(appName)，以便向原应用发送键盘事件；如未生效，请检查「输入监控」。",
                "Allow \(appName) in \(path) to send keyboard events to other apps. If needed, also check Input Monitoring."
            )
        case .accessibility:
            return locale.string(
                "在「\(path)」中开启 \(appName)，以便向原应用发送键盘事件。",
                "Enable \(appName) in \(path) to send keyboard events to other apps."
            )
        }
    }
}
