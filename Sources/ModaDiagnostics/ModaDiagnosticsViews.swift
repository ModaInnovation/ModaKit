import AppKit
import ModaAppCore
import ModaDesign
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

private struct FeedbackBannerState: Equatable {
    let tone: ModaBannerTone
    let message: String
}

public struct ModaDiagnosticsSection: View {
    public let config: FeedbackConfig
    public let center: DiagnosticCenter
    public let locale: ModaLocale
    public let extraSectionsProvider: (() -> [DiagnosticSection])?
    public let extraAttachmentsProvider: (() -> [DiagnosticAttachment])?
    public let onOpenFeedbackSheet: (() -> Void)?

    @ViewState private var showingFeedbackSheet = false
    @ViewState private var banner: FeedbackBannerState?
    @ViewState private var isPresentingExportPanel = false
    @ViewState private var isExporting = false

    public init(
        config: FeedbackConfig,
        center: DiagnosticCenter = .shared,
        locale: ModaLocale = .shared,
        extraSectionsProvider: (() -> [DiagnosticSection])? = nil,
        extraAttachmentsProvider: (() -> [DiagnosticAttachment])? = nil,
        onOpenFeedbackSheet: (() -> Void)? = nil
    ) {
        ModaDiagnosticsLocalization.register()
        self.config = config
        self.center = center
        self.locale = locale
        self.extraSectionsProvider = extraSectionsProvider
        self.extraAttachmentsProvider = extraAttachmentsProvider
        self.onOpenFeedbackSheet = onOpenFeedbackSheet
    }

    public var body: some View {
        ModaSettingsSection(ModaDiagnosticsLocalization.localized("诊断与反馈", in: locale)) {
            ModaSettingRow(
                ModaDiagnosticsLocalization.localized("问题反馈", in: locale),
                "bubble.left.and.exclamationmark.bubble.right",
                detail: ModaDiagnosticsLocalization.localized("反馈问题或提供改进建议，诊断信息会自动脱敏。", in: locale)
            ) {
                HStack(spacing: ModaSpacing.xs) {
                    Button(ModaDiagnosticsLocalization.localized("反馈问题…", in: locale)) {
                        if let onOpenFeedbackSheet {
                            onOpenFeedbackSheet()
                        } else {
                            showingFeedbackSheet = true
                        }
                    }
                    .buttonStyle(ActionStyle())
                    .accessibilityLabel(ModaDiagnosticsLocalization.localized("反馈问题…", in: locale))

                    Menu {
                        Button(ModaDiagnosticsLocalization.localized("导出诊断包…", in: locale)) {
                            exportBundle()
                        }
                        .disabled(isPresentingExportPanel || isExporting)

                        Button(ModaDiagnosticsLocalization.localized("复制环境信息", in: locale)) {
                            copySummary()
                        }

                        Divider()

                        if let email = config.supportEmail,
                           let mailURL = URL(string: "mailto:\(email)") {
                            Link(ModaDiagnosticsLocalization.localized("发送邮件", in: locale), destination: mailURL)
                        }

                        Link(ModaDiagnosticsLocalization.localized("提交 GitHub Issue", in: locale), destination: config.issueURL)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .tint(ModaTheme.textSecondary)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 28, height: 28)
                    .background(ModaTheme.surfaceWell, in: RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
                            .strokeBorder(ModaTheme.separator, lineWidth: 0.75)
                    )
                    .accessibilityLabel(ModaDiagnosticsLocalization.localized("更多操作", in: locale))
                    .help(ModaDiagnosticsLocalization.localized("更多操作", in: locale))
                }
            }

            if isExporting {
                ModaInlineBanner(
                    tone: .info,
                    message: ModaDiagnosticsLocalization.localized("正在导出诊断包…", in: locale),
                    locale: locale
                )
                .padding(.bottom, ModaSpacing.sm)
            } else if let banner {
                ModaInlineBanner(
                    tone: banner.tone,
                    message: banner.message,
                    locale: locale,
                    onDismiss: { self.banner = nil }
                )
                .padding(.bottom, ModaSpacing.sm)
            }
        }
        .sheet(isPresented: $showingFeedbackSheet) {
            ModaFeedbackView(
                config: config,
                center: center,
                locale: locale,
                extraSectionsProvider: extraSectionsProvider,
                extraAttachmentsProvider: extraAttachmentsProvider,
                onDismiss: { showingFeedbackSheet = false }
            )
            .appLocale(locale)
        }
    }

    @MainActor
    private func copySummary() {
        let env = DiagnosticEnvironment.current(appName: config.appName, locale: locale, homeDirectory: center.homeDirectory)
        let extra = extraSectionsProvider?() ?? []
        let draft = IssueReportDraft(
            title: "\(config.appName) \(ModaDiagnosticsLocalization.localized("环境摘要", in: locale))",
            category: .other,
            includeEnvironment: true,
            includeRecentErrors: true,
            includeExtraSections: !extra.isEmpty
        )
        let markdown = IssueReportBuilder.buildMarkdown(
            draft: draft,
            environment: env,
            recentErrors: center.recentErrors(),
            extraSections: extra,
            locale: locale,
            homeDirectory: center.homeDirectory
        )
        IssueReportBuilder.copyMarkdown(markdown, homeDirectory: center.homeDirectory)
        center.info(category: "diagnostics", event: "summary_copied")
        banner = FeedbackBannerState(
            tone: .success,
            message: ModaDiagnosticsLocalization.localized("已复制环境信息", in: locale)
        )
    }

    @MainActor
    private func exportBundle() {
        guard !isPresentingExportPanel && !isExporting else { return }
        isPresentingExportPanel = true
        let env = DiagnosticEnvironment.current(appName: config.appName, locale: locale, homeDirectory: center.homeDirectory)
        Task { @MainActor in
            let result = await DiagnosticBundleExporter.presentSavePanelAsync(
                appName: config.appName,
                center: center,
                environment: env,
                extraSectionsProvider: extraSectionsProvider,
                extraAttachmentsProvider: extraAttachmentsProvider,
                locale: locale,
                onExportStarted: {
                    isExporting = true
                    banner = nil
                }
            )
            isExporting = false
            isPresentingExportPanel = false
            switch result {
            case .success(let url):
                if url != nil {
                    banner = FeedbackBannerState(
                        tone: .success,
                        message: ModaDiagnosticsLocalization.localized("已导出诊断包", in: locale)
                    )
                }
            case .failure(let error):
                let message = (error as? DiagnosticExportError)?.localizedDescription(in: locale)
                    ?? error.localizedDescription
                banner = FeedbackBannerState(tone: .warning, message: message)
            }
        }
    }
}

public struct ModaFeedbackView: View {
    public let config: FeedbackConfig
    public let center: DiagnosticCenter
    public let locale: ModaLocale
    public let extraSectionsProvider: (() -> [DiagnosticSection])?
    public let extraAttachmentsProvider: (() -> [DiagnosticAttachment])?
    public let showsCloseButton: Bool
    public let onDismiss: (() -> Void)?

    @ViewState private var draft: IssueReportDraft
    @ViewState private var banner: FeedbackBannerState?
    @ViewState private var isPresentingExportPanel = false
    @ViewState private var isExporting = false
    @ViewState private var showDetails: Bool
    @ViewState private var showDiagnosticBreakdown = false
    @Environment(\.dismiss) private var dismiss

    public init(
        config: FeedbackConfig,
        center: DiagnosticCenter = .shared,
        locale: ModaLocale = .shared,
        initialDraft: IssueReportDraft = IssueReportDraft(),
        extraSectionsProvider: (() -> [DiagnosticSection])? = nil,
        extraAttachmentsProvider: (() -> [DiagnosticAttachment])? = nil,
        showsCloseButton: Bool = true,
        onDismiss: (() -> Void)? = nil
    ) {
        ModaDiagnosticsLocalization.register()
        self.config = config
        self.center = center
        self.locale = locale
        self._draft = ViewState(initialValue: initialDraft)
        let hasPrepopulatedDetails = !initialDraft.steps.isEmpty
            || !initialDraft.expected.isEmpty
            || !initialDraft.actual.isEmpty
        self._showDetails = ViewState(initialValue: hasPrepopulatedDetails)
        self.extraSectionsProvider = extraSectionsProvider
        self.extraAttachmentsProvider = extraAttachmentsProvider
        self.showsCloseButton = showsCloseButton
        self.onDismiss = onDismiss
    }

    private var includesAnyDiagnostics: Binding<Bool> {
        Binding(
            get: {
                draft.includeEnvironment || draft.includeRecentErrors || draft.includeExtraSections
            },
            set: { enabled in
                draft.includeEnvironment = enabled
                draft.includeRecentErrors = enabled
                draft.includeExtraSections = enabled
                if !enabled {
                    showDiagnosticBreakdown = false
                }
            }
        )
    }

    public var body: some View {
        let errorCount = center.recentErrors().count
        let errorDetail: String? = errorCount > 0
            ? ModaDiagnosticsLocalization.format("近期 %ld 条错误", in: locale, errorCount)
            : nil

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ModaDiagnosticsLocalization.localized("反馈与问题报告", in: locale))
                    .font(ModaTypography.pageTitle)
                    .foregroundStyle(ModaTheme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(ModaDiagnosticsLocalization.localized("报告会自动脱敏用户路径、邮箱与凭据。", in: locale))
                    .font(ModaTypography.caption)
                    .foregroundStyle(ModaTheme.textSecondary)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ModaSettingsCard(paddingHorizontal: 14, paddingVertical: 6) {
                        ModaSettingRow(ModaDiagnosticsLocalization.localized("类型", in: locale)) {
                            Picker(ModaDiagnosticsLocalization.localized("类型", in: locale), selection: $draft.category) {
                                ForEach(IssueCategory.allCases) { category in
                                    Text(category.title(in: locale)).tag(category)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .accessibilityLabel(ModaDiagnosticsLocalization.localized("类型", in: locale))
                        }

                        ModaSettingsDivider()

                        VStack(alignment: .leading, spacing: 10) {
                            fieldBlock(label: ModaDiagnosticsLocalization.localized("问题标题", in: locale)) {
                                TextField(
                                    ModaDiagnosticsLocalization.localized("简述遇到的问题或建议", in: locale),
                                    text: $draft.title
                                )
                                .textFieldStyle(.plain)
                                .font(ModaTypography.body)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(inputBackground)
                                .accessibilityLabel(ModaDiagnosticsLocalization.localized("问题标题", in: locale))
                            }

                            fieldBlock(label: ModaDiagnosticsLocalization.localized("问题描述", in: locale)) {
                                TextField(
                                    ModaDiagnosticsLocalization.localized("请描述现象、触发条件或建议内容", in: locale),
                                    text: $draft.summary,
                                    axis: .vertical
                                )
                                .textFieldStyle(.plain)
                                .font(ModaTypography.body)
                                .lineLimit(3...6)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(inputBackground)
                                .accessibilityLabel(ModaDiagnosticsLocalization.localized("问题描述", in: locale))
                            }

                            DisclosureGroup(isExpanded: $showDetails) {
                                VStack(alignment: .leading, spacing: 10) {
                                    fieldBlock(label: ModaDiagnosticsLocalization.localized("复现步骤", in: locale)) {
                                        TextField(
                                            ModaDiagnosticsLocalization.localized("复现步骤", in: locale),
                                            text: $draft.steps,
                                            axis: .vertical
                                        )
                                        .textFieldStyle(.plain)
                                        .font(ModaTypography.body)
                                        .lineLimit(2...5)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(inputBackground)
                                        .accessibilityLabel(ModaDiagnosticsLocalization.localized("复现步骤", in: locale))
                                    }

                                    HStack(alignment: .top, spacing: 10) {
                                        fieldBlock(label: ModaDiagnosticsLocalization.localized("预期结果", in: locale)) {
                                            TextField(
                                                ModaDiagnosticsLocalization.localized("预期结果", in: locale),
                                                text: $draft.expected,
                                                axis: .vertical
                                            )
                                            .textFieldStyle(.plain)
                                            .font(ModaTypography.body)
                                            .lineLimit(2...4)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(inputBackground)
                                            .accessibilityLabel(ModaDiagnosticsLocalization.localized("预期结果", in: locale))
                                        }

                                        fieldBlock(label: ModaDiagnosticsLocalization.localized("实际结果", in: locale)) {
                                            TextField(
                                                ModaDiagnosticsLocalization.localized("实际结果", in: locale),
                                                text: $draft.actual,
                                                axis: .vertical
                                            )
                                            .textFieldStyle(.plain)
                                            .font(ModaTypography.body)
                                            .lineLimit(2...4)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(inputBackground)
                                            .accessibilityLabel(ModaDiagnosticsLocalization.localized("实际结果", in: locale))
                                        }
                                    }
                                }
                                .padding(.top, 8)
                            } label: {
                                Text(ModaDiagnosticsLocalization.localized("补充详细排查信息（可选）", in: locale))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(ModaTheme.textSecondary)
                            }
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 10)
                    }

                    ModaSettingsCard(paddingHorizontal: 14, paddingVertical: 4) {
                        ModaSettingRow(
                            ModaDiagnosticsLocalization.localized("附带脱敏诊断信息", in: locale),
                            detail: ModaDiagnosticsLocalization.localized("包含环境摘要、近期错误日志与应用诊断状态。", in: locale)
                        ) {
                            Toggle(
                                ModaDiagnosticsLocalization.localized("附带脱敏诊断信息", in: locale),
                                isOn: includesAnyDiagnostics
                            )
                            .labelsHidden()
                            .accessibilityLabel(ModaDiagnosticsLocalization.localized("附带脱敏诊断信息", in: locale))
                        }

                        if includesAnyDiagnostics.wrappedValue {
                            ModaSettingsDivider()

                            DisclosureGroup(isExpanded: $showDiagnosticBreakdown) {
                                VStack(alignment: .leading, spacing: 0) {
                                    ModaSettingRow(ModaDiagnosticsLocalization.localized("包含环境信息", in: locale)) {
                                        Toggle(
                                            ModaDiagnosticsLocalization.localized("包含环境信息", in: locale),
                                            isOn: $draft.includeEnvironment
                                        )
                                        .labelsHidden()
                                        .accessibilityLabel(ModaDiagnosticsLocalization.localized("包含环境信息", in: locale))
                                    }

                                    ModaSettingsDivider()

                                    ModaSettingRow(
                                        ModaDiagnosticsLocalization.localized("包含最近错误日志", in: locale),
                                        detail: errorDetail
                                    ) {
                                        Toggle(
                                            ModaDiagnosticsLocalization.localized("包含最近错误日志", in: locale),
                                            isOn: $draft.includeRecentErrors
                                        )
                                        .labelsHidden()
                                        .accessibilityLabel(ModaDiagnosticsLocalization.localized("包含最近错误日志", in: locale))
                                    }

                                    if extraSectionsProvider != nil {
                                        ModaSettingsDivider()

                                        ModaSettingRow(ModaDiagnosticsLocalization.localized("包含应用诊断快照", in: locale)) {
                                            Toggle(
                                                ModaDiagnosticsLocalization.localized("包含应用诊断快照", in: locale),
                                                isOn: $draft.includeExtraSections
                                            )
                                            .labelsHidden()
                                            .accessibilityLabel(ModaDiagnosticsLocalization.localized("包含应用诊断快照", in: locale))
                                        }
                                    }
                                }
                                .padding(.top, 4)
                            } label: {
                                Text(ModaDiagnosticsLocalization.localized("自定义附带内容", in: locale))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(ModaTheme.textSecondary)
                            }
                            .padding(.vertical, 8)
                        }
                    }

                    if isExporting {
                        ModaInlineBanner(
                            tone: .info,
                            message: ModaDiagnosticsLocalization.localized("正在导出诊断包…", in: locale),
                            locale: locale
                        )
                    } else if let banner {
                        ModaInlineBanner(
                            tone: banner.tone,
                            message: banner.message,
                            locale: locale,
                            onDismiss: { self.banner = nil }
                        )
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)

            Rectangle()
                .fill(ModaTheme.separator)
                .frame(height: 0.75)

            HStack(spacing: ModaSpacing.sm) {
                if showsCloseButton {
                    Button(locale.localized("关闭")) {
                        if let onDismiss {
                            onDismiss()
                        } else {
                            dismiss()
                        }
                    }
                    .buttonStyle(ActionStyle())
                    .keyboardShortcut(.cancelAction)
                }

                Spacer(minLength: ModaSpacing.sm)

                Menu {
                    Button(ModaDiagnosticsLocalization.localized("导出诊断包…", in: locale), action: exportBundle)
                        .disabled(isPresentingExportPanel || isExporting)

                    Button(ModaDiagnosticsLocalization.localized("复制报告", in: locale), action: copyReport)

                    Button(ModaDiagnosticsLocalization.localized("复制环境信息", in: locale), action: copyEnvironmentInfo)

                    if config.supportEmail != nil {
                        Divider()
                        Button(ModaDiagnosticsLocalization.localized("发送邮件", in: locale), action: openEmail)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(ModaDiagnosticsLocalization.localized("更多", in: locale))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ModaTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(ModaTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
                            .strokeBorder(ModaTheme.separator, lineWidth: 0.75)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel(ModaDiagnosticsLocalization.localized("更多操作", in: locale))

                Button(ModaDiagnosticsLocalization.localized("提交 GitHub Issue", in: locale), action: openGitHubIssue)
                    .buttonStyle(ActionStyle(prominent: true))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 540, idealWidth: 580, minHeight: 440, idealHeight: 520)
        .background(ModaTheme.surfaceWindow)
        .foregroundStyle(ModaTheme.textPrimary)
        .tint(ModaTheme.accentFill)
    }

    private var inputBackground: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
        return shape
            .fill(ModaTheme.surfaceWindow)
            .overlay(shape.strokeBorder(ModaTheme.separator, lineWidth: 0.75))
    }

    private func fieldBlock<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ModaTheme.textSecondary)
            content()
        }
    }

    @MainActor
    private func buildCurrentReport() -> (environment: DiagnosticEnvironment, sections: [DiagnosticSection], markdown: String) {
        let env = DiagnosticEnvironment.current(
            appName: config.appName,
            locale: locale,
            homeDirectory: center.homeDirectory
        )
        let sections = draft.includeExtraSections ? (extraSectionsProvider?() ?? []) : []
        let errors = draft.includeRecentErrors ? center.recentErrors() : []
        let markdown = IssueReportBuilder.buildMarkdown(
            draft: draft,
            environment: env,
            recentErrors: errors,
            extraSections: sections,
            locale: locale,
            homeDirectory: center.homeDirectory
        )
        return (env, sections, markdown)
    }

    @MainActor
    private func copyReport() {
        let report = buildCurrentReport()
        IssueReportBuilder.copyMarkdown(report.markdown, homeDirectory: center.homeDirectory)
        center.info(category: "feedback", event: "report_copied")
        banner = FeedbackBannerState(
            tone: .success,
            message: ModaDiagnosticsLocalization.localized("已复制脱敏报告", in: locale)
        )
    }

    @MainActor
    private func copyEnvironmentInfo() {
        let env = DiagnosticEnvironment.current(
            appName: config.appName,
            locale: locale,
            homeDirectory: center.homeDirectory
        )
        IssueReportBuilder.copyMarkdown(env.markdownSummary(), homeDirectory: center.homeDirectory)
        center.info(category: "feedback", event: "summary_copied")
        banner = FeedbackBannerState(
            tone: .success,
            message: ModaDiagnosticsLocalization.localized("已复制环境信息", in: locale)
        )
    }

    @MainActor
    private func exportBundle() {
        guard !isPresentingExportPanel && !isExporting else { return }
        isPresentingExportPanel = true
        let report = buildCurrentReport()
        Task { @MainActor in
            let result = await DiagnosticBundleExporter.presentSavePanelAsync(
                appName: config.appName,
                center: center,
                environment: report.environment,
                extraSectionsProvider: { report.sections },
                extraAttachmentsProvider: extraAttachmentsProvider,
                reportMarkdown: report.markdown,
                locale: locale,
                onExportStarted: {
                    isExporting = true
                    banner = nil
                }
            )
            isExporting = false
            isPresentingExportPanel = false
            switch result {
            case .success(let url):
                if url != nil {
                    banner = FeedbackBannerState(
                        tone: .success,
                        message: ModaDiagnosticsLocalization.localized("已导出诊断包", in: locale)
                    )
                }
            case .failure(let error):
                let message = (error as? DiagnosticExportError)?.localizedDescription(in: locale)
                    ?? error.localizedDescription
                banner = FeedbackBannerState(tone: .warning, message: message)
            }
        }
    }

    @MainActor
    private func openGitHubIssue() {
        let report = buildCurrentReport()
        let plan = IssueReportBuilder.openGitHubIssue(
            config: config,
            draft: draft,
            fullMarkdown: report.markdown,
            locale: locale,
            homeDirectory: center.homeDirectory
        )
        center.info(
            category: "feedback",
            event: "github_issue_opened",
            fields: ["truncated": String(plan.wasTruncated), "opened": String(plan.openedURL)]
        )
        if !plan.openedURL {
            banner = FeedbackBannerState(
                tone: .warning,
                message: ModaDiagnosticsLocalization.localized("无法打开目标链接。", in: locale)
            )
        } else if plan.wasTruncated {
            banner = FeedbackBannerState(
                tone: .warning,
                message: ModaDiagnosticsLocalization.localized("报告较长，已截断链接并将完整报告复制到剪贴板，请直接粘贴。", in: locale)
            )
        } else {
            banner = FeedbackBannerState(
                tone: .success,
                message: ModaDiagnosticsLocalization.localized("已打开 GitHub Issue 页面", in: locale)
            )
        }
    }

    @MainActor
    private func openEmail() {
        let report = buildCurrentReport()
        guard let plan = IssueReportBuilder.openFeedbackEmail(
            config: config,
            draft: draft,
            fullMarkdown: report.markdown,
            locale: locale,
            homeDirectory: center.homeDirectory
        ) else {
            return
        }
        center.info(
            category: "feedback",
            event: "feedback_email_opened",
            fields: ["truncated": String(plan.wasTruncated), "opened": String(plan.openedURL)]
        )
        if !plan.openedURL {
            banner = FeedbackBannerState(
                tone: .warning,
                message: ModaDiagnosticsLocalization.localized("无法打开目标链接。", in: locale)
            )
        } else if plan.wasTruncated {
            banner = FeedbackBannerState(
                tone: .warning,
                message: ModaDiagnosticsLocalization.localized("报告较长，已截断链接并将完整报告复制到剪贴板，请直接粘贴。", in: locale)
            )
        } else {
            banner = FeedbackBannerState(
                tone: .success,
                message: ModaDiagnosticsLocalization.localized("已打开邮件客户端", in: locale)
            )
        }
    }
}
