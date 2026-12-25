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
            "PASSWORD=xxxxxxxx", "PRIVATE_KEY=", #"API_KEY="""#, "TOKEN=''", "API_KEY=[REDACTED]", "TOKEN=${RUNTIME_TOKEN}",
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
}
