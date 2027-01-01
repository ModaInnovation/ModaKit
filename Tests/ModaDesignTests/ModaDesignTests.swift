import AppKit
import Foundation
import ObjectiveC
import os
import ServiceManagement
import SwiftUI
import Testing
@testable import ModaAppCore
@testable import ModaDesign

@Suite("ModaDesign", .serialized)
struct ModaDesignTests {
    // Both design suites use the same contrast override. Keep each synchronous
    // override, color resolution and reset on the main actor.
    @MainActor
    private func resolvedSRGB(
        _ color: NSColor,
        in appearanceName: NSAppearance.Name,
        highContrast: Bool = false
    ) throws -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let appearance = try #require(NSAppearance(named: appearanceName))
        ModaTheme.highContrastOverride.withLock { $0 = highContrast }
        defer { ModaTheme.highContrastOverride.withLock { $0 = nil } }
        var result: NSColor = color
        appearance.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB) ?? color
        }
        return (result.redComponent, result.greenComponent, result.blueComponent, result.alphaComponent)
    }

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

    @Test("registerBrandFont succeeds idempotently and falls back gracefully when unavailable")
    func registersBrandFontIdempotently() {
        #expect(ModaTheme.registerBrandFont())
        #expect(ModaTheme.registerBrandFont())
        _ = ModaTheme.brandFont(size: 18, isCustomAvailable: true)
        _ = ModaTheme.brandFont(size: 18, isCustomAvailable: false)
    }

    @Test("Dynamic theme tokens resolve distinctly across Light, Dark, and High Contrast")
    @MainActor
    func dynamicThemeResolvesThreeStates() throws {
        let accentLight = try resolvedSRGB(ModaTheme.nsAccent, in: .aqua, highContrast: false)
        let accentDark = try resolvedSRGB(ModaTheme.nsAccent, in: .darkAqua, highContrast: false)
        let accentLightHC = try resolvedSRGB(ModaTheme.nsAccent, in: .accessibilityHighContrastAqua, highContrast: true)
        let accentDarkHC = try resolvedSRGB(ModaTheme.nsAccent, in: .accessibilityHighContrastDarkAqua, highContrast: true)

        #expect(abs(accentLight.r - CGFloat(0x51) / 255) < 0.01)
        #expect(abs(accentLight.g - CGFloat(0x5A) / 255) < 0.01)
        #expect(abs(accentLight.b - CGFloat(0xDD) / 255) < 0.01)
        #expect(accentDark.b > accentLight.b)
        #expect(accentDarkHC.r > accentDark.r)
        #expect(accentLightHC.r < accentLight.r)

        let canvasLight = try resolvedSRGB(ModaTheme.nsCanvas, in: .aqua)
        let canvasDark = try resolvedSRGB(ModaTheme.nsCanvas, in: .darkAqua)
        #expect(canvasLight.r > 0.9)
        #expect(canvasDark.r < 0.15)

        let cardLight = try resolvedSRGB(ModaTheme.nsCard, in: .aqua)
        let cardDark = try resolvedSRGB(ModaTheme.nsCard, in: .darkAqua)
        #expect(cardLight.r > 0.98)
        #expect(cardDark.r > canvasDark.r && cardDark.r < 0.25)

        let inkLight = try resolvedSRGB(ModaTheme.nsInk, in: .aqua)
        let inkDark = try resolvedSRGB(ModaTheme.nsInk, in: .darkAqua)
        #expect(inkLight.r < 0.2)
        #expect(inkDark.r > 0.9)

        let lineLight = try resolvedSRGB(ModaTheme.nsLine, in: .aqua, highContrast: false)
        let lineDark = try resolvedSRGB(ModaTheme.nsLine, in: .darkAqua, highContrast: false)
        let lineLightHC = try resolvedSRGB(ModaTheme.nsLine, in: .accessibilityHighContrastAqua, highContrast: true)
        let lineDarkHC = try resolvedSRGB(ModaTheme.nsLine, in: .accessibilityHighContrastDarkAqua, highContrast: true)
        #expect(abs(lineLight.a - 0.08) < 0.005)
        #expect(abs(lineDark.a - 0.11) < 0.005)
        #expect(abs(lineLightHC.a - 0.24) < 0.005)
        #expect(abs(lineDarkHC.a - 0.24) < 0.005)

        let selectedLight = try resolvedSRGB(ModaTheme.nsSelectedFill, in: .aqua)
        let selectedDark = try resolvedSRGB(ModaTheme.nsSelectedFill, in: .darkAqua)
        #expect(abs(selectedLight.a - 0.12) < 0.005)
        #expect(abs(selectedDark.a - 0.28) < 0.005)
    }

    private func srgbToLinear(_ component: CGFloat) -> CGFloat {
        component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    private func relativeLuminance(_ rgb: (r: CGFloat, g: CGFloat, b: CGFloat)) -> CGFloat {
        0.2126 * srgbToLinear(rgb.r) + 0.7152 * srgbToLinear(rgb.g) + 0.0722 * srgbToLinear(rgb.b)
    }

    private func composite(
        _ overlay: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat),
        over background: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        (
            r: overlay.r * overlay.a + background.r * (1 - overlay.a),
            g: overlay.g * overlay.a + background.g * (1 - overlay.a),
            b: overlay.b * overlay.a + background.b * (1 - overlay.a)
        )
    }

    private func contrastRatio(
        _ first: (r: CGFloat, g: CGFloat, b: CGFloat),
        _ second: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> CGFloat {
        let l1 = relativeLuminance(first)
        let l2 = relativeLuminance(second)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    @Test("Menu picker hugs short labels and truncates long ones")
    @MainActor
    func menuPickerWidth() {
        func width(_ text: String) -> CGFloat {
            NSHostingView(rootView: ModaMenuPicker("Name", selection: .constant(text), options: [text]) { $0 }).fittingSize.width
        }
        #expect(width("PNG") < 80)
        let long = width(String(repeating: "Very long template name ", count: 6))
        #expect(long > 180 && long < 230)
    }

    @MainActor
    fileprivate final class MenuCaptureBox {
        var items: [(title: String, state: NSControl.StateValue, isEnabled: Bool)] = []
        var matched: (target: AnyObject, action: Selector, item: NSMenuItem)?
    }

    @MainActor
    private func inspectMenuPickerItems<V: View>(
        for view: V,
        appearanceName: NSAppearance.Name = .aqua,
        size: CGSize = CGSize(width: 460, height: 60),
        clickPoint: CGPoint = CGPoint(x: 420, y: 30),
        selectTitle: String? = nil
    ) throws -> [(title: String, state: NSControl.StateValue, isEnabled: Bool)] {
        _ = NSApplication.shared
        let box = MenuCaptureBox()

        let recorder = MenuCaptureRecorder(box: box, selectTitle: selectTitle)

        var cleanup: (() -> Void)?
        if let implClass: AnyClass = NSClassFromString("NSCocoaMenuImpl") {
            let selector = NSSelectorFromString(
                "popUpMenu:atLocation:width:view:selectedItemIndexProvider:font:positioningRect:flags:options:"
            )
            if let method = class_getInstanceMethod(implClass, selector),
               method_getNumberOfArguments(method) == 11,
               let encoding = method_getTypeEncoding(method),
               String(cString: encoding).hasPrefix("v") {
                let originalIMP = method_getImplementation(method)
                let block: @convention(block) (
                    AnyObject, NSMenu, CGPoint, CGFloat, NSView?, AnyObject?, NSFont?, CGRect, UInt64, AnyObject?
                ) -> Void = { _, menu, _, _, _, _, _, _, _, _ in
                    MainActor.assumeIsolated {
                        recorder.record(menu)
                    }
                }
                let replacementIMP = imp_implementationWithBlock(block)
                method_setImplementation(method, replacementIMP)
                cleanup = {
                    method_setImplementation(method, originalIMP)
                    imp_removeBlock(replacementIMP)
                }
            }
        }
        if cleanup == nil {
            let observer = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification,
                object: nil,
                queue: .main
            ) { note in
                let boxedNote = UncheckedNotificationNote(note)
                MainActor.assumeIsolated {
                    guard let menu = boxedNote.note.object as? NSMenu else { return }
                    recorder.record(menu)
                    if let escape = NSEvent.keyEvent(
                        with: .keyDown,
                        location: .zero,
                        modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: 0,
                        context: nil,
                        characters: "\u{1B}",
                        charactersIgnoringModifiers: "\u{1B}",
                        isARepeat: false,
                        keyCode: 53
                    ) {
                        NSApp.postEvent(escape, atStart: true)
                    }
                }
            }
            cleanup = { NotificationCenter.default.removeObserver(observer) }
        }
        defer { cleanup?() }

        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearanceName)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.05)

        let timestamp = ProcessInfo.processInfo.systemUptime
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: clickPoint,
            modifierFlags: [],
            timestamp: timestamp + 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        ))
        window.sendEvent(down)
        window.sendEvent(up)
        RunLoop.main.run(until: Date() + 0.1)

        if let matched = box.matched {
            _ = matched.target.perform(matched.action, with: matched.item)
            RunLoop.main.run(until: Date() + 0.05)
        }
        return box.items
    }

    @Test("ModaMenuPicker renders readable menu item titles inside ModaSettingRow and ModaSwitchStyle")
    @MainActor
    func menuPickerItemsVisibleInsideSettingRow() throws {
        // Chinese labels across both Light and Dark appearances, plus selection callback verification.
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            var selection = 8
            let binding = Binding(get: { selection }, set: { selection = $0 })
            let items = try inspectMenuPickerItems(
                for: ModaSettingRow("每行图标数") {
                    ModaMenuPicker("每行图标数", selection: binding, options: [4, 8, 12]) { "每行 \($0) 个" }
                },
                appearanceName: appearanceName,
                selectTitle: "每行 12 个"
            )
            #expect(items.map(\.title) == ["每行 4 个", "每行 8 个", "每行 12 个"])
            #expect(items.allSatisfy { $0.isEnabled })
            #expect(items.map(\.state) == [.off, .on, .off])
            #expect(selection == 12)
        }

        // English labels via ModaLanguageRow (wraps ModaMenuPicker inside ModaSettingRow).
        let suiteName = "ModaMenuPickerLanguageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let locale = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
        let languageItems = try inspectMenuPickerItems(
            for: ModaLanguageRow(locale: locale),
            appearanceName: .aqua
        )
        #expect(languageItems.map(\.title) == ["Follow System", "简体中文", "English"])
        #expect(languageItems.allSatisfy { $0.isEnabled })
        #expect(languageItems.map(\.state) == [.on, .off, .off])

        // Long-title truncation remains intact under .toggleStyle(.modaSwitch), and popup keeps full title.
        let longTitle = String(repeating: "Very long template name ", count: 6)
        let longWidth = NSHostingView(
            rootView: ModaMenuPicker("Template", selection: .constant(longTitle), options: [longTitle]) { $0 }
                .toggleStyle(.modaSwitch)
        ).fittingSize.width
        #expect(longWidth > 180 && longWidth < 230)
        let longItems = try inspectMenuPickerItems(
            for: ModaSettingRow("Template") {
                ModaMenuPicker("Template", selection: .constant(longTitle), options: [longTitle]) { $0 }
            },
            appearanceName: .aqua
        )
        #expect(longItems.map(\.title) == [longTitle])
    }

    @Test("Segmented picker arrow keys stop at both ends")
    @MainActor
    func segmentedPickerNeighbor() {
        let options = ["a", "b", "c"]
        #expect(ModaSegmentedPicker<String>.neighbor(of: "a", in: options, delta: 1) == "b")
        #expect(ModaSegmentedPicker<String>.neighbor(of: "c", in: options, delta: 1) == nil)
        #expect(ModaSegmentedPicker<String>.neighbor(of: "a", in: options, delta: -1) == nil)
        #expect(ModaSegmentedPicker<String>.neighbor(of: "x", in: options, delta: 1) == nil)
    }

    /// 点击选项后不能抢走键盘焦点，否则系统会在控件外画一圈方框。
    @Test @MainActor func clickingSegmentedPickerSelectsWithoutTakingFocus() throws {
        final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool { true }
            override var canBecomeKey: Bool { true }
        }
        _ = NSApplication.shared
        var selection = 1
        let picker = ModaSegmentedPicker("Metric", selection: Binding(get: { selection }, set: { selection = $0 }), options: [1, 2]) { "Option \($0)" }
        let host = NSHostingView(rootView: picker)
        let window = KeyWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        window.makeFirstResponder(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.2)
        let point = CGPoint(x: host.bounds.width * 0.75, y: host.bounds.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            RunLoop.main.run(until: Date() + 0.1)
        }
        #expect(selection == 2)
        #expect(window.firstResponder === window)
    }

    @Test("Sidebar selected text, accent text, and prominent buttons meet WCAG AA contrast in Light, Dark, and High Contrast")
    @MainActor
    func wcagContrastForSidebarAndAccents() throws {
        let darkSidebarTypical: (r: CGFloat, g: CGFloat, b: CGFloat) = (0x30 / 255.0, 0x32 / 255.0, 0x3A / 255.0)
        let darkSidebarBright: (r: CGFloat, g: CGFloat, b: CGFloat) = (0x40 / 255.0, 0x43 / 255.0, 0x4E / 255.0)
        let lightSidebar: (r: CGFloat, g: CGFloat, b: CGFloat) = (0xEA / 255.0, 0xEC / 255.0, 0xEF / 255.0)
        let white: (r: CGFloat, g: CGFloat, b: CGFloat) = (1, 1, 1)

        // Dark mode: selected sidebar row text over translucent sidebar + selectedFill
        let selFillDark = try resolvedSRGB(ModaTheme.nsSelectedFill, in: .darkAqua, highContrast: false)
        let selTextDark = try resolvedSRGB(ModaTheme.nsSelectedText, in: .darkAqua, highContrast: false)
        let accentTextDark = try resolvedSRGB(ModaTheme.nsAccentText, in: .darkAqua, highContrast: false)
        let accentDark = try resolvedSRGB(ModaTheme.nsAccent, in: .darkAqua, highContrast: false)
        let cardDark = try resolvedSRGB(ModaTheme.nsCard, in: .darkAqua, highContrast: false)
        let canvasDark = try resolvedSRGB(ModaTheme.nsCanvas, in: .darkAqua, highContrast: false)
        let tertiaryDark = try resolvedSRGB(ModaTheme.nsTextTertiary, in: .darkAqua, highContrast: false)

        let selBgDarkTypical = composite(selFillDark, over: darkSidebarTypical)
        let selBgDarkBright = composite(selFillDark, over: darkSidebarBright)
        #expect(contrastRatio((selTextDark.r, selTextDark.g, selTextDark.b), selBgDarkTypical) >= 4.5)
        #expect(contrastRatio((selTextDark.r, selTextDark.g, selTextDark.b), selBgDarkBright) >= 4.5)
        #expect(contrastRatio((accentTextDark.r, accentTextDark.g, accentTextDark.b), selBgDarkTypical) >= 4.5)
        #expect(contrastRatio((accentTextDark.r, accentTextDark.g, accentTextDark.b), (cardDark.r, cardDark.g, cardDark.b)) >= 4.5)
        #expect(contrastRatio((accentDark.r, accentDark.g, accentDark.b), (cardDark.r, cardDark.g, cardDark.b)) >= 4.5)
        #expect(contrastRatio((accentDark.r, accentDark.g, accentDark.b), (canvasDark.r, canvasDark.g, canvasDark.b)) >= 4.5)
        #expect(contrastRatio((tertiaryDark.r, tertiaryDark.g, tertiaryDark.b), (cardDark.r, cardDark.g, cardDark.b)) >= 4.5)

        // Dark High Contrast: selected sidebar text reaches WCAG AAA (>= 7.0) over typical dark sidebar
        let selFillDarkHC = try resolvedSRGB(ModaTheme.nsSelectedFill, in: .accessibilityHighContrastDarkAqua, highContrast: true)
        let selTextDarkHC = try resolvedSRGB(ModaTheme.nsSelectedText, in: .accessibilityHighContrastDarkAqua, highContrast: true)
        let selBgDarkHC = composite(selFillDarkHC, over: darkSidebarTypical)
        #expect(contrastRatio((selTextDarkHC.r, selTextDarkHC.g, selTextDarkHC.b), selBgDarkHC) >= 7.0)

        // Light mode: selected sidebar text over light sidebar + selectedFill, plus ModaUpdatePill hover overlay
        let selFillLight = try resolvedSRGB(ModaTheme.nsSelectedFill, in: .aqua, highContrast: false)
        let selTextLight = try resolvedSRGB(ModaTheme.nsSelectedText, in: .aqua, highContrast: false)
        let accentFillLight = try resolvedSRGB(ModaTheme.nsAccentFill, in: .aqua, highContrast: false)
        let selBgLight = composite(selFillLight, over: lightSidebar)
        #expect(contrastRatio((selTextLight.r, selTextLight.g, selTextLight.b), selBgLight) >= 4.5)
        let pillHoverBgLight = composite((accentFillLight.r, accentFillLight.g, accentFillLight.b, 0.04), over: selBgLight)
        #expect(contrastRatio((selTextLight.r, selTextLight.g, selTextLight.b), pillHoverBgLight) >= 4.5)

        // Prominent buttons: white text on accentFill and dangerFill must meet WCAG AA across all 4 appearance states
        for (appearance, hc) in [
            (NSAppearance.Name.aqua, false),
            (NSAppearance.Name.darkAqua, false),
            (NSAppearance.Name.accessibilityHighContrastAqua, true),
            (NSAppearance.Name.accessibilityHighContrastDarkAqua, true),
        ] {
            let fill = try resolvedSRGB(ModaTheme.nsAccentFill, in: appearance, highContrast: hc)
            #expect(contrastRatio(white, (fill.r, fill.g, fill.b)) >= 4.5)
            let dangerFill = try resolvedSRGB(ModaTheme.nsDangerFill, in: appearance, highContrast: hc)
            #expect(contrastRatio(white, (dangerFill.r, dangerFill.g, dangerFill.b)) >= 4.5)
        }

        // Light mode tertiary text meets WCAG AA (>= 4.8 on card, >= 4.5 on canvas)
        let cardLight = try resolvedSRGB(ModaTheme.nsCard, in: .aqua, highContrast: false)
        let canvasLight = try resolvedSRGB(ModaTheme.nsCanvas, in: .aqua, highContrast: false)
        let tertiaryLight = try resolvedSRGB(ModaTheme.nsTextTertiary, in: .aqua, highContrast: false)
        #expect(contrastRatio((tertiaryLight.r, tertiaryLight.g, tertiaryLight.b), (cardLight.r, cardLight.g, cardLight.b)) >= 4.8)
        #expect(contrastRatio((tertiaryLight.r, tertiaryLight.g, tertiaryLight.b), (canvasLight.r, canvasLight.g, canvasLight.b)) >= 4.5)

        _ = ActionStyle(prominent: true, destructive: true)
    }

    @Test("ModaTheme.appearanceTraits resolves Light, Dark, VibrantDark, and High Contrast without override")
    @MainActor
    func appearanceTraitsWithoutOverride() throws {
        ModaTheme.highContrastOverride.withLock { $0 = nil }
        let systemHC = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        let aqua = try #require(NSAppearance(named: .aqua))
        let darkAqua = try #require(NSAppearance(named: .darkAqua))
        let vibrantDark = try #require(NSAppearance(named: .vibrantDark))

        let aquaTraits = ModaTheme.appearanceTraits(aqua)
        #expect(!aquaTraits.isDark)
        #expect(aquaTraits.isHighContrast == systemHC)

        let darkTraits = ModaTheme.appearanceTraits(darkAqua)
        #expect(darkTraits.isDark)
        #expect(darkTraits.isHighContrast == systemHC)

        let vibrantDarkTraits = ModaTheme.appearanceTraits(vibrantDark)
        #expect(vibrantDarkTraits.isDark)
        #expect(vibrantDarkTraits.isHighContrast == systemHC)

        // When Increase Contrast is enabled at the workspace level, both Aqua and DarkAqua resolve high contrast.
        let systemHCAqua = ModaTheme.appearanceTraits(aqua, systemIncreaseContrast: true)
        #expect(!systemHCAqua.isDark)
        #expect(systemHCAqua.isHighContrast)

        let systemHCDark = ModaTheme.appearanceTraits(darkAqua, systemIncreaseContrast: true)
        #expect(systemHCDark.isDark)
        #expect(systemHCDark.isHighContrast)

        // Explicit Accessibility / HighContrast appearance names resolve high contrast even when systemIncreaseContrast is false.
        let namedHCAqua = ModaTheme.appearanceTraits(
            name: .accessibilityHighContrastAqua,
            bestDarkMatch: .aqua,
            systemIncreaseContrast: false
        )
        #expect(!namedHCAqua.isDark)
        #expect(namedHCAqua.isHighContrast)

        let namedHCDark = ModaTheme.appearanceTraits(
            name: .accessibilityHighContrastDarkAqua,
            bestDarkMatch: .darkAqua,
            systemIncreaseContrast: false
        )
        #expect(namedHCDark.isDark)
        #expect(namedHCDark.isHighContrast)
    }

    @Test("Design tokens and motion helpers meet specifications")
    func designTokensAndMotion() {
        #expect(ModaRadius.control == 7)
        #expect(ModaRadius.row == 8)
        #expect(ModaRadius.card == 10)
        #expect(ModaRadius.panel == 14)
        #expect(ModaRadius.sheet == 14)

        #expect(ModaSpacing.xxs < ModaSpacing.xs)
        #expect(ModaSpacing.xs < ModaSpacing.sm)
        #expect(ModaSpacing.sm < ModaSpacing.md)
        #expect(ModaSpacing.md < ModaSpacing.lg)
        #expect(ModaSpacing.lg < ModaSpacing.xl)

        #expect(ModaMotion.animation(ModaMotion.quick, reducedMotion: true) == nil)
        #expect(ModaMotion.animation(ModaMotion.quick, reducedMotion: false) != nil)
    }

    @Test("Settings layout constants meet v2 product guidelines")
    func settingsLayoutConstants() {
        #expect(ModaSettingsLayout.defaultSize.width >= 720)
        #expect(ModaSettingsLayout.defaultSize.width <= 860)
        #expect(ModaSettingsLayout.minSize.width <= ModaSettingsLayout.defaultSize.width)
        #expect(ModaSettingsLayout.maxSize.height >= ModaSettingsLayout.defaultSize.height)
        #expect(ModaSettingsLayout.sidebarWidth >= 188)
        #expect(ModaSettingsLayout.sidebarWidth <= 200)
        #expect(ModaSettingsLayout.rowMinHeight >= 40)
        #expect(ModaSettingsLayout.rowMinHeight <= 44)
    }

    @Test("Settings navigation steps cleanly across primary and system groups")
    func settingsArrowNavigation() {
        let items = [
            ModaSettingsNavItem(id: "general", title: "General", symbol: "gear", group: .primary),
            ModaSettingsNavItem(id: "shortcuts", title: "Shortcuts", symbol: "keyboard", group: .primary),
            ModaSettingsNavItem(id: "updates", title: "Updates", symbol: "arrow.triangle.2.circlepath", group: .system),
        ]

        #expect(ModaSettingsNavigation.adjacentID(in: items, current: "general", delta: 1) == "shortcuts")
        #expect(ModaSettingsNavigation.adjacentID(in: items, current: "shortcuts", delta: 1) == "updates")
        #expect(ModaSettingsNavigation.adjacentID(in: items, current: "updates", delta: 1) == "updates")
        #expect(ModaSettingsNavigation.adjacentID(in: items, current: "updates", delta: -1) == "shortcuts")
        #expect(ModaSettingsNavigation.adjacentID(in: items, current: "general", delta: -1) == "general")
        #expect(ModaSettingsNavigation.adjacentID(in: items, current: "unknown", delta: 1) == "general")
    }

    @Test("ModaSettingsWindow keeps Cmd-W/Cmd-Q during text editing, bypasses Cmd-1..9, and bypasses all during shortcut capture")
    @MainActor
    func settingsWindowKeyEquivalentRouting() {
        let textView = NSTextView()
        let plainView = NSView()

        // Text editing: keep Cmd+W / Cmd+Q, bypass Cmd+1..9
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "w",
                modifiers: .command,
                tabCount: 4,
                firstResponder: textView,
                isCapturingShortcut: false
            ) == .closeWindow
        )
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "q",
                modifiers: .command,
                tabCount: 4,
                firstResponder: textView,
                isCapturingShortcut: false
            ) == .terminateApp
        )
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "1",
                modifiers: .command,
                tabCount: 4,
                firstResponder: textView,
                isCapturingShortcut: false
            ) == .passthrough
        )

        // Shortcut recording: bypass all including Cmd+W / Cmd+Q / Cmd+1..9
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "w",
                modifiers: .command,
                tabCount: 4,
                firstResponder: plainView,
                isCapturingShortcut: true
            ) == .passthrough
        )
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "q",
                modifiers: .command,
                tabCount: 4,
                firstResponder: plainView,
                isCapturingShortcut: true
            ) == .passthrough
        )
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "2",
                modifiers: .command,
                tabCount: 4,
                firstResponder: plainView,
                isCapturingShortcut: true
            ) == .passthrough
        )

        // Normal responder: Cmd+W, Cmd+Q, and in-range Cmd+1..tabCount all work
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "2",
                modifiers: .command,
                tabCount: 4,
                firstResponder: plainView,
                isCapturingShortcut: false
            ) == .selectTab(1)
        )
        #expect(
            ModaSettingsWindow.resolveKeyEquivalentAction(
                key: "9",
                modifiers: .command,
                tabCount: 4,
                firstResponder: plainView,
                isCapturingShortcut: false
            ) == .passthrough
        )

        // Custom smaller window size clamps minSize without crashing or clipping
        let customWindow = ModaSettingsWindow(
            title: "Compact",
            size: CGSize(width: 600, height: 420),
            managesActivationPolicy: false
        ) {
            Text("Compact")
        }
        #expect(customWindow.minSize.width == 600)
        #expect(customWindow.minSize.height == 420)
    }

    @Test("ModaFloatingPanel cleans up monitor on orderOut and keeps open when child window becomes key")
    @MainActor
    func floatingPanelOrderOutAndChildWindow() {
        let panel = ModaFloatingPanel(
            contentSize: CGSize(width: 240, height: 140),
            allowsKeyFocus: true,
            dismissOnResignKey: true,
            dismissOnOutsideClick: true
        ) {
            Text("Panel")
        }

        panel.show(makeKey: false)
        #expect(panel.hasOutsideClickMonitor)

        let child = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.addChildWindow(child, ordered: .above)
        #expect(!panel.shouldDismissOnResignKey(currentKeyWindow: child))

        panel.removeChildWindow(child)
        panel.orderOut(nil)
        #expect(!panel.hasOutsideClickMonitor)
    }

    @Test("ModaFloatingPanel checks dismissOnOutsideClick dynamically and GlobalMouseMonitorBox removes safely on main thread")
    @MainActor
    func floatingPanelDynamicOutsideClickAndMonitorBox() async {
        let panel = ModaFloatingPanel(
            contentSize: CGSize(width: 240, height: 140),
            allowsKeyFocus: true,
            dismissOnResignKey: false,
            dismissOnOutsideClick: false
        ) {
            Text("Dynamic")
        }
        panel.setFrame(CGRect(x: 100, y: 100, width: 240, height: 140), display: false)
        panel.show(makeKey: false)
        defer { panel.orderOut(nil) }
        #expect(!panel.hasOutsideClickMonitor)

        // Flipping false -> true while visible installs the monitor dynamically.
        panel.dismissOnOutsideClick = true
        #expect(panel.hasOutsideClickMonitor)

        let outside = CGPoint(x: 10, y: 10)
        let inside = CGPoint(x: 150, y: 150)

        // Temporarily disabling dismissOnOutsideClick pauses dismissal without tearing down monitor.
        var dismissed = false
        panel.onDismiss = { dismissed = true }
        panel.dismissOnOutsideClick = false
        panel.handleOutsideClick(at: outside)
        #expect(!dismissed)
        #expect(panel.isVisible)
        #expect(panel.hasOutsideClickMonitor)

        // Re-enabling dismissOnOutsideClick ignores inside clicks and dismisses on outside clicks.
        panel.dismissOnOutsideClick = true
        panel.handleOutsideClick(at: inside)
        #expect(!dismissed)
        #expect(panel.isVisible)

        panel.handleOutsideClick(at: outside)
        #expect(dismissed)
        #expect(!panel.isVisible)
        #expect(!panel.hasOutsideClickMonitor)

        // Calling GlobalMouseMonitorBox.remove() off the main thread dispatches onto main thread exactly once.
        let removeCount = OSAllocatedUnfairLock(initialState: 0)
        let removedOnMain = OSAllocatedUnfairLock(initialState: false)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let box = GlobalMouseMonitorBox(NSObject()) { _ in
                removeCount.withLock { $0 += 1 }
                removedOnMain.withLock { $0 = Thread.isMainThread }
                let shouldResume = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    continuation.resume()
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                box.remove()
                box.remove()
            }
        }
        await Task.yield()
        #expect(removeCount.withLock { $0 } == 1)
        #expect(removedOnMain.withLock { $0 })
    }

    @Test("ModaHUD cancels prior dismiss task on rapid show, handles infinite/non-positive durations, and wraps long messages")
    @MainActor
    func hudRapidShowAndEdgeDurations() async throws {
        let hud = ModaHUD()
        defer { hud.dismiss() }

        // First rapid show with short duration
        hud.show(message: "First toast", duration: 0.05)
        let firstPanel = hud.activePanel
        #expect(firstPanel != nil)
        #expect(hud.hasActiveDismissTask)

        // Immediately replace with second show using longer duration
        hud.show(
            message: "A much longer status message that should wrap gracefully onto a second line instead of clipping horizontally inside the HUD panel.",
            actionTitle: "Undo",
            action: {},
            duration: 10
        )
        let secondPanel = try #require(hud.activePanel)
        #expect(secondPanel !== firstPanel)
        #expect(secondPanel.frame.width <= ModaHUD.maxWidth)
        #expect(hud.hasActiveDismissTask)

        // Wait past first toast's 0.05s duration: second panel must still be active
        try await Task.sleep(nanoseconds: 90_000_000)
        #expect(hud.activePanel === secondPanel)

        // Infinite and non-positive durations must not crash and must not schedule dismiss tasks
        hud.show(message: "Sticky infinite", duration: .infinity)
        #expect(hud.activePanel != nil)
        #expect(!hud.hasActiveDismissTask)

        hud.show(message: "Sticky zero", duration: 0)
        #expect(hud.activePanel != nil)
        #expect(!hud.hasActiveDismissTask)

        hud.show(message: "Sticky negative", duration: -2)
        #expect(hud.activePanel != nil)
        #expect(!hud.hasActiveDismissTask)
    }

    @Test("ModaPanelPlacement clamps centered, anchored, and cursor frames safely inside visibleFrame")
    func panelPlacementSafeBounds() {
        // Simulates a notched display with menu bar + Dock subtracted from visibleFrame
        let visible = CGRect(x: 0, y: 72, width: 1440, height: 820)
        let size = CGSize(width: 320, height: 200)

        let centered = ModaPanelPlacement.centeredFrame(size: size, in: visible)
        #expect(centered.minX >= visible.minX + 8)
        #expect(centered.maxX <= visible.maxX - 8)
        #expect(centered.minY >= visible.minY + 8)
        #expect(centered.maxY <= visible.maxY - 8)
        #expect(abs(centered.midX - visible.midX) < 0.5)

        // Large vertical offset must stay inside visibleFrame
        let clampedTop = ModaPanelPlacement.centeredFrame(size: size, in: visible, verticalOffset: 900)
        #expect(clampedTop.maxY <= visible.maxY - 8)

        // Anchor near bottom edge flips from .minY (below) to .maxY (above)
        let bottomAnchor = CGRect(x: 600, y: 90, width: 40, height: 24)
        let flippedUp = ModaPanelPlacement.anchoredFrame(size: size, anchor: bottomAnchor, preferredEdge: .minY, spacing: 8, in: visible)
        #expect(flippedUp.minY >= bottomAnchor.maxY)
        #expect(flippedUp.maxY <= visible.maxY - 8)

        // Anchor near right edge clamps horizontally
        let rightAnchor = CGRect(x: 1410, y: 600, width: 24, height: 24)
        let clampedRight = ModaPanelPlacement.anchoredFrame(size: size, anchor: rightAnchor, preferredEdge: .minY, spacing: 8, in: visible)
        #expect(clampedRight.maxX <= visible.maxX - 8)
        #expect(clampedRight.minX >= visible.minX + 8)

        // Cursor near bottom-right corner on a secondary display with negative x origin
        let secondaryVisible = CGRect(x: -1920, y: 40, width: 1920, height: 1000)
        let cornerCursor = CGPoint(x: -20, y: 60)
        let nearCursor = ModaPanelPlacement.cursorFrame(size: size, cursor: cornerCursor, in: secondaryVisible)
        #expect(nearCursor.minX >= secondaryVisible.minX + 8)
        #expect(nearCursor.maxX <= secondaryVisible.maxX - 8)
        #expect(nearCursor.minY >= secondaryVisible.minY + 8)
        #expect(nearCursor.maxY <= secondaryVisible.maxY - 8)
        #expect(nearCursor.maxX <= cornerCursor.x)
        #expect(nearCursor.minY >= cornerCursor.y)
    }

    @Test("Constructs v2 rows, banners, empty states, toasts, and onboarding flow cleanly")
    @MainActor
    func constructsDesignPrimitives() {
        let suiteName = "ModaDesignPrimitiveTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let locale = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
        let appearance = ModaAppearancePreference(defaults: defaults, appliesToApplication: false)
        let loginService = LoginItemController.Service(
            status: { .notRegistered },
            register: {},
            unregister: {},
            openSettings: {}
        )
        let loginController = LoginItemController(service: loginService, isAvailable: true)

        _ = ModaAppearanceRow(preference: appearance, locale: locale)
        _ = ModaLanguageRow(locale: locale)
        _ = ModaLoginItemRow(controller: loginController, locale: locale)
        _ = ModaSettingRow("No Icon Row") { Toggle("No Icon", isOn: .constant(true)) }
        _ = ModaSettingRow("Icon Row", "gear", detail: "Detail") { Text("Value") }
        _ = ModaSettingsDivider()
        _ = ModaSettingsDivider(hasIcon: true)
        _ = ModaSegmentedPicker("Sort", selection: .constant(1), options: [1, 2]) { "\($0)" }.body
        _ = ModaMenuPicker("Language", selection: .constant(1), options: [1, 2]) { "\($0)" }.body
        _ = ModaVisualEffectView(material: .sidebar, blendingMode: .behindWindow)
        _ = ModaInlineBanner(tone: .warning, message: "Permission needed", title: "Action Required", actionTitle: "Open", onAction: {}, onDismiss: {})
        _ = ModaEmptyState(symbol: "tray", title: "No Items", message: "Copied items will appear here.", actionTitle: "Learn More", onAction: {})
        _ = ModaToastView(message: "Copied to clipboard", tone: .success, actionTitle: "Undo", onAction: {})
        _ = ModaOnboardingFlow(
            productSuffix: "Shot",
            steps: [
                ModaOnboardingStep(id: "welcome", title: "Welcome", subtitle: "Fast capture", symbol: "camera"),
                ModaOnboardingStep(id: "done", title: "Ready"),
            ],
            currentStep: .constant(0),
            locale: locale,
            onSkip: {},
            onComplete: {}
        ) { _ in
            Text("Step body")
        }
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

    @Test("ModaDesignLocalization translates onboarding copy and KeyCap supports compact and highlighted variants")
    @MainActor
    func designLocalizationAndKeyCapVariants() {
        let suiteName = "ModaDesignLocTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let zh = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] })
        let en = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })

        for (key, expected) in ModaDesignLocalization.table.english {
            #expect(ModaDesignLocalization.localized(key, in: zh) == key)
            #expect(ModaDesignLocalization.localized(key, in: en) == expected)
            #expect(en.localized(key) == expected)
        }

        _ = KeyCap(text: "⌘")
        _ = KeyCap(text: "⇧", compact: true)
        _ = KeyCap(text: "⌥", compact: true, highlighted: true)
    }

    @Test("Shared settings pickers end flush with the row's trailing edge")
    @MainActor
    func settingsPickersAlignToTrailingEdge() throws {
        let suiteName = "ModaDesignRowTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preference = ModaAppearancePreference(defaults: defaults, appliesToApplication: false)

        for language in ["zh-Hans", "en-US"] {
            let locale = ModaLocale(defaults: defaults, preferredLanguages: { [language] })
            let rows = VStack(spacing: 0) {
                ModaAppearanceRow(preference: preference, locale: locale)
                ModaLanguageRow(locale: locale)
            }
            let host = NSHostingView(rootView: rows.frame(width: 500))
            host.frame = CGRect(x: 0, y: 0, width: 500, height: host.fittingSize.height)
            host.layoutSubtreeIfNeeded()

            // The controls are drawn by SwiftUI, so measure the rendered pixels instead of looking for AppKit views.
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = Double(bitmap.pixelsWide) / 500
            for row in 0..<2 {
                let lines = (row * bitmap.pixelsHigh / 2)..<((row + 1) * bitmap.pixelsHigh / 2)
                let trailing = (0..<bitmap.pixelsWide).last { x in lines.contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.02 } }
                let edge = Double(try #require(trailing) + 1) / scale
                #expect(abs(edge - 500) < 2, "\(language) row \(row) ends at \(edge)")
            }
        }
    }
}

private struct UncheckedNotificationNote: @unchecked Sendable {
    let note: Notification

    init(_ note: Notification) {
        self.note = note
    }
}

@MainActor
private final class MenuCaptureRecorder: @unchecked Sendable {
    let box: ModaDesignTests.MenuCaptureBox
    let selectTitle: String?

    init(box: ModaDesignTests.MenuCaptureBox, selectTitle: String?) {
        self.box = box
        self.selectTitle = selectTitle
    }

    func record(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        box.items = menu.items
            .filter { !$0.isSeparatorItem }
            .map { ($0.title, $0.state, $0.isEnabled) }
        if let selectTitle,
           let item = menu.items.first(where: { $0.title == selectTitle }),
           let target = item.target,
           let action = item.action {
            box.matched = (target, action, item)
        }
    }
}

@Suite("ModaDesignMultilingual")
struct ModaDesignMultilingualTests {
    @Test("ModaDesignLocalization has complete ja/hu translations and ModaLanguageRow respects supportedLanguages")
    @MainActor
    func designLocalizationCompleteness() {
        let english = ModaDesignLocalization.table.english
        for lang in [ModaLanguage.japanese, .hungarian] {
            let table = ModaDesignLocalization.table.translations[lang] ?? [:]
            for key in english.keys {
                #expect(table[key].map { !$0.isEmpty } == true, "Missing \(lang.rawValue) for '\(key)'")
            }
        }
        let suite = "ModaDesignL10n.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let locale = ModaLocale(
            defaults: defaults,
            preferredLanguages: { ["ja-JP"] },
            observeSystemLocaleChanges: false,
            supportedLanguages: ModaLanguage.allConcrete
        )
        #expect(ModaDesignLocalization.localized("更多 Moda 应用", in: locale) == "その他の Moda アプリ")
        _ = ModaLanguageRow(locale: locale, symbol: "globe").body
        locale.preference = .hungarian
        #expect(ModaDesignLocalization.localized("更多 Moda 应用", in: locale) == "További Moda appok")
        _ = ModaLanguageRow(locale: locale, symbol: "globe").body
    }
}
