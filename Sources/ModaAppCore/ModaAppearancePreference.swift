import AppKit
import Foundation
import Observation
import SwiftUI

public enum ModaAppearanceMode: String, CaseIterable, Sendable, Hashable, Identifiable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: Self { self }

    public var nsAppearanceName: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    public var nsAppearance: NSAppearance? {
        nsAppearanceName.flatMap(NSAppearance.init(named:))
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    public func title(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .system: locale.localized("跟随系统")
        case .light: locale.localized("浅色")
        case .dark: locale.localized("深色")
        }
    }

    public func shortTitle(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .system: locale.localized("系统")
        case .light: locale.localized("浅色")
        case .dark: locale.localized("深色")
        }
    }
}

@Observable
@MainActor
public final class ModaAppearancePreference {
    public typealias AppearanceMode = ModaAppearanceMode

    public static let shared = ModaAppearancePreference()
    public nonisolated static let defaultsKey = "appAppearance"
    public nonisolated static let changedNotification = Notification.Name("ModaKit.appearanceChanged")

    private let defaults: UserDefaults
    private let defaultsKey: String
    private let appliesToApplication: Bool
    private let applyHandler: (NSAppearance?) -> Void

    public var mode: AppearanceMode {
        didSet {
            guard oldValue != mode else { return }
            defaults.set(mode.rawValue, forKey: defaultsKey)
            if appliesToApplication {
                applyToApplication()
            }
            NotificationCenter.default.post(name: Self.changedNotification, object: self)
        }
    }

    public var nsAppearance: NSAppearance? {
        mode.nsAppearance
    }

    public var colorScheme: ColorScheme? {
        mode.colorScheme
    }

    public init(
        defaults: UserDefaults = .standard,
        defaultsKey: String = ModaAppearancePreference.defaultsKey,
        appliesToApplication: Bool = true,
        applyHandler: ((NSAppearance?) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        self.appliesToApplication = appliesToApplication
        self.applyHandler = applyHandler ?? { appearance in
            NSApp?.appearance = appearance
        }
        let saved = AppearanceMode(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .system
        self.mode = saved
    }

    public func applyToApplication() {
        applyHandler(nsAppearance)
    }
}

private struct ModaAppearanceModifier: ViewModifier {
    @Environment(\.colorScheme) private var inheritedScheme
    let preference: ModaAppearancePreference

    func body(content: Content) -> some View {
        // AppKit owns the window appearance. Clearing a second, presentation-level
        // override can leave SwiftUI drawing the previous scheme until the next event.
        content.environment(\.colorScheme, preference.colorScheme ?? inheritedScheme)
    }
}

public extension View {
    @MainActor
    func modaAppearance(_ preference: ModaAppearancePreference) -> some View {
        modifier(ModaAppearanceModifier(preference: preference))
    }

    @MainActor
    func modaAppearance() -> some View {
        modifier(ModaAppearanceModifier(preference: .shared))
    }
}
