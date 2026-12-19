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

    @Test("Resolves ModaKit_ModaDesign.bundle inside .app/Contents/Resources without invoking Bundle.module")
    func resolvesResourceBundleInAppContentsResources() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ModaDesignBundleTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let appURL = root.appendingPathComponent("Sample.app", isDirectory: true)
        let appContents = appURL.appendingPathComponent("Contents", isDirectory: true)
        let bundleResources = appContents
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("ModaKit_ModaDesign.bundle", isDirectory: true)
            .appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: bundleResources, withIntermediateDirectories: true)

        let appPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.modainnovation.sample</string>
            <key>CFBundleName</key><string>Sample</string>
            <key>CFBundlePackageType</key><string>APPL</string>
        </dict></plist>
        """
        try Data(appPlist.utf8).write(to: appContents.appendingPathComponent("Info.plist"))

        let bundlePlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.modainnovation.modakit.modadesign</string>
            <key>CFBundlePackageType</key><string>BNDL</string>
        </dict></plist>
        """
        let bundleContents = bundleResources.deletingLastPathComponent()
        try Data(bundlePlist.utf8).write(to: bundleContents.appendingPathComponent("Info.plist"))
        try Data("font".utf8).write(to: bundleResources.appendingPathComponent("Outfit.ttf"))
        try Data("license".utf8).write(to: bundleResources.appendingPathComponent("Outfit-OFL.txt"))

        let appBundle = try #require(Bundle(url: appURL))
        let resolved = try #require(ModaTheme.resolveResourceBundle(mainBundle: appBundle, tokenBundle: appBundle))
        #expect(resolved.url(forResource: "Outfit", withExtension: "ttf")?.standardizedFileURL
                == bundleResources.appendingPathComponent("Outfit.ttf").standardizedFileURL)
        #expect(resolved.url(forResource: "Outfit-OFL", withExtension: "txt")?.standardizedFileURL
                == bundleResources.appendingPathComponent("Outfit-OFL.txt").standardizedFileURL)

        // Missing bundle inside an .app must safely return nil instead of trapping in Bundle.module.
        let emptyAppURL = root.appendingPathComponent("Empty.app", isDirectory: true)
        let emptyContents = emptyAppURL.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: emptyContents, withIntermediateDirectories: true)
        try Data(appPlist.utf8).write(to: emptyContents.appendingPathComponent("Info.plist"))
        let emptyAppBundle = try #require(Bundle(url: emptyAppURL))
        #expect(ModaTheme.resolveResourceBundle(mainBundle: emptyAppBundle, tokenBundle: emptyAppBundle) == nil)
    }
}
