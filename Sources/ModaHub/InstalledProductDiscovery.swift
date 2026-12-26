import Darwin
import Foundation
import os

private enum ProductDiscoverySubprocess {
    struct Result: Equatable, Sendable {
        let stdout: Data
        let stderr: Data
        let exitStatus: Int32?
        let timedOut: Bool
        let launchFailed: Bool
    }

    static func run(executable: String, arguments: [String], timeout: TimeInterval) -> Result {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let terminationSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            terminationSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            return Result(stdout: Data(), stderr: Data(), exitStatus: nil, timedOut: false, launchFailed: true)
        }

        let stdoutBox = OSAllocatedUnfairLock(initialState: Data())
        let stderrBox = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()
        let readQueue = DispatchQueue.global(qos: .userInitiated)
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        readGroup.enter()
        readQueue.async {
            defer {
                try? stdoutHandle.close()
                readGroup.leave()
            }
            if let data = try? stdoutHandle.readToEnd() {
                stdoutBox.withLock { $0 = data }
            }
        }

        readGroup.enter()
        readQueue.async {
            defer {
                try? stderrHandle.close()
                readGroup.leave()
            }
            if let data = try? stderrHandle.readToEnd() {
                stderrBox.withLock { $0 = data }
            }
        }

        let effectiveTimeout = max(0.05, timeout)
        let waitResult = terminationSemaphore.wait(timeout: .now() + effectiveTimeout)
        if waitResult == .timedOut {
            if process.isRunning {
                process.terminate()
                let graceResult = terminationSemaphore.wait(timeout: .now() + 0.25)
                if graceResult == .timedOut && process.isRunning && process.processIdentifier > 0 {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                    _ = terminationSemaphore.wait(timeout: .now() + 0.5)
                }
            }
            _ = readGroup.wait(timeout: .now() + 0.25)
            return Result(stdout: Data(), stderr: Data(), exitStatus: nil, timedOut: true, launchFailed: false)
        }

        process.waitUntilExit()
        _ = readGroup.wait(timeout: .now() + 2.0)

        return Result(
            stdout: stdoutBox.withLock { $0 },
            stderr: stderrBox.withLock { $0 },
            exitStatus: process.terminationStatus,
            timedOut: false,
            launchFailed: false
        )
    }
}

public struct ProductSignatureInspection: Equatable, Sendable {
    public let status: CodeSignatureStatus
    public let notarization: NotarizationStatus
    public let signingIdentifier: String?
    public let teamIdentifier: String?

    public init(
        status: CodeSignatureStatus,
        notarization: NotarizationStatus,
        signingIdentifier: String? = nil,
        teamIdentifier: String? = nil
    ) {
        self.status = status
        self.notarization = notarization
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
    }
}

public protocol ProductArchitectureReading: Sendable {
    func architectures(for executableURL: URL) -> [ProductArchitecture]
}

public protocol ProductSignatureInspecting: Sendable {
    func inspect(appURL: URL) -> ProductSignatureInspection
}

public struct ProductSignatureToolResult: Equatable, Sendable {
    public let output: String
    public let exitStatus: Int32?
    public let isAvailable: Bool

    public init(output: String, exitStatus: Int32?, isAvailable: Bool = true) {
        self.output = output
        self.exitStatus = exitStatus
        self.isAvailable = isAvailable
    }
}

public protocol ProductSignatureToolRunning: Sendable {
    func run(executable: String, arguments: [String]) -> ProductSignatureToolResult
}

public struct SystemProductSignatureToolRunner: ProductSignatureToolRunning {
    public static let defaultTimeout: TimeInterval = 15.0

    public let timeout: TimeInterval

    public init(timeout: TimeInterval = SystemProductSignatureToolRunner.defaultTimeout) {
        self.timeout = max(0.05, timeout)
    }

    public func run(executable: String, arguments: [String]) -> ProductSignatureToolResult {
        let result = ProductDiscoverySubprocess.run(
            executable: executable,
            arguments: arguments,
            timeout: timeout
        )
        if result.launchFailed || result.timedOut {
            return ProductSignatureToolResult(output: "", exitStatus: nil, isAvailable: false)
        }
        var combined = result.stdout
        if !result.stdout.isEmpty && !result.stderr.isEmpty && result.stdout.last != UInt8(ascii: "\n") {
            combined.append(UInt8(ascii: "\n"))
        }
        combined.append(result.stderr)
        return ProductSignatureToolResult(
            output: String(data: combined, encoding: .utf8) ?? "",
            exitStatus: result.exitStatus
        )
    }
}

public struct SystemProductArchitectureReader: ProductArchitectureReading {
    public static let defaultTimeout: TimeInterval = 15.0

    public let timeout: TimeInterval
    internal let executablePath: String

    public init(timeout: TimeInterval = SystemProductArchitectureReader.defaultTimeout) {
        self.init(timeout: timeout, executablePath: "/usr/bin/lipo")
    }

    internal init(
        timeout: TimeInterval = SystemProductArchitectureReader.defaultTimeout,
        executablePath: String = "/usr/bin/lipo"
    ) {
        self.timeout = max(0.05, timeout)
        self.executablePath = executablePath
    }

    public func architectures(for executableURL: URL) -> [ProductArchitecture] {
        guard let output = runTool(
            executable: executablePath,
            arguments: ["-archs", executableURL.path]
        ) else {
            #if arch(arm64)
            return [.arm64]
            #elseif arch(x86_64)
            return [.x86_64]
            #else
            return [.other("unknown")]
            #endif
        }

        let normalized = output
            .replacingOccurrences(of: "Architectures in the fat file: \(executableURL.path) are:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let values = normalized.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
        let architectures = values.map { ProductArchitecture(rawValue: String($0)) }
        return architectures.isEmpty ? [.other("unknown")] : architectures
    }

    private func runTool(executable: String, arguments: [String]) -> String? {
        let result = ProductDiscoverySubprocess.run(
            executable: executable,
            arguments: arguments,
            timeout: timeout
        )
        guard !result.launchFailed, !result.timedOut, result.exitStatus == 0 else {
            return nil
        }
        return String(data: result.stdout, encoding: .utf8)
    }
}

public struct SystemProductSignatureInspector: ProductSignatureInspecting {
    private let runner: any ProductSignatureToolRunning

    public init(runner: any ProductSignatureToolRunning = SystemProductSignatureToolRunner()) {
        self.runner = runner
    }

    public func inspect(appURL: URL) -> ProductSignatureInspection {
        let displayResult = runner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--display", "--verbose=4", appURL.path]
        )
        let verifyResult = runner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", "--verbose=2", appURL.path]
        )
        let display = displayResult.output
        let verified = verifyResult.isAvailable && verifyResult.exitStatus == 0

        let identifier = Self.value(after: "Identifier=", in: display)
        let teamIdentifier = Self.value(after: "TeamIdentifier=", in: display)
        let status: CodeSignatureStatus
        if verified {
            let authorities = display
                .split(separator: "\n")
                .map(String.init)
                .filter { $0.hasPrefix("Authority=") }
            if authorities.contains(where: { $0.localizedCaseInsensitiveContains("Developer ID") }) {
                status = .developerID
            } else if authorities.contains(where: {
                $0.localizedCaseInsensitiveContains("Apple Distribution")
                    || $0.localizedCaseInsensitiveContains("3rd Party Mac Developer")
            }) {
                status = .appStore
            } else {
                // A valid signature outside Apple's distribution authorities is intentionally
                // surfaced as self-signed. This is the state of current Moda product builds.
                status = .selfSigned
            }
        } else if !displayResult.isAvailable || !verifyResult.isAvailable {
            status = .unknown
        } else if display.isEmpty || display.localizedCaseInsensitiveContains("not signed at all") {
            status = .unsigned
        } else {
            status = .invalid
        }

        let notarization: NotarizationStatus
        if !displayResult.isAvailable || !verifyResult.isAvailable {
            notarization = .unknown
        } else {
            let assessment = runner.run(
                executable: "/usr/sbin/spctl",
                arguments: ["--assess", "--type", "execute", "--verbose=4", appURL.path]
            )
            notarization = Self.notarizationStatus(from: assessment)
        }

        return ProductSignatureInspection(
            status: status,
            notarization: notarization,
            signingIdentifier: identifier,
            teamIdentifier: teamIdentifier
        )
    }

    private static func value(after prefix: String, in text: String) -> String? {
        text.split(separator: "\n")
            .map(String.init)
            .first(where: { $0.hasPrefix(prefix) })
            .map { String($0.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func notarizationStatus(from result: ProductSignatureToolResult) -> NotarizationStatus {
        guard result.isAvailable else { return .toolUnavailable }
        guard result.exitStatus == 0 else { return .rejected }

        let fields = result.output
            .split(whereSeparator: { $0.isNewline })
            .reduce(into: [String: String]()) { fields, line in
                let pieces = line.split(separator: "=", maxSplits: 1).map(String.init)
                guard pieces.count == 2 else { return }
                fields[pieces[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] =
                    pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        guard let source = fields["source"]?.lowercased() else {
            return .unknown
        }
        let normalized = source
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
        let negativeNotarization = normalized.contains("unnotarized")
            || normalized.contains("not notarized")
            || normalized.contains("notarized: no")
            || normalized.contains("notarized=no")
            || normalized.contains("notarized=false")
            || normalized.contains("notarization: no")
            || normalized.contains("notarization=no")
            || normalized.contains("notarization=false")
        if negativeNotarization {
            return .unnotarized
        }
        if normalized.contains("notarized") {
            return .notarized
        }
        if normalized.contains("developer id") || normalized.contains("app store") {
            return .unnotarized
        }
        return .unknown
    }
}

public struct InstalledProductDiscoverer: Sendable {
    public static let defaultSearchPaths: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
    ]
    public static let defaultInspectionCacheTTL: TimeInterval = 30
    public static let defaultInspectionConcurrency = 4

    public let searchPaths: [URL]
    public let architectureReader: any ProductArchitectureReading
    public let signatureInspector: any ProductSignatureInspecting
    public let now: @Sendable () -> Date
    public let inspectionCacheTTL: TimeInterval
    public let inspectionConcurrency: Int
    private let inspectionCache: InspectionCache

    public init(
        searchPaths: [URL] = InstalledProductDiscoverer.defaultSearchPaths,
        architectureReader: any ProductArchitectureReading = SystemProductArchitectureReader(),
        signatureInspector: any ProductSignatureInspecting = SystemProductSignatureInspector(),
        now: (@Sendable () -> Date)? = nil,
        inspectionCacheTTL: TimeInterval = InstalledProductDiscoverer.defaultInspectionCacheTTL,
        inspectionConcurrency: Int = InstalledProductDiscoverer.defaultInspectionConcurrency
    ) {
        self.searchPaths = searchPaths
        self.architectureReader = architectureReader
        self.signatureInspector = signatureInspector
        self.now = now ?? { Date() }
        self.inspectionCacheTTL = max(0, inspectionCacheTTL)
        self.inspectionConcurrency = max(1, inspectionConcurrency)
        self.inspectionCache = InspectionCache()
    }

    /// Finds all applications in `searchPaths` by their bundle metadata.
    public func discover() -> [Installation] {
        discover(productIDsByBundleID: [:], onlyKnownProducts: false)
    }

    /// Finds applications by their bundle metadata. The identity map only maps a previously
    /// published bundle ID to a product ID. No repository slug is inspected or used.
    /// When `onlyKnownProducts` is `true` (default), an empty map returns `[]` without scanning.
    public func discover(
        productIDsByBundleID: [String: String],
        onlyKnownProducts: Bool = true
    ) -> [Installation] {
        discoverSynchronously(
            productIDsByBundleID: productIDsByBundleID,
            onlyKnownProducts: onlyKnownProducts,
            useCache: false
        )
    }

    public func discover(
        products: [ProductDescriptor],
        onlyKnownProducts: Bool = true
    ) -> [Installation] {
        let map = Dictionary(
            products.map { ($0.bundleID, $0.productID) },
            uniquingKeysWith: { first, _ in first }
        )
        return discover(productIDsByBundleID: map, onlyKnownProducts: onlyKnownProducts)
    }

    /// Enumerates applications and inspects signatures off the caller's executor.
    /// Repeated refreshes reuse a short-TTL cache keyed by path, version, build, and modification date.
    public func discoverAsync() async -> [Installation] {
        await discoverAsync(productIDsByBundleID: [:], onlyKnownProducts: false)
    }

    public func discoverAsync(
        productIDsByBundleID: [String: String],
        onlyKnownProducts: Bool = true,
        bypassCache: Bool = false
    ) async -> [Installation] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    returning: self.discoverSynchronously(
                        productIDsByBundleID: productIDsByBundleID,
                        onlyKnownProducts: onlyKnownProducts,
                        useCache: !bypassCache
                    )
                )
            }
        }
    }

    public func discoverAsync(
        products: [ProductDescriptor],
        onlyKnownProducts: Bool = true,
        bypassCache: Bool = false
    ) async -> [Installation] {
        let map = Dictionary(
            products.map { ($0.bundleID, $0.productID) },
            uniquingKeysWith: { first, _ in first }
        )
        return await discoverAsync(
            productIDsByBundleID: map,
            onlyKnownProducts: onlyKnownProducts,
            bypassCache: bypassCache
        )
    }

    public func clearInspectionCache() {
        inspectionCache.removeAll()
    }

    private func discoverSynchronously(
        productIDsByBundleID: [String: String],
        onlyKnownProducts: Bool,
        useCache: Bool
    ) -> [Installation] {
        if onlyKnownProducts && productIDsByBundleID.isEmpty {
            return []
        }
        let candidates = scanCandidates(
            productIDsByBundleID: productIDsByBundleID,
            onlyKnownProducts: onlyKnownProducts
        )
        let installations: [Installation]
        if useCache && candidates.count > 1 && inspectionConcurrency > 1 {
            installations = inspectConcurrently(candidates, useCache: true)
        } else {
            installations = candidates.compactMap { inspect($0, useCache: useCache) }
        }
        return installations.sorted {
            $0.appPath.path.localizedStandardCompare($1.appPath.path) == .orderedAscending
        }
    }

    private struct ScanCandidate: Sendable {
        let appURL: URL
        let metadata: BundleMetadata
        let productID: String?
        let executableURL: URL
    }

    private func scanCandidates(
        productIDsByBundleID: [String: String],
        onlyKnownProducts: Bool
    ) -> [ScanCandidate] {
        let appURLs = searchPaths.flatMap(Self.applicationURLs(in:))
        var seenPaths = Set<String>()
        return appURLs.compactMap { appURL in
            let path = appURL.standardizedFileURL.path
            guard seenPaths.insert(path).inserted,
                  let metadata = Self.metadata(for: appURL),
                  !metadata.bundleID.isEmpty else {
                return nil
            }
            let matchedProductID = productIDsByBundleID[metadata.bundleID]
            if onlyKnownProducts && matchedProductID == nil {
                return nil
            }
            let executableURL = metadata.executableURL
                ?? appURL.appendingPathComponent("Contents/MacOS/\(appURL.deletingPathExtension().lastPathComponent)")
            return ScanCandidate(
                appURL: appURL,
                metadata: metadata,
                productID: matchedProductID,
                executableURL: executableURL
            )
        }
    }

    private func inspectConcurrently(_ candidates: [ScanCandidate], useCache: Bool) -> [Installation] {
        let box = OSAllocatedUnfairLock(initialState: [Installation]())
        let semaphore = DispatchSemaphore(value: inspectionConcurrency)
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        for candidate in candidates {
            group.enter()
            queue.async {
                semaphore.wait()
                defer {
                    semaphore.signal()
                    group.leave()
                }
                if let installation = self.inspect(candidate, useCache: useCache) {
                    box.withLock { $0.append(installation) }
                }
            }
        }
        group.wait()
        return box.withLock { $0 }
    }

    private func inspect(_ candidate: ScanCandidate, useCache: Bool) -> Installation? {
        let cacheKey = Self.cacheKey(for: candidate)
        if useCache, let cached = inspectionCache.value(for: cacheKey, now: now(), ttl: inspectionCacheTTL) {
            return Installation(
                productID: candidate.productID,
                bundleID: candidate.metadata.bundleID,
                appPath: candidate.appURL,
                version: candidate.metadata.version,
                build: candidate.metadata.build,
                architectures: cached.architectures,
                signatureStatus: cached.signature.status,
                notarizationStatus: cached.signature.notarization,
                signingIdentifier: cached.signature.signingIdentifier,
                teamIdentifier: cached.signature.teamIdentifier,
                detectedAt: now()
            )
        }

        let architectures = architectureReader.architectures(for: candidate.executableURL)
        let signature = signatureInspector.inspect(appURL: candidate.appURL)
        if useCache {
            inspectionCache.store(
                CachedInspection(architectures: architectures, signature: signature, cachedAt: now()),
                for: cacheKey
            )
        }
        return Installation(
            productID: candidate.productID,
            bundleID: candidate.metadata.bundleID,
            appPath: candidate.appURL,
            version: candidate.metadata.version,
            build: candidate.metadata.build,
            architectures: architectures,
            signatureStatus: signature.status,
            notarizationStatus: signature.notarization,
            signingIdentifier: signature.signingIdentifier,
            teamIdentifier: signature.teamIdentifier,
            detectedAt: now()
        )
    }

    private static func cacheKey(for candidate: ScanCandidate) -> String {
        let path = candidate.appURL.standardizedFileURL.path
        let modified = modificationTimestamp(for: candidate.appURL)
        return "\(path)|\(candidate.metadata.version)|\(candidate.metadata.build)|\(modified)"
    }

    private static func modificationTimestamp(for appURL: URL) -> TimeInterval {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        let values = try? infoURL.resourceValues(forKeys: [.contentModificationDateKey])
        if let date = values?.contentModificationDate {
            return date.timeIntervalSince1970
        }
        let appValues = try? appURL.resourceValues(forKeys: [.contentModificationDateKey])
        return appValues?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }

    private struct BundleMetadata {
        let bundleID: String
        let version: String
        let build: String
        let executableURL: URL?
    }

    private static func metadata(for appURL: URL) -> BundleMetadata? {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let bundleID = dictionary["CFBundleIdentifier"] as? String else {
            return nil
        }
        let version = dictionary["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let build = dictionary["CFBundleVersion"] as? String ?? version
        let executableName = dictionary["CFBundleExecutable"] as? String
        let executableURL = executableName.map {
            appURL.appendingPathComponent("Contents/MacOS/\($0)")
        }
        return BundleMetadata(bundleID: bundleID, version: version, build: build, executableURL: executableURL)
    }

    private static func applicationURLs(in root: URL) -> [URL] {
        if root.pathExtension.lowercased() == "app" {
            return [root]
        }
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isApplicationKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        var result: [URL] = []
        for case let url as URL in enumerator {
            if url.pathExtension.lowercased() == "app" {
                result.append(url)
                enumerator.skipDescendants()
            }
        }
        return result
    }
}

private struct CachedInspection: Sendable {
    let architectures: [ProductArchitecture]
    let signature: ProductSignatureInspection
    let cachedAt: Date
}

private final class InspectionCache: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<[String: CachedInspection]>(initialState: [:])

    func value(for key: String, now: Date, ttl: TimeInterval) -> CachedInspection? {
        storage.withLock { entries in
            guard let cached = entries[key] else { return nil }
            let age = now.timeIntervalSince(cached.cachedAt)
            guard age >= 0, age <= ttl else {
                entries.removeValue(forKey: key)
                return nil
            }
            return cached
        }
    }

    func store(_ value: CachedInspection, for key: String) {
        storage.withLock { $0[key] = value }
    }

    func removeAll() {
        storage.withLock { $0.removeAll() }
    }
}
