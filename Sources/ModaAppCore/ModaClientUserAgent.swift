import Foundation

/// Pure, low-entropy client `User-Agent` helpers shared across Moda apps (including Sparkle
/// update checks and future Moda Hub requests).
///
/// Intentionally omits hardware models, memory, CPU counts, serial numbers, UUIDs, OS patch/build
/// numbers, and usage telemetry.
public enum ModaClientUserAgent {
    public static let defaultAppName = "ModaApp"
    public static let defaultVersion = "0.0.0"

    public static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public static func macOSMajorMinor(
        _ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        "\(version.majorVersion).\(version.minorVersion)"
    }

    /// Normalizes a locale or language tag to match `website/client-dims.js`.
    /// Checks `hk` before `hant`/`tw` so `zh-Hant-HK` resolves to `zh-HK`.
    public static func normalizedLanguageCode(_ identifier: String?) -> String? {
        guard let raw = identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != "*" else {
            return nil
        }
        let parts = raw
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .map(String.init)
        guard let primary = parts.first,
              primary.utf8.count == 2,
              primary.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) else {
            return nil
        }
        if primary == "zh" {
            let rest = parts.dropFirst()
            if rest.contains("hk") { return "zh-HK" }
            if rest.contains("tw") || rest.contains("hant") { return "zh-TW" }
            if rest.contains("cn") || rest.contains("hans") { return "zh-CN" }
            return "zh"
        }
        return primary
    }

    public static func resolvedLanguageCode(
        preferredLocalizations: [String],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String? {
        for candidate in preferredLocalizations {
            if let normalized = normalizedLanguageCode(candidate) {
                return normalized
            }
        }
        for candidate in preferredLanguages {
            if let normalized = normalizedLanguageCode(candidate) {
                return normalized
            }
        }
        return nil
    }

    public static func resolvedLanguageCode(
        bundle: Bundle = .main,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String? {
        resolvedLanguageCode(
            preferredLocalizations: bundle.preferredLocalizations,
            preferredLanguages: preferredLanguages
        )
    }

    public static func normalizedArchitecture(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else {
            return nil
        }
        switch value {
        case "arm", "arm64", "aarch64":
            return "arm64"
        case "x86", "x86_64", "amd64":
            return "x86_64"
        default:
            return nil
        }
    }

    public static func sanitizeProductName(_ raw: String?, fallback: String = defaultAppName) -> String {
        guard let raw else { return fallback }
        let cleaned = filterTokenScalars(raw)
        return cleaned.isEmpty ? fallback : cleaned
    }

    public static func sanitizeVersion(_ raw: String?, fallback: String = defaultVersion) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return fallback
        }
        let leading = trimmed.prefix { scalar in
            !scalar.isWhitespace
                && !scalar.isNewline
                && scalar != "/"
                && scalar != "("
                && scalar != ")"
                && scalar != ";"
        }
        let cleaned = filterTokenScalars(String(leading))
        return cleaned.isEmpty ? fallback : cleaned
    }

    public static func resolvedAppName(
        infoDictionary: [String: Any]?,
        fallback: String = defaultAppName
    ) -> String {
        let displayName = sanitizeProductName(
            infoDictionary?["CFBundleDisplayName"] as? String,
            fallback: ""
        )
        if !displayName.isEmpty { return displayName }

        let bundleName = sanitizeProductName(
            infoDictionary?["CFBundleName"] as? String,
            fallback: ""
        )
        if !bundleName.isEmpty { return bundleName }

        return fallback
    }

    public static func resolvedShortVersion(
        infoDictionary: [String: Any]?,
        fallback: String = defaultVersion
    ) -> String {
        sanitizeVersion(
            infoDictionary?["CFBundleShortVersionString"] as? String,
            fallback: fallback
        )
    }

    public static func environmentSuffix(
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = currentArchitecture,
        language: String? = nil,
        bundle: Bundle = .main,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        var components = ["macOS/\(macOSMajorMinor(osVersion))"]
        if let normalizedArch = normalizedArchitecture(architecture) {
            components.append(normalizedArch)
        }
        let resolvedLanguage = language != nil
            ? normalizedLanguageCode(language)
            : resolvedLanguageCode(bundle: bundle, preferredLanguages: preferredLanguages)
        if let resolvedLanguage {
            components.append(resolvedLanguage)
        }
        return "(\(components.joined(separator: "; ")))"
    }

    public static func makeClientUserAgent(
        name: String,
        version: String,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = currentArchitecture,
        language: String? = nil,
        bundle: Bundle = .main,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let safeName = sanitizeProductName(name)
        let safeVersion = sanitizeVersion(version)
        let suffix = environmentSuffix(
            osVersion: osVersion,
            architecture: architecture,
            language: language,
            bundle: bundle,
            preferredLanguages: preferredLanguages
        )
        return "\(safeName)/\(safeVersion) \(suffix)"
    }

    public static func makeClientUserAgent(
        bundle: Bundle = .main,
        nameOverride: String? = nil,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        architecture: String = currentArchitecture,
        language: String? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let info = bundle.infoDictionary
        let name = nameOverride.map { sanitizeProductName($0) }
            ?? resolvedAppName(infoDictionary: info)
        let version = resolvedShortVersion(infoDictionary: info)
        return makeClientUserAgent(
            name: name,
            version: version,
            osVersion: osVersion,
            architecture: architecture,
            language: language,
            bundle: bundle,
            preferredLanguages: preferredLanguages
        )
    }

    private static func filterTokenScalars(_ value: String) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(value.unicodeScalars.count)
        for scalar in value.unicodeScalars {
            let code = scalar.value
            let isAllowed = (code >= 0x30 && code <= 0x39) // 0-9
                || (code >= 0x41 && code <= 0x5A) // A-Z
                || (code >= 0x61 && code <= 0x7A) // a-z
                || code == 0x2E // .
                || code == 0x5F // _
                || code == 0x2D // -
            if isAllowed {
                result.append(scalar)
            }
        }
        return String(result)
    }
}
