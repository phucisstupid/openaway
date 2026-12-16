import Foundation
import XCTest

@testable import WinkCore

final class BreakEngineTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)
    private func time(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

    private func makeEngine() -> BreakEngine {
        var settings = AppSettings()
        settings.breakIntervalMinutes = 1
        settings.breakDurationSeconds = 20
        settings.longBreakEnabled = true
        settings.longBreakEvery = 2
        settings.longBreakDurationMinutes = 1
        return BreakEngine(settings: settings, now: origin)
    }

    private func finishedRecord(_ events: [EngineEvent], file: StaticString = #filePath, line: UInt = #line) throws
        -> BreakRecord
    {
        XCTAssertEqual(events.count, 1, file: file, line: line)
        guard case .breakFinished(let record) = events.first else {
            XCTFail("Expected a finished break record", file: file, line: line)
            throw NSError(domain: "BreakEngineTests", code: 1)
        }
        return record
    }

    func testInitialFocusUsesSettings() {
        let engine = makeEngine()
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.progress, 0)
        XCTAssertEqual(engine.currentBreakKind, .short)
    }

    func testCustomBreakHasItsOwnDurationAndDoesNotAdvanceRegularCadence() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        _ = engine.tick(now: time(20))
        XCTAssertEqual(
            engine.startCustomBreak(durationSeconds: 16, message: " Walk ", now: time(25)), [.breakStarted(.short)])
        XCTAssertEqual(engine.currentBreakMessage, "Walk")
        XCTAssertEqual(engine.remainingSeconds, 16)
        var settings = engine.settings
        settings.breakDurationSeconds = 90
        engine.updateSettings(settings, now: time(26))
        XCTAssertEqual(engine.remainingSeconds, 15)
        let record = try finishedRecord(engine.tick(now: time(41)))
        XCTAssertEqual(record.durationSeconds, 16)
        XCTAssertEqual(record.source, .custom)
        XCTAssertEqual(record.title, "Walk")
        XCTAssertTrue(record.completed)
        XCTAssertEqual(engine.currentBreakKind, .short)
        _ = engine.startNextBreak(now: time(42))
        _ = engine.tick(now: time(132))
        XCTAssertEqual(engine.currentBreakKind, .long)
    }

    func testPlannedBreakReplacesRegularBreakAndRespectsWarningGates() throws {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(60), deferRegularBreak: true), [])
        XCTAssertEqual(engine.phase, .focusing)
        var plan = PlannedBreak()
        plan.durationMinutes = 2
        plan.title = "Lunch"
        let occurrence = PlannedBreakOccurrence(plan: plan, date: time(100))
        XCTAssertEqual(engine.preparePlannedBreak(occurrence, now: time(102)), [.headsUp])
        XCTAssertEqual(engine.remainingSeconds, 5)
        XCTAssertEqual(engine.tick(now: time(106)), [])
        XCTAssertEqual(engine.tick(now: time(107), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.tick(now: time(111)), [.breakStarted(.short)])
        XCTAssertEqual(engine.remainingSeconds, 120)
        let record = try finishedRecord(engine.tick(now: time(231)))
        XCTAssertEqual(record.source, .planned)
        XCTAssertEqual(record.title, "Lunch")
        XCTAssertEqual(record.durationSeconds, 120)
        XCTAssertNil(engine.plannedBreak)
    }

    func testSnoozeTargetsDisplayedPlanBeforeWarningAndOnRepeat() {
        var engine = makeEngine()
        var plan = PlannedBreak()
        plan.title = "Lunch"
        let lunch = PlannedBreakOccurrence(plan: plan, date: time(45))
        XCTAssertEqual(engine.snooze(seconds: 300, now: time(10), upcomingPlan: lunch), [])
        XCTAssertEqual(engine.countdownDeadline, time(345))
        XCTAssertEqual(engine.plannedBreak, lunch)
        XCTAssertEqual(engine.tick(now: time(45)), [])
        XCTAssertEqual(engine.snooze(seconds: 60, now: time(50), upcomingPlan: lunch), [])
        XCTAssertEqual(engine.countdownDeadline, time(405))
        XCTAssertEqual(engine.tick(now: time(400)), [.headsUp])
        XCTAssertEqual(engine.snooze(seconds: 60, now: time(402)), [])
        XCTAssertEqual(engine.tick(now: time(460)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(465)), [.breakStarted(.short)])
        XCTAssertEqual(engine.currentBreakMessage, "Lunch")
        XCTAssertEqual(engine.remainingSeconds, 900)
        XCTAssertEqual(engine.completedBreaks, 0)
    }

    func testSnoozingActivePlanRestoresFullBreakAndOriginalOccurrence() throws {
        var engine = makeEngine()
        var plan = PlannedBreak()
        plan.title = "Lunch"
        let lunch = PlannedBreakOccurrence(plan: plan, date: origin)
        _ = engine.startPlannedBreak(lunch, now: origin)
        let partial = try finishedRecord(engine.snooze(minutes: 5, now: time(10)))
        XCTAssertEqual(partial.source, .planned)
        XCTAssertFalse(partial.completed)
        XCTAssertEqual(partial.durationSeconds, 10)
        XCTAssertEqual(engine.plannedBreak, lunch)
        XCTAssertEqual(engine.nextBreakDurationSeconds, 900)
        XCTAssertEqual(engine.tick(now: time(305)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(310), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.tick(now: time(315)), [.breakStarted(.short)])
        XCTAssertEqual(engine.remainingSeconds, 900)
        let record = try finishedRecord(engine.tick(now: time(1215)))
        XCTAssertTrue(record.completed)
        XCTAssertEqual(record.source, .planned)
        XCTAssertEqual(record.title, "Lunch")
        XCTAssertNil(engine.plannedBreak)
        XCTAssertNil(engine.snoozedDurationSeconds)
        XCTAssertEqual(engine.nextBreakDurationSeconds, 20)
    }

    func testSnoozedCustomAndLongBreaksKeepTheirTypeEvenAfterSettingsEdits() throws {
        var engine = makeEngine()
        _ = engine.startCustomBreak(durationSeconds: 75, message: "Stretch", now: origin)
        _ = engine.snooze(minutes: 1, now: time(10))
        XCTAssertEqual(engine.nextBreakDurationSeconds, 75)
        XCTAssertEqual(engine.startNextBreak(now: time(20)), [.breakStarted(.short)])
        XCTAssertEqual(engine.currentBreakMessage, "Stretch")
        XCTAssertEqual(engine.remainingSeconds, 75)
        let record = try finishedRecord(engine.tick(now: time(95)))
        XCTAssertEqual(record.source, .custom)
        _ = engine.startBreak(now: time(100), kind: .long)
        _ = engine.snooze(minutes: 1, now: time(110))
        var settings = engine.settings
        settings.longBreakDurationMinutes = 10
        engine.updateSettings(settings, now: time(115))
        XCTAssertEqual(engine.currentBreakKind, .long)
        XCTAssertEqual(engine.nextBreakDurationSeconds, 60)
        XCTAssertEqual(engine.tick(now: time(165)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(170)), [.breakStarted(.long)])
        XCTAssertEqual(engine.remainingSeconds, 60)
        _ = engine.skipBreak(now: time(171))
        XCTAssertNil(engine.snoozedDurationSeconds)
        XCTAssertEqual(engine.currentBreakKind, .short)
    }

    func testDeferredWarningReturnsToFocusInsteadOfWaitingAtZero() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(55)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(57), deferRegularBreak: true), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.tick(now: time(180), deferRegularBreak: true), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.tick(now: time(181)), [.headsUp])
        XCTAssertEqual(engine.remainingSeconds, 5)
    }

    func testHiddenWarningGetsFiveVisibleSecondsWithoutResettingFocus() {
        var engine = makeEngine()
        engine.restartWarning(now: time(10))
        XCTAssertEqual(engine.countdownDeadline, time(60))
        _ = engine.tick(now: time(55))
        _ = engine.tick(now: time(63), allowAutomaticBreak: false)
        engine.restartWarning(now: time(65))
        XCTAssertEqual(engine.remainingSeconds, 5)
        XCTAssertEqual(engine.tick(now: time(69.9)), [])
        XCTAssertEqual(engine.tick(now: time(70)), [.breakStarted(.short)])
        XCTAssertEqual(engine.completedBreaks, 0)
    }

    func testHoldingBreakRecordsCompletionExactlyOnce() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.holdUntilEnded = true
        engine.updateSettings(settings, now: origin)
        _ = engine.startBreak(now: origin)
        XCTAssertEqual(engine.tick(now: time(19)), [])
        XCTAssertEqual(engine.remainingSeconds, 1)
        XCTAssertEqual(engine.snooze(minutes: 5, now: time(20)), [])
        XCTAssertTrue(engine.isHoldingCompletedBreak)
        XCTAssertEqual(engine.completedBreaks, 0)
        let completed = try finishedRecord(engine.endHeldBreak(now: time(80)))
        XCTAssertTrue(completed.completed)
        XCTAssertEqual(completed.durationSeconds, 20)
        XCTAssertEqual(engine.endHeldBreak(now: time(81)), [])
        XCTAssertEqual(engine.completedBreaks, 1)
    }

    func testStrictBreakKeepsItsDeadlineWhenInterrupted() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        engine.updateSettings(settings, now: origin)
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.tick(now: time(55)), [.headsUp])
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.tick(now: time(60)), [.breakStarted(.short)])
        XCTAssertTrue(engine.isStrictBreak)

        XCTAssertEqual(engine.pause(now: time(61), reason: "System sleep", until: time(100)), [])
        XCTAssertEqual(engine.skipBreak(now: time(62)), [])
        XCTAssertEqual(engine.snooze(seconds: 60, now: time(63)), [])
        XCTAssertEqual(engine.resume(now: time(64), reset: true), [])
        XCTAssertEqual(engine.startBreak(now: time(65), kind: .long), [])
        XCTAssertEqual(engine.startNextBreak(now: time(66)), [])
        XCTAssertEqual(engine.startCustomBreak(durationSeconds: 5, message: nil, now: time(67)), [])
        let planned = PlannedBreakOccurrence(plan: PlannedBreak(), date: time(70))
        XCTAssertEqual(engine.preparePlannedBreak(planned, now: time(68)), [])
        XCTAssertEqual(engine.startPlannedBreak(planned, now: time(69)), [])
        engine.restartCycle(now: time(70))
        XCTAssertEqual(engine.endHeldBreak(now: time(71)), [])
        XCTAssertEqual(engine.phase, .resting)
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertNil(engine.pauseReason)
        XCTAssertNil(engine.plannedBreak)
        XCTAssertEqual(engine.countdownDeadline, time(80))

        XCTAssertEqual(engine.tick(now: time(79)), [])
        XCTAssertEqual(engine.remainingSeconds, 1)
        let finished = try finishedRecord(engine.tick(now: time(80)))
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.durationSeconds, 20)
        XCTAssertEqual(finished.kind, .short)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.tick(now: time(81)), [])
        XCTAssertEqual(engine.completedBreaks, 1)
    }

    func testStrictBreakKeepsItsStartSettingsAndCannotBeHeld() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        engine.updateSettings(settings, now: origin)
        _ = engine.startBreak(now: origin)

        settings.breakPresentation.strictLockoutEnabled = false
        settings.breakPresentation.holdUntilEnded = true
        settings.breakDurationSeconds = 5
        engine.updateSettings(settings, now: time(10))
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.countdownDeadline, time(20))
        XCTAssertEqual(engine.remainingSeconds, 10)
        let strict = try finishedRecord(engine.tick(now: time(20)))
        XCTAssertTrue(strict.completed)
        XCTAssertEqual(strict.durationSeconds, 20)
        XCTAssertFalse(engine.isHoldingCompletedBreak)
        XCTAssertFalse(engine.isStrictBreak)

        _ = engine.startBreak(now: time(21))
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.remainingSeconds, 5)
        XCTAssertEqual(engine.tick(now: time(26)), [])
        XCTAssertTrue(engine.isHoldingCompletedBreak)
    }

    func testStrictBreakContinuesAcrossSystemSleep() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        settings.breakPresentation.holdUntilEnded = true
        engine.updateSettings(settings, now: origin)
        _ = engine.startBreak(now: origin, kind: .long)
        XCTAssertEqual(engine.pause(now: time(15), reason: "System sleep"), [])
        XCTAssertEqual(engine.countdownDeadline, time(60))
        let record = try finishedRecord(engine.tick(now: time(3_600), allowAutomaticBreak: false))
        XCTAssertEqual(record.kind, .long)
        XCTAssertEqual(record.durationSeconds, 60)
        XCTAssertEqual(record.date, time(3_600))
        XCTAssertTrue(record.completed)
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
    }

    func testStrictSettingOnlyAppliesAtStartIncludingCustomAndPlannedBreaks() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        engine.updateSettings(settings, now: time(5))
        XCTAssertFalse(engine.isStrictBreak)
        let ordinary = try finishedRecord(engine.skipBreak(now: time(5)))
        XCTAssertFalse(ordinary.completed)

        XCTAssertEqual(
            engine.startCustomBreak(durationSeconds: 12, message: nil, now: time(6)), [.breakStarted(.short)])
        XCTAssertTrue(engine.isStrictBreak)
        let custom = try finishedRecord(engine.tick(now: time(18)))
        XCTAssertEqual(custom.source, .custom)
        XCTAssertFalse(engine.isStrictBreak)

        let planned = PlannedBreakOccurrence(plan: PlannedBreak(), date: time(19))
        XCTAssertEqual(engine.startPlannedBreak(planned, now: time(19)), [.breakStarted(.short)])
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.currentBreakSource, .planned)
    }

    func testRestartCycleOnlyAffectsAnActiveFocusTimer() {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        engine.restartCycle(now: time(1))
        XCTAssertEqual(engine.phase, .resting)
        _ = engine.tick(now: time(20))
        _ = engine.startBreak(now: time(21))
        _ = engine.tick(now: time(41))
        XCTAssertEqual(engine.currentBreakKind, .long)
        _ = engine.pause(now: time(42))
        engine.restartCycle(now: time(43))
        XCTAssertEqual(engine.phase, .paused)
        _ = engine.resume(now: time(44))
        engine.restartCycle(now: time(50))
        XCTAssertEqual(engine.currentBreakKind, .short)
        XCTAssertEqual(engine.remainingSeconds, 60)
    }

    func testHeadsUpIsEmittedOnlyOnceAndBreakStartsAtDeadline() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(54)), [])
        XCTAssertEqual(engine.tick(now: time(55)), [.headsUp])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.tick(now: time(59)), [])
        XCTAssertEqual(engine.tick(now: time(60)), [.breakStarted(.short)])
        XCTAssertEqual(engine.phase, .resting)
        XCTAssertEqual(engine.remainingSeconds, 20)
        XCTAssertEqual(engine.progress, 0)
    }

    func testLateHeadsUpAlwaysHasFiveVisibleSeconds() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(58.5)), [.headsUp])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 5)
        XCTAssertEqual(engine.tick(now: time(63.4)), [])
        XCTAssertEqual(engine.tick(now: time(63.5)), [.breakStarted(.short)])
    }

    func testDelayedCallbackUsesDeadlineAndStartsAFullVisibleBreak() throws {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(4_000)), [.headsUp])
        XCTAssertEqual(engine.remainingSeconds, 5)
        XCTAssertEqual(engine.tick(now: time(4_005)), [.breakStarted(.short)])
        XCTAssertEqual(engine.remainingSeconds, 20)
        let record = try finishedRecord(engine.tick(now: time(9_000)))
        XCTAssertTrue(record.completed)
        XCTAssertEqual(record.durationSeconds, 20)
        XCTAssertEqual(record.date, time(9_000))
        XCTAssertEqual(engine.completedBreaks, 1)
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.tick(now: time(9_000)), [])
    }

    func testCountdownUsesCeilingWithoutAccumulatingCallbackDrift() {
        var engine = makeEngine()
        _ = engine.tick(now: time(1.2))
        XCTAssertEqual(engine.remainingSeconds, 59)
        XCTAssertEqual(engine.progress, 0.02, accuracy: 0.00001)
        _ = engine.tick(now: time(42.8))
        XCTAssertEqual(engine.remainingSeconds, 18)
        XCTAssertEqual(engine.progress, 42.8 / 60, accuracy: 0.00001)
    }

    func testLongBreakFollowsCompletedShortBreaksAndResetsCycle() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: time(0))
        _ = engine.tick(now: time(20))
        XCTAssertEqual(engine.currentBreakKind, .short)
        _ = engine.startBreak(now: time(21))
        _ = engine.tick(now: time(41))
        XCTAssertEqual(engine.currentBreakKind, .long)
        XCTAssertEqual(engine.tick(now: time(96)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(101)), [.breakStarted(.long)])
        XCTAssertEqual(engine.remainingSeconds, 60)
        let record = try finishedRecord(engine.tick(now: time(161)))
        XCTAssertEqual(record.kind, .long)
        XCTAssertEqual(record.durationSeconds, 60)
        XCTAssertEqual(engine.completedBreaks, 3)
        XCTAssertEqual(engine.currentBreakKind, .short)
    }

    func testSkippedAndSnoozedBreaksDoNotAdvanceLongBreakCycle() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: time(0))
        let skipped = try finishedRecord(engine.skipBreak(now: time(7)))
        XCTAssertFalse(skipped.completed)
        XCTAssertEqual(skipped.durationSeconds, 7)
        _ = engine.startBreak(now: time(10))
        let snoozed = try finishedRecord(engine.snooze(minutes: 5, now: time(18)))
        XCTAssertFalse(snoozed.completed)
        XCTAssertEqual(snoozed.durationSeconds, 8)
        XCTAssertEqual(engine.remainingSeconds, 300)
        XCTAssertEqual(engine.completedBreaks, 0)
        XCTAssertEqual(engine.currentBreakKind, .short)
    }

    func testDisabledLongBreaksKeepSchedulingShortBreaks() {
        var engine = makeEngine()
        var settings = engine.settings
        settings.longBreakEnabled = false
        engine.updateSettings(settings, now: origin)
        for count in 0..<3 {
            _ = engine.startBreak(now: time(Double(count * 30)))
            _ = engine.tick(now: time(Double(count * 30 + 20)))
        }
        XCTAssertEqual(engine.completedBreaks, 3)
        XCTAssertEqual(engine.currentBreakKind, .short)
    }

    func testSkippingFocusDoesNotCreateARecord() {
        var engine = makeEngine()
        XCTAssertEqual(engine.skipBreak(now: time(35)), [])
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.snooze(minutes: 5, now: time(40)), [])
        XCTAssertEqual(engine.remainingSeconds, 355)
        XCTAssertEqual(engine.completedBreaks, 0)
    }

    func testSnoozeInputCannotOverflowOrCreateNegativeCountdown() {
        var engine = makeEngine()
        _ = engine.snooze(minutes: Int.max, now: origin)
        XCTAssertEqual(engine.remainingSeconds, 10_860)
        _ = engine.snooze(minutes: Int.min, now: origin)
        XCTAssertEqual(engine.remainingSeconds, 10_920)
    }

    func testFocusSnoozeAddsTimeInsteadOfAdvancingTheBreak() {
        var engine = BreakEngine(now: origin)
        _ = engine.tick(now: time(60))
        XCTAssertEqual(engine.remainingSeconds, 19 * 60)
        XCTAssertEqual(engine.snooze(minutes: 5, now: time(60)), [])
        XCTAssertEqual(engine.remainingSeconds, 24 * 60)
        XCTAssertEqual(engine.progress, 60.0 / (25 * 60), accuracy: 0.00001)
        XCTAssertEqual(engine.tick(now: time(25 * 60 - 5)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(25 * 60)), [.breakStarted(.short)])
    }

    func testSnoozingPausedFocusExtendsFrozenTimeWithoutResuming() {
        var engine = makeEngine()
        _ = engine.pause(now: time(10), reason: "Meeting")
        XCTAssertEqual(engine.snooze(minutes: 5, now: time(100)), [])
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.pauseReason, "Meeting")
        XCTAssertEqual(engine.remainingSeconds, 350)
        _ = engine.resume(now: time(200))
        XCTAssertEqual(engine.remainingSeconds, 350)
        XCTAssertEqual(engine.tick(now: time(545)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(550)), [.breakStarted(.short)])
    }

    func testSnoozingPreparingFocusRearmsHeadsUpAtDelayedDeadline() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(55)), [.headsUp])
        XCTAssertEqual(engine.snooze(minutes: 5, now: time(55)), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 305)
        XCTAssertEqual(engine.tick(now: time(354)), [])
        XCTAssertEqual(engine.tick(now: time(355)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(360)), [.breakStarted(.short)])
    }

    func testSnoozingPausedRestRecordsOnlyActiveRestAndSchedulesDelay() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        _ = engine.pause(now: time(7))
        let record = try finishedRecord(engine.snooze(minutes: 5, now: time(100)))
        XCTAssertFalse(record.completed)
        XCTAssertEqual(record.durationSeconds, 7)
        XCTAssertEqual(engine.completedBreaks, 0)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 300)
        XCTAssertNil(engine.pauseReason)
        XCTAssertEqual(engine.tick(now: time(395)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(400)), [.breakStarted(.short)])
    }

    func testPauseFreezesFocusAndRepeatedPauseOnlyChangesReason() {
        var engine = makeEngine()
        XCTAssertEqual(engine.pause(now: time(15), reason: "Idle"), [])
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.remainingSeconds, 45)
        _ = engine.tick(now: time(300))
        _ = engine.pause(now: time(350), reason: "Meeting")
        XCTAssertEqual(engine.remainingSeconds, 45)
        XCTAssertEqual(engine.pauseReason, "Meeting")
        _ = engine.resume(now: time(400))
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertNil(engine.pauseReason)
        _ = engine.tick(now: time(410))
        XCTAssertEqual(engine.remainingSeconds, 35)
    }

    func testPreparingPauseRetainsHeadsUpWithoutRepeatingIt() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(55)), [.headsUp])
        _ = engine.pause(now: time(57))
        XCTAssertEqual(engine.resume(now: time(100)), [])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 3)
        XCTAssertEqual(engine.tick(now: time(103)), [.breakStarted(.short)])
    }

    func testTimedPauseResumesAtItsDeadlineEvenWhenTickArrivesLate() {
        var engine = makeEngine()
        _ = engine.pause(now: time(10), until: time(100))
        XCTAssertEqual(engine.tick(now: time(99)), [])
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.tick(now: time(110)), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 40)
        XCTAssertEqual(engine.tick(now: time(145)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(150)), [.breakStarted(.short)])
    }

    func testChangingPauseToIndefiniteClearsAutomaticResume() {
        var engine = makeEngine()
        _ = engine.pause(now: time(10), until: time(100))
        _ = engine.pause(now: time(50), reason: "Sleeping")
        _ = engine.tick(now: time(1_000))
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.remainingSeconds, 50)
    }

    func testPauseDuringBreakExcludesPausedTimeFromHistory() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        _ = engine.pause(now: time(5))
        _ = engine.resume(now: time(500))
        let record = try finishedRecord(engine.skipBreak(now: time(503)))
        XCTAssertEqual(record.durationSeconds, 8)
        XCTAssertFalse(record.completed)
        XCTAssertEqual(engine.completedBreaks, 0)
    }

    func testPausedBreakCanCompleteAfterTimedResume() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        _ = engine.pause(now: time(5), until: time(100))
        let record = try finishedRecord(engine.tick(now: time(120)))
        XCTAssertTrue(record.completed)
        XCTAssertEqual(record.durationSeconds, 20)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
    }

    func testIdleResetRestartsFocusAndRecordsInterruptedRest() throws {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        _ = engine.pause(now: time(6))
        let record = try finishedRecord(engine.resume(now: time(100), reset: true))
        XCTAssertFalse(record.completed)
        XCTAssertEqual(record.durationSeconds, 6)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.completedBreaks, 0)
    }

    func testManualStartIsIdempotentDuringRestAndResumesPausedRest() {
        var engine = makeEngine()
        XCTAssertEqual(engine.startBreak(now: origin), [.breakStarted(.short)])
        XCTAssertEqual(engine.startBreak(now: time(5)), [])
        XCTAssertEqual(engine.remainingSeconds, 15)
        _ = engine.pause(now: time(8))
        XCTAssertEqual(engine.startBreak(now: time(100)), [])
        XCTAssertEqual(engine.phase, .resting)
        XCTAssertEqual(engine.remainingSeconds, 12)
    }

    func testScheduleEditsPreserveElapsedFocusAndApplyOnNextTick() {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakIntervalMinutes = 2
        engine.updateSettings(settings, now: time(30))
        XCTAssertEqual(engine.remainingSeconds, 90)
        XCTAssertEqual(engine.progress, 0.25)
        settings.breakIntervalMinutes = 1
        engine.updateSettings(settings, now: time(65))
        XCTAssertEqual(engine.remainingSeconds, 0)
        XCTAssertEqual(engine.tick(now: time(65)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(70)), [.breakStarted(.short)])
    }

    func testUnrelatedSettingsDoNotReplaceSnooze() {
        var engine = makeEngine()
        _ = engine.snooze(minutes: 5, now: origin)
        var settings = engine.settings
        settings.breakTheme = "blurImage"
        engine.updateSettings(settings, now: time(30))
        XCTAssertEqual(engine.remainingSeconds, 330)
    }

    func testExtendingIntervalAfterHeadsUpRearmsWarningAtNewDeadline() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(55)), [.headsUp])
        var settings = engine.settings
        settings.breakIntervalMinutes = 2
        engine.updateSettings(settings, now: time(55))
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 65)
        XCTAssertEqual(engine.tick(now: time(115)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(120)), [.breakStarted(.short)])
    }

    func testEditingPausedPreparingTimerRearmsWarningAfterResume() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55))
        _ = engine.pause(now: time(55))
        var settings = engine.settings
        settings.breakIntervalMinutes = 2
        engine.updateSettings(settings, now: time(100))
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.remainingSeconds, 65)
        XCTAssertEqual(engine.resume(now: time(200)), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.tick(now: time(260)), [.headsUp])
    }

    func testUnrelatedSettingsDoNotRestartTheHeadsUpCountdown() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(55)), [.headsUp])
        var settings = engine.settings
        settings.breakTheme = "blur"
        engine.updateSettings(settings, now: time(57))
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 3)
        XCTAssertEqual(engine.tick(now: time(60)), [.breakStarted(.short)])
    }

    func testDueBreakWaitsForActivityGateWithoutRepeatingHeadsUp() throws {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(55), allowAutomaticBreak: false), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(60), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 0)
        XCTAssertEqual(engine.progress, 1)
        XCTAssertEqual(engine.tick(now: time(3_600), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 0)
        XCTAssertEqual(engine.completedBreaks, 0)
        XCTAssertEqual(engine.tick(now: time(3_605), allowAutomaticBreak: true), [.breakStarted(.short)])
        XCTAssertEqual(engine.remainingSeconds, 20)
        XCTAssertEqual(engine.progress, 0)
        let record = try finishedRecord(engine.tick(now: time(3_625), allowAutomaticBreak: false))
        XCTAssertTrue(record.completed)
        XCTAssertEqual(record.durationSeconds, 20)
    }

    func testActivityGateDoesNotEndTheHeadsUpEarly() {
        var engine = makeEngine()
        XCTAssertEqual(engine.tick(now: time(55), allowAutomaticBreak: false), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(57), allowAutomaticBreak: true), [])
        XCTAssertEqual(engine.remainingSeconds, 3)
        XCTAssertEqual(engine.tick(now: time(60), allowAutomaticBreak: true), [.breakStarted(.short)])
    }

    func testManualBreakStartsImmediatelyWhileWaitingForActivity() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55), allowAutomaticBreak: false)
        _ = engine.tick(now: time(60), allowAutomaticBreak: false)
        XCTAssertEqual(engine.startBreak(now: time(61), kind: .long), [.breakStarted(.long)])
        XCTAssertEqual(engine.phase, .resting)
        XCTAssertEqual(engine.remainingSeconds, 60)
    }

    func testResumingDueBreakHonorsActivityGate() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55))
        _ = engine.tick(now: time(60), allowAutomaticBreak: false)
        _ = engine.pause(now: time(61), reason: "Meeting")
        XCTAssertEqual(engine.resume(now: time(100), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 0)
        XCTAssertEqual(engine.tick(now: time(105)), [.breakStarted(.short)])
    }

    func testTimedResumeOfDueBreakHonorsActivityGate() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55))
        _ = engine.tick(now: time(60), allowAutomaticBreak: false)
        _ = engine.pause(now: time(61), until: time(100))
        XCTAssertEqual(engine.tick(now: time(120), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 0)
        XCTAssertEqual(engine.tick(now: time(125)), [.breakStarted(.short)])
        XCTAssertEqual(engine.remainingSeconds, 20)
    }

    func testLateTimedResumeProvidesFullHeadsUpBeforeWaiting() {
        var engine = makeEngine()
        _ = engine.pause(now: time(50), until: time(100))
        XCTAssertEqual(engine.tick(now: time(300), allowAutomaticBreak: false), [.headsUp])
        XCTAssertEqual(engine.remainingSeconds, 5)
        XCTAssertEqual(engine.tick(now: time(305), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.tick(now: time(310)), [.breakStarted(.short)])
    }

    func testSnoozingWaitingBreakSchedulesNewCountdownWithoutRecordingRest() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55))
        _ = engine.tick(now: time(60), allowAutomaticBreak: false)
        XCTAssertEqual(engine.snooze(minutes: 5, now: time(600)), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 300)
        XCTAssertEqual(engine.completedBreaks, 0)
        XCTAssertEqual(engine.tick(now: time(895)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(900)), [.breakStarted(.short)])
    }

    func testSkippingWaitingBreakStartsFreshFocusWithoutRecordingRest() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55))
        _ = engine.tick(now: time(60), allowAutomaticBreak: false)
        XCTAssertEqual(engine.skipBreak(now: time(600)), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.completedBreaks, 0)
        XCTAssertEqual(engine.tick(now: time(655)), [.headsUp])
    }

    func testResettingPausedWaitingBreakStartsFreshFocus() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55))
        _ = engine.tick(now: time(60), allowAutomaticBreak: false)
        _ = engine.pause(now: time(61))
        XCTAssertEqual(engine.resume(now: time(600), reset: true, allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.completedBreaks, 0)
    }

    func testSettingsChangesWhileWaitingPreserveOrRescheduleDueBreak() {
        var engine = makeEngine()
        _ = engine.tick(now: time(55))
        _ = engine.tick(now: time(60), allowAutomaticBreak: false)
        var settings = engine.settings
        settings.breakTheme = "blur"
        engine.updateSettings(settings, now: time(600))
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 0)
        XCTAssertEqual(engine.tick(now: time(600), allowAutomaticBreak: false), [])
        settings.breakIntervalMinutes = 2
        engine.updateSettings(settings, now: time(601))
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.tick(now: time(656)), [.headsUp])
        XCTAssertEqual(engine.tick(now: time(661), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.tick(now: time(666)), [.breakStarted(.short)])
    }

    func testEditingPausedDurationPreservesActiveElapsedTime() {
        var engine = makeEngine()
        _ = engine.startBreak(now: origin)
        _ = engine.pause(now: time(5))
        var settings = engine.settings
        settings.breakDurationSeconds = 30
        engine.updateSettings(settings, now: time(100))
        XCTAssertEqual(engine.remainingSeconds, 25)
        _ = engine.resume(now: time(200))
        _ = engine.tick(now: time(210))
        XCTAssertEqual(engine.remainingSeconds, 15)
    }

    func testClockMovingBackwardsCannotProduceInvalidProgress() {
        var engine = makeEngine()
        _ = engine.tick(now: time(-100))
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.progress, 0)
    }

    func testEditingIntervalPreservesActiveFocusSnoozeExtension() {
        var engine = makeEngine()
        _ = engine.tick(now: time(20))
        XCTAssertEqual(engine.remainingSeconds, 40)
        _ = engine.snooze(minutes: 1, now: time(20))
        XCTAssertEqual(engine.remainingSeconds, 100)
        var settings = engine.settings
        settings.breakIntervalMinutes = 2
        engine.updateSettings(settings, now: time(20))
        XCTAssertEqual(engine.remainingSeconds, 160)
        settings.breakIntervalMinutes = 1
        engine.updateSettings(settings, now: time(20))
        XCTAssertEqual(engine.remainingSeconds, 100)
    }

    func testPartialBreakDurationHandlesFractionalTimestampPrecision() throws {
        let fractionalOrigin = Date(timeIntervalSince1970: 1_765_800_000.3)
        var engine = BreakEngine(settings: makeEngine().settings, now: fractionalOrigin)
        _ = engine.startBreak(now: fractionalOrigin)
        let skipped = try finishedRecord(engine.skipBreak(now: fractionalOrigin.addingTimeInterval(5.0)))
        XCTAssertEqual(skipped.durationSeconds, 5)
    }

    func testBreakRecordDecodesPartialAndOutOfRangeLegacyData() throws {
        let data = Data(#"{"date":0,"durationSeconds":-12,"kind":"unexpected","source":"unknown"}"#.utf8)
        let record = try JSONDecoder().decode(BreakRecord.self, from: data)
        XCTAssertEqual(record.date, Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(record.durationSeconds, 0)
        XCTAssertEqual(record.kind, .short)
        XCTAssertFalse(record.completed)
        XCTAssertNil(record.source)
        XCTAssertNil(record.title)
    }

    func testMultiDayTimedPausePreservesRemainingTimeAcrossRollovers() throws {
        var engine = makeEngine()
        _ = engine.tick(now: time(15))
        XCTAssertEqual(engine.remainingSeconds, 45)

        let threeDays: TimeInterval = 3 * 86_400
        let resumeDeadline = time(15 + threeDays)
        _ = engine.pause(now: time(15), reason: "Away", until: resumeDeadline)
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.tick(now: time(15 + 86_400)), [])
        XCTAssertEqual(engine.tick(now: time(15 + 2 * 86_400)), [])
        XCTAssertEqual(engine.tick(now: resumeDeadline.addingTimeInterval(-1)), [])
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.remainingSeconds, 45)

        // Callback arrives 10 seconds late after a 3-day timed pause: resumes at promised deadline.
        XCTAssertEqual(engine.tick(now: resumeDeadline.addingTimeInterval(10), allowAutomaticBreak: false), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 35)

        // Multi-day timed pause during active rest preserves active rest time too.
        _ = engine.startBreak(now: resumeDeadline.addingTimeInterval(10))
        _ = engine.tick(now: resumeDeadline.addingTimeInterval(15))
        XCTAssertEqual(engine.remainingSeconds, 15)
        let restResume = resumeDeadline.addingTimeInterval(15 + threeDays)
        _ = engine.pause(now: resumeDeadline.addingTimeInterval(15), reason: "Multi-day", until: restResume)
        XCTAssertEqual(engine.tick(now: restResume.addingTimeInterval(-5)), [])
        XCTAssertEqual(engine.phase, .paused)
        let finished = try finishedRecord(engine.tick(now: restResume.addingTimeInterval(15)))
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.durationSeconds, 20)
    }

    func testStrictLockoutResistsSleepLockRecordingAndSettingsRacesUntilDeadline() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        engine.updateSettings(settings, now: origin)

        // Strict preference enabled while paused does not lock out pause/resume before break starts.
        _ = engine.pause(now: time(10), reason: "Screen locked")
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.resume(now: time(20)), [])
        XCTAssertEqual(engine.phase, .focusing)

        XCTAssertEqual(engine.startBreak(now: time(20)), [.breakStarted(.short)])
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.countdownDeadline, time(40))

        // Sleep, screen lock, and recording interrupts cannot pause or alter a running strict break.
        XCTAssertEqual(engine.pause(now: time(25), reason: "System sleep"), [])
        XCTAssertEqual(engine.pause(now: time(26), reason: "Screen locked"), [])
        XCTAssertEqual(engine.pause(now: time(27), reason: "Recording or sharing screen"), [])
        settings.breakPresentation.strictLockoutEnabled = false
        settings.breakDurationSeconds = 5
        engine.updateSettings(settings, now: time(28))
        XCTAssertEqual(engine.tick(now: time(30)), [])
        XCTAssertEqual(engine.remainingSeconds, 10)
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertNil(engine.pauseReason)

        // After prolonged sleep past deadline, first tick completes strict break, after which pause works again.
        let finished = try finishedRecord(engine.tick(now: time(300), allowAutomaticBreak: false))
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.durationSeconds, 20)
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.pause(now: time(300), reason: "Recording or sharing screen"), [])
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertEqual(engine.pauseReason, "Recording or sharing screen")
    }

    func testShorteningIntervalMidWarningPreservesRemainingHeadsUp() {
        var settings = makeEngine().settings
        settings.breakIntervalMinutes = 2
        var active = BreakEngine(settings: settings, now: origin)
        XCTAssertEqual(active.tick(now: time(115)), [.headsUp])
        XCTAssertEqual(active.phase, .preparing)
        var paused = active
        _ = paused.pause(now: time(116))

        settings.breakIntervalMinutes = 1
        active.updateSettings(settings, now: time(116))
        XCTAssertEqual(active.phase, .preparing)
        XCTAssertEqual(active.remainingSeconds, 4)

        // Extending after shortening mid-warning preserves elapsed focus (117s) and re-arms the warning.
        var extended = active
        var extendedSettings = settings
        extendedSettings.breakIntervalMinutes = 3
        extended.updateSettings(extendedSettings, now: time(117))
        XCTAssertEqual(extended.phase, .focusing)
        XCTAssertEqual(extended.remainingSeconds, 63)
        XCTAssertEqual(extended.tick(now: time(175)), [.headsUp])
        XCTAssertEqual(extended.tick(now: time(180)), [.breakStarted(.short)])

        XCTAssertEqual(active.tick(now: time(119)), [])
        XCTAssertEqual(active.remainingSeconds, 1)
        XCTAssertEqual(active.tick(now: time(120)), [.breakStarted(.short)])

        paused.updateSettings(settings, now: time(130))
        XCTAssertEqual(paused.phase, .paused)
        XCTAssertEqual(paused.remainingSeconds, 4)
        XCTAssertEqual(paused.resume(now: time(200)), [])
        XCTAssertEqual(paused.phase, .preparing)
        XCTAssertEqual(paused.remainingSeconds, 4)
        XCTAssertEqual(paused.tick(now: time(203)), [])
        XCTAssertEqual(paused.remainingSeconds, 1)
        XCTAssertEqual(paused.tick(now: time(204)), [.breakStarted(.short)])
    }

    func testShorteningRestPreservesElapsedTimeAcrossPauseRestoreAndSkip() throws {
        var base = makeEngine().settings
        base.longBreakDurationMinutes = 2
        let scenarios: [(kind: BreakKind, elapsed: Int, original: Int)] = [(.short, 15, 20), (.long, 90, 120)]

        for scenario in scenarios {
            var shortened = base
            if scenario.kind == .short {
                shortened.breakDurationSeconds = 5
            } else {
                shortened.longBreakDurationMinutes = 1
            }

            var started = BreakEngine(settings: base, now: origin)
            _ = started.startBreak(now: origin, kind: scenario.kind)
            let elapsedTime = time(Double(scenario.elapsed))

            var active = started
            active.updateSettings(shortened, now: elapsedTime)
            XCTAssertEqual(active.remainingSeconds, 0)

            var activeCompleted = active
            let completed = try finishedRecord(activeCompleted.tick(now: elapsedTime))
            XCTAssertTrue(completed.completed)
            XCTAssertEqual(completed.kind, scenario.kind)
            XCTAssertEqual(completed.durationSeconds, scenario.elapsed)

            var activeSkipped = active
            let skipped = try finishedRecord(activeSkipped.skipBreak(now: elapsedTime))
            XCTAssertFalse(skipped.completed)
            XCTAssertEqual(skipped.kind, scenario.kind)
            XCTAssertEqual(skipped.durationSeconds, scenario.elapsed)

            var activeRestored = active
            activeRestored.updateSettings(base, now: elapsedTime)
            XCTAssertEqual(activeRestored.remainingSeconds, scenario.original - scenario.elapsed)
            let activeRestoredRecord = try finishedRecord(activeRestored.tick(now: time(Double(scenario.original))))
            XCTAssertTrue(activeRestoredRecord.completed)
            XCTAssertEqual(activeRestoredRecord.durationSeconds, scenario.original)

            var paused = started
            _ = paused.pause(now: elapsedTime)
            paused.updateSettings(shortened, now: time(Double(scenario.elapsed + 5)))
            XCTAssertEqual(paused.phase, .paused)
            XCTAssertEqual(paused.remainingSeconds, 0)

            var pausedResumed = paused
            let resumedRecord = try finishedRecord(pausedResumed.resume(now: time(Double(scenario.elapsed + 15))))
            XCTAssertTrue(resumedRecord.completed)
            XCTAssertEqual(resumedRecord.kind, scenario.kind)
            XCTAssertEqual(resumedRecord.durationSeconds, scenario.elapsed)

            var pausedRestored = paused
            pausedRestored.updateSettings(base, now: time(Double(scenario.elapsed + 10)))
            XCTAssertEqual(pausedRestored.remainingSeconds, scenario.original - scenario.elapsed)
            XCTAssertEqual(pausedRestored.resume(now: time(Double(scenario.elapsed + 15))), [])
            XCTAssertEqual(pausedRestored.phase, .resting)
            XCTAssertEqual(pausedRestored.remainingSeconds, scenario.original - scenario.elapsed)
            let restoredRecord = try finishedRecord(pausedRestored.tick(now: time(Double(scenario.original + 15))))
            XCTAssertTrue(restoredRecord.completed)
            XCTAssertEqual(restoredRecord.kind, scenario.kind)
            XCTAssertEqual(restoredRecord.durationSeconds, scenario.original)
        }
    }

    func testStrictBreakRollbackUsesElapsedTimeWithoutExtendingOrUndoingCorrection() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        engine.updateSettings(settings, now: origin)
        _ = engine.startBreak(now: origin)
        XCTAssertEqual(engine.countdownDeadline, time(20))

        // Routine sub-second drift does not churn the published deadline.
        XCTAssertEqual(engine.tick(now: time(1), strictElapsed: 1.005), [])
        XCTAssertEqual(engine.countdownDeadline, time(20))
        XCTAssertEqual(engine.remainingSeconds, 19)

        XCTAssertEqual(engine.tick(now: time(10), strictElapsed: 10), [])
        XCTAssertEqual(engine.remainingSeconds, 10)
        XCTAssertEqual(engine.progress, 0.5, accuracy: 0.00001)

        // A -3600s wall-clock rollback rebases the deadline and keeps elapsed progress.
        let rolledBack = time(10 - 3_600)
        let expectedEnd = rolledBack.addingTimeInterval(10)
        XCTAssertEqual(engine.tick(now: rolledBack, strictElapsed: 10), [])
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.remainingSeconds, 10)
        XCTAssertEqual(engine.progress, 0.5, accuracy: 0.00001)
        XCTAssertEqual(engine.countdownDeadline, expectedEnd)

        // Settings edits during a rolled-back strict break preserve elapsed progress.
        settings.breakDurationSeconds = 5
        settings.breakPresentation.strictLockoutEnabled = false
        engine.updateSettings(settings, now: rolledBack)
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.remainingSeconds, 10)
        XCTAssertEqual(engine.progress, 0.5, accuracy: 0.00001)
        XCTAssertEqual(engine.countdownDeadline, expectedEnd)

        // A subsequent regular tick without strictElapsed cannot undo the correction.
        XCTAssertEqual(engine.tick(now: rolledBack.addingTimeInterval(1)), [])
        XCTAssertEqual(engine.remainingSeconds, 9)
        XCTAssertEqual(engine.countdownDeadline, expectedEnd)

        // Reaching full elapsed time finishes once at the corrected wall date and starts focus there.
        let finishAt = rolledBack.addingTimeInterval(-60)
        let finished = try finishedRecord(engine.tick(now: finishAt, strictElapsed: 20))
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.durationSeconds, 20)
        XCTAssertEqual(finished.date, finishAt)
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 60)
        XCTAssertEqual(engine.countdownDeadline, finishAt.addingTimeInterval(60))
        XCTAssertEqual(engine.tick(now: finishAt.addingTimeInterval(1)), [])
        XCTAssertEqual(engine.completedBreaks, 1)
        XCTAssertEqual(engine.remainingSeconds, 59)
    }

    func testStrictAndRegularBreakRollbackPreserveRemainingTimeWithoutFreezing() throws {
        var strict = makeEngine()
        var settings = strict.settings
        settings.breakPresentation.strictLockoutEnabled = true
        strict.updateSettings(settings, now: origin)
        _ = strict.startBreak(now: origin)
        XCTAssertEqual(strict.tick(now: time(10)), [])
        XCTAssertEqual(strict.tick(now: time(-3_590)), [])
        XCTAssertEqual(strict.remainingSeconds, 10)
        XCTAssertEqual(strict.countdownDeadline, time(-3_580))
        let finished = try finishedRecord(strict.tick(now: time(-3_580)))
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.durationSeconds, 20)
        XCTAssertEqual(finished.date, time(-3_580))

        var regular = makeEngine()
        _ = regular.startBreak(now: origin)
        XCTAssertEqual(regular.tick(now: time(10)), [])
        XCTAssertEqual(regular.tick(now: time(-100)), [])
        XCTAssertEqual(regular.remainingSeconds, 10)
        XCTAssertEqual(regular.countdownDeadline, time(-90))
        XCTAssertEqual(regular.progress, 0.5, accuracy: 0.00001)
        let regularFinished = try finishedRecord(regular.tick(now: time(-90)))
        XCTAssertTrue(regularFinished.completed)
        XCTAssertEqual(regularFinished.durationSeconds, 20)
        XCTAssertEqual(regularFinished.date, time(-90))
    }

    func testStrictBreakForwardWallJumpUsesContinuousElapsed() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        engine.updateSettings(settings, now: origin)
        _ = engine.startBreak(now: origin)

        // A +3601s wall-clock jump after 1s elapsed must not end the strict break early.
        let jumped = time(3_601)
        let expectedEnd = jumped.addingTimeInterval(19)
        XCTAssertEqual(engine.tick(now: jumped, strictElapsed: 1), [])
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.phase, .resting)
        XCTAssertEqual(engine.remainingSeconds, 19)
        XCTAssertEqual(engine.progress, 0.05, accuracy: 0.00001)
        XCTAssertEqual(engine.countdownDeadline, expectedEnd)

        // Settings edits with continuous elapsed preserve remaining time even across another jump.
        settings.breakDurationSeconds = 5
        settings.breakPresentation.strictLockoutEnabled = false
        let editedAt = jumped.addingTimeInterval(600)
        engine.updateSettings(settings, now: editedAt, strictElapsed: 1)
        let editedEnd = editedAt.addingTimeInterval(19)
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.remainingSeconds, 19)
        XCTAssertEqual(engine.progress, 0.05, accuracy: 0.00001)
        XCTAssertEqual(engine.countdownDeadline, editedEnd)

        // Sub-second forward drift past the displayed deadline cannot end early or leave an expired deadline.
        let slightDrift = editedEnd.addingTimeInterval(0.125)
        XCTAssertEqual(engine.tick(now: slightDrift, strictElapsed: 19.75), [])
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.remainingSeconds, 1)
        XCTAssertEqual(engine.countdownDeadline, slightDrift.addingTimeInterval(0.25))

        // Reaching 20s elapsed completes the strict break once at the observed wall date.
        let finishAt = slightDrift.addingTimeInterval(0.25)
        let finished = try finishedRecord(engine.tick(now: finishAt, strictElapsed: 20))
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.durationSeconds, 20)
        XCTAssertEqual(finished.date, finishAt)
        XCTAssertFalse(engine.isStrictBreak)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.countdownDeadline, finishAt.addingTimeInterval(60))
        XCTAssertEqual(engine.tick(now: finishAt.addingTimeInterval(1)), [])
        XCTAssertEqual(engine.completedBreaks, 1)
    }

    func testStrictBreakSettingsFallbackCannotPoisonAuthoritativeElapsed() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.strictLockoutEnabled = true
        engine.updateSettings(settings, now: origin)
        _ = engine.startBreak(now: origin)

        // A settings edit without strictElapsed after a forward wall jump must not poison elapsed time.
        let jumped = time(3_601)
        settings.breakDurationSeconds = 5
        engine.updateSettings(settings, now: jumped)
        XCTAssertEqual(engine.tick(now: jumped, strictElapsed: 1), [])
        XCTAssertTrue(engine.isStrictBreak)
        XCTAssertEqual(engine.phase, .resting)
        XCTAssertEqual(engine.remainingSeconds, 19)
        XCTAssertEqual(engine.progress, 0.05, accuracy: 0.00001)
        XCTAssertEqual(engine.countdownDeadline, jumped.addingTimeInterval(19))

        let finished = try finishedRecord(engine.tick(now: jumped.addingTimeInterval(19), strictElapsed: 20))
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.durationSeconds, 20)
        XCTAssertEqual(finished.date, jumped.addingTimeInterval(19))
    }

    func testPreparePlannedBreakBeyondHeadsUpPreservesCountdownPauseAndSnooze() {
        var engine = makeEngine()
        var plan = PlannedBreak()
        plan.durationMinutes = 5
        plan.title = "Standup"
        let occurrence = PlannedBreakOccurrence(plan: plan, date: time(10))
        XCTAssertEqual(engine.preparePlannedBreak(occurrence, now: origin), [.headsUp])
        XCTAssertEqual(engine.phase, .preparing)
        XCTAssertEqual(engine.remainingSeconds, 10)
        XCTAssertEqual(engine.progress, 0, accuracy: 0.00001)
        XCTAssertEqual(engine.tick(now: time(2)), [])
        XCTAssertEqual(engine.remainingSeconds, 8)
        XCTAssertEqual(engine.progress, 0.2, accuracy: 0.00001)

        var paused = engine
        _ = paused.pause(now: time(2))
        XCTAssertEqual(paused.remainingSeconds, 8)
        XCTAssertEqual(paused.resume(now: time(50)), [])
        XCTAssertEqual(paused.remainingSeconds, 8)
        XCTAssertEqual(paused.tick(now: time(57)), [])
        XCTAssertEqual(paused.tick(now: time(58)), [.breakStarted(.short)])

        XCTAssertEqual(engine.snooze(seconds: 60, now: time(2)), [])
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.remainingSeconds, 68)
    }

    func testShorteningRestAtFractionalTimestampPreservesCompletedAndSnoozedDuration() throws {
        let fractionalOrigin = Date(timeIntervalSince1970: 1_765_800_000.3)
        var settings = makeEngine().settings
        settings.breakDurationSeconds = 20
        var started = BreakEngine(settings: settings, now: fractionalOrigin)
        _ = started.startBreak(now: fractionalOrigin)
        var shortened = settings
        shortened.breakDurationSeconds = 5
        let elapsedTime = fractionalOrigin.addingTimeInterval(15.0)
        started.updateSettings(shortened, now: elapsedTime)

        var completedEngine = started
        let completed = try finishedRecord(completedEngine.tick(now: elapsedTime))
        XCTAssertTrue(completed.completed)
        XCTAssertEqual(completed.durationSeconds, 15)

        var skippedEngine = started
        let skipped = try finishedRecord(skippedEngine.skipBreak(now: elapsedTime))
        XCTAssertFalse(skipped.completed)
        XCTAssertEqual(skipped.durationSeconds, 15)

        var snoozedEngine = started
        let snoozed = try finishedRecord(snoozedEngine.snooze(minutes: 1, now: elapsedTime))
        XCTAssertFalse(snoozed.completed)
        XCTAssertEqual(snoozed.durationSeconds, 15)
        XCTAssertEqual(snoozedEngine.snoozedDurationSeconds, 15)
    }

    func testResettingPausedHeldCompletedBreakRecordsCompletionAndAdvancesCadence() throws {
        var engine = makeEngine()
        var settings = engine.settings
        settings.breakPresentation.holdUntilEnded = true
        engine.updateSettings(settings, now: origin)

        _ = engine.startBreak(now: origin)
        XCTAssertEqual(engine.tick(now: time(20)), [])
        XCTAssertTrue(engine.isHoldingCompletedBreak)
        _ = engine.endHeldBreak(now: time(25))
        XCTAssertEqual(engine.completedBreaks, 1)
        XCTAssertEqual(engine.currentBreakKind, .short)

        _ = engine.startBreak(now: time(30))
        XCTAssertEqual(engine.tick(now: time(50)), [])
        XCTAssertTrue(engine.isHoldingCompletedBreak)
        _ = engine.pause(now: time(55))
        XCTAssertTrue(engine.isHoldingCompletedBreak)
        let record = try finishedRecord(engine.resume(now: time(100), reset: true))
        XCTAssertTrue(record.completed)
        XCTAssertEqual(record.durationSeconds, 20)
        XCTAssertEqual(engine.completedBreaks, 2)
        XCTAssertEqual(engine.phase, .focusing)
        XCTAssertEqual(engine.currentBreakKind, .long)
    }

    func testBackwardClockJumpRebasesFocusWarningWaitingAndHeldBreak() throws {
        // Active focus timer rebases deadline instead of freezing for the rollback duration.
        var focus = makeEngine()
        XCTAssertEqual(focus.tick(now: time(20)), [])
        XCTAssertEqual(focus.remainingSeconds, 40)
        let rolledFocus = time(20 - 3_600)
        XCTAssertEqual(focus.tick(now: rolledFocus), [])
        XCTAssertEqual(focus.remainingSeconds, 40)
        XCTAssertEqual(focus.countdownDeadline, rolledFocus.addingTimeInterval(40))
        XCTAssertEqual(focus.progress, 20.0 / 60.0, accuracy: 0.00001)
        XCTAssertEqual(focus.tick(now: rolledFocus.addingTimeInterval(1)), [])
        XCTAssertEqual(focus.remainingSeconds, 39)

        // Active five-second warning preserves remaining warning seconds instead of inflating.
        var warning = makeEngine()
        XCTAssertEqual(warning.tick(now: time(55)), [.headsUp])
        XCTAssertEqual(warning.tick(now: time(57)), [])
        XCTAssertEqual(warning.remainingSeconds, 3)
        let rolledWarning = time(57 - 300)
        XCTAssertEqual(warning.tick(now: rolledWarning), [])
        XCTAssertEqual(warning.phase, .preparing)
        XCTAssertEqual(warning.remainingSeconds, 3)
        XCTAssertEqual(warning.countdownDeadline, rolledWarning.addingTimeInterval(3))
        XCTAssertEqual(warning.tick(now: rolledWarning.addingTimeInterval(3)), [.breakStarted(.short)])

        // Waiting at zero keeps zero remaining across both small and large rollbacks.
        var waiting = makeEngine()
        XCTAssertEqual(waiting.tick(now: time(55), allowAutomaticBreak: false), [.headsUp])
        XCTAssertEqual(waiting.tick(now: time(120), allowAutomaticBreak: false), [])
        XCTAssertEqual(waiting.focusDeadline, time(60))
        XCTAssertEqual(waiting.tick(now: time(90), allowAutomaticBreak: false), [])
        XCTAssertEqual(waiting.remainingSeconds, 0)
        XCTAssertEqual(waiting.focusDeadline, time(60))
        XCTAssertEqual(waiting.tick(now: time(30), allowAutomaticBreak: false), [])
        XCTAssertEqual(waiting.remainingSeconds, 0)
        XCTAssertEqual(waiting.focusDeadline, time(30))
        XCTAssertNil(waiting.countdownDeadline)

        // Held completed break stays completed across a rollback and ends cleanly.
        var held = makeEngine()
        var settings = held.settings
        settings.breakPresentation.holdUntilEnded = true
        held.updateSettings(settings, now: origin)
        _ = held.startBreak(now: origin)
        XCTAssertEqual(held.tick(now: time(25)), [])
        XCTAssertTrue(held.isHoldingCompletedBreak)
        let rolledHeld = time(-3_600)
        XCTAssertEqual(held.tick(now: rolledHeld), [])
        XCTAssertTrue(held.isHoldingCompletedBreak)
        let completed = try finishedRecord(held.endHeldBreak(now: rolledHeld.addingTimeInterval(-60)))
        XCTAssertTrue(completed.completed)
        XCTAssertEqual(completed.durationSeconds, 20)

        // Direct pause/skip/snooze immediately after a rollback preserve prior elapsed/remaining time.
        var directPause = makeEngine()
        _ = directPause.tick(now: time(25))
        _ = directPause.pause(now: time(-100))
        XCTAssertEqual(directPause.remainingSeconds, 35)

        var directSkip = makeEngine()
        _ = directSkip.startBreak(now: origin)
        _ = directSkip.tick(now: time(8))
        let partial = try finishedRecord(directSkip.skipBreak(now: time(-100)))
        XCTAssertFalse(partial.completed)
        XCTAssertEqual(partial.durationSeconds, 8)
    }

    func testShorteningIntervalWhileWaitingPreservesFocusDeadlineAndUnrelatedEditKeepsPreparing() {
        var settings = makeEngine().settings
        settings.breakIntervalMinutes = 2
        var waiting = BreakEngine(settings: settings, now: origin)
        XCTAssertEqual(waiting.tick(now: time(115), allowAutomaticBreak: false), [.headsUp])
        XCTAssertEqual(waiting.tick(now: time(180), allowAutomaticBreak: false), [])
        XCTAssertEqual(waiting.phase, .preparing)
        XCTAssertEqual(waiting.remainingSeconds, 0)
        XCTAssertEqual(waiting.focusDeadline, time(120))

        // Shortening breakIntervalMinutes while waiting at zero must not shift focusDeadline forward.
        settings.breakIntervalMinutes = 1
        waiting.updateSettings(settings, now: time(180))
        XCTAssertEqual(waiting.phase, .preparing)
        XCTAssertEqual(waiting.remainingSeconds, 0)
        XCTAssertEqual(waiting.focusDeadline, time(120))

        // An unrelated settings edit must not drop a beyond-heads-up prepared plan back to focusing.
        var planned = makeEngine()
        var plan = PlannedBreak()
        plan.durationMinutes = 5
        plan.title = "Standup"
        let occurrence = PlannedBreakOccurrence(plan: plan, date: time(10))
        XCTAssertEqual(planned.preparePlannedBreak(occurrence, now: origin), [.headsUp])
        var unrelated = planned.settings
        unrelated.breakTheme = "blurImage"
        planned.updateSettings(unrelated, now: time(1))
        XCTAssertEqual(planned.phase, .preparing)
        XCTAssertEqual(planned.remainingSeconds, 9)
        XCTAssertEqual(planned.tick(now: time(5)), [])
        XCTAssertEqual(planned.tick(now: time(10)), [.breakStarted(.short)])
    }
}
