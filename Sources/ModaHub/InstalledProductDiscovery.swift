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

    public let searchPaths: [URL]
    public let architectureReader: any ProductArchitectureReading
    public let signatureInspector: any ProductSignatureInspecting
    public let now: @Sendable () -> Date

    public init(
        searchPaths: [URL] = InstalledProductDiscoverer.defaultSearchPaths,
        architectureReader: any ProductArchitectureReading = SystemProductArchitectureReader(),
        signatureInspector: any ProductSignatureInspecting = SystemProductSignatureInspector(),
        now: (@Sendable () -> Date)? = nil
    ) {
        self.searchPaths = searchPaths
        self.architectureReader = architectureReader
        self.signatureInspector = signatureInspector
        self.now = now ?? { Date() }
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
        if onlyKnownProducts && productIDsByBundleID.isEmpty {
            return []
        }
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
            let architectures = architectureReader.architectures(for: executableURL)
            let signature = signatureInspector.inspect(appURL: appURL)
            return Installation(
                productID: matchedProductID,
                bundleID: metadata.bundleID,
                appPath: appURL,
                version: metadata.version,
                build: metadata.build,
                architectures: architectures,
                signatureStatus: signature.status,
                notarizationStatus: signature.notarization,
                signingIdentifier: signature.signingIdentifier,
                teamIdentifier: signature.teamIdentifier,
                detectedAt: now()
            )
        }
        .sorted { $0.appPath.path.localizedStandardCompare($1.appPath.path) == .orderedAscending }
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
