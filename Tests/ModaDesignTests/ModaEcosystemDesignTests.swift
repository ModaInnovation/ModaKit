import AppKit
import CryptoKit
import Foundation
import ModaAppCore
import os
import SwiftUI
import Testing
@testable import ModaDesign

private func makeDesignLocale(_ language: ModaLanguage) -> ModaLocale {
    let suite = "ModaEcosystemDesignTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    return ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] }, observeSystemLocaleChanges: false)
}

@MainActor
private func smokeRender<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name) throws {
    _ = NSApplication.shared
    let host = NSHostingView(
        rootView: view
            .frame(width: size.width, height: size.height)
            .background(ModaTheme.surfaceWindow)
    )
    host.appearance = NSAppearance(named: appearance)
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
}

@Suite("ModaEcosystemDesign", .serialized)
struct ModaEcosystemDesignTests {
    @Test("All 8 bundled ecosystem app icons load at 128x128 from both Bundle.module and ModaEcosystemIconCache")
    @MainActor
    func bundledIconsLoadAt128x128() throws {
        #expect(ModaEcosystemCatalog.builtinProducts.count == 8)
        for product in ModaEcosystemCatalog.builtinProducts {
            let resourceName = try #require(product.iconResourceName)
            let url = try #require(Bundle.module.url(forResource: resourceName, withExtension: "png"))
            let data = try Data(contentsOf: url)
            let rep = try #require(NSBitmapImageRep(data: data))
            #expect(rep.pixelsWide == 128, "\(resourceName) width was \(rep.pixelsWide)")
            #expect(rep.pixelsHigh == 128, "\(resourceName) height was \(rep.pixelsHigh)")

            let cached = try #require(ModaEcosystemIconCache.image(for: product))
            #expect(cached.isValid)
        }
    }

    @Test("ModaDesignLocalization includes all ecosystem referral strings in EN and ZH")
    func ecosystemLocalizationCompleteness() {
        let zh = makeDesignLocale(.chinese)
        let en = makeDesignLocale(.english)
        let keys = [
            "更多 Moda 应用",
            "换一个",
            "查看全部",
            "隐藏",
            "获取 Moda Hub",
            "下载 Moda Hub",
            "在 Hub 安装",
            "了解与下载",
            "打开",
            "下载",
            "全部应用",
            "当前应用",
            "访问官网",
            "显示更新页推荐",
        ]
        for key in keys {
            let expected = ModaDesignLocalization.table.english[key]
            #expect(expected != nil, "Missing translation key: \(key)")
            #expect(ModaDesignLocalization.localized(key, in: zh) == key)
            #expect(ModaDesignLocalization.localized(key, in: en) == expected)
        }
    }

    @Test("ModaEcosystemPromoCard, ModaMoreAppsView, ModaMoreAppsSheet, and ModaSettingsContainer smoke-render in light and dark modes")
    @MainActor
    func ecosystemViewsSmokeRender() throws {
        let suite = "ModaEcosystemDesignTests.store.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let zh = makeDesignLocale(.chinese)
        let en = makeDesignLocale(.english)

        let shotStore = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: nil,
            initialSnapshot: ModaEcosystemSnapshot(
                products: ModaEcosystemCatalog.builtinProducts,
                currentSlug: "modashot",
                installedURLsBySlug: ["modapaste": URL(fileURLWithPath: "/Applications/modaPaste.app")]
            )
        )
        let hubInstalledStore = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: nil,
            initialSnapshot: ModaEcosystemSnapshot(
                products: ModaEcosystemCatalog.builtinProducts,
                currentSlug: "modashot",
                installedURLsBySlug: ["modahub": URL(fileURLWithPath: "/Applications/Moda Hub.app")]
            )
        )
        let hubSelfStore = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modainnovation.modahub",
            remoteCatalog: nil
        )

        let promoNoHub = ModaEcosystemPromoCard(store: shotStore, locale: en, allowsRemoteCatalog: false)
        let promoWithHub = ModaEcosystemPromoCard(store: hubInstalledStore, locale: zh, allowsRemoteCatalog: false)
        let promoHubSelf = ModaEcosystemPromoCard(store: hubSelfStore, locale: en, allowsRemoteCatalog: false)
        #expect(promoNoHub.isVisible)
        #expect(promoWithHub.isVisible)
        #expect(!promoHubSelf.isVisible)

        let bar = ModaEcosystemCatalog.apps.first { $0.slug == "modabar" }!
        #expect(promoNoHub.actionTitle(for: bar) == "Get App")
        #expect(promoWithHub.actionTitle(for: bar) == "在 Hub 安装")
        #expect(promoNoHub.actionTitle(for: ModaEcosystemCatalog.hub) == "Get Moda Hub")

        let moreAppsView = ModaMoreAppsView(store: shotStore, locale: en, autoRefresh: false)
        #expect(moreAppsView.rowActionTitle(for: ModaEcosystemCatalog.hub) == "Get Moda Hub")
        #expect(moreAppsView.rowActionTitle(for: bar) == "Download")
        let moreAppsWithHub = ModaMoreAppsView(store: hubInstalledStore, locale: zh, autoRefresh: false)
        #expect(moreAppsWithHub.rowActionTitle(for: ModaEcosystemCatalog.hub) == "打开")
        #expect(moreAppsWithHub.rowActionTitle(for: bar) == "在 Hub 安装")

        let items = [
            ModaSettingsNavItem(id: "general", title: "General", symbol: "gear", group: .primary),
            ModaSettingsNavItem(id: "updates", title: "Updates", symbol: "arrow.triangle.2.circlepath", group: .system),
        ]

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try smokeRender(promoNoHub, size: CGSize(width: 480, height: 110), appearance: appearance)
            try smokeRender(promoWithHub, size: CGSize(width: 480, height: 110), appearance: appearance)
            try smokeRender(moreAppsView, size: CGSize(width: 520, height: 520), appearance: appearance)
            try smokeRender(ModaMoreAppsSheet(store: shotStore, locale: zh), size: CGSize(width: 540, height: 560), appearance: appearance)
            try smokeRender(
                ModaSettingsContainer(
                    productSuffix: "Shot",
                    items: items,
                    selection: .constant("general"),
                    pageTitle: "General",
                    showsMoreApps: true,
                    locale: en,
                    ecosystemStore: shotStore
                ) {
                    Text("Settings content")
                },
                size: CGSize(width: 760, height: 580),
                appearance: appearance
            )
            try smokeRender(
                ModaSettingsContainer(
                    productSuffix: "Hub",
                    brandPrefix: "Moda ",
                    items: items,
                    selection: .constant("general"),
                    pageTitle: "General",
                    showsMoreApps: true,
                    locale: en,
                    ecosystemStore: hubSelfStore
                ) {
                    Text("Hub content")
                },
                size: CGSize(width: 760, height: 580),
                appearance: appearance
            )
        }

        // Dismissal hides promo card and can be restored
        shotStore.setDismissed(true)
        #expect(!promoNoHub.isVisible)
        try smokeRender(ModaMoreAppsView(store: shotStore, locale: en, autoRefresh: false), size: CGSize(width: 520, height: 540), appearance: .aqua)
        shotStore.setDismissed(false)
        #expect(promoNoHub.isVisible)
    }

    @Test("ModaMoreAppsView and ModaMoreAppsSheet respect allowsRemoteCatalog default false while loading valid cache offline")
    @MainActor
    func moreAppsRespectsAllowsRemoteCatalogAndLoadsCacheOffline() async throws {
        let suite = "ModaEcosystemDesignTests.privacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModaMoreAppsPrivacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheURL = dir.appendingPathComponent("ecosystem-catalog-v1.json")

        let privateKey = Curve25519.Signing.PrivateKey()
        let trustedKeys = ["test-v1": privateKey.publicKey.rawRepresentation]
        let docObject: [String: Any] = [
            "schemaVersion": "1.0",
            "sequence": 1,
            "generatedAt": "2026-12-28T12:00:00Z",
            "products": [[
                "schemaVersion": "1.0",
                "productId": "moda.notes",
                "bundleId": "com.modainnovation.modanotes",
                "displayName": "modaNotes",
                "summary": "Cached notes app",
                "localizedSummaries": ["zh-Hans": "缓存笔记工具"],
                "availability": "available",
                "websiteURL": "https://modainnovation.com/modanotes",
                "releaseChannel": "stable",
            ]],
            "releases": [],
            "entitlements": [],
        ]
        let payload = try JSONSerialization.data(withJSONObject: docObject, options: [.sortedKeys])
        var signedMessage = Data("ModaReleaseProtocol|1.0".utf8)
        signedMessage.append(0)
        signedMessage.append(Data("test-v1".utf8))
        signedMessage.append(0)
        signedMessage.append(payload)
        let signature = try privateKey.signature(for: signedMessage).base64EncodedString()
        let envelope = ModaEcosystemRemoteCatalog.SignedEnvelope(
            schemaVersion: "1.0",
            keyID: "test-v1",
            payload: payload,
            signature: signature
        )
        let envelopeData = try JSONEncoder().encode(envelope)

        let fetchCount = OSAllocatedUnfairLock(initialState: 0)
        let catalog = ModaEcosystemRemoteCatalog(
            trustedKeys: trustedKeys,
            cacheURL: cacheURL,
            cacheTTL: 7 * 24 * 60 * 60,
            fetcher: { _, _, _ in
                fetchCount.withLock { $0 += 1 }
                return envelopeData
            }
        )

        let en = makeDesignLocale(.english)
        let store = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: catalog
        )

        // Default allowsRemoteCatalog is false on all More Apps entry points.
        let defaultView = ModaMoreAppsView(store: store, locale: en)
        let defaultSheet = ModaMoreAppsSheet(store: store, locale: en)
        let items = [ModaSettingsNavItem(id: "general", title: "General", symbol: "gear")]
        let defaultSidebar = ModaSettingsSidebar(
            productSuffix: "Shot",
            items: items,
            selection: .constant("general"),
            locale: en,
            ecosystemStore: store
        )
        let defaultContainer = ModaSettingsContainer(
            productSuffix: "Shot",
            items: items,
            selection: .constant("general"),
            pageTitle: "General",
            locale: en,
            ecosystemStore: store
        ) {
            Text("Content")
        }
        #expect(!defaultView.allowsRemoteCatalog)
        #expect(!defaultSheet.allowsRemoteCatalog)
        #expect(!defaultSidebar.allowsRemoteCatalog)
        #expect(!defaultContainer.allowsRemoteCatalog)

        // A: Mounting ModaMoreAppsView and ModaMoreAppsSheet with empty cache triggers zero fetches.
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: CGSize(width: 540, height: 560)),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        window.contentView = NSHostingView(rootView: defaultView)
        window.displayIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        window.contentView = NSHostingView(rootView: defaultSheet)
        window.displayIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(fetchCount.withLock { $0 } == 0)

        // B: Seed valid 7-day cache on disk, reset fetchCount, and verify offline load merges modaNotes with zero fetches.
        _ = try await catalog.refreshFromNetwork()
        #expect(fetchCount.withLock { $0 } == 1)
        fetchCount.withLock { $0 = 0 }

        let offlineStore = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: catalog
        )
        window.contentView = NSHostingView(
            rootView: ModaMoreAppsView(store: offlineStore, locale: en, allowsRemoteCatalog: false)
        )
        window.displayIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()

        let deadline = Date().addingTimeInterval(2.0)
        while !offlineStore.snapshot.products.contains(where: { $0.slug == "modanotes" }), Date() < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(offlineStore.snapshot.products.contains(where: { $0.slug == "modanotes" }))
        #expect(fetchCount.withLock { $0 } == 0)
    }

    @Test("Same-tab Cmd+1 exits More Moda Apps in the owning ModaSettingsWindow only")
    @MainActor
    func sameTabCommandShortcutExitsMoreApps() throws {
        _ = NSApplication.shared
        let suite = "ModaEcosystemDesignTests.cmd1.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let en = makeDesignLocale(.english)
        let store = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: nil
        )
        let items = [
            ModaSettingsNavItem(id: "general", title: "General", symbol: "gear"),
            ModaSettingsNavItem(id: "updates", title: "Updates", symbol: "arrow.triangle.2.circlepath"),
        ]

        final class ProbeState {
            var selectedTab = "general"
            var selectedIndices: [Int] = []
            var contentVisible = false
            var openMoreAppsAction: (() -> Void)?
        }
        struct ProbeContent: View {
            let state: ProbeState
            @Environment(\.modaOpenMoreApps) private var openMoreApps

            var body: some View {
                Text("Probe")
                    .onAppear {
                        state.contentVisible = true
                        state.openMoreAppsAction = openMoreApps
                    }
                    .onDisappear {
                        state.contentVisible = false
                    }
            }
        }

        let state = ProbeState()
        let window1 = ModaSettingsWindow(
            title: "Settings 1",
            tabCount: 2,
            managesActivationPolicy: false,
            onSelectTabIndex: { index in
                state.selectedIndices.append(index)
                state.selectedTab = items[index].id
            }
        ) {
            ModaSettingsContainer(
                productSuffix: "Shot",
                items: items,
                selection: Binding(
                    get: { state.selectedTab },
                    set: { state.selectedTab = $0 }
                ),
                pageTitle: "General",
                showsMoreApps: true,
                allowsRemoteCatalog: false,
                locale: en,
                ecosystemStore: store
            ) {
                ProbeContent(state: state)
            }
        }
        let window2 = ModaSettingsWindow(
            title: "Settings 2",
            tabCount: 2,
            managesActivationPolicy: false,
            onSelectTabIndex: { _ in }
        ) {
            Text("Other window")
        }
        defer {
            window1.orderOut(nil)
            window2.orderOut(nil)
        }

        window1.setFrameOrigin(CGPoint(x: -4000, y: -4000))
        window2.setFrameOrigin(CGPoint(x: -4000, y: -4000))
        window1.orderBack(nil)
        window1.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        #expect(state.contentVisible)
        let openMoreApps = try #require(state.openMoreAppsAction)

        // Enter More Moda Apps from tab 0 ("general")
        openMoreApps()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        #expect(!state.contentVisible)

        let cmd1 = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window1.windowNumber,
            context: nil,
            characters: "1",
            charactersIgnoringModifiers: "1",
            isARepeat: false,
            keyCode: 18
        ))

        // Pressing Cmd+1 targeting already-selected tab 0 exits More Moda Apps.
        #expect(window1.performKeyEquivalent(with: cmd1))
        #expect(state.selectedIndices == [0])
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        #expect(state.contentVisible)

        // Re-enter More Moda Apps in window1; Cmd+1 on unrelated window2 must NOT exit window1.
        openMoreApps()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        #expect(!state.contentVisible)

        let cmd1Window2 = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window2.windowNumber,
            context: nil,
            characters: "1",
            charactersIgnoringModifiers: "1",
            isARepeat: false,
            keyCode: 18
        ))
        #expect(window2.performKeyEquivalent(with: cmd1Window2))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        #expect(!state.contentVisible)
    }
}
