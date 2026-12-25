import Foundation
import ModaAppCore

public enum ModaUpdateLocalization {
    public static let table = ModaModuleLocalization(
        domain: "ModaUpdate",
        english: [
            "软件更新": "Software Updates",
            "版本": "Version",
            "版本 %@": "Version %@",
            "开发版": "Development",
            "检测更新": "Check for Updates",
            "检查更新": "Check for Updates",
            "每天自动检测更新": "Check for Updates Daily",
            "自动检查更新": "Check for Updates Automatically",
            "上次检测 %@": "Last checked %@",
            "正在检测更新…": "Checking for updates…",
            "已是最新版本": "Up to date",
            "发现新版本 %@": "New version %@ available",
            "新版本 %@": "Update %@",
            "正在下载更新…": "Downloading update…",
            "正在更新…": "Updating…",
            "正在准备安装…": "Preparing update…",
            "更新已就绪": "Ready to install",
            "新版本已就绪，点击即可安装并重启。": "Update is ready. Click to install and relaunch.",
            "正在安装更新…": "Installing update…",
            "更新已安装": "Update installed",
            "立即更新": "Update Now",
            "安装并重启": "Install and Relaunch",
            "重试重启": "Retry Relaunch",
            "稍后": "Later",
            "更新内容": "What's New",
            "版本记录": "Release Notes",
            "官网下载": "Download Page",
            "GitHub 仓库": "GitHub Repository",
            "请前往 GitHub 发布页查看此版本。": "Visit GitHub Releases to view this version.",
            "另一个更新操作正在进行": "Another update operation is in progress",
            "无法创建更新锁，请检查权限后重试": "Unable to acquire update lock. Check permissions and try again.",
            "更新配置缺失或无效：%@": "Update configuration is missing or invalid: %@",
            "自动检测更新时会附带应用版本、macOS 主次版本、芯片架构与界面语言（不含个人或硬件信息）；关闭后不再自动联网检测。": "Automatic update checks include the app version, macOS major.minor version, architecture, and interface language (no personal or hardware details). Turn off to stop automatic update requests.",
        ]
    )

    public static func register() {
        table.register()
    }

    public static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }

    public static func format(_ key: String, in locale: ModaLocale = .shared, _ arguments: CVarArg...) -> String {
        table.format(key, in: locale, arguments: arguments)
    }
}
