import Foundation
import ModaAppCore
import Testing
@testable import ModaPermissions

private func makeLocale(_ language: ModaLanguage) -> ModaLocale {
    let suiteName = "ModaPermissionsTests.locale.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(language.rawValue, forKey: ModaLocale.defaultsKey)
    return ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] })
}

@Suite("ModaPermissions")
struct ModaPermissionsTests {
    @Test("Resolves AccessPane across macOS 15, 26, 27.0, and 27.3+ with localized titles and URLs")
    func accessPaneVersionResolutionAndLocalization() {
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)

        #expect(AccessPane.resolve(major: 15, minor: 4) == .accessibility)
        #expect(AccessPane.resolve(major: 26, minor: 2) == .accessibility)
        #expect(AccessPane.resolve(major: 27, minor: 0) == .deviceControl)
        #expect(AccessPane.resolve(major: 27, minor: 2) == .deviceControl)
        #expect(AccessPane.resolve(major: 27, minor: 3) == .protection)
        #expect(AccessPane.resolve(major: 28, minor: 0) == .protection)

        let version273 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        #expect(AccessPane.resolve(for: version273) == .protection)

        #expect(AccessPane.accessibility.title(in: zh) == "辅助功能")
        #expect(AccessPane.accessibility.title(in: en) == "Accessibility")
        #expect(AccessPane.deviceControl.title(in: zh) == "设备控制和数据访问")
        #expect(AccessPane.deviceControl.title(in: en) == "Device Control & Data Access")
        #expect(AccessPane.protection.title(in: zh) == "系统与 App 保护覆盖")
        #expect(AccessPane.protection.title(in: en) == "System & App Protection Overrides")

        #expect(AccessPane.protection.shortPath(in: zh) == "隐私与安全性 → 系统与 App 保护覆盖")
        #expect(AccessPane.protection.fullPath(in: en) == "System Settings → Privacy & Security → System & App Protection Overrides")

        for pane in AccessPane.allCases {
            #expect(pane.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }

        // Steps include removal step only for `.limited` on macOS 27.3+ `.protection`.
        #expect(AccessPane.accessibility.steps(for: .basic, appName: "modaBar", locale: zh).count == 2)
        #expect(AccessPane.protection.steps(for: .basic, appName: "modaBar", locale: en).count == 3)
        let limitedSteps = AccessPane.protection.steps(for: .limited, appName: "modaBar", locale: en)
        #expect(limitedSteps.count == 4)
        #expect(limitedSteps[0].contains("modaBar"))
    }

    @Test("Maps 3-state AccessibilityAccess and handles per-app checks and dlsym fallback safely")
    func accessibilityAccessResolutionAndFallback() {
        #expect(AccessibilityAccess.resolve(trusted: false, allApps: nil) == .basic)
        #expect(AccessibilityAccess.resolve(trusted: true, allApps: nil) == .full)
        #expect(AccessibilityAccess.resolve(trusted: false, allApps: false) == .basic)
        #expect(AccessibilityAccess.resolve(trusted: true, allApps: false) == .limited)
        #expect(AccessibilityAccess.resolve(trusted: true, allApps: true) == .full)
        #expect(AccessibilityAccess.resolve(trusted: false, allApps: true) == .full)

        // When runtime dlsym returns nil on 27.3+, fallback preserves trusted state rather than falsely degrading.
        let fallbackFull = AccessibilityAccess.resolveCurrent(
            isTrusted: { true },
            supportsPerAppTrust: true,
            checkAllApplications: { nil }
        )
        #expect(fallbackFull == .full)

        let perAppLimited = AccessibilityAccess.resolveCurrent(
            isTrusted: { true },
            supportsPerAppTrust: true,
            checkAllApplications: { false }
        )
        #expect(perAppLimited == .limited)

        // Per-bundle permission checks.
        #expect(!AccessibilityAccess.permits("com.apple.Safari", given: .basic, targetChecker: { _ in true }))
        #expect(AccessibilityAccess.permits("com.apple.Safari", given: .full, targetChecker: { _ in false }))
        #expect(AccessibilityAccess.permits("com.apple.Safari", given: .limited, targetChecker: { $0 == "com.apple.Safari" }))
        #expect(!AccessibilityAccess.permits("com.apple.Finder", given: .limited, targetChecker: { $0 == "com.apple.Safari" }))
        #expect(!AccessibilityAccess.permits(nil, given: .limited, targetChecker: { _ in true }))
        #expect(!AccessibilityAccess.permits("", given: .limited, targetChecker: { _ in true }))
        #expect(!AccessibilityAccess.permits("com.apple.Safari", given: .limited, targetChecker: { _ in nil }))

        // Runtime symbol loader safely returns nil for missing symbol.
        #expect(AccessibilityAccess.loadRuntimeCFStringSymbol("kModaNonExistentAXSymbolForTest") == nil)
    }

    @Test("ScreenCaptureAccess opens Privacy_ScreenCapture only when denied")
    @MainActor
    func screenCaptureAccessBehavior() {
        #expect(
            ScreenCaptureAccess.settingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )

        var opened: [URL] = []
        let alreadyGranted = ScreenCaptureAccess.requestOrOpenSettings(
            preflight: { true },
            request: { false },
            opener: { opened.append($0); return true }
        )
        #expect(alreadyGranted)
        #expect(opened.isEmpty)

        let denied = ScreenCaptureAccess.requestOrOpenSettings(
            preflight: { false },
            request: { false },
            opener: { opened.append($0); return true }
        )
        #expect(!denied)
        #expect(opened == [ScreenCaptureAccess.settingsURL])

        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)
        #expect(ScreenCaptureAccess.guidance(appName: "modaShot", locale: zh).contains("屏幕与系统音频录制"))
        #expect(ScreenCaptureAccess.guidance(appName: "modaShot", locale: en).contains("Screen & System Audio Recording"))
    }

    @Test("PostEventAccess tries accessibility, input monitoring, and privacy root fallback URLs")
    @MainActor
    func postEventAccessFallbackChain() {
        let urls = PostEventAccess.settingsURLs(for: .protection)
        #expect(urls == [
            PostEventAccess.accessibilitySettingsURL,
            PostEventAccess.inputMonitoringSettingsURL,
            PostEventAccess.privacyRootSettingsURL,
        ])

        // Falls back to Input Monitoring when first URL fails.
        var attempted: [URL] = []
        let openedSecond = PostEventAccess.openSettings(pane: .protection) { url in
            attempted.append(url)
            return url == PostEventAccess.inputMonitoringSettingsURL
        }
        #expect(openedSecond)
        #expect(attempted == [
            PostEventAccess.accessibilitySettingsURL,
            PostEventAccess.inputMonitoringSettingsURL,
        ])

        // Returns false safely if all URLs fail.
        var allAttempted: [URL] = []
        let allFailed = PostEventAccess.openSettings(pane: .accessibility) { url in
            allAttempted.append(url)
            return false
        }
        #expect(!allFailed)
        #expect(allAttempted.count == 3)

        // requestOrOpenSettings opens fallback when request still denied.
        var openedAfterRequest: [URL] = []
        let granted = PostEventAccess.requestOrOpenSettings(
            pane: .protection,
            preflight: { false },
            request: { false },
            opener: { openedAfterRequest.append($0); return true }
        )
        #expect(!granted)
        #expect(openedAfterRequest == [PostEventAccess.accessibilitySettingsURL])

        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)
        #expect(PostEventAccess.guidance(appName: "modaPaste", pane: .protection, locale: zh).contains("系统与 App 保护覆盖"))
        #expect(PostEventAccess.guidance(appName: "modaPaste", pane: .protection, locale: en).contains("Input Monitoring"))
    }

    @Test("ModaPermissionStatus maps Bool and AccessibilityAccess to localized labels")
    func permissionStatusMapping() {
        let zh = makeLocale(.chinese)
        let en = makeLocale(.english)

        #expect(ModaPermissionStatus(granted: true) == .granted)
        #expect(ModaPermissionStatus(granted: false) == .notGranted)
        #expect(ModaPermissionStatus(accessibility: .full) == .granted)
        #expect(ModaPermissionStatus(accessibility: .limited) == .limited)
        #expect(ModaPermissionStatus(accessibility: .basic) == .notGranted)

        #expect(ModaPermissionStatus.granted.defaultLabel(in: zh) == "已允许")
        #expect(ModaPermissionStatus.granted.defaultLabel(in: en) == "Allowed")
        #expect(ModaPermissionStatus.limited.defaultLabel(in: zh) == "仅部分 App")
        #expect(ModaPermissionStatus.limited.defaultLabel(in: en) == "Selected apps")
        #expect(ModaPermissionStatus.notGranted.defaultLabel(in: zh) == "需要授权")
        #expect(ModaPermissionStatus.notGranted.defaultLabel(in: en) == "Access needed")
    }
}
