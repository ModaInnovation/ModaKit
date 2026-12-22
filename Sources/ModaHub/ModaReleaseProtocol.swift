import Foundation

/// The wire model shared by Moda Hub, product installers, and future catalog publishers.
///
/// Versioning follows a major/minor policy. Additive fields may be introduced in a minor
/// release. A major release can change required fields and is rejected by this package.
public enum ModaReleaseProtocol {
    public static let currentSchemaVersion = "1.0"
    public static let currentMajorVersion = 1
    public static let currentMinorVersion = 0

    public enum Compatibility: Equatable, Sendable {
        case supported
        case forwardCompatible(minor: Int)
        case incompatibleMajor(expected: Int, actual: Int)
        case malformed

        public var isAccepted: Bool {
            switch self {
            case .supported, .forwardCompatible:
                true
            case .incompatibleMajor, .malformed:
                false
            }
        }
    }

    public static func compatibility(for rawVersion: String) -> Compatibility {
        guard let version = ModaSchemaVersion(rawValue: rawVersion) else {
            return .malformed
        }
        guard version.major == currentMajorVersion else {
            return .incompatibleMajor(expected: currentMajorVersion, actual: version.major)
        }
        if version.minor > currentMinorVersion {
            return .forwardCompatible(minor: version.minor)
        }
        return .supported
    }

    public static func validate(schemaVersion: String) throws {
        guard compatibility(for: schemaVersion).isAccepted else {
            throw ModaReleaseProtocolError.incompatibleSchema(schemaVersion)
        }
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

public enum ModaReleaseProtocolError: Error, Equatable, Sendable {
    case incompatibleSchema(String)
    case schemaVersionMismatch(envelope: String, document: String)
    case malformedSchemaVersion(String)
    case invalidSignature
    case unknownSigningKey(String)
    case cacheUnavailable
    case sequenceRollback(previous: UInt64, received: UInt64)
    case staleIndex
    case futureIndex
    case offlineFallbackDisabled
    case cachePersistenceFailed
    case replayFloorUnavailable
    case replayFloorMismatch
    case initializationMarkerUnavailable
}

public struct ModaSchemaVersion: Codable, Equatable, Hashable, Sendable, RawRepresentable {
    public let major: Int
    public let minor: Int

    public init(major: Int, minor: Int) {
        self.major = major
        self.minor = minor
    }

    public init?(rawValue: String) {
        let pieces = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 2,
              let major = Int(pieces[0]),
              let minor = Int(pieces[1]),
              major >= 0,
              minor >= 0 else {
            return nil
        }
        self.init(major: major, minor: minor)
    }

    public var rawValue: String {
        "\(major).\(minor)"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        guard let version = Self(rawValue: rawValue) else {
            throw ModaReleaseProtocolError.malformedSchemaVersion(rawValue)
        }
        self = version
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public protocol ModaSchemaVersioned: Codable, Equatable, Sendable {
    var schemaVersion: String { get }
}

public enum ProductArchitecture: Codable, Equatable, Hashable, Sendable {
    case arm64
    case x86_64
    case universal
    case other(String)

    public var rawValue: String {
        switch self {
        case .arm64: "arm64"
        case .x86_64: "x86_64"
        case .universal: "universal"
        case .other(let value): value
        }
    }

    public init(rawValue: String) {
        switch rawValue.lowercased() {
        case "arm64", "aarch64": self = .arm64
        case "x86_64", "x86-64", "x64": self = .x86_64
        case "universal", "fat": self = .universal
        default: self = .other(rawValue)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum ProductAvailability: String, Codable, Equatable, Hashable, Sendable {
    case available
    case unavailable
}

public enum CodeSignatureStatus: String, Codable, Equatable, Hashable, Sendable {
    case selfSigned
    case developerID
    case appStore
    case unsigned
    case invalid
    case unknown
}

public enum NotarizationStatus: String, Codable, Equatable, Hashable, Sendable {
    case notarized
    case unnotarized
    case rejected
    case toolUnavailable
    case unknown

    /// Compatibility spelling for the first PR revision. The wire value is `unnotarized`.
    public static var notNotarized: Self { .unnotarized }
}

public struct ProductDescriptor: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable, Identifiable {
    public let schemaVersion: String
    /// Stable catalog identity. It is assigned by Moda Innovation and is independent of a repository slug.
    public let productID: String
    public let bundleID: String
    public let displayName: String
    public let summary: String
    /// Translations of `summary` keyed by language (`zh-Hans`). Absent in catalogs published before this field.
    public let localizedSummaries: [String: String]?
    public let supportedArchitectures: [ProductArchitecture]
    public let availability: ProductAvailability
    public let unavailableReason: String?
    public let iconURL: URL?
    public let websiteURL: URL?
    public let minimumMacOS: String?
    public let releaseChannel: String

    public var id: String { productID }

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        productID: String,
        bundleID: String,
        displayName: String,
        summary: String = "",
        localizedSummaries: [String: String]? = nil,
        supportedArchitectures: [ProductArchitecture] = [.arm64],
        availability: ProductAvailability = .available,
        unavailableReason: String? = nil,
        iconURL: URL? = nil,
        websiteURL: URL? = nil,
        minimumMacOS: String? = nil,
        releaseChannel: String = "stable"
    ) {
        self.schemaVersion = schemaVersion
        self.productID = productID
        self.bundleID = bundleID
        self.displayName = displayName
        self.summary = summary
        self.localizedSummaries = localizedSummaries
        self.supportedArchitectures = supportedArchitectures
        self.availability = availability
        self.unavailableReason = unavailableReason
        self.iconURL = iconURL
        self.websiteURL = websiteURL
        self.minimumMacOS = minimumMacOS
        self.releaseChannel = releaseChannel
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, productID = "productId", bundleID = "bundleId", displayName, summary, localizedSummaries
        case supportedArchitectures, availability, unavailableReason, iconURL, websiteURL
        case minimumMacOS, releaseChannel
    }
}

public struct Installation: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable, Identifiable {
    public let schemaVersion: String
    public let productID: String?
    public let bundleID: String
    public let appPath: URL
    public let version: String
    public let build: String
    public let architectures: [ProductArchitecture]
    public let signatureStatus: CodeSignatureStatus
    public let notarizationStatus: NotarizationStatus
    public let signingIdentifier: String?
    public let teamIdentifier: String?
    public let detectedAt: Date

    public var id: String { bundleID + "@" + appPath.standardizedFileURL.path }

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        productID: String? = nil,
        bundleID: String,
        appPath: URL,
        version: String,
        build: String,
        architectures: [ProductArchitecture],
        signatureStatus: CodeSignatureStatus,
        notarizationStatus: NotarizationStatus,
        signingIdentifier: String? = nil,
        teamIdentifier: String? = nil,
        detectedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.productID = productID
        self.bundleID = bundleID
        self.appPath = appPath
        self.version = version
        self.build = build
        self.architectures = architectures
        self.signatureStatus = signatureStatus
        self.notarizationStatus = notarizationStatus
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
        self.detectedAt = detectedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, productID = "productId", bundleID = "bundleId", appPath, version, build
        case architectures, signatureStatus, notarizationStatus, signingIdentifier, teamIdentifier, detectedAt
    }
}

public enum ArtifactKind: String, Codable, Equatable, Hashable, Sendable {
    case dmg
    case zip
    case appArchive
    case sparkleArchive
    case other
}

public struct Artifact: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable, Identifiable {
    public let schemaVersion: String
    public let id: String
    public let kind: ArtifactKind
    public let url: URL
    public let sha256: String
    public let sizeInBytes: Int64
    public let architecture: ProductArchitecture
    public let signatureStatus: CodeSignatureStatus

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        id: String,
        kind: ArtifactKind,
        url: URL,
        sha256: String,
        sizeInBytes: Int64,
        architecture: ProductArchitecture,
        signatureStatus: CodeSignatureStatus = .unknown
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.kind = kind
        self.url = url
        self.sha256 = sha256
        self.sizeInBytes = sizeInBytes
        self.architecture = architecture
        self.signatureStatus = signatureStatus
    }
}

public struct ReleaseManifest: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable, Identifiable {
    public let schemaVersion: String
    public let id: String
    public let productID: String
    public let version: String
    public let build: String
    public let publishedAt: Date
    public let releaseNotes: String?
    public let minimumMacOS: String?
    public let artifacts: [Artifact]

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        id: String,
        productID: String,
        version: String,
        build: String,
        publishedAt: Date,
        releaseNotes: String? = nil,
        minimumMacOS: String? = nil,
        artifacts: [Artifact]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.productID = productID
        self.version = version
        self.build = build
        self.publishedAt = publishedAt
        self.releaseNotes = releaseNotes
        self.minimumMacOS = minimumMacOS
        self.artifacts = artifacts
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, productID = "productId", version, build, publishedAt, releaseNotes
        case minimumMacOS, artifacts
    }
}

public struct UpdateOperationLock: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    public let lockID: String
    public let owner: String
    public let acquiredAt: Date
    public let expiresAt: Date?

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        lockID: String = UUID().uuidString,
        owner: String,
        acquiredAt: Date = Date(),
        expiresAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.lockID = lockID
        self.owner = owner
        self.acquiredAt = acquiredAt
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, lockID = "lockId", owner, acquiredAt, expiresAt
    }
}

public enum UpdateOperationPhase: String, Codable, Equatable, Hashable, Sendable {
    case requested
    case downloading
    case installing
    case completed
    case failed
    case cancelled
}

public struct UpdateOperation: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable, Identifiable {
    public let schemaVersion: String
    public let id: String
    public let productID: String
    public let fromVersion: String?
    public let toVersion: String
    public let updateOwner: String
    public let lock: UpdateOperationLock
    public let phase: UpdateOperationPhase
    public let startedAt: Date
    public let finishedAt: Date?
    public let errorMessage: String?

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        id: String = UUID().uuidString,
        productID: String,
        fromVersion: String? = nil,
        toVersion: String,
        updateOwner: String,
        lock: UpdateOperationLock,
        phase: UpdateOperationPhase = .requested,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        errorMessage: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.productID = productID
        self.fromVersion = fromVersion
        self.toVersion = toVersion
        self.updateOwner = updateOwner
        self.lock = lock
        self.phase = phase
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.errorMessage = errorMessage
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, productID = "productId", fromVersion, toVersion, updateOwner, lock
        case phase, startedAt, finishedAt, errorMessage
    }
}

public enum HistoryEventKind: String, Codable, Equatable, Hashable, Sendable {
    case catalogRefreshed
    case productDiscovered
    case updateStarted
    case updateCompleted
    case updateFailed
    case updateCancelled
}

public struct HistoryEvent: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable, Identifiable {
    public let schemaVersion: String
    public let id: String
    public let kind: HistoryEventKind
    public let productID: String?
    public let operationID: String?
    public let timestamp: Date
    public let message: String?
    public let metadata: [String: String]

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        id: String = UUID().uuidString,
        kind: HistoryEventKind,
        productID: String? = nil,
        operationID: String? = nil,
        timestamp: Date = Date(),
        message: String? = nil,
        metadata: [String: String] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.kind = kind
        self.productID = productID
        self.operationID = operationID
        self.timestamp = timestamp
        self.message = message
        self.metadata = metadata
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, kind, productID = "productId", operationID = "operationId"
        case timestamp, message, metadata
    }
}

public enum EntitlementStatus: String, Codable, Equatable, Hashable, Sendable {
    case unknown
    case entitled
    case notEntitled
    case expired
}

public struct EntitlementSnapshot: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable, Identifiable {
    public let schemaVersion: String
    public let id: String
    public let productID: String
    public let status: EntitlementStatus
    public let source: String
    public let featureIDs: [String]
    public let capturedAt: Date
    public let expiresAt: Date?

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        id: String = UUID().uuidString,
        productID: String,
        status: EntitlementStatus = .unknown,
        source: String = "local",
        featureIDs: [String] = [],
        capturedAt: Date = Date(),
        expiresAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.productID = productID
        self.status = status
        self.source = source
        self.featureIDs = featureIDs
        self.capturedAt = capturedAt
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, productID = "productId", status, source, featureIDs = "featureIds", capturedAt, expiresAt
    }
}

public struct ProductIndexDocument: ModaSchemaVersioned, Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    /// Monotonic publisher sequence. A signed document with a lower sequence is a replay.
    public let sequence: UInt64
    public let generatedAt: Date
    public let products: [ProductDescriptor]
    public let releases: [ReleaseManifest]
    public let entitlements: [EntitlementSnapshot]

    public init(
        schemaVersion: String = ModaReleaseProtocol.currentSchemaVersion,
        sequence: UInt64 = 0,
        generatedAt: Date = Date(),
        products: [ProductDescriptor],
        releases: [ReleaseManifest] = [],
        entitlements: [EntitlementSnapshot] = []
    ) {
        self.schemaVersion = schemaVersion
        self.sequence = sequence
        self.generatedAt = generatedAt
        self.products = products
        self.releases = releases
        self.entitlements = entitlements
    }

    public func release(for productID: String) -> ReleaseManifest? {
        releases
            .filter { $0.productID == productID }
            .sorted { $0.publishedAt > $1.publishedAt }
            .first
    }

    public func product(for productID: String) -> ProductDescriptor? {
        products.first { $0.productID == productID }
    }

    public func product(forBundleID bundleID: String) -> ProductDescriptor? {
        products.first { $0.bundleID == bundleID }
    }

    public func canonicalData() throws -> Data {
        try ModaReleaseProtocol.makeEncoder().encode(self)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
        self.sequence = try container.decodeIfPresent(UInt64.self, forKey: .sequence) ?? 0
        self.generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        self.products = try container.decode([ProductDescriptor].self, forKey: .products)
        self.releases = try container.decode([ReleaseManifest].self, forKey: .releases)
        self.entitlements = try container.decodeIfPresent([EntitlementSnapshot].self, forKey: .entitlements) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, sequence, generatedAt, products, releases, entitlements
    }
}
