import AppKit
import CoreGraphics
import Foundation
import ModaAppCore

public struct DiagnosticDisplayInfo: Codable, Equatable, Sendable, Hashable {
    public let label: String
    public let isBuiltIn: Bool
    public let width: Int
    public let height: Int
    public let visibleWidth: Int
    public let visibleHeight: Int
    public let scaleFactor: Double
    public let hasNotch: Bool

    public init(
        label: String,
        isBuiltIn: Bool,
        width: Int,
        height: Int,
        visibleWidth: Int,
        visibleHeight: Int,
        scaleFactor: Double,
        hasNotch: Bool = false
    ) {
        self.label = label
        self.isBuiltIn = isBuiltIn
        self.width = width
        self.height = height
        self.visibleWidth = visibleWidth
        self.visibleHeight = visibleHeight
        self.scaleFactor = scaleFactor
        self.hasNotch = hasNotch
    }
}

public struct DiagnosticEnvironment: Codable, Equatable, Sendable {
    public let generatedAt: String
    public let appName: String
    public let appVersion: String
    public let appBuild: String
    public let bundleIdentifier: String
    public let architecture: String
    public let inApplications: Bool
    public let osVersion: String
    public let languagePreference: String
    public let resolvedLanguage: String
    public let displayCount: Int
    public let displays: [DiagnosticDisplayInfo]

    public init(
        generatedAt: String,
        appName: String,
        appVersion: String,
        appBuild: String,
        bundleIdentifier: String,
        architecture: String,
        inApplications: Bool,
        osVersion: String,
        languagePreference: String,
        resolvedLanguage: String,
        displays: [DiagnosticDisplayInfo],
        homeDirectory: String = NSHomeDirectory()
    ) {
        self.generatedAt = DiagnosticRedactor.sanitizeValue(generatedAt, maxLength: 64, home: homeDirectory)
        self.appName = DiagnosticRedactor.sanitizeValue(appName, maxLength: 64, home: homeDirectory)
        self.appVersion = DiagnosticRedactor.sanitizeValue(appVersion, maxLength: 32, home: homeDirectory)
        self.appBuild = DiagnosticRedactor.sanitizeValue(appBuild, maxLength: 32, home: homeDirectory)
        self.bundleIdentifier = DiagnosticRedactor.sanitizeValue(bundleIdentifier, maxLength: 128, home: homeDirectory)
        self.architecture = DiagnosticRedactor.sanitizeValue(architecture, maxLength: 32, home: homeDirectory)
        self.inApplications = inApplications
        self.osVersion = DiagnosticRedactor.sanitizeValue(osVersion, maxLength: 96, home: homeDirectory)
        self.languagePreference = DiagnosticRedactor.sanitizeValue(languagePreference, maxLength: 32, home: homeDirectory)
        self.resolvedLanguage = DiagnosticRedactor.sanitizeValue(resolvedLanguage, maxLength: 32, home: homeDirectory)
        self.displays = displays.map { display in
            DiagnosticDisplayInfo(
                label: DiagnosticRedactor.sanitizeValue(display.label, maxLength: 32, home: homeDirectory),
                isBuiltIn: display.isBuiltIn,
                width: display.width,
                height: display.height,
                visibleWidth: display.visibleWidth,
                visibleHeight: display.visibleHeight,
                scaleFactor: display.scaleFactor,
                hasNotch: display.hasNotch
            )
        }
        self.displayCount = self.displays.count
    }

    public static func current(
        bundle: Bundle = .main,
        appName: String? = nil,
        locale: ModaLocale = .shared,
        displays: [DiagnosticDisplayInfo]? = nil,
        now: Date = Date(),
        homeDirectory: String = NSHomeDirectory()
    ) -> DiagnosticEnvironment {
        let info = bundle.infoDictionary
        let resolvedName = DiagnosticCenter.resolvedAppName(bundle: bundle, appName: appName)
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "dev"
        let build = (info?["CFBundleVersion"] as? String) ?? "0"
        let bundleID = bundle.bundleIdentifier ?? "unknown"

        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif

        let collectedDisplays = displays ?? collectDisplays()

        return DiagnosticEnvironment(
            generatedAt: DiagnosticCenter.isoString(now),
            appName: resolvedName,
            appVersion: version,
            appBuild: build,
            bundleIdentifier: bundleID,
            architecture: arch,
            inApplications: DiagnosticRedactor.isInApplications(bundle.bundleURL, home: homeDirectory),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            languagePreference: locale.preference.rawValue,
            resolvedLanguage: locale.language.rawValue,
            displays: collectedDisplays,
            homeDirectory: homeDirectory
        )
    }

    public func sanitized(home: String = NSHomeDirectory()) -> DiagnosticEnvironment {
        DiagnosticEnvironment(
            generatedAt: generatedAt,
            appName: appName,
            appVersion: appVersion,
            appBuild: appBuild,
            bundleIdentifier: bundleIdentifier,
            architecture: architecture,
            inApplications: inApplications,
            osVersion: osVersion,
            languagePreference: languagePreference,
            resolvedLanguage: resolvedLanguage,
            displays: displays,
            homeDirectory: home
        )
    }

    public func markdownSummary() -> String {
        var lines: [String] = [
            "- App: \(appName) \(appVersion) (build \(appBuild), \(architecture), inApplications=\(inApplications))",
            "- Bundle ID: \(bundleIdentifier)",
            "- macOS: \(osVersion)",
            "- Language: preference=\(languagePreference), resolved=\(resolvedLanguage)",
            "- Displays (\(displayCount)):",
        ]
        if displays.isEmpty {
            lines.append("  - none")
        } else {
            for display in displays {
                let scaleText = display.scaleFactor.truncatingRemainder(dividingBy: 1) == 0
                    ? "\(Int(display.scaleFactor))x"
                    : String(format: "%.2gx", display.scaleFactor)
                lines.append(
                    "  - \(display.label): \(display.width)x\(display.height) @\(scaleText) (visible \(display.visibleWidth)x\(display.visibleHeight), notch=\(display.hasNotch))"
                )
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func collectDisplays() -> [DiagnosticDisplayInfo] {
        if Thread.isMainThread {
            return collectDisplaysFromNSScreen()
        }
        return collectDisplaysFromCoreGraphics()
    }

    /// A point-in-time view of the app's own windows. Occlusion is AppKit's coarse
    /// visibility flag. Display labels use the same enumeration as the environment.
    @MainActor
    public static func windowFields(for panel: NSWindow?, prompt: NSWindow? = nil) -> [String: String] {
        let modal = NSApp?.modalWindow
        let sheet = panel?.attachedSheet
        let focus: String
        if modal != nil { focus = "modal" }
        else if sheet != nil { focus = "sheet" }
        else if panel?.isKeyWindow == true { focus = "panel" }
        else if NSApp?.keyWindow == nil { focus = "none" }
        else { focus = "other" }

        let displays = labeledScreens()
        var fields = [
            "focus": focus,
            "appActive": String(NSApp?.isActive == true),
            "displayCount": String(displays.count)
        ]
        func describe(_ window: NSWindow, prefix: String) {
            fields[prefix + "Level"] = String(window.level.rawValue)
            fields[prefix + "Visible"] = String(window.isVisible)
            fields[prefix + "Occluded"] = String(window.isVisible && !window.occlusionState.contains(.visible))
            fields[prefix + "Key"] = String(window.isKeyWindow)
            fields[prefix + "Display"] = displays.first { $0.screen == window.screen }?.label
        }
        if let panel {
            describe(panel, prefix: "panel")
            fields["mouseEnabled"] = String(!panel.ignoresMouseEvents)
        }
        if let prompt = prompt ?? sheet ?? modal {
            describe(prompt, prefix: "prompt")
            fields["promptMouseEnabled"] = String(!prompt.ignoresMouseEvents)
            if let parentScreen = panel?.screen, let promptScreen = prompt.screen {
                fields["sameDisplay"] = String(parentScreen == promptScreen)
            }
        }
        return fields
    }

    private static func labeledScreens() -> [(screen: NSScreen, label: String, builtIn: Bool)] {
        var externalIndex = 0
        return NSScreen.screens.map { screen in
            let screenNumber = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value
            let builtIn = screenNumber.map { CGDisplayIsBuiltin($0) != 0 } ?? false
            if !builtIn { externalIndex += 1 }
            return (screen, DiagnosticRedactor.displayLabel(builtIn: builtIn, externalIndex: externalIndex), builtIn)
        }
    }

    private static func collectDisplaysFromNSScreen() -> [DiagnosticDisplayInfo] {
        labeledScreens().map { screen, label, builtIn in
            let hasNotch = screen.auxiliaryTopLeftArea != nil
            return DiagnosticDisplayInfo(
                label: label,
                isBuiltIn: builtIn,
                width: Int(screen.frame.width.rounded()),
                height: Int(screen.frame.height.rounded()),
                visibleWidth: Int(screen.visibleFrame.width.rounded()),
                visibleHeight: Int(screen.visibleFrame.height.rounded()),
                scaleFactor: Double(screen.backingScaleFactor),
                hasNotch: hasNotch
            )
        }
    }

    private static func collectDisplaysFromCoreGraphics() -> [DiagnosticDisplayInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displayIDs, &count) == .success else {
            return []
        }
        var externalIndex = 0
        return displayIDs.prefix(Int(count)).map { displayID in
            let builtIn = CGDisplayIsBuiltin(displayID) != 0
            if !builtIn { externalIndex += 1 }
            let bounds = CGDisplayBounds(displayID)
            let scale: Double
            if let mode = CGDisplayCopyDisplayMode(displayID), mode.width > 0 {
                scale = max(1.0, Double(mode.pixelWidth) / Double(mode.width))
            } else {
                scale = 1.0
            }
            return DiagnosticDisplayInfo(
                label: DiagnosticRedactor.displayLabel(builtIn: builtIn, externalIndex: externalIndex),
                isBuiltIn: builtIn,
                width: Int(bounds.width.rounded()),
                height: Int(bounds.height.rounded()),
                visibleWidth: Int(bounds.width.rounded()),
                visibleHeight: Int(bounds.height.rounded()),
                scaleFactor: scale,
                hasNotch: false
            )
        }
    }
}
