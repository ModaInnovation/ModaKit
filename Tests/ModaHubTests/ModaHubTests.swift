import Foundation
import CryptoKit
import os
import Testing
import ModaAppCore
@testable import ModaHub

private final class SpyArchitectureReader: ProductArchitectureReading, @unchecked Sendable {
    let result: [ProductArchitecture]
    private let recorded = OSAllocatedUnfairLock<[String]>(initialState: [])

    init(result: [ProductArchitecture]) {
        self.result = result
    }

    var inspectedPaths: [String] {
        recorded.withLock { $0 }
    }

    func architectures(for executableURL: URL) -> [ProductArchitecture] {
        recorded.withLock { $0.append(executableURL.path) }
        return result
    }
}

private final class MutableTestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

private final class ThreadSpyArchitectureReader: ProductArchitectureReading, @unchecked Sendable {
    let result: [ProductArchitecture]
    private let recorded = OSAllocatedUnfairLock<(paths: [String], sawMain: Bool)>(initialState: ([], false))

    init(result: [ProductArchitecture]) { self.result = result }

    var inspectedPaths: [String] { recorded.withLock { $0.paths } }
    var sawMainThread: Bool { recorded.withLock { $0.sawMain } }

    func architectures(for executableURL: URL) -> [ProductArchitecture] {
        recorded.withLock {
            $0.paths.append(executableURL.path)
            if Thread.isMainThread { $0.sawMain = true }
        }
        return result
    }
}

private final class ThreadSpySignatureInspector: ProductSignatureInspecting, @unchecked Sendable {
    let result: ProductSignatureInspection
    private let recorded = OSAllocatedUnfairLock<(paths: [String], sawMain: Bool)>(initialState: ([], false))

    init(result: ProductSignatureInspection) { self.result = result }

    var inspectedPaths: [String] { recorded.withLock { $0.paths } }
    var sawMainThread: Bool { recorded.withLock { $0.sawMain } }

    func inspect(appURL: URL) -> ProductSignatureInspection {
        recorded.withLock {
            $0.paths.append(appURL.path)
            if Thread.isMainThread { $0.sawMain = true }
        }
        return result
    }
}

private final class SpySignatureInspector: ProductSignatureInspecting, @unchecked Sendable {
    let result: ProductSignatureInspection
    private let recorded = OSAllocatedUnfairLock<[String]>(initialState: [])

    init(result: ProductSignatureInspection) {
        self.result = result
    }

    var inspectedPaths: [String] {
        recorded.withLock { $0 }
    }

    func inspect(appURL: URL) -> ProductSignatureInspection {
        recorded.withLock { $0.append(appURL.path) }
        return result
    }
}

private final class StubIndexURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> Response
    enum Response {
        case data(statusCode: Int, headers: [String: String], chunks: [Data])
        case failure(Error)
    }

    private static let handlers = OSAllocatedUnfairLock<[String: Handler]>(initialState: [:])
    private static let capturedRequests = OSAllocatedUnfairLock<[String: URLRequest]>(initialState: [:])

    static func register(host: String, handler: @escaping Handler) {
        handlers.withLock { $0[host] = handler }
    }

    static func unregister(host: String) {
        handlers.withLock { _ = $0.removeValue(forKey: host) }
        capturedRequests.withLock { _ = $0.removeValue(forKey: host) }
    }

    static func lastRequest(for host: String) -> URLRequest? {
        capturedRequests.withLock { $0[host] }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return handlers.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.handlers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let currentRequest = request
        Self.capturedRequests.withLock { $0[host] = currentRequest }
        switch handler(request) {
        case let .data(statusCode, headers, chunks):
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: statusCode,
                      httpVersion: "HTTP/1.1",
                      headerFields: headers
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            if (300..<400).contains(statusCode),
               let location = headers["Location"],
               let targetURL = URL(string: location, relativeTo: url)?.absoluteURL {
                var redirectRequest = URLRequest(url: targetURL)
                redirectRequest.httpMethod = "GET"
                client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: response)
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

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

private struct StubSignatureToolRunner: ProductSignatureToolRunning {
    let results: [String: ProductSignatureToolResult]

    func run(executable: String, arguments: [String]) -> ProductSignatureToolResult {
        results[(executable + " " + arguments.joined(separator: " "))]
            ?? ProductSignatureToolResult(output: "", exitStatus: nil, isAvailable: false)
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

private enum TestCacheError: Error {
    case writeFailed
}

private actor FailingWriteIndexCache: ProductIndexCache {
    private var value: CachedProductIndex
    private var persistedSequence: UInt64?
    private var initialized = true
    private var shouldFailWrite = true

    init(value: CachedProductIndex) {
        self.value = value
        self.persistedSequence = value.acceptedSequence
    }

    func setShouldFailWrite(_ shouldFail: Bool) {
        shouldFailWrite = shouldFail
    }

    func read() async throws -> CachedProductIndex {
        value
    }

    func write(_ value: CachedProductIndex) async throws {
        if shouldFailWrite {
            throw TestCacheError.writeFailed
        }
        self.value = value
    }

    func readAcceptedSequence() async throws -> UInt64? {
        persistedSequence
    }

    func writeAcceptedSequence(_ sequence: UInt64) async throws {
        persistedSequence = sequence
    }

    func readInitializationMarker() async throws -> Bool? {
        initialized
    }

    func writeInitializationMarker() async throws {
        initialized = true
    }
}

private actor SidecarReadFailureCache: ProductIndexCache {
    let value: CachedProductIndex

    init(value: CachedProductIndex) {
        self.value = value
    }

    func read() async throws -> CachedProductIndex {
        value
    }

    func write(_ value: CachedProductIndex) async throws {}

    func readAcceptedSequence() async throws -> UInt64? {
        throw TestCacheError.writeFailed
    }

    func writeAcceptedSequence(_ sequence: UInt64) async throws {}

    func readInitializationMarker() async throws -> Bool? {
        true
    }

    func writeInitializationMarker() async throws {}
}

private actor BootstrapWriteFailureCache: ProductIndexCache {
    func read() async throws -> CachedProductIndex {
        throw ModaReleaseProtocolError.cacheUnavailable
    }

    func write(_ value: CachedProductIndex) async throws {
        throw TestCacheError.writeFailed
    }

    func readAcceptedSequence() async throws -> UInt64? {
        nil
    }

    func writeAcceptedSequence(_ sequence: UInt64) async throws {
        throw TestCacheError.writeFailed
    }

    func readInitializationMarker() async throws -> Bool? {
        nil
    }

    func writeInitializationMarker() async throws {
        throw TestCacheError.writeFailed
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
        sequence: 1,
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

    @Test("Localized summaries round-trip and stay optional for catalogs signed before the field existed")
    func localizedSummariesAreOptional() throws {
        let decoder = ModaReleaseProtocol.makeDecoder()
        let translated = ProductDescriptor(
            productID: "moda.bar",
            bundleID: "com.modainnovation.modabar",
            displayName: "modaBar",
            summary: "Menu bar manager for Mac",
            localizedSummaries: ["zh-Hans": "菜单栏管理"]
        )
        let decoded = try decoder.decode(ProductDescriptor.self, from: ModaReleaseProtocol.makeEncoder().encode(translated))
        #expect(decoded == translated)

        let legacy = try ModaReleaseProtocol.makeEncoder().encode(makeProduct())
        #expect(!String(decoding: legacy, as: UTF8.self).contains("localizedSummaries"))
        #expect(try decoder.decode(ProductDescriptor.self, from: legacy).localizedSummaries == nil)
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
            sequence: 2,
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
        let data2 = try signedData(document: ProductIndexDocument(
            sequence: 2,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            products: [product1, product2]
        ), key: privateKey)
        let source = MutableIndexSource(data: data1)
        let cache = MemoryProductIndexCache()
        let store = ProductIndexStore(
            source: source,
            cache: cache,
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(
                cacheTTL: 10_000_000_000,
                offlinePolicy: .allowWithinTTL
            )
        )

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
            ),
            acceptedSequence: second.document.sequence
        )
        try await cache.write(tampered)
        do {
            _ = try await store.loadVerifiedCache()
            Issue.record("A tampered cache was accepted")
        } catch ModaReleaseProtocolError.invalidSignature {
        }
    }

    @Test("Rejects sequence replay across restart and enforces cache TTL and explicit offline policy")
    func sequenceReplayAndFreshnessPolicy() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let latest = ProductIndexDocument(
            sequence: 5,
            generatedAt: now.addingTimeInterval(-10),
            products: [makeProduct()]
        )
        let replay = ProductIndexDocument(
            sequence: 4,
            generatedAt: now.addingTimeInterval(-10),
            products: [makeProduct(id: "old", bundleID: "com.example.old", name: "Old")]
        )
        let cache = MemoryProductIndexCache()
        let source = MutableIndexSource(data: try signedData(document: latest, key: privateKey))
        let policy = ProductIndexFreshnessPolicy(cacheTTL: 100, offlinePolicy: .allowWithinTTL)
        let firstStore = ProductIndexStore(
            source: source,
            cache: cache,
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        #expect(try await firstStore.refresh().document.sequence == 5)

        // A new store restores sequence 5 from the persisted cache before it accepts network data.
        await source.setData(try signedData(document: replay, key: privateKey))
        let restartedStore = ProductIndexStore(
            source: source,
            cache: cache,
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        let fallback = try await restartedStore.refresh()
        #expect(fallback.source == .cache)
        #expect(fallback.document.sequence == 5)
        #expect(try await cache.read().acceptedSequence == 5)

        let expiredCache = MemoryProductIndexCache(value: CachedProductIndex(
            envelope: try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(latest),
            cachedAt: now.addingTimeInterval(-101),
            acceptedSequence: 5
        ), acceptedSequence: 5)
        let offlineSource = DataProductIndexSource(data: Data("offline".utf8))
        let strictStore = ProductIndexStore(
            source: offlineSource,
            cache: expiredCache,
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        do {
            _ = try await strictStore.refresh()
            Issue.record("An expired cache was accepted")
        } catch ModaReleaseProtocolError.staleIndex {
        }

        let disabledStore = ProductIndexStore(
            source: offlineSource,
            cache: expiredCache,
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100, offlinePolicy: .disabled),
            now: { now }
        )
        do {
            _ = try await disabledStore.refresh()
            Issue.record("Offline fallback was accepted while disabled")
        } catch ModaReleaseProtocolError.offlineFallbackDisabled {
        }

        let staleAllowedStore = ProductIndexStore(
            source: offlineSource,
            cache: expiredCache,
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100, offlinePolicy: .allowStale),
            now: { now }
        )
        #expect(try await staleAllowedStore.refresh().document.sequence == 5)
    }

    @Test("Preserves the signed document sequence floor when cache metadata disagrees")
    func signedDocumentRestoresReplayFloorWithInconsistentMetadata() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let accepted = ProductIndexDocument(sequence: 5, generatedAt: now.addingTimeInterval(-10), products: [makeProduct()])
        let replay = ProductIndexDocument(sequence: 4, generatedAt: now.addingTimeInterval(-10), products: [makeProduct(id: "old", bundleID: "com.example.old", name: "Old")])
        let envelope = try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(accepted)
        let cache = MemoryProductIndexCache(value: CachedProductIndex(
            envelope: envelope,
            cachedAt: now,
            acceptedSequence: 0
        ), acceptedSequence: 5)
        let store = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: replay, key: privateKey)),
            cache: cache,
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100, offlinePolicy: .allowWithinTTL),
            now: { now }
        )
        let fallback = try await store.refresh()
        #expect(fallback.source == .cache)
        #expect(fallback.document.sequence == 5)
        #expect(try await cache.read().envelope.decodeDocument().sequence == 5)
    }

    @Test("Fails closed when an existing cache has no replay floor sidecar")
    func missingSidecarFailsClosed() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let cachedDocument = ProductIndexDocument(sequence: 5, generatedAt: now.addingTimeInterval(-10), products: [makeProduct()])
        let replayDocument = ProductIndexDocument(sequence: 4, generatedAt: now.addingTimeInterval(-10), products: [makeProduct(id: "old", bundleID: "com.example.old", name: "Old")])
        let cache = MemoryProductIndexCache(value: CachedProductIndex(
            envelope: try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(cachedDocument),
            cachedAt: now,
            acceptedSequence: 5
        ))
        let store = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: replayDocument, key: privateKey)),
            cache: cache,
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100, offlinePolicy: .allowWithinTTL),
            now: { now }
        )
        do {
            _ = try await store.refresh()
            Issue.record("A cache without a replay floor sidecar was accepted")
        } catch ModaReleaseProtocolError.replayFloorUnavailable {
        }
        do {
            _ = try await store.loadVerifiedCache()
            Issue.record("loadVerifiedCache accepted a cache without a replay floor sidecar")
        } catch ModaReleaseProtocolError.replayFloorUnavailable {
        }
    }

    @Test("Fails closed when replay floor sidecar read fails or disagrees with the cache")
    func sidecarReadFailureAndMismatchFailClosed() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let document = ProductIndexDocument(sequence: 5, generatedAt: now.addingTimeInterval(-10), products: [makeProduct()])
        let envelope = try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(document)
        let value = CachedProductIndex(envelope: envelope, cachedAt: now, acceptedSequence: 5)

        let readFailureStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: document, key: privateKey)),
            cache: SidecarReadFailureCache(value: value),
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100),
            now: { now }
        )
        do {
            _ = try await readFailureStore.refresh()
            Issue.record("A sidecar read failure was accepted")
        } catch ModaReleaseProtocolError.replayFloorUnavailable {
        }

        let mismatchCache = MemoryProductIndexCache(value: value, acceptedSequence: 4)
        let mismatchStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: document, key: privateKey)),
            cache: mismatchCache,
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100),
            now: { now }
        )
        do {
            _ = try await mismatchStore.loadVerifiedCache()
            Issue.record("A mismatched sidecar floor was accepted")
        } catch ModaReleaseProtocolError.replayFloorMismatch {
        }
        do {
            _ = try await mismatchStore.refresh()
            Issue.record("A network refresh accepted a mismatched sidecar floor")
        } catch ModaReleaseProtocolError.replayFloorMismatch {
        }
    }

    @Test("Fails closed on malformed file sidecar and does not bootstrap from an existing cache")
    func malformedSidecarFailsClosed() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let document = ProductIndexDocument(sequence: 5, generatedAt: now.addingTimeInterval(-10), products: [makeProduct()])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ModaHubMalformedFloor-\(UUID().uuidString)")
        let cacheURL = directory.appendingPathComponent("index.json")
        let sequenceURL = directory.appendingPathComponent("index.sequence")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cached = CachedProductIndex(
            envelope: try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(document),
            cachedAt: now,
            acceptedSequence: 5
        )
        try ModaReleaseProtocol.makeEncoder().encode(cached).write(to: cacheURL)
        try Data("not-a-sequence".utf8).write(to: sequenceURL)

        let store = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: document, key: privateKey)),
            cache: FileProductIndexCache(fileURL: cacheURL, sequenceURL: sequenceURL),
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100),
            now: { now }
        )
        do {
            _ = try await store.loadVerifiedCache()
            Issue.record("A malformed sidecar was accepted")
        } catch ModaReleaseProtocolError.replayFloorUnavailable {
        }
    }

    @Test("Round-trips FileProductIndexCache across Store restart and protects marker and sidecar state")
    func fileProductIndexCacheRoundTripAndStateLoss() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let accepted = ProductIndexDocument(sequence: 7, generatedAt: now.addingTimeInterval(-10), products: [makeProduct()])
        let low = ProductIndexDocument(sequence: 6, generatedAt: now.addingTimeInterval(-10), products: [makeProduct(id: "old", bundleID: "com.example.old", name: "Old")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ModaHubFileCache-\(UUID().uuidString)")
        let cacheURL = directory.appendingPathComponent("index.json")
        let sequenceURL = directory.appendingPathComponent("index.sequence")
        let markerURL = directory.appendingPathComponent("index.initialized")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = FileProductIndexCache(
            fileURL: cacheURL,
            sequenceURL: sequenceURL,
            initializationMarkerURL: markerURL
        )
        let policy = ProductIndexFreshnessPolicy(cacheTTL: 100, offlinePolicy: .allowWithinTTL)

        // First install writes cache, replay floor, and initialization marker atomically enough
        // that a newly created Store can restore the same accepted sequence.
        let firstStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: accepted, key: privateKey)),
            cache: cache,
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        #expect(try await firstStore.refresh().document.sequence == 7)
        #expect(FileManager.default.fileExists(atPath: cacheURL.path))
        #expect(FileManager.default.fileExists(atPath: sequenceURL.path))
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
        #expect(try await cache.readAcceptedSequence() == 7)
        #expect(try await cache.readInitializationMarker() == true)

        let restartedStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: low, key: privateKey)),
            cache: FileProductIndexCache(fileURL: cacheURL, sequenceURL: sequenceURL, initializationMarkerURL: markerURL),
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        let fallback = try await restartedStore.refresh()
        #expect(fallback.source == .cache)
        #expect(fallback.document.sequence == 7)

        // A live Store retains its in-memory floor when the persisted sidecar is lowered or
        // removed. Neither state may turn the next low network index into a bootstrap.
        let liveSource = MutableIndexSource(data: try signedData(document: accepted, key: privateKey))
        let liveStore = ProductIndexStore(
            source: liveSource,
            cache: FileProductIndexCache(fileURL: cacheURL, sequenceURL: sequenceURL, initializationMarkerURL: markerURL),
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        #expect(try await liveStore.refresh().document.sequence == 7)
        try JSONEncoder().encode(UInt64(6)).write(to: sequenceURL)
        do {
            _ = try await liveStore.refresh()
            Issue.record("A live Store accepted a lower sidecar floor")
        } catch ModaReleaseProtocolError.replayFloorMismatch {
        }
        // Removing only the cache leaves a lower sidecar. The in-memory floor must remain 7.
        try FileManager.default.removeItem(at: cacheURL)
        await liveSource.setData(try signedData(document: low, key: privateKey))
        do {
            _ = try await liveStore.refresh()
            Issue.record("A live Store accepted a sequence below its in-memory floor")
        } catch ModaReleaseProtocolError.sequenceRollback {
        }

        // A sidecar read failure must preserve that same in-memory floor.
        try FileManager.default.removeItem(at: sequenceURL)
        try FileManager.default.createDirectory(at: sequenceURL, withIntermediateDirectories: true)
        do {
            _ = try await liveStore.refresh()
            Issue.record("A live Store accepted a sequence after sidecar read failure")
        } catch ModaReleaseProtocolError.sequenceRollback {
        }
        try FileManager.default.removeItem(at: sequenceURL)

        // Restore the cache file for the missing-sidecar case below while keeping the marker.
        let acceptedCached = CachedProductIndex(
            envelope: try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(accepted),
            cachedAt: now,
            acceptedSequence: 7
        )
        try ModaReleaseProtocol.makeEncoder().encode(acceptedCached).write(to: cacheURL)

        // Removing only the floor makes an existing cache fail closed.
        let missingSidecarStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: low, key: privateKey)),
            cache: FileProductIndexCache(fileURL: cacheURL, sequenceURL: sequenceURL, initializationMarkerURL: markerURL),
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        do {
            _ = try await missingSidecarStore.refresh()
            Issue.record("An existing file cache bootstrapped after sidecar deletion")
        } catch ModaReleaseProtocolError.replayFloorUnavailable {
        }

        // A malformed floor is equally fail closed.
        try Data("broken".utf8).write(to: sequenceURL)
        do {
            _ = try await missingSidecarStore.loadVerifiedCache()
            Issue.record("An existing file cache loaded with a malformed sidecar")
        } catch ModaReleaseProtocolError.replayFloorUnavailable {
        }

        // With marker retained, removing both replaceable files does not create a new bootstrap.
        try FileManager.default.removeItem(at: cacheURL)
        try FileManager.default.removeItem(at: sequenceURL)
        let noFilesStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: low, key: privateKey)),
            cache: FileProductIndexCache(fileURL: cacheURL, sequenceURL: sequenceURL, initializationMarkerURL: markerURL),
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        do {
            _ = try await noFilesStore.refresh()
            Issue.record("A marked file store bootstrapped after cache and sidecar deletion")
        } catch ModaReleaseProtocolError.replayFloorUnavailable {
        }

        // A fresh cache with a blocked sidecar path must reject bootstrap success.
        let blockedParent = directory.appendingPathComponent("blocked")
        try Data("file".utf8).write(to: blockedParent)
        let failingCache = FileProductIndexCache(
            fileURL: directory.appendingPathComponent("fresh.json"),
            sequenceURL: blockedParent.appendingPathComponent("sequence"),
            initializationMarkerURL: directory.appendingPathComponent("fresh.initialized")
        )
        let failingBootstrap = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: accepted, key: privateKey)),
            cache: failingCache,
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        do {
            _ = try await failingBootstrap.refresh()
            Issue.record("Bootstrap succeeded while replay floor sidecar persistence failed")
        } catch ModaReleaseProtocolError.cachePersistenceFailed {
        }
    }

    @Test("Allows a fresh install bootstrap only after atomic sidecar persistence succeeds")
    func bootstrapSidecarWriteFailureIsRejected() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let document = ProductIndexDocument(sequence: 1, generatedAt: now.addingTimeInterval(-10), products: [makeProduct()])
        let store = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: document, key: privateKey)),
            cache: BootstrapWriteFailureCache(),
            verifier: verifier,
            freshnessPolicy: ProductIndexFreshnessPolicy(cacheTTL: 100),
            now: { now }
        )
        do {
            _ = try await store.refresh()
            Issue.record("Bootstrap succeeded without persisting its replay floor")
        } catch ModaReleaseProtocolError.cachePersistenceFailed {
        }
    }

    @Test("Refuses a network result when cache write fails and preserves its sequence floor after restart")
    func cacheWriteFailurePersistsSequenceFloor() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let old = ProductIndexDocument(sequence: 1, generatedAt: now.addingTimeInterval(-10), products: [makeProduct()])
        let fresh = ProductIndexDocument(sequence: 2, generatedAt: now.addingTimeInterval(-10), products: [makeProduct(id: "new", bundleID: "com.example.new", name: "New")])
        let oldEnvelope = try ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(old)
        let cache = FailingWriteIndexCache(value: CachedProductIndex(
            envelope: oldEnvelope,
            cachedAt: now,
            acceptedSequence: 1
        ))
        let policy = ProductIndexFreshnessPolicy(cacheTTL: 100, offlinePolicy: .allowWithinTTL)
        let source = DataProductIndexSource(data: try signedData(document: fresh, key: privateKey))
        let firstStore = ProductIndexStore(source: source, cache: cache, verifier: verifier, freshnessPolicy: policy, now: { now })
        do {
            _ = try await firstStore.refresh()
            Issue.record("A network result was reported successful after cache write failure")
        } catch ModaReleaseProtocolError.cachePersistenceFailed {
        }
        #expect(try await cache.readAcceptedSequence() == 2)

        // Partial write left cached sequence 1 behind sidecar floor 2:
        // loadVerifiedCache must not serve the stale envelope, and refresh must reject rollback
        // while allowing a verified index with sequence >= 2 to repair the cache.
        let restartedStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: old, key: privateKey)),
            cache: cache,
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        do {
            _ = try await restartedStore.loadVerifiedCache()
            Issue.record("loadVerifiedCache served a stale cache behind the replay floor")
        } catch ModaReleaseProtocolError.cacheUnavailable {
        }
        do {
            _ = try await restartedStore.refresh()
            Issue.record("The old sequence re-entered after a failed cache write and restart")
        } catch ModaReleaseProtocolError.sequenceRollback(let previous, let received) {
            #expect(previous == 2)
            #expect(received == 1)
        }

        await cache.setShouldFailWrite(false)
        let repairingStore = ProductIndexStore(
            source: DataProductIndexSource(data: try signedData(document: fresh, key: privateKey)),
            cache: cache,
            verifier: verifier,
            freshnessPolicy: policy,
            now: { now }
        )
        let repaired = try await repairingStore.refresh()
        #expect(repaired.source == .network)
        #expect(repaired.document.sequence == 2)
        let verified = try await repairingStore.loadVerifiedCache()
        #expect(verified.source == .cache)
        #expect(verified.document.sequence == 2)
    }

    @Test("Validates entitlement schema versions and envelope-document schema agreement")
    func entitlementSchemaValidation() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let verifier = try ProductIndexVerifier(rawTrustedKeys: ["test-key": privateKey.publicKey.rawRepresentation])
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let futureMinor = ProductIndexDocument(
            sequence: 1,
            generatedAt: fixedDate,
            products: [makeProduct()],
            entitlements: [EntitlementSnapshot(schemaVersion: "1.1", productID: "moda.bar", capturedAt: fixedDate)]
        )
        #expect(try verifier.verify(ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(futureMinor)) == futureMinor)

        for schemaVersion in ["2.0", "99.0"] {
            let invalid = ProductIndexDocument(
                sequence: 1,
                generatedAt: fixedDate,
                products: [makeProduct()],
                entitlements: [EntitlementSnapshot(schemaVersion: schemaVersion, productID: "moda.bar", capturedAt: fixedDate)]
            )
            do {
                _ = try verifier.verify(ProductIndexSigner(keyID: "test-key", privateKey: privateKey).sign(invalid))
                Issue.record("Entitlement schema \(schemaVersion) was accepted")
            } catch ModaReleaseProtocolError.incompatibleSchema {
            }
        }

        let mismatchedDocument = ProductIndexDocument(
            schemaVersion: "1.1",
            sequence: 1,
            generatedAt: fixedDate,
            products: [makeProduct()]
        )
        let payload = try mismatchedDocument.canonicalData()
        let mismatchedSignature = try ProductIndexVerifier.signature(
            for: payload,
            schemaVersion: "1.0",
            keyID: "test-key",
            privateKey: privateKey
        )
        let mismatchedEnvelope = SignedProductIndexEnvelope(
            schemaVersion: "1.0",
            keyID: "test-key",
            payload: payload,
            signature: mismatchedSignature
        )
        do {
            _ = try verifier.verify(mismatchedEnvelope)
            Issue.record("Envelope and document schema versions were accepted as different")
        } catch ModaReleaseProtocolError.schemaVersionMismatch(let envelope, let document) {
            #expect(envelope == "1.0")
            #expect(document == "1.1")
        }
    }

    @Test("Classifies notarization from spctl exit status and structured source output")
    func notarizationClassification() {
        let display = ProductSignatureToolResult(
            output: "Identifier=com.modainnovation.modabar\nAuthority=Developer ID Application: Moda Innovation\n",
            exitStatus: 0
        )
        let verified = ProductSignatureToolResult(output: "valid", exitStatus: 0)
        let cases: [(ProductSignatureToolResult, NotarizationStatus)] = [
            (ProductSignatureToolResult(output: "path: accepted\nsource=Notarized Developer ID\n", exitStatus: 0), .notarized),
            (ProductSignatureToolResult(output: "path: accepted\nsource=Developer ID Application\n", exitStatus: 0), .unnotarized),
            (ProductSignatureToolResult(output: "path: accepted\nsource=UnNotarized Developer ID\n", exitStatus: 0), .unnotarized),
            (ProductSignatureToolResult(output: "path: accepted\nsource=NOT NOTARIZED\n", exitStatus: 0), .unnotarized),
            (ProductSignatureToolResult(output: "path: rejected\nsource=Notarized Developer ID\n", exitStatus: 1), .rejected),
            (ProductSignatureToolResult(output: "", exitStatus: nil, isAvailable: false), .toolUnavailable),
            (ProductSignatureToolResult(output: "path: accepted\nassessment=accepted\n", exitStatus: 0), .unknown),
        ]
        for (spctl, expected) in cases {
            let inspector = SystemProductSignatureInspector(runner: StubSignatureToolRunner(
                results: [
                    "/usr/bin/codesign --display --verbose=4 /tmp/modaBar.app": display,
                    "/usr/bin/codesign --verify --deep --strict --verbose=2 /tmp/modaBar.app": verified,
                    "/usr/sbin/spctl --assess --type execute --verbose=4 /tmp/modaBar.app": spctl,
                ]
            ))
            #expect(inspector.inspect(appURL: URL(fileURLWithPath: "/tmp/modaBar.app")).notarization == expected)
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
        let archSpy = SpyArchitectureReader(result: [.arm64])
        let sigSpy = SpySignatureInspector(result: ProductSignatureInspection(
            status: .selfSigned,
            notarization: .notNotarized,
            signingIdentifier: "com.modainnovation.modabar",
            teamIdentifier: nil
        ))
        let discoverer = InstalledProductDiscoverer(
            searchPaths: [root],
            architectureReader: archSpy,
            signatureInspector: sigSpy,
            now: { detectedAt }
        )

        // Default onlyKnownProducts=true skips unrelated bundles before spawning subprocesses.
        let filtered = discoverer.discover(productIDsByBundleID: ["com.modainnovation.modabar": "moda.bar"])
        #expect(filtered.count == 1)
        let known = try #require(filtered.first)
        #expect(known.productID == "moda.bar")
        #expect(known.appPath.standardizedFileURL == knownApp.standardizedFileURL)
        #expect(known.version == "2.3.4")
        #expect(known.build == "234")
        #expect(known.architectures == [.arm64])
        #expect(known.signatureStatus == .selfSigned)
        #expect(known.notarizationStatus == .notNotarized)
        #expect(known.detectedAt == detectedAt)
        #expect(archSpy.inspectedPaths.count == 1)
        #expect(archSpy.inspectedPaths.first?.contains("A-random-name.app") == true)
        #expect(sigSpy.inspectedPaths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == [knownApp.resolvingSymlinksInPath().path])

        // onlyKnownProducts=false discovers all bundles.
        let all = discoverer.discover(
            productIDsByBundleID: ["com.modainnovation.modabar": "moda.bar"],
            onlyKnownProducts: false
        )
        #expect(all.count == 2)
        let unknown = try #require(all.first { $0.bundleID == "com.example.unknown" })
        #expect(unknown.productID == nil)

        // Empty filter with onlyKnownProducts=true returns [] symmetrically without scanning;
        // bare discover() and onlyKnownProducts=false discover all bundles.
        let archCountBeforeEmpty = archSpy.inspectedPaths.count
        let sigCountBeforeEmpty = sigSpy.inspectedPaths.count
        #expect(discoverer.discover(productIDsByBundleID: [:]).isEmpty)
        #expect(discoverer.discover(productIDsByBundleID: [:], onlyKnownProducts: true).isEmpty)
        #expect(discoverer.discover(products: []).isEmpty)
        #expect(archSpy.inspectedPaths.count == archCountBeforeEmpty)
        #expect(sigSpy.inspectedPaths.count == sigCountBeforeEmpty)
        #expect(discoverer.discover(productIDsByBundleID: [:], onlyKnownProducts: false).count == 2)
        #expect(discoverer.discover(products: [], onlyKnownProducts: false).count == 2)
        #expect(discoverer.discover().count == 2)
    }

    @Test("discoverAsync inspects off the main thread and reuses a short-TTL cache")
    @MainActor
    func discoverAsyncCacheAndOffMainThread() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ModaHubAsyncApps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let firstApp = root.appendingPathComponent("modaBar.app")
        let secondApp = root.appendingPathComponent("modaShot.app")
        try writeAppBundle(at: firstApp, bundleID: "com.modainnovation.modabar", version: "1.0.0", build: "1", executable: "modaBar")
        try writeAppBundle(at: secondApp, bundleID: "com.modainnovation.modashot", version: "1.0.0", build: "1", executable: "modaShot")

        let archSpy = ThreadSpyArchitectureReader(result: [.arm64])
        let sigSpy = ThreadSpySignatureInspector(result: ProductSignatureInspection(
            status: .selfSigned,
            notarization: .notNotarized
        ))
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_700_000_000))
        let discoverer = InstalledProductDiscoverer(
            searchPaths: [root],
            architectureReader: archSpy,
            signatureInspector: sigSpy,
            now: { clock.now },
            inspectionCacheTTL: 30,
            inspectionConcurrency: 2
        )

        let first = await discoverer.discoverAsync(productIDsByBundleID: [:], onlyKnownProducts: false)
        #expect(first.count == 2)
        #expect(archSpy.inspectedPaths.count == 2)
        #expect(sigSpy.inspectedPaths.count == 2)
        #expect(!archSpy.sawMainThread)
        #expect(!sigSpy.sawMainThread)

        let cached = await discoverer.discoverAsync(productIDsByBundleID: [:], onlyKnownProducts: false)
        #expect(cached.count == 2)
        #expect(archSpy.inspectedPaths.count == 2)
        #expect(sigSpy.inspectedPaths.count == 2)

        let bypassed = await discoverer.discoverAsync(
            productIDsByBundleID: [:],
            onlyKnownProducts: false,
            bypassCache: true
        )
        #expect(bypassed.count == 2)
        #expect(archSpy.inspectedPaths.count == 4)
        #expect(sigSpy.inspectedPaths.count == 4)

        discoverer.clearInspectionCache()
        let afterClear = await discoverer.discoverAsync()
        #expect(afterClear.count == 2)
        #expect(sigSpy.inspectedPaths.count == 6)

        try writeAppBundle(at: firstApp, bundleID: "com.modainnovation.modabar", version: "1.0.1", build: "2", executable: "modaBar")
        let afterVersionChange = await discoverer.discoverAsync()
        #expect(afterVersionChange.contains { $0.bundleID == "com.modainnovation.modabar" && $0.version == "1.0.1" })
        #expect(sigSpy.inspectedPaths.count == 7)

        clock.now = clock.now.addingTimeInterval(31)
        let afterTTL = await discoverer.discoverAsync()
        #expect(afterTTL.count == 2)
        #expect(sigSpy.inspectedPaths.count == 9)

        // Synchronous discover() stays uncached and source-compatible.
        let syncCountBefore = sigSpy.inspectedPaths.count
        #expect(discoverer.discover().count == 2)
        #expect(sigSpy.inspectedPaths.count == syncCountBefore + 2)
    }

    @Test("Deduplicates duplicate bundleIDs in discover(products:) keeping the first productID")
    func discoversProductsDeduplicatesDuplicateBundleIDs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ModaHubDupes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try writeAppBundle(
            at: root.appendingPathComponent("modaBar.app"),
            bundleID: "com.modainnovation.modabar",
            version: "1.0.0",
            build: "1",
            executable: "modaBar"
        )
        let discoverer = InstalledProductDiscoverer(
            searchPaths: [root],
            architectureReader: StubArchitectureReader(result: [.arm64]),
            signatureInspector: StubSignatureInspector(result: ProductSignatureInspection(
                status: .selfSigned,
                notarization: .notNotarized
            ))
        )
        let products = [
            makeProduct(id: "moda.bar.first", bundleID: "com.modainnovation.modabar", name: "modaBar"),
            makeProduct(id: "moda.bar.second", bundleID: "com.modainnovation.modabar", name: "modaBar Dup"),
        ]
        let installations = discoverer.discover(products: products)
        #expect(installations.count == 1)
        #expect(installations.first?.productID == "moda.bar.first")
    }

    @Test("Drains large stdout and stderr concurrently and terminates hung subprocesses cleanly")
    func subprocessPipeDrainAndTimeout() {
        let runner = SystemProductSignatureToolRunner(timeout: 5.0)
        // Write >128 KB to both stdout and stderr to exceed typical 64 KB pipe buffers.
        let largeOutputScript = #"i=0; chunk=$(printf 'A%.0s' $(seq 1 1024)); while [ $i -lt 140 ]; do printf '%s\n' "$chunk"; printf '%s\n' "$chunk" >&2; i=$((i+1)); done"#
        let largeResult = runner.run(executable: "/bin/sh", arguments: ["-c", largeOutputScript])
        #expect(largeResult.isAvailable)
        #expect(largeResult.exitStatus == 0)
        #expect(largeResult.output.utf8.count > 256 * 1024)

        let shortRunner = SystemProductSignatureToolRunner(timeout: 0.2)
        let start = Date()
        let timeoutResult = shortRunner.run(executable: "/bin/sleep", arguments: ["10"])
        let elapsed = Date().timeIntervalSince(start)
        #expect(!timeoutResult.isAvailable)
        #expect(timeoutResult.exitStatus == nil)
        #expect(elapsed < 1.5)

        let archReader = SystemProductArchitectureReader(timeout: 0.2, executablePath: "/bin/sleep")
        let archStart = Date()
        let archs = archReader.architectures(for: URL(fileURLWithPath: "10"))
        let archElapsed = Date().timeIntervalSince(archStart)
        #expect(!archs.isEmpty)
        #expect(archElapsed < 1.5)
    }

    @Test("URLProductIndexSource enforces HTTPS, redirect scheme, UA, timeout, and payload byte cap")
    func urlProductIndexSourceHardening() async throws {
        let host = "index-\(UUID().uuidString.lowercased()).example.invalid"
        defer { StubIndexURLProtocol.unregister(host: host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubIndexURLProtocol.self]
        let session = URLSession(configuration: config)

        // 1. Rejects non-HTTPS URLs before making any request.
        for badURL in [
            URL(string: "http://\(host)/index.json")!,
            URL(string: "file:///tmp/index.json")!,
        ] {
            let source = URLProductIndexSource(url: badURL, session: session)
            do {
                _ = try await source.fetchIndexData()
                Issue.record("Non-HTTPS URL was accepted: \(badURL)")
            } catch let error as URLError {
                #expect(error.code == .unsupportedURL)
            }
        }
        #expect(StubIndexURLProtocol.lastRequest(for: host) == nil)

        // 2. Rejects HTTPS -> HTTP downgrade redirect.
        StubIndexURLProtocol.register(host: host) { _ in
            .data(
                statusCode: 302,
                headers: ["Location": "http://\(host)/downgraded.json"],
                chunks: []
            )
        }
        let redirectSource = URLProductIndexSource(url: URL(string: "https://\(host)/redirect")!, session: session)
        do {
            _ = try await redirectSource.fetchIndexData()
            Issue.record("HTTPS->HTTP downgrade redirect was accepted")
        } catch let error as URLError {
            #expect(error.code == .unsupportedURL)
        }

        // 3. Rejects oversized Content-Length header.
        StubIndexURLProtocol.register(host: host) { _ in
            .data(
                statusCode: 200,
                headers: ["Content-Length": "1024"],
                chunks: [Data(repeating: 0x61, count: 16)]
            )
        }
        let headerCapSource = URLProductIndexSource(
            url: URL(string: "https://\(host)/big-header")!,
            session: session,
            maxResponseBytes: 128
        )
        do {
            _ = try await headerCapSource.fetchIndexData()
            Issue.record("Oversized Content-Length was accepted")
        } catch let error as URLError {
            #expect(error.code == .dataLengthExceedsMaximum)
        }

        // 4. Rejects streaming response exceeding maxResponseBytes without Content-Length.
        StubIndexURLProtocol.register(host: host) { _ in
            .data(
                statusCode: 200,
                headers: [:],
                chunks: [Data(repeating: 0x61, count: 80), Data(repeating: 0x62, count: 80)]
            )
        }
        let streamCapSource = URLProductIndexSource(
            url: URL(string: "https://\(host)/big-stream")!,
            session: session,
            maxResponseBytes: 128
        )
        do {
            _ = try await streamCapSource.fetchIndexData()
            Issue.record("Oversized streaming body was accepted")
        } catch let error as URLError {
            #expect(error.code == .dataLengthExceedsMaximum)
        }

        // 5. Sends User-Agent and timeoutInterval and returns valid payload within cap.
        let payload = Data(#"{"ok":true}"#.utf8)
        StubIndexURLProtocol.register(host: host) { _ in
            .data(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [payload]
            )
        }
        let expectedUA = ModaClientUserAgent.makeClientUserAgent()
        let okSource = URLProductIndexSource(
            url: URL(string: "https://\(host)/index.json")!,
            session: session,
            timeoutInterval: 9,
            maxResponseBytes: 128
        )
        let fetched = try await okSource.fetchIndexData()
        #expect(fetched == payload)
        let request = try #require(StubIndexURLProtocol.lastRequest(for: host))
        #expect(request.value(forHTTPHeaderField: "User-Agent") == expectedUA)
        #expect(request.timeoutInterval == 9)
    }

    @Test("URLProductIndexSource reads chunked bodies and enforces the inclusive byte cap")
    func urlProductIndexSourceChunkedReadAndSizeLimit() async throws {
        let host = "index-chunk-\(UUID().uuidString.lowercased()).example.invalid"
        defer { StubIndexURLProtocol.unregister(host: host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubIndexURLProtocol.self]
        let session = URLSession(configuration: config)

        let chunkSize = URLProductIndexSource.responseReadChunkSize
        let multiChunkPayload = Data((0..<(chunkSize + 128)).map { UInt8($0 % 251) })
        StubIndexURLProtocol.register(host: host) { _ in
            .data(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [
                    Data(multiChunkPayload.prefix(chunkSize)),
                    Data(multiChunkPayload.suffix(128)),
                ]
            )
        }
        let multiChunkSource = URLProductIndexSource(
            url: URL(string: "https://\(host)/multi-chunk")!,
            session: session,
            maxResponseBytes: multiChunkPayload.count
        )
        let fetched = try await multiChunkSource.fetchIndexData()
        #expect(fetched == multiChunkPayload)

        let exactCapPayload = Data(repeating: 0x63, count: 256)
        StubIndexURLProtocol.register(host: host) { _ in
            .data(
                statusCode: 200,
                headers: [:],
                chunks: [Data(exactCapPayload.prefix(100)), Data(exactCapPayload.suffix(156))]
            )
        }
        let exactCapSource = URLProductIndexSource(
            url: URL(string: "https://\(host)/exact-cap")!,
            session: session,
            maxResponseBytes: 256
        )
        #expect(try await exactCapSource.fetchIndexData() == exactCapPayload)

        StubIndexURLProtocol.register(host: host) { _ in
            .data(
                statusCode: 200,
                headers: [:],
                chunks: [
                    Data(repeating: 0x64, count: chunkSize),
                    Data(repeating: 0x65, count: 8),
                ]
            )
        }
        let overflowSource = URLProductIndexSource(
            url: URL(string: "https://\(host)/chunk-overflow")!,
            session: session,
            maxResponseBytes: chunkSize + 4
        )
        do {
            _ = try await overflowSource.fetchIndexData()
            Issue.record("Chunked body exceeding maxResponseBytes was accepted")
        } catch let error as URLError {
            #expect(error.code == .dataLengthExceedsMaximum)
        }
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
