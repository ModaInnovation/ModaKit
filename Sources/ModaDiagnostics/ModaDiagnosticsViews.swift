import AppKit
import ModaAppCore
import ModaDesign
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

private struct StatusBanner: Equatable {
    enum Tone: Equatable {
        case success
        case warning
    }

    let message: String
    let tone: Tone
}

public struct ModaDiagnosticsSection: View {
    public let config: FeedbackConfig
    public let center: DiagnosticCenter
    public let locale: ModaLocale
    public let extraSectionsProvider: (() -> [DiagnosticSection])?
    public let extraAttachmentsProvider: (() -> [DiagnosticAttachment])?
    public let onOpenFeedbackSheet: (() -> Void)?

    @ViewState private var showingFeedbackSheet = false
    @ViewState private var statusBanner: StatusBanner?

    public init(
        config: FeedbackConfig,
        center: DiagnosticCenter = .shared,
        locale: ModaLocale = .shared,
        extraSectionsProvider: (() -> [DiagnosticSection])? = nil,
        extraAttachmentsProvider: (() -> [DiagnosticAttachment])? = nil,
        onOpenFeedbackSheet: (() -> Void)? = nil
    ) {
        self.config = config
        self.center = center
        self.locale = locale
        self.extraSectionsProvider = extraSectionsProvider
        self.extraAttachmentsProvider = extraAttachmentsProvider
        self.onOpenFeedbackSheet = onOpenFeedbackSheet
    }

    public var body: some View {
        let errorCount = center.recentErrors().count
        let errorSummary = errorCount == 0
            ? locale.localized("暂无近期错误")
            : locale.format("近期 %ld 条错误", arguments: [errorCount])

        ModaSettingsSection(locale.localized("诊断与反馈")) {
            ModaSettingRow(
                locale.localized("问题反馈"),
                "bubble.left.and.exclamationmark.bubble.right",
                detail: locale.localized("填写说明并附上脱敏环境与错误日志。")
            ) {
                Button(locale.localized("反馈问题…")) {
                    if let onOpenFeedbackSheet {
                        onOpenFeedbackSheet()
                    } else {
                        showingFeedbackSheet = true
                    }
                }
                .buttonStyle(ActionStyle(prominent: true))
                .accessibilityLabel(locale.localized("反馈问题"))
            }

            ModaSettingsDivider()

            ModaSettingRow(
                locale.localized("诊断包"),
                "doc.zipper",
                detail: errorSummary
            ) {
                Button(locale.localized("导出诊断包…"), action: exportBundle)
                    .buttonStyle(ActionStyle())
                    .accessibilityLabel(locale.localized("导出诊断包…"))
            }

            ModaSettingsDivider()

            ModaSettingRow(
                locale.localized("环境摘要"),
                "doc.on.clipboard"
            ) {
                Button(locale.localized("复制 Markdown"), action: copySummary)
                    .buttonStyle(ActionStyle())
                    .accessibilityLabel(locale.localized("复制环境摘要"))
            }

            if let banner = statusBanner {
                Text(banner.message)
                    .font(.system(size: 12))
                    .foregroundStyle(banner.tone == .success ? ModaTheme.success : ModaTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 35)
                    .padding(.bottom, 6)
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(locale.localized("诊断信息仅保存在本机，已自动脱敏路径与凭据，发送前可自行检查。"))
                    .font(.system(size: 12))
                    .foregroundStyle(ModaTheme.quiet)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                HStack(spacing: 12) {
                    if let email = config.supportEmail,
                       let mailURL = URL(string: "mailto:\(email)") {
                        Link(destination: mailURL) {
                            HStack(spacing: 3) {
                                Text(locale.localized("发送邮件"))
                                Image(systemName: "arrow.up.right")
                                    .font(.caption)
                                    .accessibilityHidden(true)
                            }
                            .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(ModaTheme.accent)
                    }

                    Link(destination: config.issueURL) {
                        HStack(spacing: 3) {
                            Text(locale.localized("反馈问题"))
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .accessibilityHidden(true)
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(ModaTheme.accent)
                }
            }
            .padding(.leading, 35)
            .padding(.bottom, 12)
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
            title: "\(config.appName) \(locale.localized("环境摘要"))",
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
        statusBanner = StatusBanner(message: locale.localized("已复制环境摘要"), tone: .success)
    }

    @MainActor
    private func exportBundle() {
        let env = DiagnosticEnvironment.current(appName: config.appName, locale: locale, homeDirectory: center.homeDirectory)
        let result = DiagnosticBundleExporter.presentSavePanel(
            appName: config.appName,
            center: center,
            environment: env,
            extraSectionsProvider: extraSectionsProvider,
            extraAttachmentsProvider: extraAttachmentsProvider,
            locale: locale
        )
        switch result {
        case .success(let url):
            if url != nil {
                statusBanner = StatusBanner(message: locale.localized("已导出诊断包"), tone: .success)
            }
        case .failure(let error):
            let message = (error as? DiagnosticExportError)?.localizedDescription(in: locale)
                ?? error.localizedDescription
            statusBanner = StatusBanner(message: message, tone: .warning)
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
    @ViewState private var statusBanner: StatusBanner?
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
        self.config = config
        self.center = center
        self.locale = locale
        self._draft = ViewState(initialValue: initialDraft)
        self.extraSectionsProvider = extraSectionsProvider
        self.extraAttachmentsProvider = extraAttachmentsProvider
        self.showsCloseButton = showsCloseButton
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let errorCount = center.recentErrors().count
        let errorDetail = errorCount == 0
            ? locale.localized("暂无近期错误")
            : locale.format("近期 %ld 条错误", arguments: [errorCount])

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(locale.localized("反馈与问题报告"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ModaTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(locale.localized("报告会自动脱敏用户路径、邮箱与凭据。"))
                    .font(.system(size: 12))
                    .foregroundStyle(ModaTheme.quiet)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ModaSettingsCard(paddingHorizontal: 14, paddingVertical: 6) {
                        ModaSettingRow(locale.localized("类型"), "tag") {
                            Picker(locale.localized("类型"), selection: $draft.category) {
                                ForEach(IssueCategory.allCases) { category in
                                    Text(category.title(in: locale)).tag(category)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .fixedSize()
                            .accessibilityLabel(locale.localized("类型"))
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 10) {
                            fieldBlock(label: locale.localized("问题标题")) {
                                TextField(
                                    locale.localized("简述遇到的问题或建议"),
                                    text: $draft.title
                                )
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(inputBackground)
                                .accessibilityLabel(locale.localized("问题标题"))
                            }

                            fieldBlock(label: locale.localized("问题描述")) {
                                TextField(
                                    locale.localized("请描述现象、触发条件或建议内容"),
                                    text: $draft.summary,
                                    axis: .vertical
                                )
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .lineLimit(3...6)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(inputBackground)
                                .accessibilityLabel(locale.localized("问题描述"))
                            }

                            if draft.category == .bug || draft.category == .performance {
                                fieldBlock(label: locale.localized("复现步骤")) {
                                    TextField(
                                        locale.localized("复现步骤"),
                                        text: $draft.steps,
                                        axis: .vertical
                                    )
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13))
                                    .lineLimit(2...5)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(inputBackground)
                                    .accessibilityLabel(locale.localized("复现步骤"))
                                }

                                HStack(alignment: .top, spacing: 10) {
                                    fieldBlock(label: locale.localized("预期结果")) {
                                        TextField(
                                            locale.localized("预期结果"),
                                            text: $draft.expected,
                                            axis: .vertical
                                        )
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 13))
                                        .lineLimit(2...4)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(inputBackground)
                                        .accessibilityLabel(locale.localized("预期结果"))
                                    }

                                    fieldBlock(label: locale.localized("实际结果")) {
                                        TextField(
                                            locale.localized("实际结果"),
                                            text: $draft.actual,
                                            axis: .vertical
                                        )
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 13))
                                        .lineLimit(2...4)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(inputBackground)
                                        .accessibilityLabel(locale.localized("实际结果"))
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 10)
                    }

                    ModaSettingsSection(locale.localized("附加信息")) {
                        ModaSettingRow(locale.localized("包含环境信息"), "cpu") {
                            Toggle(locale.localized("包含环境信息"), isOn: $draft.includeEnvironment)
                                .labelsHidden()
                                .accessibilityLabel(locale.localized("包含环境信息"))
                        }

                        ModaSettingsDivider()

                        ModaSettingRow(
                            locale.localized("包含最近错误日志"),
                            "exclamationmark.triangle",
                            detail: errorDetail
                        ) {
                            Toggle(locale.localized("包含最近错误日志"), isOn: $draft.includeRecentErrors)
                                .labelsHidden()
                                .accessibilityLabel(locale.localized("包含最近错误日志"))
                        }

                        if extraSectionsProvider != nil {
                            ModaSettingsDivider()

                            ModaSettingRow(locale.localized("包含应用诊断快照"), "list.bullet.rectangle") {
                                Toggle(locale.localized("包含应用诊断快照"), isOn: $draft.includeExtraSections)
                                    .labelsHidden()
                                    .accessibilityLabel(locale.localized("包含应用诊断快照"))
                            }
                        }
                    }

                    if let banner = statusBanner {
                        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                        Text(banner.message)
                            .font(.system(size: 12))
                            .foregroundStyle(banner.tone == .success ? ModaTheme.success : ModaTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(ModaTheme.card, in: shape)
                            .overlay(
                                shape.strokeBorder(
                                    banner.tone == .success ? ModaTheme.success.opacity(0.32) : ModaTheme.warning.opacity(0.35),
                                    lineWidth: 0.75
                                )
                            )
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)

            Divider()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    footerButtons
                }
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        secondaryButtons
                    }
                    HStack(spacing: 8) {
                        dismissButton
                        Spacer(minLength: 0)
                        primaryButton
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 460, idealHeight: 560)
        .background(ModaTheme.canvas)
        .foregroundStyle(ModaTheme.ink)
        .tint(ModaTheme.accent)
        .preferredColorScheme(.light)
    }

    @ViewBuilder
    private var footerButtons: some View {
        dismissButton
        Spacer(minLength: 4)
        secondaryButtons
        primaryButton
    }

    @ViewBuilder
    private var dismissButton: some View {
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
    }

    @ViewBuilder
    private var secondaryButtons: some View {
        Button(locale.localized("复制报告"), action: copyReport)
            .buttonStyle(ActionStyle())

        Button(locale.localized("导出诊断包…"), action: exportBundle)
            .buttonStyle(ActionStyle())

        if config.supportEmail != nil {
            Button(locale.localized("发送邮件"), action: openEmail)
                .buttonStyle(ActionStyle())
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        Button(locale.localized("提交 GitHub Issue"), action: openGitHubIssue)
            .buttonStyle(ActionStyle(prominent: true))
    }

    private var inputBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return shape
            .fill(ModaTheme.canvas)
            .overlay(shape.strokeBorder(ModaTheme.line, lineWidth: 0.75))
    }

    private func fieldBlock<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ModaTheme.quiet)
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
        statusBanner = StatusBanner(message: locale.localized("已复制脱敏报告"), tone: .success)
    }

    @MainActor
    private func exportBundle() {
        let report = buildCurrentReport()
        let result = DiagnosticBundleExporter.presentSavePanel(
            appName: config.appName,
            center: center,
            environment: report.environment,
            extraSectionsProvider: { report.sections },
            extraAttachmentsProvider: extraAttachmentsProvider,
            reportMarkdown: report.markdown,
            locale: locale
        )
        switch result {
        case .success(let url):
            if url != nil {
                statusBanner = StatusBanner(message: locale.localized("已导出诊断包"), tone: .success)
            }
        case .failure(let error):
            let message = (error as? DiagnosticExportError)?.localizedDescription(in: locale)
                ?? error.localizedDescription
            statusBanner = StatusBanner(message: message, tone: .warning)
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
            statusBanner = StatusBanner(message: locale.localized("无法打开目标链接。"), tone: .warning)
        } else if plan.wasTruncated {
            statusBanner = StatusBanner(
                message: locale.localized("报告较长，已截断链接并将完整报告复制到剪贴板，请直接粘贴。"),
                tone: .warning
            )
        } else {
            statusBanner = StatusBanner(message: locale.localized("已打开 GitHub Issue 页面"), tone: .success)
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
            statusBanner = StatusBanner(message: locale.localized("无法打开目标链接。"), tone: .warning)
        } else if plan.wasTruncated {
            statusBanner = StatusBanner(
                message: locale.localized("报告较长，已截断链接并将完整报告复制到剪贴板，请直接粘贴。"),
                tone: .warning
            )
        } else {
            statusBanner = StatusBanner(message: locale.localized("已打开邮件客户端"), tone: .success)
        }
    }
}
