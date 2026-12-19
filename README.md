# ModaKit

Shared SwiftUI design system, macOS app core, global hotkeys, system permissions, privacy-first diagnostics/feedback, and Sparkle update infrastructure for Moda Innovation apps.

## Requirements

- macOS 15.0+
- Swift 6.0 toolchain (Swift 5 language mode)

## Products

| Target | Dependencies | Purpose |
| --- | --- | --- |
| `ModaDesign` | None | `ModaTheme` tokens, bundled `Outfit` font & `BrandName`, `ActionStyle`, `IconAction`, `KeyCap`, and standard settings shell (`ModaSettingsWindow`, `ModaSettingsSidebar`, `ModaSettingsContainer`, `ModaSettingsCard`, `ModaSettingsSection`, `ModaSettingRow`) |
| `ModaAppCore` | None | Single-instance launch & reopen forwarding (`AppLaunch`), `SMAppService` wrapper (`LoginItemController`), and live runtime localization (`ModaLocale`, `ModaLanguage`, `.appLocale()`, `tr`) |
| `ModaUpdate` | `ModaDesign`, `ModaAppCore`, Sparkle 2.11.0 | Unified Sparkle `UpdateCenter` state machine (with `updateBlocker` & `onEvent` hooks) and `ModaUpdateView` |
| `ModaHotKey` | `ModaDesign`, `ModaAppCore` | Carbon global shortcut engine (`HotKeyCenter<Action>`), legacy-compatible `KeyCombo` JSON model, `CopySymbolicHotKeys` & editing-shortcut validation (`HotKeyValidationPolicy`), and `ShortcutRecorder` / `ModaHotKeyRow` |
| `ModaPermissions` | `ModaDesign`, `ModaAppCore` | 3-state `AccessibilityAccess` with macOS 27.3 `dlsym` per-app trust & versioned `AccessPane`, `ScreenCaptureAccess`, `PostEventAccess` with fallback deep links, and `ModaPermissionRow` / `ModaAccessGuideCard` |
| `ModaDiagnostics` | `ModaDesign`, `ModaAppCore` | Privacy-redacted ring & rolling JSONL logger (`DiagnosticRedactor`, `DiagnosticCenter`), `DiagnosticEnvironment`, extensible ZIP bundle export (`DiagnosticBundleExporter`), URL-length-protected issue reporting (`IssueReportBuilder`, `FeedbackConfig`), and `ModaDiagnosticsSection` / `ModaFeedbackView` |

## Usage

Add `ModaKit` to your `Package.swift` and depend only on the products you need:

```swift
dependencies: [
    .package(url: "https://github.com/ModaInnovation/ModaKit.git", from: "0.3.0"),
],
targets: [
    .executableTarget(
        name: "MyApp",
        dependencies: [
            .product(name: "ModaDesign", package: "ModaKit"),
            .product(name: "ModaAppCore", package: "ModaKit"),
            .product(name: "ModaUpdate", package: "ModaKit"),
            .product(name: "ModaHotKey", package: "ModaKit"),
            .product(name: "ModaPermissions", package: "ModaKit"),
            .product(name: "ModaDiagnostics", package: "ModaKit"),
        ]
    ),
]
```

### `ModaHotKey`

```swift
import Carbon.HIToolbox
import ModaHotKey

enum AppShortcut: String, CaseIterable, HotKeyAction {
    case togglePanel

    var title: String { "Toggle Panel" }
    var defaultCombo: KeyCombo? {
        KeyCombo(code: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey), name: "V")
    }
}

let center = HotKeyCenter<AppShortcut>(storageKey: "shortcuts")
center.perform = { action in /* handle action */ }
center.start()

// In SwiftUI settings:
ModaHotKeyRow(action: .togglePanel, symbol: "keyboard", center: center)
```

### `ModaPermissions`

```swift
import ModaPermissions

let access = AccessibilityAccess.current()
let pane = AccessPane.current // macOS <27: Accessibility, 27.0: Device Control, 27.3+: Protection Overrides

ModaPermissionRow(
    "Accessibility",
    status: ModaPermissionStatus(accessibility: access),
    onAction: { AccessibilityAccess.openSettings() },
    onRefresh: { /* refresh state */ }
)
```

### `ModaDiagnostics`

```swift
import ModaDiagnostics
import ModaUpdate

let diagnostics = DiagnosticCenter.shared
diagnostics.info(category: "app", event: "launched")

// Forward ModaUpdate events directly without coupling ModaDiagnostics to Sparkle:
UpdateCenter.shared.onEvent = diagnostics.updateEventHandler()

let feedbackConfig = FeedbackConfig(
    appName: "modaBar",
    issueURL: URL(string: "https://github.com/ModaInnovation/modabar/issues/new")!,
    supportEmail: FeedbackConfig.defaultSupportEmail,
    defaultLabels: ["triage"]
)

// In SwiftUI settings:
ModaDiagnosticsSection(
    config: feedbackConfig,
    center: diagnostics,
    extraSectionsProvider: {
        [
            DiagnosticSection(
                title: "App Context",
                pairs: [("mode", "automatic"), ("itemCount", "12")]
            )
        ]
    },
    extraAttachmentsProvider: {
        [DiagnosticAttachment.text(fileName: "state.txt", content: "state=ok")]
    }
)
```

## Development

```bash
swift test
```
