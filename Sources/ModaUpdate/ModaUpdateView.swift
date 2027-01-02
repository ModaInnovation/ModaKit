import AppKit
import ModaAppCore
import ModaDesign
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

public struct ModaUpdateView: View {
    internal struct ExternalLink: Equatable, Sendable {
        let titleKey: String
        let url: URL
    }

    public let productSuffix: String
    public let brandPrefix: String
    public let appIcon: NSImage
    public let repositoryURL: URL?
    public let releasesURL: URL?
    public let downloadsURL: URL?
    @ObservedObject public var center: UpdateCenter
    public let autoStart: Bool
    public let locale: ModaLocale
    public let showsEcosystemPromo: Bool
    public let ecosystemStore: ModaEcosystemStore?
    @Environment(\.locale) private var environmentLocale

    @MainActor
    public init(
        productSuffix: String,
        brandPrefix: String = "moda",
        appIcon: NSImage? = nil,
        repositoryURL: URL? = nil,
        releasesURL: URL? = nil,
        downloadsURL: URL? = nil,
        center: UpdateCenter? = nil,
        autoStart: Bool = true,
        locale: ModaLocale = .shared,
        showsEcosystemPromo: Bool = true,
        ecosystemStore: ModaEcosystemStore? = nil
    ) {
        ModaUpdateLocalization.register()
        self.productSuffix = productSuffix
        self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.repositoryURL = repositoryURL
        self.releasesURL = releasesURL
        self.downloadsURL = downloadsURL
        self.center = center ?? .shared
        self.autoStart = autoStart
        self.locale = locale
        self.showsEcosystemPromo = showsEcosystemPromo
        self.ecosystemStore = ecosystemStore
    }

    internal var shouldShowEcosystemPromo: Bool {
        showsEcosystemPromo && !(ecosystemStore?.isCurrentAppHub ?? ModaEcosystemCatalog.isCurrentAppHub())
    }

    internal var externalLinks: [ExternalLink] {
        var links: [ExternalLink] = []
        if let releasesURL {
            links.append(ExternalLink(titleKey: "版本记录", url: releasesURL))
        }
        if let downloadsURL {
            links.append(ExternalLink(titleKey: "官网下载", url: downloadsURL))
        }
        if let repositoryURL {
            links.append(ExternalLink(titleKey: "GitHub 仓库", url: repositoryURL))
        }
        return links
    }

    public var showsExternalLinks: Bool {
        !externalLinks.isEmpty
    }

    internal var showsReleaseNotesLink: Bool {
        releasesURL != nil
    }

    public static let automaticChecksDisclosureKey =
        "自动检测更新时会附带应用版本、macOS 主次版本、芯片架构、界面语言，以及不含设备 ID 的周期活跃与安装周计数（不含个人或硬件信息）；关闭后不再自动联网检测。"

    internal var automaticChecksDisclosure: String {
        ModaUpdateLocalization.localized(Self.automaticChecksDisclosureKey, in: locale)
    }

    public var body: some View {
        if shouldShowEcosystemPromo {
            VStack(spacing: ModaSpacing.lg) {
                updateCard
                ModaEcosystemPromoCard(
                    store: ecosystemStore,
                    locale: locale,
                    allowsRemoteCatalog: center.automatic
                )
            }
        } else {
            updateCard
        }
    }

    private var updateCard: some View {
        ModaSettingsCard(paddingHorizontal: 18, paddingVertical: 8) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                        .shadow(color: ModaTheme.ink.opacity(0.08), radius: 6, y: 3)
                        .accessibilityHidden(true)

                    BrandName(productSuffix, prefix: brandPrefix, size: 26)

                    Text("\(ModaUpdateLocalization.localized("版本", in: locale)) \(center.version)")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(ModaTheme.textSecondary)
                }
                .padding(.top, 16)
                .padding(.bottom, 12)

                statusView
                    .font(ModaTypography.body)
                    .foregroundStyle(ModaTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if let progress = center.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                        .padding(.top, 12)
                }

                if let summary = center.releaseNotesSummary,
                   !summary.isEmpty,
                   center.hasPendingUpdate {
                    releaseNotesBox(summary: summary)
                        .padding(.top, 12)
                }

                if let blocker = center.blocker, center.phase != .failed(blocker) {
                    ModaInlineBanner(
                        tone: .warning,
                        message: blocker,
                        locale: locale
                    )
                    .padding(.top, 10)
                }

                HStack(spacing: 12) {
                    controlsView
                }
                .frame(minHeight: 34)
                .padding(.top, 14)
                .padding(.bottom, 20)

                ModaSettingsDivider()

                ModaSettingRow(
                    ModaUpdateLocalization.localized("每天自动检测更新", in: locale),
                    "arrow.triangle.2.circlepath",
                    detail: automaticChecksDisclosure
                ) {
                    Toggle(
                        ModaUpdateLocalization.localized("每天自动检测更新", in: locale),
                        isOn: Binding(get: { center.automatic }, set: { center.setAutomatic($0) })
                    )
                    .labelsHidden()
                    .accessibilityLabel(ModaUpdateLocalization.localized("每天自动检测更新", in: locale))
                }

                if !externalLinks.isEmpty {
                    ModaSettingsDivider()

                    HStack(spacing: 28) {
                        ForEach(externalLinks, id: \.titleKey) { link in
                            Link(destination: link.url) {
                                HStack(spacing: 4) {
                                    Text(ModaUpdateLocalization.localized(link.titleKey, in: locale))
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ModaTheme.textSecondary)
                    .padding(.vertical, 14)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if autoStart {
                center.start()
            }
        }
    }

    private func releaseNotesBox(summary: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.row, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(ModaUpdateLocalization.localized("更新内容", in: locale))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ModaTheme.textPrimary)
                Spacer(minLength: 0)
                if let releasesURL {
                    Link(destination: releasesURL) {
                        HStack(spacing: 3) {
                            Text(ModaUpdateLocalization.localized("版本记录", in: locale))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ModaTheme.accentText)
                    }
                }
            }

            Text(summary)
                .font(ModaTypography.caption)
                .foregroundStyle(ModaTheme.textSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 420, alignment: .leading)
        .background(ModaTheme.surfaceWell, in: shape)
        .overlay(shape.strokeBorder(ModaTheme.separator, lineWidth: 0.75))
    }

    @ViewBuilder
    private var statusView: some View {
        switch center.phase {
        case .idle:
            if let last = center.lastCheck {
                let formatted = last.formatted(.dateTime.year().month().day().hour().minute().locale(environmentLocale))
                Text(ModaUpdateLocalization.format("上次检测 %@", in: locale, formatted))
            }
        case .checking:
            Text(ModaUpdateLocalization.localized("正在检测更新…", in: locale))
        case .current:
            Label(ModaUpdateLocalization.localized("已是最新版本", in: locale), systemImage: "checkmark.circle.fill")
                .foregroundStyle(ModaTheme.success)
        case .available(let version):
            Text(ModaUpdateLocalization.format("发现新版本 %@", in: locale, version))
                .foregroundStyle(ModaTheme.accentText)
        case .downloading:
            Text(ModaUpdateLocalization.localized("正在下载更新…", in: locale))
        case .extracting:
            Text(ModaUpdateLocalization.localized("正在准备安装…", in: locale))
        case .ready:
            Text(ModaUpdateLocalization.localized("更新已就绪", in: locale))
                .foregroundStyle(ModaTheme.accentText)
        case .installing:
            Text(ModaUpdateLocalization.localized("正在安装更新…", in: locale))
        case .installed:
            Text(ModaUpdateLocalization.localized("更新已安装", in: locale))
        case .failed(let message):
            Text(message)
                .foregroundStyle(ModaTheme.warning)
        }
    }

    internal enum ControlAction: Equatable, Sendable {
        case cancel
        case later
        case updateNow
        case installAndRelaunch
        case retryTermination
        case retryCheck
        case checkForUpdates
    }

    internal var visibleControls: [ControlAction] {
        switch center.phase {
        case .checking, .downloading:
            [.cancel]
        case .available:
            [.later, .updateNow]
        case .ready:
            [.later, .installAndRelaunch]
        case .extracting:
            []
        case .installing:
            center.canRetryTermination ? [.retryTermination] : []
        case .failed:
            [.retryCheck]
        case .idle, .current, .installed:
            [.checkForUpdates]
        }
    }

    private var showsInlineSpinner: Bool {
        guard center.progress == nil else { return false }
        switch center.phase {
        case .checking, .downloading, .extracting:
            return true
        case .installing:
            return !center.canRetryTermination
        default:
            return false
        }
    }

    @ViewBuilder
    private var controlsView: some View {
        if showsInlineSpinner {
            ProgressView().controlSize(.small)
        }
        ForEach(visibleControls, id: \.self) { control in
            switch control {
            case .cancel:
                Button(locale.localized("取消"), action: center.cancel)
                    .buttonStyle(ActionStyle())
            case .later:
                Button(ModaUpdateLocalization.localized("稍后", in: locale), action: center.cancel)
                    .buttonStyle(ActionStyle())
            case .updateNow:
                Button(ModaUpdateLocalization.localized("立即更新", in: locale), action: center.install)
                    .buttonStyle(ActionStyle(prominent: true))
            case .installAndRelaunch:
                Button(ModaUpdateLocalization.localized("安装并重启", in: locale), action: center.install)
                    .buttonStyle(ActionStyle(prominent: true))
            case .retryTermination:
                Button(ModaUpdateLocalization.localized("重试重启", in: locale), action: center.retryTermination)
                    .buttonStyle(ActionStyle(prominent: true))
            case .retryCheck:
                Button(locale.localized("重试"), action: center.check)
                    .buttonStyle(ActionStyle(prominent: true))
                    .disabled(!center.canCheck)
            case .checkForUpdates:
                Button(ModaUpdateLocalization.localized("检测更新", in: locale), action: center.check)
                    .buttonStyle(ActionStyle(prominent: true))
                    .disabled(!center.canCheck)
            }
        }
    }
}

/// Lightweight, non-intrusive update reminder chip for settings sidebars or overlay corners.
/// Automatically hides itself when no update is pending.
public struct ModaUpdatePill: View {
    @ObservedObject public var center: UpdateCenter
    public let locale: ModaLocale
    public let action: () -> Void

    @ViewState private var hovered = false

    @MainActor
    public init(
        center: UpdateCenter? = nil,
        locale: ModaLocale = .shared,
        action: @escaping () -> Void
    ) {
        ModaUpdateLocalization.register()
        self.center = center ?? .shared
        self.locale = locale
        self.action = action
    }

    public var isVisible: Bool {
        center.hasPendingUpdate
    }

    public var labelText: String {
        switch center.phase {
        case .available(let version):
            return ModaUpdateLocalization.format("新版本 %@", in: locale, version)
        case .downloading, .extracting:
            return ModaUpdateLocalization.localized("正在更新…", in: locale)
        case .ready:
            return ModaUpdateLocalization.localized("更新已就绪", in: locale)
        default:
            return ""
        }
    }

    public var body: some View {
        if isVisible {
            let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
            Button(action: action) {
                HStack(spacing: 6) {
                    if case .downloading = center.phase {
                        ProgressView()
                            .controlSize(.mini)
                    } else if case .extracting = center.phase {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Circle()
                            .fill(center.phase == .ready ? ModaTheme.success : ModaTheme.accentText)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }

                    Text(labelText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ModaTheme.selectedText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 2)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ModaTheme.accentText)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(ModaTheme.selectedFill, in: shape)
                .overlay(
                    shape
                        .fill(hovered ? ModaTheme.accentFill.opacity(0.04) : .clear)
                        .allowsHitTesting(false)
                )
                .overlay(shape.strokeBorder(ModaTheme.selectedBorder, lineWidth: 0.75))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityLabel(labelText)
        }
    }
}

/// Inline non-intrusive update banner built on `ModaInlineBanner`.
/// Displays only when an update is available or ready to install.
public struct ModaUpdateBanner: View {
    @ObservedObject public var center: UpdateCenter
    public let locale: ModaLocale
    public let onAction: (() -> Void)?
    public let onDismiss: (() -> Void)?

    @MainActor
    public init(
        center: UpdateCenter? = nil,
        locale: ModaLocale = .shared,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        ModaUpdateLocalization.register()
        self.center = center ?? .shared
        self.locale = locale
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    public var isVisible: Bool {
        switch center.phase {
        case .available, .ready:
            return true
        default:
            return false
        }
    }

    public var body: some View {
        switch center.phase {
        case .available(let version):
            ModaInlineBanner(
                tone: .info,
                message: center.releaseNotesSummary ?? ModaUpdateLocalization.format("发现新版本 %@", in: locale, version),
                title: center.releaseNotesSummary != nil
                    ? ModaUpdateLocalization.format("发现新版本 %@", in: locale, version)
                    : nil,
                symbol: "arrow.down.circle.fill",
                actionTitle: ModaUpdateLocalization.localized("立即更新", in: locale),
                locale: locale,
                onAction: onAction ?? { center.install() },
                onDismiss: onDismiss
            )
        case .ready:
            ModaInlineBanner(
                tone: .success,
                message: ModaUpdateLocalization.localized("新版本已就绪，点击即可安装并重启。", in: locale),
                title: ModaUpdateLocalization.localized("更新已就绪", in: locale),
                symbol: "checkmark.circle.fill",
                actionTitle: ModaUpdateLocalization.localized("安装并重启", in: locale),
                locale: locale,
                onAction: onAction ?? { center.install() },
                onDismiss: onDismiss
            )
        default:
            EmptyView()
        }
    }
}
