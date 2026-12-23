import Foundation
import ModaAppCore
import Sparkle

/// Sparkle-specific low-entropy `User-Agent` builder backed by `ModaClientUserAgent` so Sparkle
/// update checks and future Moda Hub requests share a single implementation.
public enum ModaUpdateUserAgent {
    public static let defaultSparkleVersion = "2.0"

    public static var currentArchitecture: String {
        ModaClientUserAgent.currentArchitecture
    }

    public static var sparkleShortVersion: String {
        resolvedSparkleShortVersion(bundle: Bundle(for: SPUUpdater.self))
    }

    public static func resolvedSparkleShortVersion(bundle: Bundle) -> String {
        ModaClientUserAgent.sanitizeVersion(
            bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
            fallback: defaultSparkleVersion
        )
    }

    public static func normalizedLanguageCode(_ identifier: String?) -> String? {
        ModaClientUserAgent.normalizedLanguageCode(identifier)
    }

    public static func resolvedLanguageCode(locale: ModaLocale = .shared) -> String {
        ModaClientUserAgent.resolvedLanguageCode(locale: locale)
    }

    public static func environmentSuffix(
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = ModaClientUserAgent.currentArchitecture,
        language: String? = nil,
        locale: ModaLocale = .shared
    ) -> String {
        ModaClientUserAgent.environmentSuffix(
            osVersion: osVersion,
            architecture: architecture,
            language: language,
            locale: locale
        )
    }

    public static func makeClientUserAgent(
        name: String,
        version: String,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = ModaClientUserAgent.currentArchitecture,
        language: String? = nil,
        locale: ModaLocale = .shared
    ) -> String {
        ModaClientUserAgent.makeClientUserAgent(
            name: name,
            version: version,
            osVersion: osVersion,
            architecture: architecture,
            language: language,
            locale: locale
        )
    }

    public static func makeClientUserAgent(
        bundle: Bundle = .main,
        nameOverride: String? = nil,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = ModaClientUserAgent.currentArchitecture,
        language: String? = nil,
        locale: ModaLocale = .shared
    ) -> String {
        ModaClientUserAgent.makeClientUserAgent(
            bundle: bundle,
            nameOverride: nameOverride,
            osVersion: osVersion,
            architecture: architecture,
            language: language,
            locale: locale
        )
    }

    public static func makeSparkleUserAgent(
        appName: String,
        shortVersion: String,
        sparkleVersion: String? = nil,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = ModaClientUserAgent.currentArchitecture,
        language: String? = nil,
        locale: ModaLocale = .shared
    ) -> String {
        let safeAppName = ModaClientUserAgent.sanitizeProductName(appName)
        let safeShortVersion = ModaClientUserAgent.sanitizeVersion(shortVersion)
        let safeSparkleVersion = ModaClientUserAgent.sanitizeVersion(
            sparkleVersion ?? sparkleShortVersion,
            fallback: defaultSparkleVersion
        )
        let suffix = ModaClientUserAgent.environmentSuffix(
            osVersion: osVersion,
            architecture: architecture,
            language: language,
            locale: locale
        )
        return "\(safeAppName)/\(safeShortVersion) Sparkle/\(safeSparkleVersion) \(suffix)"
    }

    public static func makeSparkleUserAgent(
        bundle: Bundle = .main,
        sparkleBundle: Bundle? = nil,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = ModaClientUserAgent.currentArchitecture,
        language: String? = nil,
        locale: ModaLocale = .shared
    ) -> String {
        let info = bundle.infoDictionary
        let appName = ModaClientUserAgent.resolvedAppName(infoDictionary: info)
        let shortVersion = ModaClientUserAgent.resolvedShortVersion(infoDictionary: info)
        let resolvedSparkleVersion = sparkleBundle.map(resolvedSparkleShortVersion(bundle:))
            ?? sparkleShortVersion
        return makeSparkleUserAgent(
            appName: appName,
            shortVersion: shortVersion,
            sparkleVersion: resolvedSparkleVersion,
            osVersion: osVersion,
            architecture: architecture,
            language: language,
            locale: locale
        )
    }
}
