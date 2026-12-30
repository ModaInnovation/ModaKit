import CModaDiagnostics
import Foundation
import os

/// Retain for one interaction. Use a fresh random ID, reused only when resuming that interaction.
/// Supply fixed event names and content-free fields such as counts, flags and enum cases.
public final class DiagnosticSession: @unchecked Sendable {
    private struct State {
        var stopped = false
        var pending: DispatchTime?
        var warned = false
        var previous = moda_process_usage()
        var peakBytes: UInt64 = 0
        var peakCPU: Double = 0
        var samples = 0

        mutating func sample() {
            let current = moda_process_usage()
            guard current.ticks > 0 else { return }
            peakBytes = max(peakBytes, previous.footprint, current.footprint)
            // Both counters use Mach absolute ticks. One fully occupied core is 100%.
            if previous.ticks > 0, current.ticks > previous.ticks, current.cpuTicks >= previous.cpuTicks {
                let cpu = Double(current.cpuTicks - previous.cpuTicks) / Double(current.ticks - previous.ticks)
                peakCPU = max(peakCPU, cpu * 100)
                samples += 1
            }
            previous = current
        }

        var metrics: [String: String] {
            guard samples > 0 else { return [:] }
            return [
                "peakFootprintBytes": String(peakBytes),
                "peakCPUPercent": String(Int(peakCPU.rounded())),
                "sampleCount": String(samples)
            ]
        }
    }

    private let center: DiagnosticCenter
    private let category: String
    public let traceID: String
    private let started = DispatchTime.now()
    private let mainThread: ModaMainThread
    private let interval: DispatchTimeInterval
    private let threshold: DispatchTimeInterval
    private let timer: DispatchSourceTimer
    // Serialize the heartbeat, replies and stop. Frame capture happens outside this lock.
    private let state = OSAllocatedUnfairLock(initialState: State())

    @MainActor
    public convenience init(center: DiagnosticCenter = .shared, category: StaticString, id: UUID = UUID()) {
        self.init(center: center, category: category, id: id, interval: .seconds(1), threshold: .seconds(3))
    }

    @MainActor
    init(center: DiagnosticCenter, category: StaticString, id: UUID = UUID(),
         interval: DispatchTimeInterval, threshold: DispatchTimeInterval) {
        self.center = center
        self.category = DiagnosticRedactor.sanitizeValue(category.description, maxLength: 40, home: center.homeDirectory)
        self.traceID = String(id.uuidString.prefix(8))
        self.mainThread = moda_current_main_thread()
        self.interval = interval
        self.threshold = threshold
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.setEventHandler { [weak self] in self?.tick() }
        state.withLock { sendProbe(&$0) }
        timer.schedule(deadline: .now() + interval)
        timer.resume()
    }

    deinit { stop() }

    /// Pass a monotonic start time to also record the duration of a specific operation.
    public func record(_ event: StaticString, fields: [String: String] = [:], since start: DispatchTime? = nil) {
        state.withLock { state in
            guard !state.stopped else { return }
            var values = fields
            if let start { values["durationMs"] = milliseconds(since: start) }
            values["traceID"] = traceID
            values["elapsedMs"] = milliseconds(since: started)
            center.info(category: category, event: event.description, fields: values)
        }
    }

    /// Includes earlier segments of a resumed interaction still in the center's ring.
    public func recentEntries(limit: Int = 5) -> [DiagnosticLogEntry] {
        guard limit > 0 else { return [] }
        let entries = center.recentEntries(category: category).filter { $0.fields["traceID"] == traceID }
        return Array(entries.suffix(limit))
    }

    /// Stops probing immediately. An outstanding probe cannot log after this point.
    public func stop() {
        state.withLock { state in
            guard !state.stopped else { return }
            state.stopped = true
            timer.cancel()
            state.sample()
            runtime("activity_finished", fields: state.metrics)
        }
    }

    private func sendProbe(_ state: inout State) {
        state.pending = .now()
        state.warned = false
        DispatchQueue.main.async { [weak self] in self?.reply() }
    }

    private func tick() {
        let stalledSince: DispatchTime? = state.withLock { state in
            guard !state.stopped else { return nil }
            // Measure from each probe, even if the preceding timer fired late.
            defer { timer.schedule(deadline: .now() + interval) }
            state.sample()
            guard let sent = state.pending else {
                sendProbe(&state)
                return nil
            }
            guard !state.warned, DispatchTime.now() >= sent + threshold else { return nil }
            state.warned = true
            warn(since: sent, metrics: state.metrics)
            return sent
        }

        guard let stalledSince else { return }
        var offsets = [image_offset](repeating: image_offset(), count: 24)
        let count = moda_main_thread_frames(mainThread, &offsets, Int32(offsets.count))
        let frames = offsets.prefix(Int(count)).compactMap {
            DiagnosticFrame.format(image: UUID(uuid: $0.uuid), offset: $0.offset)
        }
        state.withLock { state in
            guard !state.stopped, state.pending == stalledSince else { return }
            runtime("main_thread_sample", fields: DiagnosticFrame.fields(frames))
        }
    }

    private func reply() {
        let received = DispatchTime.now()
        state.withLock { state in
            guard !state.stopped, let sent = state.pending else { return }
            state.pending = nil
            // The timer itself can run late under load.
            guard state.warned || received >= sent + threshold else { return }
            if !state.warned { warn(since: sent, metrics: state.metrics, until: received) }
            runtime("main_queue_resumed", fields: ["delayMs": milliseconds(since: sent, until: received)])
        }
    }

    private func warn(since sent: DispatchTime, metrics: [String: String], until end: DispatchTime = .now()) {
        var fields = metrics
        fields["delayMs"] = milliseconds(since: sent, until: end)
        fields["recent"] = String(recentEntries().map(\.event).joined(separator: ",").suffix(160))
        runtime("main_queue_delayed", level: .warning, fields: fields)
    }

    private func runtime(_ event: String, level: DiagnosticLevel = .info, fields: [String: String]) {
        var values = fields
        values["traceID"] = traceID
        values["activity"] = category
        values["elapsedMs"] = milliseconds(since: started)
        center.record(level: level, category: "runtime", event: event, fields: values)
    }

    private func milliseconds(since start: DispatchTime, until end: DispatchTime = .now()) -> String {
        guard end > start else { return "0" }
        return String((end.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
    }
}

/// Build identifier prefix and image-relative offset. Group frames below the redactor's field limit.
enum DiagnosticFrame {
    static func format(image: UUID, offset: UInt32) -> String? {
        let build = image.uuidString.prefix(8)
        guard build != "00000000" else { return nil }
        return "\(build)+\(String(offset, radix: 16))"
    }

    static func fields(_ frames: [String]) -> [String: String] {
        var result = ["frameCount": String(frames.count)]
        for index in stride(from: 0, to: frames.count, by: 6) {
            result["frames\(index / 6)"] = frames[index...].prefix(6).joined(separator: " ")
        }
        return result
    }
}
