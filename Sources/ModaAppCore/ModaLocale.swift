import Foundation
import Observation
import SwiftUI
import os

public enum ModaLanguage: String, CaseIterable, Sendable, Hashable, Identifiable {
    case system = "system"
    case chinese = "zh-Hans"
    case english = "en"

    public var id: Self { self }

    public func resolved(preferences: [String] = Locale.preferredLanguages) -> ModaLanguage {
        guard self == .system else { return self }
        for identifier in preferences {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "zh": return .chinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }
}

@Observable
public final class ModaLocale {
    public static let shared = ModaLocale()
    public static let defaultsKey = "appLanguage"
    public static let changedNotification = Notification.Name("ModaKit.languageChanged")

    private let defaults: UserDefaults
    private let preferredLanguages: () -> [String]
    private let current: OSAllocatedUnfairLock<ModaLanguage>

    public var preference: ModaLanguage {
        didSet {
            guard oldValue != preference else { return }
            defaults.set(preference.rawValue, forKey: Self.defaultsKey)
            _ = refresh()
        }
    }

    public var language: ModaLanguage {
        access(keyPath: \.language)
        return current.withLock { $0 }
    }

    public var locale: Locale {
        Locale(identifier: language.rawValue)
    }

    public init(
        defaults: UserDefaults = .standard,
        preferredLanguages: @escaping () -> [String] = { Locale.preferredLanguages }
    ) {
        self.defaults = defaults
        self.preferredLanguages = preferredLanguages
        let saved = ModaLanguage(rawValue: defaults.string(forKey: Self.defaultsKey) ?? "") ?? .system
        self.preference = saved
        self.current = OSAllocatedUnfairLock(initialState: saved.resolved(preferences: preferredLanguages()))
    }

    @discardableResult
    public func refresh() -> Bool {
        let next = preference.resolved(preferences: preferredLanguages())
        guard language != next else { return false }
        withMutation(keyPath: \.language) {
            current.withLock { $0 = next }
        }
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
        return true
    }

    public func string(_ zh: String, _ en: String) -> String {
        language == .chinese ? zh : en
    }

    public func localized(_ key: String, bundle: Bundle? = nil) -> String {
        guard language == .english else { return key }
        if let bundle,
           let enBundle = bundle.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init(url:)) {
            let sentinel = "\u{0000}MODA_MISSING\u{0000}"
            let value = enBundle.localizedString(forKey: key, value: sentinel, table: nil)
            if value != sentinel {
                return value
            }
        }
        return Self.builtInEnglish[key] ?? key
    }

    public func format(_ key: String, bundle: Bundle? = nil, arguments: [CVarArg]) -> String {
        let template = localized(key, bundle: bundle)
        return arguments.isEmpty ? template : String(format: template, arguments: arguments)
    }

    public static let builtInEnglish: [String: String] = [
        "通用": "General",
        "更新": "Updates",
        "关于": "About",
        "语言": "Language",
        "界面": "Appearance",
        "启动": "Startup",
        "跟随系统": "Follow System",
        "登录时启动": "Launch at Login",
        "前往批准": "Approve in Settings",
        "请在系统设置中批准登录项。": "Approve in System Settings to enable launch at login.",
        "请将应用放入「应用程序」后重试。": "Move the app to Applications and try again.",
        "软件更新": "Software Updates",
        "版本": "Version",
        "版本 %@": "Version %@",
        "开发版": "Development",
        "检查更新": "Check for Updates",
        "检测更新": "Check for Updates",
        "每天自动检测更新": "Check for Updates Daily",
        "自动检查更新": "Check for Updates Automatically",
        "上次检测 %@": "Last checked %@",
        "正在检测更新…": "Checking for updates…",
        "已是最新版本": "Up to date",
        "发现新版本 %@": "New version %@ available",
        "正在下载更新…": "Downloading update…",
        "正在准备安装…": "Preparing update…",
        "更新已就绪": "Ready to install",
        "正在安装更新…": "Installing update…",
        "更新已安装": "Update installed",
        "安装并重启": "Install and Relaunch",
        "稍后": "Later",
        "取消": "Cancel",
        "重试": "Retry",
        "版本记录": "Release Notes",
        "GitHub 仓库": "GitHub Repository",
        "请前往 GitHub 发布页查看此版本。": "Visit GitHub Releases to view this version.",
    ]
}

public func tr(_ zh: String, _ en: String) -> String {
    ModaLocale.shared.string(zh, en)
}

public func tr(_ key: String) -> String {
    ModaLocale.shared.localized(key)
}

public func tr(_ key: String, bundle: Bundle, _ arguments: CVarArg...) -> String {
    ModaLocale.shared.format(key, bundle: bundle, arguments: arguments)
}

private struct ModaLocaleModifier: ViewModifier {
    let appLocale: ModaLocale

    func body(content: Content) -> some View {
        content.environment(\.locale, appLocale.locale)
    }
}

public extension View {
    func appLocale(_ locale: ModaLocale = .shared) -> some View {
        modifier(ModaLocaleModifier(appLocale: locale))
    }
}
