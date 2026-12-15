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
}
