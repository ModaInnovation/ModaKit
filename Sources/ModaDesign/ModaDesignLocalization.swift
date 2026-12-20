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
        ]
    )

    public static func register() {
        table.register()
    }

    public static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }
}
