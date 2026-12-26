import ModaAppCore
import ModaDesign
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

private struct ModaWaitingPulseDot: View {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        Circle()
            .fill(ModaTheme.accentFill)
            .frame(width: 7, height: 7)
            .modifier(ModaWaitingPulseModifier(reducedMotion: reducedMotion))
            .accessibilityHidden(true)
    }
}

/// Drives the waiting pulse with `phaseAnimator` so repeated `onAppear` passes cannot stack
/// `repeatForever` animations. Reduce Motion keeps a static, slightly emphasized dot.
private struct ModaWaitingPulseModifier: ViewModifier {
    let reducedMotion: Bool

    func body(content: Content) -> some View {
        if reducedMotion {
            content
                .scaleEffect(1.0)
                .opacity(0.9)
        } else {
            content
                .phaseAnimator([false, true]) { view, pulsing in
                    view
                        .scaleEffect(pulsing ? 1.15 : 0.78)
                        .opacity(pulsing ? 1.0 : 0.45)
                } animation: { _ in
                    .easeInOut(duration: 0.9)
                }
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
    public let onRelaunch: (() -> Void)?
    public let locale: ModaLocale

    private let monitor: PermissionMonitor?
    private let monitoredKind: ModaPermissionKind?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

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
        onRefresh: (() -> Void)? = nil,
        onRelaunch: (() -> Void)? = nil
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
        self.onRelaunch = onRelaunch
        self.monitor = nil
        self.monitoredKind = nil
    }

    @MainActor
    public init(
        _ title: String? = nil,
        kind: ModaPermissionKind,
        monitor: PermissionMonitor,
        symbol: String? = nil,
        detail: String? = nil,
        statusLabel: String? = nil,
        actionTitle: String? = nil,
        prominentAction: Bool = false,
        actionDisabled: Bool = false,
        locale: ModaLocale = .shared,
        onAction: (() -> Void)? = nil,
        onRelaunch: (() -> Void)? = nil
    ) {
        self.title = title ?? kind.title(in: locale)
        self.symbol = symbol ?? kind.symbol
        self.detail = detail
        self.status = monitor.status(for: kind)
        self.statusLabel = statusLabel
        self.actionTitle = actionTitle
        self.prominentAction = prominentAction
        self.actionDisabled = actionDisabled
        self.locale = locale
        self.onAction = onAction ?? { _ = monitor.openSettings(kind) }
        self.onRefresh = nil
        self.onRelaunch = onRelaunch ?? { _ = monitor.relaunchApplication() }
        self.monitor = monitor
        self.monitoredKind = kind
    }

    private var effectiveStatus: ModaPermissionStatus {
        if let monitor, let monitoredKind {
            return monitor.status(for: monitoredKind)
        }
        return status
    }

    private var resolvedStatusLabel: String {
        statusLabel ?? effectiveStatus.defaultLabel(in: locale)
    }

    private var resolvedActionTitle: String {
        actionTitle ?? ModaPermissionsLocalization.localized("打开系统设置", in: locale)
    }

    public var body: some View {
        let currentStatus = effectiveStatus
        ModaSettingRow(title, symbol, detail: detail) {
            HStack(spacing: ModaSpacing.sm) {
                statusBadge(for: currentStatus)
                    .transition(ModaMotion.transition(.opacity.combined(with: .scale(scale: 0.94)), reducedMotion: reducedMotion))

                if currentStatus == .needsRelaunch, let onRelaunch {
                    Button(ModaPermissionsLocalization.localized("立即重新打开应用", in: locale), action: onRelaunch)
                        .buttonStyle(ActionStyle(prominent: true, size: .small))
                        .disabled(actionDisabled)
                } else if currentStatus != .granted, currentStatus != .needsRelaunch, let onAction {
                    Button(resolvedActionTitle, action: onAction)
                        .buttonStyle(ActionStyle(prominent: prominentAction && currentStatus != .waitingForGrant, size: .small))
                        .disabled(actionDisabled)
                }

                if monitor == nil, let onRefresh {
                    IconAction(
                        title: ModaPermissionsLocalization.localized("重新检测", in: locale),
                        symbol: "arrow.clockwise",
                        action: onRefresh
                    )
                }
            }
            .animation(ModaMotion.animation(ModaMotion.quick, reducedMotion: reducedMotion), value: currentStatus)
        }
    }

    @ViewBuilder
    private func statusBadge(for currentStatus: ModaPermissionStatus) -> some View {
        switch currentStatus {
        case .granted:
            Label(resolvedStatusLabel, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ModaTheme.success)
        case .waitingForGrant:
            HStack(spacing: 6) {
                ModaWaitingPulseDot()
                Text(resolvedStatusLabel)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ModaTheme.accentText)
            }
            .accessibilityElement(children: .combine)
        case .needsRelaunch:
            Label(resolvedStatusLabel, systemImage: "arrow.clockwise.circle.fill")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ModaTheme.warning)
        case .limited:
            Text(resolvedStatusLabel)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ModaTheme.warning)
        case .denied, .unknown:
            Text(resolvedStatusLabel)
                .font(.system(size: 12.5))
                .foregroundStyle(ModaTheme.textSecondary)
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
    public let isWaiting: Bool
    public let primaryActionTitle: String?
    public let onPrimaryAction: (() -> Void)?
    public let secondaryActionTitle: String?
    public let onSecondaryAction: (() -> Void)?
    public let locale: ModaLocale

    @ViewState private var stepsExpanded: Bool

    public init(
        title: String,
        summary: String,
        pane: AccessPane = .current,
        steps: [String],
        statusMessage: String? = nil,
        isWarning: Bool = false,
        isWaiting: Bool = false,
        initiallyExpanded: Bool = false,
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
        self.isWaiting = isWaiting
        self._stepsExpanded = ViewState(initialValue: initiallyExpanded)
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
        isWaiting: Bool = false,
        initiallyExpanded: Bool = false,
        primaryActionTitle: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        secondaryActionTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        locale: ModaLocale = .shared
    ) {
        let resolvedTitle = access == .limited
            ? ModaPermissionsLocalization.localized("已授权部分 App", in: locale)
            : ModaPermissionsLocalization.localized("需要系统授权", in: locale)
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
            isWaiting: isWaiting,
            initiallyExpanded: initiallyExpanded,
            primaryActionTitle: primaryActionTitle,
            onPrimaryAction: onPrimaryAction,
            secondaryActionTitle: secondaryActionTitle,
            onSecondaryAction: onSecondaryAction,
            locale: locale
        )
    }

    public var body: some View {
        ModaSettingsCard(paddingHorizontal: 14, paddingVertical: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ModaTheme.accentText)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(ModaTheme.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        Text(summary)
                            .font(ModaTypography.caption)
                            .foregroundStyle(ModaTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: ModaSpacing.xs)

                    if let onPrimaryAction {
                        Button(
                            primaryActionTitle ?? ModaPermissionsLocalization.localized("打开系统设置", in: locale),
                            action: onPrimaryAction
                        )
                        .buttonStyle(ActionStyle(prominent: true, size: .small))
                    }
                }

                if isWaiting {
                    HStack(spacing: 6) {
                        ModaWaitingPulseDot()
                        Text(ModaPermissionsLocalization.localized("等待在系统设置中完成授权，授权后将自动生效…", in: locale))
                            .font(ModaTypography.caption)
                            .foregroundStyle(ModaTheme.accentText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let statusMessage, !statusMessage.isEmpty {
                    ModaInlineBanner(
                        tone: isWarning ? .warning : .info,
                        message: statusMessage,
                        locale: locale
                    )
                }

                if !steps.isEmpty || (onSecondaryAction != nil && secondaryActionTitle != nil) {
                    HStack(alignment: .top, spacing: ModaSpacing.sm) {
                        if !steps.isEmpty {
                            DisclosureGroup(isExpanded: $stepsExpanded) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Label(pane.shortPath(in: locale), systemImage: "gearshape")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(ModaTheme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.top, 4)

                                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                                            Image(systemName: "\(index + 1).circle.fill")
                                                .font(.system(size: 12))
                                                .foregroundStyle(ModaTheme.accentText)
                                                .accessibilityHidden(true)
                                            Text(step)
                                                .font(ModaTypography.caption)
                                                .foregroundStyle(ModaTheme.textPrimary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                                .padding(.top, 2)
                            } label: {
                                Text(ModaPermissionsLocalization.localized("查看操作步骤", in: locale))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(ModaTheme.textSecondary)
                            }
                        }

                        if let onSecondaryAction, let secondaryActionTitle {
                            Spacer(minLength: 0)
                            Button(secondaryActionTitle, action: onSecondaryAction)
                                .buttonStyle(ActionStyle(size: .small))
                        }
                    }
                }
            }
        }
    }
}
