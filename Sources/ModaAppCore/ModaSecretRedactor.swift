import Darwin
import Foundation

public enum ModaSecretCategory: String, CaseIterable, Sendable, Hashable {
    case openAI, anthropic, openRouter, gemini, huggingFace, stripe
    case github, aws, slack, npm, jwt, bearerToken, privateKey, envSecret
    fileprivate var priority: Int { self == .privateKey ? 3 : (self == .bearerToken ? 1 : (self == .envSecret ? 0 : 2)) }
}

public struct ModaSecretMatch: Equatable, Hashable, Sendable {
    public let category: ModaSecretCategory
    public let range: Range<String.Index>
    public init(category: ModaSecretCategory, range: Range<String.Index>) { self.category = category; self.range = range }
}

public enum ModaSecretRedactor {
    private struct Rule: @unchecked Sendable {
        let category: ModaSecretCategory, markers: [StaticString], ci: Bool, regex: NSRegularExpression, valGroup: Int?, check: (@Sendable (String) -> Bool)?
        init(_ c: ModaSecretCategory, _ m: [StaticString], ci: Bool = false, _ p: String, _ g: Int? = nil, _ v: (@Sendable (String) -> Bool)? = nil) {
            category = c; markers = m; self.ci = ci; valGroup = g; check = v; regex = compile(p)
        }
    }

    private static let pemBegin: StaticString = "-----BEGIN "
    private static let pemEnd: StaticString = "-----END "
    private static let pemSuffix: StaticString = "PRIVATE KEY-----"
    private static let maxPEMLabel = 32, maxPEMBody = 16_384
    private static let envKeywords: [StaticString] = ["api_key", "secret", "token", "password", "private_key"]
    private static let placeholderPrefixes = ["your_", "your-", "your ", "my_", "my-", "insert_", "replace_", "enter_", "paste_", "todo", "placeholder", "dummy", "fake", "sample", "example", "xxx"]
    private static let placeholderExact: Set<String> = ["changeme", "change_me", "change-me", "replace_me", "replace-me", "replaceme", "example", "placeholder", "redacted", "masked", "none", "null", "nil", "true", "false", "undefined", "default", "unset"]

    private static let rules: [Rule] = [
        Rule(.openAI, ["sk-proj-", "sk-svcacct-"], #"(?<![A-Za-z0-9_\-])sk-(?:proj|svcacct)-([A-Za-z0-9_\-]{20,})(?![A-Za-z0-9_\-])"#, 1, isValidOpenAIPayload),
        Rule(.openAI, ["sk-"], #"(?<![A-Za-z0-9_\-])sk-([A-Za-z0-9]{20,})(?![A-Za-z0-9_\-])"#, 1, isValidLegacyOpenAIPayload),
        Rule(.anthropic, ["sk-ant-"], #"(?<![A-Za-z0-9_\-])sk-ant-(?:api|admin)\d{2}-[A-Za-z0-9_\-]{20,}(?![A-Za-z0-9_\-])"#),
        Rule(.openRouter, ["sk-or-v1-"], #"(?<![A-Za-z0-9_\-])sk-or-v1-[0-9a-fA-F]{32,}(?![A-Za-z0-9_\-])"#),
        Rule(.gemini, ["AIza"], #"(?<![A-Za-z0-9_\-])AIza[0-9A-Za-z\-_]{35}(?![A-Za-z0-9_\-])"#),
        Rule(.huggingFace, ["hf_"], #"(?<![A-Za-z0-9_\-])hf_[A-Za-z0-9]{20,}(?![A-Za-z0-9_\-])"#),
        Rule(.stripe, ["sk_live_", "sk_test_", "rk_live_", "rk_test_"], #"(?<![A-Za-z0-9_\-])(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{20,}(?![A-Za-z0-9_\-])"#),
        Rule(.github, ["ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_"], #"(?<![A-Za-z0-9_\-])(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,})(?![A-Za-z0-9_\-])"#),
        Rule(.aws, ["AKIA", "ASIA"], #"(?<![A-Za-z0-9_\-])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_\-])"#),
        Rule(.slack, ["xoxb-", "xoxa-", "xoxp-", "xoxr-", "xoxs-"], #"(?<![A-Za-z0-9_\-])xox[baprs]-[0-9A-Za-z\-]{10,}(?![A-Za-z0-9_\-])"#),
        Rule(.npm, ["npm_"], #"(?<![A-Za-z0-9_\-])npm_[A-Za-z0-9]{30,}(?![A-Za-z0-9_\-])"#),
        Rule(.jwt, [".eyJ"], #"(?<![A-Za-z0-9_\-])eyJ[A-Za-z0-9_\-]{4,}\.eyJ[A-Za-z0-9_\-]{4,}\.[A-Za-z0-9_\-]{4,}(?![A-Za-z0-9_\-])"#),
        Rule(.bearerToken, ["bearer"], ci: true, #"(?<![A-Za-z0-9_])(?i:Bearer)[ \t]+([A-Za-z0-9\-._~+/]{12,}=*)(?![A-Za-z0-9\-._~+/=])"#, 1, isValidBearerToken),
    ]

    private static let envRegex = compile(
        #"(?i:(?:API_KEY|SECRET|TOKEN|PASSWORD|PRIVATE_KEY))(?:_[A-Za-z0-9_]{0,24})?[ \t]*=[ \t]*(?:"([^"\r\n]*)"|'([^'\r\n]*)'|(\[[^\]\r\n]*\]|\$\{[^}\r\n]*\}|\{\{[^}\r\n]*\}\}|[^\s#"'`,;)}\]]+))"#
    )

    public static func matches(in text: String) -> [ModaSecretMatch] {
        guard !text.isEmpty else { return [] }
        var found: [ModaSecretMatch] = []
        var cachedNSRange: NSRange?
        func fullRange() -> NSRange {
            if let cachedNSRange { return cachedNSRange }
            let r = NSRange(text.startIndex..., in: text)
            cachedNSRange = r
            return r
        }

        let scan: (UnsafeBufferPointer<UInt8>?) -> Void = { bytes in
            if hasMarker(bytes, text, pemBegin),
               hasMarker(bytes, text, pemSuffix),
               hasMarker(bytes, text, pemEnd) {
                found.append(contentsOf: scanPEMPrivateKeys(in: text, bytes: bytes))
            }
            for rule in rules where rule.markers.contains(where: { rule.ci ? hasCIMarker(bytes, text, $0) : hasMarker(bytes, text, $0) }) {
                rule.regex.enumerateMatches(in: text, options: [], range: fullRange()) { res, _, _ in
                    guard let res, let range = Range(res.range, in: text) else { return }
                    if let g = rule.valGroup, let check = rule.check {
                        guard let vr = Range(res.range(at: g), in: text), check(String(text[vr])) else { return }
                    }
                    found.append(ModaSecretMatch(category: rule.category, range: range))
                }
            }
            if hasMarker(bytes, text, "="), envKeywords.contains(where: { hasCIMarker(bytes, text, $0) }) {
                envRegex.enumerateMatches(in: text, options: [], range: fullRange()) { res, _, _ in
                    guard let res, let g = [1, 2, 3].first(where: { res.range(at: $0).location != NSNotFound }),
                          let vr = Range(res.range(at: g), in: text),
                          !isPlaceholderValue(String(text[vr])) else { return }
                    found.append(ModaSecretMatch(category: .envSecret, range: vr))
                }
            }
        }

        if text.utf8.withContiguousStorageIfAvailable({ scan($0); return true }) == nil { scan(nil) }
        return found.sorted { $0.range.lowerBound != $1.range.lowerBound ? $0.range.lowerBound < $1.range.lowerBound : $0.range.upperBound < $1.range.upperBound }
    }

    public static func containsSecret(_ text: String) -> Bool { !matches(in: text).isEmpty }
    public static func redact(_ text: String, replacement: String = "[REDACTED]") -> String { redact(text, replacementForCategory: { _ in replacement }) }

    public static func redact(_ text: String, replacementForCategory: (ModaSecretCategory) -> String) -> String {
        let sorted = matches(in: text)
        guard !sorted.isEmpty else { return text }
        var merged: [ModaSecretMatch] = []
        merged.reserveCapacity(sorted.count)
        for m in sorted {
            if let last = merged.last, m.range.lowerBound < last.range.upperBound {
                merged[merged.count - 1] = ModaSecretMatch(category: m.category.priority > last.category.priority ? m.category : last.category, range: last.range.lowerBound..<max(last.range.upperBound, m.range.upperBound))
            } else { merged.append(m) }
        }
        var out = String(); out.reserveCapacity(text.utf8.count)
        var cursor = text.startIndex
        for m in merged { out.append(contentsOf: text[cursor..<m.range.lowerBound]); out.append(replacementForCategory(m.category)); cursor = m.range.upperBound }
        out.append(contentsOf: text[cursor...])
        return out
    }

    // Linear O(N) bounded PEM private key scanner without backtracking regexes.
    private static func scanPEMPrivateKeys(in text: String, bytes: UnsafeBufferPointer<UInt8>?) -> [ModaSecretMatch] {
        guard let bytes, let base = bytes.baseAddress else {
            var copy = text
            copy.makeContiguousUTF8()
            return copy.utf8.withContiguousStorageIfAvailable { scanPEMPrivateKeys(in: text, bytes: $0) } ?? []
        }
        let count = bytes.count
        var cursor = 0, endCursor = 0, lastByte = 0
        var lastIndex = text.utf8.startIndex
        var nextEnd: (lower: Int, upper: Int)?
        var results: [ModaSecretMatch] = []

        func index(at offset: Int) -> String.Index {
            let idx = text.utf8.index(lastIndex, offsetBy: offset - lastByte)
            lastByte = offset; lastIndex = idx
            return idx
        }
        func findNextEnd(from minStart: Int) -> (Int, Int)? {
            var pos = max(endCursor, minStart)
            while pos < count {
                guard let s = findBytes(base, count, from: pos, needle: pemEnd) else { endCursor = count; return nil }
                let labelStart = s + pemEnd.utf8CodeUnitCount
                if let end = pemHeaderEnd(base, count, labelStart: labelStart) { endCursor = end; return (s, end) }
                pos = labelStart
            }
            endCursor = count; return nil
        }

        while cursor < count {
            guard let begin = findBytes(base, count, from: cursor, needle: pemBegin) else { break }
            let labelStart = begin + pemBegin.utf8CodeUnitCount
            guard let headerEnd = pemHeaderEnd(base, count, labelStart: labelStart) else { cursor = labelStart; continue }
            let needsEnd = nextEnd.map { $0.lower < headerEnd } ?? true
            if needsEnd { nextEnd = findNextEnd(from: headerEnd) }
            guard let end = nextEnd else { break }
            if end.lower - headerEnd <= maxPEMBody {
                results.append(ModaSecretMatch(category: .privateKey, range: index(at: begin)..<index(at: end.upper)))
                cursor = end.upper; nextEnd = nil
            } else {
                cursor = headerEnd
                // A header cannot span a newline. Skip complete lines too far from
                // this END, keeping the full line at the inclusive byte limit.
                // Search once per END, even for input without line breaks.
                let earliestHeaderEnd = end.lower - maxPEMBody
                if needsEnd, let newline = bytes[headerEnd..<earliestHeaderEnd].suffix(maxPEMBody).lastIndex(of: 0x0A) {
                    cursor = newline + 1
                }
            }
        }
        return results
    }

    private static func pemHeaderEnd(_ base: UnsafePointer<UInt8>, _ count: Int, labelStart: Int) -> Int? {
        let suffixLen = pemSuffix.utf8CodeUnitCount
        let limit = min(count, labelStart + maxPEMLabel + suffixLen)
        guard limit >= labelStart + suffixLen,
              let s = findBytes(base, limit, from: labelStart, needle: pemSuffix) else { return nil }
        for i in labelStart..<s {
            let b = base[i]
            guard (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39) || b == 0x20 else { return nil }
        }
        return s + suffixLen
    }

    private static func findBytes(_ base: UnsafePointer<UInt8>, _ count: Int, from start: Int, needle: StaticString) -> Int? {
        let nLen = needle.utf8CodeUnitCount
        guard start < count, count - start >= nLen,
              let hit = memmem(base + start, count - start, needle.utf8Start, nLen) else { return nil }
        return UnsafePointer(hit.assumingMemoryBound(to: UInt8.self)) - base
    }

    private static func hasMarker(_ bytes: UnsafeBufferPointer<UInt8>?, _ text: String, _ needle: StaticString) -> Bool {
        guard let bytes, let base = bytes.baseAddress else {
            return text.contains(String(describing: needle))
        }
        // Most rules have no candidates. Use a byte search before comparing
        // multi-byte markers, and include the last possible start position.
        let length = needle.utf8CodeUnitCount
        guard length > 0, length <= bytes.count,
              let first = memchr(base, Int32(needle.utf8Start[0]), bytes.count - length + 1) else { return false }
        if length == 1 { return true }
        let start = UnsafePointer(first.assumingMemoryBound(to: UInt8.self)) - base
        return findBytes(base, bytes.count, from: start, needle: needle) != nil
    }

    private static func hasCIMarker(_ bytes: UnsafeBufferPointer<UInt8>?, _ text: String, _ lower: StaticString) -> Bool {
        guard let bytes, let base = bytes.baseAddress else {
            return text.range(of: String(describing: lower), options: .caseInsensitive) != nil
        }
        let nLen = lower.utf8CodeUnitCount
        guard bytes.count >= nLen else { return false }
        let nPtr = lower.utf8Start
        let lowerFirst = Int32(nPtr[0])
        let upperFirst = (lowerFirst >= 97 && lowerFirst <= 122) ? (lowerFirst - 32) : lowerFirst
        let limit = bytes.count - nLen
        func next(_ ch: Int32, from: Int) -> Int? {
            guard from <= limit, let hit = memchr(base + from, ch, limit - from + 1) else { return nil }
            return UnsafePointer(hit.assumingMemoryBound(to: UInt8.self)) - base
        }
        var pL = next(lowerFirst, from: 0), pU = upperFirst != lowerFirst ? next(upperFirst, from: 0) : nil
        while let cur = (pL != nil && pU != nil) ? min(pL!, pU!) : (pL ?? pU) {
            var j = 1
            while j < nLen {
                let b = base[cur + j]
                let lb: UInt8 = (b >= 0x41 && b <= 0x5A) ? (b &+ 32) : b
                if lb != nPtr[j] { break }
                j &+= 1
            }
            if j == nLen { return true }
            if pL == cur { pL = next(lowerFirst, from: cur + 1) }
            if pU == cur { pU = next(upperFirst, from: cur + 1) }
        }
        return false
    }

    @Sendable private static func isValidOpenAIPayload(_ payload: String) -> Bool {
        guard isValidLegacyOpenAIPayload(payload) else { return false }
        guard payload.contains("-") || payload.contains("_") else { return true }
        return payload.split(whereSeparator: { $0 == "-" || $0 == "_" }).contains { part in
            var hasL = false, hasD = false
            for b in part.utf8 {
                if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) { hasL = true }
                if b >= 0x30 && b <= 0x39 { hasD = true }
                if hasL && hasD { return true }
            }
            return false
        }
    }

    @Sendable private static func isValidLegacyOpenAIPayload(_ payload: String) -> Bool {
        guard payload.count >= 20, !isUUID(payload) else { return false }
        var hasL = false, digits = 0
        for b in payload.utf8 {
            if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) { hasL = true }
            if b >= 0x30 && b <= 0x39 { digits += 1 }
        }
        return hasL && digits >= 2 && shannonEntropy(payload) >= 3.0
    }

    @Sendable private static func isValidBearerToken(_ token: String) -> Bool {
        guard token.count >= 12, !isPlaceholderValue(token) else { return false }
        var hasL = false, hasU = false, hasD = false, hasSym = false, hasOther = false
        for b in token.utf8 {
            if b >= 0x61 && b <= 0x7A { hasL = true }
            else if b >= 0x41 && b <= 0x5A { hasU = true }
            else if b >= 0x30 && b <= 0x39 { hasD = true }
            else if b == 0x2B || b == 0x2F || b == 0x3D || b == 0x2E { hasSym = true }
            else { hasOther = true }
        }
        let classes = (hasL ? 1 : 0) + (hasU ? 1 : 0) + (hasD ? 1 : 0) + ((hasSym || hasOther) ? 1 : 0)
        return classes >= 2 && (hasD || hasSym || (token.count >= 20 && hasL && hasU && shannonEntropy(token) >= 3.2))
    }

    private static func isPlaceholderValue(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 4 else { return true }
        if (t.hasPrefix("<") && t.hasSuffix(">")) || (t.hasPrefix("${") && t.hasSuffix("}")) || (t.hasPrefix("{{") && t.hasSuffix("}}")) || (t.hasPrefix("[") && t.hasSuffix("]")) || isEnvVarReference(t) { return true }
        let lower = t.lowercased()
        return placeholderExact.contains(lower) || placeholderPrefixes.contains(where: lower.hasPrefix) || Set(lower).count == 1
    }

    private static func isEnvVarReference(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count >= 2, bytes[0] == 0x24 else { return false }
        let first = bytes[1]
        guard (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A) || first == 0x5F else { return false }
        return bytes.dropFirst(2).allSatisfy { b in
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || b == 0x5F
        }
    }

    private static func isUUID(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 36 else { return false }
        for (i, b) in bytes.enumerated() {
            if i == 8 || i == 13 || i == 18 || i == 23 { if b != 0x2D { return false } }
            else if !((b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)) { return false }
        }
        return true
    }

    private static func shannonEntropy(_ text: String) -> Double {
        let bytes = text.utf8
        guard !bytes.isEmpty else { return 0 }
        var counts = [Int](repeating: 0, count: 256)
        for b in bytes { counts[Int(b)] += 1 }
        let total = Double(bytes.count)
        return counts.reduce(0.0) { $1 > 0 ? $0 - (Double($1) / total) * log2(Double($1) / total) : $0 }
    }

    private static func compile(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern) }
        catch { preconditionFailure("Invalid ModaSecretRedactor pattern: \(pattern) (\(error))") }
    }
}
