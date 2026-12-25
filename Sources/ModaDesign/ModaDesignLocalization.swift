import Foundation
import ModaAppCore

public enum ModaDesignLocalization {
    public static let table = ModaModuleLocalization(
        domain: "ModaDesign",
        english: [
            "下一步": "Continue",
            "上一步": "Back",
            "跳过": "Skip",
            "开始使用": "Get Started",
            "搜索…": "Search…",
            "清除搜索": "Clear Search",
            "已选中": "Checked",
            "未选中": "Unchecked",
            "部分选中": "Mixed",
            "滑块": "Slider",
        ]
    )

    public static func register() {
        table.register()
    }

    public static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }
}
