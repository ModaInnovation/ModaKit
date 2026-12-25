import Foundation
import ModaAppCore

public enum ModaPermissionsLocalization {
    public static let table = ModaModuleLocalization(
        domain: "ModaPermissions",
        english: [
            "辅助功能": "Accessibility",
            "设备控制和数据访问": "Device Control & Data Access",
            "系统与 App 保护覆盖": "System & App Protection Override",
            "录屏与系统录音": "Screen & System Audio Recording",
            "键盘事件发送": "Keyboard Event Posting",
            "输入监控": "Input Monitoring",
            "通知": "Notifications",
            "完全磁盘访问权限": "Full Disk Access",
            "检测中…": "Checking…",
            "需要授权": "Access needed",
            "仅部分 App": "Selected apps",
            "等待授权…": "Waiting for access…",
            "已允许": "Allowed",
            "已完整授权": "All apps",
            "需重新打开应用": "Relaunch required",
            "打开系统设置": "Open System Settings",
            "重新检测": "Refresh",
            "立即重新打开应用": "Relaunch Now",
            "查看操作步骤": "Show Steps",
            "已授权部分 App": "Granted for Selected Apps",
            "需要系统授权": "System Permission Required",
            "等待在系统设置中完成授权，授权后将自动生效…": "Waiting for approval in System Settings. This updates automatically…",
        ]
    )

    public static func register() {
        table.register()
    }

    public static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }
}
