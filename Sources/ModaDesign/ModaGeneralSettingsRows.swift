import ModaAppCore
import SwiftUI

public struct ModaAppearanceRow: View {
    public let preference: ModaAppearancePreference
    public let locale: ModaLocale
    public let symbol: String?
    public let detail: String?

    @MainActor
    public init(
        preference: ModaAppearancePreference? = nil,
        locale: ModaLocale = .shared,
        symbol: String? = nil,
        detail: String? = nil
    ) {
        self.preference = preference ?? .shared
        self.locale = locale
        self.symbol = symbol
        self.detail = detail
    }

    public var body: some View {
        let selection = Binding<ModaAppearanceMode>(
            get: { preference.mode },
            set: { preference.mode = $0 }
        )

        ModaSettingRow(locale.localized("外观"), symbol, detail: detail) {
            ModaSegmentedPicker(
                locale.localized("外观"),
                selection: selection,
                options: ModaAppearanceMode.allCases,
                label: { $0.shortTitle(in: locale) },
                accessibilityLabel: { $0.title(in: locale) }
            )
        }
    }
}

public struct ModaLanguageRow: View {
    public let locale: ModaLocale
    public let languages: [ModaLanguage]?
    public let symbol: String?
    public let detail: String?

    public init(
        locale: ModaLocale = .shared,
        languages: [ModaLanguage]? = nil,
        symbol: String? = nil,
        detail: String? = nil
    ) {
        self.locale = locale
        self.languages = languages
        self.symbol = symbol
        self.detail = detail
    }

    public var body: some View {
        let selection = Binding<ModaLanguage>(
            get: { locale.preference },
            set: { locale.preference = $0 }
        )

        ModaSettingRow(locale.localized("语言"), symbol, detail: detail) {
            ModaMenuPicker(
                locale.localized("语言"),
                selection: selection,
                options: languages ?? locale.pickerOptions
            ) { language in
                switch language {
                case .system: locale.localized("跟随系统")
                default: language.nativeDisplayName
                }
            }
        }
    }
}

public struct ModaLoginItemRow: View {
    @ObservedObject public var controller: LoginItemController
    public let locale: ModaLocale
    public let symbol: String?
    public let detail: String?

    public init(
        controller: LoginItemController,
        locale: ModaLocale = .shared,
        symbol: String? = nil,
        detail: String? = nil
    ) {
        self.controller = controller
        self.locale = locale
        self.symbol = symbol
        self.detail = detail
    }

    private var resolvedDetail: String? {
        if !controller.isAvailable {
            return locale.localized("请将应用放入「应用程序」后重试。")
        }
        if let lastError = controller.lastError, !lastError.isEmpty {
            return lastError
        }
        if controller.requiresApproval {
            return locale.localized("请在系统设置中批准登录项。")
        }
        return detail
    }

    public var body: some View {
        let isOn = Binding<Bool>(
            get: { controller.isEnabled },
            set: { controller.setEnabled($0) }
        )

        ModaSettingRow(locale.localized("登录时启动"), symbol, detail: resolvedDetail) {
            HStack(spacing: ModaSpacing.sm) {
                if controller.requiresApproval {
                    Button(locale.localized("前往批准")) {
                        controller.openSystemSettings()
                    }
                    .buttonStyle(ActionStyle(size: .small))
                }
                Toggle(locale.localized("登录时启动"), isOn: isOn)
                    .labelsHidden()
                    .disabled(!controller.isAvailable)
                    .accessibilityLabel(locale.localized("登录时启动"))
            }
        }
    }
}
