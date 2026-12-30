# ModaKit

Shared SwiftUI design system, macOS app core, global hotkeys, system permissions, privacy-first diagnostics/feedback, and Sparkle update infrastructure for Moda Innovation apps.

## Requirements

- macOS 15.0+
- Swift 6.0 toolchain (Swift 5 language mode; complete `StrictConcurrency` checking is enabled on every target)

## Products

| Target | Dependencies | Purpose |
| --- | --- | --- |
| `ModaDesign` | `ModaAppCore` | `ModaTheme` tokens, bundled `Outfit` font & `BrandName`, `ActionStyle`, `IconAction`, `KeyCap`, and standard settings shell (`ModaSettingsWindow`, `ModaSettingsSidebar`, `ModaSettingsContainer`, `ModaSettingsCard`, `ModaSettingsSection`, `ModaSettingRow`) |
| `ModaAppCore` | None | Single-instance launch & reopen forwarding (`AppLaunch`), `SMAppService` wrapper (`LoginItemController`), and live runtime localization (`ModaLocale`, `ModaLanguage`, `.appLocale()`, `tr`) |
| `ModaUpdate` | `ModaDesign`, `ModaAppCore`, Sparkle 2.11.0 | Unified Sparkle `UpdateCenter` state machine (with `updateBlocker` & `onEvent` hooks) and `ModaUpdateView` |
| `ModaHotKey` | `ModaDesign`, `ModaAppCore` | Carbon global shortcut engine (`HotKeyCenter<Action>`), legacy-compatible `KeyCombo` JSON model, `CopySymbolicHotKeys` & editing-shortcut validation (`HotKeyValidationPolicy`), and `ShortcutRecorder` / `ModaHotKeyRow` |
| `ModaPermissions` | `ModaDesign`, `ModaAppCore` | 3-state `AccessibilityAccess` with macOS 27.3 `dlsym` per-app trust & versioned `AccessPane`, `ScreenCaptureAccess`, `PostEventAccess` with fallback deep links, and `ModaPermissionRow` / `ModaAccessGuideCard` |
| `ModaDiagnostics` | `ModaDesign`, `ModaAppCore`, internal `CModaDiagnostics` | Privacy-redacted ring & rolling JSONL logger (`DiagnosticRedactor`, `DiagnosticCenter`), opt-in `DiagnosticSession` and `DiagnosticRun`, `DiagnosticEnvironment`, extensible ZIP bundle export (`DiagnosticBundleExporter`), URL-length-protected issue reporting (`IssueReportBuilder`, `FeedbackConfig`), and `ModaDiagnosticsSection` / `ModaFeedbackView` |
| `ModaHub` | `ModaAppCore` | Shared Moda Release Protocol v1 models, signed product index verification and caching, installed product discovery, Sparkle appcast compatibility mapping, and the process-safe update operation lock used by Hub and Sparkle |

## Usage

Add `ModaKit` to your `Package.swift` and depend only on the products you need:

```swift
dependencies: [
    .package(url: "https://github.com/ModaInnovation/ModaKit.git", from: "0.8.0"),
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
            .product(name: "ModaHub", package: "ModaKit"),
        ]
    ),
]
```

### `ModaHub` shared SDK

`ModaHub` carries the reusable boundary for the future standalone Moda Hub app. The `ProductDescriptor`,
`Installation`, `ReleaseManifest`, `Artifact`, `UpdateOperation`, `HistoryEvent`, and
`EntitlementSnapshot` models carry `schemaVersion` and use the Moda Release Protocol v1 policy.
Same-major minor versions remain forward-compatible when new fields are additive. A new major version
is rejected before it reaches the catalog.

`ProductIndexStore` accepts an injected `ProductIndexSource`, verifies the Ed25519 signature against an
explicit trusted-key set, enforces the signed monotonic `sequence`, persists the accepted sequence with
an independent atomic cache sidecar, and verifies the cache again during offline fallback. A verified
document sequence remains the replay floor even when mutable cache metadata is inconsistent. `generatedAt`, cache TTL, and an
explicit offline policy govern stale fallback. A refreshed signed index can add products to the catalog
without a Hub binary update. `InstalledProductDiscoverer` resolves identity from `CFBundleIdentifier`
and retains the application path, version, build, architecture, code-signature status, and notarization
status. The current product state can therefore be represented explicitly as `arm64`, `selfSigned`, and
`unnotarized`. Notarization uses the `spctl` exit status and structured `source` field, distinguishing
`notarized`, `unnotarized`, `rejected`, `toolUnavailable`, and `unknown`.
An existing cache with a missing, unreadable, malformed, or mismatched replay-floor sidecar fails closed.
Only a cache-free and sidecar-free installation may bootstrap its first signed index, and the sidecar
must be atomically persisted before the network result is reported as accepted.

The existing Sparkle appcast remains an update transport. `SparkleAppcastManifestAdapter` exposes a
compatibility mapping into a partial `ReleaseManifest` and does not treat an appcast as the complete
Moda Release Protocol document. `ModaUpdateOperationLock` provides a shared process-safe lock and a
unique `updateOwner` for future Hub installation orchestration.

The Moda Hub application shell, catalog UI, final logo, and App icon belong in the independent
`modahub` repository. This package deliberately contains no Hub application target or release assets.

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

#### Opt-in runtime diagnostics (0.8.0)

On the main actor, retain `DiagnosticRun(center: diagnostics)` after claiming the app instance.
Call `run?.finish()` from `applicationWillTerminate`. A small owner-only marker tracks the
process ID and start/end times. An unfinished run can also mean force quit or power loss.
Only a matching fatal macOS IPS report produces `previous_crash`. The utility task checks
up to four recent same-executable reports (2 MiB each) in the user's DiagnosticReports
directory and verifies the bundle, process ID and launch time. Reports may be absent,
inaccessible or delayed. Only the exception, signal, launch time and up to 12 frame
summaries enter the log.

```swift
// Keep one random ID across a pause and resume. Retain the session only while active.
let interactionID = UUID()
let trace = DiagnosticSession(center: diagnostics, category: "editor", id: interactionID)
let start = DispatchTime.now()
trace.record("opening")
// After presenting the app's own windows, on the main actor
let fields = DiagnosticEnvironment.windowFields(for: window, prompt: prompt)
trace.record("ready", fields: fields, since: start)
trace.stop()
```

Use fixed event names, counts, flags and enum cases. Window fields use AppKit focus,
level, coarse occlusion and anonymous display labels. `trace.recentEntries(limit:)`
filters the existing ring by category and trace ID. The rolling log travels in the
user-initiated ZIP export.

An active session samples process footprint and CPU once per second and on stop.
Peak CPU is the largest interval average (100% per core). One outstanding main-queue
probe records a warning after three seconds, the last five event names and the reply
latency on recovery. A delayed queue can have several causes. The background sampler
attempts up to 24 main-thread frames without suspending the thread. Missing frame
pointers or a racing unwind can shorten the sample. To locate a frame, match its
eight-character build prefix against `dwarfdump --uuid` and add its hexadecimal offset
to the image's `__TEXT` base for symbolication with the matching binary and dSYM.

## Development

```bash
swift test
```
