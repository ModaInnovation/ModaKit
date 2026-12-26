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
public final class ModaLocale: @unchecked Sendable {
    public static let shared = ModaLocale()
    public static let defaultsKey = "appLanguage"
    public static let changedNotification = Notification.Name("ModaKit.languageChanged")

    private struct LocaleState: Sendable {
        var preference: ModaLanguage
        var language: ModaLanguage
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
            let nextLanguage = newValue.resolved(preferences: readPreferredLanguages())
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
        observeSystemLocaleChanges: Bool = true
    ) {
        self.defaults = defaults
        self.preferredLanguages = preferredLanguages
        self.notificationCenter = notificationCenter
        let saved = ModaLanguage(rawValue: defaults.string(forKey: Self.defaultsKey) ?? "") ?? .system
        self.state = OSAllocatedUnfairLock(
            initialState: LocaleState(
                preference: saved,
                language: saved.resolved(preferences: preferredLanguages())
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
        let next = current.preference.resolved(preferences: readPreferredLanguages())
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

    private struct ModuleTranslationState: Sendable {
        var tables: [String: [String: String]] = [:]
        /// Pre-merged English lookup. First match in alphabetically sorted domain order wins,
        /// matching the previous linear scan of `storage.keys.sorted()`.
        var mergedEnglish: [String: String] = [:]
    }

    private static let moduleTranslations = OSAllocatedUnfairLock<ModuleTranslationState>(
        initialState: ModuleTranslationState()
    )

    private static func rebuildMergedEnglishLocked(_ state: inout ModuleTranslationState) {
        var merged: [String: String] = [:]
        merged.reserveCapacity(state.tables.values.reduce(0) { $0 + $1.count })
        for domain in state.tables.keys.sorted() {
            guard let table = state.tables[domain] else { continue }
            for (key, value) in table where merged[key] == nil {
                merged[key] = value
            }
        }
        state.mergedEnglish = merged
    }

    public static func registerTranslations(
        _ translations: [String: String],
        for domain: String,
        overwrite: Bool = false
    ) {
        moduleTranslations.withLock { state in
            guard overwrite || state.tables[domain] == nil else { return }
            state.tables[domain] = translations
            rebuildMergedEnglishLocked(&state)
        }
    }

    /// Registers multiple feature-module localization tables upfront (e.g. during app startup)
    /// so direct `tr(_:)` / `ModaLocale.localized(_:)` lookups translate immediately even before
    /// a module's views or controllers are instantiated.
    public static func registerModuleLocalizations(_ modules: [ModaModuleLocalization]) {
        moduleTranslations.withLock { state in
            var mutated = false
            for module in modules where state.tables[module.domain] == nil {
                state.tables[module.domain] = module.english
                mutated = true
            }
            if mutated {
                rebuildMergedEnglishLocked(&state)
            }
        }
    }

    internal static func clearRegisteredTranslations(for domain: String) {
        moduleTranslations.withLock { state in
            guard state.tables.removeValue(forKey: domain) != nil else { return }
            rebuildMergedEnglishLocked(&state)
        }
    }

    public func localized(_ key: String, bundle: Bundle? = nil) -> String {
        localized(key, table: nil, bundle: bundle)
    }

    public func localized(
        _ key: String,
        table: [String: String]?,
        bundle: Bundle? = nil
    ) -> String {
        guard language == .english else { return key }
        if let bundle,
           let enBundle = bundle.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init(url:)) {
            let sentinel = "\u{0000}MODA_MISSING\u{0000}"
            let value = enBundle.localizedString(forKey: key, value: sentinel, table: nil)
            if value != sentinel {
                return value
            }
        }
        if let value = table?[key] {
            return value
        }
        if let value = Self.builtInEnglish[key] {
            return value
        }
        if let value = Self.moduleTranslations.withLock({ $0.mergedEnglish[key] }) {
            return value
        }
        return key
    }

    public func format(_ key: String, bundle: Bundle? = nil, arguments: [CVarArg]) -> String {
        format(key, table: nil, bundle: bundle, arguments: arguments)
    }

    public func format(
        _ key: String,
        table: [String: String]?,
        bundle: Bundle? = nil,
        arguments: [CVarArg]
    ) -> String {
        let template = localized(key, table: table, bundle: bundle)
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
}

public struct ModaModuleLocalization: Sendable {
    public let domain: String
    public let english: [String: String]

    public init(domain: String, english: [String: String]) {
        self.domain = domain
        self.english = english
    }

    public func register() {
        ModaLocale.registerTranslations(english, for: domain)
    }

    public func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        register()
        return locale.localized(key, table: english)
    }

    public func format(_ key: String, in locale: ModaLocale = .shared, _ arguments: CVarArg...) -> String {
        register()
        return locale.format(key, table: english, arguments: arguments)
    }

    public func format(_ key: String, in locale: ModaLocale = .shared, arguments: [CVarArg]) -> String {
        register()
        return locale.format(key, table: english, arguments: arguments)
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
