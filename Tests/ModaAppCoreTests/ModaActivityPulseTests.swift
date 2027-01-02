import Foundation
import Testing
@testable import ModaAppCore

private final class TestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
    func get() -> Date { now }
}

private func makeSuiteDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ModaActivityPulseTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeDefaults() -> (suiteName: String, defaults: UserDefaults) {
    let name = "ModaActivityPulseTests.\(UUID().uuidString)"
    return (name, UserDefaults(suiteName: name)!)
}

private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

@Suite("ModaActivityPulse")
struct ModaActivityPulseTests {
    @Test("Uses fixed UTC+8 boundaries for day, ISO week, month, and install age buckets")
    func calendarBoundariesAndAgeBuckets() {
        // 2027-01-03 15:59 UTC == 2027-01-03 23:59 +08:00 (Sunday, 2026-W53)
        let beforeMidnight = utcDate(2027, 1, 3, 15, 59)
        // 2027-01-03 16:00 UTC == 2027-01-04 00:00 +08:00 (Monday, 2027-W01)
        let afterMidnight = utcDate(2027, 1, 3, 16, 0)

        #expect(ModaActivityCalendar.dayString(for: beforeMidnight) == "2027-01-03")
        #expect(ModaActivityCalendar.weekString(for: beforeMidnight) == "2026-W53")
        #expect(ModaActivityCalendar.monthString(for: beforeMidnight) == "2027-01")

        #expect(ModaActivityCalendar.dayString(for: afterMidnight) == "2027-01-04")
        #expect(ModaActivityCalendar.weekString(for: afterMidnight) == "2027-W01")
        #expect(ModaActivityCalendar.monthString(for: afterMidnight) == "2027-01")

        // Month rollover in UTC+8 (2026-12-31 16:00 UTC == 2027-01-01 00:00 +08:00)
        let newYear = utcDate(2026, 12, 31, 16, 0)
        #expect(ModaActivityCalendar.dayString(for: newYear) == "2027-01-01")
        #expect(ModaActivityCalendar.monthString(for: newYear) == "2027-01")

        let origin = utcDate(2027, 1, 1, 0, 0)
        #expect(ModaActivityCalendar.installAgeBucket(firstSeen: origin, now: origin) == "new")
        #expect(ModaActivityCalendar.installAgeBucket(firstSeen: origin, now: origin.addingTimeInterval(6 * 86_400 + 3600)) == "new")
        #expect(ModaActivityCalendar.installAgeBucket(firstSeen: origin, now: origin.addingTimeInterval(7 * 86_400)) == "7d")
        #expect(ModaActivityCalendar.installAgeBucket(firstSeen: origin, now: origin.addingTimeInterval(29 * 86_400)) == "7d")
        #expect(ModaActivityCalendar.installAgeBucket(firstSeen: origin, now: origin.addingTimeInterval(30 * 86_400)) == "30d")
        #expect(ModaActivityCalendar.installAgeBucket(firstSeen: origin, now: origin.addingTimeInterval(89 * 86_400)) == "30d")
        #expect(ModaActivityCalendar.installAgeBucket(firstSeen: origin, now: origin.addingTimeInterval(90 * 86_400)) == "90d")
    }

    @Test("Header format stays strictly low-entropy and free of device identifiers")
    func headerFormatValidation() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dir = try makeSuiteDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = TestClock(utcDate(2027, 1, 4, 2, 0)) // 2027-01-04 10:00 +08:00 (2027-W01)
        let tracker = ModaActivityTracker(
            defaults: defaults,
            suiteDirectoryURL: dir,
            clock: { clock.now },
            launchDate: clock.now.addingTimeInterval(-10)
        )
        let snapshot = tracker.preparePulse()
        #expect(snapshot.headerValue == "v=1;d=1;w=1;m=1;ad=0;aw=0;am=0;sd=1;sw=1;sm=1;sad=0;saw=0;sam=0;age=new;c=2027-W01")
        #expect(snapshot.headerValue.utf8.count < 120)
        if let token = snapshot.suiteLeaseToken {
            #expect(!snapshot.headerValue.contains(token))
        }
        let pattern = #"^v=1;d=[01];w=[01];m=[01];ad=[01];aw=[01];am=[01];sd=[01];sw=[01];sm=[01];sad=[01];saw=[01];sam=[01];age=(?:new|7d|30d|90d);c=20\d{2}-W(?:0[1-9]|[1-4]\d|5[0-3])$"#
        #expect(snapshot.headerValue.range(of: pattern, options: .regularExpression) != nil)
    }

    @Test("Repeat checks do not double-count, and failures release leases without advancing dates")
    func deduplicationAndFailureRetry() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dir = try makeSuiteDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = TestClock(utcDate(2027, 1, 4, 2, 0)) // Mon 2027-01-04 10:00 +08:00
        let tracker = ModaActivityTracker(defaults: defaults, suiteDirectoryURL: dir, clock: { clock.now })

        let failed = tracker.preparePulse()
        #expect(failed.d && failed.w && failed.m && failed.sd && failed.sw && failed.sm)
        tracker.cancelPulse(failed)

        let retried = tracker.preparePulse()
        #expect(retried.d && retried.w && retried.m && retried.sd && retried.sw && retried.sm)
        tracker.commitPulse(retried)

        let sameDay = tracker.preparePulse()
        #expect(!sameDay.d && !sameDay.w && !sameDay.m && !sameDay.sd && !sameDay.sw && !sameDay.sm)
        tracker.commitPulse(sameDay)

        // Next day same week -> only d/sd flip to true
        clock.now = utcDate(2027, 1, 5, 2, 0)
        let nextDay = tracker.preparePulse()
        #expect(nextDay.d && !nextDay.w && !nextDay.m && nextDay.sd && !nextDay.sw && !nextDay.sm)
        tracker.commitPulse(nextDay)

        // Next week same month -> d/w/sd/sw flip to true
        clock.now = utcDate(2027, 1, 11, 2, 0)
        let nextWeek = tracker.preparePulse()
        #expect(nextWeek.d && nextWeek.w && !nextWeek.m && nextWeek.sd && nextWeek.sw && !nextWeek.sm)
        tracker.commitPulse(nextWeek)

        // Next month -> d/w/m/sd/sw/sm flip to true
        clock.now = utcDate(2027, 2, 1, 2, 0)
        let nextMonth = tracker.preparePulse()
        #expect(nextMonth.d && nextMonth.w && nextMonth.m && nextMonth.sd && nextMonth.sw && nextMonth.sm)
        tracker.commitPulse(nextMonth)
    }

    @Test("Monotonic interaction counts 22:00 use on next-day 09:00 check and never inflates next week")
    func monotonicInteractionAcrossDayAndWeek() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dir = try makeSuiteDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Sunday 2027-01-03 22:00 +08:00 (2027-01-03 14:00 UTC, 2026-W53)
        let clock = TestClock(utcDate(2027, 1, 3, 14, 0))
        let tracker = ModaActivityTracker(defaults: defaults, suiteDirectoryURL: dir, clock: { clock.now })

        let initialCheck = tracker.preparePulse()
        tracker.commitPulse(initialCheck)
        #expect(!initialCheck.ad && !initialCheck.aw && !initialCheck.am)

        // User interacts at Sunday 22:00 +08:00
        tracker.recordInteraction(at: clock.now)

        // Monday 2027-01-04 09:00 +08:00 (11h later, new day & new ISO week 2027-W01)
        clock.now = utcDate(2027, 1, 4, 1, 0)
        let mondayCheck = tracker.preparePulse()
        #expect(mondayCheck.ad && mondayCheck.aw && mondayCheck.am)
        #expect(mondayCheck.sad && mondayCheck.saw && mondayCheck.sam)
        tracker.commitPulse(mondayCheck)

        // Same interaction must NOT re-trigger ad/aw/am on later check
        clock.now = utcDate(2027, 1, 4, 6, 0)
        let mondayLater = tracker.preparePulse()
        #expect(!mondayLater.ad && !mondayLater.aw && !mondayLater.am)
        #expect(!mondayLater.sad && !mondayLater.saw && !mondayLater.sam)
        tracker.commitPulse(mondayLater)

        // Next week (2027-01-11 09:00 +08:00) with NO new interaction -> aw/saw MUST be false
        clock.now = utcDate(2027, 1, 11, 1, 0)
        let nextWeekIdle = tracker.preparePulse()
        #expect(nextWeekIdle.d && nextWeekIdle.w && !nextWeekIdle.m)
        #expect(!nextWeekIdle.ad && !nextWeekIdle.aw && !nextWeekIdle.am)
        #expect(!nextWeekIdle.sad && !nextWeekIdle.saw && !nextWeekIdle.sam)
        tracker.commitPulse(nextWeekIdle)
    }

    @Test("Shared suite directory coordinates concurrent apps with leases and falls back when unwritable")
    func suiteLeaseCoordinationAndFallback() throws {
        let dir = try makeSuiteDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (suiteA, defaultsA) = makeDefaults()
        let (suiteB, defaultsB) = makeDefaults()
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let clock = TestClock(utcDate(2027, 1, 4, 2, 0))
        let appA = ModaActivityTracker(defaults: defaultsA, suiteDirectoryURL: dir, clock: { clock.now })
        let appB = ModaActivityTracker(defaults: defaultsB, suiteDirectoryURL: dir, clock: { clock.now })

        // App A checks first (no interaction yet) -> claims sd/sw/sm only
        let pulseA = appA.preparePulse()
        #expect(pulseA.d && pulseA.sd && pulseA.sw && pulseA.sm && !pulseA.sad)

        // App B has an interaction while App A is still in flight -> sd=0, sad=1!
        appB.recordInteraction(at: clock.now)
        let pulseB = appB.preparePulse()
        #expect(pulseB.d && !pulseB.sd && !pulseB.sw && !pulseB.sm)
        #expect(pulseB.ad && pulseB.aw && pulseB.am)
        #expect(pulseB.sad && pulseB.saw && pulseB.sam)

        // If App A fails, releasing its lease allows App C to claim sd/sw/sm
        appA.cancelPulse(pulseA)
        appB.commitPulse(pulseB)

        let (suiteC, defaultsC) = makeDefaults()
        defer { defaultsC.removePersistentDomain(forName: suiteC) }
        let appC = ModaActivityTracker(defaults: defaultsC, suiteDirectoryURL: dir, clock: { clock.now })
        let pulseC = appC.preparePulse()
        #expect(pulseC.sd && pulseC.sw && pulseC.sm)
        #expect(!pulseC.sad && !pulseC.saw && !pulseC.sam)

        // Unwritable suite path (pointing at a regular file) falls back to app flags cleanly
        let badFile = dir.appendingPathComponent("not-a-directory")
        try Data("x".utf8).write(to: badFile)
        let (suiteD, defaultsD) = makeDefaults()
        defer { defaultsD.removePersistentDomain(forName: suiteD) }
        let fallbackApp = ModaActivityTracker(defaults: defaultsD, suiteDirectoryURL: badFile, clock: { clock.now })
        let fallbackPulse = fallbackApp.preparePulse()
        #expect(!fallbackPulse.suiteAvailable)
        #expect(fallbackPulse.sd == fallbackPulse.d)
        #expect(fallbackPulse.sw == fallbackPulse.w)
        #expect(fallbackPulse.sm == fallbackPulse.m)
    }

    @Test("Cold-start grace period suppresses window interaction but not explicit interaction")
    func coldStartGracePeriod() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dir = try makeSuiteDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let launch = utcDate(2027, 1, 4, 2, 0)
        let tracker = ModaActivityTracker(
            defaults: defaults,
            suiteDirectoryURL: dir,
            clock: { launch },
            launchDate: launch,
            coldStartGraceInterval: 3
        )

        tracker.recordWindowInteraction(at: launch.addingTimeInterval(1.5))
        let suppressed = tracker.preparePulse(at: launch.addingTimeInterval(2))
        #expect(!suppressed.ad && !suppressed.aw && !suppressed.am)

        tracker.recordWindowInteraction(at: launch.addingTimeInterval(3.5))
        let accepted = tracker.preparePulse(at: launch.addingTimeInterval(4))
        #expect(accepted.ad && accepted.aw && accepted.am)
    }
}
