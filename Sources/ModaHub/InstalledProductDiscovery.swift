import Foundation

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
    public init() {}

    public func run(executable: String, arguments: [String]) -> ProductSignatureToolResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return ProductSignatureToolResult(output: "", exitStatus: nil, isAvailable: false)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return ProductSignatureToolResult(
            output: String(data: data, encoding: .utf8) ?? "",
            exitStatus: process.terminationStatus
        )
    }
}

public struct SystemProductArchitectureReader: ProductArchitectureReading {
    public init() {}

    public func architectures(for executableURL: URL) -> [ProductArchitecture] {
        guard let output = Self.runTool(
            executable: "/usr/bin/lipo",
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

    private static func runTool(executable: String, arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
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

    /// Finds applications by their bundle metadata. The optional identity map only maps a
    /// previously published bundle ID to a product ID. No repository slug is inspected or used.
    public func discover(productIDsByBundleID: [String: String] = [:]) -> [Installation] {
        let appURLs = searchPaths.flatMap(Self.applicationURLs(in:))
        var seenPaths = Set<String>()
        return appURLs.compactMap { appURL in
            let path = appURL.standardizedFileURL.path
            guard seenPaths.insert(path).inserted,
                  let metadata = Self.metadata(for: appURL),
                  !metadata.bundleID.isEmpty else {
                return nil
            }

            let executableURL = metadata.executableURL
                ?? appURL.appendingPathComponent("Contents/MacOS/\(appURL.deletingPathExtension().lastPathComponent)")
            let architectures = architectureReader.architectures(for: executableURL)
            let signature = signatureInspector.inspect(appURL: appURL)
            return Installation(
                productID: productIDsByBundleID[metadata.bundleID],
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

    public func discover(products: [ProductDescriptor]) -> [Installation] {
        discover(productIDsByBundleID: Dictionary(uniqueKeysWithValues: products.map { ($0.bundleID, $0.productID) }))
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
