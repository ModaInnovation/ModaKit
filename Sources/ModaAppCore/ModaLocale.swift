import Foundation
import Observation
import SwiftUI
import os

public enum ModaLanguage: String, CaseIterable, Sendable, Hashable, Identifiable {
    case system = "system"
    case chinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"
    case hungarian = "hu"

    public static let defaultSupported: [ModaLanguage] = [.chinese, .english]
    public static let allConcrete: [ModaLanguage] = [.chinese, .english, .japanese, .hungarian]

    public var id: Self { self }

    public var languageCode: String {
        switch self {
        case .chinese: "zh"
        case .english, .system: "en"
        case .japanese: "ja"
        case .hungarian: "hu"
        }
    }

    public var lprojName: String {
        switch self {
        case .chinese: "zh-Hans"
        case .english, .system: "en"
        case .japanese: "ja"
        case .hungarian: "hu"
        }
    }

    public var nativeDisplayName: String {
        switch self {
        case .system: "System"
        case .chinese: "简体中文"
        case .english: "English"
        case .japanese: "日本語"
        case .hungarian: "Magyar"
        }
    }

    public func resolved(
        preferences: [String] = Locale.preferredLanguages,
        supported: [ModaLanguage] = ModaLanguage.defaultSupported
    ) -> ModaLanguage {
        guard self == .system else { return self }
        let candidates = Self.normalizedSupported(supported)
        for identifier in preferences {
            guard let code = Locale(identifier: identifier).language.languageCode?.identifier else {
                continue
            }
            if let match = candidates.first(where: { $0.languageCode == code }) {
                return match
            }
        }
        return candidates.contains(.english) ? .english : (candidates.first ?? .english)
    }

    internal static func normalizedSupported(_ languages: [ModaLanguage]) -> [ModaLanguage] {
        var seen = Set<ModaLanguage>()
        var result: [ModaLanguage] = []
        for lang in languages where lang != .system {
            if seen.insert(lang).inserted {
                result.append(lang)
            }
        }
        return result.isEmpty ? defaultSupported : result
    }
}

@Observable
public final class ModaLocale: @unchecked Sendable {
    public static let shared = ModaLocale()
    public static let defaultsKey = "appLanguage"
    public static let changedNotification = Notification.Name("ModaKit.languageChanged")

    private struct LocaleState: Sendable {
        var preference: ModaLanguage
        var language: ModaLanguage
        var supportedLanguages: [ModaLanguage]
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let preferredLanguages: () -> [String]
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let state: OSAllocatedUnfairLock<LocaleState>
    @ObservationIgnored private let writeLock = NSRecursiveLock()
    @ObservationIgnored private var localeObserver: NSObjectProtocol?

    internal var snapshot: (preference: ModaLanguage, language: ModaLanguage) {
        state.withLock { ($0.preference, $0.language) }
    }

    private func readPreferredLanguages() -> [String] {
        writeLock.lock()
        defer { writeLock.unlock() }
        return preferredLanguages()
    }

    public var supportedLanguages: [ModaLanguage] {
        access(keyPath: \.supportedLanguages)
        return state.withLock { $0.supportedLanguages }
    }

    public var pickerOptions: [ModaLanguage] {
        access(keyPath: \.supportedLanguages)
        access(keyPath: \.preference)
        return state.withLock { current in
            var options: [ModaLanguage] = [.system]
            options.append(contentsOf: current.supportedLanguages)
            if current.preference != .system, !options.contains(current.preference) {
                options.append(current.preference)
            }
            return options
        }
    }

    public func configureSupportedLanguages(_ languages: [ModaLanguage]) {
        let normalized = ModaLanguage.normalizedSupported(languages)
        var languageChanged = false

        writeLock.lock()
        let current = state.withLock { $0 }
        let savedRaw = ModaLanguage(rawValue: defaults.string(forKey: Self.defaultsKey) ?? "")
        var nextPreference = current.preference
        if current.preference == .system, let savedRaw, savedRaw != .system, normalized.contains(savedRaw) {
            nextPreference = savedRaw
        } else if current.preference != .system, !normalized.contains(current.preference) {
            nextPreference = .system
        }
        let nextLanguage = nextPreference.resolved(
            preferences: readPreferredLanguages(),
            supported: normalized
        )
        let supportedChanged = current.supportedLanguages != normalized
        let preferenceChanged = current.preference != nextPreference
        let didLanguageChange = current.language != nextLanguage

        guard supportedChanged || preferenceChanged || didLanguageChange else {
            writeLock.unlock()
            return
        }

        let resolvedPreference = nextPreference
        let apply = {
            self.state.withLock {
                $0.supportedLanguages = normalized
                $0.preference = resolvedPreference
                $0.language = nextLanguage
            }
        }
        if supportedChanged && preferenceChanged && didLanguageChange {
            languageChanged = true
            withMutation(keyPath: \.supportedLanguages) {
                withMutation(keyPath: \.preference) {
                    withMutation(keyPath: \.language, apply)
                }
            }
        } else if supportedChanged && preferenceChanged {
            withMutation(keyPath: \.supportedLanguages) {
                withMutation(keyPath: \.preference, apply)
            }
        } else if supportedChanged && didLanguageChange {
            languageChanged = true
            withMutation(keyPath: \.supportedLanguages) {
                withMutation(keyPath: \.language, apply)
            }
        } else if preferenceChanged && didLanguageChange {
            languageChanged = true
            withMutation(keyPath: \.preference) {
                withMutation(keyPath: \.language, apply)
            }
        } else if supportedChanged {
            withMutation(keyPath: \.supportedLanguages, apply)
        } else if preferenceChanged {
            withMutation(keyPath: \.preference, apply)
        } else if didLanguageChange {
            languageChanged = true
            withMutation(keyPath: \.language, apply)
        }
        writeLock.unlock()

        if languageChanged {
            notificationCenter.post(name: Self.changedNotification, object: self)
        }
    }

    public var preference: ModaLanguage {
        get {
            access(keyPath: \.preference)
            return state.withLock { $0.preference }
        }
        set {
            var languageChanged = false
            writeLock.lock()
            let current = state.withLock { $0 }
            guard current.preference != newValue else {
                writeLock.unlock()
                return
            }
            let nextLanguage = newValue.resolved(
                preferences: readPreferredLanguages(),
                supported: current.supportedLanguages
            )
            defaults.set(newValue.rawValue, forKey: Self.defaultsKey)
            withMutation(keyPath: \.preference) {
                if current.language != nextLanguage {
                    languageChanged = true
                    withMutation(keyPath: \.language) {
                        state.withLock {
                            $0.preference = newValue
                            $0.language = nextLanguage
                        }
                    }
                } else {
                    state.withLock {
                        $0.preference = newValue
                        $0.language = nextLanguage
                    }
                }
            }
            writeLock.unlock()
            if languageChanged {
                notificationCenter.post(name: Self.changedNotification, object: self)
            }
        }
    }

    public var language: ModaLanguage {
        access(keyPath: \.language)
        return state.withLock { $0.language }
    }

    public var locale: Locale {
        Locale(identifier: language.rawValue)
    }

    public init(
        defaults: UserDefaults = .standard,
        preferredLanguages: @escaping () -> [String] = { Locale.preferredLanguages },
        notificationCenter: NotificationCenter = .default,
        observeSystemLocaleChanges: Bool = true,
        supportedLanguages: [ModaLanguage] = ModaLanguage.defaultSupported
    ) {
        self.defaults = defaults
        self.preferredLanguages = preferredLanguages
        self.notificationCenter = notificationCenter
        let normalized = ModaLanguage.normalizedSupported(supportedLanguages)
        let saved = ModaLanguage(rawValue: defaults.string(forKey: Self.defaultsKey) ?? "") ?? .system
        let effectivePreference: ModaLanguage = (saved == .system || normalized.contains(saved)) ? saved : .system
        self.state = OSAllocatedUnfairLock(
            initialState: LocaleState(
                preference: effectivePreference,
                language: effectivePreference.resolved(
                    preferences: preferredLanguages(),
                    supported: normalized
                ),
                supportedLanguages: normalized
            )
        )
        if observeSystemLocaleChanges {
            self.localeObserver = notificationCenter.addObserver(
                forName: NSLocale.currentLocaleDidChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                _ = self?.refresh()
            }
        }
    }

    deinit {
        if let localeObserver {
            notificationCenter.removeObserver(localeObserver)
        }
    }

    @discardableResult
    public func refresh() -> Bool {
        writeLock.lock()
        let current = state.withLock { $0 }
        let next = current.preference.resolved(
            preferences: readPreferredLanguages(),
            supported: current.supportedLanguages
        )
        guard current.language != next else {
            writeLock.unlock()
            return false
        }
        withMutation(keyPath: \.language) {
            state.withLock { $0.language = next }
        }
        writeLock.unlock()
        notificationCenter.post(name: Self.changedNotification, object: self)
        return true
    }

    public func string(_ zh: String, _ en: String) -> String {
        language == .chinese ? zh : en
    }

    private static let lprojURLCache = OSAllocatedUnfairLock<[String: URL?]>(initialState: [:])

    private static func lprojBundle(in bundle: Bundle, lprojName: String) -> Bundle? {
        let cacheKey = "\(bundle.bundlePath)\0\(lprojName)"
        let url: URL? = lprojURLCache.withLock { cache in
            if let cached = cache[cacheKey] {
                return cached
            }
            let resolved = bundle.url(forResource: lprojName, withExtension: "lproj")
            cache[cacheKey] = resolved
            return resolved
        }
        return url.flatMap(Bundle.init(url:))
    }

    private struct ModuleTranslationState: Sendable {
        var tables: [String: [ModaLanguage: [String: String]]] = [:]
        /// Pre-merged lookup per language. First match in alphabetically sorted domain order wins,
        /// matching the previous linear scan of `storage.keys.sorted()`.
        var merged: [ModaLanguage: [String: String]] = [:]
    }

    private static let moduleTranslations = OSAllocatedUnfairLock<ModuleTranslationState>(
        initialState: ModuleTranslationState()
    )

    private static func rebuildMergedLocked(_ state: inout ModuleTranslationState) {
        var merged: [ModaLanguage: [String: String]] = [:]
        for domain in state.tables.keys.sorted() {
            guard let domainTables = state.tables[domain] else { continue }
            for (lang, table) in domainTables {
                var target = merged[lang] ?? [:]
                for (key, value) in table where target[key] == nil {
                    target[key] = value
                }
                merged[lang] = target
            }
        }
        state.merged = merged
    }

    public static func registerTranslations(
        _ translations: [String: String],
        for domain: String,
        overwrite: Bool = false
    ) {
        registerTranslations([.english: translations], for: domain, overwrite: overwrite)
    }

    public static func registerTranslations(
        _ translations: [ModaLanguage: [String: String]],
        for domain: String,
        overwrite: Bool = false
    ) {
        moduleTranslations.withLock { state in
            guard overwrite || state.tables[domain] == nil else { return }
            state.tables[domain] = translations
            rebuildMergedLocked(&state)
        }
    }

    /// Registers multiple feature-module localization tables upfront (e.g. during app startup)
    /// so direct `tr(_:)` / `ModaLocale.localized(_:)` lookups translate immediately even before
    /// a module's views or controllers are instantiated.
    public static func registerModuleLocalizations(_ modules: [ModaModuleLocalization]) {
        moduleTranslations.withLock { state in
            var mutated = false
            for module in modules where state.tables[module.domain] == nil {
                state.tables[module.domain] = module.translations
                mutated = true
            }
            if mutated {
                rebuildMergedLocked(&state)
            }
        }
    }

    internal static func clearRegisteredTranslations(for domain: String) {
        moduleTranslations.withLock { state in
            guard state.tables.removeValue(forKey: domain) != nil else { return }
            rebuildMergedLocked(&state)
        }
    }

    public func localized(_ key: String, bundle: Bundle? = nil) -> String {
        localized(key, translations: nil, bundle: bundle)
    }

    public func localized(
        _ key: String,
        table: [String: String]?,
        bundle: Bundle? = nil
    ) -> String {
        localized(key, translations: table.map { [.english: $0] }, bundle: bundle)
    }

    public func localized(
        _ key: String,
        translations: [ModaLanguage: [String: String]]?,
        bundle: Bundle? = nil
    ) -> String {
        let sentinel = "\u{0000}MODA_MISSING\u{0000}"
        let target = language

        if target == .chinese {
            if let bundle,
               let zhBundle = Self.lprojBundle(in: bundle, lprojName: target.lprojName) {
                let value = zhBundle.localizedString(forKey: key, value: sentinel, table: nil)
                if value != sentinel {
                    return value
                }
            }
            return key
        }

        // 1. Target-language lookup
        if let bundle,
           let targetBundle = Self.lprojBundle(in: bundle, lprojName: target.lprojName) {
            let value = targetBundle.localizedString(forKey: key, value: sentinel, table: nil)
            if value != sentinel {
                return value
            }
        }
        if let value = translations?[target]?[key] {
            return value
        }
        if let value = Self.builtInTranslations[target]?[key] {
            return value
        }
        if let value = Self.moduleTranslations.withLock({ $0.merged[target]?[key] }) {
            return value
        }

        // 2. English fallback when target is neither Chinese nor English
        if target != .english {
            if let bundle,
               let enBundle = Self.lprojBundle(in: bundle, lprojName: ModaLanguage.english.lprojName) {
                let value = enBundle.localizedString(forKey: key, value: sentinel, table: nil)
                if value != sentinel {
                    return value
                }
            }
            if let value = translations?[.english]?[key] {
                return value
            }
            if let value = Self.builtInEnglish[key] {
                return value
            }
            if let value = Self.moduleTranslations.withLock({ $0.merged[.english]?[key] }) {
                return value
            }
        }

        return key
    }

    public func format(_ key: String, bundle: Bundle? = nil, arguments: [CVarArg]) -> String {
        format(key, translations: nil, bundle: bundle, arguments: arguments)
    }

    public func format(
        _ key: String,
        table: [String: String]?,
        bundle: Bundle? = nil,
        arguments: [CVarArg]
    ) -> String {
        format(key, translations: table.map { [.english: $0] }, bundle: bundle, arguments: arguments)
    }

    public func format(
        _ key: String,
        translations: [ModaLanguage: [String: String]]?,
        bundle: Bundle? = nil,
        arguments: [CVarArg]
    ) -> String {
        let template = localized(key, translations: translations, bundle: bundle)
        return arguments.isEmpty ? template : String(format: template, arguments: arguments)
    }

    /// Core/shared English translations owned by `ModaAppCore`.
    /// Feature-specific translations live in their respective modules (`ModaDesign`,
    /// `ModaUpdate`, `ModaDiagnostics`, `ModaPermissions`, `ModaHotKey`) and register
    /// automatically when those modules are entered, or eagerly via
    /// `ModaLocale.registerModuleLocalizations(_:)`.
    public static let builtInEnglish: [String: String] = [
        "通用": "General",
        "更新": "Updates",
        "关于": "About",
        "语言": "Language",
        "外观": "Appearance",
        "界面": "Appearance",
        "浅色": "Light",
        "深色": "Dark",
        "系统": "System",
        "启动": "Startup",
        "跟随系统": "Follow System",
        "登录时启动": "Launch at Login",
        "登录时自动启动应用。": "Start automatically when you sign in.",
        "跟随 macOS 外观或固定浅色、深色模式。": "Follow macOS appearance or choose Light or Dark.",
        "切换界面显示语言。": "Choose the interface display language.",
        "前往批准": "Approve in Settings",
        "请在系统设置中批准登录项。": "Approve in System Settings to enable launch at login.",
        "请将应用放入「应用程序」后重试。": "Move the app to Applications and try again.",
        "取消": "Cancel",
        "关闭": "Close",
        "重试": "Retry",
        "完成": "Done",
    ]

    public static let builtInTranslations: [ModaLanguage: [String: String]] = [
        .english: builtInEnglish,
        .japanese: [
            "通用": "一般",
            "更新": "アップデート",
            "关于": "情報",
            "语言": "言語",
            "外观": "外観",
            "界面": "外観",
            "浅色": "ライト",
            "深色": "ダーク",
            "系统": "システム",
            "启动": "起動",
            "跟随系统": "システムに従う",
            "登录时启动": "ログイン時に起動",
            "登录时自动启动应用。": "ログイン時にアプリを自動で起動します。",
            "跟随 macOS 外观或固定浅色、深色模式。": "macOS の外観に合わせるか、ライトまたはダークを固定します。",
            "切换界面显示语言。": "アプリの表示言語を切り替えます。",
            "前往批准": "設定で許可",
            "请在系统设置中批准登录项。": "ログイン時に起動するには、システム設定でログイン項目を許可してください。",
            "请将应用放入「应用程序」后重试。": "アプリを「アプリケーション」フォルダに移動してからやり直してください。",
            "取消": "キャンセル",
            "关闭": "閉じる",
            "重试": "再試行",
            "完成": "完了",
        ],
        .hungarian: [
            "通用": "Általános",
            "更新": "Frissítések",
            "关于": "Névjegy",
            "语言": "Nyelv",
            "外观": "Megjelenés",
            "界面": "Megjelenés",
            "浅色": "Világos",
            "深色": "Sötét",
            "系统": "Rendszer",
            "启动": "Indítás",
            "跟随系统": "Rendszer követése",
            "登录时启动": "Indítás bejelentkezéskor",
            "登录时自动启动应用。": "Az alkalmazás automatikus indítása bejelentkezéskor.",
            "跟随 macOS 外观或固定浅色、深色模式。": "Kövesse a macOS megjelenését, vagy válassza a világos vagy sötét módot.",
            "切换界面显示语言。": "A felület megjelenítési nyelvének kiválasztása.",
            "前往批准": "Engedélyezés a Beállításokban",
            "请在系统设置中批准登录项。": "A bejelentkezéskori indításhoz engedélyezze a bejelentkezési elemet a Rendszerbeállításokban.",
            "请将应用放入「应用程序」后重试。": "Helyezze át az alkalmazást az Alkalmazások mappába, majd próbálja újra.",
            "取消": "Mégse",
            "关闭": "Bezárás",
            "重试": "Újra",
            "完成": "Kész",
        ],
    ]
}

public struct ModaModuleLocalization: Sendable {
    public let domain: String
    public let english: [String: String]
    public let translations: [ModaLanguage: [String: String]]

    public init(domain: String, english: [String: String]) {
        self.init(domain: domain, english: english, translations: [:])
    }

    public init(
        domain: String,
        english: [String: String],
        translations: [ModaLanguage: [String: String]]
    ) {
        self.domain = domain
        self.english = english
        var merged = translations
        merged[.english] = english
        self.translations = merged
    }

    public func register() {
        ModaLocale.registerTranslations(translations, for: domain)
    }

    public func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        register()
        return locale.localized(key, translations: translations)
    }

    public func format(_ key: String, in locale: ModaLocale = .shared, _ arguments: CVarArg...) -> String {
        register()
        return locale.format(key, translations: translations, arguments: arguments)
    }

    public func format(_ key: String, in locale: ModaLocale = .shared, arguments: [CVarArg]) -> String {
        register()
        return locale.format(key, translations: translations, arguments: arguments)
    }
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
