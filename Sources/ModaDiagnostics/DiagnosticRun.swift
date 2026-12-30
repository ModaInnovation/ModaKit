import Foundation

/// Start once after claiming the app instance. Retain until applicationWillTerminate
/// and call finish() there. Releasing the marker alone leaves the run unfinished.
@MainActor
public final class DiagnosticRun {
    private var file: FileHandle?
    private var marker = RunMarker()
    private(set) var lookup: Task<Void, Never>?

    public convenience init?(center: DiagnosticCenter = .shared) {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
        self.init(center: center, reports: library?.appendingPathComponent("Logs/DiagnosticReports"),
                  bundleID: Bundle.main.bundleIdentifier, executable: Bundle.main.executableURL?.lastPathComponent)
    }

    init?(center: DiagnosticCenter, reports: URL?, bundleID: String?, executable: String?) {
        let url = center.activeFileURL.appendingPathExtension("run")
        do {
            try FileManager.default.createDirectory(at: center.directoryURL, withIntermediateDirectories: true)
            let fd = open(url.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            file = handle
            let data = try handle.read(upToCount: 1024) ?? Data()
            try marker.write(to: handle)
            guard let previous = try? JSONDecoder().decode(RunMarker.self, from: data) else { return }
            var fields = ["started": DiagnosticCenter.isoString(previous.launched)]
            if let end = previous.ended {
                fields["ended"] = DiagnosticCenter.isoString(end)
                center.info(category: "runtime", event: "previous_run_finished", fields: fields)
                return
            }

            // A missing termination callback also occurs on force quit or power loss.
            center.warning(category: "runtime", event: "previous_run_unfinished", fields: fields)
            guard let reports, let bundleID, let executable else { return }
            lookup = Task.detached(priority: .utility) {
                if let summary = previous.crash(in: reports, executable: executable, bundleID: bundleID) {
                    center.error(category: "runtime", event: "previous_crash", fields: summary)
                }
            }
        } catch {
            return nil
        }
    }

    public func finish() {
        guard let file else { return }
        marker.ended = Date()
        try? marker.write(to: file)
        try? file.close()
        self.file = nil
    }
}

struct RunMarker: Codable, Sendable {
    let pid: pid_t
    var launched: Date
    var ended: Date?

    init() {
        pid = getpid()
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
            launched = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
        } else {
            launched = Date()
        }
    }

    func write(to file: FileHandle) throws {
        let data = try JSONEncoder().encode(self)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: data)
        try file.truncate(atOffset: UInt64(data.count))
    }

    func crash(in directory: URL, executable: String, bundleID: String) -> [String: String]? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let candidates = files.filter { $0.hasPrefix(executable + "-") && $0.hasSuffix(".ips") }
        let limit = 2 * 1024 * 1024
        for name in candidates.sorted(by: >).prefix(4) {
            let url = directory.appendingPathComponent(name)
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            guard let data = try? file.read(upToCount: limit + 1), data.count <= limit else { continue }
            if let summary = summary(from: data, executable: executable, bundleID: bundleID) {
                return summary
            }
        }
        return nil
    }

    // Apple's IPS format has a one-line metadata object followed by the crash object.
    // Only known fatal exception/signal names and numeric frame data may leave this parser.
    private func summary(from data: Data, executable: String, bundleID: String) -> [String: String]? {
        typealias Object = [String: Any]
        guard let newline = data.firstIndex(of: 10),
              let header = try? JSONSerialization.jsonObject(with: data[..<newline]) as? Object,
              header["bug_type"] as? String == "309",
              let body = try? JSONSerialization.jsonObject(with: data[(newline + 1)...]) as? Object,
              body["procName"] as? String == executable, body["pid"] as? Int32 == pid,
              let bundle = body["bundleInfo"] as? Object, bundle["CFBundleIdentifier"] as? String == bundleID,
              let launch = body["procLaunch"] as? String,
              let exception = body["exception"] as? Object,
              let type = exception["type"] as? String,
              ["EXC_CRASH", "EXC_BREAKPOINT", "EXC_BAD_ACCESS", "EXC_ARITHMETIC", "EXC_BAD_INSTRUCTION"].contains(type),
              let signal = exception["signal"] as? String,
              ["SIGABRT", "SIGSEGV", "SIGBUS", "SIGFPE", "SIGILL", "SIGTRAP", "SIGSYS"].contains(signal)
        else { return nil }
        for flag in ["isNonFatal", "isSimulated"] {
            if let value = body[flag], !["0", "false"].contains(String(describing: value).lowercased()) { return nil }
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
        guard let date = formatter.date(from: launch), abs(date.timeIntervalSince(launched)) < 1 else { return nil }

        var fields = ["exception": type, "signal": signal, "started": DiagnosticCenter.isoString(launched)]
        if let index = body["faultingThread"] as? Int, let threads = body["threads"] as? [Object],
           threads.indices.contains(index), let frames = threads[index]["frames"] as? [Object],
           let images = body["usedImages"] as? [Object] {
            let offsets = frames.prefix(12).compactMap { frame -> String? in
                guard let image = frame["imageIndex"] as? Int, images.indices.contains(image),
                      let build = images[image]["uuid"] as? String, let id = UUID(uuidString: build),
                      let offset = frame["imageOffset"] as? UInt32 else { return nil }
                return DiagnosticFrame.format(image: id, offset: offset)
            }
            fields.merge(DiagnosticFrame.fields(offsets)) { _, value in value }
        }
        return fields
    }
}
