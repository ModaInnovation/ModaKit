import Foundation
import Testing
@testable import ModaDiagnostics

@Suite("Local run markers", .serialized)
@MainActor
struct DiagnosticRunTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test("Clean, unfinished and overlapping runs are distinct from a crash")
    func markers() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let center = DiagnosticCenter(directoryURL: directory)
        func begin() -> DiagnosticRun? {
            DiagnosticRun(center: center, reports: directory, bundleID: "test.app", executable: "Example")
        }
        let first = try #require(begin())
        #expect(begin() == nil)
        #expect(center.recentEntries().isEmpty)
        first.finish()
        first.finish()
        do {
            let second = try #require(begin())
            #expect(center.recentEntries().last?.event == "previous_run_finished")
            withExtendedLifetime(second) {}
        }
        let third = try #require(begin())
        await third.lookup?.value
        #expect(center.recentEntries().map(\.event) == ["previous_run_finished", "previous_run_unfinished"])
        #expect(center.recentErrors().isEmpty)
        third.finish()
        await center.flushAsync()
    }

    private var report: String {
        """
        {"bug_type":"309","incident_id":"private-incident"}
        {
          "procName":"Example","pid":12345,"procLaunch":"2026-03-06 12:34:56.1234 +0800",
          "bundleInfo":{"CFBundleIdentifier":"test.app"},
          "exception":{"type":"EXC_BAD_ACCESS","signal":"SIGBUS","message":"private-message"},
          "faultingThread":0,"threads":[{"frames":[
            {"imageIndex":0,"imageOffset":255,"symbol":"private-symbol"},
            {"imageIndex":4,"imageOffset":9}
          ]}],
          "usedImages":[{"uuid":"ACDE1234-56FF-4321-AF23-555555555555","path":"/Users/Private/private-path"}]
        }
        """
    }

    @Test("Only matching fatal IPS reports contribute bounded, allowlisted fields to the existing ZIP")
    func crashExport() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let center = DiagnosticCenter(directoryURL: directory, appName: "Example")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = center.activeFileURL.appendingPathExtension("run")
        let launched = try Date("2026-03-06T04:34:56Z", strategy: .iso8601)
        let data = try JSONSerialization.data(withJSONObject: ["pid": 12345, "launched": launched.timeIntervalSinceReferenceDate])
        try data.write(to: marker)
        let previous = try JSONDecoder().decode(RunMarker.self, from: data)
        let ips = directory.appendingPathComponent("Example-2026-03-06.ips")
        for (key, value) in [
            ("309", "288"), ("test.app", "other.app"), ("Example", "Other"),
            ("12345", "98765"), ("2026-03", "2025-03"), ("SIGBUS", "SIGKILL"),
            ("\"pid\":", "\"isNonFatal\":true,\"pid\":"),
            ("\"pid\":", "\"isSimulated\":\"true\",\"pid\":")
        ] {
            try Data(report.replacingOccurrences(of: key, with: value).utf8).write(to: ips)
            #expect(previous.crash(in: directory, executable: "Example", bundleID: "test.app") == nil)
        }
        try Data(report.utf8).write(to: ips)
        let run = try #require(DiagnosticRun(center: center, reports: directory, bundleID: "test.app", executable: "Example"))
        await run.lookup?.value
        run.finish()
        let crash = try #require(center.recentErrors().last)
        #expect(crash.event == "previous_crash")
        #expect(crash.fields["signal"] == "SIGBUS")
        #expect(crash.fields["exception"] == "EXC_BAD_ACCESS")
        #expect(crash.fields["frames0"] == "ACDE1234+ff")

        let session = DiagnosticSession(center: center, category: "example")
        session.record("started", fields: ["windowTitle": "private-title", "path": "/Users/Private/private-input"])
        session.stop()
        let archive = directory.appendingPathComponent("diagnostics.zip")
        try await DiagnosticBundleExporter.exportArchiveAsync(center: center, to: archive)
        let extracted = directory.appendingPathComponent("out")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        let files = try FileManager.default.contentsOfDirectory(atPath: extracted.path)
        #expect(!files.contains { $0.hasSuffix(".ips") || $0.hasSuffix(".run") })
        let log = try String(contentsOf: extracted.appendingPathComponent("runtime.log"), encoding: .utf8)
        #expect(log.contains("ACDE1234+ff") && log.contains(session.traceID))
        #expect(!log.contains("private-") && !log.contains("/Users/") && !log.contains("555555555555"))
    }
}
