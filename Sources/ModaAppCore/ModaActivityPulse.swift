import Darwin
import Foundation
import os

/// Fixed UTC+8 (Beijing time) calendar helpers matching the server-side aggregation boundaries.
public enum ModaActivityCalendar {
    public static let timeZone = TimeZone(secondsFromGMT: 28_800)!

    private static let isoCalendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }()

    public static func dayString(for date: Date) -> String {
        let components = isoCalendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 1970,
            components.month ?? 1,
            components.day ?? 1
        )
    }

    public static func weekString(for date: Date) -> String {
        let components = isoCalendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(
            format: "%04d-W%02d",
            components.yearForWeekOfYear ?? 1970,
            components.weekOfYear ?? 1
        )
    }

    public static func monthString(for date: Date) -> String {
        let components = isoCalendar.dateComponents([.year, .month], from: date)
        return String(
            format: "%04d-%02d",
            components.year ?? 1970,
            components.month ?? 1
        )
    }

    public static func installAgeBucket(firstSeen: Date, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(firstSeen))
        let days = Int(elapsed / 86_400)
        if days < 7 { return "new" }
        if days < 30 { return "7d" }
        if days < 90 { return "30d" }
        return "90d"
    }
}

/// Low-entropy, device-ID-free period flags attached to Sparkle appcast requests.
public struct ModaPulseSnapshot: Equatable, Sendable {
    public static let headerName = "X-Moda-Pulse"
    public static let protocolVersion = 1

    public let d: Bool
    public let w: Bool
    public let m: Bool
    public let ad: Bool
    public let aw: Bool
    public let am: Bool
    public let sd: Bool
    public let sw: Bool
    public let sm: Bool
    public let sad: Bool
    public let saw: Bool
    public let sam: Bool
    public let installAge: String
    public let installCohort: String

    internal let day: String
    internal let week: String
    internal let month: String
    internal let preparedAt: TimeInterval
    internal let hasDailyUse: Bool
    internal let hasWeeklyUse: Bool
    internal let hasMonthlyUse: Bool
    /// Local-only token matching an in-flight lease in `pulse-suite.json`. Never sent over HTTP.
    internal let suiteLeaseToken: String?
    internal let suiteAvailable: Bool

    public var headerValue: String {
        func bit(_ value: Bool) -> String { value ? "1" : "0" }
        return [
            "v=\(Self.protocolVersion)",
            "d=\(bit(d))",
            "w=\(bit(w))",
            "m=\(bit(m))",
            "ad=\(bit(ad))",
            "aw=\(bit(aw))",
            "am=\(bit(am))",
            "sd=\(bit(sd))",
            "sw=\(bit(sw))",
            "sm=\(bit(sm))",
            "sad=\(bit(sad))",
            "saw=\(bit(saw))",
            "sam=\(bit(sam))",
            "age=\(installAge)",
            "c=\(installCohort)",
        ].joined(separator: ";")
    }
}

/// Tracks local-only period dates for device-ID-free active counting during update checks.
///
/// Only coarse UTC+8 date strings (`YYYY-MM-DD`, `YYYY-Www`, `YYYY-MM`) and timestamps are
/// stored locally. No hardware identifier, UUID, account, or feature detail ever leaves the device.
public final class ModaActivityTracker: @unchecked Sendable {
    public static let shared = ModaActivityTracker()
    public static let defaultSuiteLeaseDuration: TimeInterval = 120
    public static let defaultColdStartGraceInterval: TimeInterval = 3
    public static let defaultInteractionWriteInterval: TimeInterval = 60
    public static let recentInteractionWindow: TimeInterval = 86_400

    internal enum Keys {
        static let firstSeenAt = "ModaKit.ActivityPulse.firstSeenAt"
        static let installCohort = "ModaKit.ActivityPulse.installCohort"
        static let lastInteractionAt = "ModaKit.ActivityPulse.lastInteractionAt"
        static let lastInteractionDay = "ModaKit.ActivityPulse.lastInteractionDay"
        static let lastInteractionWeek = "ModaKit.ActivityPulse.lastInteractionWeek"
        static let lastInteractionMonth = "ModaKit.ActivityPulse.lastInteractionMonth"
        static let lastCheckDay = "ModaKit.ActivityPulse.lastCheckDay"
        static let lastCheckWeek = "ModaKit.ActivityPulse.lastCheckWeek"
        static let lastCheckMonth = "ModaKit.ActivityPulse.lastCheckMonth"
        static let lastActiveReportedAt = "ModaKit.ActivityPulse.lastActiveReportedAt"
        static let lastActiveReportedDay = "ModaKit.ActivityPulse.lastActiveReportedDay"
        static let lastActiveReportedWeek = "ModaKit.ActivityPulse.lastActiveReportedWeek"
        static let lastActiveReportedMonth = "ModaKit.ActivityPulse.lastActiveReportedMonth"
    }

    private struct CacheState: Sendable {
        var cachedInteractionDay: String?
        var cachedInteractionAt: TimeInterval?
    }

    private struct PendingSuiteLease: Codable, Sendable {
        var token: String
        var expiresAt: TimeInterval
        var day: String
        var week: String
        var month: String
        var sd: Bool
        var sw: Bool
        var sm: Bool
        var sad: Bool
        var saw: Bool
        var sam: Bool
    }

    private struct SuiteState: Codable, Sendable {
        var lastDay: String?
        var lastWeek: String?
        var lastMonth: String?
        var lastActiveDay: String?
        var lastActiveWeek: String?
        var lastActiveMonth: String?
        var pending: [PendingSuiteLease] = []
    }

    private let defaults: UserDefaults
    private let suiteDirectoryURL: URL?
    private let clock: @Sendable () -> Date
    private let launchDate: Date
    private let coldStartGraceInterval: TimeInterval
    private let suiteLeaseDuration: TimeInterval
    private let cache = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())
    private let defaultsLock = NSLock()

    public static func defaultSuiteDirectoryURL() -> URL? {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("ModaInnovation", isDirectory: true)
    }

    public init(
        defaults: UserDefaults = .standard,
        suiteDirectoryURL: URL? = ModaActivityTracker.defaultSuiteDirectoryURL(),
        clock: @escaping @Sendable () -> Date = { Date() },
        launchDate: Date? = nil,
        coldStartGraceInterval: TimeInterval = ModaActivityTracker.defaultColdStartGraceInterval,
        suiteLeaseDuration: TimeInterval = ModaActivityTracker.defaultSuiteLeaseDuration
    ) {
        self.defaults = defaults
        self.suiteDirectoryURL = suiteDirectoryURL
        self.clock = clock
        self.launchDate = launchDate ?? clock()
        self.coldStartGraceInterval = max(0, coldStartGraceInterval)
        self.suiteLeaseDuration = max(1, suiteLeaseDuration)
    }

    /// Records a real user interaction (hotkey trigger, manual update check, etc.).
    /// Throttled in memory so repeated events within 60 seconds on the same day do not thrash disk.
    public func recordInteraction(at date: Date? = nil) {
        let now = date ?? clock()
        let timestamp = now.timeIntervalSince1970
        let today = ModaActivityCalendar.dayString(for: now)

        let shouldWrite = cache.withLock { state -> Bool in
            if state.cachedInteractionDay == today,
               let cachedAt = state.cachedInteractionAt,
               timestamp >= cachedAt,
               timestamp - cachedAt < Self.defaultInteractionWriteInterval {
                return false
            }
            state.cachedInteractionDay = today
            state.cachedInteractionAt = timestamp
            return true
        }
        guard shouldWrite else { return }

        let week = ModaActivityCalendar.weekString(for: now)
        let month = ModaActivityCalendar.monthString(for: now)

        defaultsLock.lock()
        defer { defaultsLock.unlock() }
        ensureFirstSeenLocked(at: now, week: week)
        defaults.set(timestamp, forKey: Keys.lastInteractionAt)
        defaults.set(today, forKey: Keys.lastInteractionDay)
        defaults.set(week, forKey: Keys.lastInteractionWeek)
        defaults.set(month, forKey: Keys.lastInteractionMonth)
    }

    /// Records a window/activation interaction while ignoring the cold-start launch grace period.
    public func recordWindowInteraction(at date: Date? = nil) {
        let now = date ?? clock()
        guard now.timeIntervalSince(launchDate) >= coldStartGraceInterval else { return }
        recordInteraction(at: now)
    }

    /// Computes period flags for an upcoming update check and reserves a short suite lease.
    /// Does NOT advance committed dates; call `commitPulse(_:)` after loading succeeds or
    /// `cancelPulse(_:)` when the check fails or aborts.
    public func preparePulse(at date: Date? = nil) -> ModaPulseSnapshot {
        let now = date ?? clock()
        let nowSec = now.timeIntervalSince1970
        let today = ModaActivityCalendar.dayString(for: now)
        let thisWeek = ModaActivityCalendar.weekString(for: now)
        let thisMonth = ModaActivityCalendar.monthString(for: now)

        let firstSeen: Date
        let cohort: String
        let lastCheckDay: String?
        let lastCheckWeek: String?
        let lastCheckMonth: String?
        let lastInteractionAt: TimeInterval?
        let lastInteractionDay: String?
        let lastInteractionWeek: String?
        let lastInteractionMonth: String?
        let lastActiveReportedAt: TimeInterval?
        let lastActiveReportedDay: String?
        let lastActiveReportedWeek: String?
        let lastActiveReportedMonth: String?

        defaultsLock.lock()
        (firstSeen, cohort) = ensureFirstSeenLocked(at: now, week: thisWeek)
        lastCheckDay = defaults.string(forKey: Keys.lastCheckDay)
        lastCheckWeek = defaults.string(forKey: Keys.lastCheckWeek)
        lastCheckMonth = defaults.string(forKey: Keys.lastCheckMonth)
        lastInteractionAt = optionalDoubleLocked(forKey: Keys.lastInteractionAt)
        lastInteractionDay = defaults.string(forKey: Keys.lastInteractionDay)
        lastInteractionWeek = defaults.string(forKey: Keys.lastInteractionWeek)
        lastInteractionMonth = defaults.string(forKey: Keys.lastInteractionMonth)
        lastActiveReportedAt = optionalDoubleLocked(forKey: Keys.lastActiveReportedAt)
        lastActiveReportedDay = defaults.string(forKey: Keys.lastActiveReportedDay)
        lastActiveReportedWeek = defaults.string(forKey: Keys.lastActiveReportedWeek)
        lastActiveReportedMonth = defaults.string(forKey: Keys.lastActiveReportedMonth)
        defaultsLock.unlock()

        let d = lastCheckDay != today
        let w = lastCheckWeek != thisWeek
        let m = lastCheckMonth != thisMonth

        let hasUnreportedInteraction = lastInteractionAt.map { $0 > (lastActiveReportedAt ?? -.greatestFiniteMagnitude) } ?? false
        let within24h = hasUnreportedInteraction && lastInteractionAt.map {
            let delta = nowSec - $0
            return delta >= 0 && delta <= Self.recentInteractionWindow
        } ?? false

        let hasDailyUse = (lastInteractionDay == today) || within24h
        let hasWeeklyUse = (lastInteractionWeek == thisWeek) || within24h
        let hasMonthlyUse = (lastInteractionMonth == thisMonth) || within24h

        let ad = hasDailyUse && (lastActiveReportedDay != today)
        let aw = hasWeeklyUse && (lastActiveReportedWeek != thisWeek)
        let am = hasMonthlyUse && (lastActiveReportedMonth != thisMonth)

        let installAge = ModaActivityCalendar.installAgeBucket(firstSeen: firstSeen, now: now)

        var sd = d
        var sw = w
        var sm = m
        var sad = ad
        var saw = aw
        var sam = am
        var leaseToken: String?
        var suiteAvailable = false

        let suiteResult = withSuiteStateLock(nowSec: nowSec) { state -> (Bool, Bool, Bool, Bool, Bool, Bool, String?) in
            let effectiveLastDay = state.lastDay == today
                || state.pending.contains { $0.day == today && $0.sd }
            let effectiveLastWeek = state.lastWeek == thisWeek
                || state.pending.contains { $0.week == thisWeek && $0.sw }
            let effectiveLastMonth = state.lastMonth == thisMonth
                || state.pending.contains { $0.month == thisMonth && $0.sm }

            let effectiveLastActiveDay = state.lastActiveDay == today
                || state.pending.contains { $0.day == today && $0.sad }
            let effectiveLastActiveWeek = state.lastActiveWeek == thisWeek
                || state.pending.contains { $0.week == thisWeek && $0.saw }
            let effectiveLastActiveMonth = state.lastActiveMonth == thisMonth
                || state.pending.contains { $0.month == thisMonth && $0.sam }

            let claimSD = !effectiveLastDay
            let claimSW = !effectiveLastWeek
            let claimSM = !effectiveLastMonth
            let claimSAD = hasDailyUse && !effectiveLastActiveDay
            let claimSAW = hasWeeklyUse && !effectiveLastActiveWeek
            let claimSAM = hasMonthlyUse && !effectiveLastActiveMonth

            var token: String?
            if claimSD || claimSW || claimSM || claimSAD || claimSAW || claimSAM {
                let generated = UUID().uuidString
                state.pending.append(
                    PendingSuiteLease(
                        token: generated,
                        expiresAt: nowSec + suiteLeaseDuration,
                        day: today,
                        week: thisWeek,
                        month: thisMonth,
                        sd: claimSD,
                        sw: claimSW,
                        sm: claimSM,
                        sad: claimSAD,
                        saw: claimSAW,
                        sam: claimSAM
                    )
                )
                token = generated
            }
            return (claimSD, claimSW, claimSM, claimSAD, claimSAW, claimSAM, token)
        }

        if let suiteResult {
            suiteAvailable = true
            (sd, sw, sm, sad, saw, sam, leaseToken) = suiteResult
        }

        return ModaPulseSnapshot(
            d: d,
            w: w,
            m: m,
            ad: ad,
            aw: aw,
            am: am,
            sd: sd,
            sw: sw,
            sm: sm,
            sad: sad,
            saw: saw,
            sam: sam,
            installAge: installAge,
            installCohort: cohort,
            day: today,
            week: thisWeek,
            month: thisMonth,
            preparedAt: nowSec,
            hasDailyUse: hasDailyUse,
            hasWeeklyUse: hasWeeklyUse,
            hasMonthlyUse: hasMonthlyUse,
            suiteLeaseToken: leaseToken,
            suiteAvailable: suiteAvailable
        )
    }

    /// Commits a prepared pulse after the update check request succeeds.
    public func commitPulse(_ snapshot: ModaPulseSnapshot) {
        defaultsLock.lock()
        defaults.set(maxPeriod(defaults.string(forKey: Keys.lastCheckDay), snapshot.day), forKey: Keys.lastCheckDay)
        defaults.set(maxPeriod(defaults.string(forKey: Keys.lastCheckWeek), snapshot.week), forKey: Keys.lastCheckWeek)
        defaults.set(maxPeriod(defaults.string(forKey: Keys.lastCheckMonth), snapshot.month), forKey: Keys.lastCheckMonth)
        if snapshot.ad || snapshot.aw || snapshot.am || snapshot.hasDailyUse || snapshot.hasWeeklyUse || snapshot.hasMonthlyUse {
            let existingAt = optionalDoubleLocked(forKey: Keys.lastActiveReportedAt) ?? -.greatestFiniteMagnitude
            defaults.set(max(existingAt, snapshot.preparedAt), forKey: Keys.lastActiveReportedAt)
            if snapshot.hasDailyUse {
                defaults.set(maxPeriod(defaults.string(forKey: Keys.lastActiveReportedDay), snapshot.day), forKey: Keys.lastActiveReportedDay)
            }
            if snapshot.hasWeeklyUse {
                defaults.set(maxPeriod(defaults.string(forKey: Keys.lastActiveReportedWeek), snapshot.week), forKey: Keys.lastActiveReportedWeek)
            }
            if snapshot.hasMonthlyUse {
                defaults.set(maxPeriod(defaults.string(forKey: Keys.lastActiveReportedMonth), snapshot.month), forKey: Keys.lastActiveReportedMonth)
            }
        }
        defaultsLock.unlock()

        if snapshot.ad || snapshot.aw || snapshot.am {
            cache.withLock { state in
                state.cachedInteractionAt = nil
            }
        }

        guard snapshot.suiteAvailable else { return }
        _ = withSuiteStateLock(nowSec: clock().timeIntervalSince1970) { state in
            if let token = snapshot.suiteLeaseToken {
                state.pending.removeAll { $0.token == token }
            }
            if snapshot.sd {
                state.lastDay = maxPeriod(state.lastDay, snapshot.day)
            }
            if snapshot.sw {
                state.lastWeek = maxPeriod(state.lastWeek, snapshot.week)
            }
            if snapshot.sm {
                state.lastMonth = maxPeriod(state.lastMonth, snapshot.month)
            }
            if snapshot.sad {
                state.lastActiveDay = maxPeriod(state.lastActiveDay, snapshot.day)
            }
            if snapshot.saw {
                state.lastActiveWeek = maxPeriod(state.lastActiveWeek, snapshot.week)
            }
            if snapshot.sam {
                state.lastActiveMonth = maxPeriod(state.lastActiveMonth, snapshot.month)
            }
        }
    }

    /// Releases any reserved suite lease without advancing committed dates.
    public func cancelPulse(_ snapshot: ModaPulseSnapshot) {
        guard let token = snapshot.suiteLeaseToken else { return }
        _ = withSuiteStateLock(nowSec: clock().timeIntervalSince1970) { state in
            state.pending.removeAll { $0.token == token }
        }
    }

    // MARK: - Private helpers

    @discardableResult
    private func ensureFirstSeenLocked(at now: Date, week: String) -> (Date, String) {
        let existingTs = optionalDoubleLocked(forKey: Keys.firstSeenAt)
        let existingCohort = defaults.string(forKey: Keys.installCohort)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existingTs, existingTs > 0 {
            let firstSeen = Date(timeIntervalSince1970: existingTs)
            if let existingCohort, !existingCohort.isEmpty {
                return (firstSeen, existingCohort)
            }
            let derived = ModaActivityCalendar.weekString(for: firstSeen)
            defaults.set(derived, forKey: Keys.installCohort)
            return (firstSeen, derived)
        }
        let ts = now.timeIntervalSince1970
        defaults.set(ts, forKey: Keys.firstSeenAt)
        defaults.set(week, forKey: Keys.installCohort)
        return (now, week)
    }

    private func optionalDoubleLocked(forKey key: String) -> TimeInterval? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.double(forKey: key)
    }

    private func maxPeriod(_ existing: String?, _ candidate: String) -> String {
        guard let existing, !existing.isEmpty else { return candidate }
        return existing >= candidate ? existing : candidate
    }

    private func withSuiteStateLock<T>(
        nowSec: TimeInterval,
        _ body: (inout SuiteState) -> T
    ) -> T? {
        guard let dir = suiteDirectoryURL else { return nil }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        let lockURL = dir.appendingPathComponent("pulse-suite.lock")
        let stateURL = dir.appendingPathComponent("pulse-suite.json")

        let fd = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return nil }
        defer { _ = flock(fd, LOCK_UN) }

        var state = loadSuiteState(from: stateURL)
        state.pending.removeAll { $0.expiresAt <= nowSec }

        let result = body(&state)

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: stateURL, options: .atomic)
            return result
        } catch {
            return nil
        }
    }

    private func loadSuiteState(from url: URL) -> SuiteState {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(SuiteState.self, from: data) else {
            return SuiteState()
        }
        return decoded
    }
}
