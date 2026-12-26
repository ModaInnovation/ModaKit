import Foundation
import os

public enum DiagnosticLevel: String, Codable, CaseIterable, Sendable, Hashable {
    case info
    case warning
    case error
}

public struct DiagnosticLogEntry: Codable, Equatable, Sendable, Hashable, Identifiable {
    public let timestamp: String
    public let level: DiagnosticLevel
    public let category: String
    public let event: String
    public let fields: [String: String]

    public var id: String {
        "\(timestamp)|\(level.rawValue)|\(category)|\(event)"
    }

    public init(
        timestamp: String,
        level: DiagnosticLevel,
        category: String,
        event: String,
        fields: [String: String] = [:]
    ) {
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.event = event
        self.fields = fields
    }

    public func formattedSummary() -> String {
        var line = "[\(timestamp)] [\(level.rawValue)] \(category)/\(event)"
        if !fields.isEmpty {
            let pairs = fields
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ", ")
            line += " (\(pairs))"
        }
        return line
    }
}

public final class DiagnosticCenter: @unchecked Sendable {
    public static let shared = DiagnosticCenter()
    public static let defaultMaxMemoryEntries = 200
    public static let defaultMaxFileBytes = 512 * 1024
    public static let defaultMaxBackups = 2

    public let directoryURL: URL
    public let fileName: String
    public let maxMemoryEntries: Int
    public let maxFileBytes: Int
    public let maxBackups: Int
    public let homeDirectory: String

    private struct MemoryState {
        var entries: [DiagnosticLogEntry] = []
        var generation: UInt64 = 0
        var beforeDiskWriteHook: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: MemoryState())
    private let ioQueue: DispatchQueue
    /// Serial queue for sanitization, ring-buffer updates, and JSON encoding.
    /// Kept separate from `ioQueue` so `record()` never waits behind disk writes.
    private let prepareQueue: DispatchQueue
    private let prepareQueueKey = DispatchSpecificKey<UInt8>()
    private let jsonEncoder: JSONEncoder
    private let osLogger: Logger

    public var activeFileURL: URL {
        directoryURL.appendingPathComponent(fileName)
    }

    public init(
        directoryURL: URL? = nil,
        fileName: String? = nil,
        appName: String? = nil,
        bundle: Bundle = .main,
        maxMemoryEntries: Int = DiagnosticCenter.defaultMaxMemoryEntries,
        maxFileBytes: Int = DiagnosticCenter.defaultMaxFileBytes,
        maxBackups: Int = DiagnosticCenter.defaultMaxBackups,
        homeDirectory: String = NSHomeDirectory(),
        subsystem: String? = nil
    ) {
        let resolvedAppName = Self.resolvedAppName(bundle: bundle, appName: appName)
        ModaDiagnosticsLocalization.register()
        self.directoryURL = directoryURL ?? Self.defaultDirectory(bundle: bundle, appName: resolvedAppName)
        self.fileName = fileName ?? Self.defaultFileName(bundle: bundle, appName: resolvedAppName)
        self.maxMemoryEntries = max(1, maxMemoryEntries)
        self.maxFileBytes = max(512, maxFileBytes)
        self.maxBackups = max(0, maxBackups)
        self.homeDirectory = homeDirectory
        let slug = Self.sanitizedSlug(resolvedAppName)
        self.ioQueue = DispatchQueue(label: "com.modainnovation.modakit.diagnostics.\(slug)", qos: .utility)
        self.prepareQueue = DispatchQueue(label: "com.modainnovation.modakit.diagnostics.prepare.\(slug)", qos: .utility)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.jsonEncoder = encoder

        let loggerSubsystem = subsystem
            ?? bundle.bundleIdentifier
            ?? "com.modainnovation.\(Self.sanitizedSlug(resolvedAppName))"
        self.osLogger = Logger(subsystem: loggerSubsystem, category: "diagnostics")
        prepareQueue.setSpecific(key: prepareQueueKey, value: 1)
    }

    private func onPrepareQueue<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: prepareQueueKey) != nil {
            return work()
        }
        return prepareQueue.sync(execute: work)
    }

    internal func setBeforeDiskWriteHook(_ hook: (@Sendable () -> Void)?) {
        state.withLock { $0.beforeDiskWriteHook = hook }
    }

    public static func defaultDirectory(bundle: Bundle = .main, appName: String? = nil) -> URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library", isDirectory: true)
        let folderName = sanitizedFolderName(resolvedAppName(bundle: bundle, appName: appName))
        return library.appendingPathComponent("Logs/\(folderName)", isDirectory: true)
    }

    public static func defaultFileName(bundle: Bundle = .main, appName: String? = nil) -> String {
        let slug = sanitizedSlug(resolvedAppName(bundle: bundle, appName: appName))
        return "\(slug).log"
    }

    internal static func resolvedAppName(bundle: Bundle = .main, appName: String? = nil) -> String {
        if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return appName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !bundleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return bundleName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let stem = bundle.bundleURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "ModaApp" : stem
    }

    internal static func sanitizedFolderName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return cleaned.isEmpty ? "ModaApp" : cleaned
    }

    internal static func sanitizedSlug(_ name: String) -> String {
        sanitizedFolderName(name).lowercased()
    }

    @discardableResult
    public func record(
        level: DiagnosticLevel = .info,
        category: String,
        event: String,
        fields: [String: String] = [:],
        now: Date = Date()
    ) -> DiagnosticLogEntry {
        onPrepareQueue {
            let cleanCategory = DiagnosticRedactor.sanitizeValue(category, maxLength: 40, home: homeDirectory)
            let cleanEvent = DiagnosticRedactor.sanitizeValue(event, maxLength: 64, home: homeDirectory)
            let cleanFields = DiagnosticRedactor.sanitizeFields(fields, home: homeDirectory)
            let entry = DiagnosticLogEntry(
                timestamp: Self.isoString(now),
                level: level,
                category: cleanCategory,
                event: cleanEvent,
                fields: cleanFields
            )

            switch level {
            case .info:
                osLogger.info("[\(cleanCategory, privacy: .public)] \(cleanEvent, privacy: .public)")
            case .warning:
                osLogger.warning("[\(cleanCategory, privacy: .public)] \(cleanEvent, privacy: .public)")
            case .error:
                osLogger.error("[\(cleanCategory, privacy: .public)] \(cleanEvent, privacy: .public)")
            }

            let line: Data? = (try? jsonEncoder.encode(entry)).map { $0 + Data([0x0A]) }

            state.withLock { memory in
                memory.entries.append(entry)
                if memory.entries.count > maxMemoryEntries {
                    memory.entries.removeFirst(memory.entries.count - maxMemoryEntries)
                }
                if let line {
                    let generation = memory.generation
                    ioQueue.async { [self] in
                        let (currentGen, hook) = state.withLock { ($0.generation, $0.beforeDiskWriteHook) }
                        guard currentGen == generation else { return }
                        hook?()
                        appendOnIOQueue(line)
                    }
                }
            }
            return entry
        }
    }

    @discardableResult
    public func info(
        category: String,
        event: String,
        fields: [String: String] = [:],
        now: Date = Date()
    ) -> DiagnosticLogEntry {
        record(level: .info, category: category, event: event, fields: fields, now: now)
    }

    @discardableResult
    public func warning(
        category: String,
        event: String,
        fields: [String: String] = [:],
        now: Date = Date()
    ) -> DiagnosticLogEntry {
        record(level: .warning, category: category, event: event, fields: fields, now: now)
    }

    @discardableResult
    public func error(
        category: String,
        event: String,
        fields: [String: String] = [:],
        now: Date = Date()
    ) -> DiagnosticLogEntry {
        record(level: .error, category: category, event: event, fields: fields, now: now)
    }

    @discardableResult
    public func recordError(
        _ error: Error,
        category: String,
        event: String,
        level: DiagnosticLevel = .error,
        fields: [String: String] = [:],
        now: Date = Date()
    ) -> DiagnosticLogEntry {
        var merged = DiagnosticRedactor.errorFields(error, home: homeDirectory)
        for (key, value) in fields {
            merged[key] = value
        }
        return record(level: level, category: category, event: event, fields: merged, now: now)
    }

    /// Records any `ModaUpdate.UpdateEvent`-compatible enum without requiring a direct dependency on `ModaUpdate`.
    @discardableResult
    public func recordUpdateEvent(_ event: Any, now: Date = Date()) -> DiagnosticLogEntry {
        let mirror = Mirror(reflecting: event)
        let caseName: String
        var fields: [String: String] = [:]

        if let child = mirror.children.first, let label = child.label {
            caseName = label
            let rawPayload = String(describing: child.value)
            switch label {
            case "updateAvailable":
                fields["version"] = rawPayload
            case "blocked":
                fields["reason"] = rawPayload
            default:
                fields["detail"] = rawPayload
            }
        } else {
            caseName = String(describing: event)
        }

        let lowered = caseName.lowercased()
        let level: DiagnosticLevel
        if lowered.contains("error") || lowered.contains("fail") {
            level = .error
        } else if lowered.contains("block") || lowered.contains("warn") {
            level = .warning
        } else {
            level = .info
        }

        return record(level: level, category: "updater", event: caseName, fields: fields, now: now)
    }

    /// Returns a closure that can be assigned directly to `UpdateCenter.shared.onEvent`.
    public func updateEventHandler<Event>() -> (Event) -> Void {
        { [weak self] event in
            self?.recordUpdateEvent(event)
        }
    }

    public func makeEventHandler<Event>(
        category: String,
        transform: @escaping @Sendable (Event) -> (level: DiagnosticLevel, event: String, fields: [String: String])?
    ) -> @Sendable (Event) -> Void {
        { [weak self] event in
            guard let self, let mapped = transform(event) else { return }
            self.record(level: mapped.level, category: category, event: mapped.event, fields: mapped.fields)
        }
    }

    /// Waits for pending disk writes. Prefer ``flushAsync()`` on the main thread.
    @available(*, deprecated, message: "Use flushAsync() to avoid blocking the caller on diagnostic disk I/O.")
    public func flush() {
        flushSynchronously()
    }

    public func flushAsync() async {
        await withCheckedContinuation { continuation in
            prepareQueue.async { [self] in
                ioQueue.async {
                    continuation.resume()
                }
            }
        }
    }

    internal func flushSynchronously() {
        onPrepareQueue {
            ioQueue.sync {}
        }
    }

    internal func clearLogsAndWait() {
        enqueueClearLogs()
        flushSynchronously()
    }

    public func recentEntries(
        limit: Int? = nil,
        levels: Set<DiagnosticLevel>? = nil,
        category: String? = nil
    ) -> [DiagnosticLogEntry] {
        state.withLock { memory in
            let filtered = memory.entries.filter { entry in
                if let levels, !levels.contains(entry.level) { return false }
                if let category, entry.category != category { return false }
                return true
            }
            guard let limit else { return filtered }
            guard limit > 0 else { return [] }
            return Array(filtered.suffix(limit))
        }
    }

    public func recentErrors(limit: Int = 20, includeWarnings: Bool = false) -> [DiagnosticLogEntry] {
        let levels: Set<DiagnosticLevel> = includeWarnings ? [.error, .warning] : [.error]
        return recentEntries(limit: limit, levels: levels)
    }

    public func recentLogsAsync(maxBytes: Int = 512 * 1024) async -> String {
        await withCheckedContinuation { continuation in
            prepareQueue.async { [self] in
                ioQueue.async { [self] in
                    continuation.resume(returning: readRecentLogsOnIOQueue(maxBytes: maxBytes))
                }
            }
        }
    }

    /// Reads persisted JSONL logs. Prefer ``recentLogsAsync(maxBytes:)`` on the main thread.
    @available(*, deprecated, message: "Use recentLogsAsync(maxBytes:) to avoid blocking the caller on diagnostic disk I/O.")
    public func recentLogs(maxBytes: Int = 512 * 1024) -> String {
        recentLogsSynchronously(maxBytes: maxBytes)
    }

    internal func recentLogsSynchronously(maxBytes: Int = 512 * 1024) -> String {
        onPrepareQueue {
            ioQueue.sync {
                readRecentLogsOnIOQueue(maxBytes: maxBytes)
            }
        }
    }

    private func readRecentLogsOnIOQueue(maxBytes: Int) -> String {
        var chunks: [Data] = []
        if maxBackups > 0 {
            for index in stride(from: maxBackups, through: 1, by: -1) {
                let url = backupURL(index)
                if let data = try? Data(contentsOf: url), !data.isEmpty {
                    chunks.append(data)
                }
            }
        }
        if let current = try? Data(contentsOf: activeFileURL), !current.isEmpty {
            chunks.append(current)
        }
        let combined = chunks.reduce(into: Data()) { $0.append($1) }
        guard maxBytes > 0 else { return "" }
        guard combined.count > maxBytes else {
            return String(decoding: combined, as: UTF8.self)
        }
        let tail = combined.suffix(maxBytes)
        // Align to next newline so the first line is valid JSONL.
        if let newline = tail.firstIndex(of: 0x0A) {
            let next = tail.index(after: newline)
            return String(decoding: tail[next...], as: UTF8.self)
        }
        // Skip leading UTF-8 continuation bytes (10xxxxxx) so multi-byte characters are not split.
        var start = tail.startIndex
        while start < tail.endIndex && (tail[start] & 0xC0) == 0x80 {
            start = tail.index(after: start)
        }
        return String(decoding: tail[start...], as: UTF8.self)
    }

    /// Prefer ``totalDiskBytesAsync()`` on the main thread.
    @available(*, deprecated, message: "Use totalDiskBytesAsync() to avoid blocking the caller on diagnostic disk I/O.")
    public func totalDiskBytes() -> Int {
        totalDiskBytesSynchronously()
    }

    public func totalDiskBytesAsync() async -> Int {
        await withCheckedContinuation { continuation in
            prepareQueue.async { [self] in
                ioQueue.async { [self] in
                    continuation.resume(returning: currentDiskBytes())
                }
            }
        }
    }

    internal func totalDiskBytesSynchronously() -> Int {
        onPrepareQueue {
            ioQueue.sync {
                currentDiskBytes()
            }
        }
    }

    private func currentDiskBytes() -> Int {
        var total = fileSize(activeFileURL)
        if maxBackups > 0 {
            for index in 1...maxBackups {
                total += fileSize(backupURL(index))
            }
        }
        return total
    }

    public func clearMemory() {
        state.withLock {
            $0.entries.removeAll()
        }
    }

    /// Clears memory and schedules log-file removal without waiting for disk I/O.
    /// Prefer ``clearLogsAsync()`` when the caller needs the files to be gone.
    @available(*, deprecated, message: "Use clearLogsAsync() to avoid blocking the caller on diagnostic disk I/O.")
    public func clearLogs() {
        enqueueClearLogs()
    }

    public func clearLogsAsync() async {
        enqueueClearLogs()
        await flushAsync()
    }

    private func enqueueClearLogs() {
        onPrepareQueue {
            state.withLock { memory in
                memory.entries.removeAll()
                memory.generation &+= 1
                ioQueue.async { [self] in
                    let fm = FileManager.default
                    try? fm.removeItem(at: activeFileURL)
                    if maxBackups > 0 {
                        for index in 1...maxBackups {
                            try? fm.removeItem(at: backupURL(index))
                        }
                    }
                }
            }
        }
    }

    private func backupURL(_ index: Int) -> URL {
        directoryURL.appendingPathComponent("\(fileName).\(index)")
    }

    private func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private func appendOnIOQueue(_ data: Data) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let currentSize = fileSize(activeFileURL)
        if currentSize > 0 && currentSize + data.count > maxFileBytes {
            rotateOnIOQueue()
        }
        if !fm.fileExists(atPath: activeFileURL.path) {
            fm.createFile(atPath: activeFileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: activeFileURL) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Best-effort local logging; never crash the app.
        }
    }

    private func rotateOnIOQueue() {
        let fm = FileManager.default
        if maxBackups == 0 {
            try? fm.removeItem(at: activeFileURL)
            return
        }
        let oldest = backupURL(maxBackups)
        if fm.fileExists(atPath: oldest.path) {
            try? fm.removeItem(at: oldest)
        }
        if maxBackups > 1 {
            for index in stride(from: maxBackups - 1, through: 1, by: -1) {
                let source = backupURL(index)
                let destination = backupURL(index + 1)
                if fm.fileExists(atPath: source.path) {
                    try? fm.moveItem(at: source, to: destination)
                }
            }
        }
        if fm.fileExists(atPath: activeFileURL.path) {
            try? fm.moveItem(at: activeFileURL, to: backupURL(1))
        }
    }

    public static func isoString(_ date: Date) -> String {
        isoFormatter.string(from: date)
    }

    private static let isoFormatter = ISOFormatterBox()
}

/// `ISO8601DateFormatter` is not `Sendable`; access is serialized with `NSLock`.
private final class ISOFormatterBox: @unchecked Sendable {
    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter

    init() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.formatter = formatter
    }

    func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: date)
    }
}
