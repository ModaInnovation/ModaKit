import Foundation
import ModaAppCore

public enum ModaHotKeyLocalization {
    public static let table = ModaModuleLocalization(
        domain: "ModaHotKey",
        english: [
            "空格": "Space",
            "，": ", ",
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
            "清除%@快捷键": "Clear %@ shortcut",
            "恢复默认": "Reset to Default",
            "恢复默认快捷键": "Reset shortcut to default",
            "清除": "Clear",
        ],
        translations: [
            .japanese: [
                "空格": "スペース",
                "，": "、",
                "请搭配 ⌘、⌥ 或 ⌃，也可以单独使用功能键。": "⌘、⌥、⌃ のいずれかと組み合わせるか、ファンクションキー単体を使用してください。",
                "请换一个按键。": "別のキーをお試しください。",
                "这个组合键用于编辑或窗口操作，请换一个。": "この組み合わせは編集やウインドウ操作に使われています。別のキーを選んでください。",
                "%@ 已被系统占用，请换一个。": "%@ はシステムで予約されています。別のキーを選んでください。",
                "%@ 已用于「%@」。": "%@ はすでに「%@」に割り当てられています。",
                "全局快捷键服务不可用。": "グローバルショートカットサービスを利用できません。",
                "%@ 已被系统或其他应用占用。": "%@ はシステムまたはほかのアプリで使用中です。",
                "（已占用）": "（使用中）",
                "已占用": "使用中",
                "录制中": "記録中",
                "按下快捷键…": "ショートカットを入力…",
                "录制快捷键": "ショートカットを記録",
                "未设置": "未設定",
                "取消录制（Esc）": "記録をキャンセル（Esc）",
                "取消录制": "記録をキャンセル",
                "清除快捷键": "ショートカットをクリア",
                "清除%@快捷键": "%@ のショートカットをクリア",
                "恢复默认": "デフォルトに戻す",
                "恢复默认快捷键": "ショートカットをデフォルトに戻す",
                "清除": "クリア",
            ],
            .hungarian: [
                "空格": "Szóköz",
                "，": ", ",
                "请搭配 ⌘、⌥ 或 ⌃，也可以单独使用功能键。": "Használja a ⌘, ⌥ vagy ⌃ billentyűvel, vagy válasszon funkcióbillentyűt.",
                "请换一个按键。": "Próbáljon ki egy másik billentyűt.",
                "这个组合键用于编辑或窗口操作，请换一个。": "Ez a kombináció szerkesztési vagy ablakműveletekhez használatos.",
                "%@ 已被系统占用，请换一个。": "A(z) %@ kombinációt a rendszer lefoglalta. Válasszon másikat.",
                "%@ 已用于「%@」。": "A(z) %@ már hozzá van rendelve ehhez: %@.",
                "全局快捷键服务不可用。": "A globális billentyűparancs-szolgáltatás nem érhető el.",
                "%@ 已被系统或其他应用占用。": "A(z) %@ már használatban van a rendszerben vagy egy másik appban.",
                "（已占用）": " (Foglalt)",
                "已占用": "Foglalt",
                "录制中": "Rögzítés",
                "按下快捷键…": "Nyomja le a billentyűparancsot…",
                "录制快捷键": "Billentyűparancs rögzítése",
                "未设置": "Nincs beállítva",
                "取消录制（Esc）": "Rögzítés megszakítása (Esc)",
                "取消录制": "Rögzítés megszakítása",
                "清除快捷键": "Billentyűparancs törlése",
                "清除%@快捷键": "%@ billentyűparancs törlése",
                "恢复默认": "Alapértelmezés visszaállítása",
                "恢复默认快捷键": "Alapértelmezett billentyűparancs visszaállítása",
                "清除": "Törlés",
            ],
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
