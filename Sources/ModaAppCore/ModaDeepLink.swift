import Foundation

public enum ModaAppScheme: String, CaseIterable, Equatable, Hashable, Sendable {
    case modashot, modaclean, modatile, modahub, modabar, modapaste, modanitor, modazip, modatodo
}

public enum ModaDeepLinkError: Error, Equatable, Sendable {
    case invalidURL, unsupportedScheme(String), invalidAction(String), unsafeComponent(String)
}

public struct ModaDeepLink: Equatable, Hashable, Sendable {
    public static let maxURLLength = 4096
    private static let maxDecodeDepth = 16
    private static let allowedLoopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let actionPattern = #"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"#
    private static let queryNamePattern = #"^[A-Za-z0-9_.-]{1,64}$"#
    private static let schemePrefixPattern = #"^[A-Za-z][A-Za-z0-9+.-]*:"#

    public let scheme: ModaAppScheme
    public let action: String
    public let pathSegments: [String]
    public let queryItems: [URLQueryItem]
    public let url: URL

    public init(
        scheme: ModaAppScheme, action: String, pathSegments: [String] = [], queryItems: [URLQueryItem] = []
    ) throws {
        try Self.validateAction(action)
        for seg in pathSegments { try Self.validatePathSegment(decoded: seg) }
        for item in queryItems {
            try Self.validateQueryName(item.name)
            if let value = item.value { try Self.validateQueryValue(value) }
        }
        self.scheme = scheme; self.action = action; self.pathSegments = pathSegments; self.queryItems = queryItems
        self.url = try Self.makeURL(scheme: scheme, action: action, pathSegments: pathSegments, queryItems: queryItems)
    }

    public static func build(
        scheme: ModaAppScheme, action: String, pathSegments: [String] = [], queryItems: [URLQueryItem] = []
    ) throws -> URL {
        try ModaDeepLink(scheme: scheme, action: action, pathSegments: pathSegments, queryItems: queryItems).url
    }

    public static func parse(_ url: URL) throws -> ModaDeepLink { try parse(url.absoluteString) }

    public static func parse(_ rawString: String) throws -> ModaDeepLink {
        guard !rawString.isEmpty, rawString.utf8.count <= maxURLLength else { throw ModaDeepLinkError.invalidURL }
        guard !containsControlBytes(rawString), !rawString.contains("\\"), hasValidPercentEscapes(rawString) else {
            throw ModaDeepLinkError.unsafeComponent(rawString)
        }
        guard let components = URLComponents(string: rawString) else { throw ModaDeepLinkError.invalidURL }
        guard components.user == nil, components.password == nil, components.port == nil, components.fragment == nil else {
            throw ModaDeepLinkError.unsafeComponent(rawString)
        }
        guard let rawScheme = components.scheme?.lowercased(), !rawScheme.isEmpty else { throw ModaDeepLinkError.invalidURL }
        guard let scheme = ModaAppScheme(rawValue: rawScheme) else { throw ModaDeepLinkError.unsupportedScheme(rawScheme) }
        guard let authority = rawAuthority(in: rawString), !authority.isEmpty,
              !authority.contains(":"), !authority.contains("@") else {
            throw ModaDeepLinkError.unsafeComponent(rawString)
        }
        let action = components.percentEncodedHost ?? ""
        try validateAction(action)
        let segments = try parsePathSegments(components.percentEncodedPath)
        let queryItems = try parseQueryItems(components.percentEncodedQuery)
        let url = try makeURL(scheme: scheme, action: action, pathSegments: segments, queryItems: queryItems)
        return ModaDeepLink(scheme: scheme, action: action, pathSegments: segments, queryItems: queryItems, url: url)
    }

    public func queryValue(for name: String) -> String? { queryItems.first(where: { $0.name == name })?.value }

    private init(scheme: ModaAppScheme, action: String, pathSegments: [String], queryItems: [URLQueryItem], url: URL) {
        self.scheme = scheme; self.action = action; self.pathSegments = pathSegments; self.queryItems = queryItems; self.url = url
    }

    private static func makeURL(
        scheme: ModaAppScheme, action: String, pathSegments: [String], queryItems: [URLQueryItem]
    ) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme.rawValue; components.percentEncodedHost = action
        if !pathSegments.isEmpty { components.percentEncodedPath = "/" + (try pathSegments.map(encode)).joined(separator: "/") }
        if !queryItems.isEmpty {
            components.percentEncodedQuery = (try queryItems.map { item in
                let k = try encode(item.name)
                return try item.value.map { "\(k)=\(try encode($0))" } ?? k
            }).joined(separator: "&")
        }
        guard let url = components.url, url.absoluteString.utf8.count <= maxURLLength else { throw ModaDeepLinkError.invalidURL }
        return url
    }

    private static func parsePathSegments(_ rawPath: String) throws -> [String] {
        if rawPath.isEmpty || rawPath == "/" { return [] }
        guard rawPath.hasPrefix("/") else { throw ModaDeepLinkError.unsafeComponent(rawPath) }
        return try rawPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map { part in
            let raw = String(part)
            guard !raw.isEmpty, let once = raw.removingPercentEncoding else { throw ModaDeepLinkError.unsafeComponent(raw) }
            try validatePathSegment(decoded: once, raw: raw)
            return once
        }
    }

    private static func parseQueryItems(_ rawQuery: String?) throws -> [URLQueryItem] {
        guard let rawQuery, !rawQuery.isEmpty else { return [] }
        return try rawQuery.split(separator: "&", omittingEmptySubsequences: false).map { pair in
            guard !pair.isEmpty else { throw ModaDeepLinkError.unsafeComponent(rawQuery) }
            let split = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = String(split[0]).removingPercentEncoding else { throw ModaDeepLinkError.unsafeComponent(String(split[0])) }
            try validateQueryName(name)
            guard split.count == 2 else { return URLQueryItem(name: name, value: nil) }
            let rawVal = String(split[1])
            guard let value = rawVal.removingPercentEncoding else { throw ModaDeepLinkError.unsafeComponent(rawVal) }
            try validateQueryValue(rawVal)
            return URLQueryItem(name: name, value: value)
        }
    }

    private static func validateAction(_ action: String) throws {
        guard action.range(of: actionPattern, options: .regularExpression) != nil else {
            throw ModaDeepLinkError.invalidAction(action)
        }
    }

    private static func validateQueryName(_ name: String) throws {
        guard name.range(of: queryNamePattern, options: .regularExpression) != nil, name != ".", !name.contains("..") else {
            throw ModaDeepLinkError.unsafeComponent(name)
        }
    }

    private static func validatePathSegment(decoded: String, raw: String? = nil) throws {
        guard !decoded.isEmpty, decoded.count <= 128 else {
            throw ModaDeepLinkError.unsafeComponent(raw ?? decoded)
        }
        for layer in [decoded] + (try decodedLayers(of: raw ?? decoded)) {
            if containsControlBytes(layer) || layer.contains("/") || layer.contains("\\")
                || layer.contains(":") || layer == "." || layer.contains("..") {
                throw ModaDeepLinkError.unsafeComponent(raw ?? decoded)
            }
        }
    }

    private static func validateQueryValue(_ value: String) throws {
        for layer in try decodedLayers(of: value) {
            if containsControlBytes(layer) || layer.contains("\\") || hasTraversalSegment(layer) {
                throw ModaDeepLinkError.unsafeComponent(value)
            }
            let trimmed = layer.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("//") { throw ModaDeepLinkError.unsafeComponent(value) }
            if let range = trimmed.range(of: schemePrefixPattern, options: .regularExpression) {
                let nestedScheme = String(trimmed[range].dropLast()).lowercased()
                guard (nestedScheme == "http" || nestedScheme == "https"),
                      let authority = rawAuthority(in: trimmed), hasValidOptionalPort(authority),
                      let nested = URLComponents(string: trimmed),
                      nested.user == nil, nested.password == nil,
                      let rawHost = nested.host?.lowercased(), allowedLoopbackHosts.contains(rawHost),
                      !hasTraversalSegment(nested.path), !nested.path.contains("\\"), !containsControlBytes(nested.path) else {
                    throw ModaDeepLinkError.unsafeComponent(value)
                }
            }
        }
    }

    private static func decodedLayers(of raw: String) throws -> [String] {
        var layers = [raw], current = raw
        for _ in 0..<maxDecodeDepth {
            guard current.contains("%"), let next = current.removingPercentEncoding, next != current else { return layers }
            layers.append(next); current = next
        }
        if current.contains("%"), let next = current.removingPercentEncoding, next != current {
            throw ModaDeepLinkError.unsafeComponent(raw)
        }
        return layers
    }

    private static func rawAuthority(in urlString: String) -> Substring? {
        guard let sep = urlString.range(of: "://") else { return nil }
        let rest = urlString[sep.upperBound...]
        let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
        return rest[..<end]
    }

    private static func hasValidOptionalPort(_ authority: Substring) -> Bool {
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return false }
            let after = authority[authority.index(after: close)...]
            if after.isEmpty { return true }
            guard after.hasPrefix(":") else { return false }
            let port = after.dropFirst()
            return !port.isEmpty && port.utf8.allSatisfy { (0x30...0x39).contains($0) }
        }
        guard let colon = authority.firstIndex(of: ":") else { return true }
        let port = authority[authority.index(after: colon)...]
        return !port.isEmpty && port.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }

    private static func hasTraversalSegment(_ text: String) -> Bool {
        text == ".." || text.contains("../") || text.contains("..\\")
            || text.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }

    private static func containsControlBytes(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func hasValidPercentEscapes(_ text: String) -> Bool {
        let bytes = Array(text.utf8); var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25 {
                guard i + 2 < bytes.count, isHex(bytes[i + 1]), isHex(bytes[i + 2]) else { return false }
                i += 3
            } else { i += 1 }
        }
        return true
    }

    private static func isHex(_ b: UInt8) -> Bool {
        (0x30...0x39).contains(b) || (0x41...0x46).contains(b) || (0x61...0x66).contains(b)
    }

    private static func encode(_ value: String) throws -> String {
        guard let out = value.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw ModaDeepLinkError.unsafeComponent(value)
        }
        return out
    }
}
