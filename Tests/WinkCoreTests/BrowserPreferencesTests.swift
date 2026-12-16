import Foundation
import XCTest

@testable import WinkCore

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
        XCTAssertNil(BrowserDomain.normalize("localhost"))
        XCTAssertNil(BrowserDomain.normalize("intranet"))
        XCTAssertNil(BrowserDomain.normalize("münich.example"))
        XCTAssertEqual(BrowserDomain.normalize("192.168.1.1"), "192.168.1.1")
        XCTAssertEqual(BrowserDomain.normalize("DOCS.Example.Org."), "docs.example.org")
        XCTAssertNil(BrowserDomain.normalize("-bad.example"))
        XCTAssertNil(BrowserDomain.normalize("bad-.example"))
        let maxLabel = String(repeating: "a", count: 63) + ".example"
        let overLabel = String(repeating: "a", count: 64) + ".example"
        XCTAssertEqual(BrowserDomain.normalize(maxLabel), maxLabel)
        XCTAssertNil(BrowserDomain.normalize(overLabel))
        let overLimit = (1...260).map { "site\($0).example.com" }
        XCTAssertEqual(BrowserDomain.list(overLimit).count, 250)

        let partial = try JSONDecoder().decode(
            BrowserPreferences.self, from: Data(#"{"blockedDomains":[" EXAMPLE.org. ","invalid"]}"#.utf8))
        XCTAssertFalse(partial.tracksDomains)
        XCTAssertFalse(partial.blocksDomains)
        XCTAssertEqual(partial.blockedDomains, ["example.org"])

        let corrupt = Data(
            #"{"browser":{"tracksDomains":"yes","blocksDomains":true,"blockedDomains":["EXAMPLE.org.",null,123,"sub.example.com","invalid"]}}"#
                .utf8)
        let recovered = try JSONDecoder().decode(AppSettings.self, from: corrupt)
        XCTAssertFalse(recovered.browser.tracksDomains)
        XCTAssertTrue(recovered.browser.blocksDomains)
        XCTAssertEqual(recovered.browser.blockedDomains, ["example.org", "sub.example.com"])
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

    func testDomainNormalizationEnforcesTotalLengthDotAndPunycodeBoundaries() {
        let label62 = String(repeating: "a", count: 62)
        let label63 = String(repeating: "b", count: 63)
        let maxDomain = "\(label62).\(label63).\(label63).\(label62)"
        let overDomain = "\(label63).\(label63).\(label63).\(label62)"
        XCTAssertEqual(maxDomain.utf8.count, 253)
        XCTAssertEqual(overDomain.utf8.count, 254)
        XCTAssertEqual(BrowserDomain.normalize(maxDomain), maxDomain)
        XCTAssertEqual(BrowserDomain.normalize(maxDomain + "."), maxDomain)
        XCTAssertNil(BrowserDomain.normalize(overDomain))
        XCTAssertNil(BrowserDomain.normalize(overDomain + "."))
        XCTAssertNil(BrowserDomain.normalize("example.com.."))
        XCTAssertNil(BrowserDomain.normalize(".example.com"))
        XCTAssertEqual(BrowserDomain.normalize("XN--MNCHEN-3YA.EXAMPLE."), "xn--mnchen-3ya.example")
    }
}
