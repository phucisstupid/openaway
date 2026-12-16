import Foundation
import XCTest

@testable import WinkCore

final class ScreenTimeLogTests: XCTestCase {
    private func makeCalendar(offsetHours: Int) -> Calendar {
        makeCalendar(timeZone: TimeZone(secondsFromGMT: offsetHours * 3600)!)
    }

    private func makeCalendar(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private func dayDate(
        _ year: Int, _ month: Int, _ day: Int, hour: Int = 12, minute: Int = 0, in calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var calendar: Calendar { makeCalendar(offsetHours: 0) }

    func testSamplesSplitAcrossMidnightAndPreserveDailyTotals() throws {
        let midnight = Date(timeIntervalSince1970: 86_400)
        var log = ScreenTimeLog()
        log.record(
            from: midnight.addingTimeInterval(-2), to: midnight.addingTimeInterval(3),
            application: ("org.example.Notes", "Notes"), calendar: calendar)
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: JSONEncoder().encode(log))
        let before = decoded.day(containing: midnight.addingTimeInterval(-1), calendar: calendar)
        let after = decoded.day(containing: midnight, calendar: calendar)
        XCTAssertEqual(before.total, 2)
        XCTAssertEqual(after.total, 3)
        XCTAssertEqual(after.applications["org.example.Notes"]?.seconds, 3)
        XCTAssertTrue(log.prune(before: midnight, calendar: calendar))
        XCTAssertEqual(log.day(containing: midnight.addingTimeInterval(-1), calendar: calendar).total, 0)
    }

    func testLegacyHourlyHistoryMigratesToDailyTotals() throws {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let data = Data(
            #"{"days":[0,{"hours":[0,120,3600,180],"applications":{"org.example.Notes":{"id":"org.example.Notes","name":"Notes","seconds":200}},"websiteSeconds":{"example.com":100},"longestStretch":240}]}"#
                .utf8)
        var log = try JSONDecoder().decode(ScreenTimeLog.self, from: data)
        log.record(from: start, to: start.addingTimeInterval(60), application: nil, calendar: calendar)
        let day = log.day(containing: start, calendar: calendar)
        XCTAssertEqual(day.total, 360)
        XCTAssertEqual(day.applications["org.example.Notes"]?.seconds, 200)
        XCTAssertEqual(day.websites["example.com"], 100)
        let encoded = try JSONEncoder().encode(log)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("hours"))
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: encoded)
        XCTAssertEqual(decoded.day(containing: start, calendar: calendar).total, 360)
    }

    func testPreferenceNormalizationKeepsOnlyValidUniqueShortcuts() throws {
        let key = ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.control, keyName: "A")
        var settings = AppSettings()
        settings.globalShortcuts = [
            ShortcutAction.takeBreak.rawValue: key,
            ShortcutAction.snooze.rawValue: key,
            ShortcutAction.skipUpcoming.rawValue: ShortcutBinding(keyCode: 0, modifiers: 0, keyName: "A"),
        ]
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.globalShortcuts, [ShortcutAction.takeBreak.rawValue: key])
        XCTAssertEqual(key.label, "⌃A")
    }

    func testCorruptOrNegativeEntriesDoNotBreakScreenTimeLogDecoding() throws {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let data = Data(
            #"""
            {
              "days": [
                0,
                {
                  "total": -50,
                  "applications": {
                    "org.example.Good": {"id": "org.example.Good", "name": "Good", "seconds": 120},
                    "org.example.Negative": {"id": "org.example.Negative", "name": "Neg", "seconds": -15},
                    "org.example.Bad": "invalid"
                  },
                  "websiteSeconds": {
                    "example.com": 45,
                    "negative.example": -5,
                    "bad.example": "oops"
                  }
                }
              ]
            }
            """#.utf8)
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: data)
        let day = decoded.day(containing: start, calendar: calendar)
        XCTAssertEqual(day.total, 0)
        XCTAssertEqual(day.applications["org.example.Good"]?.seconds, 120)
        XCTAssertEqual(day.applications["org.example.Negative"]?.seconds, 0)
        XCTAssertNil(day.applications["org.example.Bad"])
        XCTAssertEqual(day.websites, ["example.com": 45, "negative.example": 0])
    }

    func testMultiDaySamplesSplitExactMidnightBoundariesAndPruneCutoff() {
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 6, day: 14, hour: 0))!
        let day2 = day1.addingTimeInterval(86_400)
        let day3 = day2.addingTimeInterval(86_400)
        var log = ScreenTimeLog()
        log.record(
            from: day2.addingTimeInterval(-300), to: day3.addingTimeInterval(300),
            application: ("org.example.Editor", "Editor"), website: "Example.COM.",
            calendar: calendar)
        // Reversed interval is safely ignored.
        log.record(from: day3.addingTimeInterval(100), to: day3, application: nil, calendar: calendar)

        XCTAssertEqual(log.day(containing: day1, calendar: calendar).total, 300, accuracy: 0.001)
        XCTAssertEqual(log.day(containing: day2, calendar: calendar).total, 86_400, accuracy: 0.001)
        XCTAssertEqual(log.day(containing: day3, calendar: calendar).total, 300, accuracy: 0.001)
        XCTAssertEqual(log.day(containing: day2, calendar: calendar).websites["example.com"], 86_400)

        XCTAssertTrue(log.prune(before: day2, calendar: calendar))
        XCTAssertFalse(log.prune(before: day2, calendar: calendar))
        XCTAssertEqual(log.day(containing: day1, calendar: calendar).total, 0)
        XCTAssertEqual(log.day(containing: day2, calendar: calendar).total, 86_400, accuracy: 0.001)
        XCTAssertEqual(log.day(containing: day3, calendar: calendar).total, 300, accuracy: 0.001)
    }

    func testNullAndCorruptDayEntriesRecoverRemainingDaysAndLegacyHours() throws {
        let day0 = Date(timeIntervalSinceReferenceDate: 0)
        let day3 = Date(timeIntervalSinceReferenceDate: 259_200)
        let data = Data(
            #"""
            {
              "days": [
                0,
                {
                  "total": 120,
                  "applications": {
                    "org.example.Good": {"id": "org.example.Good", "name": "Good", "seconds": 60},
                    "org.example.Null": null,
                    "org.example.BadSec": {"id": "org.example.BadSec", "seconds": "bad"}
                  },
                  "websiteSeconds": {
                    "ok.example": 30,
                    "null.example": null,
                    "bad.example": "oops"
                  }
                },
                86400, null,
                "bad-date", {"total": 99},
                172800, "corrupt",
                259200, {"hours": [0, 120, 3600, null, "bad-date", 60, 7200, "bad-val"]}
              ]
            }
            """#.utf8)
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: data)
        let first = decoded.day(containing: day0, calendar: calendar)
        XCTAssertEqual(first.total, 120)
        XCTAssertEqual(first.applications["org.example.Good"]?.seconds, 60)
        XCTAssertNil(first.applications["org.example.Null"])
        XCTAssertEqual(first.applications["org.example.BadSec"]?.seconds, 0)
        XCTAssertEqual(first.websites, ["ok.example": 30])
        XCTAssertEqual(decoded.day(containing: day0.addingTimeInterval(86_400), calendar: calendar).total, 0)
        XCTAssertEqual(decoded.day(containing: day3, calendar: calendar).total, 120)
    }

    func testCivilDaysSurviveTimeZoneChangesAndExtremeOffsets() throws {
        let zones = [
            makeCalendar(offsetHours: -8), makeCalendar(offsetHours: 9), calendar,
            makeCalendar(offsetHours: 14), makeCalendar(offsetHours: -12),
        ]
        var log = ScreenTimeLog()
        let laMidnight = dayDate(2026, 6, 16, hour: 0, in: zones[0])
        log.record(
            from: laMidnight.addingTimeInterval(-1_800), to: laMidnight.addingTimeInterval(1_800),
            application: ("org.example.Notes", "Notes"), website: "example.com", calendar: zones[0])
        let extremeSamples = [(zones[3], 18, 600.0), (zones[4], 20, 450.0)]
        for (zone, day, seconds) in extremeSamples {
            let start = dayDate(2026, 6, day, hour: 0, minute: 30, in: zone)
            log.record(from: start, to: start.addingTimeInterval(seconds), application: nil, calendar: zone)
        }
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: JSONEncoder().encode(log))
        let expected: [(Int, TimeInterval)] = [(15, 1_800), (16, 1_800), (17, 0), (18, 600), (20, 450), (21, 0)]
        for lookup in zones {
            for (day, total) in expected {
                XCTAssertEqual(
                    decoded.day(containing: dayDate(2026, 6, day, in: lookup), calendar: lookup).total, total)
            }
            let june16 = decoded.day(containing: dayDate(2026, 6, 16, in: lookup), calendar: lookup)
            XCTAssertEqual(june16.applications["org.example.Notes"]?.seconds, 1_800)
            XCTAssertEqual(june16.websites["example.com"], 1_800)
        }
    }

    func testDaylightSavingSplitsAndNinetyDayRetentionAcrossTimeZones() throws {
        let ny = makeCalendar(timeZone: TimeZone(identifier: "America/New_York")!)
        let tokyo = makeCalendar(timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        var dstLog = ScreenTimeLog()
        dstLog.record(
            from: dayDate(2026, 3, 8, hour: 0, in: ny),
            to: dayDate(2026, 3, 9, hour: 0, in: ny).addingTimeInterval(120), application: nil, calendar: ny)
        dstLog.record(
            from: dayDate(2026, 11, 1, hour: 0, in: ny), to: dayDate(2026, 11, 2, hour: 0, in: ny),
            application: nil, calendar: ny)
        let decodedDST = try JSONDecoder().decode(ScreenTimeLog.self, from: JSONEncoder().encode(dstLog))
        XCTAssertEqual(decodedDST.day(containing: dayDate(2026, 3, 8, in: tokyo), calendar: tokyo).total, 82_800)
        XCTAssertEqual(decodedDST.day(containing: dayDate(2026, 3, 9, in: tokyo), calendar: tokyo).total, 120)
        XCTAssertEqual(decodedDST.day(containing: dayDate(2026, 11, 1, in: calendar), calendar: calendar).total, 90_000)

        for tz in [makeCalendar(offsetHours: -12), ny, calendar, tokyo, makeCalendar(offsetHours: 14)] {
            let today = dayDate(2026, 6, 15, in: tz)
            let retained = tz.date(byAdding: .day, value: -89, to: today)!
            let expired = tz.date(byAdding: .day, value: -90, to: today)!
            var log = ScreenTimeLog()
            for (date, seconds) in [(expired, 100.0), (retained, 200.0), (today, 300.0)] {
                log.record(from: date, to: date.addingTimeInterval(seconds), application: nil, calendar: tz)
            }
            let cutoff = tz.date(byAdding: .day, value: -89, to: tz.startOfDay(for: today))!
            XCTAssertTrue(log.prune(before: cutoff, calendar: tz))
            XCTAssertFalse(log.prune(before: cutoff, calendar: tz))
            XCTAssertEqual(log.day(containing: expired, calendar: tz).total, 0)
            XCTAssertEqual(log.day(containing: retained, calendar: tz).total, 200)
            XCTAssertEqual(log.day(containing: today, calendar: tz).total, 300)
        }
    }

    func testLegacyOffsetMidnightsMigrateAndMergeCollisionsWithoutDataLoss() throws {
        let tokyo = makeCalendar(offsetHours: 9)
        let ny = makeCalendar(offsetHours: -5)
        let june14UTC = Int(dayDate(2026, 6, 14, hour: 0, in: calendar).timeIntervalSinceReferenceDate)
        let june15Tokyo = Int(dayDate(2026, 6, 15, hour: 0, in: tokyo).timeIntervalSinceReferenceDate)
        let june15NY = Int(dayDate(2026, 6, 15, hour: 0, in: ny).timeIntervalSinceReferenceDate)
        let data = Data(
            #"""
            {"days":[
              \#(june14UTC), {"total":100,"applications":{}},
              \#(june15Tokyo), {
                "total":200,"websiteSeconds":{"one.example":60},"applications":{
                  "a":{"id":"a","name":"App A","seconds":120},"b":{"id":"b","name":"App B","seconds":80}}
              },
              \#(june15NY), {
                "total":300,"websiteSeconds":{"one.example":40,"two.example":50},"applications":{
                  "a":{"id":"a","name":"App A New","seconds":180},"c":{"id":"c","name":"App C","seconds":120}}
              }
            ]}
            """#.utf8)
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: data)
        let roundTripped = try JSONDecoder().decode(ScreenTimeLog.self, from: JSONEncoder().encode(decoded))
        for log in [decoded, roundTripped] {
            for lookup in [tokyo, ny, calendar] {
                XCTAssertEqual(log.day(containing: dayDate(2026, 6, 14, in: lookup), calendar: lookup).total, 100)
                let june15 = log.day(containing: dayDate(2026, 6, 15, in: lookup), calendar: lookup)
                XCTAssertEqual(june15.total, 500)
                XCTAssertEqual(june15.applications["a"]?.seconds, 300)
                XCTAssertEqual(june15.applications["a"]?.name, "App A New")
                XCTAssertEqual(june15.applications["b"]?.seconds, 80)
                XCTAssertEqual(june15.applications["c"]?.seconds, 120)
                XCTAssertEqual(june15.websites, ["one.example": 100, "two.example": 50])
            }
        }
    }

    func testInPlaceRecordAccumulatesApplicationsWebsitesAndNormalizationLimits() throws {
        let dayStart = dayDate(2026, 6, 15, hour: 10, in: calendar)
        let midnight = dayDate(2026, 6, 16, hour: 0, in: calendar)
        var log = ScreenTimeLog()

        // First sample with no website keeps websiteSeconds omitted from encoded JSON.
        log.record(
            from: dayStart, to: dayStart.addingTimeInterval(120),
            application: ("org.example.Browser", "Browser"), website: nil, calendar: calendar)
        let withoutWebsitesJSON = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        XCTAssertFalse(withoutWebsitesJSON.contains("websiteSeconds"))

        // Subsequent in-place updates accumulate seconds, refresh display name, and ignore invalid/overlong domains.
        let overlongLabel = String(repeating: "a", count: 64) + ".example.com"
        log.record(
            from: dayStart.addingTimeInterval(120), to: dayStart.addingTimeInterval(180),
            application: ("org.example.Browser", "Browser Nightly"), website: overlongLabel, calendar: calendar)
        log.record(
            from: dayStart.addingTimeInterval(180), to: dayStart.addingTimeInterval(240),
            application: ("org.example.Browser", "Browser Nightly"), website: "Docs.Example.ORG.", calendar: calendar)
        log.record(
            from: dayStart.addingTimeInterval(240), to: dayStart.addingTimeInterval(330),
            application: ("org.example.Browser", "Browser Nightly"), website: "docs.example.org", calendar: calendar)
        log.record(
            from: dayStart.addingTimeInterval(330), to: dayStart.addingTimeInterval(390),
            application: ("org.example.Editor", "Editor"), website: "code.example.com", calendar: calendar)

        // Empty and reversed intervals are ignored.
        log.record(
            from: dayStart.addingTimeInterval(390), to: dayStart.addingTimeInterval(390),
            application: ("org.example.Editor", "Editor"), website: "ignored.example", calendar: calendar)
        log.record(
            from: dayStart.addingTimeInterval(450), to: dayStart.addingTimeInterval(400),
            application: ("org.example.Editor", "Editor"), website: "ignored.example", calendar: calendar)

        // Sample spanning midnight splits app and website attribution cleanly into both days.
        log.record(
            from: midnight.addingTimeInterval(-30), to: midnight.addingTimeInterval(45),
            application: ("org.example.Browser", "Browser Nightly"), website: "docs.example.org", calendar: calendar)

        let roundTripped = try JSONDecoder().decode(ScreenTimeLog.self, from: JSONEncoder().encode(log))
        for candidate in [log, roundTripped] {
            let june15 = candidate.day(containing: dayStart, calendar: calendar)
            XCTAssertEqual(june15.total, 420)
            XCTAssertEqual(june15.applications["org.example.Browser"]?.name, "Browser Nightly")
            XCTAssertEqual(june15.applications["org.example.Browser"]?.seconds, 360)
            XCTAssertEqual(june15.applications["org.example.Editor"]?.name, "Editor")
            XCTAssertEqual(june15.applications["org.example.Editor"]?.seconds, 60)
            XCTAssertEqual(june15.websites, ["docs.example.org": 180, "code.example.com": 60])

            let june16 = candidate.day(containing: midnight, calendar: calendar)
            XCTAssertEqual(june16.total, 45)
            XCTAssertEqual(june16.applications["org.example.Browser"]?.name, "Browser Nightly")
            XCTAssertEqual(june16.applications["org.example.Browser"]?.seconds, 45)
            XCTAssertEqual(june16.websites, ["docs.example.org": 45])
        }
    }

    func testInvalidDaysContainerOrUnsupportedFormatThrowsToPreserveDiskFile() throws {
        let invalidPayloads = [
            "{}",
            #"{"days":null}"#,
            #"{"days":"corrupt"}"#,
            #"{"days":{}}"#,
            #"{"dayKeyFormat":"futureV2","days":[]}"#,
            #"{"dayKeyFormat":"","days":[]}"#,
            #"{"dayKeyFormat":123,"days":[]}"#,
        ]
        for payload in invalidPayloads {
            XCTAssertThrowsError(try JSONDecoder().decode(ScreenTimeLog.self, from: Data(payload.utf8)), payload)
        }

        let emptyCurrent = try JSONDecoder().decode(
            ScreenTimeLog.self, from: Data(#"{"dayKeyFormat":"utcCalendarDay","days":[]}"#.utf8))
        XCTAssertTrue(emptyCurrent.isEmpty)
        let emptyLegacy = try JSONDecoder().decode(ScreenTimeLog.self, from: Data(#"{"days":[]}"#.utf8))
        XCTAssertTrue(emptyLegacy.isEmpty)
    }

    func testRecordingEmptyApplicationNamePreservesSavedNameOrFallsBackToID() {
        let start = dayDate(2026, 6, 15, hour: 9, in: calendar)
        var log = ScreenTimeLog()
        log.record(
            from: start, to: start.addingTimeInterval(60),
            application: ("org.example.Notes", "Notes"), calendar: calendar)
        log.record(
            from: start.addingTimeInterval(60), to: start.addingTimeInterval(90),
            application: ("org.example.Notes", ""), calendar: calendar)
        log.record(
            from: start.addingTimeInterval(90), to: start.addingTimeInterval(135),
            application: ("org.example.Unnamed", ""), calendar: calendar)

        let day = log.day(containing: start, calendar: calendar)
        XCTAssertEqual(day.applications["org.example.Notes"]?.name, "Notes")
        XCTAssertEqual(day.applications["org.example.Notes"]?.seconds, 90)
        XCTAssertEqual(day.applications["org.example.Unnamed"]?.name, "org.example.Unnamed")
        XCTAssertEqual(day.applications["org.example.Unnamed"]?.seconds, 45)
    }

    func testMidnightDSTAndNonGregorianCalendarsBucketCivilDaysConsistently() throws {
        let havana = makeCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "America/Havana")))
        let march7Late = dayDate(2026, 3, 7, hour: 23, minute: 30, in: havana)
        var havanaLog = ScreenTimeLog()
        havanaLog.record(
            from: march7Late, to: march7Late.addingTimeInterval(3_600), application: nil, calendar: havana)
        XCTAssertEqual(havanaLog.day(containing: dayDate(2026, 3, 7, in: calendar), calendar: calendar).total, 1_800)
        XCTAssertEqual(havanaLog.day(containing: dayDate(2026, 3, 8, in: calendar), calendar: calendar).total, 1_800)

        let santiago = makeCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "America/Santiago")))
        let apr4 = santiago.startOfDay(for: dayDate(2026, 4, 4, hour: 12, in: santiago))
        let apr5 = santiago.startOfDay(for: dayDate(2026, 4, 5, hour: 12, in: santiago))
        let expectedSantiagoSeconds = apr5.timeIntervalSince(apr4)
        var santiagoLog = ScreenTimeLog()
        santiagoLog.record(from: apr4, to: apr5, application: nil, calendar: santiago)
        XCTAssertEqual(
            santiagoLog.day(containing: dayDate(2026, 4, 4, in: calendar), calendar: calendar).total,
            expectedSantiagoSeconds)
        XCTAssertEqual(santiagoLog.day(containing: dayDate(2026, 4, 5, in: calendar), calendar: calendar).total, 0)

        let nyZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let sampleStart = dayDate(2026, 6, 15, hour: 23, minute: 50, in: makeCalendar(timeZone: nyZone))
        for identifier in [Calendar.Identifier.japanese, .hebrew, .chinese] {
            var nonGregorian = Calendar(identifier: identifier)
            nonGregorian.timeZone = nyZone
            var log = ScreenTimeLog()
            log.record(
                from: sampleStart, to: sampleStart.addingTimeInterval(1_200), application: nil, calendar: nonGregorian)
            XCTAssertEqual(log.day(containing: sampleStart, calendar: nonGregorian).total, 600)
            XCTAssertEqual(
                log.day(containing: sampleStart.addingTimeInterval(900), calendar: nonGregorian).total, 600)
            XCTAssertEqual(log.day(containing: dayDate(2026, 6, 15, in: calendar), calendar: calendar).total, 600)
            XCTAssertEqual(log.day(containing: dayDate(2026, 6, 16, in: calendar), calendar: calendar).total, 600)
        }
    }

    func testWebsiteSinceAttributesOnlyOverlapWhilePreservingTotalAndAppTime() throws {
        let base = dayDate(2026, 6, 15, hour: 10, in: calendar)
        var log = ScreenTimeLog()

        // 1. Delayed idle-cutoff sample [t-10, t-5], tab opened at t-6 -> 5s total+app, 1s website.
        log.record(
            from: base.addingTimeInterval(-10), to: base.addingTimeInterval(-5),
            application: ("com.google.Chrome", "Google Chrome"), website: "delayed.example",
            websiteSince: base.addingTimeInterval(-6), calendar: calendar)

        // 2. Non-idle mid-sample switch [t, t+5], tab opened at t+2 -> 5s total+app, 3s website.
        log.record(
            from: base, to: base.addingTimeInterval(5),
            application: ("com.google.Chrome", "Google Chrome"), website: "mid.example",
            websiteSince: base.addingTimeInterval(2), calendar: calendar)

        // 3. Tab opened before sample start [t+5, t+10], changedAt = t-20 -> full 5s website.
        log.record(
            from: base.addingTimeInterval(5), to: base.addingTimeInterval(10),
            application: ("com.google.Chrome", "Google Chrome"), website: "earlier.example",
            websiteSince: base.addingTimeInterval(-20), calendar: calendar)

        // 4. Tab opened at or after end [t+10, t+15] -> 5s total+app, 0s website.
        log.record(
            from: base.addingTimeInterval(10), to: base.addingTimeInterval(15),
            application: ("com.google.Chrome", "Google Chrome"), website: "at-end.example",
            websiteSince: base.addingTimeInterval(15), calendar: calendar)
        log.record(
            from: base.addingTimeInterval(15), to: base.addingTimeInterval(20),
            application: ("com.google.Chrome", "Google Chrome"), website: "after-end.example",
            websiteSince: base.addingTimeInterval(25), calendar: calendar)

        // 5. Legacy nil websiteSince attributes the full interval.
        log.record(
            from: base.addingTimeInterval(20), to: base.addingTimeInterval(25),
            application: ("com.google.Chrome", "Google Chrome"), website: "legacy.example",
            websiteSince: nil, calendar: calendar)

        // 6. Non-finite websiteSince drops website without corrupting total or app seconds.
        log.record(
            from: base.addingTimeInterval(25), to: base.addingTimeInterval(30),
            application: ("com.google.Chrome", "Google Chrome"), website: "nan.example",
            websiteSince: Date(timeIntervalSinceReferenceDate: .nan), calendar: calendar)

        let day = log.day(containing: base, calendar: calendar)
        XCTAssertEqual(day.total, 35, accuracy: 0.001)
        XCTAssertEqual(day.applications["com.google.Chrome"]?.seconds ?? 0, 35, accuracy: 0.001)
        XCTAssertEqual(day.websites["delayed.example"] ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(day.websites["mid.example"] ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(day.websites["earlier.example"] ?? 0, 5, accuracy: 0.001)
        XCTAssertNil(day.websites["at-end.example"])
        XCTAssertNil(day.websites["after-end.example"])
        XCTAssertEqual(day.websites["legacy.example"] ?? 0, 5, accuracy: 0.001)
        XCTAssertNil(day.websites["nan.example"])
    }

    func testWebsiteSinceSplitsAcrossMidnightAndOmitsEmptyWebsiteMap() throws {
        let midnight = dayDate(2026, 6, 16, hour: 0, in: calendar)

        // Case A: websiteSince before midnight (M-3 in [M-10, M+10]).
        var beforeMidnightLog = ScreenTimeLog()
        beforeMidnightLog.record(
            from: midnight.addingTimeInterval(-10), to: midnight.addingTimeInterval(10),
            application: ("com.google.Chrome", "Google Chrome"), website: "cross.example",
            websiteSince: midnight.addingTimeInterval(-3), calendar: calendar)
        let d1A = beforeMidnightLog.day(containing: midnight.addingTimeInterval(-1), calendar: calendar)
        let d2A = beforeMidnightLog.day(containing: midnight, calendar: calendar)
        XCTAssertEqual(d1A.total, 10, accuracy: 0.001)
        XCTAssertEqual(d1A.applications["com.google.Chrome"]?.seconds ?? 0, 10, accuracy: 0.001)
        XCTAssertEqual(d1A.websites["cross.example"] ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(d2A.total, 10, accuracy: 0.001)
        XCTAssertEqual(d2A.websites["cross.example"] ?? 0, 10, accuracy: 0.001)

        // Case B: websiteSince at exact midnight (M in [M-10, M+10]) -> Day 1 has no websiteSeconds key.
        var atMidnightLog = ScreenTimeLog()
        atMidnightLog.record(
            from: midnight.addingTimeInterval(-10), to: midnight.addingTimeInterval(10),
            application: ("com.google.Chrome", "Google Chrome"), website: "exact.example",
            websiteSince: midnight, calendar: calendar)
        let d1B = atMidnightLog.day(containing: midnight.addingTimeInterval(-1), calendar: calendar)
        let d2B = atMidnightLog.day(containing: midnight, calendar: calendar)
        XCTAssertEqual(d1B.total, 10, accuracy: 0.001)
        XCTAssertTrue(d1B.websites.isEmpty)
        XCTAssertEqual(d2B.total, 10, accuracy: 0.001)
        XCTAssertEqual(d2B.websites["exact.example"] ?? 0, 10, accuracy: 0.001)

        // Case C: websiteSince after midnight (M+4 in [M-10, M+10]) -> Day 1 has 0s website, Day 2 has 6s.
        var afterMidnightLog = ScreenTimeLog()
        afterMidnightLog.record(
            from: midnight.addingTimeInterval(-10), to: midnight.addingTimeInterval(10),
            application: ("com.google.Chrome", "Google Chrome"), website: "after.example",
            websiteSince: midnight.addingTimeInterval(4), calendar: calendar)
        let d1C = afterMidnightLog.day(containing: midnight.addingTimeInterval(-1), calendar: calendar)
        let d2C = afterMidnightLog.day(containing: midnight, calendar: calendar)
        XCTAssertEqual(d1C.total, 10, accuracy: 0.001)
        XCTAssertTrue(d1C.websites.isEmpty)
        XCTAssertEqual(d2C.total, 10, accuracy: 0.001)
        XCTAssertEqual(d2C.websites["after.example"] ?? 0, 6, accuracy: 0.001)

        // Case D: websiteSince >= end leaves websiteSeconds omitted from encoded JSON.
        var noSiteLog = ScreenTimeLog()
        noSiteLog.record(
            from: midnight, to: midnight.addingTimeInterval(10),
            application: nil, website: "ignored.example",
            websiteSince: midnight.addingTimeInterval(10), calendar: calendar)
        let encoded = String(decoding: try JSONEncoder().encode(noSiteLog), as: UTF8.self)
        XCTAssertFalse(encoded.contains("websiteSeconds"))
    }

    func testDecodingApplicationWithEmptyNameFallsBackToID() throws {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let data = Data(
            #"{"dayKeyFormat":"utcCalendarDay","days":[0,{"total":30,"applications":{"org.example.Blank":{"id":"org.example.Blank","name":"","seconds":30}}}]}"#
                .utf8)
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: data)
        let app = decoded.day(containing: start, calendar: calendar).applications["org.example.Blank"]
        XCTAssertEqual(app?.name, "org.example.Blank")
        XCTAssertEqual(app?.seconds, 30)
    }
}
