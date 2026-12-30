import AppKit
import Testing
@testable import ModaDiagnostics

@Suite("Interaction diagnostics", .serialized)
@MainActor
struct DiagnosticSessionTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test("A responsive queue stays quiet, operation timings and sampled peaks survive stopping")
    func responsive() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let center = DiagnosticCenter(directoryURL: directory)
        let session = DiagnosticSession(center: center, category: "editor", interval: .milliseconds(20),
                                        threshold: .seconds(2))
        let start = DispatchTime.now()
        try await Task.sleep(for: .milliseconds(120))
        session.record("rendered", fields: ["windowTitle": "private"], since: start)
        session.stop()
        session.stop()
        session.record("late")
        let entries = center.recentEntries()
        #expect(entries.map(\.event) == ["rendered", "activity_finished"])
        #expect(entries.allSatisfy { $0.fields["traceID"] == session.traceID })
        let operation = try #require(entries.first)
        #expect(operation.fields["windowTitle"] == nil)
        #expect(try #require(operation.fields["durationMs"].flatMap(Int.init)) >= 100)
        let metrics = try #require(entries.last?.fields)
        #expect(try #require(metrics["peakCPUPercent"].flatMap(Int.init)) >= 0)
        #expect(try #require(metrics["peakFootprintBytes"].flatMap(Int.init)) > 0)
        #expect(try #require(metrics["sampleCount"].flatMap(Int.init)) >= 2)

        weak var released: DiagnosticSession?
        do {
            let temporary = DiagnosticSession(center: center, category: "editor")
            released = temporary
        }
        #expect(released == nil)
        let finished = center.recentEntries()
        try await Task.sleep(for: .milliseconds(80))
        #expect(center.recentEntries() == finished)
        await center.flushAsync()
    }

    @Test("A real main-thread stall leaves one warning and a bounded frame sample on disk before recovery")
    func stalled() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let center = DiagnosticCenter(directoryURL: directory)
        #expect(pthread_main_np() == 1)
        let trace = DiagnosticSession(center: center, category: "editor", interval: .milliseconds(20),
                                      threshold: .milliseconds(100))
        defer { trace.stop() }
        trace.record("first")
        for _ in 0..<4 { trace.record("step") }
        center.info(category: "editor", event: "unrelated")
        trace.record("last")
        #expect(trace.recentEntries(limit: 2).map(\.event) == ["step", "last"])
        #expect(trace.recentEntries(limit: 0).isEmpty)

        // Stay on the real main thread until the background probe has written evidence.
        let deadline = DispatchTime.now() + .seconds(3)
        while center.recentEntries().last?.event != "main_thread_sample", DispatchTime.now() < deadline {
            usleep(10_000)
        }
        usleep(60_000)
        let log = center.recentLogsSynchronously()
        #expect(log.contains("main_queue_delayed"))
        #expect(log.contains("main_thread_sample"))
        #expect(!log.contains("main_queue_resumed"))
        let entries = center.recentEntries(category: "runtime")
        #expect(entries.map(\.event) == ["main_queue_delayed", "main_thread_sample"])
        #expect(entries.first?.level == .warning)
        #expect(entries.first?.fields["recent"] == "step,step,step,step,last")
        let sample = try #require(entries.last)
        let count = try #require(sample.fields["frameCount"].flatMap(Int.init))
        #expect((1...24).contains(count))
        let frames = sample.fields.filter { $0.key.hasPrefix("frames") }.values.flatMap { $0.split(separator: " ") }
        #expect(frames.count == count)
        #expect(frames.allSatisfy { $0.wholeMatch(of: #/[A-F0-9]{8}\+[a-f0-9]{1,8}/#) != nil })

        for _ in 0..<50 where center.recentEntries().last?.event != "main_queue_resumed" {
            try await Task.sleep(for: .milliseconds(10))
        }
        trace.stop()
        let events = center.recentEntries(category: "runtime")
        #expect(events.map(\.event) == ["main_queue_delayed", "main_thread_sample", "main_queue_resumed", "activity_finished"])
        #expect(events.allSatisfy { $0.fields["traceID"] == trace.traceID })
        let delay = try #require(events.first { $0.event == "main_queue_resumed" }?.fields["delayMs"].flatMap(Int.init))
        #expect(delay >= 150)
        await center.flushAsync()
    }

    @Test("Screen labels, prompt level, key focus and occlusion use only AppKit state")
    func windowFields() throws {
        _ = NSApplication.shared
        let screens = NSScreen.screens
        let primary = try #require(screens.first)
        func window(on screen: NSScreen) -> NSWindow {
            let rect = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY, width: 100, height: 80)
            let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
            window.setFrameOrigin(rect.origin)
            window.isReleasedWhenClosed = false
            window.title = "Private document"
            return window
        }
        let panel = window(on: primary)
        let prompt = window(on: screens.last ?? primary)
        defer {
            panel.close()
            prompt.close()
        }
        prompt.level = .floating
        prompt.ignoresMouseEvents = true
        panel.makeKeyAndOrderFront(nil)
        prompt.orderFront(nil)
        let fields = DiagnosticEnvironment.windowFields(for: panel, prompt: prompt)
        #expect(fields["displayCount"] == String(screens.count))
        #expect(fields["panelDisplay"] == DiagnosticEnvironment.current().displays.first?.label)
        #expect(fields["sameDisplay"] == String(screens.count == 1))
        #expect(fields["promptLevel"] == String(NSWindow.Level.floating.rawValue))
        #expect(fields["panelOccluded"] == String(!panel.occlusionState.contains(.visible)))
        #expect(fields["panelKey"] == String(panel.isKeyWindow))
        #expect(fields["mouseEnabled"] == "true" && fields["promptMouseEnabled"] == "false")
        #expect(!fields.values.contains(panel.title))
        #expect(DiagnosticEnvironment.windowFields(for: nil)["sameDisplay"] == nil)
    }
}
