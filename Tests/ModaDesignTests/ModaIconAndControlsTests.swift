import AppKit
import CoreGraphics
import SwiftUI
import Testing
@testable import ModaAppCore
@testable import ModaDesign

@Suite("ModaIconAndControls", .serialized)
struct ModaIconAndControlsTests {
    @MainActor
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

    private func renderBitmap(_ image: NSImage, size: Int = 32) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        return rep
    }

    private func hasVisiblePixels(_ image: NSImage, size: Int = 32) -> Bool {
        guard let rep = renderBitmap(image, size: size) else { return false }
        for y in 0..<size {
            for x in 0..<size {
                if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 { return true }
            }
        }
        return false
    }

    private func rowXSpan(_ rep: NSBitmapImageRep, y: Int) -> Int {
        let xs = (0..<rep.pixelsWide).filter { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.2 }
        guard let lo = xs.first, let hi = xs.last else { return 0 }
        return hi - lo
    }

    @Test("Icon orientation, bell interior clarity, and settings gear symmetry")
    @MainActor
    func iconGeometryRegressions() throws {
        // NSBitmapImageRep row 0 is the top edge: chevronDown is wide at y=9 (row 36) and narrow apex at y=15 (row 60).
        let downRep = try #require(renderBitmap(ModaIconRenderer.nsImage(for: .chevronDown, size: 96, strokeWidth: 2), size: 96))
        let upRep = try #require(renderBitmap(ModaIconRenderer.nsImage(for: .chevronUp, size: 96, strokeWidth: 2), size: 96))
        #expect(rowXSpan(downRep, y: 36) > rowXSpan(downRep, y: 60) * 2)
        #expect(rowXSpan(upRep, y: 60) > rowXSpan(upRep, y: 36) * 2)

        // Bell interior at (12, 10) must be clear (no horizontal crossbar), apex (12, 4) and rim (12, 17) opaque.
        let bellRep = try #require(renderBitmap(ModaIconRenderer.nsImage(for: .bell, size: 96, strokeWidth: 2), size: 96))
        #expect((bellRep.colorAt(x: 48, y: 40)?.alphaComponent ?? 1) < 0.05)
        #expect((bellRep.colorAt(x: 48, y: 16)?.alphaComponent ?? 0) > 0.5)
        #expect((bellRep.colorAt(x: 48, y: 68)?.alphaComponent ?? 0) > 0.5)

        // Settings gear bounding box is centered at (12, 12) and rendered pixels are balanced left/right & top/bottom.
        let gearBox = ModaIconName.settings.cgPath.boundingBoxOfPath
        #expect(abs(gearBox.midX - 12) < 0.05 && abs(gearBox.midY - 12) < 0.05)
        #expect(abs(gearBox.width - gearBox.height) < 0.05)
        let gearRep = try #require(renderBitmap(ModaIconRenderer.nsImage(for: .settings, size: 96, strokeWidth: 2), size: 96))
        var left = 0, right = 0, top = 0, bottom = 0
        for y in 0..<96 {
            for x in 0..<96 {
                guard (gearRep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 else { continue }
                if x < 48 { left += 1 } else { right += 1 }
                if y < 48 { top += 1 } else { bottom += 1 }
            }
        }
        #expect(abs(left - right) <= max(left, right) / 20)
        #expect(abs(top - bottom) <= max(top, bottom) / 20)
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

    @Test("ModaIconName.cgPath returns a cached immutable path for repeated lookups")
    func iconPathCaching() {
        for name in ModaIconName.allCases {
            let first = name.cgPath
            let second = name.cgPath
            #expect(first === second, "Icon \(name.rawValue) should reuse the cached CGPath")
            #expect(!first.isEmpty)
            #expect(first.boundingBoxOfPath == second.boundingBoxOfPath)
        }
        #expect(ModaIconName.search.cgPath !== ModaIconName.x.cgPath)
        #expect(ModaTheme.accent == Color(nsColor: ModaTheme.nsAccent))
        #expect(ModaTheme.surfaceWindow == ModaTheme.canvas)
        #expect(ModaTheme.accentFill == Color(nsColor: ModaTheme.nsAccentFill))
    }

    @Test("ModaSearchField supports localized placeholders, Esc-to-clear, and compact height")
    @MainActor
    func searchFieldBehaviorAndLayout() {
        let suite = "ModaSearchFieldTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let en = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
        let zh = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] })
        let dynamicField = ModaSearchField(text: .constant(""), locale: en)
        #expect(dynamicField.placeholder == "Search…")
        en.preference = .chinese
        #expect(dynamicField.placeholder == "搜索…")
        en.preference = .english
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
        #expect(ModaSlider.validStep(0) == nil)
        #expect(ModaSlider.validStep(-2) == nil)
        #expect(ModaSlider.validStep(.nan) == nil)
        #expect(ModaSlider.validStep(.infinity) == nil)
        #expect(ModaSlider.clampedValue(5.3, in: 0...10, step: 0) == 5.3)
        #expect(ModaSlider.clampedValue(5.3, in: 0...10, step: -1) == 5.3)
        #expect(ModaSlider.clampedValue(5.3, in: 0...10, step: .nan) == 5.3)
        #expect(ModaSlider.adjustedValue(from: 99, direction: 1, in: 0...10, step: -5) == 10)
        #expect(ModaSlider.adjustedValue(from: -50, direction: 1, in: 0...10, step: 2) == 2)
        #expect(ModaSlider.defaultFormatValue(.nan) == "0")
        #expect(ModaSlider.defaultFormatValue(.infinity) == "0")
        #expect(ModaSlider.defaultFormatValue(-.infinity) == "0")
        #expect(ModaSlider.defaultFormatValue(-0.0) == "0")
        #expect(ModaSlider.defaultFormatValue(42.0) == "42")
        #expect(ModaSlider.defaultFormatValue(3.14159) == "3.14")
        #expect(!ModaSlider.defaultFormatValue(Double(Int.max)).isEmpty)
        #expect(!ModaSlider.defaultFormatValue(1e30).isEmpty)

        let suite = "ModaSliderLocale.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let en = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] }, observeSystemLocaleChanges: false)
        let zh = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] }, observeSystemLocaleChanges: false)
        #expect(ModaSlider(value: .constant(0.5), locale: en).accessibilityLabelText == "Slider")
        #expect(ModaSlider(value: .constant(0.5), locale: zh).accessibilityLabelText == "滑块")

        let host = NSHostingView(rootView: ModaSlider(value: .constant(50), in: 0...100, step: 10, accessibilityLabel: "Volume").frame(width: 180))
        #expect(host.fittingSize.height <= 24)
        let zeroWidthHost = NSHostingView(rootView: ModaSlider(value: .constant(0.5)).frame(width: 0))
        zeroWidthHost.layoutSubtreeIfNeeded()
        let disabledHost = NSHostingView(rootView: ModaSlider(value: .constant(0.3)).disabled(true).frame(width: 180))
        #expect(disabledHost.fittingSize.height <= 24)
    }

    @Test("ModaBadge tones meet WCAG AA contrast over card and canvas in Light and Dark modes and cache NSColors")
    @MainActor
    func badgeContrastAndLayout() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for surfaceColor in [ModaTheme.nsCard, ModaTheme.nsCanvas] {
                let surface = try resolvedSRGB(surfaceColor, in: appearance)
                let surfaceRGB = (surface.r, surface.g, surface.b)
                for tone in ModaBadgeTone.allCases {
                    let fg = try resolvedSRGB(tone.nsForeground, in: appearance)
                    let bg = try resolvedSRGB(tone.nsBackground, in: appearance)
                    let compositedBG = composite(bg, over: surfaceRGB)
                    let ratio = contrastRatio((fg.r, fg.g, fg.b), compositedBG)
                    #expect(ratio >= 4.5, "\(tone.rawValue) in \(appearance.rawValue) contrast \(ratio) < 4.5")
                }
            }
        }
        for tone in ModaBadgeTone.allCases {
            #expect(tone.nsForeground === tone.nsForeground)
            #expect(tone.nsBackground === tone.nsBackground)
            #expect(tone.nsBorder === tone.nsBorder)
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
        var closeCount = 0
        weak var weakController: ModaOnboardingWindowController?
        autoreleasepool {
            let controller = ModaOnboardingWindowController(
                title: "Welcome",
                activationCoordinator: coordinator,
                onWillClose: { closeCount += 1 }
            ) {
                first
            }
            weakController = controller
            let window = controller.window!
            #expect(window.titlebarAppearsTransparent)
            #expect(!window.isOpaque)
            #expect(window.minSize.width == ModaOnboardingLayout.minSize.width)
            #expect(window.minSize.height == ModaOnboardingLayout.minSize.height)

            // Present -> dismiss -> reopen -> dismiss cycle.
            controller.present()
            #expect(coordinator.currentPolicy == .regular)
            controller.dismiss()
            #expect(coordinator.currentPolicy == .accessory)
            #expect(closeCount == 1)

            controller.present()
            #expect(coordinator.currentPolicy == .regular)
            controller.dismiss()
            #expect(coordinator.currentPolicy == .accessory)
            #expect(closeCount == 2)
        }
        #expect(weakController == nil)

        // Legacy ModaOnboardingFlow renders ModaOnboardingStep(icon:) cleanly.
        let flowHost = NSHostingView(
            rootView: ModaOnboardingFlow(
                productSuffix: "Shot",
                steps: [iconStep],
                currentStep: .constant(0),
                locale: en,
                onComplete: {}
            ) { _ in Text("Flow body") }
        )
        #expect(flowHost.fittingSize.height > 0)
    }
}
