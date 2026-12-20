import Foundation
import CryptoKit
import Testing
import ModaAppCore
@testable import ModaHub

private struct StubArchitectureReader: ProductArchitectureReading {
    let result: [ProductArchitecture]

    func architectures(for executableURL: URL) -> [ProductArchitecture] {
        result
    }
}

private struct StubSignatureInspector: ProductSignatureInspecting {
    let result: ProductSignatureInspection

    func inspect(appURL: URL) -> ProductSignatureInspection {
        result
    }
}

private actor MutableIndexSource: ProductIndexSource {
    private var data: Data

    init(data: Data) {
        self.data = data
    }

    func setData(_ data: Data) {
        self.data = data
    }

    func fetchIndexData() async throws -> Data {
        data
    }
}

private func makeProduct(
    id: String = "moda.bar",
    bundleID: String = "com.modainnovation.modabar",
    name: String = "modaBar"
) -> ProductDescriptor {
    ProductDescriptor(
        productID: id,
        bundleID: bundleID,
        displayName: name,
        summary: "A focused macOS utility"
    )
}

private func makeDocument(products: [ProductDescriptor]) -> ProductIndexDocument {
    ProductIndexDocument(
        generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
        products: products
    )
}

private func signedData(
    document: ProductIndexDocument,
    keyID: String = "test-key",
    key: Curve25519.Signing.PrivateKey
) throws -> Data {
    let envelope = try ProductIndexSigner(keyID: keyID, privateKey: key).sign(document)
    return try ModaReleaseProtocol.makeEncoder().encode(envelope)
}

@Suite("ModaHub shared protocol")
struct ModaHubTests {
    @Test("Encodes the versioned protocol and keeps product identity independent from repository slugs")
    func protocolModelsRoundTrip() throws {
        let product = makeProduct()
        let artifact = Artifact(
            id: "moda-bar-1",
            kind: .dmg,
            url: URL(string: "https://cdn.example.invalid/modaBar.dmg")!,
            sha256: String(repeating: "a", count: 64),
            sizeInBytes: 1024,
            architecture: .arm64,
            signatureStatus: .selfSigned
        )
        let release = ReleaseManifest(
            id: "moda-bar-1.0.0",
            productID: product.productID,
            version: "1.0.0",
            build: "100",
            publishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            artifacts: [artifact]
        )
        let installation = Installation(
            productID: product.productID,
            bundleID: product.bundleID,
            appPath: URL(fileURLWithPath: "/Applications/modaBar.app"),
            version: "1.0.0",
            build: "100",
            architectures: [.arm64],
            signatureStatus: .selfSigned,
            notarizationStatus: .notNotarized
        )
        let operationLock = UpdateOperationLock(owner: "hub:test")
        let operation = UpdateOperation(
            productID: product.productID,
            fromVersion: installation.version,
            toVersion: release.version,
            updateOwner: "hub:test",
            lock: operationLock
        )
        let history = HistoryEvent(kind: .updateStarted, productID: product.productID, operationID: operation.id)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let entitlement = EntitlementSnapshot(productID: product.productID, capturedAt: fixedDate)
        let document = ProductIndexDocument(
            generatedAt: fixedDate,
            products: [product],
            releases: [release],
            entitlements: [entitlement]
        )

        let encoded = try ModaReleaseProtocol.makeEncoder().encode(document)
        let decoded = try ModaReleaseProtocol.makeDecoder().decode(ProductIndexDocument.self, from: encoded)
        #expect(decoded == document)
        #expect(decoded.products[0].productID == "moda.bar")
        #expect(decoded.products[0].bundleID == "com.modainnovation.modabar")
        #expect(installation.signatureStatus == .selfSigned)
        #expect(installation.notarizationStatus == .notNotarized)
        #expect(operation.updateOwner == operation.lock.owner)
        #expect(history.kind == .updateStarted)
        #expect(entitlement.status == .unknown)
        #expect(String(data: encoded, encoding: .utf8)?.contains("\"schemaVersion\":\"1.0\"") == true)
        #expect(ModaReleaseProtocol.compatibility(for: "1.1").isAccepted)
        #expect(!ModaReleaseProtocol.compatibility(for: "2.0").isAccepted)
    }

    @Test("Verifies signed indexes, rejects altered payloads, and accepts additive future minor versions")
    func signedIndexVerification() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])

        let document = makeDocument(products: [makeProduct()])
        let envelope = try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(document)
        #expect(try verifier.verify(envelope) == document)

        let alteredPayload = Data("{}".utf8)
        let altered = SignedProductIndexEnvelope(
            schemaVersion: envelope.schemaVersion,
            keyID: envelope.keyID,
            payload: alteredPayload,
            signature: envelope.signature
        )
        do {
            _ = try verifier.verify(altered)
            Issue.record("An altered signed payload was accepted")
        } catch ModaReleaseProtocolError.invalidSignature {
        }

        let future = ProductIndexDocument(
            schemaVersion: "1.1",
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            products: [makeProduct()]
        )
        let futureEnvelope = try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(future)
        #expect(try verifier.verify(futureEnvelope) == future)
    }

    @Test("Refreshes hot-loaded products and falls back to the last verified cache offline")
    func indexRefreshAndCacheFallback() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let fixtureURL = try #require(Bundle.module.url(forResource: "product-index", withExtension: "json"))
        let fixtureData = try Data(contentsOf: fixtureURL)
        let fixtureDocument = try ModaReleaseProtocol.makeDecoder().decode(ProductIndexDocument.self, from: fixtureData)
        let product1 = try #require(fixtureDocument.products.first)
        let product2 = makeProduct(id: "moda.clip", bundleID: "com.modainnovation.modaclip", name: "modaClip")
        let data1 = try signedData(document: fixtureDocument, key: privateKey)
        let data2 = try signedData(document: makeDocument(products: [product1, product2]), key: privateKey)
        let source = MutableIndexSource(data: data1)
        let cache = MemoryProductIndexCache()
        let store = ProductIndexStore(source: source, cache: cache, verifier: verifier)

        let first = try await store.refresh()
        #expect(first.source == .network)
        #expect(first.document.products.count == 1)

        await source.setData(data2)
        let second = try await store.refresh()
        #expect(second.source == .network)
        #expect(second.document.products.map(\.productID) == ["moda.bar", "moda.clip"])

        await source.setData(Data("offline".utf8))
        let fallback = try await store.refresh()
        #expect(fallback.source == .cache)
        #expect(fallback.document.products.map(\.productID) == ["moda.bar", "moda.clip"])
        #expect(fallback.warning?.contains("last verified") == true)

        let tamperedPayload = try second.document.canonicalData()
        let tampered = CachedProductIndex(
            envelope: SignedProductIndexEnvelope(
                schemaVersion: second.document.schemaVersion,
                keyID: "test-key",
                payload: tamperedPayload,
                signature: "invalid"
            )
        )
        try await cache.write(tampered)
        do {
            _ = try await store.loadVerifiedCache()
            Issue.record("A tampered cache was accepted")
        } catch ModaReleaseProtocolError.invalidSignature {
        }
    }

    @Test("Discovers installed applications by bundle metadata and records arm64 self-signed state")
    func discoversInstalledProducts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ModaHubApps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let knownApp = root.appendingPathComponent("A-random-name.app")
        let unknownApp = root.appendingPathComponent("repo-slug-does-not-matter.app")
        try writeAppBundle(
            at: knownApp,
            bundleID: "com.modainnovation.modabar",
            version: "2.3.4",
            build: "234",
            executable: "modaBar"
        )
        try writeAppBundle(
            at: unknownApp,
            bundleID: "com.example.unknown",
            version: "0.1.0",
            build: "1",
            executable: "unknown"
        )

        let detectedAt = Date(timeIntervalSince1970: 1_700_000_123)
        let discoverer = InstalledProductDiscoverer(
            searchPaths: [root],
            architectureReader: StubArchitectureReader(result: [.arm64]),
            signatureInspector: StubSignatureInspector(result: ProductSignatureInspection(
                status: .selfSigned,
                notarization: .notNotarized,
                signingIdentifier: "com.modainnovation.modabar",
                teamIdentifier: nil
            )),
            now: { detectedAt }
        )

        let installations = discoverer.discover(productIDsByBundleID: ["com.modainnovation.modabar": "moda.bar"])
        #expect(installations.count == 2)
        let known = try #require(installations.first { $0.bundleID == "com.modainnovation.modabar" })
        let unknown = try #require(installations.first { $0.bundleID == "com.example.unknown" })
        #expect(known.productID == "moda.bar")
        #expect(known.appPath.standardizedFileURL == knownApp.standardizedFileURL)
        #expect(known.version == "2.3.4")
        #expect(known.build == "234")
        #expect(known.architectures == [.arm64])
        #expect(known.signatureStatus == .selfSigned)
        #expect(known.notarizationStatus == .notNotarized)
        #expect(known.detectedAt == detectedAt)
        #expect(unknown.productID == nil)
    }

    @Test("Shares a unique operation owner lock between Hub and Sparkle callers")
    func operationLock() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ModaHubLock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = ModaUpdateOperationLock(fileURL: url)
        let second = ModaUpdateOperationLock(fileURL: url)
        let lease = try first.acquire(owner: "hub:operation-1")
        #expect(lease.owner == "hub:operation-1")
        do {
            _ = try second.acquire(owner: "sparkle:operation-2")
            Issue.record("A second update owner acquired the lock")
        } catch ModaUpdateOperationLockError.alreadyOwned {
        }
        try first.release(lease)
        let secondLease = try second.acquire(owner: "sparkle:operation-2")
        try second.release(secondLease)
    }
}

private func writeAppBundle(
    at appURL: URL,
    bundleID: String,
    version: String,
    build: String,
    executable: String
) throws {
    let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
    let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    let info: [String: Any] = [
        "CFBundleIdentifier": bundleID,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "CFBundleExecutable": executable,
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
}
