import CryptoKit
import Foundation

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
        return document
    }

    fileprivate static func signature(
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

    fileprivate static func signedMessage(payload: Data, schemaVersion: String, keyID: String) -> Data {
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

public struct URLProductIndexSource: ProductIndexSource {
    public let url: URL
    public let session: URLSession

    public init(url: URL, session: URLSession = .shared) {
        self.url = url
        self.session = session
    }

    public func fetchIndexData() async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let response = response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

public struct CachedProductIndex: Codable, Equatable, Hashable, Sendable {
    public let envelope: SignedProductIndexEnvelope
    public let cachedAt: Date

    public init(envelope: SignedProductIndexEnvelope, cachedAt: Date = Date()) {
        self.envelope = envelope
        self.cachedAt = cachedAt
    }
}

public protocol ProductIndexCache: Sendable {
    func read() async throws -> CachedProductIndex
    func write(_ value: CachedProductIndex) async throws
}

public actor FileProductIndexCache: ProductIndexCache {
    public let fileURL: URL
    private let fileManager: FileManager

    public init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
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
}

public actor MemoryProductIndexCache: ProductIndexCache {
    private var value: CachedProductIndex?

    public init(value: CachedProductIndex? = nil) {
        self.value = value
    }

    public func read() async throws -> CachedProductIndex {
        guard let value else { throw ModaReleaseProtocolError.cacheUnavailable }
        return value
    }

    public func write(_ value: CachedProductIndex) async throws {
        self.value = value
    }
}

public enum ProductIndexLoadSource: Equatable, Sendable {
    case network
    case cache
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
    private let now: @Sendable () -> Date
    private var currentDocument: ProductIndexDocument?

    public init(
        source: any ProductIndexSource,
        cache: any ProductIndexCache,
        verifier: ProductIndexVerifier,
        now: (@Sendable () -> Date)? = nil
    ) {
        self.source = source
        self.cache = cache
        self.verifier = verifier
        self.now = now ?? { Date() }
    }

    public func current() -> ProductIndexDocument? {
        currentDocument
    }

    public func refresh() async throws -> ProductIndexRefreshResult {
        do {
            let data = try await source.fetchIndexData()
            let envelope = try ModaReleaseProtocol.makeDecoder().decode(SignedProductIndexEnvelope.self, from: data)
            let document = try verifier.verify(envelope)
            currentDocument = document

            var warning: String?
            do {
                try await cache.write(CachedProductIndex(envelope: envelope, cachedAt: now()))
            } catch {
                warning = "Index refreshed but could not update cache: \(error.localizedDescription)"
            }
            return ProductIndexRefreshResult(
                document: document,
                source: .network,
                loadedAt: now(),
                warning: warning
            )
        } catch {
            do {
                let cached = try await cache.read()
                let document = try verifier.verify(cached.envelope)
                currentDocument = document
                return ProductIndexRefreshResult(
                    document: document,
                    source: .cache,
                    loadedAt: now(),
                    warning: "Using the last verified product index. Network refresh failed: \(error.localizedDescription)"
                )
            } catch {
                throw error
            }
        }
    }

    public func loadVerifiedCache() async throws -> ProductIndexRefreshResult {
        let cached = try await cache.read()
        let document = try verifier.verify(cached.envelope)
        currentDocument = document
        return ProductIndexRefreshResult(document: document, source: .cache, loadedAt: now())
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
