import Foundation
import ModaAppCore

public enum ModaDiagnosticsLocalization {
    public static let table = ModaModuleLocalization(
        domain: "ModaDiagnostics",
        english: [
            "诊断与反馈": "Diagnostics & Feedback",
            "问题反馈": "Feedback",
            "反馈问题": "Report an Issue",
            "反馈问题…": "Report an Issue…",
            "反馈与问题报告": "Feedback & Issue Report",
            "反馈问题或提供改进建议，诊断信息会自动脱敏。": "Report an issue or share a suggestion. Diagnostics are automatically redacted.",
            "填写说明并附上脱敏环境与错误日志。": "Describe an issue with redacted environment and error logs.",
            "报告会自动脱敏用户路径、邮箱与凭据。": "User paths, emails, and credentials are automatically redacted.",
            "诊断信息仅保存在本机，已自动脱敏路径与凭据，发送前可自行检查。": "Diagnostics stay local with paths and credentials redacted. You can inspect the archive before sharing.",
            "诊断包": "Diagnostic Bundle",
            "打包脱敏后的环境信息、错误日志与诊断快照，便于离线排查。": "Package redacted environment info, error logs, and diagnostic snapshots for offline troubleshooting.",
            "导出诊断包…": "Export Diagnostics…",
            "导出诊断报告": "Export Diagnostic Report",
            "导出诊断报告…": "Export Diagnostic Report…",
            "正在导出诊断包…": "Exporting diagnostic bundle…",
            "环境摘要": "Environment Summary",
            "复制环境摘要": "Copy Environment Summary",
            "复制环境信息": "Copy Environment Info",
            "复制 Markdown": "Copy Markdown",
            "复制报告": "Copy Report",
            "更多": "More",
            "更多操作": "More Actions",
            "提交 GitHub Issue": "Open GitHub Issue",
            "发送邮件": "Send Email",
            "类型": "Category",
            "问题标题": "Title",
            "简述遇到的问题或建议": "Brief summary of the issue or suggestion",
            "问题描述": "Description",
            "请描述现象、触发条件或建议内容": "Describe what happened or what you would like to suggest",
            "补充详细排查信息（可选）": "Additional Troubleshooting Details (Optional)",
            "复现细节": "Reproduction Details",
            "复现步骤": "Steps to Reproduce",
            "预期结果": "Expected Result",
            "实际结果": "Actual Result",
            "附加信息": "Included Context",
            "附带脱敏诊断信息": "Include Redacted Diagnostics",
            "包含环境摘要、近期错误日志与应用诊断状态。": "Includes environment summary, recent errors, and app diagnostic snapshot.",
            "自定义附带内容": "Customize Included Data",
            "包含环境信息": "Include Environment Summary",
            "包含最近错误日志": "Include Recent Errors",
            "包含应用诊断快照": "Include App Diagnostics",
            "问题报告": "Issue Report",
            "功能建议": "Feature Request",
            "性能或卡顿": "Performance",
            "其他反馈": "Other",
            "环境信息": "Environment",
            "最近错误": "Recent Errors",
            "暂无近期错误": "No recent errors",
            "近期 %ld 条错误": "%ld recent errors",
            "已复制环境摘要": "Environment summary copied.",
            "已复制环境信息": "Environment info copied.",
            "已复制脱敏报告": "Redacted report copied.",
            "已导出诊断包": "Diagnostic bundle exported.",
            "已打开 GitHub Issue 页面": "Opened GitHub Issue page.",
            "已打开邮件客户端": "Opened mail client.",
            "无法打开目标链接。": "Unable to open the destination link.",
            "报告较长，已截断链接并将完整报告复制到剪贴板，请直接粘贴。": "Report was too long for the URL; the full redacted report was copied to your clipboard—please paste it.",
            "诊断包压缩失败（错误码 %ld）。": "Failed to compress diagnostic bundle (exit code %ld).",
            "附件文件名无效：%@": "Invalid attachment file name: %@",
            "诊断包检测到未脱敏敏感信息（%@：%@）。": "Sensitive data detected in diagnostic bundle (%@: %@).",
        ]
    )

    public static func register() {
        table.register()
    }

    public static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }

    public static func format(_ key: String, in locale: ModaLocale = .shared, _ arguments: CVarArg...) -> String {
        table.format(key, in: locale, arguments: arguments)
    }
}
