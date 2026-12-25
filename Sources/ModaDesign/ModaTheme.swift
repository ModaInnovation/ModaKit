import AppKit
import CoreText
import SwiftUI
import os

private final class ModaDesignBundleToken {}

public enum ModaTypography {
    public static let pageTitle = Font.system(size: 20, weight: .semibold)
    public static let sectionTitle = Font.system(size: 13, weight: .semibold)
    public static let rowTitle = Font.system(size: 13.5, weight: .medium)
    public static let body = Font.system(size: 13, weight: .regular)
    public static let caption = Font.system(size: 12, weight: .regular)
    public static let mono = Font.system(size: 12, weight: .regular, design: .monospaced)
}

public enum ModaRadius {
    public static let control: CGFloat = 7
    public static let row: CGFloat = 8
    public static let card: CGFloat = 10
    public static let panel: CGFloat = 14
    public static let sheet: CGFloat = 14
}

public enum ModaSpacing {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 6
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 22
}

public enum ModaMotion {
    public static let snappy = Animation.snappy
    public static let quick = Animation.easeOut(duration: 0.15)
    public static let hover = Animation.easeOut(duration: 0.12)

    public static func animation(_ animation: Animation = quick, reducedMotion: Bool) -> Animation? {
        reducedMotion ? nil : animation
    }

    public static func transition(_ transition: AnyTransition = .opacity, reducedMotion: Bool) -> AnyTransition {
        reducedMotion ? .identity : transition
    }
}

public enum ModaTheme {
    private static let highContrastAppearances: [NSAppearance.Name] = [
        .accessibilityHighContrastDarkAqua,
        .accessibilityHighContrastVibrantDark,
        .accessibilityHighContrastAqua,
        .accessibilityHighContrastVibrantLight,
    ]

    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    internal static let highContrastOverride = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    internal static func appearanceTraits(
        _ appearance: NSAppearance,
        systemIncreaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> (isDark: Bool, isHighContrast: Bool) {
        appearanceTraits(
            name: appearance.name,
            bestDarkMatch: appearance.bestMatch(from: [.darkAqua, .aqua]),
            systemIncreaseContrast: systemIncreaseContrast
        )
    }

    internal static func appearanceTraits(
        name: NSAppearance.Name,
        bestDarkMatch: NSAppearance.Name?,
        systemIncreaseContrast: Bool
    ) -> (isDark: Bool, isHighContrast: Bool) {
        let isDark = bestDarkMatch == .darkAqua
            || name.rawValue.localizedCaseInsensitiveContains("Dark")
        let override = highContrastOverride.withLock { $0 }
        let isHighContrast = override
            ?? (highContrastAppearances.contains(name)
                || name.rawValue.localizedCaseInsensitiveContains("Accessibility")
                || name.rawValue.localizedCaseInsensitiveContains("HighContrast")
                || systemIncreaseContrast)
        return (isDark, isHighContrast)
    }

    public static func dynamicNSColor(
        name: String? = nil,
        light: NSColor,
        dark: NSColor,
        lightHighContrast: NSColor? = nil,
        darkHighContrast: NSColor? = nil
    ) -> NSColor {
        NSColor(name: name) { appearance in
            let traits = appearanceTraits(appearance)
            switch (traits.isDark, traits.isHighContrast) {
            case (false, false): return light
            case (true, false): return dark
            case (false, true): return lightHighContrast ?? light
            case (true, true): return darkHighContrast ?? dark
            }
        }
    }

    public static func dynamicColor(
        name: String? = nil,
        light: NSColor,
        dark: NSColor,
        lightHighContrast: NSColor? = nil,
        darkHighContrast: NSColor? = nil
    ) -> Color {
        Color(
            nsColor: dynamicNSColor(
                name: name,
                light: light,
                dark: dark,
                lightHighContrast: lightHighContrast,
                darkHighContrast: darkHighContrast
            )
        )
    }

    // MARK: - Dynamic NSColor Tokens

    public static let nsAccent = dynamicNSColor(
        name: "ModaTheme.accent",
        light: srgb(0x515ADD),
        dark: srgb(0x949EFF),
        lightHighContrast: srgb(0x3B44C9),
        darkHighContrast: srgb(0xB8C0FF)
    )

    public static let nsAccentFill = dynamicNSColor(
        name: "ModaTheme.accentFill",
        light: srgb(0x515ADD),
        dark: srgb(0x5B65EC),
        lightHighContrast: srgb(0x3B44C9),
        darkHighContrast: srgb(0x4E58E2)
    )

    public static let nsAccentText = dynamicNSColor(
        name: "ModaTheme.accentText",
        light: srgb(0x434CD1),
        dark: srgb(0xB6BDFF),
        lightHighContrast: srgb(0x3038B5),
        darkHighContrast: srgb(0xD8DCFF)
    )

    public static let nsCanvas = dynamicNSColor(
        name: "ModaTheme.canvas",
        light: srgb(0xF6F7FA),
        dark: srgb(0x1C1D22),
        lightHighContrast: srgb(0xF0F2F7),
        darkHighContrast: srgb(0x14151A)
    )

    public static let nsCard = dynamicNSColor(
        name: "ModaTheme.card",
        light: srgb(0xFFFFFF),
        dark: srgb(0x25272E),
        lightHighContrast: srgb(0xFFFFFF),
        darkHighContrast: srgb(0x1E2027)
    )

    public static let nsInk = dynamicNSColor(
        name: "ModaTheme.ink",
        light: srgb(0x252939),
        dark: srgb(0xF2F4F8),
        lightHighContrast: srgb(0x10131C),
        darkHighContrast: srgb(0xFFFFFF)
    )

    public static let nsQuiet = dynamicNSColor(
        name: "ModaTheme.quiet",
        light: srgb(0x5C616E),
        dark: srgb(0x9BA1AE),
        lightHighContrast: srgb(0x373C47),
        darkHighContrast: srgb(0xC6CCD8)
    )

    public static let nsTextTertiary = dynamicNSColor(
        name: "ModaTheme.textTertiary",
        light: srgb(0x6B7180),
        dark: srgb(0x8B91A0),
        lightHighContrast: srgb(0x505666),
        darkHighContrast: srgb(0xB2B8C6)
    )

    public static let nsLine = dynamicNSColor(
        name: "ModaTheme.line",
        light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.08),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.11),
        lightHighContrast: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24),
        darkHighContrast: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24)
    )

    public static let nsWell = dynamicNSColor(
        name: "ModaTheme.well",
        light: srgb(0x2B3470, alpha: 0.06),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.06),
        lightHighContrast: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.09),
        darkHighContrast: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)
    )

    public static let nsSidebar = dynamicNSColor(
        name: "ModaTheme.sidebar",
        light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.03),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.035),
        lightHighContrast: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.06),
        darkHighContrast: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.07)
    )

    /// 叠在系统侧栏材质上的冷调底色，保留少量通透感。
    public static let nsSidebarTint = dynamicNSColor(
        name: "ModaTheme.sidebarTint",
        light: srgb(0xECEEF6, alpha: 0.82),
        dark: srgb(0x202129, alpha: 0.72),
        lightHighContrast: srgb(0xE4E7F1),
        darkHighContrast: srgb(0x17181D)
    )

    public static let nsSwitchOff = dynamicNSColor(
        name: "ModaTheme.switchOff",
        light: srgb(0xC5C9D6),
        dark: srgb(0x4B4F5C),
        lightHighContrast: srgb(0x7F8597),
        darkHighContrast: srgb(0x7D8395)
    )

    public static let nsSelectedFill = dynamicNSColor(
        name: "ModaTheme.selectedFill",
        light: srgb(0x515ADD, alpha: 0.12),
        dark: srgb(0x6E78FF, alpha: 0.28),
        lightHighContrast: srgb(0x3B44C9, alpha: 0.20),
        darkHighContrast: srgb(0x8E97FF, alpha: 0.34)
    )

    public static let nsSelectedText = dynamicNSColor(
        name: "ModaTheme.selectedText",
        light: srgb(0x434CD1),
        dark: srgb(0xE8EBFF),
        lightHighContrast: srgb(0x2B33A8),
        darkHighContrast: srgb(0xFFFFFF)
    )

    public static let nsSelectedBorder = dynamicNSColor(
        name: "ModaTheme.selectedBorder",
        light: srgb(0x515ADD, alpha: 0.32),
        dark: srgb(0x949EFF, alpha: 0.50),
        lightHighContrast: srgb(0x3B44C9, alpha: 0.58),
        darkHighContrast: srgb(0xB8C0FF, alpha: 0.72)
    )

    public static let nsWarning = dynamicNSColor(
        name: "ModaTheme.warning",
        light: srgb(0xB25C0A),
        dark: srgb(0xF5A623),
        lightHighContrast: srgb(0x8A4300),
        darkHighContrast: srgb(0xFFC14D)
    )

    public static let nsDanger = dynamicNSColor(
        name: "ModaTheme.danger",
        light: srgb(0xC73333),
        dark: srgb(0xFF6B6B),
        lightHighContrast: srgb(0xA11A1A),
        darkHighContrast: srgb(0xFF8C8C)
    )

    public static let nsDangerFill = dynamicNSColor(
        name: "ModaTheme.dangerFill",
        light: srgb(0xC73333),
        dark: srgb(0xD93838),
        lightHighContrast: srgb(0xA11A1A),
        darkHighContrast: srgb(0xC73333)
    )

    public static let nsSuccess = dynamicNSColor(
        name: "ModaTheme.success",
        light: srgb(0x0D7A54),
        dark: srgb(0x3CD08F),
        lightHighContrast: srgb(0x075C3E),
        darkHighContrast: srgb(0x66E6AE)
    )

    // MARK: - SwiftUI Color Tokens (Legacy-Compatible)

    public static let accent = Color(nsColor: nsAccent)
    public static let tint = accent
    public static let ink = Color(nsColor: nsInk)
    public static let quiet = Color(nsColor: nsQuiet)
    public static let canvas = Color(nsColor: nsCanvas)
    public static let sidebar = Color(nsColor: nsSidebar)
    public static let card = Color(nsColor: nsCard)
    public static let well = Color(nsColor: nsWell)
    public static let line = Color(nsColor: nsLine)
    public static let selectedFill = Color(nsColor: nsSelectedFill)
    public static let selectedBorder = Color(nsColor: nsSelectedBorder)
    public static let warning = Color(nsColor: nsWarning)
    public static let danger = Color(nsColor: nsDanger)
    public static let success = Color(nsColor: nsSuccess)

    // MARK: - Semantic Color Aliases

    public static let surfaceWindow = canvas
    public static let surfaceElevated = card
    public static let surfaceWell = well
    public static let separator = line
    public static let textPrimary = ink
    public static let textSecondary = quiet
    public static let textTertiary = Color(nsColor: nsTextTertiary)
    public static let accentFill = Color(nsColor: nsAccentFill)
    public static let dangerFill = Color(nsColor: nsDangerFill)
    public static let accentText = Color(nsColor: nsAccentText)
    public static let selectedText = Color(nsColor: nsSelectedText)
    public static let accentSubtle = selectedFill
    public static let sidebarTint = Color(nsColor: nsSidebarTint)
    public static let switchOff = Color(nsColor: nsSwitchOff)

    // MARK: - Brand Font & Resources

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

    private static let processBrandFontRegistration: Bool = {
        guard let url = brandFontURL else { return false }
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            return true
        }
        if let cfError = error?.takeRetainedValue(),
           CFErrorGetDomain(cfError) == kCTFontManagerErrorDomain,
           CFErrorGetCode(cfError) == CTFontManagerError.alreadyRegistered.rawValue {
            return true
        }
        return false
    }()

    @discardableResult
    public static func registerBrandFont() -> Bool {
        processBrandFontRegistration
    }

    private static let brandFontLoaded: Bool = {
        guard registerBrandFont() else { return false }
        return NSFont(name: brandFontName, size: 14) != nil
    }()

    public static var isBrandFontAvailable: Bool {
        brandFontLoaded
    }

    public static func brandFont(size: CGFloat) -> Font {
        brandFont(size: size, isCustomAvailable: isBrandFontAvailable)
    }

    internal static func brandFont(size: CGFloat, isCustomAvailable: Bool) -> Font {
        if isCustomAvailable {
            return .custom(brandFontName, size: size)
        }
        return .system(size: size, weight: .semibold, design: .rounded)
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
    }

    public var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: prefix).foregroundStyle(ModaTheme.textPrimary)
            Text(verbatim: suffix).foregroundStyle(ModaTheme.accentText)
        }
        .font(ModaTheme.brandFont(size: size))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(prefix)\(suffix)")
    }
}
