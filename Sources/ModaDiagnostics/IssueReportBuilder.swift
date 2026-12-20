import AppKit
import Foundation
import ModaAppCore

public enum IssueCategory: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case bug
    case feature
    case performance
    case other

    public var id: Self { self }

    public func title(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .bug:
            return ModaDiagnosticsLocalization.localized("问题报告", in: locale)
        case .feature:
            return ModaDiagnosticsLocalization.localized("功能建议", in: locale)
        case .performance:
            return ModaDiagnosticsLocalization.localized("性能或卡顿", in: locale)
        case .other:
            return ModaDiagnosticsLocalization.localized("其他反馈", in: locale)
        }
    }

    public var defaultGitHubLabel: String {
        switch self {
        case .bug: return "bug"
        case .feature: return "enhancement"
        case .performance: return "performance"
        case .other: return "feedback"
        }
    }
}

public struct IssueReportDraft: Equatable, Sendable {
    public var title: String
    public var category: IssueCategory
    public var summary: String
    public var steps: String
    public var expected: String
    public var actual: String
    public var includeEnvironment: Bool
    public var includeRecentErrors: Bool
    public var includeExtraSections: Bool

    public init(
        title: String = "",
        category: IssueCategory = .bug,
        summary: String = "",
        steps: String = "",
        expected: String = "",
        actual: String = "",
        includeEnvironment: Bool = true,
        includeRecentErrors: Bool = true,
        includeExtraSections: Bool = true
    ) {
        self.title = title
        self.category = category
        self.summary = summary
        self.steps = steps
        self.expected = expected
        self.actual = actual
        self.includeEnvironment = includeEnvironment
        self.includeRecentErrors = includeRecentErrors
        self.includeExtraSections = includeExtraSections
    }
}

public struct FeedbackConfig: Equatable, Sendable {
    public static let defaultSupportEmail = "support@modainnovation.com"
    public static let defaultMaxGitHubURLLength = 6000
    public static let defaultMaxMailtoURLLength = 2000

    public let appName: String
    public let issueURL: URL
    public let supportEmail: String?
    public let defaultLabels: [String]
    public let maxGitHubURLLength: Int
    public let maxMailtoURLLength: Int

    public init(
        appName: String,
        issueURL: URL,
        supportEmail: String? = nil,
        defaultLabels: [String] = [],
        maxGitHubURLLength: Int = FeedbackConfig.defaultMaxGitHubURLLength,
        maxMailtoURLLength: Int = FeedbackConfig.defaultMaxMailtoURLLength
    ) {
        self.appName = appName
        self.issueURL = issueURL
        let trimmedEmail = supportEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.supportEmail = (trimmedEmail?.isEmpty == true) ? nil : trimmedEmail
        self.defaultLabels = defaultLabels
        self.maxGitHubURLLength = max(256, maxGitHubURLLength)
        self.maxMailtoURLLength = max(256, maxMailtoURLLength)
    }
}

public struct GitHubIssueLaunchPlan: Equatable, Sendable {
    public let url: URL
    public let fullMarkdown: String
    public let wasTruncated: Bool
    public let copiedFullReportToClipboard: Bool
    public let openedURL: Bool

    public init(
        url: URL,
        fullMarkdown: String,
        wasTruncated: Bool,
        copiedFullReportToClipboard: Bool = false,
        openedURL: Bool = false
    ) {
        self.url = url
        self.fullMarkdown = fullMarkdown
        self.wasTruncated = wasTruncated
        self.copiedFullReportToClipboard = copiedFullReportToClipboard
        self.openedURL = openedURL
    }
}

public struct MailtoLaunchPlan: Equatable, Sendable {
    public let url: URL
    public let fullMarkdown: String
    public let wasTruncated: Bool
    public let copiedFullReportToClipboard: Bool
    public let openedURL: Bool

    public init(
        url: URL,
        fullMarkdown: String,
        wasTruncated: Bool,
        copiedFullReportToClipboard: Bool = false,
        openedURL: Bool = false
    ) {
        self.url = url
        self.fullMarkdown = fullMarkdown
        self.wasTruncated = wasTruncated
        self.copiedFullReportToClipboard = copiedFullReportToClipboard
        self.openedURL = openedURL
    }
}

public enum IssueReportBuilder {
    public static func buildMarkdown(
        draft: IssueReportDraft,
        environment: DiagnosticEnvironment,
        recentErrors: [DiagnosticLogEntry] = [],
        extraSections: [DiagnosticSection] = [],
        locale: ModaLocale = .shared,
        homeDirectory: String = NSHomeDirectory()
    ) -> String {
        let cleanTitle = DiagnosticRedactor.sanitizeValue(draft.title, maxLength: 140, home: homeDirectory)
        let heading = cleanTitle.isEmpty ? draft.category.title(in: locale) : cleanTitle
        var parts: [String] = [
            "# \(heading)",
            "- \(ModaDiagnosticsLocalization.localized("类型", in: locale)): \(draft.category.title(in: locale))",
        ]

        let textFields: [(String, String)] = [
            (ModaDiagnosticsLocalization.localized("问题描述", in: locale), draft.summary),
            (ModaDiagnosticsLocalization.localized("复现步骤", in: locale), draft.steps),
            (ModaDiagnosticsLocalization.localized("预期结果", in: locale), draft.expected),
            (ModaDiagnosticsLocalization.localized("实际结果", in: locale), draft.actual),
        ]
        for (label, raw) in textFields {
            let clean = DiagnosticRedactor.sanitizeMultilineText(raw, home: homeDirectory)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                parts.append("## \(label)\n\n\(clean)")
            }
        }

        if draft.includeEnvironment {
            let cleanEnv = environment.sanitized(home: homeDirectory)
            parts.append("## \(ModaDiagnosticsLocalization.localized("环境信息", in: locale))\n\n\(cleanEnv.markdownSummary())")
        }

        if draft.includeRecentErrors && !recentErrors.isEmpty {
            let errorLines = recentErrors.map { entry -> String in
                let sanitized = DiagnosticLogEntry(
                    timestamp: entry.timestamp,
                    level: entry.level,
                    category: DiagnosticRedactor.sanitizeValue(entry.category, maxLength: 40, home: homeDirectory),
                    event: DiagnosticRedactor.sanitizeValue(entry.event, maxLength: 64, home: homeDirectory),
                    fields: DiagnosticRedactor.sanitizeFields(entry.fields, home: homeDirectory)
                )
                return sanitized.formattedSummary()
            }.joined(separator: "\n")
            parts.append("## \(ModaDiagnosticsLocalization.localized("最近错误", in: locale))\n\n```text\n\(errorLines)\n```")
        }

        if draft.includeExtraSections && !extraSections.isEmpty {
            for section in extraSections {
                let rendered = section.markdown(home: homeDirectory)
                if !rendered.isEmpty {
                    parts.append(rendered)
                }
            }
        }

        return parts.joined(separator: "\n\n") + "\n"
    }

    public static func buildGitHubIssuePlan(
        config: FeedbackConfig,
        draft: IssueReportDraft,
        fullMarkdown: String,
        locale: ModaLocale = .shared,
        homeDirectory: String = NSHomeDirectory()
    ) -> GitHubIssueLaunchPlan {
        let sanitizedMarkdown = DiagnosticRedactor.sanitizeMultilineText(fullMarkdown, home: homeDirectory)
        let resolvedTitle = resolvedSubject(config: config, draft: draft, locale: locale, homeDirectory: homeDirectory)

        var seenLabels: Set<String> = []
        var mergedLabels: [String] = []
        for label in config.defaultLabels + [draft.category.defaultGitHubLabel] {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenLabels.insert(trimmed.lowercased()).inserted else { continue }
            mergedLabels.append(trimmed)
        }

        let baseItems: [URLQueryItem] = {
            var items: [URLQueryItem] = [URLQueryItem(name: "title", value: resolvedTitle)]
            if !mergedLabels.isEmpty {
                items.append(URLQueryItem(name: "labels", value: mergedLabels.joined(separator: ",")))
            }
            return items
        }()

        let built = buildLengthBoundedURL(
            baseURL: config.issueURL,
            baseQueryItems: baseItems,
            bodyQueryName: "body",
            fullBody: sanitizedMarkdown,
            maxURLLength: config.maxGitHubURLLength,
            locale: locale
        )

        return GitHubIssueLaunchPlan(
            url: built.url,
            fullMarkdown: sanitizedMarkdown,
            wasTruncated: built.wasTruncated,
            copiedFullReportToClipboard: false,
            openedURL: false
        )
    }

    public static func buildMailtoPlan(
        config: FeedbackConfig,
        draft: IssueReportDraft,
        fullMarkdown: String,
        locale: ModaLocale = .shared,
        homeDirectory: String = NSHomeDirectory()
    ) -> MailtoLaunchPlan? {
        guard let email = config.supportEmail, !email.isEmpty else { return nil }
        var baseComponents = URLComponents()
        baseComponents.scheme = "mailto"
        baseComponents.path = email
        guard let baseURL = baseComponents.url else { return nil }

        let sanitizedMarkdown = DiagnosticRedactor.sanitizeMultilineText(fullMarkdown, home: homeDirectory)
        let subject = resolvedSubject(config: config, draft: draft, locale: locale, homeDirectory: homeDirectory)

        let built = buildLengthBoundedURL(
            baseURL: baseURL,
            baseQueryItems: [URLQueryItem(name: "subject", value: subject)],
            bodyQueryName: "body",
            fullBody: sanitizedMarkdown,
            maxURLLength: config.maxMailtoURLLength,
            locale: locale
        )

        return MailtoLaunchPlan(
            url: built.url,
            fullMarkdown: sanitizedMarkdown,
            wasTruncated: built.wasTruncated,
            copiedFullReportToClipboard: false,
            openedURL: false
        )
    }

    @MainActor
    public static func copyMarkdown(
        _ markdown: String,
        homeDirectory: String = NSHomeDirectory(),
        pasteboardWriter: @MainActor (String) -> Void = defaultPasteboardWriter
    ) {
        let sanitized = DiagnosticRedactor.sanitizeMultilineText(markdown, home: homeDirectory)
        pasteboardWriter(sanitized)
    }

    @MainActor
    @discardableResult
    public static func openGitHubIssue(
        config: FeedbackConfig,
        draft: IssueReportDraft,
        fullMarkdown: String,
        locale: ModaLocale = .shared,
        homeDirectory: String = NSHomeDirectory(),
        pasteboardWriter: @MainActor (String) -> Void = defaultPasteboardWriter,
        urlOpener: @MainActor (URL) -> Bool = defaultURLOpener
    ) -> GitHubIssueLaunchPlan {
        let plan = buildGitHubIssuePlan(
            config: config,
            draft: draft,
            fullMarkdown: fullMarkdown,
            locale: locale,
            homeDirectory: homeDirectory
        )
        var copied = false
        if plan.wasTruncated {
            pasteboardWriter(plan.fullMarkdown)
            copied = true
        }
        let opened = urlOpener(plan.url)
        return GitHubIssueLaunchPlan(
            url: plan.url,
            fullMarkdown: plan.fullMarkdown,
            wasTruncated: plan.wasTruncated,
            copiedFullReportToClipboard: copied,
            openedURL: opened
        )
    }

    @MainActor
    @discardableResult
    public static func openFeedbackEmail(
        config: FeedbackConfig,
        draft: IssueReportDraft,
        fullMarkdown: String,
        locale: ModaLocale = .shared,
        homeDirectory: String = NSHomeDirectory(),
        pasteboardWriter: @MainActor (String) -> Void = defaultPasteboardWriter,
        urlOpener: @MainActor (URL) -> Bool = defaultURLOpener
    ) -> MailtoLaunchPlan? {
        guard let plan = buildMailtoPlan(
            config: config,
            draft: draft,
            fullMarkdown: fullMarkdown,
            locale: locale,
            homeDirectory: homeDirectory
        ) else {
            return nil
        }
        var copied = false
        if plan.wasTruncated {
            pasteboardWriter(plan.fullMarkdown)
            copied = true
        }
        let opened = urlOpener(plan.url)
        return MailtoLaunchPlan(
            url: plan.url,
            fullMarkdown: plan.fullMarkdown,
            wasTruncated: plan.wasTruncated,
            copiedFullReportToClipboard: copied,
            openedURL: opened
        )
    }

    @MainActor
    public static func defaultPasteboardWriter(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @MainActor
    public static func defaultURLOpener(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    private static func resolvedSubject(
        config: FeedbackConfig,
        draft: IssueReportDraft,
        locale: ModaLocale,
        homeDirectory: String
    ) -> String {
        let cleanTitle = DiagnosticRedactor.sanitizeValue(draft.title, maxLength: 120, home: homeDirectory)
        if !cleanTitle.isEmpty {
            return cleanTitle
        }
        return "[\(config.appName)] \(draft.category.title(in: locale))"
    }

    private static func makeURL(
        baseURL: URL,
        baseQueryItems: [URLQueryItem],
        bodyQueryName: String,
        bodyValue: String?
    ) -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: baseQueryItems)
        if let bodyValue {
            items.append(URLQueryItem(name: bodyQueryName, value: bodyValue))
        }
        components.queryItems = items
        if let encodedQuery = components.percentEncodedQuery {
            components.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url ?? baseURL
    }

    private static func buildLengthBoundedURL(
        baseURL: URL,
        baseQueryItems: [URLQueryItem],
        bodyQueryName: String,
        fullBody: String,
        maxURLLength: Int,
        locale: ModaLocale
    ) -> (url: URL, wasTruncated: Bool) {
        let fullURL = makeURL(
            baseURL: baseURL,
            baseQueryItems: baseQueryItems,
            bodyQueryName: bodyQueryName,
            bodyValue: fullBody
        )
        if fullURL.absoluteString.utf8.count <= maxURLLength {
            return (fullURL, false)
        }

        let truncationNotice = locale.language == .chinese
            ? "\n\n---\n> 报告较长已自动截断，完整脱敏报告已复制到剪贴板，请直接粘贴替换此处。"
            : "\n\n---\n> Report truncated due to URL length limit. The full redacted report has been copied to your clipboard—please paste it here."

        let noticeOnlyURL = makeURL(
            baseURL: baseURL,
            baseQueryItems: baseQueryItems,
            bodyQueryName: bodyQueryName,
            bodyValue: truncationNotice.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if noticeOnlyURL.absoluteString.utf8.count > maxURLLength {
            let shortNotice = "[Truncated - paste from clipboard]"
            let shortURL = makeURL(
                baseURL: baseURL,
                baseQueryItems: baseQueryItems,
                bodyQueryName: bodyQueryName,
                bodyValue: shortNotice
            )
            if shortURL.absoluteString.utf8.count <= maxURLLength {
                return (shortURL, true)
            }
            let noBodyURL = makeURL(
                baseURL: baseURL,
                baseQueryItems: baseQueryItems,
                bodyQueryName: bodyQueryName,
                bodyValue: nil
            )
            return (noBodyURL, true)
        }

        let characters = Array(fullBody)
        var low = 0
        var high = characters.count
        var bestURL = noticeOnlyURL

        while low <= high {
            let mid = (low + high) / 2
            let candidateBody: String
            if mid == 0 {
                candidateBody = truncationNotice.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                candidateBody = String(characters.prefix(mid)) + "…" + truncationNotice
            }
            let candidateURL = makeURL(
                baseURL: baseURL,
                baseQueryItems: baseQueryItems,
                bodyQueryName: bodyQueryName,
                bodyValue: candidateBody
            )
            if candidateURL.absoluteString.utf8.count <= maxURLLength {
                bestURL = candidateURL
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        return (bestURL, true)
    }
}
