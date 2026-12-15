import Foundation
import XCTest

@testable import OpenAwayCore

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
}
