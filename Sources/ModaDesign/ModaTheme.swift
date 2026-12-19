import AppKit
import CoreText
import SwiftUI
import os

private final class ModaDesignBundleToken {}

public enum ModaTheme {
    public static let accent = Color(red: 0x51 / 255, green: 0x5A / 255, blue: 0xDD / 255)
    public static let tint = accent
    public static let ink = Color(red: 0x25 / 255, green: 0x29 / 255, blue: 0x39 / 255)
    public static let quiet = Color(red: 0.36, green: 0.38, blue: 0.43)
    public static let canvas = Color(red: 0.977, green: 0.979, blue: 0.985)
    public static let sidebar = Color.black.opacity(0.03)
    public static let card = Color.white
    public static let well = Color.black.opacity(0.045)
    public static let line = Color.black.opacity(0.09)
    public static let selectedFill = accent.opacity(0.10)
    public static let selectedBorder = accent.opacity(0.32)
    public static let warning = Color(red: 0.70, green: 0.36, blue: 0.04)
    public static let danger = Color(red: 0.78, green: 0.20, blue: 0.20)
    public static let success = Color(red: 0.05, green: 0.48, blue: 0.33)

    public static let brandFontName = "Outfit-Thin_SemiBold"

    private static let resourceBundleName = "ModaKit_ModaDesign.bundle"

    internal static func resolveResourceBundle(
        mainBundle: Bundle = .main,
        tokenBundle: Bundle = Bundle(for: ModaDesignBundleToken.self)
    ) -> Bundle? {
        let candidates: [URL?] = [
            mainBundle.resourceURL,
            tokenBundle.resourceURL,
            mainBundle.bundleURL,
            tokenBundle.bundleURL.deletingLastPathComponent(),
        ]
        for candidate in candidates {
            if let url = candidate?.appendingPathComponent(resourceBundleName),
               let bundle = Bundle(url: url) {
                return bundle
            }
        }
        if mainBundle.bundleURL.pathExtension == "app" {
            return nil
        }
        return Bundle.module
    }

    public static var brandFontURL: URL? {
        resolveResourceBundle()?.url(forResource: "Outfit", withExtension: "ttf")
            ?? Bundle.main.url(forResource: "Outfit", withExtension: "ttf")
    }

    public static var brandLicenseURL: URL? {
        resolveResourceBundle()?.url(forResource: "Outfit-OFL", withExtension: "txt")
            ?? Bundle.main.url(forResource: "Outfit-OFL", withExtension: "txt")
    }

    private static let fontRegistration = OSAllocatedUnfairLock(initialState: false)

    @discardableResult
    public static func registerBrandFont() -> Bool {
        fontRegistration.withLock { registered in
            if registered { return true }
            guard let url = brandFontURL else { return false }
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                registered = true
                return true
            }
            if let cfError = error?.takeRetainedValue(),
               CFErrorGetDomain(cfError) == kCTFontManagerErrorDomain,
               CFErrorGetCode(cfError) == CTFontManagerError.alreadyRegistered.rawValue {
                registered = true
                return true
            }
            return false
        }
    }
}

public struct BrandName: View {
    public let prefix: String
    public let suffix: String
    public let size: CGFloat

    public init(_ suffix: String, prefix: String = "moda", size: CGFloat) {
        self.prefix = prefix
        self.suffix = suffix
        self.size = size
        ModaTheme.registerBrandFont()
    }

    public var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: prefix).foregroundStyle(ModaTheme.ink)
            Text(verbatim: suffix).foregroundStyle(ModaTheme.accent)
        }
        .font(.custom(ModaTheme.brandFontName, size: size))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(prefix)\(suffix)")
    }
}
