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
            "更多 Moda 应用": "More Moda Apps",
            "换一个": "Next",
            "查看全部": "View All",
            "隐藏": "Hide",
            "获取 Moda Hub": "Get Moda Hub",
            "下载 Moda Hub": "Get Moda Hub",
            "在 Hub 安装": "Install in Hub",
            "了解与下载": "Get App",
            "打开": "Open",
            "下载": "Download",
            "全部应用": "All Apps",
            "当前应用": "This App",
            "访问官网": "Visit Website",
            "显示更新页推荐": "Show Update Suggestions",
        ]
    )

    public static func register() {
        table.register()
    }

    public static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }
}
