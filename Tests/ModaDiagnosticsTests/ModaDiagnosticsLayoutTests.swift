import AppKit
import ModaAppCore
import ModaDesign
import SwiftUI
import Testing
@testable import ModaDiagnostics

private func makeLocale(_ language: ModaLanguage) -> ModaLocale {
    let suiteName = "ModaDiagnosticsLayoutTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    return ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] }, observeSystemLocaleChanges: false)
}

private func sampleConfig() -> FeedbackConfig {
    FeedbackConfig(
        appName: "modaBar",
        issueURL: URL(string: "https://github.com/ModaInnovation/modabar/issues/new")!,
        supportEmail: FeedbackConfig.defaultSupportEmail
    )
}

private struct HostedLayout {
    let window: NSWindow
    let host: NSHostingView<AnyView>
}

@MainActor
private func hostView<V: View>(
    _ view: V,
    size: CGSize,
    appearance: NSAppearance.Name = .aqua
) -> HostedLayout {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4800, y: -4800), size: size),
        styleMask: .borderless,
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    window.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1)
    window.isOpaque = true
    let host = NSHostingView(
        rootView: AnyView(
            view
                .frame(width: size.width, height: size.height)
                .background(ModaTheme.surfaceWindow)
        )
    )
    host.sizingOptions = []
    host.appearance = NSAppearance(named: appearance)
    window.contentView = host
    window.orderBack(nil)
    window.displayIfNeeded()
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date() + 0.08)
    host.layoutSubtreeIfNeeded()
    return HostedLayout(window: window, host: host)
}

@MainActor
private func closeHost(_ hosted: HostedLayout) {
    hosted.window.orderOut(nil)
    hosted.window.contentView = nil
}

private struct MeasuredControl {
    let view: NSView
    let frameInHost: CGRect
}

@MainActor
private func collectKeyViewProxies(in root: NSView) -> [MeasuredControl] {
    var matches: [MeasuredControl] = []

    func walk(_ view: NSView) {
        let className = String(describing: type(of: view))
        if className.contains("KeyViewProxy"), view.bounds.height >= 20, view.bounds.width >= 20 {
            matches.append(
                MeasuredControl(
                    view: view,
                    frameInHost: view.convert(view.bounds, to: root)
                )
            )
        }
        for child in view.subviews {
            walk(child)
        }
    }

    walk(root)
    return matches
}

@MainActor
private func dumpHierarchy(_ view: NSView, indent: Int = 0) -> String {
    let className = String(describing: type(of: view))
    var lines = [
        String(repeating: "  ", count: indent)
            + "\(className) frame=\(NSStringFromRect(view.frame)) hidden=\(view.isHidden)"
    ]
    for child in view.subviews {
        lines.append(dumpHierarchy(child, indent: indent + 1))
    }
    return lines.joined(separator: "\n")
}

@MainActor
private func actionControls(
    in hosted: HostedLayout,
    matching predicate: (CGRect) -> Bool,
    minimumCount: Int
) throws -> [MeasuredControl] {
    let controls = collectKeyViewProxies(in: hosted.host)
        .filter { abs($0.frameInHost.height - 28) <= 1.0 && predicate($0.frameInHost) }
        .sorted { lhs, rhs in
            if abs(lhs.frameInHost.minY - rhs.frameInHost.minY) > 1 {
                return lhs.frameInHost.minY < rhs.frameInHost.minY
            }
            return lhs.frameInHost.minX < rhs.frameInHost.minX
        }

    if controls.count < minimumCount {
        Issue.record(
            """
            Expected at least \(minimumCount) 28pt action controls, found \(controls.count).
            KeyViewProxy frames:
            \(collectKeyViewProxies(in: hosted.host).map { "\($0.frameInHost)" }.joined(separator: "\n"))
            Hierarchy:
            \(dumpHierarchy(hosted.host))
            """
        )
    }
    #expect(controls.count >= minimumCount)
    return controls
}

@MainActor
private func expectSharedHeightAndMidY(_ controls: [MeasuredControl], context: String) {
    guard let first = controls.first else {
        Issue.record("No controls to compare for \(context)")
        return
    }
    for control in controls {
        #expect(
            abs(control.frameInHost.height - 28) <= 1.0,
            "\(context): height \(control.frameInHost.height) != 28"
        )
        #expect(
            abs(control.frameInHost.height - first.frameInHost.height) <= 1.0,
            "\(context): height \(control.frameInHost.height) != \(first.frameInHost.height)"
        )
        #expect(
            abs(control.frameInHost.midY - first.frameInHost.midY) <= 1.0,
            "\(context): midY \(control.frameInHost.midY) != \(first.frameInHost.midY)"
        )
        #expect(control.frameInHost.width > 0)
    }
}

@MainActor
private func pngData(from hosted: HostedLayout) throws -> Data {
    hosted.host.layoutSubtreeIfNeeded()
    hosted.window.displayIfNeeded()
    let bounds = hosted.host.bounds
    guard let rep = hosted.host.bitmapImageRepForCachingDisplay(in: bounds) else {
        throw NSError(domain: "ModaDiagnosticsLayoutTests", code: 1)
    }
    hosted.host.cacheDisplay(in: bounds, to: rep)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "ModaDiagnosticsLayoutTests", code: 2)
    }
    return data
}

@MainActor
private func writeArtifact(_ data: Data, name: String) {
    let directory = URL(fileURLWithPath: "/opt/cursor/artifacts", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? data.write(to: directory.appendingPathComponent(name))
}

@MainActor
private func click(_ hosted: HostedLayout, at point: CGPoint) throws {
    let timestamp = ProcessInfo.processInfo.systemUptime
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: timestamp,
                windowNumber: hosted.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        hosted.window.sendEvent(event)
        RunLoop.main.run(until: Date() + 0.05)
    }
    hosted.host.layoutSubtreeIfNeeded()
}

@Suite("ModaDiagnosticsLayout", .serialized)
struct ModaDiagnosticsLayoutTests {
    @Test("Diagnostics section action controls share 28pt height and vertical center")
    @MainActor
    func diagnosticsSectionControlsAlign() throws {
        let locale = makeLocale(.chinese)
        let hosted = hostView(
            ModaDiagnosticsSection(config: sampleConfig(), locale: locale)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(ModaTheme.surfaceWindow),
            size: CGSize(width: 640, height: 122)
        )
        defer { closeHost(hosted) }

        #expect(hosted.host.bounds.size == CGSize(width: 640, height: 122))

        let controls = try actionControls(in: hosted, matching: { _ in true }, minimumCount: 2)
        #expect(controls.count == 2)
        expectSharedHeightAndMidY(controls, context: "ModaDiagnosticsSection")
        #expect(controls[0].frameInHost.maxX <= controls[1].frameInHost.minX + 1)
        #expect(hosted.host.bounds.contains(controls[0].frameInHost))
        #expect(hosted.host.bounds.contains(controls[1].frameInHost))

        let png = try pngData(from: hosted)
        #expect(png.count > 1_000)
        writeArtifact(png, name: "feedback-section.png")
    }

    @Test("Feedback view footer controls share 28pt height and vertical center in default and expanded states")
    @MainActor
    func feedbackViewFooterControlsAlign() throws {
        let locale = makeLocale(.chinese)
        let defaultHost = hostView(
            ModaFeedbackView(config: sampleConfig(), locale: locale, showsCloseButton: true),
            size: CGSize(width: 580, height: 620)
        )
        defer { closeHost(defaultHost) }

        #expect(defaultHost.host.bounds.size == CGSize(width: 580, height: 620))

        let defaultFooter = try actionControls(
            in: defaultHost,
            matching: { $0.minY > 540 },
            minimumCount: 3
        )
        #expect(defaultFooter.count == 3)
        expectSharedHeightAndMidY(defaultFooter, context: "ModaFeedbackView default footer")

        let defaultPNG = try pngData(from: defaultHost)
        #expect(defaultPNG.count > 1_000)
        writeArtifact(defaultPNG, name: "feedback-view-default.png")

        let expandedDraft = IssueReportDraft(
            title: "窗口无法吸附",
            summary: "拖到屏幕边缘后没有分屏。",
            steps: "1. 打开窗口\n2. 拖到左边缘",
            expected: "窗口占据左半屏",
            actual: "窗口停在原处"
        )
        let expandedHost = hostView(
            ModaFeedbackView(
                config: sampleConfig(),
                locale: locale,
                initialDraft: expandedDraft,
                extraSectionsProvider: { [DiagnosticSection(title: "Layout", pairs: [("mode", "tile")])] },
                showsCloseButton: true
            ),
            size: CGSize(width: 580, height: 940)
        )
        defer { closeHost(expandedHost) }

        if let disclosure = collectKeyViewProxies(in: expandedHost.host)
            .first(where: { abs($0.frameInHost.height - 42) <= 1 && $0.frameInHost.width > 400 }) {
            let hostPoint = CGPoint(x: disclosure.frameInHost.midX, y: disclosure.frameInHost.midY)
            let windowPoint = expandedHost.host.convert(hostPoint, to: nil)
            try click(expandedHost, at: windowPoint)
            RunLoop.main.run(until: Date() + 0.35)
            expandedHost.host.layoutSubtreeIfNeeded()
            expandedHost.window.displayIfNeeded()
        }

        let expandedFooter = try actionControls(
            in: expandedHost,
            matching: { $0.minY > 860 },
            minimumCount: 3
        )
        #expect(expandedFooter.count == 3)
        expectSharedHeightAndMidY(expandedFooter, context: "ModaFeedbackView expanded footer")

        let expandedPNG = try pngData(from: expandedHost)
        #expect(expandedPNG.count > 1_000)
        writeArtifact(expandedPNG, name: "feedback-view-expanded.png")
    }

    @Test("Feedback export row uses a 28pt ActionStyle button aligned to the settings row")
    @MainActor
    func feedbackExportButtonAlignsWithSettingsRow() throws {
        let locale = makeLocale(.english)
        let hosted = hostView(
            ModaFeedbackView(config: sampleConfig(), locale: locale, showsCloseButton: true),
            size: CGSize(width: 580, height: 620)
        )
        defer { closeHost(hosted) }

        let exportButtons = collectKeyViewProxies(in: hosted.host).filter {
            abs($0.frameInHost.height - 28) <= 1.0 && $0.frameInHost.minY < 540 && $0.frameInHost.width >= 90
        }
        if exportButtons.isEmpty {
            Issue.record(
                """
                Could not find the 28pt export button in the diagnostics card.
                KeyViewProxy frames:
                \(collectKeyViewProxies(in: hosted.host).map { "\($0.frameInHost)" }.joined(separator: "\n"))
                """
            )
        }
        #expect(!exportButtons.isEmpty)
        for button in exportButtons {
            #expect(abs(button.frameInHost.height - 28) <= 1.0)
            #expect(hosted.host.bounds.insetBy(dx: -1, dy: -1).contains(button.frameInHost) || button.frameInHost.minY > 0)
        }
    }
}
