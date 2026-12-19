import ModaAppCore
import ModaDesign
import SwiftUI

public enum ModaPermissionStatus: Equatable, Hashable, Sendable {
    case granted
    case limited
    case notGranted

    public init(granted: Bool) {
        self = granted ? .granted : .notGranted
    }

    public init(accessibility: AccessibilityAccess) {
        switch accessibility {
        case .full:
            self = .granted
        case .limited:
            self = .limited
        case .basic:
            self = .notGranted
        }
    }

    public func defaultLabel(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .granted:
            return locale.string("已允许", "Allowed")
        case .limited:
            return locale.string("仅部分 App", "Selected apps")
        case .notGranted:
            return locale.string("需要授权", "Access needed")
        }
    }
}

public struct ModaPermissionRow: View {
    public let title: String
    public let symbol: String
    public let detail: String?
    public let status: ModaPermissionStatus
    public let statusLabel: String?
    public let actionTitle: String?
    public let prominentAction: Bool
    public let actionDisabled: Bool
    public let onAction: (() -> Void)?
    public let onRefresh: (() -> Void)?
    public let locale: ModaLocale

    public init(
        _ title: String,
        symbol: String = "lock.shield",
        detail: String? = nil,
        status: ModaPermissionStatus,
        statusLabel: String? = nil,
        actionTitle: String? = nil,
        prominentAction: Bool = false,
        actionDisabled: Bool = false,
        locale: ModaLocale = .shared,
        onAction: (() -> Void)? = nil,
        onRefresh: (() -> Void)? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
        self.status = status
        self.statusLabel = statusLabel
        self.actionTitle = actionTitle
        self.prominentAction = prominentAction
        self.actionDisabled = actionDisabled
        self.locale = locale
        self.onAction = onAction
        self.onRefresh = onRefresh
    }

    private var resolvedStatusLabel: String {
        statusLabel ?? status.defaultLabel(in: locale)
    }

    private var resolvedActionTitle: String {
        actionTitle ?? locale.string("打开系统设置", "Open System Settings")
    }

    public var body: some View {
        ModaSettingRow(title, symbol, detail: detail) {
            HStack(spacing: 8) {
                statusBadge

                if status != .granted, let onAction {
                    Button(resolvedActionTitle, action: onAction)
                        .buttonStyle(ActionStyle(prominent: prominentAction))
                        .disabled(actionDisabled)
                }

                if let onRefresh {
                    IconAction(
                        title: locale.string("重新检测", "Refresh"),
                        symbol: "arrow.clockwise",
                        action: onRefresh
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch status {
        case .granted:
            Label(resolvedStatusLabel, systemImage: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ModaTheme.success)
        case .limited:
            Text(resolvedStatusLabel)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ModaTheme.warning)
        case .notGranted:
            Text(resolvedStatusLabel)
                .font(.system(size: 13))
                .foregroundStyle(ModaTheme.quiet)
        }
    }
}

public struct ModaAccessGuideCard: View {
    public let title: String
    public let summary: String
    public let pane: AccessPane
    public let steps: [String]
    public let statusMessage: String?
    public let isWarning: Bool
    public let primaryActionTitle: String?
    public let onPrimaryAction: (() -> Void)?
    public let secondaryActionTitle: String?
    public let onSecondaryAction: (() -> Void)?
    public let locale: ModaLocale

    public init(
        title: String,
        summary: String,
        pane: AccessPane = .current,
        steps: [String],
        statusMessage: String? = nil,
        isWarning: Bool = false,
        primaryActionTitle: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        secondaryActionTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        locale: ModaLocale = .shared
    ) {
        self.title = title
        self.summary = summary
        self.pane = pane
        self.steps = steps
        self.statusMessage = statusMessage
        self.isWarning = isWarning
        self.primaryActionTitle = primaryActionTitle
        self.onPrimaryAction = onPrimaryAction
        self.secondaryActionTitle = secondaryActionTitle
        self.onSecondaryAction = onSecondaryAction
        self.locale = locale
    }

    public init(
        appName: String,
        access: AccessibilityAccess,
        pane: AccessPane = .current,
        summary: String? = nil,
        statusMessage: String? = nil,
        isWarning: Bool = false,
        primaryActionTitle: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        secondaryActionTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        locale: ModaLocale = .shared
    ) {
        let resolvedTitle = access == .limited
            ? locale.string("已授权部分 App", "Granted for Selected Apps")
            : locale.string("需要系统授权", "System Permission Required")
        let resolvedSummary = summary ?? (
            pane == .protection
                ? locale.string(
                    "在「\(pane.title(in: locale))」中为 \(appName) 开启完整权限，以便正常使用全部功能。",
                    "Allow full access for \(appName) in \(pane.title(in: locale)) to use all features."
                )
                : locale.string(
                    "在「\(pane.title(in: locale))」中允许 \(appName)，以便正常使用全部功能。",
                    "Allow \(appName) in \(pane.title(in: locale)) to use all features."
                )
        )
        self.init(
            title: resolvedTitle,
            summary: resolvedSummary,
            pane: pane,
            steps: pane.steps(for: access, appName: appName, locale: locale),
            statusMessage: statusMessage,
            isWarning: isWarning,
            primaryActionTitle: primaryActionTitle,
            onPrimaryAction: onPrimaryAction,
            secondaryActionTitle: secondaryActionTitle,
            onSecondaryAction: onSecondaryAction,
            locale: locale
        )
    }

    public var body: some View {
        ModaSettingsCard(paddingHorizontal: 16, paddingVertical: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(ModaTheme.accent)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ModaTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                }

                Text(summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ModaTheme.quiet)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                Label(pane.shortPath(in: locale), systemImage: "gearshape")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ModaTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "\(index + 1).circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(ModaTheme.accent)
                                .accessibilityHidden(true)
                            Text(step)
                                .font(.system(size: 12.5))
                                .foregroundStyle(ModaTheme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if let statusMessage, !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(isWarning ? ModaTheme.warning : ModaTheme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if onSecondaryAction != nil || onPrimaryAction != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { actionButtons }
                        VStack(alignment: .trailing, spacing: 10) { actionButtons }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if let onSecondaryAction, let secondaryActionTitle {
            Button(secondaryActionTitle, action: onSecondaryAction)
                .buttonStyle(ActionStyle())
        }
        Spacer(minLength: 0)
        if let onPrimaryAction {
            Button(
                primaryActionTitle ?? locale.string("打开系统设置", "Open System Settings"),
                systemImage: "arrow.up.forward",
                action: onPrimaryAction
            )
            .buttonStyle(ActionStyle(prominent: true))
        }
    }
}
