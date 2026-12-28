import Foundation
import Testing
@testable import ModaAppCore

@Suite("ModaSecretRedactor")
struct ModaSecretRedactorTests {
    @Test("Matches and redacts all secret categories constructed at runtime")
    func matchesAllCategories() {
        let cases: [(ModaSecretCategory, String)] = [
            (.openAI, ["sk", "proj", "AbCdEf1234567890GhIjKl9876543210"].joined(separator: "-")),
            (.openAI, ["sk", "svcacct", "XyZ9876543210AbCdEf1234567890MnOp"].joined(separator: "-")),
            (.openAI, ["sk", "AbCdEf1234567890GhIjKl9876543210"].joined(separator: "-")),
            (.anthropic, ["sk", "ant", "api03", "AbCdEf1234567890GhIjKlMnOpQrStUv"].joined(separator: "-")),
            (.anthropic, ["sk", "ant", "admin01", "ZyXwVu9876543210AbCdEfGhIjKlMnOp"].joined(separator: "-")),
            (.openRouter, ["sk", "or", "v1", String(repeating: "a1b2c3d4", count: 4)].joined(separator: "-")),
            (.gemini, ["AIza", "SyAbCdEfGhIjKlMnOpQrStUvWxYz0123456"].joined()),
            (.huggingFace, ["hf", "AbCdEfGhIjKlMnOpQrStUvWxYz"].joined(separator: "_")),
            (.stripe, ["sk", "live", "AbCdEf1234567890GhIjKlMnOp"].joined(separator: "_")),
            (.stripe, ["rk", "test", "AbCdEf1234567890GhIjKlMnOp"].joined(separator: "_")),
            (.github, ["ghp", "1234567890AbCdEfGhIjKlMnOpQrStUvWxYz"].joined(separator: "_")),
            (.github, ["ghr", "1234567890AbCdEfGhIjKlMnOpQrStUvWxYz"].joined(separator: "_")),
            (.github, ["github", "pat", "11ABCDEFG0123456789_AbCdEfGhIjKlMnOpQr"].joined(separator: "_")),
            (.aws, ["AKIA", "IOSFODNN7EXAMPLE"].joined()),
            (.aws, ["ASIA", "1234567890ABCDEF"].joined()),
            (.slack, ["xoxb", "1234567890", "abcdef123456"].joined(separator: "-")),
            (.npm, ["npm", "AbCdEf1234567890GhIjKlMnOpQrStUvWx"].joined(separator: "_")),
            (.jwt, ["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiIxMjM0NTY3ODkwIn0", "sig1234567890abcdef"].joined(separator: ".")),
            (.bearerToken, ["Bearer", "Tk9uU2VjcmV0VG9rZW4xMjM0NTY3ODkw"].joined(separator: " ")),
            (.privateKey, [["-----BEGIN", "RSA", "PRIVATE", "KEY-----"].joined(separator: " "), "MIIEowIBAAKCAQEAtestkeydata", ["-----END", "RSA", "PRIVATE", "KEY-----"].joined(separator: " ")].joined(separator: "\n")),
            (.envSecret, ["SERVICE_API", "KEY=real_SecretValue_9876"].joined(separator: "_")),
        ]
        for (expected, secret) in cases {
            let text = "prefix \(secret) suffix"
            let found = ModaSecretRedactor.matches(in: text)
            #expect(ModaSecretRedactor.containsSecret(text) && found.contains { $0.category == expected }, "Expected \(expected)")
            let redacted = ModaSecretRedactor.redact(text)
            #expect(redacted.contains("[REDACTED]") && !ModaSecretRedactor.containsSecret(redacted), "Leak in \(expected): \(redacted)")
        }
    }

    @Test("Rejects all 9 non-secret sk- slugs, URLs, UUIDs, dated slugs, and identifiers")
    func rejectsFalsePositiveSkValues() {
        let benign = [
            "sk-test-integration-suite", "sk-live-checkout-service", "sk-proj-documentation-guide",
            "sk-ant-design-component-box", "https://docs.example.com/sk-test-environment-setup",
            "sk-550e8400-e29b-41d4-a716-446655440000", "sk-2026-product-catalog",
            "sk-loading_indicator_view", "sk-MainNavigationController",
        ]
        for sample in benign {
            #expect(!ModaSecretRedactor.containsSecret(sample) && ModaSecretRedactor.redact(sample) == sample, "False positive: \(sample)")
        }
    }

    @Test("Skips .env placeholder values and stays idempotent after redaction")
    func skipsEnvPlaceholders() {
        let placeholders = [
            "API_KEY=<your-api-key>", "API_KEY=your_api_key_here", "SECRET=changeme", "TOKEN=example",
            "PASSWORD=xxxxxxxx", "PRIVATE_KEY=", #"API_KEY="""#, "TOKEN=''", "API_KEY=[REDACTED]",
            "TOKEN=${RUNTIME_TOKEN}", "TOKEN={{API_TOKEN}}", "API_KEY=$OPENAI_API_KEY",
        ]
        for line in placeholders {
            #expect(!ModaSecretRedactor.containsSecret(line) && ModaSecretRedactor.redact(line) == line, "Placeholder matched: \(line)")
        }
        let redacted = ModaSecretRedactor.redact(["DB_PASS", "WORD=\"S3cur3V4lu3XYZ\""].joined())
        #expect(redacted == "DB_PASSWORD=\"[REDACTED]\"" && !ModaSecretRedactor.containsSecret(redacted))
    }

    @Test("Merges overlapping secret matches cleanly without corruption")
    func mergesOverlappingRanges() {
        let jwt = ["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiIxMjM0NTY3ODkwIn0", "sig1234567890abcdef"].joined(separator: ".")
        let openAI = ["sk", "proj", "AbCdEf1234567890GhIjKl9876543210"].joined(separator: "-")
        let pem = [["-----BEGIN", "EC", "PRIVATE", "KEY-----"].joined(separator: " "), "payload \(openAI)", ["-----END", "EC", "PRIVATE", "KEY-----"].joined(separator: " ")].joined(separator: "\n")
        #expect(ModaSecretRedactor.redact("Authorization: Bearer \(jwt)") == "Authorization: [REDACTED]")
        #expect(ModaSecretRedactor.redact(["OPENAI_API", "KEY=\(openAI)"].joined(separator: "_")) == "OPENAI_API_KEY=[REDACTED]")
        #expect(ModaSecretRedactor.redact(pem) == "[REDACTED]")
    }

    @Test("Handles 1 MB adversarial PEM input in well under 50 ms")
    func adversarialPEMPerformance() {
        let beginLine = ["-----BEGIN", "RSA", "PRIVATE", "KEY-----"].joined(separator: " ") + "\n"
        let endLine = ["-----END", "RSA", "PRIVATE", "KEY-----"].joined(separator: " ") + "\n"
        let unclosed = String(repeating: beginLine, count: 35_000)
        let distantEnd = unclosed + endLine
        let clock = ContinuousClock()
        let d1 = clock.measure { #expect(!ModaSecretRedactor.containsSecret(unclosed)) }
        let d2 = clock.measure { #expect(ModaSecretRedactor.matches(in: distantEnd).count == 1) }
        #expect(d1 < .milliseconds(50) && d2 < .milliseconds(50), "PEM 1MB scan took \(d1), \(d2)")
    }

    @Test("PEM scanning keeps the earliest eligible header at the exact UTF-8 body limit")
    func pemBodyLimit() {
        let label = String(repeating: "A", count: 31)
        let begin = ["-----BEGIN", label, "PRIVATE", "KEY-----"].joined(separator: " ")
        let end = ["-----END", label, "PRIVATE", "KEY-----"].joined(separator: " ")
        let prefix = "日志 " + begin + "\r\n" + String(repeating: "旧行\n", count: 3_000)
        let inner = "\r\n" + begin + "\n正文"
        let padding = String(repeating: "x", count: 16_384 - inner.utf8.count)
        let atLimit = prefix + begin + padding + inner + end
        #expect(ModaSecretRedactor.redact(atLimit) == prefix + "[REDACTED]")

        let overLimit = prefix + begin + padding + "x" + inner + end
        #expect(ModaSecretRedactor.redact(overLimit) == prefix + begin + padding + "x\r\n[REDACTED]")
    }

    @Test("PEM scanning preserves adjacent blocks and other matches without line breaks")
    func pemInlineBlocks() {
        let begin = ["-----BEGIN", "EC", "PRIVATE", "KEY-----"].joined(separator: " ")
        let end = ["-----END", "EC", "PRIVATE", "KEY-----"].joined(separator: " ")
        let prefix = begin + String(repeating: "x", count: 16_385)
        let block = begin + "content" + end
        let token = ["ghp", String(repeating: "Ab12", count: 8)].joined(separator: "_")
        let text = prefix + block + block + "\0log " + token
        let result = ModaSecretRedactor.redact(text) { "[\($0.rawValue)]" }
        #expect(result == prefix + "[privateKey][privateKey]\0log [github]")
    }

    @Test("Handles $-prefixed passwords, bcrypt, CJK/surrogate pairs, bridged NSString, and per-category redaction")
    func edgeCasesAndMultibyteSafety() {
        let dollarPwd = "PASSWORD=$ecretP4ssw0rd!"
        let bcrypt = "PASSWORD_HASH=" + ["$2b", "12", "abcdefghijklmnopqrstuv"].joined(separator: "$")
        #expect(ModaSecretRedactor.redact(dollarPwd) == "PASSWORD=[REDACTED]")
        #expect(ModaSecretRedactor.redact(bcrypt) == "PASSWORD_HASH=[REDACTED]")

        let scalar = String(Unicode.Scalar(0x1F511)!)
        let stripe = ["sk", "live", "AbCdEf1234567890GhIjKlMnOp"].joined(separator: "_")
        let openAI = ["sk", "proj", "AbCdEf1234567890GhIjKl9876543210"].joined(separator: "-")
        let multibyte = "密钥前缀\(scalar) \(stripe) \(scalar)中文后缀"
        let found = ModaSecretRedactor.matches(in: multibyte)
        #expect(found.count == 1 && String(multibyte[found[0].range]) == stripe)
        #expect(ModaSecretRedactor.redact(multibyte) == "密钥前缀\(scalar) [REDACTED] \(scalar)中文后缀")

        let pem = [["-----BEGIN", "RSA", "PRIVATE", "KEY-----"].joined(separator: " "), "MIIEtestkey", ["-----END", "RSA", "PRIVATE", "KEY-----"].joined(separator: " ")].joined(separator: "\n")
        let bridged = NSString(string: "日志 \(openAI)\n\(pem)") as String
        #expect(ModaSecretRedactor.redact(bridged) { $0 == .privateKey ? "[PK]" : "[TOK]" } == "日志 [TOK]\n[PK]")

        let jwt = ["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiIxMjM0NTY3ODkwIn0", "sig1234567890abcdef"].joined(separator: ".")
        #expect(ModaSecretRedactor.redact("Authorization: Bearer \(jwt)") { "[\($0.rawValue)]" } == "Authorization: [jwt]")
    }
}
