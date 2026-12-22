import Foundation
import ModaAppCore

public enum AccessPane: String, CaseIterable, Equatable, Hashable, Sendable {
    case accessibility = "辅助功能"
    case deviceControl = "设备控制和数据访问"
    case protection = "系统与 App 保护覆盖"

    public static var current: AccessPane {
        if #available(macOS 27.3, *) { return .protection }
        if #available(macOS 27, *) { return .deviceControl }
        return .accessibility
    }

    public static func resolve(major: Int, minor: Int = 0) -> AccessPane {
        if major > 27 || (major == 27 && minor >= 3) {
            return .protection
        }
        if major == 27 {
            return .deviceControl
        }
        return .accessibility
    }

    public static func resolve(for version: OperatingSystemVersion) -> AccessPane {
        resolve(major: version.majorVersion, minor: version.minorVersion)
    }

    public var title: String {
        title(in: .shared)
    }

    public func title(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .accessibility:
            return ModaPermissionsLocalization.localized("辅助功能", in: locale)
        case .deviceControl:
            return ModaPermissionsLocalization.localized("设备控制和数据访问", in: locale)
        case .protection:
            return ModaPermissionsLocalization.localized("系统与 App 保护覆盖", in: locale)
        }
    }

    public func shortPath(in locale: ModaLocale = .shared) -> String {
        let paneTitle = title(in: locale)
        return locale.string(
            "\(privacySettingsTitle) → \(paneTitle)",
            "Privacy & Security → \(paneTitle)"
        )
    }

    public func fullPath(in locale: ModaLocale = .shared) -> String {
        let paneTitle = title(in: locale)
        return locale.string(
            "系统设置 → \(privacySettingsTitle) → \(paneTitle)",
            "System Settings → Privacy & Security → \(paneTitle)"
        )
    }

    /// macOS 27.3 的简体中文设置项已改名为「隐私与安全」。
    internal var privacySettingsTitle: String {
        self == .protection ? "隐私与安全" : "隐私与安全性"
    }

    public var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    }

    public func steps(
        for access: AccessibilityAccess,
        appName: String,
        locale: ModaLocale = .shared
    ) -> [String] {
        guard self == .protection else {
            return [
                locale.string(
                    "在列表中找到 \(appName)。若未列出，点「＋」从「应用程序」添加。",
                    "Find \(appName) in the list. If it is not listed, click + to add it from Applications."
                ),
                locale.string(
                    "打开 \(appName) 旁的开关，按系统提示确认。",
                    "Turn on the switch next to \(appName) and confirm when prompted."
                ),
            ]
        }

        var result: [String] = []
        if access == .limited {
            result.append(
                locale.string(
                    "选中 \(appName)，点「−」移除原来的单独授权。",
                    "Select \(appName) and click − to remove the previous per-app permission."
                )
            )
        }
        result.append(
            locale.string(
                "点「＋」选择 \(appName)。若未列出，点「选取 App…」从「应用程序」添加。",
                "Click + and select \(appName). If it is not listed, click Choose App… to add it from Applications."
            )
        )
        result.append(
            locale.string(
                "选择「覆盖系统保护」，逐项阅读并确认。",
                "Choose Override System Protections, review each item, and confirm."
            )
        )
        result.append(
            locale.string(
                "点「允许系统与 App 保护覆盖」，按提示完成身份验证。",
                "Click Allow System & App Protection Override and authenticate when prompted."
            )
        )
        return result
    }
}
