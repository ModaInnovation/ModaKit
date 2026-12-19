# ModaKit

Shared SwiftUI design system, macOS app core, and Sparkle update infrastructure for Moda Innovation apps.

## Requirements

- macOS 15.0+
- Swift 6.0 toolchain (Swift 5 language mode)

## Products

| Target | Dependencies | Purpose |
| --- | --- | --- |
| `ModaDesign` | None | `ModaTheme` tokens, bundled `Outfit` font & `BrandName`, `ActionStyle`, `IconAction`, `KeyCap`, and standard settings shell (`ModaSettingsWindow`, `ModaSettingsSidebar`, `ModaSettingsContainer`, `ModaSettingsCard`, `ModaSettingsSection`, `ModaSettingRow`) |
| `ModaAppCore` | None | Single-instance launch & reopen forwarding (`AppLaunch`), `SMAppService` wrapper (`LoginItemController`), and live runtime localization (`ModaLocale`, `ModaLanguage`, `.appLocale()`, `tr`) |
| `ModaUpdate` | `ModaDesign`, `ModaAppCore`, Sparkle 2.11.0 | Unified Sparkle `UpdateCenter` state machine (with `updateBlocker` & `onEvent` hooks) and `ModaUpdateView` |

## Usage

Add `ModaKit` to your `Package.swift` and depend only on the products you need:

```swift
dependencies: [
    .package(url: "https://github.com/ModaInnovation/ModaKit.git", exact: "0.1.0"),
],
targets: [
    .executableTarget(
        name: "MyApp",
        dependencies: [
            .product(name: "ModaDesign", package: "ModaKit"),
            .product(name: "ModaAppCore", package: "ModaKit"),
            .product(name: "ModaUpdate", package: "ModaKit"),
        ]
    ),
]
```

## Development

```bash
swift test
```
