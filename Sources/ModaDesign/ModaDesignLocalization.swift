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
        ],
        translations: [
            .japanese: [
                "下一步": "続ける",
                "上一步": "戻る",
                "跳过": "スキップ",
                "开始使用": "始める",
                "搜索…": "検索…",
                "清除搜索": "検索をクリア",
                "已选中": "選択済み",
                "未选中": "未選択",
                "部分选中": "混在",
                "滑块": "スライダ",
                "更多 Moda 应用": "その他の Moda アプリ",
                "换一个": "次へ",
                "查看全部": "すべて表示",
                "隐藏": "非表示",
                "获取 Moda Hub": "Moda Hub を入手",
                "下载 Moda Hub": "Moda Hub を入手",
                "在 Hub 安装": "Hub でインストール",
                "了解与下载": "アプリを入手",
                "打开": "開く",
                "下载": "ダウンロード",
                "全部应用": "すべてのアプリ",
                "当前应用": "このアプリ",
                "访问官网": "Web サイトを開く",
                "显示更新页推荐": "アップデート画面でおすすめを表示",
            ],
            .hungarian: [
                "下一步": "Folytatás",
                "上一步": "Vissza",
                "跳过": "Kihagyás",
                "开始使用": "Kezdés",
                "搜索…": "Keresés…",
                "清除搜索": "Keresés törlése",
                "已选中": "Bejelölve",
                "未选中": "Nincs bejelölve",
                "部分选中": "Vegyes",
                "滑块": "Csúszka",
                "更多 Moda 应用": "További Moda appok",
                "换一个": "Következő",
                "查看全部": "Összes",
                "隐藏": "Elrejtés",
                "获取 Moda Hub": "Moda Hub beszerzése",
                "下载 Moda Hub": "Moda Hub beszerzése",
                "在 Hub 安装": "Telepítés a Hubban",
                "了解与下载": "App beszerzése",
                "打开": "Megnyitás",
                "下载": "Letöltés",
                "全部应用": "Összes app",
                "当前应用": "Ez az app",
                "访问官网": "Webhely megnyitása",
                "显示更新页推荐": "Ajánlások megjelenítése a frissítéseknél",
            ],
        ]
    )

    public static func register() {
        table.register()
    }

    public static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }
}
