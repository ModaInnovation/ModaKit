import CryptoKit
import Foundation
import os
import Testing
@testable import ModaAppCore

private func makeEcosystemLocale(_ language: ModaLanguage) -> ModaLocale {
    let suite = "ModaEcosystemTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    return ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] }, observeSystemLocaleChanges: false)
}

private struct StubInstallationChecker: ModaAppInstallationChecking {
    let installed: [String: URL]
    let recordMainThread: OSAllocatedUnfairLock<Bool>?

    init(installed: [String: URL] = [:], recordMainThread: OSAllocatedUnfairLock<Bool>? = nil) {
        self.installed = installed
        self.recordMainThread = recordMainThread
    }

    func installedAppURL(for product: ModaEcosystemProduct) -> URL? {
        if let recordMainThread, Thread.isMainThread {
            recordMainThread.withLock { $0 = true }
        }
        return installed[product.bundleID]
    }
}

private func makeSignedEnvelopeData(
    schemaVersion: String = "1.0",
    envelopeSchemaVersion: String? = nil,
    sequence: UInt64 = 1,
    keyID: String = "test-v1",
    privateKey: Curve25519.Signing.PrivateKey,
    products: [[String: Any]]
) throws -> Data {
    let documentObject: [String: Any] = [
        "schemaVersion": schemaVersion,
        "sequence": sequence,
        "generatedAt": "2026-12-28T12:00:00Z",
        "products": products,
        "releases": [],
        "entitlements": [],
    ]
    let payload = try JSONSerialization.data(withJSONObject: documentObject, options: [.sortedKeys])
    let envVersion = envelopeSchemaVersion ?? schemaVersion
    let signedMessage = ModaEcosystemRemoteCatalog.signedMessage(
        payload: payload,
        schemaVersion: envVersion,
        keyID: keyID
    )
    let signature = try privateKey.signature(for: signedMessage).base64EncodedString()
    let envelope = ModaEcosystemRemoteCatalog.SignedEnvelope(
        schemaVersion: envVersion,
        keyID: keyID,
        payload: payload,
        signature: signature
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(envelope)
}

@Suite("ModaEcosystem", .serialized)
struct ModaEcosystemTests {
    @Test("Builtin catalog contains all Moda products with unique identifiers and matches product-index metadata")
    func builtinCatalogCompleteness() {
        let products = ModaEcosystemCatalog.builtinProducts
        #expect(products.count == 9)
        #expect(ModaEcosystemCatalog.apps.count == 8)
        #expect(Set(products.map(\.productID)).count == products.count)
        #expect(Set(products.map(\.slug)).count == products.count)
        #expect(Set(products.map(\.bundleID)).count == products.count)
        #expect(products.filter(\.isHub).count == 1)
        #expect(ModaEcosystemCatalog.hub.slug == "modahub")
        #expect(ModaEcosystemCatalog.hub.websiteURL?.absoluteString == "https://modainnovation.com/downloads")

        let expected: [(slug: String, productID: String, bundleID: String, displayName: String, en: String, zh: String)] = [
            ("modahub", "moda.hub", "com.modainnovation.modahub", "Moda Hub", "Install and update every Moda app in one place", "一站安装与集中更新全部 Moda 应用"),
            ("modashot", "moda.shot", "com.modashot.capture", "modaShot", "Screen capture and recording for Mac", "屏幕截图、标注与录屏工具"),
            ("modapaste", "moda.paste", "com.modainnovation.modapaste", "modaPaste", "Clipboard history for Mac", "剪贴板历史记录与快捷粘贴"),
            ("modabar", "moda.bar", "com.modainnovation.modabar", "modaBar", "Menu bar manager for Mac", "整理与收纳 Mac 菜单栏图标"),
            ("modatile", "moda.tile", "com.modainnovation.modatile", "modaTile", "Window tiling for Mac", "窗口分屏与快捷键布局管理"),
            ("modanitor", "moda.nitor", "com.modainnovation.modanitor", "modaNitor", "Diagnostics for Mac", "查清 Mac 为什么变慢、不休眠"),
            ("modaclean", "moda.clean", "com.modainnovation.modaclean", "modaClean", "Clean up after AI agents", "清理 AI Agent 留下的文件"),
            ("modazip", "moda.zip", "com.modainnovation.modazip", "modaZip", "Preview, extract and create archives on Mac", "预览、解压和创建压缩包"),
            ("modatodo", "moda.todo", "com.modainnovation.modatodo", "modaTodo", "Capture to-dos and keep one in view", "从菜单栏记录待办，用桌面浮条查看当前任务"),
        ]

        let zh = makeEcosystemLocale(.chinese)
        let en = makeEcosystemLocale(.english)
        for item in expected {
            let match = products.first { $0.slug == item.slug }
            #expect(match != nil)
            #expect(match?.productID == item.productID)
            #expect(match?.bundleID == item.bundleID)
            #expect(match?.displayName == item.displayName)
            #expect(match?.summary(in: en) == item.en)
            #expect(match?.summary(in: zh) == item.zh)
            #expect(match?.iconResourceName == "moda-icon-\(item.slug)")
        }

        // Summary fallback when one locale string is empty
        let onlyEN = ModaEcosystemProduct(
            productID: "moda.test", slug: "modatest", bundleID: "com.modainnovation.modatest",
            displayName: "modaTest", brandPrefix: "moda", productSuffix: "Test",
            summaryEN: "English only", summaryZH: "", symbolName: "app"
        )
        #expect(onlyEN.summary(in: zh) == "English only")
        #expect(onlyEN.summary(in: en) == "English only")
    }

    @Test("Affinity orders, current product lookup, hub check, and catalog merge behave accurately")
    func affinityLookupAndMerge() {
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modashot") == ["modapaste", "modabar", "modatile", "modazip", "modaclean", "modanitor", "modatodo"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modapaste") == ["modashot", "modatile", "modabar", "modazip", "modaclean", "modanitor", "modatodo"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modabar") == ["modatile", "modanitor", "modashot", "modapaste", "modaclean", "modazip", "modatodo"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modatile") == ["modabar", "modapaste", "modashot", "modanitor", "modazip", "modaclean", "modatodo"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modaclean") == ["modanitor", "modazip", "modabar", "modashot", "modapaste", "modatile", "modatodo"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modanitor") == ["modaclean", "modabar", "modatile", "modazip", "modashot", "modapaste", "modatodo"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modazip") == ["modaclean", "modapaste", "modashot", "modatile", "modabar", "modanitor", "modatodo"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "modatodo") == ["modapaste", "modashot", "modatile", "modabar", "modanitor", "modaclean", "modazip"])
        #expect(ModaEcosystemCatalog.affinityOrder(for: "unknown") == ["modashot", "modapaste", "modabar", "modatile", "modanitor", "modaclean", "modazip", "modatodo"])

        #expect(ModaEcosystemCatalog.currentProduct(bundleID: "com.modashot.capture")?.slug == "modashot")
        #expect(ModaEcosystemCatalog.currentProduct(bundleID: "com.modainnovation.modatodo")?.slug == "modatodo")
        #expect(ModaEcosystemCatalog.currentProduct(bundleID: "COM.MODAINNOVATION.MODAHUB")?.isHub == true)
        #expect(ModaEcosystemCatalog.currentProduct(bundleID: "com.example.other") == nil)
        #expect(ModaEcosystemCatalog.isCurrentAppHub(bundleID: "com.modainnovation.modahub"))
        #expect(!ModaEcosystemCatalog.isCurrentAppHub(bundleID: "com.modainnovation.modabar"))
        #expect(!ModaEcosystemCatalog.isCurrentAppHub(bundleID: nil))

        let duplicateByID = ModaEcosystemProduct(
            productID: "moda.bar", slug: "modabar-alt", bundleID: "com.modainnovation.alt",
            displayName: "Overwritten Bar", brandPrefix: "moda", productSuffix: "Bar",
            summaryEN: "Should not replace builtin", summaryZH: "不应覆盖", symbolName: "circle"
        )
        let duplicateByBundle = ModaEcosystemProduct(
            productID: "moda.bar2", slug: "modabar2", bundleID: "com.modainnovation.modabar",
            displayName: "Duplicate Bundle", brandPrefix: "moda", productSuffix: "Bar2",
            summaryEN: "Duplicate bundle", summaryZH: "重复", symbolName: "circle"
        )
        let duplicateBySlug = ModaEcosystemProduct(
            productID: "moda.bar3", slug: "modabar", bundleID: "com.modainnovation.modabar3",
            displayName: "Duplicate Slug", brandPrefix: "moda", productSuffix: "Bar3",
            summaryEN: "Duplicate slug", summaryZH: "重复", symbolName: "circle"
        )
        let futureProduct = ModaEcosystemProduct(
            productID: "moda.notes", slug: "modanotes", bundleID: "com.modainnovation.modanotes",
            displayName: "modaNotes", brandPrefix: "moda", productSuffix: "Notes",
            summaryEN: "Quick notes for Mac", summaryZH: "轻量 Mac 笔记工具", symbolName: "note.text"
        )
        let merged = ModaEcosystemCatalog.mergeCatalog(remote: [duplicateByID, duplicateByBundle, duplicateBySlug, futureProduct])
        #expect(merged.count == ModaEcosystemCatalog.builtinProducts.count + 1)
        #expect(merged.first(where: { $0.slug == "modabar" })?.displayName == "modaBar")
        #expect(merged.last?.slug == "modanotes")
    }

    @Test("WorkspaceAppInstallationChecker filters excluded paths and verifies fallback Info.plist bundle IDs")
    func workspaceCheckerFilteringAndFallback() throws {
        let fm = FileManager.default
        let cachesRoot = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ModaEcosystemTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: cachesRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: cachesRoot) }

        func makeAppBundle(at parent: URL, name: String, bundleID: String) throws -> URL {
            let appURL = parent.appendingPathComponent("\(name).app", isDirectory: true)
            let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundlePackageType": "APPL"]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            return appURL
        }

        let validApp = try makeAppBundle(at: cachesRoot, name: "modaBar", bundleID: "com.modainnovation.modabar")
        #expect(WorkspaceAppInstallationChecker.isValidInstalledAppURL(validApp))

        let wrongBundleApp = try makeAppBundle(at: cachesRoot, name: "modaTile", bundleID: "com.evil.impostor")
        #expect(WorkspaceAppInstallationChecker.isValidInstalledAppURL(wrongBundleApp))

        let excludedPaths = [
            "/Users/test/.Trash/modaShot.app",
            "/Volumes/DMG/modaShot.app",
            "/Users/test/Library/Developer/Xcode/DerivedData/modaShot.app",
            "/Users/test/repo/.build/debug/modaShot.app",
            "/tmp/modaShot.app",
            "/private/tmp/modaShot.app",
            "/private/var/folders/xx/yy/T/modaShot.app",
            "/var/folders/xx/yy/T/modaShot.app",
        ]
        for path in excludedPaths {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            #expect(!WorkspaceAppInstallationChecker.isValidInstalledAppURL(url), "Should reject \(path)")
        }
        #expect(!WorkspaceAppInstallationChecker.isValidInstalledAppURL(URL(string: "https://modainnovation.com/app.app")!))
        #expect(!WorkspaceAppInstallationChecker.isValidInstalledAppURL(cachesRoot.appendingPathComponent("NotAnApp.txt")))
        #expect(!WorkspaceAppInstallationChecker.isValidInstalledAppURL(cachesRoot.appendingPathComponent("Missing.app")))

        let checker = WorkspaceAppInstallationChecker(
            workspaceLookup: { bundleID in
                if bundleID == "com.modainnovation.modabar" {
                    return URL(fileURLWithPath: "/tmp/modaBar.app", isDirectory: true)
                }
                return nil
            },
            fallbackDirectories: [cachesRoot]
        )
        let bar = ModaEcosystemCatalog.apps.first { $0.slug == "modabar" }!
        let tile = ModaEcosystemCatalog.apps.first { $0.slug == "modatile" }!
        // Workspace returned excluded /tmp path -> falls back to cachesRoot/modaBar.app and verifies bundle ID
        #expect(checker.installedAppURL(for: bar) == validApp)
        // Wrong CFBundleIdentifier in fallback bundle -> rejected
        #expect(checker.installedAppURL(for: tile) == nil)
    }

    @Test("Recommender state machine covers hub suppression, routing, rotation, affinity order, and future products")
    func recommenderStateMachine() {
        let recommender = ModaEcosystemRecommender()
        let zh = makeEcosystemLocale(.chinese)
        let en = makeEcosystemLocale(.english)
        let hubURL = URL(fileURLWithPath: "/Applications/Moda Hub.app")
        let pasteURL = URL(fileURLWithPath: "/Applications/modaPaste.app")
        let baseDate = Date(timeIntervalSince1970: floor(1_700_000_000 / (2 * 86_400)) * (2 * 86_400))

        // Hub app suppresses recommendation completely
        let hubSnapshot = ModaEcosystemSnapshot(currentSlug: "modahub", installedURLsBySlug: ["modahub": hubURL])
        #expect(recommender.recommendedProduct(in: hubSnapshot, date: baseDate) == nil)

        // Uninstalled siblings sorted by affinity order, future remote product appended
        let future = ModaEcosystemProduct(
            productID: "moda.notes", slug: "modanotes", bundleID: "com.modainnovation.modanotes",
            displayName: "modaNotes", brandPrefix: "moda", productSuffix: "Notes",
            summaryEN: "Notes", summaryZH: "笔记", symbolName: "note.text"
        )
        let withFuture = ModaEcosystemCatalog.mergeCatalog(remote: [future])
        let shotSnapshot = ModaEcosystemSnapshot(
            products: withFuture,
            currentSlug: "modashot",
            installedURLsBySlug: ["modapaste": pasteURL]
        )
        let siblings = recommender.uninstalledSiblings(in: shotSnapshot)
        #expect(siblings.map(\.slug) == ["modabar", "modatile", "modazip", "modaclean", "modanitor", "modatodo", "modanotes"])

        // 2-day bucket rotation and safe negative / extreme offsets
        let pick0 = recommender.recommendedProduct(in: shotSnapshot, date: baseDate, rotationOffset: 0)
        let pickSameBucket = recommender.recommendedProduct(in: shotSnapshot, date: baseDate.addingTimeInterval(86_400), rotationOffset: 0)
        let pickNextBucket = recommender.recommendedProduct(in: shotSnapshot, date: baseDate.addingTimeInterval(2 * 86_400 + 10), rotationOffset: 0)
        let pickOffset1 = recommender.recommendedProduct(in: shotSnapshot, date: baseDate, rotationOffset: 1)
        let pickNegative = recommender.recommendedProduct(in: shotSnapshot, date: baseDate, rotationOffset: -1)
        #expect(pick0 == pickSameBucket)
        #expect(pickNextBucket == pickOffset1)
        #expect(pick0 != pickOffset1)
        #expect(pickNegative != nil)
        #expect(recommender.recommendedProduct(in: shotSnapshot, date: baseDate, rotationOffset: Int.max) != nil)
        #expect(recommender.recommendedProduct(in: shotSnapshot, date: baseDate, rotationOffset: Int.min) != nil)

        // Routing: Hub NOT installed -> uniform /downloads/<slug>[/zh]?from=<slug>&slot=<slot>
        let bar = ModaEcosystemCatalog.apps.first { $0.slug == "modabar" }!
        let destEN = recommender.destination(for: bar, in: shotSnapshot, slot: .update, locale: en)
        #expect(destEN == .openWebDownload(URL(string: "https://modainnovation.com/downloads/modabar?from=modashot&slot=update")!))
        let destZH = recommender.destination(for: bar, in: shotSnapshot, slot: .moreApps, locale: zh)
        #expect(destZH == .openWebDownload(URL(string: "https://modainnovation.com/downloads/modabar/zh?from=modashot&slot=more_apps")!))

        // Nil currentSlug omits `from` query parameter
        let anonSnapshot = ModaEcosystemSnapshot(currentSlug: nil, installedURLsBySlug: [:])
        #expect(
            recommender.destination(for: bar, in: anonSnapshot, slot: .update, locale: en)
                == .openWebDownload(URL(string: "https://modainnovation.com/downloads/modabar?slot=update")!)
        )
        #expect(
            recommender.destination(for: ModaEcosystemCatalog.hub, in: anonSnapshot, slot: .moreApps, locale: zh)
                == .openWebDownload(URL(string: "https://modainnovation.com/downloads/zh?slot=more_apps")!)
        )

        // Routing: Hub installed -> modahub://install/<slug>
        let withHubSnapshot = ModaEcosystemSnapshot(
            currentSlug: "modashot",
            installedURLsBySlug: ["modahub": hubURL, "modapaste": pasteURL]
        )
        #expect(
            recommender.destination(for: bar, in: withHubSnapshot, slot: .update, locale: en)
                == .openInHub(URL(string: "modahub://install/modabar")!)
        )
        // Installed sibling routes to openInstalledApp
        let paste = ModaEcosystemCatalog.apps.first { $0.slug == "modapaste" }!
        #expect(
            recommender.destination(for: paste, in: withHubSnapshot, slot: .moreApps, locale: en)
                == .openInstalledApp(pasteURL)
        )
        // Installed hub routes to openInstalledApp
        #expect(
            recommender.destination(for: ModaEcosystemCatalog.hub, in: withHubSnapshot, slot: .moreApps, locale: en)
                == .openInstalledApp(hubURL)
        )

        // All siblings installed + Hub missing -> recommends Hub
        var allAppsInstalled: [String: URL] = [:]
        for app in ModaEcosystemCatalog.apps {
            allAppsInstalled[app.slug] = URL(fileURLWithPath: "/Applications/\(app.displayName).app")
        }
        let allAppsNoHub = ModaEcosystemSnapshot(currentSlug: "modashot", installedURLsBySlug: allAppsInstalled)
        #expect(recommender.recommendedProduct(in: allAppsNoHub, date: baseDate)?.isHub == true)

        // All siblings + Hub installed -> nil
        var allInstalled = allAppsInstalled
        allInstalled["modahub"] = hubURL
        let everythingInstalled = ModaEcosystemSnapshot(currentSlug: "modashot", installedURLsBySlug: allInstalled)
        #expect(recommender.recommendedProduct(in: everythingInstalled, date: baseDate) == nil)

        // Website URLs
        #expect(recommender.websiteURL(currentSlug: "modatile", slot: .moreApps, locale: en).absoluteString == "https://modainnovation.com?from=modatile&slot=more_apps")
        #expect(recommender.websiteURL(currentSlug: "modatile", slot: .moreApps, locale: zh).absoluteString == "https://modainnovation.com/zh?from=modatile&slot=more_apps")
        #expect(recommender.websiteURL(currentSlug: nil, slot: .update, locale: en).absoluteString == "https://modainnovation.com?slot=update")

        // More Apps order: uninstalled siblings, installed siblings, current app last
        let ordered = recommender.orderedAppsForMoreApps(in: shotSnapshot)
        #expect(ordered.last?.slug == "modashot")
        #expect(ordered.dropLast().last?.slug == "modapaste")
        #expect(ordered.first?.slug == "modabar")
    }

    @Test("ModaEcosystemRemoteCatalog verifies Ed25519 signatures, rejects tampering/rollback/bad schema, caches 7d, and respects privacy")
    func remoteCatalogVerificationAndPrivacy() async throws {
        // Compiled-in production public key must be a valid 32-byte Curve25519 key
        let prodRaw = try #require(ModaEcosystemRemoteCatalog.defaultTrustedKeys[ModaEcosystemRemoteCatalog.defaultKeyID])
        #expect(prodRaw.count == 32)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: prodRaw)

        let privateKey = Curve25519.Signing.PrivateKey()
        let trustedKeys = ["test-v1": privateKey.publicKey.rawRepresentation]
        let sampleProducts: [[String: Any]] = [
            [
                "schemaVersion": "1.0",
                "productId": "moda.bar",
                "bundleId": "com.modainnovation.modabar",
                "displayName": "modaBar",
                "summary": "Menu bar manager for Mac",
                "localizedSummaries": ["zh-Hans": "整理与收纳 Mac 菜单栏图标"],
                "availability": "available",
                "websiteURL": "https://modainnovation.com/modabar",
                "releaseChannel": "stable",
            ],
            [
                "schemaVersion": "1.0",
                "productId": "moda.notes",
                "bundleId": "com.modainnovation.modanotes",
                "displayName": "modaNotes",
                "summary": "Fast notes for Mac",
                "localizedSummaries": ["zh-Hans": "轻量 Mac 笔记工具"],
                "availability": "available",
                "websiteURL": "https://modainnovation.com/modanotes",
                "releaseChannel": "stable",
            ],
            [
                "schemaVersion": "1.0",
                "productId": "moda.beta",
                "bundleId": "com.modainnovation.modabeta",
                "displayName": "modaBeta",
                "summary": "Beta app",
                "availability": "available",
                "releaseChannel": "beta",
            ],
            [
                "schemaVersion": "1.0",
                "productId": "moda.retired",
                "bundleId": "com.modainnovation.modaretired",
                "displayName": "modaRetired",
                "summary": "Unavailable app",
                "availability": "unavailable",
                "releaseChannel": "stable",
            ],
        ]

        // Valid signature (minor schema 1.1 accepted; beta/unavailable filtered; slug derived from websiteURL)
        let validData = try makeSignedEnvelopeData(
            schemaVersion: "1.1",
            sequence: 10,
            keyID: "test-v1",
            privateKey: privateKey,
            products: sampleProducts
        )
        let verified = try ModaEcosystemRemoteCatalog.verifyEnvelopeData(validData, trustedKeys: trustedKeys)
        #expect(verified.products.map(\.slug) == ["modabar", "modanotes"])
        let merged = ModaEcosystemCatalog.mergeCatalog(remote: verified.products)
        #expect(merged.count == ModaEcosystemCatalog.builtinProducts.count + 1)
        #expect(merged.last?.slug == "modanotes")
        #expect(merged.last?.summaryZH == "轻量 Mac 笔记工具")

        // Tampered payload rejected
        var tamperedJSON = try #require(JSONSerialization.jsonObject(with: validData) as? [String: Any])
        tamperedJSON["payload"] = Data("{\"tampered\":true}".utf8).base64EncodedString()
        let tamperedData = try JSONSerialization.data(withJSONObject: tamperedJSON)
        #expect(throws: ModaEcosystemRemoteCatalogError.invalidSignature) {
            _ = try ModaEcosystemRemoteCatalog.verifyEnvelopeData(tamperedData, trustedKeys: trustedKeys)
        }

        // Unknown keyID rejected
        let unknownKeyData = try makeSignedEnvelopeData(
            keyID: "unknown-key",
            privateKey: privateKey,
            products: sampleProducts
        )
        #expect(throws: ModaEcosystemRemoteCatalogError.unknownSigningKey("unknown-key")) {
            _ = try ModaEcosystemRemoteCatalog.verifyEnvelopeData(unknownKeyData, trustedKeys: trustedKeys)
        }

        // Schema version mismatch rejected
        let mismatchData = try makeSignedEnvelopeData(
            schemaVersion: "1.0",
            envelopeSchemaVersion: "1.1",
            privateKey: privateKey,
            products: sampleProducts
        )
        #expect(throws: ModaEcosystemRemoteCatalogError.schemaVersionMismatch(envelope: "1.1", document: "1.0")) {
            _ = try ModaEcosystemRemoteCatalog.verifyEnvelopeData(mismatchData, trustedKeys: trustedKeys)
        }

        // Incompatible major schema rejected
        let majorV2Data = try makeSignedEnvelopeData(
            schemaVersion: "2.0",
            privateKey: privateKey,
            products: sampleProducts
        )
        #expect(throws: ModaEcosystemRemoteCatalogError.incompatibleSchema("2.0")) {
            _ = try ModaEcosystemRemoteCatalog.verifyEnvelopeData(majorV2Data, trustedKeys: trustedKeys)
        }

        // Privacy invariant, 7-day cache TTL, and sequence rollback guard
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ModaEcoCatalog-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheURL = dir.appendingPathComponent("ecosystem-catalog-v1.json")
        let fetchCount = OSAllocatedUnfairLock(initialState: 0)
        let responseBox = OSAllocatedUnfairLock<Result<Data, Error>>(initialState: .success(validData))
        let clockBox = OSAllocatedUnfairLock<Date>(initialState: Date(timeIntervalSince1970: 1_700_000_000))

        let catalog = ModaEcosystemRemoteCatalog(
            trustedKeys: trustedKeys,
            cacheURL: cacheURL,
            cacheTTL: 7 * 24 * 60 * 60,
            fetcher: { _, _, _ in
                fetchCount.withLock { $0 += 1 }
                return try responseBox.withLock { try $0.get() }
            },
            now: { clockBox.withLock { $0 } }
        )

        // allowsNetwork: false makes zero fetches
        let offlineEmpty = await catalog.loadProducts(allowsNetwork: false)
        #expect(offlineEmpty.isEmpty)
        #expect(fetchCount.withLock { $0 } == 0)

        // allowsNetwork: true fetches, verifies, and caches
        let fetched = await catalog.loadProducts(allowsNetwork: true)
        #expect(fetched.map(\.slug) == ["modabar", "modanotes"])
        #expect(fetchCount.withLock { $0 } == 1)

        // Within 7-day TTL: served from cache with zero additional fetches
        clockBox.withLock { $0 = $0.addingTimeInterval(6 * 24 * 60 * 60) }
        let cached = await catalog.loadProducts(allowsNetwork: true)
        #expect(cached.map(\.slug) == ["modabar", "modanotes"])
        #expect(fetchCount.withLock { $0 } == 1)

        // Sequence rollback rejected directly
        let rollbackData = try makeSignedEnvelopeData(
            sequence: 5,
            privateKey: privateKey,
            products: sampleProducts
        )
        responseBox.withLock { $0 = .success(rollbackData) }
        await #expect(throws: ModaEcosystemRemoteCatalogError.sequenceRollback(previous: 10, received: 5)) {
            _ = try await catalog.refreshFromNetwork()
        }

        // Expired TTL falls back to verified cache when refresh fails
        clockBox.withLock { $0 = $0.addingTimeInterval(2 * 24 * 60 * 60) }
        responseBox.withLock { $0 = .failure(URLError(.notConnectedToInternet)) }
        let fallback = await catalog.loadProducts(allowsNetwork: true)
        #expect(fallback.map(\.slug) == ["modabar", "modanotes"])
        #expect(fetchCount.withLock { $0 } == 3)
    }

    @Test("ModaEcosystemStore persists dismissal, rotates recommendations, probes off main thread, and routes actions")
    @MainActor
    func storePersistenceRotationAndRouting() async throws {
        let suite = "ModaEcosystemStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let sawMainThread = OSAllocatedUnfairLock(initialState: false)
        let hubURL = URL(fileURLWithPath: "/Applications/Moda Hub.app")
        let pasteURL = URL(fileURLWithPath: "/Applications/modaPaste.app")
        var openedURLs: [URL] = []
        var openedApps: [URL] = []

        let store = ModaEcosystemStore(
            checker: StubInstallationChecker(
                installed: [
                    "com.modainnovation.modahub": hubURL,
                    "com.modainnovation.modapaste": pasteURL,
                ],
                recordMainThread: sawMainThread
            ),
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: nil,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            openURL: { openedURLs.append($0) },
            openApplication: { openedApps.append($0) }
        )

        #expect(!store.isDismissed)
        #expect(!store.isCurrentAppHub)

        await store.refreshAsync(allowsRemoteCatalog: false)
        #expect(!sawMainThread.withLock { $0 })
        #expect(store.snapshot.isHubInstalled)
        #expect(store.snapshot.isInstalled("modapaste"))

        let first = try #require(store.recommendedProduct())
        store.showNext()
        let second = try #require(store.recommendedProduct())
        #expect(store.rotationOffset == 1)
        #expect(first != second)

        let bar = ModaEcosystemCatalog.apps.first { $0.slug == "modabar" }!
        let paste = ModaEcosystemCatalog.apps.first { $0.slug == "modapaste" }!
        store.open(bar, slot: .update, locale: makeEcosystemLocale(.english))
        store.open(paste, slot: .moreApps, locale: makeEcosystemLocale(.english))
        store.openWebsite(slot: .moreApps, locale: makeEcosystemLocale(.chinese))
        #expect(openedURLs == [
            URL(string: "modahub://install/modabar")!,
            URL(string: "https://modainnovation.com/zh?from=modashot&slot=more_apps")!,
        ])
        #expect(openedApps == [pasteURL])

        store.setDismissed(true)
        #expect(store.isDismissed)
        #expect(defaults.bool(forKey: ModaEcosystemPreferences.recommendationsHiddenKey))

        let reloaded = ModaEcosystemStore(
            checker: StubInstallationChecker(),
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: nil
        )
        #expect(reloaded.isDismissed)
        reloaded.setDismissed(false)
        #expect(!defaults.bool(forKey: ModaEcosystemPreferences.recommendationsHiddenKey))
    }

    @Test("ModaEcosystemRemoteCatalog prevents concurrent actor-reentrancy and cross-process rollback overwrites")
    func remoteCatalogConcurrentAndCrossProcessRollback() async throws {
        actor FetchGate {
            private var entered = false
            private var enteredWaiter: CheckedContinuation<Void, Never>?
            private var releaseWaiter: CheckedContinuation<Void, Never>?
            private var released = false

            func markEnteredAndWait() async {
                entered = true
                enteredWaiter?.resume()
                enteredWaiter = nil
                if !released {
                    await withCheckedContinuation { continuation in
                        releaseWaiter = continuation
                    }
                }
            }

            func waitUntilEntered() async {
                if entered { return }
                await withCheckedContinuation { continuation in
                    enteredWaiter = continuation
                }
            }

            func release() {
                released = true
                releaseWaiter?.resume()
                releaseWaiter = nil
            }
        }

        let privateKey = Curve25519.Signing.PrivateKey()
        let trustedKeys = ["test-v1": privateKey.publicKey.rawRepresentation]

        func envelope(sequence: UInt64, slug: String) throws -> Data {
            try makeSignedEnvelopeData(
                sequence: sequence,
                keyID: "test-v1",
                privateKey: privateKey,
                products: [[
                    "schemaVersion": "1.0",
                    "productId": "moda.\(slug)",
                    "bundleId": "com.modainnovation.moda\(slug)",
                    "displayName": "moda\(slug.capitalized)",
                    "summary": "Product \(slug)",
                    "availability": "available",
                    "websiteURL": "https://modainnovation.com/moda\(slug)",
                    "releaseChannel": "stable",
                ]]
            )
        }

        // 1. Concurrent actor-reentrancy on the same catalog instance
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModaEcoRollback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sharedCacheURL = dir.appendingPathComponent("ecosystem-catalog-v1.json")

        let seq10Data = try envelope(sequence: 10, slug: "old")
        let seq11Data = try envelope(sequence: 11, slug: "new")
        let callCounter = OSAllocatedUnfairLock(initialState: 0)
        let reentrancyGate = FetchGate()

        let catalog = ModaEcosystemRemoteCatalog(
            trustedKeys: trustedKeys,
            cacheURL: sharedCacheURL,
            fetcher: { _, _, _ in
                let callIndex = callCounter.withLock { count -> Int in
                    count += 1
                    return count
                }
                if callIndex == 1 {
                    await reentrancyGate.markEnteredAndWait()
                    return seq10Data
                }
                return seq11Data
            }
        )

        let slowOldTask = Task {
            try await catalog.refreshFromNetwork()
        }
        await reentrancyGate.waitUntilEntered()
        let newerResult = try await catalog.refreshFromNetwork()
        #expect(newerResult.map(\.slug) == ["modanew"])
        await reentrancyGate.release()

        await #expect(throws: ModaEcosystemRemoteCatalogError.sequenceRollback(previous: 11, received: 10)) {
            _ = try await slowOldTask.value
        }
        let persistedAfterReentrancy = await catalog.cachedProducts()
        #expect(persistedAfterReentrancy?.map(\.slug) == ["modanew"])

        // 2. Cross-process shared cache rollback (two distinct catalog actors sharing cacheURL)
        let crossCacheURL = dir.appendingPathComponent("shared-process-cache.json")
        let seq12Data = try envelope(sequence: 12, slug: "newer")
        let crossGate = FetchGate()

        let appA = ModaEcosystemRemoteCatalog(
            trustedKeys: trustedKeys,
            cacheURL: crossCacheURL,
            fetcher: { _, _, _ in
                await crossGate.markEnteredAndWait()
                return seq10Data
            }
        )
        let appB = ModaEcosystemRemoteCatalog(
            trustedKeys: trustedKeys,
            cacheURL: crossCacheURL,
            fetcher: { _, _, _ in
                seq12Data
            }
        )

        let appATask = Task {
            try await appA.refreshFromNetwork()
        }
        await crossGate.waitUntilEntered()
        let appBResult = try await appB.refreshFromNetwork()
        #expect(appBResult.map(\.slug) == ["modanewer"])
        await crossGate.release()

        await #expect(throws: ModaEcosystemRemoteCatalogError.sequenceRollback(previous: 12, received: 10)) {
            _ = try await appATask.value
        }
        let persistedAfterCrossProcess = await appA.cachedProducts()
        #expect(persistedAfterCrossProcess?.map(\.slug) == ["modanewer"])
    }
}
