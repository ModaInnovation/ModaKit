import AppKit
import Combine
import CryptoKit
import Foundation
import os

// MARK: - Installation Discovery (LaunchServices only, no subprocesses)

public protocol ModaAppInstallationChecking: Sendable {
    func installedAppURL(for product: ModaEcosystemProduct) -> URL?
}

public struct WorkspaceAppInstallationChecker: ModaAppInstallationChecking {
    private static let excludedPathFragments: [String] = [
        "/.Trash/",
        "/Volumes/",
        "/DerivedData/",
        "/.build/",
        "/tmp/",
        "/private/tmp/",
        "/private/var/folders/",
        "/var/folders/",
    ]

    private let workspaceLookup: @Sendable (String) -> URL?
    private let fallbackDirectories: [URL]

    public init() {
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        self.init(
            workspaceLookup: { bundleID in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            },
            fallbackDirectories: [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                userApplications,
            ]
        )
    }

    internal init(
        workspaceLookup: @escaping @Sendable (String) -> URL?,
        fallbackDirectories: [URL]
    ) {
        self.workspaceLookup = workspaceLookup
        self.fallbackDirectories = fallbackDirectories
    }

    public static func isValidInstalledAppURL(
        _ url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard url.isFileURL else { return false }
        let standardized = url.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app" else { return false }

        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        let pathsToCheck = [standardized.path, resolved.path]
        for path in pathsToCheck {
            let candidate = path.hasSuffix("/") ? path : path + "/"
            if excludedPathFragments.contains(where: { candidate.contains($0) }) {
                return false
            }
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        return true
    }

    public func installedAppURL(for product: ModaEcosystemProduct) -> URL? {
        if let url = workspaceLookup(product.bundleID),
           Self.isValidInstalledAppURL(url) {
            return url
        }

        let fileManager = FileManager.default
        let expectedBundleID = product.bundleID.lowercased()
        for directory in fallbackDirectories {
            let candidate = directory.appendingPathComponent("\(product.displayName).app", isDirectory: true)
            guard Self.isValidInstalledAppURL(candidate, fileManager: fileManager),
                  let actualBundleID = Self.readBundleIdentifier(at: candidate),
                  actualBundleID.lowercased() == expectedBundleID else {
                continue
            }
            return candidate
        }
        return nil
    }

    private static func readBundleIdentifier(at appURL: URL) -> String? {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any],
              let bundleID = dict["CFBundleIdentifier"] as? String else {
            return nil
        }
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Snapshot & Routing Models

public struct ModaEcosystemSnapshot: Equatable, Sendable {
    public let products: [ModaEcosystemProduct]
    public let currentSlug: String?
    public let installedURLsBySlug: [String: URL]
    public let checkedAt: Date

    public init(
        products: [ModaEcosystemProduct] = ModaEcosystemCatalog.builtinProducts,
        currentSlug: String? = nil,
        installedURLsBySlug: [String: URL] = [:],
        checkedAt: Date = Date()
    ) {
        self.products = products
        self.currentSlug = currentSlug
        self.installedURLsBySlug = installedURLsBySlug
        self.checkedAt = checkedAt
    }

    public var hubURL: URL? {
        installedURLsBySlug[ModaEcosystemCatalog.hub.slug]
    }

    public var isHubInstalled: Bool {
        hubURL != nil
    }

    public func isInstalled(_ slug: String) -> Bool {
        installedURLsBySlug[slug] != nil
    }

    public func installedURL(for slug: String) -> URL? {
        installedURLsBySlug[slug]
    }
}

public enum ModaEcosystemSlot: String, Equatable, Hashable, Sendable {
    case update = "update"
    case moreApps = "more_apps"
}

public enum ModaEcosystemActionDestination: Equatable, Sendable {
    case openInHub(URL)
    case openWebDownload(URL)
    case openInstalledApp(URL)
}

// MARK: - Recommender

public struct ModaEcosystemRecommender: Sendable {
    public init() {}

    public func uninstalledSiblings(in snapshot: ModaEcosystemSnapshot) -> [ModaEcosystemProduct] {
        let current = snapshot.currentSlug?.lowercased()
        let filtered = snapshot.products.filter { product in
            !product.isHub
                && product.slug.lowercased() != current
                && !snapshot.isInstalled(product.slug)
        }
        return sortByAffinity(filtered, currentSlug: current)
    }

    public func orderedAppsForMoreApps(in snapshot: ModaEcosystemSnapshot) -> [ModaEcosystemProduct] {
        let current = snapshot.currentSlug?.lowercased()
        let nonHub = snapshot.products.filter { !$0.isHub }
        let uninstalled = sortByAffinity(
            nonHub.filter { $0.slug.lowercased() != current && !snapshot.isInstalled($0.slug) },
            currentSlug: current
        )
        let installed = sortByAffinity(
            nonHub.filter { $0.slug.lowercased() != current && snapshot.isInstalled($0.slug) },
            currentSlug: current
        )
        let selfApp = nonHub.filter { $0.slug.lowercased() == current }
        return uninstalled + installed + selfApp
    }

    public func recommendedProduct(
        in snapshot: ModaEcosystemSnapshot,
        date: Date = Date(),
        rotationOffset: Int = 0
    ) -> ModaEcosystemProduct? {
        if snapshot.currentSlug?.lowercased() == ModaEcosystemCatalog.hub.slug {
            return nil
        }

        let candidates = uninstalledSiblings(in: snapshot)
        if !candidates.isEmpty {
            let count = candidates.count
            let bucketDouble = floor(date.timeIntervalSince1970 / (2 * 86_400))
            let dayBucket: Int
            if bucketDouble.isFinite, bucketDouble >= Double(Int.min), bucketDouble < Double(Int.max) {
                dayBucket = Int(bucketDouble)
            } else {
                dayBucket = 0
            }
            let bucketMod = ((dayBucket % count) + count) % count
            let offsetMod = ((rotationOffset % count) + count) % count
            return candidates[(bucketMod + offsetMod) % count]
        }

        if !snapshot.isHubInstalled {
            return snapshot.products.first(where: { $0.isHub }) ?? ModaEcosystemCatalog.hub
        }

        return nil
    }

    public func destination(
        for product: ModaEcosystemProduct,
        in snapshot: ModaEcosystemSnapshot,
        slot: ModaEcosystemSlot,
        locale: ModaLocale = .shared
    ) -> ModaEcosystemActionDestination {
        if product.isHub {
            if let hubURL = snapshot.hubURL {
                return .openInstalledApp(hubURL)
            }
            return .openWebDownload(
                Self.buildDownloadURL(slug: nil, currentSlug: snapshot.currentSlug, slot: slot, locale: locale)
            )
        }

        if let installedURL = snapshot.installedURL(for: product.slug) {
            return .openInstalledApp(installedURL)
        }

        if snapshot.isHubInstalled,
           let hubDeepLink = try? ModaDeepLink.build(
               scheme: .modahub,
               action: "install",
               pathSegments: [product.slug]
           ) {
            return .openInHub(hubDeepLink)
        }

        return .openWebDownload(
            Self.buildDownloadURL(slug: product.slug, currentSlug: snapshot.currentSlug, slot: slot, locale: locale)
        )
    }

    public func websiteURL(
        currentSlug: String?,
        slot: ModaEcosystemSlot,
        locale: ModaLocale = .shared
    ) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "modainnovation.com"
        components.path = locale.language == .chinese ? "/zh" : ""
        components.queryItems = Self.trackingQueryItems(currentSlug: currentSlug, slot: slot)
        return components.url ?? URL(string: "https://modainnovation.com")!
    }

    private func sortByAffinity(
        _ products: [ModaEcosystemProduct],
        currentSlug: String?
    ) -> [ModaEcosystemProduct] {
        let order = ModaEcosystemCatalog.affinityOrder(for: currentSlug ?? "")
        let rankMap = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let fallbackBase = order.count
        return products.enumerated().sorted { lhs, rhs in
            let lRank = rankMap[lhs.element.slug.lowercased()] ?? fallbackBase
            let rRank = rankMap[rhs.element.slug.lowercased()] ?? fallbackBase
            if lRank != rRank {
                return lRank < rRank
            }
            if lRank == fallbackBase {
                if lhs.offset != rhs.offset {
                    return lhs.offset < rhs.offset
                }
                return lhs.element.slug < rhs.element.slug
            }
            return lhs.element.slug < rhs.element.slug
        }.map(\.element)
    }

    private static func buildDownloadURL(
        slug: String?,
        currentSlug: String?,
        slot: ModaEcosystemSlot,
        locale: ModaLocale
    ) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "modainnovation.com"
        let localeSuffix = locale.language == .chinese ? "/zh" : ""
        if let slug, !slug.isEmpty {
            components.path = "/downloads/\(slug)\(localeSuffix)"
        } else {
            components.path = "/downloads\(localeSuffix)"
        }
        components.queryItems = trackingQueryItems(currentSlug: currentSlug, slot: slot)
        return components.url ?? URL(string: "https://modainnovation.com/downloads")!
    }

    private static func trackingQueryItems(
        currentSlug: String?,
        slot: ModaEcosystemSlot
    ) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let trimmed = currentSlug?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            items.append(URLQueryItem(name: "from", value: trimmed))
        }
        items.append(URLQueryItem(name: "slot", value: slot.rawValue))
        return items
    }
}

// MARK: - Remote Signed Catalog Sync (Optional, Privacy-Preserving)

public enum ModaEcosystemRemoteCatalogError: Error, Equatable, Sendable {
    case invalidURL
    case insecureRedirect
    case httpError(Int)
    case responseTooLarge
    case malformedEnvelope
    case incompatibleSchema(String)
    case schemaVersionMismatch(envelope: String, document: String)
    case unknownSigningKey(String)
    case invalidSignature
    case sequenceRollback(previous: UInt64, received: UInt64)
}

private final class EcosystemHTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let blockedInsecureRedirect = OSAllocatedUnfairLock(initialState: false)

    var didBlockInsecureRedirect: Bool {
        blockedInsecureRedirect.withLock { $0 }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let scheme = request.url?.scheme?.lowercased(),
              scheme == "https",
              let host = request.url?.host,
              !host.isEmpty else {
            blockedInsecureRedirect.withLock { $0 = true }
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }
}

public actor ModaEcosystemRemoteCatalog {
    public static let defaultIndexURL = URL(string: "https://modainnovation.com/.well-known/moda/product-index.json")!
    public static let defaultKeyID = "moda-hub-v1"
    public static let defaultPublicKeyBase64 = "nsUxYvOOZ/rQw3nrmCgT54EyyT3JmPk4//MzsrZCENc="
    public static let defaultTrustedKeys: [String: Data] = [
        defaultKeyID: Data(base64Encoded: defaultPublicKeyBase64)!,
    ]
    public static let defaultCacheTTL: TimeInterval = 7 * 24 * 60 * 60
    public static let defaultTimeoutInterval: TimeInterval = 15
    public static let defaultMaxResponseBytes: Int = 4 * 1024 * 1024
    private static let supportedMajorSchemaVersion = 1
    private static let responseReadChunkSize = 16 * 1024
    private static let slugPattern = #"^[a-z0-9][a-z0-9-]{0,63}$"#

    public struct SignedEnvelope: Codable, Equatable, Sendable {
        public let schemaVersion: String
        public let keyID: String
        public let payload: Data
        public let signature: String

        public init(schemaVersion: String, keyID: String, payload: Data, signature: String) {
            self.schemaVersion = schemaVersion
            self.keyID = keyID
            self.payload = payload
            self.signature = signature
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, keyID = "keyId", payload, signature
        }
    }

    internal struct RemoteDocument: Codable, Equatable, Sendable {
        let schemaVersion: String
        let sequence: UInt64
        let generatedAt: Date
        let products: [RemoteProduct]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
            self.sequence = try container.decodeIfPresent(UInt64.self, forKey: .sequence) ?? 0
            self.generatedAt = try container.decode(Date.self, forKey: .generatedAt)
            self.products = try container.decode([RemoteProduct].self, forKey: .products)
        }
    }

    internal struct RemoteProduct: Codable, Equatable, Sendable {
        let schemaVersion: String
        let productId: String
        let bundleId: String
        let slug: String?
        let displayName: String
        let summary: String
        let localizedSummaries: [String: String]?
        let availability: String?
        let iconURL: URL?
        let websiteURL: URL?
        let releaseChannel: String?
    }

    private struct CachedEnvelope: Codable, Sendable {
        let envelope: SignedEnvelope
        let cachedAt: Date
        let acceptedSequence: UInt64
    }

    public static var defaultCacheURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        return base
            .appendingPathComponent("com.modainnovation.shared", isDirectory: true)
            .appendingPathComponent("ecosystem-catalog-v1.json")
    }

    public let indexURL: URL
    public let trustedKeys: [String: Data]
    public let cacheURL: URL
    public let cacheTTL: TimeInterval
    public let timeoutInterval: TimeInterval
    public let maxResponseBytes: Int
    private let fetcher: @Sendable (URL, TimeInterval, Int) async throws -> Data
    private let now: @Sendable () -> Date
    private var highestAcceptedSequence: UInt64?

    public init(
        indexURL: URL = ModaEcosystemRemoteCatalog.defaultIndexURL,
        trustedKeys: [String: Data] = ModaEcosystemRemoteCatalog.defaultTrustedKeys,
        cacheURL: URL = ModaEcosystemRemoteCatalog.defaultCacheURL,
        cacheTTL: TimeInterval = ModaEcosystemRemoteCatalog.defaultCacheTTL,
        timeoutInterval: TimeInterval = ModaEcosystemRemoteCatalog.defaultTimeoutInterval,
        maxResponseBytes: Int = ModaEcosystemRemoteCatalog.defaultMaxResponseBytes,
        fetcher: (@Sendable (URL, TimeInterval, Int) async throws -> Data)? = nil,
        now: (@Sendable () -> Date)? = nil
    ) {
        self.indexURL = indexURL
        self.trustedKeys = trustedKeys
        self.cacheURL = cacheURL
        self.cacheTTL = max(0, cacheTTL)
        self.timeoutInterval = max(1, timeoutInterval)
        self.maxResponseBytes = max(1, maxResponseBytes)
        self.fetcher = fetcher ?? { url, timeoutInterval, maxResponseBytes in
            try await Self.defaultFetch(
                url: url,
                timeoutInterval: timeoutInterval,
                maxResponseBytes: maxResponseBytes
            )
        }
        self.now = now ?? { Date() }
    }

    public func loadProducts(allowsNetwork: Bool, forceRefresh: Bool = false) async -> [ModaEcosystemProduct] {
        let cached = readVerifiedCache()
        if let cached {
            highestAcceptedSequence = max(highestAcceptedSequence ?? 0, cached.sequence)
            let age = now().timeIntervalSince(cached.cachedAt)
            if !forceRefresh && age >= 0 && age <= cacheTTL {
                return cached.products
            }
        }

        // Privacy invariant: never make a network request unless explicitly permitted.
        guard allowsNetwork else {
            return []
        }

        do {
            return try await refreshFromNetwork()
        } catch {
            return readVerifiedCache()?.products ?? cached?.products ?? []
        }
    }

    @discardableResult
    public func refreshFromNetwork() async throws -> [ModaEcosystemProduct] {
        let preFetchFloor = maxOptional(highestAcceptedSequence, readVerifiedCache()?.sequence)

        let data = try await fetcher(indexURL, timeoutInterval, maxResponseBytes)
        let verified = try Self.verifyEnvelopeData(data, trustedKeys: trustedKeys)

        let currentFloor = maxOptional(
            maxOptional(preFetchFloor, highestAcceptedSequence),
            readVerifiedCache()?.sequence
        )

        if let currentFloor, verified.document.sequence < currentFloor {
            throw ModaEcosystemRemoteCatalogError.sequenceRollback(
                previous: currentFloor,
                received: verified.document.sequence
            )
        }

        let cachedEntry = CachedEnvelope(
            envelope: verified.envelope,
            cachedAt: now(),
            acceptedSequence: verified.document.sequence
        )
        try writeCache(cachedEntry)
        highestAcceptedSequence = maxOptional(currentFloor, verified.document.sequence)
        return verified.products
    }

    internal func cachedProducts() -> [ModaEcosystemProduct]? {
        readVerifiedCache()?.products
    }

    internal static func signedMessage(payload: Data, schemaVersion: String, keyID: String) -> Data {
        var message = Data("ModaReleaseProtocol|".utf8)
        message.append(Data(schemaVersion.utf8))
        message.append(0)
        message.append(Data(keyID.utf8))
        message.append(0)
        message.append(payload)
        return message
    }

    internal static func verifyEnvelopeData(
        _ data: Data,
        trustedKeys: [String: Data]
    ) throws -> (envelope: SignedEnvelope, document: RemoteDocument, products: [ModaEcosystemProduct]) {
        let decoder = makeDecoder()
        let envelope: SignedEnvelope
        do {
            envelope = try decoder.decode(SignedEnvelope.self, from: data)
        } catch {
            throw ModaEcosystemRemoteCatalogError.malformedEnvelope
        }

        try validateSchemaVersion(envelope.schemaVersion)

        guard let rawKey = trustedKeys[envelope.keyID],
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey) else {
            throw ModaEcosystemRemoteCatalogError.unknownSigningKey(envelope.keyID)
        }

        let message = signedMessage(
            payload: envelope.payload,
            schemaVersion: envelope.schemaVersion,
            keyID: envelope.keyID
        )
        guard let signatureData = Data(base64Encoded: envelope.signature),
              publicKey.isValidSignature(signatureData, for: message) else {
            throw ModaEcosystemRemoteCatalogError.invalidSignature
        }

        guard String(data: envelope.payload, encoding: .utf8) != nil else {
            throw ModaEcosystemRemoteCatalogError.malformedEnvelope
        }

        let document: RemoteDocument
        do {
            document = try decoder.decode(RemoteDocument.self, from: envelope.payload)
        } catch {
            throw ModaEcosystemRemoteCatalogError.malformedEnvelope
        }

        guard envelope.schemaVersion == document.schemaVersion else {
            throw ModaEcosystemRemoteCatalogError.schemaVersionMismatch(
                envelope: envelope.schemaVersion,
                document: document.schemaVersion
            )
        }
        try validateSchemaVersion(document.schemaVersion)
        for product in document.products {
            try validateSchemaVersion(product.schemaVersion)
        }

        let products = document.products.compactMap(mapRemoteProduct)
        return (envelope, document, products)
    }

    private static func validateSchemaVersion(_ raw: String) throws {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let major = Int(parts[0]),
              let minor = Int(parts[1]),
              major == supportedMajorSchemaVersion,
              minor >= 0 else {
            throw ModaEcosystemRemoteCatalogError.incompatibleSchema(raw)
        }
    }

    private static func mapRemoteProduct(_ remote: RemoteProduct) -> ModaEcosystemProduct? {
        let availability = (remote.availability ?? "available").lowercased()
        let channel = (remote.releaseChannel ?? "stable").lowercased()
        guard availability == "available", channel == "stable" else {
            return nil
        }

        guard let slug = deriveSlug(from: remote) else {
            return nil
        }

        let parts = ModaEcosystemCatalog.brandParts(for: remote.displayName)
        let summaryZH = remote.localizedSummaries?["zh-Hans"] ?? ""
        return ModaEcosystemProduct(
            productID: remote.productId,
            slug: slug,
            bundleID: remote.bundleId,
            displayName: remote.displayName,
            brandPrefix: parts.prefix,
            productSuffix: parts.suffix,
            summaryEN: remote.summary,
            summaryZH: summaryZH.isEmpty ? remote.summary : summaryZH,
            localizedSummaries: remote.localizedSummaries,
            symbolName: "app.badge",
            iconResourceName: "moda-icon-\(slug)",
            iconURL: remote.iconURL,
            websiteURL: remote.websiteURL ?? URL(string: "https://modainnovation.com/\(slug)"),
            isHub: slug == ModaEcosystemCatalog.hub.slug || remote.productId == ModaEcosystemCatalog.hub.productID
        )
    }

    private static func deriveSlug(from remote: RemoteProduct) -> String? {
        if let explicit = remote.slug?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           isValidSlug(explicit) {
            return explicit
        }

        if let websiteURL = remote.websiteURL,
           let host = websiteURL.host?.lowercased(),
           host == "modainnovation.com" || host == "www.modainnovation.com" {
            let components = websiteURL.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if components.count == 1 {
                let candidate = components[0].lowercased()
                if candidate != "downloads", isValidSlug(candidate) {
                    return candidate
                }
            }
        }

        let fallback = remote.productId
            .replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return isValidSlug(fallback) ? fallback : nil
    }

    private static func isValidSlug(_ value: String) -> Bool {
        value.range(of: slugPattern, options: .regularExpression) != nil
    }

    private func readVerifiedCache() -> (products: [ModaEcosystemProduct], cachedAt: Date, sequence: UInt64)? {
        guard FileManager.default.fileExists(atPath: cacheURL.path),
              let data = try? Data(contentsOf: cacheURL),
              let entry = try? Self.makeDecoder().decode(CachedEnvelope.self, from: data),
              let envelopeData = try? Self.makeEncoder().encode(entry.envelope),
              let verified = try? Self.verifyEnvelopeData(envelopeData, trustedKeys: trustedKeys) else {
            return nil
        }
        return (verified.products, entry.cachedAt, max(entry.acceptedSequence, verified.document.sequence))
    }

    private func writeCache(_ entry: CachedEnvelope) throws {
        let directory = cacheURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(entry)
        try data.write(to: cacheURL, options: [.atomic])
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func maxOptional(_ lhs: UInt64?, _ rhs: UInt64?) -> UInt64? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): max(lhs, rhs)
        case let (lhs?, nil): lhs
        case let (nil, rhs?): rhs
        case (nil, nil): nil
        }
    }

    private static func defaultFetch(url: URL, timeoutInterval: TimeInterval, maxResponseBytes: Int) async throws -> Data {
        guard url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            throw ModaEcosystemRemoteCatalogError.invalidURL
        }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeoutInterval
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(ModaClientUserAgent.makeClientUserAgent(), forHTTPHeaderField: "User-Agent")

        let redirectDelegate = EcosystemHTTPSRedirectDelegate()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: redirectDelegate)
        } catch {
            if redirectDelegate.didBlockInsecureRedirect {
                throw ModaEcosystemRemoteCatalogError.insecureRedirect
            }
            throw error
        }
        if redirectDelegate.didBlockInsecureRedirect {
            throw ModaEcosystemRemoteCatalogError.insecureRedirect
        }
        if let responseURL = response.url, responseURL.scheme?.lowercased() != "https" {
            throw ModaEcosystemRemoteCatalogError.insecureRedirect
        }
        if let httpResponse = response as? HTTPURLResponse {
            if (300..<400).contains(httpResponse.statusCode) {
                if let location = httpResponse.value(forHTTPHeaderField: "Location"),
                   let redirectURL = URL(string: location, relativeTo: response.url ?? url)?.absoluteURL,
                   redirectURL.scheme?.lowercased() != "https" {
                    throw ModaEcosystemRemoteCatalogError.insecureRedirect
                }
                throw ModaEcosystemRemoteCatalogError.httpError(httpResponse.statusCode)
            }
            if !(200..<300).contains(httpResponse.statusCode) {
                throw ModaEcosystemRemoteCatalogError.httpError(httpResponse.statusCode)
            }
        }
        if response.expectedContentLength > Int64(maxResponseBytes) {
            throw ModaEcosystemRemoteCatalogError.responseTooLarge
        }

        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(response.expectedContentLength), maxResponseBytes))
        }
        var chunk: [UInt8] = []
        chunk.reserveCapacity(responseReadChunkSize)
        for try await byte in bytes {
            if data.count + chunk.count >= maxResponseBytes {
                throw ModaEcosystemRemoteCatalogError.responseTooLarge
            }
            chunk.append(byte)
            if chunk.count == responseReadChunkSize {
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        if !chunk.isEmpty {
            data.append(contentsOf: chunk)
        }
        return data
    }
}

// MARK: - Preferences & Store

public enum ModaEcosystemPreferences {
    public static let recommendationsHiddenKey = "moda.ecosystem.recommendationsHidden"
}

@MainActor
public final class ModaEcosystemStore: ObservableObject {
    public static let shared = ModaEcosystemStore()

    @Published public private(set) var snapshot: ModaEcosystemSnapshot
    @Published public private(set) var rotationOffset: Int = 0
    @Published public private(set) var isDismissed: Bool

    private let checker: any ModaAppInstallationChecking
    private let defaults: UserDefaults
    private let bundleID: String?
    private let remoteCatalog: ModaEcosystemRemoteCatalog?
    private let now: @Sendable () -> Date
    private let recommender = ModaEcosystemRecommender()
    private let openURLHandler: (URL) -> Void
    private let openApplicationHandler: (URL) -> Void
    private var refreshGeneration = 0

    public var isCurrentAppHub: Bool {
        ModaEcosystemCatalog.isCurrentAppHub(bundleID: bundleID)
            || snapshot.currentSlug?.lowercased() == ModaEcosystemCatalog.hub.slug
    }

    public init(
        checker: any ModaAppInstallationChecking = WorkspaceAppInstallationChecker(),
        defaults: UserDefaults = .standard,
        bundleID: String? = Bundle.main.bundleIdentifier,
        remoteCatalog: ModaEcosystemRemoteCatalog? = ModaEcosystemRemoteCatalog(),
        now: (@Sendable () -> Date)? = nil,
        initialSnapshot: ModaEcosystemSnapshot? = nil,
        openURL: ((URL) -> Void)? = nil,
        openApplication: ((URL) -> Void)? = nil
    ) {
        self.checker = checker
        self.defaults = defaults
        self.bundleID = bundleID
        self.remoteCatalog = remoteCatalog
        let clock = now ?? { Date() }
        self.now = clock
        self.isDismissed = defaults.bool(forKey: ModaEcosystemPreferences.recommendationsHiddenKey)
        let currentSlug = ModaEcosystemCatalog.currentProduct(bundleID: bundleID)?.slug
        self.snapshot = initialSnapshot ?? ModaEcosystemSnapshot(
            products: ModaEcosystemCatalog.builtinProducts,
            currentSlug: currentSlug,
            installedURLsBySlug: [:],
            checkedAt: clock()
        )
        self.openURLHandler = openURL ?? { url in
            NSWorkspace.shared.open(url)
        }
        self.openApplicationHandler = openApplication ?? { appURL in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
    }

    public func refresh(allowsRemoteCatalog: Bool = false) {
        Task { [weak self] in
            await self?.refreshAsync(allowsRemoteCatalog: allowsRemoteCatalog)
        }
    }

    public func refreshAsync(allowsRemoteCatalog: Bool = false) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let currentBundleID = bundleID
        let checker = self.checker
        let clock = self.now
        let remoteCatalog = self.remoteCatalog

        let remoteProducts: [ModaEcosystemProduct]
        if let remoteCatalog {
            remoteProducts = await remoteCatalog.loadProducts(allowsNetwork: allowsRemoteCatalog)
        } else {
            remoteProducts = []
        }

        let mergedProducts = ModaEcosystemCatalog.mergeCatalog(
            builtin: ModaEcosystemCatalog.builtinProducts,
            remote: remoteProducts
        )

        let updatedSnapshot = await Task.detached(priority: .utility) {
            var installed: [String: URL] = [:]
            for product in mergedProducts {
                if let url = checker.installedAppURL(for: product) {
                    installed[product.slug] = url
                }
            }
            let resolvedSlug = ModaEcosystemCatalog.currentProduct(bundleID: currentBundleID, in: mergedProducts)?.slug
            return ModaEcosystemSnapshot(
                products: mergedProducts,
                currentSlug: resolvedSlug,
                installedURLsBySlug: installed,
                checkedAt: clock()
            )
        }.value

        guard refreshGeneration == generation else { return }
        snapshot = updatedSnapshot
    }

    public func showNext() {
        rotationOffset &+= 1
    }

    public func setDismissed(_ hidden: Bool) {
        isDismissed = hidden
        defaults.set(hidden, forKey: ModaEcosystemPreferences.recommendationsHiddenKey)
    }

    public func recommendedProduct(date: Date? = nil) -> ModaEcosystemProduct? {
        if isCurrentAppHub {
            return nil
        }
        return recommender.recommendedProduct(
            in: snapshot,
            date: date ?? now(),
            rotationOffset: rotationOffset
        )
    }

    public func uninstalledSiblings() -> [ModaEcosystemProduct] {
        recommender.uninstalledSiblings(in: snapshot)
    }

    public func orderedAppsForMoreApps() -> [ModaEcosystemProduct] {
        recommender.orderedAppsForMoreApps(in: snapshot)
    }

    public func destination(
        for product: ModaEcosystemProduct,
        slot: ModaEcosystemSlot,
        locale: ModaLocale = .shared
    ) -> ModaEcosystemActionDestination {
        recommender.destination(for: product, in: snapshot, slot: slot, locale: locale)
    }

    public func open(
        _ product: ModaEcosystemProduct,
        slot: ModaEcosystemSlot,
        locale: ModaLocale = .shared
    ) {
        switch destination(for: product, slot: slot, locale: locale) {
        case .openInHub(let url), .openWebDownload(let url):
            openURLHandler(url)
        case .openInstalledApp(let appURL):
            openApplicationHandler(appURL)
        }
    }

    public func openWebsite(slot: ModaEcosystemSlot, locale: ModaLocale = .shared) {
        let url = recommender.websiteURL(currentSlug: snapshot.currentSlug, slot: slot, locale: locale)
        openURLHandler(url)
    }
}
