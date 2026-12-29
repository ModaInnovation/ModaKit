import AppKit
import Foundation
import ModaAppCore
import SwiftUI
import Testing
@testable import ModaUpdate

@MainActor
private func smokeRenderUpdate<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name) throws {
    _ = NSApplication.shared
    let host = NSHostingView(
        rootView: view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
    )
    host.appearance = NSAppearance(named: appearance)
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
}

@Suite("ModaUpdateEcosystem", .serialized)
struct ModaUpdateEcosystemTests {
    @Test("ModaUpdateView toggles ecosystem promo cleanly and suppresses when Hub bundle ID is active")
    @MainActor
    func updateViewEcosystemPromoBehavior() throws {
        let suite = "ModaUpdateEcosystemTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let center = UpdateCenter(bundle: .main, defaults: defaults)
        let appStore = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modashot.capture",
            remoteCatalog: nil
        )
        let hubStore = ModaEcosystemStore(
            defaults: defaults,
            bundleID: "com.modainnovation.modahub",
            remoteCatalog: nil
        )

        let promoEnabled = ModaUpdateView(
            productSuffix: "Shot",
            center: center,
            autoStart: false,
            showsEcosystemPromo: true,
            ecosystemStore: appStore
        )
        let promoDisabled = ModaUpdateView(
            productSuffix: "Shot",
            center: center,
            autoStart: false,
            showsEcosystemPromo: false,
            ecosystemStore: appStore
        )
        let promoHubSuppressed = ModaUpdateView(
            productSuffix: "Hub",
            brandPrefix: "Moda ",
            center: center,
            autoStart: false,
            showsEcosystemPromo: true,
            ecosystemStore: hubStore
        )

        #expect(promoEnabled.shouldShowEcosystemPromo)
        #expect(!promoDisabled.shouldShowEcosystemPromo)
        #expect(!promoHubSuppressed.shouldShowEcosystemPromo)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try smokeRenderUpdate(promoEnabled, size: CGSize(width: 520, height: 520), appearance: appearance)
            try smokeRenderUpdate(promoDisabled, size: CGSize(width: 520, height: 400), appearance: appearance)
            try smokeRenderUpdate(promoHubSuppressed, size: CGSize(width: 520, height: 400), appearance: appearance)
        }
    }
}
