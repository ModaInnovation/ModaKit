import Foundation
import ModaAppCore

public enum DiagnosticRedactor {
    private static let sensitiveTokens: Set<String> = [
        "query", "input", "title", "description", "name",
        "clipboard", "pasteboard", "path", "username", "user",
        "uuid", "serial", "ip", "mac", "ssid",
        "token", "secret", "password", "passwd", "pwd",
        "credential", "credentials", "cookie", "cookies",
        "email", "phone", "host", "hostname",
        "authorization", "auth", "bearer", "jwt", "session",
        "apikey", "privatekey", "accesskey", "secretkey",
    ]

    private static let sensitiveTokenPairs: Set<String> = [
        "api:key",
        "private:key",
        "access:key",
        "secret:key",
        "signing:key",
        "client:secret",
        "auth:header",
    ]

    private struct PatternRule {
        let name: String
        let regex: NSRegularExpression
        let replacement: String
    }

    private static let patternRules: [PatternRule] = {
        let defs: [(String, String, String, NSRegularExpression.Options)] = [
            (
                "auth_header",
                #"\b(authorization\s*[:=]\s*(?:Bearer|Basic|Token)\s+)[A-Za-z0-9\-._~+/]{6,}=*"#,
                "$1[REDACTED]",
                [.caseInsensitive]
            ),
            (
                "basic_or_token_credential",
                #"\b(?i:Basic|Token)\s+(?=[A-Za-z0-9\-._~+/=]*(?:[0-9+/=]|_[A-Za-z0-9]|[a-z][A-Z][A-Z]|[A-Z]{2,}[a-z]))[A-Za-z0-9\-._~+/]{16,}=*"#,
                "[REDACTED_TOKEN]",
                []
            ),
            (
                "inline_secret",
                #"\b(api[_-]?key|access[_-]?token|refresh[_-]?token|auth[_-]?token|client[_-]?secret|password|passwd|secret[_-]?key)\s*([:=])\s*["']?(?!\[REDACTED(?:_[A-Z_]+)?\])([^\s"',;)}\]]{4,})["']?"#,
                "$1$2[REDACTED]",
                [.caseInsensitive]
            ),
            (
                "email",
                #"\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b"#,
                "[REDACTED_EMAIL]",
                []
            ),
        ]
        return defs.compactMap { name, pattern, replacement, options in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            return PatternRule(name: name, regex: regex, replacement: replacement)
        }
    }()

    private static let spacedUserPathRegex = try! NSRegularExpression(pattern: #"/Users/[^/\r\n"':,)]+(?=/)"#)
    private static let bareUserPathRegex = try! NSRegularExpression(pattern: #"/Users/[^/\s"':,)]+"#)
    private static let whitespaceCollapseRegex = try! NSRegularExpression(pattern: #"[\r\n\t]+"#)

    public static func isSensitiveKey(_ key: String) -> Bool {
        let tokens = keyTokens(key)
        guard !tokens.isEmpty else { return true }
        for token in tokens {
            if sensitiveTokens.contains(token) { return true }
        }
        if tokens.count >= 2 {
            for index in 0..<(tokens.count - 1) {
                if sensitiveTokenPairs.contains("\(tokens[index]):\(tokens[index + 1])") {
                    return true
                }
            }
        }
        let collapsed = tokens.joined()
        for suffix in sensitiveTokens where suffix.count >= 4 {
            if collapsed.hasSuffix(suffix) { return true }
        }
        return false
    }

    private static func keyTokens(_ key: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        let scalars = Array(key.unicodeScalars)
        for index in scalars.indices {
            let scalar = scalars[index]
            if !CharacterSet.alphanumerics.contains(scalar) {
                if !current.isEmpty {
                    tokens.append(current.lowercased())
                    current = ""
                }
                continue
            }
            let isUpper = CharacterSet.uppercaseLetters.contains(scalar)
            let prevIsLower = index > 0 && CharacterSet.lowercaseLetters.contains(scalars[index - 1])
            let nextIsLower = index + 1 < scalars.count && CharacterSet.lowercaseLetters.contains(scalars[index + 1])
            if isUpper && !current.isEmpty && (prevIsLower || (nextIsLower && current.count > 1)) {
                tokens.append(current.lowercased())
                current = ""
            }
            current.unicodeScalars.append(scalar)
        }
        if !current.isEmpty { tokens.append(current.lowercased()) }
        return tokens
    }

    public static func sanitizePath(_ text: String, home: String = NSHomeDirectory()) -> String {
        var result = text
        if !home.isEmpty && home != "/" {
            result = result.replacingOccurrences(of: home, with: "~")
        }
        let fullRange1 = NSRange(result.startIndex..., in: result)
        result = spacedUserPathRegex.stringByReplacingMatches(in: result, range: fullRange1, withTemplate: "~")
        let fullRange2 = NSRange(result.startIndex..., in: result)
        result = bareUserPathRegex.stringByReplacingMatches(in: result, range: fullRange2, withTemplate: "~")
        return result
    }

    public static func redactSensitivePatterns(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = ModaSecretRedactor.redact(text) { category in
            switch category {
            case .privateKey: "[REDACTED_PRIVATE_KEY]"
            case .envSecret: "[REDACTED]"
            default: "[REDACTED_TOKEN]"
            }
        }
        for rule in patternRules {
            let range = NSRange(result.startIndex..., in: result)
            result = rule.regex.stringByReplacingMatches(in: result, range: range, withTemplate: rule.replacement)
        }
        return result
    }

    public static func sanitizeValue(
        _ value: String,
        maxLength: Int = 160,
        home: String = NSHomeDirectory()
    ) -> String {
        let redacted = redactSensitivePatterns(sanitizePath(value, home: home))
        let range = NSRange(redacted.startIndex..., in: redacted)
        let collapsed = whitespaceCollapseRegex
            .stringByReplacingMatches(in: redacted, range: range, withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxLength > 0, collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength)) + "…"
    }

    public static func sanitizeMultilineText(
        _ text: String,
        maxLength: Int? = nil,
        home: String = NSHomeDirectory()
    ) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let redacted = redactSensitivePatterns(sanitizePath(normalized, home: home))
        if let maxLength, maxLength > 0, redacted.count > maxLength {
            return String(redacted.prefix(maxLength)) + "…"
        }
        return redacted
    }

    public static func sanitizeFields(
        _ fields: [String: String],
        home: String = NSHomeDirectory()
    ) -> [String: String] {
        var clean: [String: String] = [:]
        for (key, value) in fields {
            guard !isSensitiveKey(key) else { continue }
            clean[key] = sanitizeValue(value, home: home)
        }
        return clean
    }

    public static func sanitizeLogText(_ text: String, home: String = NSHomeDirectory()) -> String {
        guard !text.isEmpty else { return "" }
        let pemMatches: [ModaSecretMatch]
        if text.contains("-----BEGIN "), text.contains("PRIVATE KEY-----"), text.contains("-----END ") {
            pemMatches = ModaSecretRedactor.matches(in: text).filter { $0.category == .privateKey }
        } else {
            pemMatches = []
        }
        let preScrubbed: String
        if pemMatches.isEmpty {
            preScrubbed = text
        } else {
            var scrubbed = String()
            scrubbed.reserveCapacity(text.utf8.count)
            var cursor = text.startIndex
            for match in pemMatches where match.range.lowerBound >= cursor {
                scrubbed.append(contentsOf: text[cursor..<match.range.lowerBound])
                scrubbed.append("[REDACTED_PRIVATE_KEY]")
                cursor = match.range.upperBound
            }
            scrubbed.append(contentsOf: text[cursor...])
            preScrubbed = scrubbed
        }

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = preScrubbed.split(separator: "\n", omittingEmptySubsequences: false)
        let sanitized: [String] = lines.compactMap { rawLine in
            let line = String(rawLine)
            if line.isEmpty { return "" }
            if let data = line.data(using: .utf8),
               let entry = try? decoder.decode(DiagnosticLogEntry.self, from: data) {
                let clean = DiagnosticLogEntry(
                    timestamp: entry.timestamp,
                    level: entry.level,
                    category: sanitizeValue(entry.category, maxLength: 40, home: home),
                    event: sanitizeValue(entry.event, maxLength: 64, home: home),
                    fields: sanitizeFields(entry.fields, home: home)
                )
                if let reencoded = try? encoder.encode(clean),
                   let str = String(data: reencoded, encoding: .utf8) {
                    return str
                }
            }
            if let data = line.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let cleanObject = sanitizeJSONObject(object, home: home)
                if let reencoded = try? JSONSerialization.data(
                    withJSONObject: cleanObject,
                    options: [.sortedKeys, .withoutEscapingSlashes]
                ),
                   let str = String(data: reencoded, encoding: .utf8) {
                    return str
                }
            }
            return sanitizeValue(line, maxLength: 512, home: home)
        }
        return sanitized.joined(separator: "\n")
    }

    public static func sanitizeJSONData(_ data: Data, home: String = NSHomeDirectory()) -> Data? {
        guard let raw = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        let cleaned = sanitizeJSONValue(raw, home: home)
        guard JSONSerialization.isValidJSONObject(cleaned) else {
            return nil
        }
        return try? JSONSerialization.data(
            withJSONObject: cleaned,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func sanitizeJSONObject(_ object: [String: Any], home: String) -> [String: Any] {
        var clean: [String: Any] = [:]
        for (key, value) in object {
            guard !isSensitiveKey(key) else { continue }
            clean[key] = sanitizeJSONValue(value, home: home)
        }
        return clean
    }

    private static func sanitizeJSONValue(_ value: Any, home: String) -> Any {
        if let dict = value as? [String: Any] {
            return sanitizeJSONObject(dict, home: home)
        }
        if let array = value as? [Any] {
            return array.map { sanitizeJSONValue($0, home: home) }
        }
        if let string = value as? String {
            return sanitizeMultilineText(string, home: home)
        }
        if value is NSNumber || value is Bool || value is NSNull {
            return value
        }
        return sanitizeValue(String(describing: value), home: home)
    }

    public static func detectSensitiveLeak(
        in text: String,
        home: String = NSHomeDirectory()
    ) -> String? {
        guard !text.isEmpty else { return nil }
        if !home.isEmpty && home != "/" && text.contains(home) {
            return "home_path"
        }
        let fullRange = NSRange(text.startIndex..., in: text)
        if bareUserPathRegex.firstMatch(in: text, range: fullRange) != nil {
            return "user_path"
        }
        if let first = ModaSecretRedactor.matches(in: text).first {
            switch first.category {
            case .privateKey: return "private_key"
            case .envSecret: return "inline_secret"
            default: return first.category.rawValue
            }
        }
        for rule in patternRules {
            let matches = rule.regex.matches(in: text, range: fullRange)
            for match in matches {
                if rule.name == "inline_secret",
                   let matchRange = Range(match.range, in: text),
                   text[matchRange].contains("[REDACTED") {
                    continue
                }
                return rule.name
            }
        }
        return nil
    }

    public static func errorFields(_ error: Error, home: String = NSHomeDirectory()) -> [String: String] {
        let nsError = error as NSError
        return [
            "errorDomain": sanitizeValue(nsError.domain, maxLength: 64, home: home),
            "errorCode": String(nsError.code),
        ]
    }

    public static func displayLabel(builtIn: Bool, externalIndex: Int) -> String {
        builtIn ? "builtin" : "external-\(externalIndex)"
    }

    public static func isInApplications(
        _ bundleURL: URL = Bundle.main.bundleURL,
        home: String = NSHomeDirectory()
    ) -> Bool {
        let path = bundleURL.standardizedFileURL.path
        let userApps = home.hasSuffix("/") ? home + "Applications/" : home + "/Applications/"
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApps)
    }
}
