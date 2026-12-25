import AppKit
import CoreGraphics
import SwiftUI
import Testing
@testable import ModaAppCore
@testable import ModaDesign

@Suite("ModaIconAndControls", .serialized)
struct ModaIconAndControlsTests {
    private func resolvedSRGB(
        _ color: NSColor,
        in appearanceName: NSAppearance.Name
    ) throws -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let appearance = try #require(NSAppearance(named: appearanceName))
        ModaTheme.highContrastOverride.withLock { $0 = false }
        defer { ModaTheme.highContrastOverride.withLock { $0 = nil } }
        var result = color
        appearance.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB) ?? color
        }
        return (result.redComponent, result.greenComponent, result.blueComponent, result.alphaComponent)
    }

    private func srgbToLinear(_ c: CGFloat) -> CGFloat {
        c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private func contrastRatio(
        _ fg: (r: CGFloat, g: CGFloat, b: CGFloat),
        _ bg: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> CGFloat {
        let l1 = 0.2126 * srgbToLinear(fg.r) + 0.7152 * srgbToLinear(fg.g) + 0.0722 * srgbToLinear(fg.b)
        let l2 = 0.2126 * srgbToLinear(bg.r) + 0.7152 * srgbToLinear(bg.g) + 0.0722 * srgbToLinear(bg.b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func composite(
        _ fg: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat),
        over bg: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        (fg.r * fg.a + bg.r * (1 - fg.a), fg.g * fg.a + bg.g * (1 - fg.a), fg.b * fg.a + bg.b * (1 - fg.a))
    }

    private func hasVisiblePixels(_ image: NSImage, size: Int = 32) -> Bool {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return false }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        for y in 0..<size {
            for x in 0..<size {
                if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 { return true }
            }
        }
        return false
    }

    @Test("Every ModaIconName has non-empty 24x24 Lucide path and renders template and tinted NSImages")
    @MainActor
    func allIconsValidAndRender() {
        #expect((35...45).contains(ModaIconName.allCases.count))
        for name in ModaIconName.allCases {
            let path = name.cgPath
            #expect(!path.isEmpty, "Icon \(name.rawValue) path should not be empty")
            let box = path.boundingBoxOfPath
            #expect(box.minX >= 0.5 && box.minY >= 0.5, "Icon \(name.rawValue) min out of bounds: \(box)")
            #expect(box.maxX <= 23.5 && box.maxY <= 23.5, "Icon \(name.rawValue) max out of bounds: \(box)")

            let templateImg = ModaIconRenderer.nsImage(for: name, size: 20, strokeWidth: 2)
            #expect(templateImg.isTemplate)
            #expect(templateImg.size == NSSize(width: 20, height: 20))
            #expect(hasVisiblePixels(templateImg), "Template icon \(name.rawValue) rendered blank")

            let tintedImg = ModaIconRenderer.nsImage(for: name, size: 20, strokeWidth: 2, color: ModaTheme.nsAccent)
            #expect(!tintedImg.isTemplate)
            #expect(hasVisiblePixels(tintedImg), "Tinted icon \(name.rawValue) rendered blank")

            _ = ModaIcon(name, size: 16, strokeWidth: 2).body
            _ = ModaIcon(name, size: 14, strokeWidth: 1.75, color: ModaTheme.accent).body
        }
    }

    @Test("ModaSearchField supports localized placeholders, Esc-to-clear, and compact height")
    @MainActor
    func searchFieldBehaviorAndLayout() {
        let suite = "ModaSearchFieldTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let en = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
        let zh = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] })
        #expect(ModaSearchField(text: .constant(""), locale: en).placeholder == "Search...")
        #expect(ModaSearchField(text: .constant(""), locale: zh).placeholder == "搜索…")
        #expect(ModaSearchField(text: .constant(""), placeholder: "Filter apps", locale: en).placeholder == "Filter apps")

        var query = "modakit"
        var clearCount = 0
        #expect(ModaSearchField.handleEscape(text: &query, isFocused: false, onClear: { clearCount += 1 }) == .ignored)
        #expect(query == "modakit" && clearCount == 0)

        #expect(ModaSearchField.handleEscape(text: &query, isFocused: true, onClear: { clearCount += 1 }) == .handled)
        #expect(query.isEmpty && clearCount == 1)

        #expect(ModaSearchField.handleEscape(text: &query, isFocused: true, onClear: { clearCount += 1 }) == .ignored)
        #expect(clearCount == 1)

        let host = NSHostingView(rootView: ModaSearchField(text: .constant("hello"), locale: en).frame(width: 220))
        #expect(host.fittingSize.height <= 32)
    }

    @Test("ModaCheckbox exposes off, on, and indeterminate states and icons")
    @MainActor
    func checkboxStates() {
        let off = ModaCheckbox("Option", isOn: .constant(false))
        #expect(off.visualState == .off && off.iconName == nil)

        let on = ModaCheckbox("Option", isOn: .constant(true))
        #expect(on.visualState == .on && on.iconName == .check)

        let mixed = ModaCheckbox("Option", isOn: .constant(false), isIndeterminate: true)
        #expect(mixed.visualState == .indeterminate && mixed.iconName == .minus)

        let mixedOn = ModaCheckbox(isOn: .constant(true), isIndeterminate: true, accessibilityLabel: "Select all")
        #expect(mixedOn.visualState == .indeterminate && mixedOn.iconName == .minus)

        let host = NSHostingView(rootView: ModaCheckbox(isOn: .constant(true)) { Text("Custom") }.disabled(true))
        #expect(host.fittingSize.height > 0)
        _ = off.body
        _ = on.body
        _ = mixed.body
    }

    @Test("ModaSlider clamps, snaps to steps, and handles edge bounds safely")
    @MainActor
    func sliderMathAndRendering() {
        #expect(ModaSlider.clampedValue(0.5, in: 0...1, step: nil) == 0.5)
        #expect(ModaSlider.clampedValue(-5, in: 0...10, step: nil) == 0)
        #expect(ModaSlider.clampedValue(15, in: 0...10, step: nil) == 10)
        #expect(ModaSlider.clampedValue(.nan, in: 2...8, step: nil) == 2)
        #expect(ModaSlider.clampedValue(.infinity, in: 2...8, step: nil) == 2)
        #expect(ModaSlider.clampedValue(3.4, in: 0...10, step: 2.5) == 2.5)
        #expect(ModaSlider.clampedValue(4.2, in: 0...10, step: 2.5) == 5.0)
        #expect(ModaSlider.clampedValue(-3.2, in: -10...10, step: 5) == -5)

        #expect(ModaSlider.fraction(for: 5, in: 0...10) == 0.5)
        #expect(ModaSlider.fraction(for: 5, in: 5...5) == 0)
        #expect(ModaSlider.fraction(for: .nan, in: 0...10) == 0)
        #expect(ModaSlider.value(forFraction: 0.75, in: 0...10, step: 2.5) == 7.5)
        #expect(ModaSlider.value(forFraction: 2.0, in: 0...10, step: nil) == 10)
        #expect(ModaSlider.value(forFraction: -1.0, in: 0...10, step: nil) == 0)

        let host = NSHostingView(rootView: ModaSlider(value: .constant(50), in: 0...100, step: 10, accessibilityLabel: "Volume").frame(width: 180))
        #expect(host.fittingSize.height <= 24)
        let disabledHost = NSHostingView(rootView: ModaSlider(value: .constant(0.3)).disabled(true).frame(width: 180))
        #expect(disabledHost.fittingSize.height <= 24)
    }

    @Test("ModaBadge tones meet WCAG AA contrast over card surface in Light and Dark modes")
    @MainActor
    func badgeContrastAndLayout() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let card = try resolvedSRGB(ModaTheme.nsCard, in: appearance)
            let cardRGB = (card.r, card.g, card.b)
            for tone in ModaBadgeTone.allCases {
                let fg = try resolvedSRGB(tone.nsForeground, in: appearance)
                let bg = try resolvedSRGB(tone.nsBackground, in: appearance)
                let compositedBG = composite(bg, over: cardRGB)
                let ratio = contrastRatio((fg.r, fg.g, fg.b), compositedBG)
                #expect(ratio >= 4.5, "\(tone.rawValue) in \(appearance.rawValue) contrast \(ratio) < 4.5")
            }
        }
        let host = NSHostingView(rootView: ModaBadge("Ready", tone: .success, icon: .checkCircle))
        #expect(host.fittingSize.height <= 24)
        for tone in ModaBadgeTone.allCases { _ = ModaBadge(tone.rawValue, tone: tone).body }
    }

    @Test("ModaOnboardingWindow and controller support Lucide steps, clamping, and activation policy")
    @MainActor
    func onboardingWindowAndController() {
        let suite = "ModaOnboardingWindowTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let en = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })

        let iconStep = ModaOnboardingStep(id: "perm", title: "Permissions", subtitle: "Grant access", icon: .shield)
        let legacyStep = ModaOnboardingStep(id: "legacy", title: "Legacy", symbol: "gear")
        #expect(iconStep.icon == .shield && iconStep.symbol == nil)
        #expect(legacyStep.icon == nil && legacyStep.symbol == "gear")

        #expect(ModaOnboardingWindow<Text>.clampedStepIndex(-3, count: 3) == 0)
        #expect(ModaOnboardingWindow<Text>.clampedStepIndex(9, count: 3) == 2)
        #expect(ModaOnboardingWindow<Text>.clampedStepIndex(1, count: 0) == 0)

        let first = ModaOnboardingWindow(
            productSuffix: "Shot",
            steps: [iconStep, ModaOnboardingStep(id: "done", title: "Ready", icon: .checkCircle)],
            currentStep: .constant(0),
            locale: en,
            onSkip: {},
            onComplete: {}
        ) { _ in Text("Step content") }
        #expect(first.clampedIndex == 0 && !first.canGoBack && !first.isLastStep)

        let last = ModaOnboardingWindow(
            productSuffix: "Shot",
            steps: [iconStep, ModaOnboardingStep(id: "done", title: "Ready", icon: .checkCircle)],
            currentStep: .constant(5),
            locale: en,
            onComplete: {}
        ) { _ in Text("Done") }
        #expect(last.clampedIndex == 1 && last.canGoBack && last.isLastStep)

        var policies: [NSApplication.ActivationPolicy] = []
        let coordinator = WindowActivationCoordinator(
            setActivationPolicy: { policies.append($0) },
            activateApplication: {}
        )
        var didClose = false
        let controller = ModaOnboardingWindowController(
            title: "Welcome",
            activationCoordinator: coordinator,
            onWillClose: { didClose = true }
        ) {
            first
        }
        let window = controller.window!
        #expect(window.titlebarAppearsTransparent)
        #expect(!window.isOpaque)
        #expect(window.minSize.width == ModaOnboardingLayout.minSize.width)
        #expect(window.minSize.height == ModaOnboardingLayout.minSize.height)

        controller.present()
        #expect(coordinator.currentPolicy == .regular)
        controller.dismiss()
        #expect(coordinator.currentPolicy == .accessory)
        #expect(didClose)
    }
}
