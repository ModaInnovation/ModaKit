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
            Picker(locale.localized("外观"), selection: selection) {
                ForEach(ModaAppearanceMode.allCases) { mode in
                    Text(mode.shortTitle(in: locale))
                        .tag(mode)
                        .accessibilityLabel(mode.title(in: locale))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 210)
            .accessibilityLabel(locale.localized("外观"))
        }
    }
}

public struct ModaLanguageRow: View {
    public let locale: ModaLocale
    public let symbol: String?
    public let detail: String?

    public init(
        locale: ModaLocale = .shared,
        symbol: String? = nil,
        detail: String? = nil
    ) {
        self.locale = locale
        self.symbol = symbol
        self.detail = detail
    }

    public var body: some View {
        let selection = Binding<ModaLanguage>(
            get: { locale.preference },
            set: { locale.preference = $0 }
        )

        ModaSettingRow(locale.localized("语言"), symbol, detail: detail) {
            Picker(locale.localized("语言"), selection: selection) {
                Text(locale.localized("跟随系统")).tag(ModaLanguage.system)
                Text(verbatim: "简体中文").tag(ModaLanguage.chinese)
                Text(verbatim: "English").tag(ModaLanguage.english)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 156)
            .accessibilityLabel(locale.localized("语言"))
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
