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
        "外观": "Appearance",
        "浅色": "Light",
        "深色": "Dark",
        "系统": "System",
        "启动": "Startup",
        "跟随系统": "Follow System",
        "登录时启动": "Launch at Login",
        "登录时自动启动应用。": "Start automatically when you sign in.",
        "跟随 macOS 外观或固定浅色、深色模式。": "Follow macOS appearance or choose Light or Dark.",
        "切换界面显示语言。": "Choose the interface display language.",
        "下一步": "Continue",
        "上一步": "Back",
        "跳过": "Skip",
        "完成": "Done",
        "开始使用": "Get Started",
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
        "诊断与反馈": "Diagnostics & Feedback",
        "问题反馈": "Feedback",
        "反馈问题": "Report an Issue",
        "反馈问题…": "Report an Issue…",
        "反馈与问题报告": "Feedback & Issue Report",
        "填写说明并附上脱敏环境与错误日志。": "Describe an issue with redacted environment and error logs.",
        "报告会自动脱敏用户路径、邮箱与凭据。": "User paths, emails, and credentials are automatically redacted.",
        "诊断包": "Diagnostic Bundle",
        "导出诊断包…": "Export Diagnostics…",
        "导出诊断报告": "Export Diagnostic Report",
        "导出诊断报告…": "Export Diagnostic Report…",
        "环境摘要": "Environment Summary",
        "复制环境摘要": "Copy Environment Summary",
        "复制 Markdown": "Copy Markdown",
        "复制报告": "Copy Report",
        "提交 GitHub Issue": "Open GitHub Issue",
        "发送邮件": "Send Email",
        "关闭": "Close",
        "类型": "Category",
        "问题标题": "Title",
        "简述遇到的问题或建议": "Brief summary of the issue or suggestion",
        "问题描述": "Description",
        "请描述现象、触发条件或建议内容": "Describe what happened or what you would like to suggest",
        "复现细节": "Reproduction Details",
        "复现步骤": "Steps to Reproduce",
        "预期结果": "Expected Result",
        "实际结果": "Actual Result",
        "附加信息": "Included Context",
        "包含环境信息": "Include Environment Summary",
        "包含最近错误日志": "Include Recent Errors",
        "包含应用诊断快照": "Include App Diagnostics",
        "问题报告": "Issue Report",
        "功能建议": "Feature Request",
        "性能或卡顿": "Performance",
        "其他反馈": "Other",
        "环境信息": "Environment",
        "最近错误": "Recent Errors",
        "暂无近期错误": "No recent errors",
        "近期 %ld 条错误": "%ld recent errors",
        "已复制环境摘要": "Environment summary copied.",
        "已复制脱敏报告": "Redacted report copied.",
        "已导出诊断包": "Diagnostic bundle exported.",
        "已打开 GitHub Issue 页面": "Opened GitHub Issue page.",
        "已打开邮件客户端": "Opened mail client.",
        "无法打开目标链接。": "Unable to open the destination link.",
        "报告较长，已截断链接并将完整报告复制到剪贴板，请直接粘贴。": "Report was too long for the URL; the full redacted report was copied to your clipboard—please paste it.",
        "诊断信息仅保存在本机，已自动脱敏路径与凭据，发送前可自行检查。": "Diagnostics stay local with paths and credentials redacted. You can inspect the archive before sharing.",
        "诊断包压缩失败（错误码 %ld）。": "Failed to compress diagnostic bundle (exit code %ld).",
        "附件文件名无效：%@": "Invalid attachment file name: %@",
        "诊断包检测到未脱敏敏感信息（%@：%@）。": "Sensitive data detected in diagnostic bundle (%@: %@).",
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
