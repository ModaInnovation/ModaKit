import Foundation

public struct DiagnosticKeyValue: Codable, Equatable, Sendable, Hashable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct DiagnosticSection: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let items: [DiagnosticKeyValue]
    public let markdownBody: String?

    public init(
        id: String? = nil,
        title: String,
        items: [DiagnosticKeyValue] = [],
        markdownBody: String? = nil
    ) {
        self.id = id ?? DiagnosticCenter.sanitizedSlug(title)
        self.title = title
        self.items = items
        self.markdownBody = markdownBody
    }

    public init(
        id: String? = nil,
        title: String,
        pairs: [(String, String)],
        markdownBody: String? = nil
    ) {
        self.init(
            id: id,
            title: title,
            items: pairs.map { DiagnosticKeyValue(key: $0.0, value: $0.1) },
            markdownBody: markdownBody
        )
    }

    public func sanitized(home: String = NSHomeDirectory()) -> DiagnosticSection {
        let cleanTitle = DiagnosticRedactor.sanitizeValue(title, maxLength: 80, home: home)
        let cleanItems = items.compactMap { item -> DiagnosticKeyValue? in
            guard !DiagnosticRedactor.isSensitiveKey(item.key) else { return nil }
            return DiagnosticKeyValue(
                key: DiagnosticRedactor.sanitizeValue(item.key, maxLength: 64, home: home),
                value: DiagnosticRedactor.sanitizeValue(item.value, maxLength: 240, home: home)
            )
        }
        let cleanBody = markdownBody.map {
            DiagnosticRedactor.sanitizeMultilineText($0, home: home).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return DiagnosticSection(
            id: id,
            title: cleanTitle,
            items: cleanItems,
            markdownBody: (cleanBody?.isEmpty == true) ? nil : cleanBody
        )
    }

    public func markdown(home: String = NSHomeDirectory()) -> String {
        let clean = sanitized(home: home)
        var lines: [String] = ["### \(clean.title)"]
        for item in clean.items {
            lines.append("- \(item.key): \(item.value)")
        }
        if let body = clean.markdownBody, !body.isEmpty {
            if !clean.items.isEmpty {
                lines.append("")
            }
            lines.append(body)
        }
        return lines.joined(separator: "\n")
    }
}

public struct DiagnosticAttachment: Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case json
        case text
        case markdown
        case binary
    }

    public let fileName: String
    public let data: Data
    public let kind: Kind

    public init(fileName: String, data: Data, kind: Kind) {
        self.fileName = fileName
        self.data = data
        self.kind = kind
    }

    public static func json<T: Encodable>(
        fileName: String,
        value: T
    ) throws -> DiagnosticAttachment {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return DiagnosticAttachment(fileName: fileName, data: data, kind: .json)
    }

    public static func text(fileName: String, content: String) -> DiagnosticAttachment {
        DiagnosticAttachment(fileName: fileName, data: Data(content.utf8), kind: .text)
    }

    public static func markdown(fileName: String, content: String) -> DiagnosticAttachment {
        DiagnosticAttachment(fileName: fileName, data: Data(content.utf8), kind: .markdown)
    }

    public static func binary(fileName: String, data: Data) -> DiagnosticAttachment {
        DiagnosticAttachment(fileName: fileName, data: data, kind: .binary)
    }
}

public protocol DiagnosticContributor {
    func diagnosticSections() -> [DiagnosticSection]
    func diagnosticAttachments() -> [DiagnosticAttachment]
}

public extension DiagnosticContributor {
    func diagnosticSections() -> [DiagnosticSection] { [] }
    func diagnosticAttachments() -> [DiagnosticAttachment] { [] }
}
