import AppKit
import Foundation
import ModaAppCore
import ModaDesign
import Testing
@testable import ModaDiagnostics

/// Mirrors `ModaUpdate.UpdateEvent` case labels so diagnostics tests can cover
/// `recordUpdateEvent` / `updateEventHandler` without compiling Sparkle.
private enum UpdateEventMirror {
    case started
    case updateAvailable(String)
    case blocked(String)
    case error(String)
    case startFailed(String)
}

private func makeLocale(_ language: ModaLanguage) -> ModaLocale {
    let suiteName = "ModaDiagnosticsTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    return ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ModaDiagnosticsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func sampleEnvironment(home: String = "/Users/Jane Doe") -> DiagnosticEnvironment {
    DiagnosticEnvironment(
        generatedAt: "2026-12-20T06:00:00Z",
        appName: "modaBar",
        appVersion: "0.7.0",
        appBuild: "24",
        bundleIdentifier: "com.modainnovation.modabar",
        architecture: "arm64",
        inApplications: true,
        osVersion: "Version 15.4 (Build 24E248)",
        languagePreference: "system",
        resolvedLanguage: "zh-Hans",
        displays: [
            DiagnosticDisplayInfo(
                label: DiagnosticRedactor.displayLabel(builtIn: true, externalIndex: 0),
                isBuiltIn: true,
                width: 1512,
                height: 982,
                visibleWidth: 1512,
                visibleHeight: 945,
                scaleFactor: 2.0,
                hasNotch: true
            ),
            DiagnosticDisplayInfo(
                label: DiagnosticRedactor.displayLabel(builtIn: false, externalIndex: 1),
                isBuiltIn: false,
                width: 2560,
                height: 1440,
                visibleWidth: 2560,
                visibleHeight: 1415,
                scaleFactor: 2.0,
                hasNotch: false
            ),
        ],
        homeDirectory: home
    )
}

@Suite("ModaDiagnostics")
struct ModaDiagnosticsTests {
    @Test("Redacts user paths, emails, tokens, private keys, and sensitive field names")
    func redactorSanitizesPathsPatternsAndKeys() {
        let home = "/Users/Jane Doe"

        // Paths including spaces and bare /Users/<name>
        #expect(
            DiagnosticRedactor.sanitizePath("/Users/Jane Doe/Library/Logs/modaBar", home: home)
                == "~/Library/Logs/modaBar"
        )
        #expect(
            DiagnosticRedactor.sanitizePath("a=/Users/Jane Doe/a.txt b=/Users/Bob Ross/b.txt c=/Users/charlie", home: home)
                == "a=~/a.txt b=~/b.txt c=~"
        )

        // Emails, tokens, credentials, and private keys
        let rawSecrets = """
        Contact alice.smith@company.example with Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abc123def456
        GitHub: ghp_1234567890abcdefghij1234567890abcd
        AWS: AKIAIOSFODNN7EXAMPLE
        Slack: xoxb-1234567890-abcdef123456
        OpenAI: sk-proj-abcdefghijklmnopqrstuvwxyz123456
        Inline: api_key=super_secret_key_value password="myPassword123"
        -----BEGIN RSA PRIVATE KEY-----
        MIIEowIBAAKCAQEAtestkeydata
        -----END RSA PRIVATE KEY-----
        """
        let redacted = DiagnosticRedactor.sanitizeMultilineText(rawSecrets, home: home)
        #expect(!redacted.contains("alice.smith@company.example"))
        #expect(!redacted.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!redacted.contains("ghp_1234567890"))
        #expect(!redacted.contains("AKIAIOSFODNN7EXAMPLE"))
        #expect(!redacted.contains("xoxb-1234567890"))
        #expect(!redacted.contains("sk-proj-"))
        #expect(!redacted.contains("super_secret_key_value"))
        #expect(!redacted.contains("myPassword123"))
        #expect(!redacted.contains("MIIEowIBAAKCAQEAtestkeydata"))
        #expect(redacted.contains("[REDACTED_EMAIL]"))
        #expect(redacted.contains("[REDACTED_TOKEN]"))
        #expect(redacted.contains("[REDACTED_PRIVATE_KEY]"))
        #expect(DiagnosticRedactor.detectSensitiveLeak(in: redacted, home: home) == nil)

        // Ensure second unredacted inline secret after a redacted one is still caught by leak detector.
        let partialLeak = "password=[REDACTED] api_key=leak_value_1234"
        #expect(DiagnosticRedactor.detectSensitiveLeak(in: partialLeak, home: home) == "inline_secret")

        // Allowed vs sensitive keys
        let allowedKeys = [
            "channel", "durationMs", "candidateWindows", "successCount",
            "errorDomain", "errorCode", "source", "mode", "access",
            "displays", "inApplications", "status", "version", "keyCode", "hotKey",
        ]
        for key in allowedKeys {
            #expect(!DiagnosticRedactor.isSensitiveKey(key), "Expected allowed key: \(key)")
        }

        let sensitiveFields: [String: String] = [
            "channel": "menuBarAgent",
            "durationMs": "42",
            "keyCode": "9",
            "query": "WeChat secret",
            "userQuery": "Slack",
            "search_query": "Mail",
            "axTitle": "Unread message from Boss",
            "window-title": "Confidential Doc",
            "clipboardText": "password123",
            "targetPath": "/Users/Jane Doe/Documents/a",
            "deviceUUID": "1234-5678",
            "authToken": "tok_123",
            "api_key": "secret_123",
            "privateKey": "pem_data",
            "clientSecret": "cs_123",
            "userEmail": "jane@example.com",
            "note": "failed at /Users/Jane Doe/Documents/test for jane@example.com",
        ]
        let cleaned = DiagnosticRedactor.sanitizeFields(sensitiveFields, home: home)
        #expect(cleaned["channel"] == "menuBarAgent")
        #expect(cleaned["durationMs"] == "42")
        #expect(cleaned["keyCode"] == "9")
        #expect(cleaned["note"] == "failed at ~/Documents/test for [REDACTED_EMAIL]")
        #expect(cleaned.count == 4)

        // Error fields keep only sanitized domain & code
        let err = NSError(
            domain: "/Users/Jane Doe/custom.domain",
            code: -25204,
            userInfo: [NSLocalizedDescriptionKey: "secret token ghp_1234567890abcdefghij1234567890abcd"]
        )
        let errFields = DiagnosticRedactor.errorFields(err, home: home)
        #expect(errFields == ["errorDomain": "~/custom.domain", "errorCode": "-25204"])
    }

    @Test("Ring buffer, file rotation, concurrency, and ModaUpdate onEvent integration")
    func diagnosticCenterRingBufferRotationAndUpdateEvents() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let center = DiagnosticCenter(
            directoryURL: dir,
            fileName: "modakit-test.log",
            maxMemoryEntries: 12,
            maxFileBytes: 1024,
            maxBackups: 2,
            homeDirectory: "/Users/Jane Doe"
        )

        for index in 0..<40 {
            let level: DiagnosticLevel = (index % 10 == 0) ? .error : (index % 5 == 0 ? .warning : .info)
            center.record(
                level: level,
                category: "scan",
                event: "menu_scan",
                fields: [
                    "seq": String(index),
                    "userQuery": "SECRET_QUERY_\(index)",
                    "detail": "path /Users/Jane Doe/item_\(index) " + String(repeating: "x", count: 70),
                ]
            )
        }

        // Ring buffer caps at 12 newest entries (28...39)
        let inMemory = center.recentEntries()
        #expect(inMemory.count == 12)
        #expect(inMemory.first?.fields["seq"] == "28")
        #expect(inMemory.last?.fields["seq"] == "39")

        // Recent errors extracts only .error entries (index 30 in 28...39)
        let errorsOnly = center.recentErrors()
        #expect(errorsOnly.count == 1)
        #expect(errorsOnly.first?.fields["seq"] == "30")

        let errorsAndWarnings = center.recentErrors(includeWarnings: true)
        #expect(errorsAndWarnings.map { $0.fields["seq"] } == ["30", "35"])

        // File rotation respects maxBackups = 2
        center.flushSynchronously()
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modakit-test.log").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modakit-test.log.1").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modakit-test.log.2").path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("modakit-test.log.3").path))
        #expect(center.totalDiskBytesSynchronously() <= 1024 * 3 + 512)

        // Newline-aligned JSONL truncation
        let truncated = center.recentLogsSynchronously(maxBytes: 480)
        #expect(truncated.utf8.count <= 480)
        #expect(!truncated.contains("SECRET_QUERY"))
        #expect(!truncated.contains("/Users/Jane Doe"))
        let lines = truncated.split(separator: "\n")
        #expect(!lines.isEmpty)
        for line in lines {
            let decoded = try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data(line.utf8))
            #expect(decoded.category == "scan")
            #expect(decoded.fields["userQuery"] == nil)
        }

        // Thread-safe concurrent logging
        DispatchQueue.concurrentPerform(iterations: 16) { idx in
            center.info(category: "concurrent", event: "tick", fields: ["worker": String(idx)])
        }
        #expect(center.recentEntries().count == 12)

        // Zero-backup boundary test
        let zeroBackupDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: zeroBackupDir) }
        let zeroCenter = DiagnosticCenter(
            directoryURL: zeroBackupDir,
            fileName: "zero.log",
            maxMemoryEntries: 5,
            maxFileBytes: 512,
            maxBackups: 0,
            homeDirectory: "/Users/Jane Doe"
        )
        for i in 0..<20 {
            zeroCenter.info(category: "rot", event: "step", fields: ["seq": String(i), "pad": String(repeating: "a", count: 80)])
        }
        zeroCenter.flushSynchronously()
        #expect(fm.fileExists(atPath: zeroBackupDir.appendingPathComponent("zero.log").path))
        #expect(!fm.fileExists(atPath: zeroBackupDir.appendingPathComponent("zero.log.1").path))

        // Mirror ModaUpdate.UpdateEvent case labels without depending on ModaUpdate/Sparkle.
        let updateHandler: (UpdateEventMirror) -> Void = center.updateEventHandler()
        updateHandler(.started)
        updateHandler(.updateAvailable("0.8.0"))
        updateHandler(.blocked("Recording in progress"))
        updateHandler(.error("Failed reading /Users/Jane Doe/appcast.xml with ghp_1234567890abcdefghij1234567890abcd"))
        updateHandler(.startFailed("Sparkle init error for alice@example.com"))

        let updaterEntries = center.recentEntries(category: "updater")
        #expect(updaterEntries.count == 5)
        #expect(updaterEntries[0].level == .info)
        #expect(updaterEntries[0].event == "started")
        #expect(updaterEntries[1].fields["version"] == "0.8.0")
        #expect(updaterEntries[2].level == .warning)
        #expect(updaterEntries[2].fields["reason"] == "Recording in progress")
        #expect(updaterEntries[3].level == .error)
        #expect(updaterEntries[3].fields["detail"]?.contains("~/appcast.xml") == true)
        #expect(updaterEntries[3].fields["detail"]?.contains("[REDACTED_TOKEN]") == true)
        #expect(updaterEntries[4].level == .error)
        #expect(updaterEntries[4].fields["detail"]?.contains("[REDACTED_EMAIL]") == true)
    }

    @Test("Builds redacted Markdown report with extra sections and protects GitHub & mailto URL length limits")
    @MainActor
    func issueReportMarkdownAndURLLengthProtection() {
        let home = "/Users/Jane Doe"
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)

        let draft = IssueReportDraft(
            title: "Crash at /Users/Jane Doe/Desktop/capture.png",
            category: .bug,
            summary: "App crashed when contacting dev@example.com with sk-proj-abcdefghijklmnopqrstuvwxyz123456",
            steps: "1. Open /Users/Jane Doe/Documents\n2. Click capture",
            expected: "Capture succeeds",
            actual: "Window closes immediately",
            includeEnvironment: true,
            includeRecentErrors: true,
            includeExtraSections: true
        )

        let recentError = DiagnosticLogEntry(
            timestamp: "2026-12-20T06:01:00Z",
            level: .error,
            category: "capture",
            event: "export_failed",
            fields: ["errorCode": "-1", "userEmail": "should_drop@example.com"]
        )

        let extraSections = [
            DiagnosticSection(
                title: "Menu Bar Snapshot",
                pairs: [
                    ("cacheCount", "12"),
                    ("presentation", "folded"),
                    ("windowTitle", "Private Bank Tab"),
                    ("note", "Stored at /Users/Jane Doe/state"),
                ]
            ),
        ]

        let markdown = IssueReportBuilder.buildMarkdown(
            draft: draft,
            environment: sampleEnvironment(home: home),
            recentErrors: [recentError],
            extraSections: extraSections,
            locale: en,
            homeDirectory: home
        )

        #expect(markdown.contains("# Crash at ~/Desktop/capture.png"))
        #expect(markdown.contains("## Description"))
        #expect(markdown.contains("## Steps to Reproduce"))
        #expect(markdown.contains("## Expected Result"))
        #expect(markdown.contains("## Actual Result"))
        #expect(markdown.contains("## Environment"))
        #expect(markdown.contains("modaBar 0.7.0"))
        #expect(markdown.contains("builtin: 1512x982 @2x"))
        #expect(markdown.contains("## Recent Errors"))
        #expect(markdown.contains("capture/export_failed"))
        #expect(markdown.contains("### Menu Bar Snapshot"))
        #expect(markdown.contains("- cacheCount: 12"))
        #expect(markdown.contains("- note: Stored at ~/state"))
        #expect(!markdown.contains("/Users/Jane Doe"))
        #expect(!markdown.contains("dev@example.com"))
        #expect(!markdown.contains("should_drop@example.com"))
        #expect(!markdown.contains("Private Bank Tab"))
        #expect(!markdown.contains("sk-proj-"))
        #expect(DiagnosticRedactor.detectSensitiveLeak(in: markdown, home: home) == nil)

        // Short GitHub Issue URL does not truncate or touch clipboard.
        let config = FeedbackConfig(
            appName: "modaBar",
            issueURL: URL(string: "https://github.com/ModaInnovation/modabar/issues/new")!,
            supportEmail: FeedbackConfig.defaultSupportEmail,
            defaultLabels: ["triage", "Bug"],
            maxGitHubURLLength: 6000,
            maxMailtoURLLength: 2000
        )

        var clipboardWrites: [String] = []
        var openedURLs: [URL] = []

        let shortPlan = IssueReportBuilder.openGitHubIssue(
            config: config,
            draft: draft,
            fullMarkdown: markdown,
            locale: en,
            homeDirectory: home,
            pasteboardWriter: { clipboardWrites.append($0) },
            urlOpener: { openedURLs.append($0); return true }
        )
        #expect(!shortPlan.wasTruncated)
        #expect(!shortPlan.copiedFullReportToClipboard)
        #expect(shortPlan.openedURL)
        #expect(clipboardWrites.isEmpty)
        #expect(openedURLs == [shortPlan.url])

        let components = URLComponents(url: shortPlan.url, resolvingAgainstBaseURL: false)
        let labelsItem = components?.queryItems?.first(where: { $0.name == "labels" })?.value
        #expect(labelsItem == "triage,Bug") // deduplicates case-insensitively with category "bug"

        // Oversized report triggers URL length truncation + automatic clipboard copy!
        let hugeBody = markdown + "\n" + String(repeating: "Log detail line for truncation test.\n", count: 400)
        let tightConfig = FeedbackConfig(
            appName: "modaBar",
            issueURL: URL(string: "https://github.com/ModaInnovation/modabar/issues/new")!,
            supportEmail: FeedbackConfig.defaultSupportEmail,
            defaultLabels: ["triage"],
            maxGitHubURLLength: 900,
            maxMailtoURLLength: 500
        )

        let truncatedPlan = IssueReportBuilder.openGitHubIssue(
            config: tightConfig,
            draft: draft,
            fullMarkdown: hugeBody,
            locale: zh,
            homeDirectory: home,
            pasteboardWriter: { clipboardWrites.append($0) },
            urlOpener: { openedURLs.append($0); return true }
        )
        #expect(truncatedPlan.wasTruncated)
        #expect(truncatedPlan.copiedFullReportToClipboard)
        #expect(truncatedPlan.url.absoluteString.utf8.count <= 900)
        #expect(clipboardWrites.last == truncatedPlan.fullMarkdown)
        let truncatedComponents = URLComponents(url: truncatedPlan.url, resolvingAgainstBaseURL: false)
        let bodyValue = truncatedComponents?.queryItems?.first(where: { $0.name == "body" })?.value ?? ""
        #expect(bodyValue.contains("剪贴板"))

        // Mailto plan respects length bound and copies full report on truncation.
        let mailPlan = IssueReportBuilder.openFeedbackEmail(
            config: tightConfig,
            draft: draft,
            fullMarkdown: hugeBody,
            locale: en,
            homeDirectory: home,
            pasteboardWriter: { clipboardWrites.append($0) },
            urlOpener: { openedURLs.append($0); return true }
        )
        #expect(mailPlan != nil)
        #expect(mailPlan?.wasTruncated == true)
        #expect(mailPlan?.copiedFullReportToClipboard == true)
        #expect((mailPlan?.url.absoluteString.utf8.count ?? Int.max) <= 500)
        #expect(mailPlan?.url.scheme == "mailto")

        // Mailto returns nil when supportEmail is omitted.
        let noEmailConfig = FeedbackConfig(
            appName: "modaShot",
            issueURL: URL(string: "https://github.com/ModaInnovation/modashot/issues/new")!
        )
        #expect(IssueReportBuilder.buildMailtoPlan(config: noEmailConfig, draft: draft, fullMarkdown: markdown) == nil)
    }

    @Test("Exports redacted ZIP bundle in temp dir, validates contents, blocks path traversal and raw leaks")
    func bundleExporterCreatesVerifiedRedactedZipAndBlocksUnsafeInputs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let home = "/Users/Jane Doe"
        let zipURL = dir.appendingPathComponent("diagnostics.zip")
        try Data("OLD_ARCHIVE_DATA".utf8).write(to: zipURL)

        let rawLogs = [
            #"{"category":"search","event":"shown","fields":{"cacheCount":"5","userEmail":"jane@example.com","search_query":"SECRET","note":"at /Users/Jane Doe/a.txt"},"level":"info","timestamp":"2026-12-20T06:00:00Z"}"#,
            "legacy line with token ghp_1234567890abcdefghij1234567890abcd at /Users/Jane Doe/old.log",
        ].joined(separator: "\n")

        struct SampleSnapshot: Codable {
            let count: Int
            let mode: String
            let windowTitle: String
            let detail: String
        }

        let jsonAttachment = try DiagnosticAttachment.json(
            fileName: "app-snapshot.json",
            value: SampleSnapshot(
                count: 7,
                mode: "folded",
                windowTitle: "TOP_SECRET_WINDOW",
                detail: "Saved in /Users/Jane Doe/cache for bob@example.com"
            )
        )
        let textAttachment = DiagnosticAttachment.text(
            fileName: "notes.txt",
            content: "Diagnostic note from /Users/Jane Doe/notes with AKIAIOSFODNN7EXAMPLE"
        )
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let binaryAttachment = DiagnosticAttachment.binary(fileName: "preview.png", data: pngHeader)

        let sections = [
            DiagnosticSection(
                title: "Window Layout",
                pairs: [
                    ("layout", "twoColumn"),
                    ("clipboardText", "SHOULD_BE_STRIPPED"),
                ]
            ),
        ]

        try DiagnosticBundleExporter.exportArchive(
            environment: sampleEnvironment(home: home),
            logText: rawLogs,
            sections: sections,
            attachments: [jsonAttachment, textAttachment, binaryAttachment],
            to: zipURL,
            homeDirectory: home
        )

        #expect(FileManager.default.fileExists(atPath: zipURL.path))
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(siblings.filter { $0.hasPrefix(".moda-diag-") }.isEmpty)

        // Verify archive entry list contains no path traversal or absolute paths.
        let listProc = Process()
        let listPipe = Pipe()
        listProc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        listProc.arguments = ["-Z1", zipURL.path]
        listProc.standardOutput = listPipe
        try listProc.run()
        listProc.waitUntilExit()
        #expect(listProc.terminationStatus == 0)
        let entryList = String(decoding: listPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
        #expect(!entryList.isEmpty)
        for entry in entryList {
            #expect(!entry.hasPrefix("/"))
            #expect(!entry.contains(".."))
        }

        // Extract and inspect all files.
        let extracted = dir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)

        let envURL = extracted.appendingPathComponent("environment.json")
        let logURL = extracted.appendingPathComponent("runtime.log")
        let sectionsURL = extracted.appendingPathComponent("sections.json")
        let reportURL = extracted.appendingPathComponent("report.md")
        let snapshotURL = extracted.appendingPathComponent("app-snapshot.json")
        let notesURL = extracted.appendingPathComponent("notes.txt")
        let previewURL = extracted.appendingPathComponent("preview.png")

        let decodedEnv = try JSONDecoder().decode(DiagnosticEnvironment.self, from: Data(contentsOf: envURL))
        #expect(decodedEnv == sampleEnvironment(home: home))

        let decodedSections = try JSONDecoder().decode([DiagnosticSection].self, from: Data(contentsOf: sectionsURL))
        #expect(decodedSections.count == 1)
        #expect(decodedSections[0].items == [DiagnosticKeyValue(key: "layout", value: "twoColumn")])

        let exportedLog = try String(contentsOf: logURL, encoding: .utf8)
        #expect(exportedLog.contains("~/a.txt"))
        #expect(exportedLog.contains("~/old.log"))
        #expect(!exportedLog.contains("SECRET"))
        #expect(!exportedLog.contains("jane@example.com"))
        #expect(!exportedLog.contains("ghp_1234567890"))

        let exportedSnapshot = try String(contentsOf: snapshotURL, encoding: .utf8)
        #expect(exportedSnapshot.contains("\"count\" : 7"))
        #expect(exportedSnapshot.contains("~/cache"))
        #expect(exportedSnapshot.contains("[REDACTED_EMAIL]"))
        #expect(!exportedSnapshot.contains("TOP_SECRET_WINDOW"))
        #expect(!exportedSnapshot.contains("bob@example.com"))

        let exportedNotes = try String(contentsOf: notesURL, encoding: .utf8)
        #expect(exportedNotes.contains("~/notes"))
        #expect(exportedNotes.contains("[REDACTED_TOKEN]"))
        #expect(!exportedNotes.contains("AKIAIOSFODNN7EXAMPLE"))

        let exportedReport = try String(contentsOf: reportURL, encoding: .utf8)
        #expect(exportedReport.contains("modaBar Diagnostics"))
        #expect(exportedReport.contains("Window Layout"))

        #expect(try Data(contentsOf: previewURL) == pngHeader)

        // Independent leak check passes on extracted directory.
        try DiagnosticBundleExporter.verifyNoSensitiveLeaks(in: extracted, homeDirectory: home)

        // Path traversal, reserved filenames, and duplicate filenames are rejected.
        let unsafeNames = [
            "../evil.txt",
            "/etc/passwd",
            "nested/file.txt",
            "back\\slash.txt",
            ".hidden",
            "..",
            "",
            "runtime.log",
            "environment.json",
            "report.md",
        ]
        for unsafeName in unsafeNames {
            #expect(throws: DiagnosticExportError.invalidAttachmentFileName(unsafeName)) {
                try DiagnosticBundleExporter.exportArchive(
                    environment: sampleEnvironment(home: home),
                    logText: "",
                    attachments: [DiagnosticAttachment.text(fileName: unsafeName, content: "x")],
                    to: dir.appendingPathComponent("should-not-exist.zip"),
                    homeDirectory: home
                )
            }
        }

        // Duplicate attachment filenames are rejected.
        #expect(throws: DiagnosticExportError.invalidAttachmentFileName("dup.txt")) {
            try DiagnosticBundleExporter.exportArchive(
                environment: sampleEnvironment(home: home),
                logText: "",
                attachments: [
                    DiagnosticAttachment.text(fileName: "dup.txt", content: "1"),
                    DiagnosticAttachment.text(fileName: "dup.txt", content: "2"),
                ],
                to: dir.appendingPathComponent("dup.zip"),
                homeDirectory: home
            )
        }

        // Raw leak verification catches unredacted files.
        let leakDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: leakDir) }
        try Data("leaked /Users/Jane Doe/secret.txt".utf8).write(to: leakDir.appendingPathComponent("raw.txt"))
        #expect(throws: DiagnosticExportError.sensitiveDataDetected(fileName: "raw.txt", reason: "home_path")) {
            try DiagnosticBundleExporter.verifyNoSensitiveLeaks(in: leakDir, homeDirectory: home)
        }

        // Preserves existing destination file if compression fails.
        let protectedZip = dir.appendingPathComponent("keep.zip")
        let originalData = Data("KEEP_EXISTING_ZIP".utf8)
        try originalData.write(to: protectedZip)
        #expect(throws: DiagnosticExportError.self) {
            try DiagnosticBundleExporter.exportArchive(
                environment: sampleEnvironment(home: home),
                logText: "",
                to: protectedZip,
                compressorPath: "/usr/bin/false",
                homeDirectory: home
            )
        }
        #expect(try Data(contentsOf: protectedZip) == originalData)
    }

    @Test("Collects sanitized environment info and supports center-based bundle export with DiagnosticContributor")
    func environmentCollectionAndCenterExport() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let locale = makeLocale(.chinese)
        let env = DiagnosticEnvironment.current(
            appName: "modaTile /Users/Jane Doe",
            locale: locale,
            displays: [
                DiagnosticDisplayInfo(
                    label: "builtin",
                    isBuiltIn: true,
                    width: 1440,
                    height: 900,
                    visibleWidth: 1440,
                    visibleHeight: 875,
                    scaleFactor: 2.0,
                    hasNotch: false
                ),
            ],
            homeDirectory: "/Users/Jane Doe"
        )
        #expect(env.appName == "modaTile ~")
        #expect(env.resolvedLanguage == "zh-Hans")
        #expect(env.displayCount == 1)
        #expect(!env.osVersion.isEmpty)
        #expect(env.architecture == "arm64" || env.architecture == "x86_64")
        #expect(DiagnosticRedactor.detectSensitiveLeak(in: env.markdownSummary(), home: "/Users/Jane Doe") == nil)

        struct TileContributor: DiagnosticContributor {
            func diagnosticSections() -> [DiagnosticSection] {
                [DiagnosticSection(title: "Tile Layout", pairs: [("workspaceCount", "3"), ("windowTitle", "Hidden")])]
            }

            func diagnosticAttachments() -> [DiagnosticAttachment] {
                [DiagnosticAttachment.markdown(fileName: "layout.md", content: "# Layout\nPath: /Users/Jane Doe/tiles.json")]
            }
        }

        let contributor = TileContributor()
        let center = DiagnosticCenter(directoryURL: dir, appName: "modaTile", homeDirectory: "/Users/Jane Doe")
        center.error(category: "layout", event: "snap_failed", fields: ["displayIndex": "1"])

        let zipURL = dir.appendingPathComponent(DiagnosticBundleExporter.defaultArchiveName(appName: "modaTile"))
        try DiagnosticBundleExporter.exportArchive(
            center: center,
            environment: env,
            extraSectionsProvider: contributor.diagnosticSections,
            extraAttachmentsProvider: contributor.diagnosticAttachments,
            to: zipURL
        )

        let extracted = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)

        let layoutMD = try String(contentsOf: extracted.appendingPathComponent("layout.md"), encoding: .utf8)
        #expect(layoutMD.contains("~/tiles.json"))
        #expect(!layoutMD.contains("/Users/Jane Doe"))
        let runtimeLog = try String(contentsOf: extracted.appendingPathComponent("runtime.log"), encoding: .utf8)
        #expect(runtimeLog.contains("snap_failed"))
        try DiagnosticBundleExporter.verifyNoSensitiveLeaks(in: extracted, homeDirectory: "/Users/Jane Doe")
    }

    @Test("Translates built-in diagnostics & feedback strings and constructs views cleanly")
    @MainActor
    func localizationsAndViewsInstantiate() {
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)
        ModaDiagnosticsLocalization.register()

        for (key, expected) in ModaDiagnosticsLocalization.table.english {
            #expect(ModaDiagnosticsLocalization.localized(key, in: zh) == key)
            #expect(ModaDiagnosticsLocalization.localized(key, in: en) == expected)
            #expect(en.localized(key) == expected, "Missing English translation for: \(key)")
        }

        // Verify all 11 legacy diagnostics keys remain translated for backward compatibility.
        let legacyDiagnosticsKeys = [
            "反馈问题",
            "诊断包",
            "导出诊断报告…",
            "复制环境摘要",
            "复制 Markdown",
            "复现细节",
            "附加信息",
            "暂无近期错误",
            "已复制环境摘要",
            "填写说明并附上脱敏环境与错误日志。",
            "诊断信息仅保存在本机，已自动脱敏路径与凭据，发送前可自行检查。",
        ]
        for key in legacyDiagnosticsKeys {
            #expect(en.localized(key) != key, "Missing legacy diagnostics translation for: \(key)")
        }

        #expect(IssueCategory.bug.title(in: zh) == "问题报告")
        #expect(IssueCategory.bug.title(in: en) == "Issue Report")
        #expect(IssueCategory.feature.title(in: en) == "Feature Request")

        let config = FeedbackConfig(
            appName: "modaBar",
            issueURL: URL(string: "https://github.com/ModaInnovation/modabar/issues/new")!,
            supportEmail: FeedbackConfig.defaultSupportEmail
        )
        let section = ModaDiagnosticsSection(config: config, locale: en)
        let feedbackEN = ModaFeedbackView(config: config, locale: en)
        let feedbackZH = ModaFeedbackView(config: config, locale: zh)
        _ = section.body
        _ = feedbackEN.body
        _ = feedbackZH.body
    }

    @Test("exportArchiveAsync compresses off the main thread without blocking MainActor")
    @MainActor
    func asyncExportRunsOffMainThread() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let wrapper = dir.appendingPathComponent("slow-ditto.sh")
        let script = """
        #!/bin/sh
        /bin/sleep 0.12
        exec /usr/bin/ditto "$@"
        """
        try Data(script.utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)

        let zipURL = dir.appendingPathComponent("async-diag.zip")
        var mainActorTicksWhileExporting = 0
        var exportFinished = false
        let exportTask = Task {
            let url = try await DiagnosticBundleExporter.exportArchiveAsync(
                environment: sampleEnvironment(),
                logText: "async_check=ok",
                to: zipURL,
                compressorPath: wrapper.path,
                homeDirectory: "/Users/Jane Doe"
            )
            exportFinished = true
            return url
        }

        // MainActor remains responsive while background compression is sleeping/running.
        var ticksWhileStillRunning = 0
        for _ in 0..<4 {
            try await Task.sleep(nanoseconds: 20_000_000)
            if !exportFinished {
                ticksWhileStillRunning += 1
            }
            mainActorTicksWhileExporting += 1
        }

        let returnedURL = try await exportTask.value
        #expect(returnedURL == zipURL)
        #expect(mainActorTicksWhileExporting == 4)
        #expect(ticksWhileStillRunning >= 1)
        #expect(FileManager.default.fileExists(atPath: zipURL.path))
    }

    @Test("Staging directory enforces 0o700 permissions during exportArchive")
    func stagingDirectoryEnforcesOwnerOnlyPermissions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Direct check on makeStagingDirectory
        let staging = try DiagnosticBundleExporter.makeStagingDirectory(baseDirectory: dir)
        defer { try? FileManager.default.removeItem(at: staging) }
        let attrs = try FileManager.default.attributesOfItem(atPath: staging.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)

        // End-to-end check inside exportArchive using a wrapper compressor script that records staging mode
        let modeFile = dir.appendingPathComponent("staging-mode.txt")
        let wrapper = dir.appendingPathComponent("check-ditto.sh")
        let script = """
        #!/bin/sh
        /usr/bin/stat -f %Lp "$4" > "\(modeFile.path)"
        exec /usr/bin/ditto "$@"
        """
        try Data(script.utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)

        let zipURL = dir.appendingPathComponent("perm-check.zip")
        try DiagnosticBundleExporter.exportArchive(
            environment: sampleEnvironment(),
            logText: "info=ok",
            to: zipURL,
            compressorPath: wrapper.path,
            homeDirectory: "/Users/Jane Doe"
        )

        let recordedMode = try String(contentsOf: modeFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(recordedMode == "700")
    }

    @Test("Encodes '+' as %2B in GitHub Issue and mailto query parameters while preserving length bounds")
    func queryParametersEncodePlusAsPercent2B() {
        let en = makeLocale(.english)
        let config = FeedbackConfig(
            appName: "modaShot",
            issueURL: URL(string: "https://github.com/ModaInnovation/modashot/issues/new")!,
            supportEmail: FeedbackConfig.defaultSupportEmail,
            defaultLabels: ["shortcut+fix"],
            maxGitHubURLLength: 6000,
            maxMailtoURLLength: 2000
        )
        let draft = IssueReportDraft(
            title: "Shortcut Cmd+Shift+4 not responding",
            category: .bug,
            summary: "Pressing Cmd+Shift+4 or Ctrl+Opt+1 does nothing."
        )
        let markdown = IssueReportBuilder.buildMarkdown(
            draft: draft,
            environment: sampleEnvironment(),
            locale: en,
            homeDirectory: "/Users/Jane Doe"
        )

        let ghPlan = IssueReportBuilder.buildGitHubIssuePlan(
            config: config,
            draft: draft,
            fullMarkdown: markdown,
            locale: en,
            homeDirectory: "/Users/Jane Doe"
        )
        #expect(!ghPlan.wasTruncated)
        let ghQuery = ghPlan.url.query ?? ""
        #expect(!ghQuery.contains("+"))
        #expect(ghPlan.url.absoluteString.contains("Cmd%2BShift%2B4"))
        #expect(ghPlan.url.absoluteString.contains("shortcut%2Bfix"))
        let ghItems = URLComponents(url: ghPlan.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(ghItems.first(where: { $0.name == "title" })?.value == "Shortcut Cmd+Shift+4 not responding")
        #expect(ghItems.first(where: { $0.name == "body" })?.value?.contains("Cmd+Shift+4") == true)

        let mailPlan = IssueReportBuilder.buildMailtoPlan(
            config: config,
            draft: draft,
            fullMarkdown: markdown,
            locale: en,
            homeDirectory: "/Users/Jane Doe"
        )
        #expect(mailPlan != nil)
        let mailQuery = mailPlan?.url.query ?? ""
        #expect(!mailQuery.contains("+"))
        #expect(mailPlan?.url.absoluteString.contains("Cmd%2BShift%2B4") == true)
        let mailItems = URLComponents(url: mailPlan!.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(mailItems.first(where: { $0.name == "subject" })?.value == "Shortcut Cmd+Shift+4 not responding")

        // Also verify truncated URL still encodes '+' as '%2B' and respects byte limit.
        let tightConfig = FeedbackConfig(
            appName: "modaShot",
            issueURL: URL(string: "https://github.com/ModaInnovation/modashot/issues/new")!,
            maxGitHubURLLength: 700
        )
        let longBody = String(repeating: "Cmd+Shift+4 ", count: 120)
        let truncated = IssueReportBuilder.buildGitHubIssuePlan(
            config: tightConfig,
            draft: draft,
            fullMarkdown: longBody,
            locale: en,
            homeDirectory: "/Users/Jane Doe"
        )
        #expect(truncated.wasTruncated)
        #expect(truncated.url.absoluteString.utf8.count <= 700)
        #expect(!(truncated.url.query ?? "").contains("+"))
    }

    @Test("Auth credential redaction avoids false positives on normal English while catching real credentials")
    func authRedactionPreservesNormalEnglishAndCatchesRealCredentials() {
        let home = "/Users/Jane Doe"
        let benignPhrases = [
            "Basic settings updated successfully",
            "Token expired, please sign in again",
            "Basic auth failed during handshake",
            "Token refresh failed after retry",
            "Basic AccessibilitySettings enabled",
            "Bearer of bad news",
        ]
        for phrase in benignPhrases {
            #expect(DiagnosticRedactor.sanitizeMultilineText(phrase, home: home) == phrase)
            #expect(DiagnosticRedactor.detectSensitiveLeak(in: phrase, home: home) == nil)
        }

        let credentialCases: [(input: String, leakedSecret: String)] = [
            ("Authorization: Bearer shortSecret123", "shortSecret123"),
            ("Authorization: Basic dXNlcjpwYXNz", "dXNlcjpwYXNz"),
            ("Authorization: Token tok_abc123", "tok_abc123"),
            ("authorization=Bearer xyz789secret", "xyz789secret"),
            ("Basic dXNlcjpwYXNzd29yZA==", "dXNlcjpwYXNzd29yZA=="),
            ("Bearer abc123def456ghi789", "abc123def456ghi789"),
            ("Token tok_1234567890abcdef", "tok_1234567890abcdef"),
            ("ghp_1234567890abcdefghij1234567890abcd", "ghp_1234567890abcdefghij1234567890abcd"),
            ("sk-proj-abcdefghijklmnopqrstuvwxyz123456", "sk-proj-abcdefghijklmnopqrstuvwxyz123456"),
        ]
        for item in credentialCases {
            #expect(
                DiagnosticRedactor.detectSensitiveLeak(in: item.input, home: home) != nil,
                "Expected leak detection for: \(item.input)"
            )
            let sanitized = DiagnosticRedactor.sanitizeMultilineText(item.input, home: home)
            #expect(!sanitized.contains(item.leakedSecret), "Secret leaked in: \(sanitized)")
            #expect(
                DiagnosticRedactor.detectSensitiveLeak(in: sanitized, home: home) == nil,
                "Redacted output should not re-trigger leak detection: \(sanitized)"
            )
        }
    }

    @Test("recentLogs skips leading UTF-8 continuation bytes when truncating single line without newlines")
    func recentLogsSingleLineTruncationPreservesValidUTF8() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let center = DiagnosticCenter(directoryURL: dir, fileName: "utf8.log", maxBackups: 0)
        // 30 bytes of 3-byte Chinese characters with NO newline at all.
        let singleLine = "中文诊断日志截断安全测试"
        try Data(singleLine.utf8).write(to: center.activeFileURL)

        // Test byte limits that slice into every byte offset (lead, cont1, cont2) of a 3-byte UTF-8 sequence.
        for maxBytes in [1, 2, 3, 4, 5, 7, 8, 10, 11, 12, 16] {
            let truncated = center.recentLogsSynchronously(maxBytes: maxBytes)
            #expect(truncated.utf8.count <= maxBytes)
            #expect(!truncated.contains("\u{FFFD}"), "Broken UTF-8 replacement character at maxBytes=\(maxBytes)")
            #expect(singleLine.hasSuffix(truncated))
        }
    }

    @Test("DiagnosticCenter writes asynchronously off MainActor without stalling record or recentEntries")
    @MainActor
    func diagnosticCenterWritesOffMainActor() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gate = DispatchSemaphore(value: 0)
        final class ThreadFlag: @unchecked Sendable { var ranOnMainThread = true }
        let flag = ThreadFlag()
        let center = DiagnosticCenter(directoryURL: dir, fileName: "async.log", homeDirectory: "/Users/Jane Doe")
        center.setBeforeDiskWriteHook { flag.ranOnMainThread = Thread.isMainThread; _ = gate.wait(timeout: .now() + 2.0) }

        let elapsed = ContinuousClock().measure {
            center.info(category: "perf", event: "non_blocking", fields: ["seq": "1"])
            #expect(center.recentEntries().count == 1)
        }
        #expect(elapsed < .milliseconds(100), "MainActor stalled waiting on disk write: \(elapsed)")
        gate.signal()
        await center.flushAsync()
        #expect(!flag.ranOnMainThread)
        #expect((await center.recentLogsAsync()).contains("non_blocking"))
    }

    @Test("DiagnosticCenter and DiagnosticBundleExporter scrub AI, cloud, Stripe, .env, and PEM secrets")
    func scrubsExpandedSecretCategoriesInLogsAndExport() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = "/Users/Jane Doe"
        let openAI = ["sk", "svcacct", "XyZ9876543210AbCdEf1234567890MnOp"].joined(separator: "-")
        let anthropic = ["sk", "ant", "api03", "AbCdEf1234567890GhIjKlMnOpQrStUv"].joined(separator: "-")
        let openRouter = ["sk", "or", "v1", String(repeating: "a1b2c3d4", count: 4)].joined(separator: "-")
        let gemini = ["AIza", "SyAbCdEfGhIjKlMnOpQrStUvWxYz0123456"].joined()
        let hf = ["hf", "AbCdEfGhIjKlMnOpQrStUvWxYz"].joined(separator: "_")
        let stripe = ["sk", "live", "AbCdEf1234567890GhIjKlMnOp"].joined(separator: "_")
        let stripeRK = ["rk", "live", "AbCdEf1234567890GhIjKlMnOp"].joined(separator: "_")
        let npm = ["npm", "AbCdEf1234567890GhIjKlMnOpQrStUvWx"].joined(separator: "_")
        let aws = ["AKIA", "IOSFODNN7EXAMPLE"].joined()
        let gh = ["ghp", "1234567890AbCdEfGhIjKlMnOpQrStUvWxYz"].joined(separator: "_")
        let slack = ["xoxb", "1234567890", "abcdef123456"].joined(separator: "-")
        let pem = [["-----BEGIN", "RSA", "PRIVATE", "KEY-----"].joined(separator: " "), "MIIEowIBAAKCAQEAtestkeypayload", ["-----END", "RSA", "PRIVATE", "KEY-----"].joined(separator: " ")].joined(separator: "\n")
        let envLine = ["SERVICE_API", "KEY=real_SecretValue_9876"].joined(separator: "_")
        let allSecrets = [openAI, anthropic, openRouter, gemini, hf, stripe, stripeRK, npm, aws, gh, slack]

        let center = DiagnosticCenter(directoryURL: dir, fileName: "secrets.log", homeDirectory: home)
        center.error(category: "auth", event: "dump", fields: ["detail": (allSecrets + [envLine]).joined(separator: " "), "pem": pem])
        let persistedLogs = center.recentLogsSynchronously()
        for secret in allSecrets { #expect(!persistedLogs.contains(secret)) }
        #expect(!persistedLogs.contains("real_SecretValue_9876") && !persistedLogs.contains("MIIEowIBAAKCAQEAtestkeypayload"))

        let zipURL = dir.appendingPathComponent("redacted-bundle.zip")
        try DiagnosticBundleExporter.exportArchive(
            environment: sampleEnvironment(home: home),
            logText: persistedLogs + "\n" + pem + "\n" + allSecrets.joined(separator: " ") + "\n" + envLine,
            attachments: [DiagnosticAttachment.text(fileName: "extra.txt", content: pem + "\n" + openRouter + "\n" + stripe)],
            reportMarkdown: "# Report\n\(anthropic)\n\(pem)\n",
            to: zipURL,
            homeDirectory: home
        )
        let extracted = dir.appendingPathComponent("extracted-secrets", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try unzip.run(); unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        try DiagnosticBundleExporter.verifyNoSensitiveLeaks(in: extracted, homeDirectory: home)
        for file in ["runtime.log", "report.md", "extra.txt"] {
            let content = try String(contentsOf: extracted.appendingPathComponent(file), encoding: .utf8)
            for secret in allSecrets { #expect(!content.contains(secret), "Leaked secret in \(file)") }
            #expect(!content.contains("MIIEowIBAAKCAQEAtestkeypayload") && !content.contains("real_SecretValue_9876"))
        }
    }

    @Test("Redaction is idempotent for api_key= and password= without corrupting brackets")
    func inlineRedactionIsIdempotent() {
        let input = "api_key=super_secret_key_value password=\"myPassword123\""
        let pass1 = DiagnosticRedactor.redactSensitivePatterns(input)
        let pass2 = DiagnosticRedactor.redactSensitivePatterns(pass1)
        let pass3 = DiagnosticRedactor.redactSensitivePatterns(pass2)
        #expect(pass1 == "api_key=[REDACTED] password=\"[REDACTED]\"")
        #expect(pass2 == pass1 && pass3 == pass1)
        #expect(DiagnosticRedactor.detectSensitiveLeak(in: pass1) == nil)
    }

    @Test("Concurrent record() and clearLogs() linearize cleanly without dropping post-clear logs")
    func concurrentRecordAndClearLogsLinearize() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let center = DiagnosticCenter(directoryURL: dir, fileName: "clear-race.log", maxMemoryEntries: 50)
        DispatchQueue.concurrentPerform(iterations: 40) { idx in
            center.info(category: "race", event: "tick", fields: ["i": String(idx)])
            if idx % 10 == 0 { center.clearLogsAndWait() }
        }
        center.clearLogsAndWait()
        #expect(center.recentLogsSynchronously().isEmpty)
        center.info(category: "after", event: "sentinel", fields: ["ok": "true"])
        center.flushSynchronously()
        let logs = center.recentLogsSynchronously()
        #expect(logs.contains("sentinel") && !logs.contains("tick"))
        for line in logs.split(separator: "\n") {
            let entry = try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data(line.utf8))
            #expect(entry.event == "sentinel")
        }
    }

    @available(*, deprecated, message: "Exercises the deprecated clearLogs() compatibility path.")
    @Test("record sanitizes immediately, preserves order, and async flush/read/clear stay off the caller")
    @MainActor
    func diagnosticCenterAsyncIOAndRingIntegrity() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let center = DiagnosticCenter(
            directoryURL: dir,
            fileName: "async-io.log",
            maxMemoryEntries: 8,
            homeDirectory: "/Users/Jane Doe"
        )

        for index in 0..<10 {
            let entry = center.record(
                level: index == 9 ? .error : .info,
                category: "scan",
                event: "step",
                fields: [
                    "seq": String(index),
                    "detail": "token ghp_1234567890abcdefghij1234567890abcd in /Users/Jane Doe/file",
                ]
            )
            #expect(entry.fields["detail"]?.contains("ghp_") != true)
            #expect(entry.fields["detail"]?.contains("/Users/Jane Doe") != true)
        }

        let memory = center.recentEntries()
        #expect(memory.map { $0.fields["seq"] } == ["2", "3", "4", "5", "6", "7", "8", "9"])
        #expect(center.recentErrors().map { $0.fields["seq"] } == ["9"])

        let clearStarted = ContinuousClock.now
        center.clearLogs()
        #expect(clearStarted.duration(to: .now) < .milliseconds(50))
        #expect(center.recentEntries().isEmpty)

        center.info(category: "after", event: "kept", fields: ["seq": "ok"])
        await center.flushAsync()
        let logs = await center.recentLogsAsync()
        #expect(logs.contains("kept"))
        #expect(!logs.contains("ghp_"))
        #expect(await center.totalDiskBytesAsync() > 0)

        await center.clearLogsAsync()
        #expect(center.recentEntries().isEmpty)
        #expect((await center.recentLogsAsync()).isEmpty)
        #expect(await center.totalDiskBytesAsync() == 0)
    }

    @Test("exportArchiveAsync(center:) flushes delayed background writes before exporting")
    func exportArchiveAsyncFlushesDelayedWrites() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = "/Users/Jane Doe"
        let fakeSecret = ["sk", "live", "AbCdEf1234567890GhIjKlMnOp"].joined(separator: "_")
        let center = DiagnosticCenter(directoryURL: dir, fileName: "delayed.log", homeDirectory: home)
        center.setBeforeDiskWriteHook { Thread.sleep(forTimeInterval: 0.08) }
        center.error(category: "delayed", event: "late_write", fields: ["detail": fakeSecret])

        let zipURL = dir.appendingPathComponent("flushed.zip")
        _ = try await DiagnosticBundleExporter.exportArchiveAsync(
            center: center,
            environment: sampleEnvironment(home: home),
            to: zipURL,
            homeDirectory: home
        )
        let extracted = dir.appendingPathComponent("extracted-flushed", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try unzip.run(); unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        try DiagnosticBundleExporter.verifyNoSensitiveLeaks(in: extracted, homeDirectory: home)
        let runtimeLog = try String(contentsOf: extracted.appendingPathComponent("runtime.log"), encoding: .utf8)
        #expect(runtimeLog.contains("late_write") && !runtimeLog.contains(fakeSecret))
    }
}

@Suite("ModaDiagnosticsMultilingual")
struct ModaDiagnosticsMultilingualTests {
    @Test("ModaDiagnosticsLocalization has complete ja/hu translations with matching specifiers")
    func diagnosticsLocalizationCompleteness() {
        let regex = try! NSRegularExpression(pattern: #"%(?:[0-9]+\$)?(?:%%|ld|lld|lu|d|u|f|g|@|s)"#)
        func specs(_ s: String) -> [String] {
            regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
                Range($0.range, in: s).map { String(s[$0]) }
            }.sorted()
        }
        for lang in [ModaLanguage.japanese, .hungarian] {
            let table = ModaDiagnosticsLocalization.table.translations[lang] ?? [:]
            for (key, enValue) in ModaDiagnosticsLocalization.table.english {
                let value = table[key] ?? ""
                #expect(!value.isEmpty, "Missing \(lang.rawValue) for '\(key)'")
                #expect(specs(value) == specs(enValue), "Specifier mismatch \(lang.rawValue) for '\(key)'")
            }
        }
        let ja = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaDiagnosticsTests.ja.\(UUID().uuidString)")!,
            preferredLanguages: { ["ja-JP"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        let hu = ModaLocale(
            defaults: UserDefaults(suiteName: "ModaDiagnosticsTests.hu.\(UUID().uuidString)")!,
            preferredLanguages: { ["hu-HU"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        #expect(ModaDiagnosticsLocalization.localized("诊断与反馈", in: ja) == "診断とフィードバック")
        #expect(ModaDiagnosticsLocalization.localized("诊断与反馈", in: hu) == "Diagnosztika és visszajelzés")
        #expect(ModaDiagnosticsLocalization.format("近期 %ld 条错误", in: ja, 3) == "最近のエラー 3 件")
        #expect(ModaDiagnosticsLocalization.format("近期 %ld 条错误", in: hu, 3) == "3 legutóbbi hiba")
    }
}
