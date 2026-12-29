import AppKit
import Foundation
import ModaAppCore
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
}
