import CryptoKit
import Foundation
import ModaAppCore
import Testing
@testable import ModaUpdate

private func makeValidEd25519PublicKeyBase64() -> String {
    Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
}

private func makeValidSparkleInfo(
    feedURL: String = "https://updates.modainnovation.com/modahub/appcast.xml",
    publicKey: String = makeValidEd25519PublicKeyBase64()
) -> [String: Any] {
    [
        ModaUpdateConfigurationValidator.feedURLKey: feedURL,
        ModaUpdateConfigurationValidator.publicEDKey: publicKey,
        ModaUpdateConfigurationValidator.requireSignedFeedKey: true,
        ModaUpdateConfigurationValidator.requireFeedBundleIdentifierKey: true,
        ModaUpdateConfigurationValidator.verifyUpdateBeforeExtractionKey: true,
        ModaUpdateConfigurationValidator.allowsAutomaticUpdatesKey: false,
        ModaUpdateConfigurationValidator.enableSystemProfilingKey: false,
    ]
}

private func makeTemporaryAppBundle(info: [String: Any]) throws -> (root: URL, bundle: Bundle) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ModaUpdateBundleTest-\(UUID().uuidString)", isDirectory: true)
    let appURL = root.appendingPathComponent("TestApp.app", isDirectory: true)
    let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

    var plist = info
    plist["CFBundleIdentifier"] = "com.modainnovation.testapp"
    plist["CFBundleShortVersionString"] = "1.0.0"
    plist["CFBundleVersion"] = "1"
    plist["CFBundlePackageType"] = "APPL"

    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contentsURL.appendingPathComponent("Info.plist"))

    let bundle = try #require(Bundle(url: appURL))
    return (root, bundle)
}

@Suite("ModaUpdateConfigurationValidator & optional links")
struct ModaUpdateConfigurationValidatorTests {
    @Test("Valid configuration passes full validation including forbidGitHubFeed")
    func validConfigurationPasses() {
        let info = makeValidSparkleInfo()
        #expect(ModaUpdateConfigurationValidator.validate(infoDictionary: info).isEmpty)
        #expect(ModaUpdateConfigurationValidator.validate(infoDictionary: info, forbidGitHubFeed: true).isEmpty)
    }

    @Test("Nil or empty Info.plist reports all 7 required keys as missing")
    func missingKeysReported() {
        let expectedKeys: Set<String> = [
            "SUFeedURL",
            "SUPublicEDKey",
            "SURequireSignedFeed",
            "SURequireFeedBundleIdentifier",
            "SUVerifyUpdateBeforeExtraction",
            "SUAllowsAutomaticUpdates",
            "SUEnableSystemProfiling",
        ]

        let nilIssues = ModaUpdateConfigurationValidator.validate(infoDictionary: nil)
        #expect(Set(nilIssues.map(\.key)) == expectedKeys)
        #expect(nilIssues.allSatisfy { $0.kind == .missing })

        let emptyIssues = ModaUpdateConfigurationValidator.validate(infoDictionary: [:])
        #expect(Set(emptyIssues.map(\.key)) == expectedKeys)
        #expect(emptyIssues.allSatisfy { $0.kind == .missing })
    }

    @Test("SUFeedURL validates HTTPS, rejects placeholders/whitespace/HTTP, and enforces forbidGitHubFeed")
    func feedURLValidation() {
        let publicKey = makeValidEd25519PublicKeyBase64()

        // HTTP rejected
        let httpIssues = ModaUpdateConfigurationValidator.validate(
            infoDictionary: makeValidSparkleInfo(feedURL: "http://updates.modainnovation.com/appcast.xml", publicKey: publicKey)
        )
        #expect(httpIssues.map(\.kind) == [.insecureScheme])

        // Empty / whitespace treated as missing
        let emptyIssues = ModaUpdateConfigurationValidator.validate(
            infoDictionary: makeValidSparkleInfo(feedURL: "   ", publicKey: publicKey)
        )
        #expect(emptyIssues.map(\.kind) == [.missing])

        // Non-string SUFeedURL rejected
        var nonStringInfo = makeValidSparkleInfo(publicKey: publicKey)
        nonStringInfo[ModaUpdateConfigurationValidator.feedURLKey] = URL(string: "https://updates.modainnovation.com/appcast.xml")!
        let nonStringIssues = ModaUpdateConfigurationValidator.validate(infoDictionary: nonStringInfo)
        #expect(nonStringIssues.count == 1)
        #expect(nonStringIssues.first?.key == "SUFeedURL")
        #expect(nonStringIssues.first?.kind == .invalidType)

        // Leading/trailing/internal whitespace, newlines, placeholders, userinfo, fragment, invalid DNS hosts, or empty path rejected
        for bad in [
            " https://updates.modainnovation.com/appcast.xml ",
            "https://updates.modainnovation.com/app cast.xml",
            "https://updates.modainnovation.com/appcast.xml\n",
            "$(SPARKLE_FEED_URL)",
            "https://updates.modainnovation.com/$(APP_SLUG)/appcast.xml",
            "https://updates.modainnovation.com/appcast.xml?app=${SLUG}",
            "https://updates.modainnovation.com/<feed>.xml",
            "https://user:pass@updates.modainnovation.com/appcast.xml",
            "https://user@updates.modainnovation.com/appcast.xml",
            "https://updates.modainnovation.com/appcast.xml#latest",
            "https://updates.modainnovation.com",
            "https://updates.modainnovation.com/",
            "https://updates.modainnovation.com//",
            "https:///missing-host.xml",
            "https://$(FEED_HOST)/appcast.xml",
            "https://localhost/appcast.xml",
            "https://.example.com/appcast.xml",
            "https://updates..example.com/appcast.xml",
            "https://-bad.example.com/appcast.xml",
            "https://bad-.example.com/appcast.xml",
            "https://bad_host.example.com/appcast.xml",
            "https://updates.modainnovation.com../appcast.xml",
            "https://github%2Ecom/ModaInnovation/modahub/appcast.xml",
        ] {
            let issues = ModaUpdateConfigurationValidator.validate(
                infoDictionary: makeValidSparkleInfo(feedURL: bad, publicKey: publicKey)
            )
            #expect(issues.count == 1, "Expected 1 issue for \(bad), got \(issues)")
            #expect(issues.first?.key == "SUFeedURL")
            #expect(issues.first?.kind == .invalidURL, "Expected invalidURL for \(bad), got \(issues)")
        }

        // GitHub hosts allowed by default, forbidden when forbidGitHubFeed == true
        for githubURL in [
            "https://github.com/ModaInnovation/modahub/releases/latest/download/appcast.xml",
            "https://GITHUB.COM./ModaInnovation/modahub/appcast.xml",
            "https://api.github.com/repos/ModaInnovation/modahub/releases",
            "https://raw.githubusercontent.com/ModaInnovation/modahub/main/appcast.xml",
            "https://objects.githubusercontent.com/github-production-release-asset/appcast.xml",
            "https://release-assets.githubusercontent.com/appcast.xml",
            "https://modainnovation.github.io/appcast.xml",
            "https://githubassets.com/appcast.xml",
            "https://assets.githubassets.com/appcast.xml",
        ] {
            let info = makeValidSparkleInfo(feedURL: githubURL, publicKey: publicKey)
            #expect(ModaUpdateConfigurationValidator.validate(infoDictionary: info, forbidGitHubFeed: false).isEmpty)
            let issues = ModaUpdateConfigurationValidator.validate(infoDictionary: info, forbidGitHubFeed: true)
            #expect(issues.count == 1)
            #expect(issues.first?.key == "SUFeedURL")
            #expect(issues.first?.kind == .forbiddenHost)
        }

        // Lookalike non-GitHub hosts and single trailing root dot remain allowed
        for nonGitHubURL in [
            "https://updates.modainnovation.com/appcast.xml",
            "https://updates.modainnovation.com./appcast.xml",
            "https://mygithub.com/appcast.xml",
            "https://github.com.example.com/appcast.xml",
        ] {
            let info = makeValidSparkleInfo(feedURL: nonGitHubURL, publicKey: publicKey)
            #expect(ModaUpdateConfigurationValidator.validate(infoDictionary: info, forbidGitHubFeed: true).isEmpty)
        }
    }

    @Test("SUPublicEDKey rejects non-base64, non-canonical base64, wrong length, whitespace, all-zero, all-FF, and identity keys")
    func publicKeyValidation() {
        let wrongLength16 = Data(repeating: 0x07, count: 16).base64EncodedString()
        let wrongLength33 = Data(repeating: 0x07, count: 33).base64EncodedString()
        let allZero32 = Data(repeating: 0x00, count: 32).base64EncodedString()
        let allFF32 = Data(repeating: 0xFF, count: 32).base64EncodedString()
        let identity32 = Data([0x01] + Array(repeating: 0x00, count: 31)).base64EncodedString()
        let validKey = makeValidEd25519PublicKeyBase64()
        // Set unused padding bits on the final data char before '=' (canonical 32-byte key ends with '=')
        let nonCanonicalKey: String = {
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
            var chars = Array(validKey)
            let idx = chars.count - 2 // char immediately before '='
            let value = alphabet.firstIndex(of: chars[idx])!
            chars[idx] = alphabet[value ^ 0x01]
            return String(chars)
        }()

        // Whitespace-only treated as missing
        let emptyIssues = ModaUpdateConfigurationValidator.validate(
            infoDictionary: makeValidSparkleInfo(publicKey: "   \n")
        )
        #expect(emptyIssues.map(\.kind) == [.missing])

        for badKey in ["not-base64!!!", nonCanonicalKey, wrongLength16, wrongLength33, allZero32, allFF32, identity32, " \(validKey) "] {
            let issues = ModaUpdateConfigurationValidator.validate(
                infoDictionary: makeValidSparkleInfo(publicKey: badKey)
            )
            #expect(issues.count == 1, "Expected 1 issue for key \(badKey), got \(issues)")
            #expect(issues.first?.key == "SUPublicEDKey")
            #expect(issues.first?.kind == .invalidPublicKey)
        }

        let nonStringInfo: [String: Any] = {
            var info = makeValidSparkleInfo()
            info[ModaUpdateConfigurationValidator.publicEDKey] = Data(repeating: 1, count: 32)
            return info
        }()
        let nonStringIssues = ModaUpdateConfigurationValidator.validate(infoDictionary: nonStringInfo)
        #expect(nonStringIssues.count == 1)
        #expect(nonStringIssues.first?.kind == .invalidType)
    }

    @Test("Boolean security and privacy flags reject inverted values and non-boolean types")
    func booleanFlagsValidation() {
        var inverted = makeValidSparkleInfo()
        inverted[ModaUpdateConfigurationValidator.requireSignedFeedKey] = false
        inverted[ModaUpdateConfigurationValidator.requireFeedBundleIdentifierKey] = false
        inverted[ModaUpdateConfigurationValidator.verifyUpdateBeforeExtractionKey] = false
        inverted[ModaUpdateConfigurationValidator.allowsAutomaticUpdatesKey] = true
        inverted[ModaUpdateConfigurationValidator.enableSystemProfilingKey] = true

        let invertedIssues = ModaUpdateConfigurationValidator.validate(infoDictionary: inverted)
        #expect(invertedIssues.count == 5)
        #expect(invertedIssues.allSatisfy { $0.kind == .invalidValue })

        // Integers and strings must not pass as plist booleans.
        var wrongTypes = makeValidSparkleInfo()
        wrongTypes[ModaUpdateConfigurationValidator.requireSignedFeedKey] = 1
        wrongTypes[ModaUpdateConfigurationValidator.requireFeedBundleIdentifierKey] = "true"
        wrongTypes[ModaUpdateConfigurationValidator.verifyUpdateBeforeExtractionKey] = NSNumber(value: 1)
        wrongTypes[ModaUpdateConfigurationValidator.allowsAutomaticUpdatesKey] = 0
        wrongTypes[ModaUpdateConfigurationValidator.enableSystemProfilingKey] = "false"

        let typeIssues = ModaUpdateConfigurationValidator.validate(infoDictionary: wrongTypes)
        #expect(typeIssues.count == 5)
        #expect(typeIssues.allSatisfy { $0.kind == .invalidType })

        // Explicit CFBoolean values pass cleanly.
        var cfBoolInfo = makeValidSparkleInfo()
        cfBoolInfo[ModaUpdateConfigurationValidator.requireSignedFeedKey] = kCFBooleanTrue!
        cfBoolInfo[ModaUpdateConfigurationValidator.allowsAutomaticUpdatesKey] = kCFBooleanFalse!
        #expect(ModaUpdateConfigurationValidator.validate(infoDictionary: cfBoolInfo).isEmpty)
    }

    @Test("Optional SUScheduledCheckInterval and SUEnableAutomaticChecks validate types and bounds")
    func optionalScheduleAndAutoCheckValidation() {
        // Valid values pass
        for interval: Any in [3600, 86400, 3600.0] {
            var info = makeValidSparkleInfo()
            info[ModaUpdateConfigurationValidator.scheduledCheckIntervalKey] = interval
            #expect(ModaUpdateConfigurationValidator.validate(infoDictionary: info).isEmpty)
        }
        for autoCheck: Any in [true, false, kCFBooleanTrue!, kCFBooleanFalse!] {
            var info = makeValidSparkleInfo()
            info[ModaUpdateConfigurationValidator.enableAutomaticChecksKey] = autoCheck
            #expect(ModaUpdateConfigurationValidator.validate(infoDictionary: info).isEmpty)
        }

        // Invalid interval types
        for badType: Any in ["3600", true, false, kCFBooleanTrue!, 3600.5, Double.nan, Double.infinity] {
            var info = makeValidSparkleInfo()
            info[ModaUpdateConfigurationValidator.scheduledCheckIntervalKey] = badType
            let issues = ModaUpdateConfigurationValidator.validate(infoDictionary: info)
            #expect(issues.count == 1, "Expected 1 issue for interval \(badType), got \(issues)")
            #expect(issues.first?.key == "SUScheduledCheckInterval")
            #expect(issues.first?.kind == .invalidType)
        }

        // Invalid interval values (< 3600)
        for badValue: Any in [0, -1, 3599, 3599.0] {
            var info = makeValidSparkleInfo()
            info[ModaUpdateConfigurationValidator.scheduledCheckIntervalKey] = badValue
            let issues = ModaUpdateConfigurationValidator.validate(infoDictionary: info)
            #expect(issues.count == 1)
            #expect(issues.first?.key == "SUScheduledCheckInterval")
            #expect(issues.first?.kind == .invalidValue)
        }

        // Invalid SUEnableAutomaticChecks types
        for badAutoCheck: Any in [1, 0, "true", "false"] {
            var info = makeValidSparkleInfo()
            info[ModaUpdateConfigurationValidator.enableAutomaticChecksKey] = badAutoCheck
            let issues = ModaUpdateConfigurationValidator.validate(infoDictionary: info)
            #expect(issues.count == 1)
            #expect(issues.first?.key == "SUEnableAutomaticChecks")
            #expect(issues.first?.kind == .invalidType)
        }
    }

    @Test("Bundle plist round-trip validates XML booleans and rejects XML integer 1")
    func bundlePlistRoundTripValidation() throws {
        var fullInfo = makeValidSparkleInfo()
        fullInfo[ModaUpdateConfigurationValidator.scheduledCheckIntervalKey] = 86400
        fullInfo[ModaUpdateConfigurationValidator.enableAutomaticChecksKey] = true
        let (validRoot, validBundle) = try makeTemporaryAppBundle(info: fullInfo)
        defer { try? FileManager.default.removeItem(at: validRoot) }
        #expect(ModaUpdateConfigurationValidator.validate(bundle: validBundle, forbidGitHubFeed: true).isEmpty)

        // Write raw XML plist with <integer>1</integer> for SURequireSignedFeed
        let invalidRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModaUpdateBundleXML-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: invalidRoot) }
        let appURL = invalidRoot.appendingPathComponent("InvalidBool.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key><string>com.modainnovation.invalidbool</string>
            <key>SUFeedURL</key><string>https://updates.modainnovation.com/modahub/appcast.xml</string>
            <key>SUPublicEDKey</key><string>\(makeValidEd25519PublicKeyBase64())</string>
            <key>SURequireSignedFeed</key><integer>1</integer>
            <key>SURequireFeedBundleIdentifier</key><true/>
            <key>SUVerifyUpdateBeforeExtraction</key><true/>
            <key>SUAllowsAutomaticUpdates</key><false/>
            <key>SUEnableSystemProfiling</key><false/>
        </dict>
        </plist>
        """
        try Data(xml.utf8).write(to: contentsURL.appendingPathComponent("Info.plist"))
        let invalidBundle = try #require(Bundle(url: appURL))
        let issues = ModaUpdateConfigurationValidator.validate(bundle: invalidBundle)
        #expect(issues.count == 1)
        #expect(issues.first?.key == "SURequireSignedFeed")
        #expect(issues.first?.kind == .invalidType)
    }

    @Test("Bundle overload and validateStartup work on temporary .app bundles")
    func bundleOverloadAndStartupValidation() throws {
        let minimalInfo: [String: Any] = [
            ModaUpdateConfigurationValidator.feedURLKey: "https://updates.modainnovation.com/appcast.xml",
            ModaUpdateConfigurationValidator.publicEDKey: makeValidEd25519PublicKeyBase64(),
        ]
        let (root, bundle) = try makeTemporaryAppBundle(info: minimalInfo)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ModaUpdateConfigurationValidator.validateStartup(infoDictionary: bundle.infoDictionary).isEmpty)
        let fullIssues = ModaUpdateConfigurationValidator.validate(bundle: bundle)
        #expect(fullIssues.count == 5)
        #expect(fullIssues.allSatisfy { $0.kind == .missing })
    }

    @Test("UpdateCenter.start() stays idle on non-.app bundles and deduplicates repeated .startFailed events")
    @MainActor
    func updateCenterStartSurfacesConfigErrors() throws {
        // Non-.app bundle remains idle with zero events
        let nonAppCenter = UpdateCenter(bundle: .main)
        var nonAppEvents: [UpdateEvent] = []
        nonAppCenter.onEvent = { nonAppEvents.append($0) }
        nonAppCenter.start()
        #expect(nonAppCenter.phase == .idle)
        #expect(nonAppCenter.errorMessage == nil)
        #expect(nonAppEvents.isEmpty)

        let (missingRoot, missingBundle) = try makeTemporaryAppBundle(info: [:])
        defer { try? FileManager.default.removeItem(at: missingRoot) }

        let center = UpdateCenter(bundle: missingBundle)
        var events: [UpdateEvent] = []
        center.onEvent = { events.append($0) }

        center.start()
        center.start()

        #expect(!center.canCheck)
        #expect(center.errorMessage != nil)
        #expect(center.errorMessage?.contains("SUFeedURL") == true)
        #expect(center.errorMessage?.contains("SUPublicEDKey") == true)
        #expect(center.phase == .failed(center.errorMessage!))
        #expect(events == [.startFailed(center.errorMessage!)])

        // Error clears when phase transitions to a non-failed state.
        center.showUserInitiatedUpdateCheck {}
        #expect(center.errorMessage == nil)
        #expect(center.phase == .checking)

        let (badRoot, badBundle) = try makeTemporaryAppBundle(info: [
            ModaUpdateConfigurationValidator.feedURLKey: "http://insecure.example.com/appcast.xml",
            ModaUpdateConfigurationValidator.publicEDKey: "invalid-key",
        ])
        defer { try? FileManager.default.removeItem(at: badRoot) }

        let badCenter = UpdateCenter(bundle: badBundle)
        var badEvents: [UpdateEvent] = []
        badCenter.onEvent = { badEvents.append($0) }
        badCenter.start()

        #expect(!badCenter.canCheck)
        #expect(badCenter.errorMessage?.contains("SUFeedURL") == true)
        #expect(badCenter.errorMessage?.contains("SUPublicEDKey") == true)
        #expect(badEvents == [.startFailed(badCenter.errorMessage!)])
    }

    @Test("ModaUpdateView supports optional links for private repos and preserves non-optional call sites")
    @MainActor
    func modaUpdateViewOptionalLinks() async throws {
        let center = UpdateCenter(bundle: .main)
        let repoURL = URL(string: "https://github.com/ModaInnovation/example")!
        let releasesURL = URL(string: "https://github.com/ModaInnovation/example/releases")!
        let downloadsURL = URL(string: "https://modainnovation.com/downloads")!

        // Backward-compatible non-optional call site (omitting downloadsURL)
        let legacyView = ModaUpdateView(
            productSuffix: "clip",
            repositoryURL: repoURL,
            releasesURL: releasesURL,
            center: center,
            autoStart: false
        )
        #expect(legacyView.showsExternalLinks)
        #expect(legacyView.showsReleaseNotesLink)
        #expect(legacyView.externalLinks.map(\.titleKey) == ["版本记录", "GitHub 仓库"])
        _ = legacyView.body

        // Private repo mode: all external links omitted, including releaseNotesBox header link when pending update has notes
        let pendingCenter = UpdateCenter(bundle: .main)
        pendingCenter.applyFoundUpdate(
            version: "1.2.3",
            descriptionHTML: "<ul><li>Private update notes</li></ul>"
        ) { _ in }
        #expect(pendingCenter.hasPendingUpdate)
        let summaryDeadline = Date().addingTimeInterval(2.0)
        while pendingCenter.releaseNotesSummary?.isEmpty != false, Date() < summaryDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(pendingCenter.releaseNotesSummary?.isEmpty == false)
        let pendingPrivateView = ModaUpdateView(
            productSuffix: "hub",
            center: pendingCenter,
            autoStart: false
        )
        #expect(!pendingPrivateView.showsExternalLinks)
        #expect(!pendingPrivateView.showsReleaseNotesLink)
        _ = pendingPrivateView.body

        let privateView = ModaUpdateView(
            productSuffix: "hub",
            center: center,
            autoStart: false
        )
        #expect(!privateView.showsExternalLinks)
        #expect(!privateView.showsReleaseNotesLink)
        #expect(privateView.externalLinks.isEmpty)
        _ = privateView.body

        // Website downloads page only
        let downloadsOnlyView = ModaUpdateView(
            productSuffix: "hub",
            downloadsURL: downloadsURL,
            center: center,
            autoStart: false
        )
        #expect(downloadsOnlyView.showsExternalLinks)
        #expect(!downloadsOnlyView.showsReleaseNotesLink)
        #expect(downloadsOnlyView.externalLinks.map(\.titleKey) == ["官网下载"])
        #expect(downloadsOnlyView.externalLinks.first?.url == downloadsURL)
        _ = downloadsOnlyView.body

        // All three links present in expected order
        let fullView = ModaUpdateView(
            productSuffix: "example",
            repositoryURL: repoURL,
            releasesURL: releasesURL,
            downloadsURL: downloadsURL,
            center: center,
            autoStart: false
        )
        #expect(fullView.externalLinks.map(\.titleKey) == ["版本记录", "官网下载", "GitHub 仓库"])
        _ = fullView.body
    }
}
