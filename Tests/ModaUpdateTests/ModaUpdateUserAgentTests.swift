import CryptoKit
import Foundation
import ModaAppCore
import Sparkle
import Testing
@testable import ModaUpdate

private func makeLocale(
    _ language: ModaLanguage,
    preferredLanguages: [String] = ["en-US"]
) -> (suiteName: String, defaults: UserDefaults, locale: ModaLocale) {
    let suiteName = "ModaUpdateUserAgentTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    let locale = ModaLocale(defaults: defaults, preferredLanguages: { preferredLanguages })
    return (suiteName, defaults, locale)
}

private func makeTempBundle(info: [String: Any], createExecutable: Bool = false) throws -> (root: URL, bundle: Bundle) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ModaUpdateUATest-\(UUID().uuidString)", isDirectory: true)
    let appURL = root.appendingPathComponent("TestApp.app", isDirectory: true)
    let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

    if createExecutable, let executableName = info["CFBundleExecutable"] as? String {
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        let executableURL = macOSURL.appendingPathComponent(executableName)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executableURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: executableURL.path
        )
    }

    let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

    let bundle = try #require(Bundle(url: appURL))
    return (root, bundle)
}

private func firstRegexCapture(_ pattern: String, in input: String, group: Int = 1) throws -> String? {
    let regex = try NSRegularExpression(pattern: pattern)
    let range = NSRange(input.startIndex..., in: input)
    guard let match = regex.firstMatch(in: input, range: range),
          match.numberOfRanges > group,
          let captureRange = Range(match.range(at: group), in: input) else {
        return nil
    }
    return String(input[captureRange])
}

private func matchesRegex(_ pattern: String, in input: String) throws -> Bool {
    let regex = try NSRegularExpression(pattern: pattern)
    let range = NSRange(input.startIndex..., in: input)
    return regex.firstMatch(in: input, range: range) != nil
}

@Suite("ModaUpdateUserAgent & privacy disclosure")
struct ModaUpdateUserAgentTests {
    @Test("Formats Sparkle UA matching website stats.js and client-dims.js parsers")
    func sparkleUserAgentFormatAndRegexAlignment() throws {
        let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 2)
        let ua = ModaUpdateUserAgent.makeSparkleUserAgent(
            appName: "modaShot",
            shortVersion: "0.20.0",
            sparkleVersion: "2.11.0",
            osVersion: os,
            architecture: "arm64",
            language: "zh-CN"
        )
        #expect(ua == "modaShot/0.20.0 Sparkle/2.11.0 (macOS/15.4; arm64; zh-CN)")

        // website/stats.js extraction & classification regexes
        #expect(try firstRegexCapture(#"/(\d{1,4}\.\d{1,4}\.\d{1,4}) Sparkle/"#, in: ua) == "0.20.0")
        #expect(try matchesRegex(#"Sparkle/"#, in: ua))

        // website/client-dims.js parseForwardMacTail regex
        let tailPattern = #"\(\s*macOS/(\d{1,2}(?:\.\d{1,2})?)(?:\.\d+)?(?:\s*;\s*([^;)]+))?(?:\s*;\s*([^;)]+))?\s*\)"#
        let tailRegex = try NSRegularExpression(pattern: tailPattern, options: [.caseInsensitive])
        let match = try #require(tailRegex.firstMatch(in: ua, range: NSRange(ua.startIndex..., in: ua)))
        let osRange = try #require(Range(match.range(at: 1), in: ua))
        let archRange = try #require(Range(match.range(at: 2), in: ua))
        let langRange = try #require(Range(match.range(at: 3), in: ua))
        #expect(String(ua[osRange]) == "15.4")
        #expect(String(ua[archRange]) == "arm64")
        #expect(String(ua[langRange]) == "zh-CN")
    }

    @Test("Includes only macOS major.minor without patch or build numbers")
    func osVersionOmitsPatchAndBuild() {
        let cases: [(OperatingSystemVersion, String, String)] = [
            (OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 2), "macOS/15.4", "15.4.2"),
            (OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 1), "macOS/26.2", "26.2.1"),
            (OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0), "macOS/27.3", "27.3.0"),
        ]
        for (version, expected, forbidden) in cases {
            let ua = ModaUpdateUserAgent.makeSparkleUserAgent(
                appName: "modaBar",
                shortVersion: "1.0.0",
                sparkleVersion: "2.11.0",
                osVersion: version,
                architecture: "arm64",
                language: "en"
            )
            #expect(ua.contains("(\(expected);"))
            #expect(!ua.contains(forbidden))
        }
    }

    @Test("Handles arm64 and x86_64 architecture tokens and matches compile-time architecture")
    func architectureHandling() {
        #if arch(arm64)
        #expect(ModaUpdateUserAgent.currentArchitecture == "arm64")
        #expect(ModaClientUserAgent.currentArchitecture == "arm64")
        #elseif arch(x86_64)
        #expect(ModaUpdateUserAgent.currentArchitecture == "x86_64")
        #expect(ModaClientUserAgent.currentArchitecture == "x86_64")
        #endif

        let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0)
        #expect(ModaClientUserAgent.environmentSuffix(osVersion: os, architecture: "arm64", language: "en") == "(macOS/15.4; arm64; en)")
        #expect(ModaClientUserAgent.environmentSuffix(osVersion: os, architecture: "x86_64", language: "en") == "(macOS/15.4; x86_64; en)")
        #expect(ModaClientUserAgent.normalizedArchitecture("arm") == "arm64")
        #expect(ModaClientUserAgent.normalizedArchitecture("aarch64") == "arm64")
        #expect(ModaClientUserAgent.normalizedArchitecture("x86") == "x86_64")
        #expect(ModaClientUserAgent.normalizedArchitecture("amd64") == "x86_64")
        #expect(ModaClientUserAgent.normalizedArchitecture("unknown") == nil)
        #expect(ModaClientUserAgent.environmentSuffix(osVersion: os, architecture: "unknown", language: "en") == "(macOS/15.4; en)")
    }

    @Test("Normalizes language codes to match website/client-dims.js, strips ICU suffixes, and rejects malformed separators")
    func languageNormalizationAndFallback() {
        let cases: [(String?, String?)] = [
            ("zh-Hans", "zh-CN"),
            ("zh-Hans-CN", "zh-CN"),
            ("zh-Hans-SG", "zh-CN"),
            ("zh-CN", "zh-CN"),
            ("zh_CN", "zh-CN"),
            ("zh_CN@calendar=gregorian", "zh-CN"),
            ("zh-Hant", "zh-TW"),
            ("zh-Hant-TW", "zh-TW"),
            ("zh-TW", "zh-TW"),
            ("zh_TW", "zh-TW"),
            ("zh-HK", "zh-HK"),
            ("zh-Hant-HK", "zh-HK"),
            ("zh-Hant-HK@rg=hkzzzz", "zh-HK"),
            ("zh_HK", "zh-HK"),
            ("zh", "zh"),
            ("en-US", "en"),
            ("en_GB", "en"),
            ("en_US@currency=USD", "en"),
            ("en", "en"),
            ("ja-JP", "ja"),
            ("ja-JP@calendar=japanese", "ja"),
            ("ko-KR", "ko"),
            ("de-DE", "de"),
            ("fr-FR", "fr"),
            ("es-419", "es"),
            ("@calendar=gregorian", nil),
            ("-en", nil),
            ("_zh-CN", nil),
            ("en-", nil),
            ("zh--CN", nil),
            ("Base", nil),
            ("*", nil),
            ("", nil),
            ("und", nil),
            ("123", nil),
        ]
        for (input, expected) in cases {
            #expect(ModaUpdateUserAgent.normalizedLanguageCode(input) == expected, "Input: \(String(describing: input))")
        }

        let resolved = ModaClientUserAgent.resolvedLanguageCode(
            preferredLocalizations: ["Base"],
            preferredLanguages: ["ja-JP", "en-US"]
        )
        #expect(resolved == "ja")
    }

    @Test("Uses ModaLocale resolved interface language even on bundles without .lproj resources")
    func modaLocaleOverridesBundlePreferredLocalizations() throws {
        let (root, bundle) = try makeTempBundle(info: [
            "CFBundleIdentifier": "com.modainnovation.test.nolproj",
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": "modaShot",
            "CFBundleShortVersionString": "0.21.0",
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        let (suiteName, defaults, locale) = makeLocale(
            .system,
            preferredLanguages: ["zh-Hans-CN", "en-US"]
        )
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0)
        #expect(ModaClientUserAgent.resolvedLanguageCode(locale: locale) == "zh-CN")
        #expect(ModaUpdateUserAgent.resolvedLanguageCode(locale: locale) == "zh-CN")

        let sparkleUA = ModaUpdateUserAgent.makeSparkleUserAgent(
            bundle: bundle,
            sparkleBundle: bundle,
            osVersion: os,
            architecture: "arm64",
            locale: locale
        )
        #expect(sparkleUA.hasSuffix("; zh-CN)"))
        #expect(!sparkleUA.hasSuffix("; en)"))

        let clientUA = ModaClientUserAgent.makeClientUserAgent(
            bundle: bundle,
            osVersion: os,
            architecture: "arm64",
            locale: locale
        )
        #expect(clientUA.hasSuffix("; zh-CN)"))

        locale.preference = .english
        #expect(ModaClientUserAgent.resolvedLanguageCode(locale: locale) == "en")
        #expect(ModaUpdateUserAgent.makeSparkleUserAgent(
            bundle: bundle,
            sparkleBundle: bundle,
            osVersion: os,
            architecture: "arm64",
            locale: locale
        ).hasSuffix("; en)"))

        locale.preference = .chinese
        #expect(ModaClientUserAgent.resolvedLanguageCode(locale: locale) == "zh-CN")
        #expect(ModaUpdateUserAgent.makeSparkleUserAgent(
            bundle: bundle,
            sparkleBundle: bundle,
            osVersion: os,
            architecture: "arm64",
            locale: locale
        ).hasSuffix("; zh-CN)"))
    }

    @Test("Truncates invalid version/name chars without leaking build metadata or header injection")
    func sanitizationTruncatesAndFallsBack() throws {
        // M1: version truncation and digit requirement
        #expect(ModaClientUserAgent.sanitizeVersion("1.2.3 (456)") == "1.2.3")
        #expect(ModaClientUserAgent.sanitizeVersion("1.2.3+456") == "1.2.3")
        #expect(ModaClientUserAgent.sanitizeVersion("1.2.3+build.99") == "1.2.3")
        #expect(ModaClientUserAgent.sanitizeVersion("1.2.3\r\nX-Injected: 1") == "1.2.3")
        #expect(ModaClientUserAgent.sanitizeVersion("\r\n1.2.3") == "0.0.0")
        #expect(ModaClientUserAgent.sanitizeVersion("...") == "0.0.0")
        #expect(ModaClientUserAgent.sanitizeVersion("---") == "0.0.0")
        #expect(ModaClientUserAgent.sanitizeVersion("abc") == "0.0.0")
        #expect(ModaClientUserAgent.sanitizeVersion("+456") == "0.0.0")

        // M1: product name control/newline truncation and alphanumeric requirement
        #expect(ModaClientUserAgent.sanitizeProductName("Moda Hub") == "ModaHub")
        #expect(ModaClientUserAgent.sanitizeProductName("Moda / Bar (Beta)") == "ModaBarBeta")
        #expect(ModaClientUserAgent.sanitizeProductName("Moda\r\nX-Injected: 1") == "Moda")
        #expect(ModaClientUserAgent.sanitizeProductName("Moda\nEvil") == "Moda")
        #expect(ModaClientUserAgent.sanitizeProductName("\r\nX-Injected: 1") == "ModaApp")
        #expect(ModaClientUserAgent.sanitizeProductName("...") == "ModaApp")
        #expect(ModaClientUserAgent.sanitizeProductName("---") == "ModaApp")
        #expect(ModaClientUserAgent.sanitizeProductName("_._") == "ModaApp")

        let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 1)
        let injectedUA = ModaUpdateUserAgent.makeSparkleUserAgent(
            appName: "Moda\r\nX-Injected: 1",
            shortVersion: "1.2.3+456",
            sparkleVersion: "2.11.0",
            osVersion: os,
            architecture: "arm64",
            language: "zh-CN"
        )
        #expect(injectedUA == "Moda/1.2.3 Sparkle/2.11.0 (macOS/15.4; arm64; zh-CN)")

        #expect(ModaClientUserAgent.resolvedAppName(infoDictionary: [
            "CFBundleDisplayName": "Moda Shot",
            "CFBundleName": "FallbackName",
        ]) == "ModaShot")
        #expect(ModaClientUserAgent.resolvedAppName(infoDictionary: [
            "CFBundleDisplayName": "工具",
            "CFBundleName": "ModaTile",
        ]) == "ModaTile")
        #expect(ModaClientUserAgent.resolvedAppName(infoDictionary: [
            "CFBundleDisplayName": " / ",
            "CFBundleName": "",
        ]) == "ModaApp")

        #expect(ModaUpdateUserAgent.sparkleShortVersion == "2.11.0")

        let (root, emptyBundle) = try makeTempBundle(info: [
            "CFBundleIdentifier": "com.modainnovation.test.empty",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ModaUpdateUserAgent.resolvedSparkleShortVersion(bundle: emptyBundle) == "2.0")

        let bundleUA = ModaUpdateUserAgent.makeSparkleUserAgent(
            bundle: emptyBundle,
            sparkleBundle: emptyBundle,
            osVersion: os,
            architecture: "arm64",
            language: "en-US"
        )
        #expect(bundleUA == "ModaApp/0.0.0 Sparkle/2.0 (macOS/15.4; arm64; en)")
    }

    @Test("ModaHub reuses environment suffix and client UA helper with safe nameOverride fallback")
    func modaHubReuseFormat() throws {
        let os = OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)
        let suffix = ModaUpdateUserAgent.environmentSuffix(
            osVersion: os,
            architecture: "arm64",
            language: "zh-CN"
        )
        #expect(suffix == "(macOS/26.2; arm64; zh-CN)")

        let directHubUA = ModaClientUserAgent.makeClientUserAgent(
            name: "ModaHub",
            version: "1.2.0",
            osVersion: os,
            architecture: "arm64",
            language: "zh-CN"
        )
        let forwardedHubUA = ModaUpdateUserAgent.makeClientUserAgent(
            name: "Moda Hub",
            version: "1.2.0",
            osVersion: os,
            architecture: "arm64",
            language: "zh-CN"
        )
        #expect(directHubUA == "ModaHub/1.2.0 (macOS/26.2; arm64; zh-CN)")
        #expect(forwardedHubUA == directHubUA)
        #expect(try matchesRegex(#"^(?:ModaHub/)|CFNetwork/"#, in: directHubUA))
        #expect(try !matchesRegex(#"Sparkle/"#, in: directHubUA))

        // L2: invalid/empty nameOverride falls back to bundle display/bundle name
        let (root, bundle) = try makeTempBundle(info: [
            "CFBundleIdentifier": "com.modainnovation.test.huboverride",
            "CFBundleDisplayName": "modaShot",
            "CFBundleShortVersionString": "0.20.0",
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        for badOverride in ["", "   ", "...", "\r\nEvil"] {
            let ua = ModaClientUserAgent.makeClientUserAgent(
                bundle: bundle,
                nameOverride: badOverride,
                osVersion: os,
                architecture: "arm64",
                language: "en"
            )
            #expect(ua == "modaShot/0.20.0 (macOS/26.2; arm64; en)", "Override: \(badOverride)")
        }

        let validOverrideUA = ModaClientUserAgent.makeClientUserAgent(
            bundle: bundle,
            nameOverride: "Moda Hub",
            osVersion: os,
            architecture: "arm64",
            language: "en"
        )
        #expect(validOverrideUA == "ModaHub/0.20.0 (macOS/26.2; arm64; en)")
    }

    @Test("UpdateCenter applies low-entropy UA, refreshes live on ModaLocale changes, and keeps profiling disabled")
    @MainActor
    func updateCenterAppliesUserAgentAndPreservesPrivacyBaseline() throws {
        let publicKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.modainnovation.modashot.uatest",
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": "modaShot",
            "CFBundleShortVersionString": "0.20.0",
            "CFBundleVersion": "20",
            "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "modaShot",
            ModaUpdateConfigurationValidator.feedURLKey: "https://updates.modainnovation.com/modashot/appcast.xml",
            ModaUpdateConfigurationValidator.publicEDKey: publicKey,
            ModaUpdateConfigurationValidator.requireSignedFeedKey: true,
            ModaUpdateConfigurationValidator.requireFeedBundleIdentifierKey: true,
            ModaUpdateConfigurationValidator.verifyUpdateBeforeExtractionKey: true,
            ModaUpdateConfigurationValidator.allowsAutomaticUpdatesKey: false,
            ModaUpdateConfigurationValidator.enableSystemProfilingKey: false,
            ModaUpdateConfigurationValidator.enableAutomaticChecksKey: false,
        ]
        let (root, bundle) = try makeTempBundle(info: info, createExecutable: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ModaUpdateConfigurationValidator.validate(bundle: bundle).isEmpty)

        var profilingEnabledInfo = info
        profilingEnabledInfo[ModaUpdateConfigurationValidator.enableSystemProfilingKey] = true
        let profilingIssues = ModaUpdateConfigurationValidator.validate(infoDictionary: profilingEnabledInfo)
        #expect(profilingIssues.contains { $0.key == ModaUpdateConfigurationValidator.enableSystemProfilingKey && $0.kind == .invalidValue })

        let suiteName = "ModaUpdateCenterUATest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (localeSuiteName, localeDefaults, locale) = makeLocale(
            .system,
            preferredLanguages: ["zh-Hans-CN", "en-US"]
        )
        defer { localeDefaults.removePersistentDomain(forName: localeSuiteName) }

        let center = UpdateCenter(bundle: bundle, defaults: defaults, locale: locale)
        let expectedInitialUA = ModaUpdateUserAgent.makeSparkleUserAgent(bundle: bundle, locale: locale)
        #expect(expectedInitialUA.hasSuffix("; zh-CN)"))

        let previewUpdater = center.makeUpdater()
        #expect(previewUpdater.userAgentString == expectedInitialUA)
        #expect(!previewUpdater.sendsSystemProfile)

        center.start()
        #expect(center.configuredUserAgentString == expectedInitialUA)
        #expect(center.configuredSendsSystemProfile == false)
        #expect(try firstRegexCapture(#"/(\d{1,4}\.\d{1,4}\.\d{1,4}) Sparkle/"#, in: expectedInitialUA) == "0.20.0")

        // Live refresh when ModaLocale changes at runtime
        locale.preference = .english
        let expectedEnglishUA = ModaUpdateUserAgent.makeSparkleUserAgent(bundle: bundle, locale: locale)
        #expect(expectedEnglishUA.hasSuffix("; en)"))
        #expect(center.configuredUserAgentString == expectedEnglishUA)
        #expect(center.configuredSendsSystemProfile == false)

        locale.preference = .chinese
        let expectedChineseUA = ModaUpdateUserAgent.makeSparkleUserAgent(bundle: bundle, locale: locale)
        #expect(expectedChineseUA.hasSuffix("; zh-CN)"))
        #expect(center.configuredUserAgentString == expectedChineseUA)
        #expect(center.configuredSendsSystemProfile == false)

        var permissionResponse: SUUpdatePermissionResponse?
        center.show(SPUUpdatePermissionRequest(systemProfile: [])) { permissionResponse = $0 }
        #expect(permissionResponse?.sendSystemProfile == false)
    }

    @Test("ModaUpdateView renders concise bilingual automatic update check disclosure")
    @MainActor
    func sharedUpdateViewDisclosureLocalization() {
        let (zhSuite, zhDefaults, zh) = makeLocale(.chinese)
        defer { zhDefaults.removePersistentDomain(forName: zhSuite) }
        let (enSuite, enDefaults, en) = makeLocale(.english)
        defer { enDefaults.removePersistentDomain(forName: enSuite) }
        let center = UpdateCenter(bundle: .main)

        let expectedZh = "自动检测更新时会附带应用版本、macOS 主次版本、芯片架构、界面语言，以及不含设备 ID 的周期活跃与安装周计数（不含个人或硬件信息）；关闭后不再自动联网检测。"
        let expectedEn = "Automatic update checks include the app version, macOS major.minor version, architecture, interface language, and device-ID-free period activity and install-week flags (no personal or hardware details). Turn off to stop automatic update requests."

        let zhView = ModaUpdateView(productSuffix: "Shot", center: center, autoStart: false, locale: zh)
        let enView = ModaUpdateView(productSuffix: "Shot", center: center, autoStart: false, locale: en)
        #expect(zhView.automaticChecksDisclosure == expectedZh)
        #expect(enView.automaticChecksDisclosure == expectedEn)
        _ = zhView.body
        _ = enView.body
    }
}
