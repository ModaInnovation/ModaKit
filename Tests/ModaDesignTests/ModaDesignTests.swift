import Foundation
import Testing
@testable import ModaDesign

@Suite("ModaDesign")
struct ModaDesignTests {
    @Test("Bundles Outfit font and license resources")
    func bundlesBrandFontResources() {
        #expect(ModaTheme.brandFontURL != nil)
        #expect(ModaTheme.brandLicenseURL != nil)
        if let fontURL = ModaTheme.brandFontURL {
            #expect(FileManager.default.fileExists(atPath: fontURL.path))
        }
        if let licenseURL = ModaTheme.brandLicenseURL {
            #expect(FileManager.default.fileExists(atPath: licenseURL.path))
        }
    }

    @Test("registerBrandFont succeeds idempotently")
    func registersBrandFontIdempotently() {
        #expect(ModaTheme.registerBrandFont())
        #expect(ModaTheme.registerBrandFont())
    }

    @Test("Settings layout constants meet product guidelines")
    func settingsLayoutConstants() {
        #expect(ModaSettingsLayout.defaultSize.width >= 680)
        #expect(ModaSettingsLayout.defaultSize.width <= 860)
        #expect(ModaSettingsLayout.sidebarWidth >= 136)
        #expect(ModaSettingsLayout.sidebarWidth <= 150)
        #expect(ModaSettingsLayout.rowMinHeight >= 50)
    }
}
