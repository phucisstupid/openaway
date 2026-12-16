import Foundation
import XCTest

@testable import WinkCore

final class BreakWidgetSnapshotTests: XCTestCase {
    func testWidgetDoesNotKeepShowingAnExpiredCountdown() throws {
        let date = Date(timeIntervalSince1970: 100)
        let deadline = date.addingTimeInterval(20)
        let snapshot = BreakWidgetSnapshot(status: .resting, deadline: deadline)
        XCTAssertEqual(
            try JSONDecoder().decode(BreakWidgetSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
        XCTAssertEqual(snapshot.display(at: date), snapshot)
        XCTAssertEqual(snapshot.display(at: deadline).status, .unavailable)
        XCTAssertNil(snapshot.display(at: deadline).deadline)
        XCTAssertEqual(BreakWidgetSnapshot(status: .paused).display(at: deadline).status, .paused)
    }

    func testNonCountdownStatusesClearDeadlinesAndMissingCountdownFallsBack() throws {
        let now = Date(timeIntervalSince1970: 500)
        let future = now.addingTimeInterval(60)
        for status in [
            BreakWidgetSnapshot.Status.waiting, .completed, .paused, .stopped, .unavailable,
        ] {
            XCTAssertFalse(status.showsCountdown)
            let snapshot = BreakWidgetSnapshot(status: status, deadline: future)
            XCTAssertNil(snapshot.deadline)
            XCTAssertEqual(snapshot.display(at: now).status, status)
            XCTAssertNil(snapshot.display(at: now).deadline)

            let raw = Data(#"{"status":"\#(status.rawValue)","deadline":1000}"#.utf8)
            let decoded = try JSONDecoder().decode(BreakWidgetSnapshot.self, from: raw)
            XCTAssertEqual(decoded.status, status)
            XCTAssertNil(decoded.deadline)
        }
        for countdownStatus in [BreakWidgetSnapshot.Status.focusing, .preparing, .resting] {
            XCTAssertTrue(countdownStatus.showsCountdown)
            let missingDeadline = BreakWidgetSnapshot(status: countdownStatus, deadline: nil)
            XCTAssertEqual(missingDeadline.display(at: now).status, .unavailable)
            XCTAssertNil(missingDeadline.display(at: now).deadline)

            let active = BreakWidgetSnapshot(status: countdownStatus, deadline: now.addingTimeInterval(0.5))
            XCTAssertEqual(active.display(at: now).status, countdownStatus)
            XCTAssertEqual(active.display(at: now.addingTimeInterval(0.5)).status, .unavailable)
            XCTAssertNil(active.display(at: now.addingTimeInterval(0.5)).deadline)
        }
    }

    func testCountdownDeadlineStaysStableUntilTimerStateChanges() {
        let date = Date(timeIntervalSince1970: 100)
        var settings = AppSettings()
        settings.breakIntervalMinutes = 1
        settings.breakPresentation.holdUntilEnded = true
        var engine = BreakEngine(settings: settings, now: date)
        let focusDeadline = date.addingTimeInterval(60)
        XCTAssertEqual(engine.countdownDeadline, focusDeadline)
        _ = engine.tick(now: date.addingTimeInterval(5))
        XCTAssertEqual(engine.countdownDeadline, focusDeadline)
        _ = engine.pause(now: date.addingTimeInterval(10))
        XCTAssertNil(engine.countdownDeadline)
        _ = engine.resume(now: date.addingTimeInterval(20))
        XCTAssertEqual(engine.countdownDeadline, date.addingTimeInterval(70))
        _ = engine.startBreak(now: date.addingTimeInterval(30))
        XCTAssertEqual(engine.countdownDeadline, date.addingTimeInterval(50))
        _ = engine.tick(now: date.addingTimeInterval(50))
        XCTAssertTrue(engine.isHoldingCompletedBreak)
        XCTAssertNil(engine.countdownDeadline)
    }

    func testCorruptOrUnknownSnapshotJSONThrows() {
        let invalidPayloads = [
            "{}",
            #"{"status":"unknownFuture"}"#,
            #"{"status":"focusing","deadline":"bad"}"#,
            #"{"status":null}"#,
        ]
        for payload in invalidPayloads {
            XCTAssertThrowsError(
                try JSONDecoder().decode(BreakWidgetSnapshot.self, from: Data(payload.utf8)), payload)
        }
    }

    func testNonFiniteDeadlinesSanitizeAndDistinctCountdownDeadlinesAreNotEqual() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        for badInterval in [Double.nan, .infinity, -.infinity] {
            let badDate = Date(timeIntervalSinceReferenceDate: badInterval)
            let snapshot = BreakWidgetSnapshot(status: .focusing, deadline: badDate)
            XCTAssertNil(snapshot.deadline)
            XCTAssertEqual(snapshot.display(at: now), BreakWidgetSnapshot(status: .unavailable))
            let encoded = try JSONEncoder().encode(snapshot)
            XCTAssertEqual(try JSONDecoder().decode(BreakWidgetSnapshot.self, from: encoded), snapshot)
        }

        let first = BreakWidgetSnapshot(status: .focusing, deadline: now.addingTimeInterval(600))
        let snoozed = BreakWidgetSnapshot(status: .focusing, deadline: now.addingTimeInterval(900))
        XCTAssertNotEqual(first, snoozed)
        XCTAssertEqual(
            BreakWidgetSnapshot(status: .paused, deadline: now.addingTimeInterval(600)),
            BreakWidgetSnapshot(status: .paused, deadline: now.addingTimeInterval(900)))
    }
}
