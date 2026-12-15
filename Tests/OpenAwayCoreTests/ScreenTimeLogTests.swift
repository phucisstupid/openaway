import Foundation
import XCTest

@testable import OpenAwayCore

final class ScreenTimeLogTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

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
        XCTAssertTrue(log.prune(before: midnight))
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

    func testMultiDaySamplesSplitExactMidnightBoundariesAndPruneCutoff() throws {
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

        XCTAssertTrue(log.prune(before: day2))
        XCTAssertFalse(log.prune(before: day2))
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
}
