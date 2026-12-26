import CryptoKit
import Foundation
import ModaAppCore
import os

public struct SignedProductIndexEnvelope: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    public let keyID: String
    /// Base64-encoded canonical JSON is kept intact so an older Hub can verify a future minor
    /// schema before its decoder drops additive fields it does not know yet.
    public let payload: Data
    public let signature: String

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        keyID: String,
        payload: Data,
        signature: String
    ) {
        self.schemaVersion = schemaVersion
        self.keyID = keyID
        self.payload = payload
        self.signature = signature
    }

    public init(
        document: ProductIndexDocument,
        keyID: String,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws {
        let payload = try document.canonicalData()
        let signature = try ProductIndexVerifier.signature(
            for: payload,
            schemaVersion: document.schemaVersion,
            keyID: keyID,
            privateKey: privateKey
        )
        self.init(
            schemaVersion: document.schemaVersion,
            keyID: keyID,
            payload: payload,
            signature: signature
        )
    }

    public func decodeDocument() throws -> ProductIndexDocument {
        try ModaReleaseProtocol.makeDecoder().decode(ProductIndexDocument.self, from: payload)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, keyID = "keyId", payload, signature
    }
}

public struct ProductIndexVerifier: Sendable {
    private let trustedKeys: [String: Curve25519.Signing.PublicKey]

    public init(trustedKeys: [String: Curve25519.Signing.PublicKey]) {
        self.trustedKeys = trustedKeys
    }

    public init(rawTrustedKeys: [String: Data]) throws {
        var keys: [String: Curve25519.Signing.PublicKey] = [:]
        for (keyID, rawKey) in rawTrustedKeys {
            keys[keyID] = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
        }
        self.init(trustedKeys: keys)
    }

    public func verify(_ envelope: SignedProductIndexEnvelope) throws -> ProductIndexDocument {
        try ModaReleaseProtocol.validate(schemaVersion: envelope.schemaVersion)
        guard trustedKeys[envelope.keyID] != nil else {
            throw ModaReleaseProtocolError.unknownSigningKey(envelope.keyID)
        }

        guard let signatureData = Data(base64Encoded: envelope.signature),
              trustedKeys[envelope.keyID]!.isValidSignature(
                  signatureData,
                  for: Self.signedMessage(
                      payload: envelope.payload,
                      schemaVersion: envelope.schemaVersion,
                      keyID: envelope.keyID
                  )
              ) else {
            throw ModaReleaseProtocolError.invalidSignature
        }

        let document = try envelope.decodeDocument()
        guard envelope.schemaVersion == document.schemaVersion else {
            throw ModaReleaseProtocolError.schemaVersionMismatch(
                envelope: envelope.schemaVersion,
                document: document.schemaVersion
            )
        }
        try ModaReleaseProtocol.validate(schemaVersion: document.schemaVersion)
        for product in document.products {
            try ModaReleaseProtocol.validate(schemaVersion: product.schemaVersion)
        }
        for release in document.releases {
            try ModaReleaseProtocol.validate(schemaVersion: release.schemaVersion)
            for artifact in release.artifacts {
                try ModaReleaseProtocol.validate(schemaVersion: artifact.schemaVersion)
            }
        }
        for entitlement in document.entitlements {
            try ModaReleaseProtocol.validate(schemaVersion: entitlement.schemaVersion)
        }
        return document
    }

    internal static func signature(
        for payload: Data,
        schemaVersion: String,
        keyID: String,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> String {
        let signature = try privateKey.signature(
            for: signedMessage(payload: payload, schemaVersion: schemaVersion, keyID: keyID)
        )
        return signature.base64EncodedString()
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
}

public struct ProductIndexSigner: Sendable {
    public let keyID: String
    private let privateKey: Curve25519.Signing.PrivateKey

    public init(keyID: String, privateKey: Curve25519.Signing.PrivateKey) {
        self.keyID = keyID
        self.privateKey = privateKey
    }

    public func sign(_ document: ProductIndexDocument) throws -> SignedProductIndexEnvelope {
        try SignedProductIndexEnvelope(document: document, keyID: keyID, privateKey: privateKey)
    }
}

public protocol ProductIndexSource: Sendable {
    func fetchIndexData() async throws -> Data
}

public struct DataProductIndexSource: ProductIndexSource {
    private let data: Data

    public init(data: Data) {
        self.data = data
    }

    public func fetchIndexData() async throws -> Data {
        data
    }
}

private final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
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

public struct URLProductIndexSource: ProductIndexSource {
    public static let defaultTimeoutInterval: TimeInterval = 15
    public static let defaultMaxResponseBytes: Int = 4 * 1024 * 1024

    public let url: URL
    public let session: URLSession
    public let timeoutInterval: TimeInterval
    public let maxResponseBytes: Int
    public let userAgent: String?

    public init(
        url: URL,
        session: URLSession = .shared,
        timeoutInterval: TimeInterval = URLProductIndexSource.defaultTimeoutInterval,
        maxResponseBytes: Int = URLProductIndexSource.defaultMaxResponseBytes,
        userAgent: String? = nil
    ) {
        self.url = url
        self.session = session
        self.timeoutInterval = max(1, timeoutInterval)
        self.maxResponseBytes = max(1, maxResponseBytes)
        self.userAgent = userAgent
    }

    public func fetchIndexData() async throws -> Data {
        guard url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeoutInterval
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmedUA = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedUA = (trimmedUA?.isEmpty == false)
            ? trimmedUA!
            : ModaClientUserAgent.makeClientUserAgent()
        request.setValue(resolvedUA, forHTTPHeaderField: "User-Agent")

        let redirectDelegate = HTTPSOnlyRedirectDelegate()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(
                for: request,
                delegate: redirectDelegate
            )
        } catch {
            if redirectDelegate.didBlockInsecureRedirect {
                throw URLError(.unsupportedURL)
            }
            throw error
        }
        if redirectDelegate.didBlockInsecureRedirect {
            throw URLError(.unsupportedURL)
        }
        if let responseURL = response.url,
           responseURL.scheme?.lowercased() != "https" {
            throw URLError(.unsupportedURL)
        }
        if let httpResponse = response as? HTTPURLResponse {
            if (300..<400).contains(httpResponse.statusCode) {
                if let location = httpResponse.value(forHTTPHeaderField: "Location"),
                   let redirectURL = URL(string: location, relativeTo: response.url ?? url)?.absoluteURL,
                   redirectURL.scheme?.lowercased() != "https" {
                    throw URLError(.unsupportedURL)
                }
                throw URLError(.badServerResponse)
            }
            if !(200..<300).contains(httpResponse.statusCode) {
                throw URLError(.badServerResponse)
            }
        }
        if response.expectedContentLength > Int64(maxResponseBytes) {
            throw URLError(.dataLengthExceedsMaximum)
        }

        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(response.expectedContentLength), maxResponseBytes))
        }
        try await Self.appendChunkedResponse(from: bytes, into: &data, maxResponseBytes: maxResponseBytes)
        return data
    }

    /// Reads `URLSession.AsyncBytes` in fixed-size buffers so large indexes avoid per-byte `Data.append`.
    /// Preserves the inclusive `maxResponseBytes` cap: a payload of exactly that size is accepted,
    /// and the first extra byte fails with `URLError.dataLengthExceedsMaximum`.
    internal static let responseReadChunkSize = 16 * 1024

    internal static func appendChunkedResponse(
        from bytes: URLSession.AsyncBytes,
        into data: inout Data,
        maxResponseBytes: Int
    ) async throws {
        var chunk = [UInt8]()
        chunk.reserveCapacity(responseReadChunkSize)
        for try await byte in bytes {
            if data.count + chunk.count >= maxResponseBytes {
                throw URLError(.dataLengthExceedsMaximum)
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
    }
}

public struct CachedProductIndex: Codable, Equatable, Hashable, Sendable {
    public let envelope: SignedProductIndexEnvelope
    public let cachedAt: Date
    /// Persisted alongside the signed envelope so a newly created store can reject a replay
    /// before attempting to replace the cache.
    public let acceptedSequence: UInt64

    public init(
        envelope: SignedProductIndexEnvelope,
        cachedAt: Date = Date(),
        acceptedSequence: UInt64 = 0
    ) {
        self.envelope = envelope
        self.cachedAt = cachedAt
        self.acceptedSequence = acceptedSequence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.envelope = try container.decode(SignedProductIndexEnvelope.self, forKey: .envelope)
        self.cachedAt = try container.decode(Date.self, forKey: .cachedAt)
        if let acceptedSequence = try? container.decode(UInt64.self, forKey: .acceptedSequence) {
            self.acceptedSequence = acceptedSequence
        } else {
            let document = try envelope.decodeDocument()
            self.acceptedSequence = document.sequence
        }
    }

    private enum CodingKeys: String, CodingKey {
        case envelope, cachedAt, acceptedSequence
    }
}

public protocol ProductIndexCache: Sendable {
    func read() async throws -> CachedProductIndex
    func write(_ value: CachedProductIndex) async throws
    /// Persists the replay floor separately from the replaceable payload cache.
    func readAcceptedSequence() async throws -> UInt64?
    func writeAcceptedSequence(_ sequence: UInt64) async throws
    /// Records that this store has accepted at least one signed index. It remains after the
    /// replaceable cache and replay-floor files are removed, so a restarted Store cannot silently
    /// become a first-install bootstrap.
    func readInitializationMarker() async throws -> Bool?
    func writeInitializationMarker() async throws
}

public actor FileProductIndexCache: ProductIndexCache {
    public let fileURL: URL
    private let fileManager: FileManager
    public let sequenceURL: URL
    public let initializationMarkerURL: URL

    public init(
        fileURL: URL,
        fileManager: FileManager = .default,
        sequenceURL: URL? = nil,
        initializationMarkerURL: URL? = nil
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.sequenceURL = sequenceURL ?? fileURL.appendingPathExtension("sequence")
        self.initializationMarkerURL = initializationMarkerURL ?? fileURL.appendingPathExtension("initialized")
    }

    public func read() async throws -> CachedProductIndex {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw ModaReleaseProtocolError.cacheUnavailable
        }
        let data = try Data(contentsOf: fileURL)
        return try ModaReleaseProtocol.makeDecoder().decode(CachedProductIndex.self, from: data)
    }

    public func write(_ value: CachedProductIndex) async throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try ModaReleaseProtocol.makeEncoder().encode(value)
        try data.write(to: fileURL, options: [.atomic])
    }

    public func readAcceptedSequence() async throws -> UInt64? {
        guard fileManager.fileExists(atPath: sequenceURL.path) else { return nil }
        let data = try Data(contentsOf: sequenceURL)
        return try JSONDecoder().decode(UInt64.self, from: data)
    }

    public func writeAcceptedSequence(_ sequence: UInt64) async throws {
        let directory = sequenceURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(sequence)
        try data.write(to: sequenceURL, options: [.atomic])
    }

    public func readInitializationMarker() async throws -> Bool? {
        guard fileManager.fileExists(atPath: initializationMarkerURL.path) else { return nil }
        let data = try Data(contentsOf: initializationMarkerURL)
        return try JSONDecoder().decode(Bool.self, from: data)
    }

    public func writeInitializationMarker() async throws {
        let directory = initializationMarkerURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(true)
        try data.write(to: initializationMarkerURL, options: [.atomic])
    }
}

public actor MemoryProductIndexCache: ProductIndexCache {
    private var value: CachedProductIndex?
    private var acceptedSequence: UInt64?
    private var initializationMarker: Bool?

    public init(
        value: CachedProductIndex? = nil,
        acceptedSequence: UInt64? = nil,
        initializationMarker: Bool? = nil
    ) {
        self.value = value
        self.acceptedSequence = acceptedSequence
        self.initializationMarker = initializationMarker
    }

    public func read() async throws -> CachedProductIndex {
        guard let value else { throw ModaReleaseProtocolError.cacheUnavailable }
        return value
    }

    public func write(_ value: CachedProductIndex) async throws {
        self.value = value
    }

    public func readAcceptedSequence() async throws -> UInt64? {
        acceptedSequence
    }

    public func writeAcceptedSequence(_ sequence: UInt64) async throws {
        acceptedSequence = sequence
    }

    public func readInitializationMarker() async throws -> Bool? {
        initializationMarker
    }

    public func writeInitializationMarker() async throws {
        initializationMarker = true
    }
}

public enum ProductIndexLoadSource: Equatable, Sendable {
    case network
    case cache
}

public enum ProductIndexOfflinePolicy: String, Codable, Equatable, Sendable {
    case disabled
    case allowWithinTTL
    case allowStale
}

public struct ProductIndexFreshnessPolicy: Equatable, Sendable {
    public let cacheTTL: TimeInterval
    public let offlinePolicy: ProductIndexOfflinePolicy
    public let maximumClockSkew: TimeInterval

    public init(
        cacheTTL: TimeInterval = 7 * 24 * 60 * 60,
        offlinePolicy: ProductIndexOfflinePolicy = .allowWithinTTL,
        maximumClockSkew: TimeInterval = 5 * 60
    ) {
        self.cacheTTL = cacheTTL
        self.offlinePolicy = offlinePolicy
        self.maximumClockSkew = maximumClockSkew
    }
}

public struct ProductIndexRefreshResult: Equatable, Sendable {
    public let document: ProductIndexDocument
    public let source: ProductIndexLoadSource
    public let loadedAt: Date
    public let warning: String?

    public init(
        document: ProductIndexDocument,
        source: ProductIndexLoadSource,
        loadedAt: Date = Date(),
        warning: String? = nil
    ) {
        self.document = document
        self.source = source
        self.loadedAt = loadedAt
        self.warning = warning
    }
}

public actor ProductIndexStore {
    private let source: any ProductIndexSource
    private let cache: any ProductIndexCache
    private let verifier: ProductIndexVerifier
    private let freshnessPolicy: ProductIndexFreshnessPolicy
    private let now: @Sendable () -> Date
    private var currentDocument: ProductIndexDocument?
    private var acceptedSequence: UInt64?

    public init(
        source: any ProductIndexSource,
        cache: any ProductIndexCache,
        verifier: ProductIndexVerifier,
        freshnessPolicy: ProductIndexFreshnessPolicy = ProductIndexFreshnessPolicy(),
        now: (@Sendable () -> Date)? = nil
    ) {
        self.source = source
        self.cache = cache
        self.verifier = verifier
        self.freshnessPolicy = freshnessPolicy
        self.now = now ?? { Date() }
    }

    public func current() -> ProductIndexDocument? {
        currentDocument
    }

    public func refresh() async throws -> ProductIndexRefreshResult {
        let replayState = try await readReplayState()
        let data: Data
        do {
            data = try await source.fetchIndexData()
        } catch {
            return try fallbackToCache(replayState: replayState, after: error)
        }

        let envelope: SignedProductIndexEnvelope
        let document: ProductIndexDocument
        do {
            envelope = try ModaReleaseProtocol.makeDecoder().decode(SignedProductIndexEnvelope.self, from: data)
            document = try verifier.verify(envelope)
            try validateGeneratedAt(document.generatedAt)
            if replayState.floor == nil && !replayState.canBootstrap {
                throw ModaReleaseProtocolError.replayFloorUnavailable
            }
            try validateSequence(document.sequence)
        } catch {
            return try fallbackToCache(replayState: replayState, after: error)
        }

        do {
            // This sidecar is atomic and independent from the replaceable envelope. It must be
            // durable before a network result is reported as accepted.
            try await cache.writeAcceptedSequence(document.sequence)
            acceptedSequence = max(acceptedSequence ?? 0, document.sequence)
            try await cache.writeInitializationMarker()
            try await cache.write(CachedProductIndex(
                envelope: envelope,
                cachedAt: now(),
                acceptedSequence: document.sequence
            ))
        } catch {
            throw ModaReleaseProtocolError.cachePersistenceFailed
        }
        currentDocument = document
        acceptedSequence = max(acceptedSequence ?? 0, document.sequence)
        return ProductIndexRefreshResult(document: document, source: .network, loadedAt: now())
    }

    public func loadVerifiedCache() async throws -> ProductIndexRefreshResult {
        guard freshnessPolicy.offlinePolicy != .disabled else {
            throw ModaReleaseProtocolError.offlineFallbackDisabled
        }
        let replayState = try await readReplayState()
        guard let cached = replayState.cached, let floor = replayState.floor else {
            throw ModaReleaseProtocolError.cacheUnavailable
        }
        let document = try verifiedCachedDocument(cached, floor: floor)
        try validateCachedAt(cached.cachedAt, document: document)
        currentDocument = document
        acceptedSequence = floor
        return ProductIndexRefreshResult(document: document, source: .cache, loadedAt: now())
    }

    private struct ReplayState {
        let cached: CachedProductIndex?
        let floor: UInt64?
        let canBootstrap: Bool
    }

    private func readReplayState() async throws -> ReplayState {
        let cached: CachedProductIndex?
        do {
            cached = try await cache.read()
        } catch let error as ModaReleaseProtocolError where error == .cacheUnavailable {
            cached = nil
        } catch {
            // A cache that exists but cannot be decoded is not a bootstrap state.
            throw ModaReleaseProtocolError.replayFloorUnavailable
        }

        let sidecarFloor: UInt64?
        var sidecarReadFailed = false
        do {
            sidecarFloor = try await cache.readAcceptedSequence()
        } catch {
            // Missing, malformed, or unreadable sidecar is fail-closed whenever it could guard
            // a cache or a previously accepted network index. A live Store may still retain its
            // in-memory floor and repair the sidecar with a newer network index.
            sidecarFloor = nil
            sidecarReadFailed = true
        }

        let marker: Bool?
        do {
            marker = try await cache.readInitializationMarker()
        } catch {
            if cached == nil, sidecarFloor == nil, acceptedSequence == nil {
                throw ModaReleaseProtocolError.initializationMarkerUnavailable
            }
            marker = nil
        }

        if cached != nil && (sidecarFloor == nil || sidecarReadFailed) {
            throw ModaReleaseProtocolError.replayFloorUnavailable
        }

        var usableCached = cached
        if let cached, let sidecarFloor {
            let document = try verifier.verify(cached.envelope)
            if document.sequence > sidecarFloor {
                // Sidecar was rolled back below a newer cached document: fail closed.
                throw ModaReleaseProtocolError.replayFloorMismatch
            }
            if document.sequence < sidecarFloor {
                // Partial write / disk full / crash after advancing the sidecar floor:
                // treat the older cached envelope as unusable for loadVerifiedCache() and
                // offline fallback, while preserving sidecarFloor so refresh() can fetch
                // a verified index with sequence >= sidecarFloor and repair the cache.
                usableCached = nil
            }
        }

        let floor = maxOptional(acceptedSequence, sidecarFloor)
        acceptedSequence = floor
        let hasPersistedAcceptance = marker == true || sidecarFloor != nil || cached != nil
        let canBootstrap = !hasPersistedAcceptance
            && !sidecarReadFailed
            && marker == nil
            && cached == nil
            && acceptedSequence == nil
        return ReplayState(cached: usableCached, floor: floor, canBootstrap: canBootstrap)
    }

    private func fallbackToCache(replayState: ReplayState, after networkError: Error) throws -> ProductIndexRefreshResult {
        guard freshnessPolicy.offlinePolicy != .disabled else {
            throw ModaReleaseProtocolError.offlineFallbackDisabled
        }
        guard let cached = replayState.cached, let floor = replayState.floor else {
            throw networkError
        }
        let document = try verifiedCachedDocument(cached, floor: floor)
        try validateCachedAt(cached.cachedAt, document: document)
        currentDocument = document
        acceptedSequence = floor
        return ProductIndexRefreshResult(
            document: document,
            source: .cache,
            loadedAt: now(),
            warning: "Using the last verified product index. Network refresh failed: \(networkError.localizedDescription)"
        )
    }

    private func verifiedCachedDocument(_ cached: CachedProductIndex, floor: UInt64) throws -> ProductIndexDocument {
        let document = try verifier.verify(cached.envelope)
        guard document.sequence == floor else {
            throw ModaReleaseProtocolError.replayFloorMismatch
        }
        try validateSequence(document.sequence)
        return document
    }

    private func maxOptional(_ lhs: UInt64?, _ rhs: UInt64?) -> UInt64? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): return max(lhs, rhs)
        case let (lhs?, nil): return lhs
        case let (nil, rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    private func validateSequence(_ sequence: UInt64) throws {
        if let acceptedSequence, sequence < acceptedSequence {
            throw ModaReleaseProtocolError.sequenceRollback(
                previous: acceptedSequence,
                received: sequence
            )
        }
    }

    private func validateGeneratedAt(_ generatedAt: Date) throws {
        let age = now().timeIntervalSince(generatedAt)
        if age < -freshnessPolicy.maximumClockSkew {
            throw ModaReleaseProtocolError.futureIndex
        }
        if age > freshnessPolicy.cacheTTL {
            throw ModaReleaseProtocolError.staleIndex
        }
    }

    private func validateCachedAt(_ cachedAt: Date, document: ProductIndexDocument) throws {
        let age = now().timeIntervalSince(cachedAt)
        if age < -freshnessPolicy.maximumClockSkew {
            throw ModaReleaseProtocolError.futureIndex
        }
        if freshnessPolicy.offlinePolicy == .allowStale {
            // Even an explicitly stale offline fallback must have a non-future signed timestamp.
            try validateGeneratedAtWithoutTTL(document.generatedAt)
            return
        }
        try validateGeneratedAt(document.generatedAt)
        if age > freshnessPolicy.cacheTTL {
            throw ModaReleaseProtocolError.staleIndex
        }
    }

    private func validateGeneratedAtWithoutTTL(_ generatedAt: Date) throws {
        if now().timeIntervalSince(generatedAt) < -freshnessPolicy.maximumClockSkew {
            throw ModaReleaseProtocolError.futureIndex
        }
    }
}

/// Compatibility input for the existing Sparkle appcast. An appcast item is deliberately
/// mapped into a ReleaseManifest without treating the appcast as the complete protocol document.
public struct AppcastManifestInput: Sendable, Equatable {
    public let releaseID: String
    public let productID: String
    public let version: String
    public let build: String
    public let publishedAt: Date
    public let downloadURL: URL
    public let sha256: String?
    public let sizeInBytes: Int64?
    public let releaseNotes: String?

    public init(
        releaseID: String,
        productID: String,
        version: String,
        build: String,
        publishedAt: Date,
        downloadURL: URL,
        sha256: String? = nil,
        sizeInBytes: Int64? = nil,
        releaseNotes: String? = nil
    ) {
        self.releaseID = releaseID
        self.productID = productID
        self.version = version
        self.build = build
        self.publishedAt = publishedAt
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.sizeInBytes = sizeInBytes
        self.releaseNotes = releaseNotes
    }
}

public struct SparkleAppcastManifestAdapter: Sendable {
    public init() {}

    public func manifest(from input: AppcastManifestInput) -> ReleaseManifest {
        let artifact = Artifact(
            id: "\(input.releaseID)-artifact",
            kind: .sparkleArchive,
            url: input.downloadURL,
            sha256: input.sha256 ?? "unavailable",
            sizeInBytes: input.sizeInBytes ?? 0,
            architecture: .arm64,
            signatureStatus: .unknown
        )
        return ReleaseManifest(
            id: input.releaseID,
            productID: input.productID,
            version: input.version,
            build: input.build,
            publishedAt: input.publishedAt,
            releaseNotes: input.releaseNotes,
            artifacts: [artifact]
        )
    }
}
