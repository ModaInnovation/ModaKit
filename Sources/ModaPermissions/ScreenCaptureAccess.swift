import AppKit
import CoreGraphics
import Foundation
import ModaAppCore

public enum ScreenCaptureAccess: Sendable {
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!

    public static func preflight() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func request() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @MainActor
    @discardableResult
    public static func openSettings(
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        opener(settingsURL)
    }

    @MainActor
    @discardableResult
    public static func requestOrOpenSettings(
        preflight: () -> Bool = preflight,
        request: () -> Bool = request,
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        if preflight() || request() {
            return true
        }
        _ = openSettings(opener: opener)
        return false
    }

    public static func paneTitle(in locale: ModaLocale = .shared) -> String {
        ModaPermissionsLocalization.localized("录屏与系统录音", in: locale)
    }

    public static func shortPath(in locale: ModaLocale = .shared) -> String {
        let privacy = ModaPermissionsLocalization.localized(AccessPane.current.privacySettingsTitle, in: locale)
        let pane = paneTitle(in: locale)
        return ModaPermissionsLocalization.format("%@ → %@", in: locale, privacy, pane)
    }

    public static func guidance(appName: String, locale: ModaLocale = .shared) -> String {
        let path = shortPath(in: locale)
        return ModaPermissionsLocalization.format(
            "在「%@」中打开 %@，按系统提示重新打开应用。",
            in: locale,
            path,
            appName
        )
    }
}
