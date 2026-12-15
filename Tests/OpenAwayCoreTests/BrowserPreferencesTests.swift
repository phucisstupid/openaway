import Foundation
import XCTest

@testable import OpenAwayCore

final class BrowserPreferencesTests: XCTestCase {
    func testSettingsOptInAndNormalizeDomainsWithoutURLs() throws {
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.browser.tracksDomains)
        XCTAssertFalse(legacy.browser.blocksDomains)
        var settings = legacy
        settings.browser.blocksDomains = true
        settings.browser.blockedDomains = [
            " EXAMPLE.COM. ", "example.com", "sub.example.com", "https://example.com", "example.com/private",
            "a..b", "-a.b", "example.com:123", "example.com?query", "a@b.com", "*.example.com",
        ]
        let loaded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(loaded.browser.blocksDomains)
        XCTAssertEqual(loaded.browser.blockedDomains, ["example.com", "sub.example.com"])
    }

    func testWebsiteSamplesPersistOnlyHostnamesAndRespectMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = Date(timeIntervalSince1970: 86_400)
        let oldDay = midnight.addingTimeInterval(-1)
        var log = ScreenTimeLog()
        log.record(
            from: oldDay, to: midnight.addingTimeInterval(2),
            application: nil, website: "example.com", calendar: calendar)
        log.record(
            from: midnight.addingTimeInterval(2), to: midnight.addingTimeInterval(3),
            application: nil, website: "example.com/path", calendar: calendar)
        let saved = try JSONEncoder().encode(log)
        let decoded = try JSONDecoder().decode(ScreenTimeLog.self, from: saved)
        XCTAssertEqual(decoded.day(containing: oldDay, calendar: calendar).websites, ["example.com": 1])
        XCTAssertEqual(decoded.day(containing: midnight, calendar: calendar).websites, ["example.com": 2])
        XCTAssertEqual(decoded.day(containing: midnight, calendar: calendar).total, 3)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("/path"))
    }
}
