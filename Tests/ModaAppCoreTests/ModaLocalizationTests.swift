import AppKit
import Foundation
import os
import Testing
@testable import ModaAppCore

private func extractFormatSpecifiers(_ format: String) -> [String] {
    let pattern = #"%(?:[0-9]+\$)?(?:%%|ld|lld|lu|d|u|f|g|@|s)"#
    let regex = try! NSRegularExpression(pattern: pattern)
    let range = NSRange(format.startIndex..., in: format)
    return regex.matches(in: format, range: range).compactMap { match in
        guard let swiftRange = Range(match.range, in: format) else { return nil }
        let token = String(format[swiftRange])
        if token == "%%" { return "%%" }
        // Normalize positional markers like %1$@ / %2$@ to %@ for cross-language order comparison.
        if let dollar = token.firstIndex(of: "$") {
            return "%" + token[token.index(after: dollar)...]
        }
        return token
    }.sorted()
}

private func assertTableCompleteness(
    _ name: String,
    translations: [ModaLanguage: [String: String]],
    english: [String: String]
) {
    for lang in [ModaLanguage.japanese, .hungarian] {
        guard let table = translations[lang] else {
            Issue.record("\(name): missing table for \(lang.rawValue)")
            continue
        }
        for (key, enValue) in english {
            guard let value = table[key], !value.isEmpty else {
                Issue.record("\(name): missing \(lang.rawValue) translation for key '\(key)'")
                continue
            }
            let enSpecs = extractFormatSpecifiers(enValue)
            let langSpecs = extractFormatSpecifiers(value)
            #expect(
                enSpecs == langSpecs,
                "\(name) [\(lang.rawValue)] specifier mismatch for '\(key)': expected \(enSpecs), got \(langSpecs)"
            )
        }
    }
}

private func makeTempBundle(files: [String: [String: String]]) throws -> (root: URL, bundle: Bundle) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("ModaL10nBundle-\(UUID().uuidString)", isDirectory: true)
    let appURL = root.appendingPathComponent("Test.app", isDirectory: true)
    let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
    let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
    try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

    let plist: [String: Any] = [
        "CFBundleIdentifier": "com.modainnovation.test.l10n",
        "CFBundleDevelopmentRegion": "en",
        "CFBundleLocalizations": Array(files.keys).sorted(),
    ]
    let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

    for (lproj, entries) in files {
        let dir = resourcesURL.appendingPathComponent("\(lproj).lproj", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let body = entries.map { k, v in
            let ek = k.replacingOccurrences(of: "\"", with: "\\\"")
            let ev = v.replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(ek)\" = \"\(ev)\";"
        }.joined(separator: "\n") + "\n"
        try body.write(to: dir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
    }

    let bundle = try #require(Bundle(url: appURL))
    return (root, bundle)
}

@Suite("ModaLocalization", .serialized)
struct ModaLocalizationTests {
    @Test("Resolves ja and hu only when enabled in supported languages")
    func resolvesSupportedLanguagesOptIn() {
        #expect(ModaLanguage.system.resolved(preferences: ["ja-JP", "en-US"]) == .english)
        #expect(ModaLanguage.system.resolved(preferences: ["hu-HU", "en-US"]) == .english)

        let fourLangs: [ModaLanguage] = [.chinese, .english, .japanese, .hungarian]
        #expect(ModaLanguage.system.resolved(preferences: ["ja-JP", "en-US"], supported: fourLangs) == .japanese)
        #expect(ModaLanguage.system.resolved(preferences: ["hu-HU", "en-US"], supported: fourLangs) == .hungarian)
        #expect(ModaLanguage.system.resolved(preferences: ["fr-FR", "de-DE"], supported: fourLangs) == .english)
        #expect(ModaLanguage.system.resolved(preferences: ["zh-Hans-CN"], supported: fourLangs) == .chinese)
        #expect(ModaLanguage.system.resolved(preferences: ["fr-FR"], supported: [.japanese, .hungarian]) == .japanese)
        #expect(ModaLanguage.system.resolved(preferences: ["en-US"], supported: []) == .english)

        #expect(ModaLanguage.japanese.nativeDisplayName == "日本語")
        #expect(ModaLanguage.hungarian.nativeDisplayName == "Magyar")
        #expect(ModaLanguage.chinese.nativeDisplayName == "简体中文")
        #expect(ModaLanguage.english.nativeDisplayName == "English")
    }

    @Test("configureSupportedLanguages updates pickerOptions, re-resolves system, restores saved opt-in preference, and notifies")
    func configureSupportedLanguagesLifecycle() {
        let suite = "ModaLocaleSupported.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let center = NotificationCenter()
        let changes = OSAllocatedUnfairLock(initialState: 0)
        let locale = ModaLocale(
            defaults: defaults,
            preferredLanguages: { ["hu-HU", "en-US"] },
            notificationCenter: center,
            observeSystemLocaleChanges: false
        )
        let token = center.addObserver(forName: ModaLocale.changedNotification, object: locale, queue: nil) { _ in
            changes.withLock { $0 += 1 }
        }
        defer { center.removeObserver(token) }

        #expect(locale.supportedLanguages == [.chinese, .english])
        #expect(locale.pickerOptions == [.system, .chinese, .english])
        #expect(locale.language == .english)

        locale.configureSupportedLanguages([.chinese, .english, .japanese, .hungarian])
        #expect(locale.pickerOptions == [.system, .chinese, .english, .japanese, .hungarian])
        #expect(locale.language == .hungarian)
        #expect(changes.withLock { $0 } == 1)

        // Turning off Hungarian reverts preference and resolved language cleanly.
        locale.preference = .hungarian
        #expect(defaults.string(forKey: ModaLocale.defaultsKey) == "hu")
        locale.configureSupportedLanguages([.chinese, .english])
        #expect(locale.preference == .system)
        #expect(locale.language == .english)
        #expect(changes.withLock { $0 } == 2)

        // Re-initializing before opting in must not leave an unconfigured app in Hungarian,
        // and calling configureSupportedLanguages restores the saved preference from defaults.
        let relaunched = ModaLocale(
            defaults: defaults,
            preferredLanguages: { ["en-US"] },
            notificationCenter: center,
            observeSystemLocaleChanges: false
        )
        #expect(relaunched.preference == .system)
        #expect(relaunched.language == .english)
        relaunched.configureSupportedLanguages([.chinese, .english, .japanese, .hungarian])
        #expect(relaunched.preference == .hungarian)
        #expect(relaunched.language == .hungarian)
    }

    @Test("Bundle lookup follows target -> English -> key fallback and preserves zh-Hans overrides")
    func bundleFallbackChain() throws {
        let (root, bundle) = try makeTempBundle(files: [
            "zh-Hans": [
                "IntentTitle": "开始捕捉",
            ],
            "en": [
                "仅英文键": "English Only Value",
                "完整键": "Full English",
                "格式化 %@": "Format %@",
                "IntentTitle": "Start Capture",
            ],
            "ja": [
                "完整键": "日本語の値",
                "格式化 %@": "形式 %@",
            ],
            "hu": [
                "完整键": "Magyar érték",
                "格式化 %@": "Formátum: %@",
            ],
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        let suite = "ModaLocaleBundle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let locale = ModaLocale(
            defaults: defaults,
            preferredLanguages: { ["en-US"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )

        locale.preference = .japanese
        #expect(locale.localized("完整键", bundle: bundle) == "日本語の値")
        #expect(locale.localized("仅英文键", bundle: bundle) == "English Only Value")
        #expect(locale.localized("缺失键", bundle: bundle) == "缺失键")
        #expect(locale.format("格式化 %@", bundle: bundle, arguments: ["OK"]) == "形式 OK")

        locale.preference = .hungarian
        #expect(locale.localized("完整键", bundle: bundle) == "Magyar érték")
        #expect(locale.localized("仅英文键", bundle: bundle) == "English Only Value")
        #expect(locale.localized("通用", bundle: bundle) == "Általános")
        #expect(locale.format("格式化 %@", bundle: bundle, arguments: ["OK"]) == "Formátum: OK")

        locale.preference = .chinese
        #expect(locale.localized("IntentTitle", bundle: bundle) == "开始捕捉")
        #expect(locale.localized("完整键", bundle: bundle) == "完整键")
    }

    @Test("ModaClientUserAgent emits ja and hu language codes")
    func clientUserAgentJaAndHu() {
        let suite = "ModaLocaleUA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let os = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        #expect(ModaClientUserAgent.languageCode(for: .japanese) == "ja")
        #expect(ModaClientUserAgent.languageCode(for: .hungarian) == "hu")

        let locale = ModaLocale(
            defaults: defaults,
            preferredLanguages: { ["en-US"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        locale.preference = .japanese
        #expect(
            ModaClientUserAgent.makeClientUserAgent(
                name: "modaShot",
                version: "0.26.0",
                osVersion: os,
                architecture: "arm64",
                locale: locale
            ) == "modaShot/0.26.0 (macOS/27.3; arm64; ja)"
        )
        locale.preference = .hungarian
        #expect(
            ModaClientUserAgent.makeClientUserAgent(
                name: "modaShot",
                version: "0.26.0",
                osVersion: os,
                architecture: "arm64",
                locale: locale
            ) == "modaShot/0.26.0 (macOS/27.3; arm64; hu)"
        )
    }

    @Test("Built-in core, app menu, and ecosystem catalog have complete ja and hu translations")
    @MainActor
    func coreMenuAndCatalogCompleteness() {
        _ = NSApplication.shared
        assertTableCompleteness(
            "ModaLocale.builtInTranslations",
            translations: ModaLocale.builtInTranslations,
            english: ModaLocale.builtInEnglish
        )
        assertTableCompleteness(
            "ModaAppMenuLocalization",
            translations: ModaAppMenuLocalization.table.translations,
            english: ModaAppMenuLocalization.table.english
        )

        let suite = "ModaLocaleCatalog.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let ja = ModaLocale(defaults: defaults, preferredLanguages: { ["ja-JP"] }, observeSystemLocaleChanges: false, supportedLanguages: ModaLanguage.allConcrete)
        let hu = ModaLocale(defaults: defaults, preferredLanguages: { ["hu-HU"] }, observeSystemLocaleChanges: false, supportedLanguages: ModaLanguage.allConcrete)
        #expect(ja.language == .japanese)
        #expect(hu.language == .hungarian)

        for product in ModaEcosystemCatalog.builtinProducts {
            let jaSummary = product.localizedSummaries?["ja"]
            let huSummary = product.localizedSummaries?["hu"]
            #expect(jaSummary != nil && !jaSummary!.isEmpty, "Missing ja summary for \(product.slug)")
            #expect(huSummary != nil && !huSummary!.isEmpty, "Missing hu summary for \(product.slug)")
            #expect(product.summary(in: ja) == jaSummary)
            #expect(product.summary(in: hu) == huSummary)
        }

        let builtJA = ModaAppMenuBuilder(appName: "modaShot", locale: ja).buildMenuSet()
        #expect(builtJA.mainMenu.items.map(\.title) == ["modaShot", "編集", "ウインドウ", "ヘルプ"])
        #expect(builtJA.appMenu.items.last?.title == "modaShot を終了")
        #expect(builtJA.helpMenu.items.first?.title == "modaShot ヘルプ")

        let builtHU = ModaAppMenuBuilder(appName: "modaShot", locale: hu).buildMenuSet()
        #expect(builtHU.mainMenu.items.map(\.title) == ["modaShot", "Szerkesztés", "Ablak", "Súgó"])
        #expect(builtHU.appMenu.items.last?.title == "Kilépés: modaShot")
        #expect(builtHU.helpMenu.items.first?.title == "modaShot súgó")
    }
}
