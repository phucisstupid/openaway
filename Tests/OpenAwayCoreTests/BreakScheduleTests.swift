import Foundation
import XCTest

@testable import OpenAwayCore

final class BreakScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ day: Int, hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testSharedAndIndividualWorkHoursIncludeOvernightSpillover() {
        var schedule = WorkSchedule()
        schedule.isEnabled = true
        schedule.days = [.monday]
        schedule.sharedHours = WorkHours(startMinute: 22 * 60, endMinute: 2 * 60)
        XCTAssertFalse(schedule.allowsBreaks(at: date(7, hour: 21, minute: 59), calendar: calendar))
        XCTAssertTrue(schedule.allowsBreaks(at: date(7, hour: 22), calendar: calendar))
        XCTAssertTrue(schedule.allowsBreaks(at: date(8, hour: 1, minute: 59), calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: date(8, hour: 2), calendar: calendar))
        schedule.days.insert(.tuesday)
        schedule.usesIndividualHours = true
        schedule.dailyHours[.tuesday] = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
        XCTAssertTrue(schedule.allowsBreaks(at: date(8, hour: 9), calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: date(8, hour: 17), calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: date(8, hour: 22), calendar: calendar))
        schedule.isEnabled = false
        XCTAssertTrue(schedule.allowsBreaks(at: date(8, hour: 22), calendar: calendar))
    }

    func testNextPlannedBreakRespectsDateEnabledStateAndSkippedOccurrence() {
        var lunch = PlannedBreak()
        lunch.days = [.monday, .tuesday]
        lunch.title = "Lunch"
        var disabled = lunch
        disabled.id = UUID()
        disabled.startMinute = 60
        disabled.isEnabled = false
        let mondayLunch = date(7, hour: 12)
        let tuesdayLunch = date(8, hour: 12)
        let plans = [lunch, disabled]
        XCTAssertEqual(
            BreakPlanner.next(in: plans, from: date(7, hour: 0), through: tuesdayLunch, calendar: calendar)?.date,
            mondayLunch)
        let next = BreakPlanner.next(
            in: plans, from: date(7, hour: 0), through: tuesdayLunch, calendar: calendar,
            handled: [lunch.id: mondayLunch])
        XCTAssertEqual(next?.date, tuesdayLunch)
        XCTAssertEqual(next?.plan.title, "Lunch")
        XCTAssertNil(
            BreakPlanner.next(in: plans, from: date(9, hour: 0), through: date(13, hour: 23), calendar: calendar))
    }

    func testSpringClockShiftKeepsAnOccurrenceOnItsDay() {
        var calendar = calendar
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0))!
        var plan = PlannedBreak()
        plan.days = [.sunday]
        plan.startMinute = 150
        let occurrence = BreakPlanner.next(
            in: [plan], from: start, through: start.addingTimeInterval(12 * 3600), calendar: calendar)
        XCTAssertEqual(occurrence.map { calendar.component(.day, from: $0.date) }, 8)
        XCTAssertEqual(occurrence.map { calendar.component(.hour, from: $0.date) }, 3)
        XCTAssertEqual(occurrence.map { calendar.component(.minute, from: $0.date) }, 30)
    }

    func testMidnightDSTSpringForwardKeepsEarlyMorningPlanOnSameDay() {
        var calendar = calendar
        calendar.timeZone = TimeZone(identifier: "America/Havana")!
        let start = calendar.startOfDay(
            for: calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!)
        var plan = PlannedBreak()
        plan.days = [.sunday]
        plan.startMinute = 30
        let occurrence = BreakPlanner.next(
            in: [plan], from: start, through: start.addingTimeInterval(12 * 3600), calendar: calendar)
        XCTAssertEqual(occurrence.map { calendar.component(.day, from: $0.date) }, 8)
        XCTAssertEqual(occurrence.map { calendar.component(.hour, from: $0.date) }, 1)
        XCTAssertEqual(occurrence.map { calendar.component(.minute, from: $0.date) }, 30)
    }

    func testFallBackDSTSchedulesFirstPassOncePerDay() {
        var calendar = calendar
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0))!
        var plan = PlannedBreak()
        plan.days = [.sunday]
        plan.startMinute = 90
        let first = BreakPlanner.next(
            in: [plan], from: start, through: start.addingTimeInterval(12 * 3600), calendar: calendar)
        XCTAssertEqual(
            first?.date, calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 1, minute: 30)))
        if let first {
            let repeated = BreakPlanner.next(
                in: [plan], from: first.date.addingTimeInterval(60), through: start.addingTimeInterval(12 * 3600),
                calendar: calendar, handled: [plan.id: first.date])
            XCTAssertNil(repeated)
        }
    }

    func testScheduleTypesDecodePartialAndOutOfBoundsJSON() throws {
        let scheduleData = Data(
            #"""
            {
              "isEnabled": true,
              "days": [2, 99, 6],
              "sharedHours": {"startMinute": -10, "endMinute": 2000}
            }
            """#.utf8)
        let schedule = try JSONDecoder().decode(WorkSchedule.self, from: scheduleData)
        XCTAssertTrue(schedule.isEnabled)
        XCTAssertEqual(schedule.days, [.monday, .friday])
        XCTAssertEqual(schedule.sharedHours.startMinute, 0)
        XCTAssertEqual(schedule.sharedHours.endMinute, 1439)

        let planData = Data(#"{"title":"  Lunch  ","startMinute":2000,"durationMinutes":0,"days":[1,99]}"#.utf8)
        let plan = try JSONDecoder().decode(PlannedBreak.self, from: planData)
        XCTAssertEqual(plan.title, "Lunch")
        XCTAssertEqual(plan.startMinute, 1439)
        XCTAssertEqual(plan.durationMinutes, 1)
        XCTAssertEqual(plan.days, [.sunday])
        XCTAssertTrue(plan.isEnabled)
    }

    func testOvernightWorkHoursSpanSundayToMondayWeekBoundary() {
        var schedule = WorkSchedule()
        schedule.isEnabled = true
        schedule.days = [.sunday]
        schedule.sharedHours = WorkHours(startMinute: 22 * 60, endMinute: 6 * 60)

        let sundayNightBefore = date(6, hour: 21, minute: 59)
        let sundayNightStart = date(6, hour: 22)
        let mondayMidnight = date(7, hour: 0)
        let mondayMorningBeforeEnd = date(7, hour: 5, minute: 59)
        let mondayMorningEnd = date(7, hour: 6)
        let mondayNight = date(7, hour: 22)
        XCTAssertFalse(schedule.allowsBreaks(at: sundayNightBefore, calendar: calendar))
        XCTAssertTrue(schedule.allowsBreaks(at: sundayNightStart, calendar: calendar))
        XCTAssertTrue(schedule.allowsBreaks(at: mondayMidnight, calendar: calendar))
        XCTAssertTrue(schedule.allowsBreaks(at: mondayMorningBeforeEnd, calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: mondayMorningEnd, calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: mondayNight, calendar: calendar))

        schedule.usesIndividualHours = true
        schedule.dailyHours[.sunday] = WorkHours(startMinute: 23 * 60, endMinute: 5 * 60)
        schedule.dailyHours[.monday] = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
        XCTAssertFalse(schedule.allowsBreaks(at: date(6, hour: 22, minute: 30), calendar: calendar))
        XCTAssertTrue(schedule.allowsBreaks(at: date(6, hour: 23), calendar: calendar))
        XCTAssertTrue(schedule.allowsBreaks(at: date(7, hour: 4, minute: 59), calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: date(7, hour: 5), calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: date(7, hour: 10), calendar: calendar))

        schedule.days = [.saturday]
        schedule.dailyHours[.saturday] = WorkHours(startMinute: 21 * 60, endMinute: 3 * 60)
        XCTAssertTrue(schedule.allowsBreaks(at: date(6, hour: 2, minute: 59), calendar: calendar))
        XCTAssertFalse(schedule.allowsBreaks(at: date(6, hour: 3), calendar: calendar))
    }

    func testDSTSpringForwardAndFallBackMultiplePlansAndWorkHours() {
        var nyCalendar = calendar
        nyCalendar.timeZone = TimeZone(identifier: "America/New_York")!

        // Spring-forward: 2026-03-08 skips 02:00-02:59. 01:30 EST -> 03:00 EDT is 30 elapsed minutes.
        let springStart = nyCalendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1))!
        var preGapPlan = PlannedBreak()
        preGapPlan.title = "Pre-gap"
        preGapPlan.days = [.sunday]
        preGapPlan.startMinute = 90
        var gapPlan = PlannedBreak()
        gapPlan.title = "Gap"
        gapPlan.days = [.sunday]
        gapPlan.startMinute = 150
        var postGapPlan = PlannedBreak()
        postGapPlan.title = "Post-gap"
        postGapPlan.days = [.sunday]
        postGapPlan.startMinute = 180

        let firstSpring = BreakPlanner.next(
            in: [postGapPlan, preGapPlan], from: springStart, through: springStart.addingTimeInterval(6 * 3600),
            calendar: nyCalendar)
        XCTAssertEqual(firstSpring?.plan.id, preGapPlan.id)
        let secondSpring = BreakPlanner.next(
            in: [postGapPlan, preGapPlan], from: springStart, through: springStart.addingTimeInterval(6 * 3600),
            calendar: nyCalendar, handled: firstSpring.map { [$0.plan.id: $0.date] } ?? [:])
        XCTAssertEqual(secondSpring?.plan.id, postGapPlan.id)
        if let firstSpring, let secondSpring {
            XCTAssertEqual(secondSpring.date.timeIntervalSince(firstSpring.date), 1800, accuracy: 0.001)
        }
        // Once past the shifted gap time (03:30 EDT), the 02:30 plan does not reschedule later the same day.
        let afterShiftedGap = nyCalendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 3, minute: 31))!
        XCTAssertNil(
            BreakPlanner.next(
                in: [gapPlan], from: afterShiftedGap, through: afterShiftedGap.addingTimeInterval(6 * 3600),
                calendar: nyCalendar))

        // Fall-back: 2026-11-01 repeats 01:00-01:59.
        let fallStart = nyCalendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0, minute: 30))!
        let repeatedPlan = preGapPlan
        var afterFallPlan = PlannedBreak()
        afterFallPlan.title = "After fall-back"
        afterFallPlan.days = [.sunday]
        afterFallPlan.startMinute = 135
        let firstFall = BreakPlanner.next(
            in: [afterFallPlan, repeatedPlan], from: fallStart, through: fallStart.addingTimeInterval(6 * 3600),
            calendar: nyCalendar)
        XCTAssertEqual(firstFall?.plan.id, repeatedPlan.id)
        let nextAfterHandled = BreakPlanner.next(
            in: [afterFallPlan, repeatedPlan], from: firstFall!.date.addingTimeInterval(60),
            through: fallStart.addingTimeInterval(6 * 3600), calendar: nyCalendar,
            handled: [repeatedPlan.id: firstFall!.date])
        XCTAssertEqual(nextAfterHandled?.plan.id, afterFallPlan.id)
        XCTAssertEqual(nyCalendar.component(.hour, from: nextAfterHandled!.date), 2)
        XCTAssertEqual(nyCalendar.component(.minute, from: nextAfterHandled!.date), 15)

        var schedule = WorkSchedule()
        schedule.isEnabled = true
        schedule.days = [.sunday]
        schedule.sharedHours = WorkHours(startMinute: 0, endMinute: 6 * 60)
        XCTAssertTrue(schedule.allowsBreaks(at: firstFall!.date, calendar: nyCalendar))
        XCTAssertTrue(schedule.allowsBreaks(at: firstFall!.date.addingTimeInterval(3600), calendar: nyCalendar))
    }

    func testScheduleTypesRecoverFromCorruptAndNullJSONFields() throws {
        let data = Data(
            #"""
            {
              "isEnabled": true,
              "usesIndividualHours": "wrong-type",
              "days": [1, null, "bad", 99, 7],
              "sharedHours": {"startMinute": null, "endMinute": "bad"},
              "dailyHours": [
                1, {"startMinute": 1320, "endMinute": 300},
                99, {"startMinute": 60, "endMinute": 120},
                2, null,
                3, "corrupt",
                7, {"startMinute": 480, "endMinute": 1020}
              ]
            }
            """#.utf8)
        let schedule = try JSONDecoder().decode(WorkSchedule.self, from: data)
        XCTAssertTrue(schedule.isEnabled)
        XCTAssertFalse(schedule.usesIndividualHours)
        XCTAssertEqual(schedule.days, [.sunday, .saturday])
        XCTAssertEqual(schedule.sharedHours, WorkHours())
        XCTAssertEqual(
            schedule.dailyHours,
            [
                .sunday: WorkHours(startMinute: 1320, endMinute: 300),
                .saturday: WorkHours(startMinute: 480, endMinute: 1020),
            ])

        let badDailyHours = Data(#"{"isEnabled":true,"dailyHours":"corrupt"}"#.utf8)
        let fallbackSchedule = try JSONDecoder().decode(WorkSchedule.self, from: badDailyHours)
        XCTAssertTrue(fallbackSchedule.dailyHours.isEmpty)

        let planData = Data(
            #"{"id":"not-uuid","title":null,"startMinute":"bad","durationMinutes":null,"days":[2,null,"bad",6],"isEnabled":"nope"}"#
                .utf8)
        let plan = try JSONDecoder().decode(PlannedBreak.self, from: planData)
        XCTAssertEqual(plan.title, "")
        XCTAssertEqual(plan.startMinute, 12 * 60)
        XCTAssertEqual(plan.durationMinutes, 15)
        XCTAssertEqual(plan.days, [.monday, .friday])
        XCTAssertTrue(plan.isEnabled)
    }
}
