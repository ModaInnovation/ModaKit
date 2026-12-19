import AppKit
import Foundation
import ModaAppCore
import UniformTypeIdentifiers

public enum DiagnosticExportError: LocalizedError, Equatable, Sendable {
    case invalidAttachmentFileName(String)
    case sensitiveDataDetected(fileName: String, reason: String)
    case compressionFailed(Int32)

    public var errorDescription: String? {
        localizedDescription(in: .shared)
    }

    public func localizedDescription(in locale: ModaLocale) -> String {
        switch self {
        case .invalidAttachmentFileName(let name):
            return locale.format("附件文件名无效：%@", arguments: [name])
        case .sensitiveDataDetected(let fileName, let reason):
            return locale.format("诊断包检测到未脱敏敏感信息（%@：%@）。", arguments: [fileName, reason])
        case .compressionFailed(let status):
            return locale.format("诊断包压缩失败（错误码 %ld）。", arguments: [Int(status)])
        }
    }
}

public enum DiagnosticBundleExporter {
    public static let reservedFileNames: Set<String> = [
        "environment.json",
        "sections.json",
        "runtime.log",
        "report.md",
    ]

    public static func defaultArchiveName(
        appName: String? = nil,
        bundle: Bundle = .main,
        now: Date = Date()
    ) -> String {
        let resolved = DiagnosticCenter.sanitizedFolderName(
            DiagnosticCenter.resolvedAppName(bundle: bundle, appName: appName)
        )
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(resolved)-diagnostics-\(formatter.string(from: now)).zip"
    }

    public static func validateAttachmentFileName(
        _ fileName: String,
        existingNames: Set<String> = []
    ) throws -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == fileName,
              trimmed != ".",
              trimmed != "..",
              !trimmed.hasPrefix("."),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              !trimmed.contains("..") else {
            throw DiagnosticExportError.invalidAttachmentFileName(fileName)
        }
        for scalar in trimmed.unicodeScalars where CharacterSet.controlCharacters.contains(scalar) {
            throw DiagnosticExportError.invalidAttachmentFileName(fileName)
        }
        let lowered = trimmed.lowercased()
        if reservedFileNames.contains(lowered) || existingNames.contains(lowered) {
            throw DiagnosticExportError.invalidAttachmentFileName(fileName)
        }
        return trimmed
    }

    internal static func makeStagingDirectory(
        fileManager: FileManager = .default,
        baseDirectory: URL? = nil
    ) throws -> URL {
        let base = baseDirectory ?? fileManager.temporaryDirectory
        let staging = base.appendingPathComponent("moda-diag-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(
            at: staging,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        return staging
    }

    public static func exportArchive(
        environment: DiagnosticEnvironment,
        logText: String,
        sections: [DiagnosticSection] = [],
        attachments: [DiagnosticAttachment] = [],
        reportMarkdown: String? = nil,
        to destinationURL: URL,
        compressorPath: String = "/usr/bin/ditto",
        homeDirectory: String = NSHomeDirectory()
    ) throws {
        let fm = FileManager.default
        let staging = try makeStagingDirectory(fileManager: fm)
        defer { try? fm.removeItem(at: staging) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        let cleanEnvironment = environment.sanitized(home: homeDirectory)
        let envData = try encoder.encode(cleanEnvironment)
        let envURL = staging.appendingPathComponent("environment.json")
        try envData.write(to: envURL, options: .atomic)

        let cleanSections = sections.map { $0.sanitized(home: homeDirectory) }
        if !cleanSections.isEmpty {
            let sectionsData = try encoder.encode(cleanSections)
            try sectionsData.write(to: staging.appendingPathComponent("sections.json"), options: .atomic)
        }

        let cleanLog = DiagnosticRedactor.sanitizeLogText(logText, home: homeDirectory)
        try Data(cleanLog.utf8).write(to: staging.appendingPathComponent("runtime.log"), options: .atomic)

        let markdownText: String
        if let reportMarkdown, !reportMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            markdownText = DiagnosticRedactor.sanitizeMultilineText(reportMarkdown, home: homeDirectory)
        } else {
            var parts = ["# \(cleanEnvironment.appName) Diagnostics", "## Environment", cleanEnvironment.markdownSummary()]
            for section in cleanSections {
                parts.append(section.markdown(home: homeDirectory))
            }
            markdownText = parts.joined(separator: "\n\n") + "\n"
        }
        try Data(markdownText.utf8).write(to: staging.appendingPathComponent("report.md"), options: .atomic)

        var usedAttachmentNames: Set<String> = []
        var textFilesToVerify: [String] = ["environment.json", "runtime.log", "report.md"]
        if !cleanSections.isEmpty {
            textFilesToVerify.append("sections.json")
        }

        let standardizedStaging = staging.standardizedFileURL
        for attachment in attachments {
            let safeName = try validateAttachmentFileName(attachment.fileName, existingNames: usedAttachmentNames)
            let targetURL = staging.appendingPathComponent(safeName).standardizedFileURL
            guard targetURL.deletingLastPathComponent() == standardizedStaging else {
                throw DiagnosticExportError.invalidAttachmentFileName(attachment.fileName)
            }
            usedAttachmentNames.insert(safeName.lowercased())

            let outputData: Data
            switch attachment.kind {
            case .json:
                if let sanitizedJSON = DiagnosticRedactor.sanitizeJSONData(attachment.data, home: homeDirectory) {
                    outputData = sanitizedJSON
                } else {
                    let rawText = String(decoding: attachment.data, as: UTF8.self)
                    outputData = Data(DiagnosticRedactor.sanitizeMultilineText(rawText, home: homeDirectory).utf8)
                }
                textFilesToVerify.append(safeName)
            case .text, .markdown:
                let rawText = String(decoding: attachment.data, as: UTF8.self)
                outputData = Data(DiagnosticRedactor.sanitizeMultilineText(rawText, home: homeDirectory).utf8)
                textFilesToVerify.append(safeName)
            case .binary:
                outputData = attachment.data
            }

            try outputData.write(to: targetURL, options: .atomic)
        }

        try verifyNoSensitiveLeaks(in: staging, fileNames: textFilesToVerify, homeDirectory: homeDirectory)

        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let tempZipDir = fm.isWritableFile(atPath: parentDir.path) ? parentDir : fm.temporaryDirectory
        let tempZip = tempZipDir.appendingPathComponent(".moda-diag-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: tempZip) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: compressorPath)
        process.arguments = ["-c", "-k", "--norsrc", staging.path, tempZip.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DiagnosticExportError.compressionFailed(process.terminationStatus)
        }

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempZip, backupItemName: nil, options: [])
        } else {
            do {
                try fm.moveItem(at: tempZip, to: destinationURL)
            } catch {
                try fm.copyItem(at: tempZip, to: destinationURL)
            }
        }
    }

    public static func exportArchive(
        center: DiagnosticCenter = .shared,
        environment: DiagnosticEnvironment? = nil,
        extraSectionsProvider: (() -> [DiagnosticSection])? = nil,
        extraAttachmentsProvider: (() -> [DiagnosticAttachment])? = nil,
        reportMarkdown: String? = nil,
        maxLogBytes: Int = 512 * 1024,
        to destinationURL: URL,
        compressorPath: String = "/usr/bin/ditto",
        homeDirectory: String? = nil
    ) throws {
        let resolvedHome = homeDirectory ?? center.homeDirectory
        let resolvedEnv = environment ?? DiagnosticEnvironment.current(homeDirectory: resolvedHome)
        let logs = center.recentLogs(maxBytes: maxLogBytes)
        let sections = extraSectionsProvider?() ?? []
        let attachments = extraAttachmentsProvider?() ?? []
        try exportArchive(
            environment: resolvedEnv,
            logText: logs,
            sections: sections,
            attachments: attachments,
            reportMarkdown: reportMarkdown,
            to: destinationURL,
            compressorPath: compressorPath,
            homeDirectory: resolvedHome
        )
    }

    public static func verifyNoSensitiveLeaks(
        in directoryURL: URL,
        fileNames: [String]? = nil,
        homeDirectory: String = NSHomeDirectory()
    ) throws {
        let names: [String]
        if let fileNames {
            names = fileNames
        } else {
            names = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        }
        for name in names {
            let fileURL = directoryURL.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8) else {
                continue
            }
            if let reason = DiagnosticRedactor.detectSensitiveLeak(in: text, home: homeDirectory) {
                throw DiagnosticExportError.sensitiveDataDetected(fileName: name, reason: reason)
            }
        }
    }

    @MainActor
    public static func presentSavePanel(
        appName: String? = nil,
        center: DiagnosticCenter = .shared,
        environment: DiagnosticEnvironment? = nil,
        extraSectionsProvider: (() -> [DiagnosticSection])? = nil,
        extraAttachmentsProvider: (() -> [DiagnosticAttachment])? = nil,
        reportMarkdown: String? = nil,
        locale: ModaLocale = .shared,
        revealInFinder: Bool = true
    ) -> Result<URL?, Error> {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = defaultArchiveName(appName: appName)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = locale.localized("导出诊断报告")
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return .success(nil) }
        do {
            try exportArchive(
                center: center,
                environment: environment,
                extraSectionsProvider: extraSectionsProvider,
                extraAttachmentsProvider: extraAttachmentsProvider,
                reportMarkdown: reportMarkdown,
                to: url
            )
            if revealInFinder {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            center.info(category: "diagnostics", event: "bundle_exported")
            return .success(url)
        } catch {
            center.recordError(error, category: "diagnostics", event: "bundle_export_failed")
            return .failure(error)
        }
    }
}
