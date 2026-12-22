import CryptoKit
import Foundation

public struct ModaUpdateConfigurationIssue: Equatable, Hashable, Sendable, CustomStringConvertible {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case missing
        case invalidType
        case invalidURL
        case insecureScheme
        case forbiddenHost
        case invalidPublicKey
        case invalidValue
    }

    public let key: String
    public let kind: Kind
    public let message: String

    public init(key: String, kind: Kind, message: String) {
        self.key = key
        self.kind = kind
        self.message = message
    }

    public var description: String {
        "\(key): \(message)"
    }
}

public enum ModaUpdateConfigurationValidator {
    public static let feedURLKey = "SUFeedURL"
    public static let publicEDKey = "SUPublicEDKey"
    public static let requireSignedFeedKey = "SURequireSignedFeed"
    public static let requireFeedBundleIdentifierKey = "SURequireFeedBundleIdentifier"
    public static let verifyUpdateBeforeExtractionKey = "SUVerifyUpdateBeforeExtraction"
    public static let allowsAutomaticUpdatesKey = "SUAllowsAutomaticUpdates"
    public static let enableSystemProfilingKey = "SUEnableSystemProfiling"
    public static let scheduledCheckIntervalKey = "SUScheduledCheckInterval"
    public static let enableAutomaticChecksKey = "SUEnableAutomaticChecks"

    private static let requiredBooleanValues: [(key: String, expected: Bool)] = [
        (requireSignedFeedKey, true),
        (requireFeedBundleIdentifierKey, true),
        (verifyUpdateBeforeExtractionKey, true),
        (allowsAutomaticUpdatesKey, false),
        (enableSystemProfilingKey, false),
    ]

    /// Validates a full Sparkle `Info.plist` dictionary against Moda Innovation's
    /// security and privacy baseline.
    public static func validate(
        infoDictionary: [String: Any]?,
        forbidGitHubFeed: Bool = false
    ) -> [ModaUpdateConfigurationIssue] {
        var issues = validateStartup(
            infoDictionary: infoDictionary,
            forbidGitHubFeed: forbidGitHubFeed
        )
        let info = infoDictionary ?? [:]
        for requirement in requiredBooleanValues {
            if let issue = validateBoolean(in: info, key: requirement.key, expected: requirement.expected) {
                issues.append(issue)
            }
        }
        if let issue = validateScheduledCheckInterval(in: info) {
            issues.append(issue)
        }
        if let issue = validateOptionalBoolean(in: info, key: enableAutomaticChecksKey) {
            issues.append(issue)
        }
        return issues
    }

    /// Validates a bundle's `Info.plist` dictionary against Moda Innovation's
    /// security and privacy baseline.
    public static func validate(
        bundle: Bundle,
        forbidGitHubFeed: Bool = false
    ) -> [ModaUpdateConfigurationIssue] {
        validate(infoDictionary: bundle.infoDictionary, forbidGitHubFeed: forbidGitHubFeed)
    }

    /// Validates the minimum keys required for Sparkle to start (`SUFeedURL` and `SUPublicEDKey`).
    public static func validateStartup(
        infoDictionary: [String: Any]?,
        forbidGitHubFeed: Bool = false
    ) -> [ModaUpdateConfigurationIssue] {
        let info = infoDictionary ?? [:]
        var issues: [ModaUpdateConfigurationIssue] = []
        if let issue = validateFeedURL(in: info, forbidGitHubFeed: forbidGitHubFeed) {
            issues.append(issue)
        }
        if let issue = validatePublicEDKey(in: info) {
            issues.append(issue)
        }
        return issues
    }

    private static func validateFeedURL(
        in info: [String: Any],
        forbidGitHubFeed: Bool
    ) -> ModaUpdateConfigurationIssue? {
        guard let rawValue = info[feedURLKey] else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .missing,
                message: "Missing value"
            )
        }
        guard let value = rawValue as? String else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .invalidType,
                message: "Must be a string"
            )
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .missing,
                message: "Missing value"
            )
        }
        guard !value.contains(where: { $0.isWhitespace || $0.isNewline }),
              !value.contains("$("),
              !value.contains("${"),
              !value.contains("<"),
              !value.contains(">"),
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              !scheme.isEmpty else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .invalidURL,
                message: "Must be a valid URL"
            )
        }
        guard scheme == "https" else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .insecureScheme,
                message: "Must use HTTPS"
            )
        }
        guard components.user == nil,
              components.password == nil,
              components.fragment == nil else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .invalidURL,
                message: "Must not contain credentials or fragments"
            )
        }
        guard let host = components.percentEncodedHost,
              isValidDNSHost(host) else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .invalidURL,
                message: "Must include a valid host"
            )
        }
        guard !components.path.split(separator: "/").isEmpty else {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .invalidURL,
                message: "Must include a feed resource path"
            )
        }
        if forbidGitHubFeed && isGitHubHost(host) {
            return ModaUpdateConfigurationIssue(
                key: feedURLKey,
                kind: .forbiddenHost,
                message: "GitHub hosts are not allowed for this feed"
            )
        }
        return nil
    }

    private static func validatePublicEDKey(in info: [String: Any]) -> ModaUpdateConfigurationIssue? {
        guard let rawValue = info[publicEDKey] else {
            return ModaUpdateConfigurationIssue(
                key: publicEDKey,
                kind: .missing,
                message: "Missing value"
            )
        }
        guard let value = rawValue as? String else {
            return ModaUpdateConfigurationIssue(
                key: publicEDKey,
                kind: .invalidType,
                message: "Must be a string"
            )
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ModaUpdateConfigurationIssue(
                key: publicEDKey,
                kind: .missing,
                message: "Missing value"
            )
        }
        let ed25519Identity = Data([0x01] + Array(repeating: 0x00, count: 31))
        guard trimmed == value,
              let keyData = Data(base64Encoded: value),
              keyData.count == 32,
              keyData.base64EncodedString() == value,
              keyData.contains(where: { $0 != 0 }),
              keyData.contains(where: { $0 != 0xFF }),
              keyData != ed25519Identity,
              (try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)) != nil else {
            return ModaUpdateConfigurationIssue(
                key: publicEDKey,
                kind: .invalidPublicKey,
                message: "Must be a valid 32-byte base64 Ed25519 public key"
            )
        }
        return nil
    }

    private static func validateBoolean(
        in info: [String: Any],
        key: String,
        expected: Bool
    ) -> ModaUpdateConfigurationIssue? {
        guard let rawValue = info[key] else {
            return ModaUpdateConfigurationIssue(
                key: key,
                kind: .missing,
                message: "Missing value"
            )
        }
        guard let number = rawValue as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return ModaUpdateConfigurationIssue(
                key: key,
                kind: .invalidType,
                message: "Must be a boolean"
            )
        }
        let actual = number.boolValue
        guard actual == expected else {
            return ModaUpdateConfigurationIssue(
                key: key,
                kind: .invalidValue,
                message: "Must be \(expected)"
            )
        }
        return nil
    }

    private static func validateOptionalBoolean(
        in info: [String: Any],
        key: String
    ) -> ModaUpdateConfigurationIssue? {
        guard let rawValue = info[key] else {
            return nil
        }
        guard let number = rawValue as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return ModaUpdateConfigurationIssue(
                key: key,
                kind: .invalidType,
                message: "Must be a boolean"
            )
        }
        return nil
    }

    private static func validateScheduledCheckInterval(in info: [String: Any]) -> ModaUpdateConfigurationIssue? {
        guard let rawValue = info[scheduledCheckIntervalKey] else {
            return nil
        }
        guard let number = rawValue as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return ModaUpdateConfigurationIssue(
                key: scheduledCheckIntervalKey,
                kind: .invalidType,
                message: "Must be an integer"
            )
        }
        if CFNumberIsFloatType(number) {
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite, doubleValue.rounded() == doubleValue else {
                return ModaUpdateConfigurationIssue(
                    key: scheduledCheckIntervalKey,
                    kind: .invalidType,
                    message: "Must be an integer"
                )
            }
            guard doubleValue >= 3600 else {
                return ModaUpdateConfigurationIssue(
                    key: scheduledCheckIntervalKey,
                    kind: .invalidValue,
                    message: "Must be at least 3600 seconds"
                )
            }
            return nil
        }
        guard number.int64Value >= 3600 else {
            return ModaUpdateConfigurationIssue(
                key: scheduledCheckIntervalKey,
                kind: .invalidValue,
                message: "Must be at least 3600 seconds"
            )
        }
        return nil
    }

    private static func isValidDNSHost(_ host: String) -> Bool {
        var normalized = host
        if normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty,
              normalized.count <= 253,
              !normalized.hasPrefix("."),
              !normalized.contains("..") else {
            return false
        }
        let labels = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else {
            return false
        }
        return labels.allSatisfy { label in
            guard !label.isEmpty,
                  label.count <= 63,
                  label.first != "-",
                  label.last != "-" else {
                return false
            }
            return label.unicodeScalars.allSatisfy { scalar in
                (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                    || (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                    || (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                    || scalar.value == 0x2D // -
            }
        }
    }

    private static func isGitHubHost(_ host: String) -> Bool {
        var normalized = host.lowercased()
        if normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        return normalized == "github.com"
            || normalized.hasSuffix(".github.com")
            || normalized == "githubusercontent.com"
            || normalized.hasSuffix(".githubusercontent.com")
            || normalized == "github.io"
            || normalized.hasSuffix(".github.io")
            || normalized == "githubassets.com"
            || normalized.hasSuffix(".githubassets.com")
    }
}
