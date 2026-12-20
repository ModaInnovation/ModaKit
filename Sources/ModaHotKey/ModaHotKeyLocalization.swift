import Foundation
import ModaAppCore

public enum ModaHotKeyLocalization {
    public static let table = ModaModuleLocalization(
        domain: "ModaHotKey",
        english: [
            "空格": "Space",
            "请搭配 ⌘、⌥ 或 ⌃，也可以单独使用功能键。": "Include ⌘, ⌥, or ⌃, or use a function key.",
            "请换一个按键。": "Try a different key.",
            "这个组合键用于编辑或窗口操作，请换一个。": "This combination is used for editing or window commands.",
            "%@ 已被系统占用，请换一个。": "%@ is reserved by the system. Choose another.",
            "%@ 已用于「%@」。": "%@ is already assigned to %@.",
            "全局快捷键服务不可用。": "Global shortcut service is unavailable.",
            "%@ 已被系统或其他应用占用。": "%@ is already in use by the system or another app.",
            "（已占用）": " (In use)",
            "已占用": "In use",
            "录制中": "Recording",
            "按下快捷键…": "Press shortcut…",
            "录制快捷键": "Record shortcut",
            "未设置": "Not set",
            "取消录制（Esc）": "Cancel recording (Esc)",
            "取消录制": "Cancel recording",
            "清除快捷键": "Clear shortcut",
            "恢复默认": "Reset to Default",
            "恢复默认快捷键": "Reset shortcut to default",
            "清除": "Clear",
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
