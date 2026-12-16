import Foundation
import XCTest

@testable import WinkCore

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

    func testFallBackDSTSchedulesFirstPassOncePerDay() throws {
        var nyCalendar = calendar
        let nyZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        nyCalendar.timeZone = nyZone
        let start = try XCTUnwrap(nyCalendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0)))
        var plan = PlannedBreak()
        plan.days = [.sunday]
        plan.startMinute = 90
        let first = try XCTUnwrap(
            BreakPlanner.next(
                in: [plan], from: start, through: start.addingTimeInterval(12 * 3600), calendar: nyCalendar))
        // 2026-11-01 01:30 EDT (first pass) is 05:30 UTC; 01:30 EST (second pass) is 06:30 UTC.
        let expectedFirstPass = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 5, minute: 30)))
        XCTAssertEqual(first.date, expectedFirstPass)
        XCTAssertTrue(nyZone.isDaylightSavingTime(for: first.date))
        XCTAssertEqual(nyZone.secondsFromGMT(for: first.date), -4 * 3600)
        let repeated = BreakPlanner.next(
            in: [plan], from: first.date.addingTimeInterval(60), through: start.addingTimeInterval(12 * 3600),
            calendar: nyCalendar, handled: [plan.id: first.date])
        XCTAssertNil(repeated)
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

    func testNextTransitionDateReturnsNilWhenDisabledEmptyOrEqualHours() {
        let now = date(7, hour: 10)

        let disabled = WorkSchedule()
        XCTAssertNil(disabled.nextTransitionDate(after: now, calendar: calendar))

        var emptyDays = WorkSchedule()
        emptyDays.isEnabled = true
        emptyDays.days = []
        XCTAssertNil(emptyDays.nextTransitionDate(after: now, calendar: calendar))

        var equalShared = WorkSchedule()
        equalShared.isEnabled = true
        equalShared.days = [.monday, .tuesday]
        equalShared.sharedHours = WorkHours(startMinute: 9 * 60, endMinute: 9 * 60)
        XCTAssertNil(equalShared.nextTransitionDate(after: now, calendar: calendar))

        var equalIndividual = WorkSchedule()
        equalIndividual.isEnabled = true
        equalIndividual.usesIndividualHours = true
        equalIndividual.days = [.monday]
        equalIndividual.dailyHours[.monday] = WorkHours(startMinute: 8 * 60, endMinute: 8 * 60)
        equalIndividual.dailyHours[.tuesday] = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
        XCTAssertNil(equalIndividual.nextTransitionDate(after: now, calendar: calendar))
    }

    func testNextTransitionDateHandlesWeekdaysWeekendsAndExactBoundaries() {
        var schedule = WorkSchedule()
        schedule.isEnabled = true
        schedule.days = [.monday, .tuesday, .wednesday, .thursday, .friday]
        schedule.sharedHours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)

        // 2026-12-07 is Monday; 2026-12-11 is Friday; 2026-12-14 is next Monday.
        let mondayStart = date(7, hour: 9)
        let mondayEnd = date(7, hour: 17)
        let fridayEnd = date(11, hour: 17)
        let nextMondayStart = date(14, hour: 9)

        XCTAssertEqual(
            schedule.nextTransitionDate(after: date(7, hour: 8, minute: 59), calendar: calendar), mondayStart)
        XCTAssertEqual(
            schedule.nextTransitionDate(after: mondayStart.addingTimeInterval(-0.5), calendar: calendar), mondayStart)
        XCTAssertEqual(schedule.nextTransitionDate(after: mondayStart, calendar: calendar), mondayEnd)
        XCTAssertEqual(
            schedule.nextTransitionDate(after: mondayStart.addingTimeInterval(0.5), calendar: calendar), mondayEnd)
        XCTAssertEqual(schedule.nextTransitionDate(after: fridayEnd, calendar: calendar), nextMondayStart)
        XCTAssertEqual(schedule.nextTransitionDate(after: date(12, hour: 12), calendar: calendar), nextMondayStart)
    }

    func testNextTransitionDateHandlesOvernightAndContiguousMidnightWraps() {
        var overnight = WorkSchedule()
        overnight.isEnabled = true
        overnight.days = [.monday]
        overnight.sharedHours = WorkHours(startMinute: 22 * 60, endMinute: 2 * 60)

        XCTAssertEqual(
            overnight.nextTransitionDate(after: date(7, hour: 21, minute: 59), calendar: calendar),
            date(7, hour: 22))
        XCTAssertEqual(
            overnight.nextTransitionDate(after: date(7, hour: 22), calendar: calendar),
            date(8, hour: 2))
        XCTAssertEqual(
            overnight.nextTransitionDate(after: date(8, hour: 1, minute: 59), calendar: calendar),
            date(8, hour: 2))
        XCTAssertEqual(
            overnight.nextTransitionDate(after: date(8, hour: 2), calendar: calendar),
            date(14, hour: 22))

        // Overnight window ending right at midnight transitions at 00:00 next day.
        var endsAtMidnight = WorkSchedule()
        endsAtMidnight.isEnabled = true
        endsAtMidnight.days = [.monday]
        endsAtMidnight.sharedHours = WorkHours(startMinute: 22 * 60, endMinute: 0)
        XCTAssertEqual(
            endsAtMidnight.nextTransitionDate(after: date(7, hour: 22), calendar: calendar),
            date(8, hour: 0))

        // Contiguous midnight wrap across Monday 22:00-00:00 and Tuesday 00:00-09:00 stays allowed at midnight.
        var contiguousAtMidnight = WorkSchedule()
        contiguousAtMidnight.isEnabled = true
        contiguousAtMidnight.usesIndividualHours = true
        contiguousAtMidnight.days = [.monday, .tuesday]
        contiguousAtMidnight.dailyHours[.monday] = WorkHours(startMinute: 22 * 60, endMinute: 0)
        contiguousAtMidnight.dailyHours[.tuesday] = WorkHours(startMinute: 0, endMinute: 9 * 60)
        XCTAssertEqual(
            contiguousAtMidnight.nextTransitionDate(after: date(7, hour: 23), calendar: calendar),
            date(8, hour: 9))

        // Contiguous wrap across Monday 22:00-02:00 and Tuesday 02:00-09:00 skips both 00:00 and 02:00.
        var contiguousPostMidnight = WorkSchedule()
        contiguousPostMidnight.isEnabled = true
        contiguousPostMidnight.usesIndividualHours = true
        contiguousPostMidnight.days = [.monday, .tuesday]
        contiguousPostMidnight.dailyHours[.monday] = WorkHours(startMinute: 22 * 60, endMinute: 2 * 60)
        contiguousPostMidnight.dailyHours[.tuesday] = WorkHours(startMinute: 2 * 60, endMinute: 9 * 60)
        XCTAssertEqual(
            contiguousPostMidnight.nextTransitionDate(after: date(7, hour: 23), calendar: calendar),
            date(8, hour: 9))
    }

    func testNextTransitionDatePreservesMidnightAfterDSTSpringForwardInHavana() {
        var havana = calendar
        havana.timeZone = TimeZone(identifier: "America/Havana")!
        let saturdayNoon = havana.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12))!

        // 2026-03-08 springs forward 00:00 -> 01:00; Monday 2026-03-09 starts at 00:00-04:00 (not 01:00).
        var mondayEarly = WorkSchedule()
        mondayEarly.isEnabled = true
        mondayEarly.days = [.monday]
        mondayEarly.sharedHours = WorkHours(startMinute: 30, endMinute: 120)
        let expectedMonday0030 = havana.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 30))!
        XCTAssertEqual(mondayEarly.nextTransitionDate(after: saturdayNoon, calendar: havana), expectedMonday0030)

        var mondayBrief = WorkSchedule()
        mondayBrief.isEnabled = true
        mondayBrief.days = [.monday]
        mondayBrief.sharedHours = WorkHours(startMinute: 15, endMinute: 45)
        let expectedMonday0015 = havana.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 15))!
        XCTAssertEqual(mondayBrief.nextTransitionDate(after: saturdayNoon, calendar: havana), expectedMonday0015)

        // Schedule starting inside the midnight spring-forward gap becomes allowed at 01:00-04:00.
        var sundayGapStraddle = WorkSchedule()
        sundayGapStraddle.isEnabled = true
        sundayGapStraddle.days = [.sunday]
        sundayGapStraddle.sharedHours = WorkHours(startMinute: 30, endMinute: 120)
        let saturdayLate = havana.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23, minute: 30))!
        let sundayStart = havana.startOfDay(
            for: havana.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!)
        XCTAssertEqual(sundayGapStraddle.nextTransitionDate(after: saturdayLate, calendar: havana), sundayStart)
    }

    func testNextTransitionDateHandlesNonOneHourDSTFallBackZones() throws {
        // Australia/Lord_Howe falls back 30 minutes: 2026-04-05 02:00+11:00 -> 01:30+10:30 (2026-04-04T15:00:00Z).
        var lordHowe = calendar
        lordHowe.timeZone = try XCTUnwrap(TimeZone(identifier: "Australia/Lord_Howe"))
        var lordHoweSchedule = WorkSchedule()
        lordHoweSchedule.isEnabled = true
        lordHoweSchedule.days = Set(ScheduleDay.allCases)
        lordHoweSchedule.sharedHours = WorkHours(startMinute: 1 * 60 + 45, endMinute: 2 * 60 + 15)

        let lordHoweFallBack = Date(timeIntervalSince1970: 1_775_314_800)  // 2026-04-05 01:30:00+10:30
        let lordHoweFirstPass0150 = lordHoweFallBack.addingTimeInterval(-10 * 60)  // 01:50:00+11:00
        let lordHoweSecondPass0145 = lordHoweFallBack.addingTimeInterval(15 * 60)  // 01:45:00+10:30
        let lordHoweSecondPass0215 = lordHoweFallBack.addingTimeInterval(45 * 60)  // 02:15:00+10:30

        XCTAssertEqual(
            lordHoweSchedule.nextTransitionDate(after: lordHoweFirstPass0150, calendar: lordHowe), lordHoweFallBack)
        XCTAssertEqual(
            lordHoweSchedule.nextTransitionDate(after: lordHoweFallBack, calendar: lordHowe), lordHoweSecondPass0145)
        XCTAssertEqual(
            lordHoweSchedule.nextTransitionDate(after: lordHoweSecondPass0145, calendar: lordHowe),
            lordHoweSecondPass0215)

        // Pacific/Chatham falls back at :45 offset: 2026-04-05 03:45+13:45 -> 02:45+12:45 (2026-04-04T14:00:00Z).
        var chatham = calendar
        chatham.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Chatham"))
        var chathamSchedule = WorkSchedule()
        chathamSchedule.isEnabled = true
        chathamSchedule.days = Set(ScheduleDay.allCases)
        chathamSchedule.sharedHours = WorkHours(startMinute: 2 * 60 + 50, endMinute: 3 * 60 + 30)

        let chathamFallBack = Date(timeIntervalSince1970: 1_775_311_200)  // 2026-04-05 02:45:00+12:45
        let chathamSecondPass0250 = chathamFallBack.addingTimeInterval(5 * 60)  // 02:50:00+12:45
        XCTAssertEqual(
            chathamSchedule.nextTransitionDate(after: chathamFallBack, calendar: chatham), chathamSecondPass0250)

        // Antarctica/Troll falls back 2 hours: 2026-10-25 03:00+02:00 -> 01:00+00:00 (2026-10-25T01:00:00Z).
        var troll = calendar
        troll.timeZone = try XCTUnwrap(TimeZone(identifier: "Antarctica/Troll"))
        var trollSchedule = WorkSchedule()
        trollSchedule.isEnabled = true
        trollSchedule.days = Set(ScheduleDay.allCases)
        trollSchedule.sharedHours = WorkHours(startMinute: 1 * 60 + 30, endMinute: 2 * 60 + 15)

        let trollFallBack = Date(timeIntervalSince1970: 1_792_890_000)  // 2026-10-25 01:00:00+00:00
        let trollSecondPass0130 = trollFallBack.addingTimeInterval(30 * 60)  // 01:30:00+00:00
        let trollSecondPass0215 = trollFallBack.addingTimeInterval(75 * 60)  // 02:15:00+00:00
        XCTAssertEqual(
            trollSchedule.nextTransitionDate(after: trollFallBack, calendar: troll), trollSecondPass0130)
        XCTAssertEqual(
            trollSchedule.nextTransitionDate(after: trollSecondPass0130, calendar: troll), trollSecondPass0215)
    }

    func testNextTransitionDateJumpsTwoWeeksWhenSingleWeekdayFallsInSpringForwardGap() throws {
        var ny = calendar
        ny.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        // Sunday-only 02:30-02:50 is completely skipped on 2026-03-08 (02:00 -> 03:00).
        var schedule = WorkSchedule()
        schedule.isEnabled = true
        schedule.days = [.sunday]
        schedule.sharedHours = WorkHours(startMinute: 2 * 60 + 30, endMinute: 2 * 60 + 50)

        let expectedMarch15 = try XCTUnwrap(
            ny.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 2, minute: 30)))

        let march1AfterWindow = try XCTUnwrap(
            ny.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 3, minute: 0)))
        XCTAssertEqual(schedule.nextTransitionDate(after: march1AfterWindow, calendar: ny), expectedMarch15)

        let march6Afternoon = try XCTUnwrap(
            ny.date(from: DateComponents(year: 2026, month: 3, day: 6, hour: 14, minute: 0)))
        XCTAssertEqual(schedule.nextTransitionDate(after: march6Afternoon, calendar: ny), expectedMarch15)
    }

    func testNextTransitionDateSupportsNonGregorianCalendars() throws {
        let timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var schedule = WorkSchedule()
        schedule.isEnabled = true
        schedule.days = [.monday, .wednesday, .friday]
        schedule.sharedHours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)

        let probe = Date(timeIntervalSince1970: 1_772_928_000)  // 2026-03-08T00:00:00Z
        for identifier in [Calendar.Identifier.hebrew, .japanese, .islamicCivil, .chinese] {
            var nonGregorian = Calendar(identifier: identifier)
            nonGregorian.timeZone = timeZone
            let transition = try XCTUnwrap(schedule.nextTransitionDate(after: probe, calendar: nonGregorian))
            XCTAssertGreaterThan(transition, probe)
            XCTAssertNotEqual(
                schedule.allowsBreaks(at: transition, calendar: nonGregorian),
                schedule.allowsBreaks(at: probe, calendar: nonGregorian))
            XCTAssertEqual(
                schedule.allowsBreaks(at: transition.addingTimeInterval(-1), calendar: nonGregorian),
                schedule.allowsBreaks(at: probe, calendar: nonGregorian))
        }
    }

    func testBreakPlannerNextDoesNotDriftPastMidnightDSTSpringForwardInHavana() throws {
        var havana = calendar
        havana.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Havana"))
        let from = try XCTUnwrap(havana.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12)))
        let through = try XCTUnwrap(
            havana.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 30)))
        let expected = try XCTUnwrap(
            havana.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 15)))

        var mondayEarly = PlannedBreak()
        mondayEarly.title = "Early stretch"
        mondayEarly.days = [.monday]
        mondayEarly.startMinute = 15

        let occurrence = BreakPlanner.next(in: [mondayEarly], from: from, through: through, calendar: havana)
        XCTAssertEqual(occurrence?.date, expected)
        XCTAssertEqual(occurrence?.plan.id, mondayEarly.id)

        // Tie-breaking preserves the first matching plan, and all-disabled plans return nil.
        var duplicate = mondayEarly
        duplicate.id = UUID()
        duplicate.title = "Second at same time"
        let tied = BreakPlanner.next(in: [mondayEarly, duplicate], from: from, through: through, calendar: havana)
        XCTAssertEqual(tied?.plan.id, mondayEarly.id)

        mondayEarly.isEnabled = false
        XCTAssertNil(BreakPlanner.next(in: [mondayEarly], from: from, through: through, calendar: havana))
    }

    func testBreakPlannerSupportsNonGregorianCalendarsEmptyDaysAndReversedRange() throws {
        var noDays = PlannedBreak()
        noDays.days = []
        let from = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 8, day: 5, hour: 0)))
        let through = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2025, month: 8, day: 5, hour: 23, minute: 59)))
        XCTAssertNil(
            BreakPlanner.next(
                in: [noDays], from: from, through: from.addingTimeInterval(400 * 86_400), calendar: calendar))

        var dailyNoon = PlannedBreak()
        dailyNoon.days = Set(ScheduleDay.allCases)
        dailyNoon.startMinute = 12 * 60
        XCTAssertNil(BreakPlanner.next(in: [dailyNoon], from: through, through: from, calendar: calendar))

        // 2025-08-05 falls in the Chinese leap 6th month, verifying leap-month preservation across calendars.
        let expectedNoon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 8, day: 5, hour: 12)))
        for identifier in [Calendar.Identifier.hebrew, .japanese, .islamicCivil, .chinese] {
            var nonGregorian = Calendar(identifier: identifier)
            nonGregorian.timeZone = calendar.timeZone
            let occurrence = try XCTUnwrap(
                BreakPlanner.next(in: [dailyNoon], from: from, through: through, calendar: nonGregorian))
            XCTAssertEqual(occurrence.date, expectedNoon)
        }
    }

    func testWorkScheduleNextTransitionDateHandlesMidnightAndLateEveningFallBack() throws {
        // America/Havana falls back at midnight: 2024-11-03 01:00-04:00 -> 00:00-05:00 (2024-11-03T05:00:00Z).
        var havana = calendar
        havana.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Havana"))
        let havanaFallBack = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2024, month: 11, day: 3, hour: 5)))
        var havanaSchedule = WorkSchedule()
        havanaSchedule.isEnabled = true
        havanaSchedule.days = [.sunday]
        havanaSchedule.sharedHours = WorkHours(startMinute: 30, endMinute: 120)
        XCTAssertEqual(
            havanaSchedule.nextTransitionDate(after: havanaFallBack.addingTimeInterval(-15 * 60), calendar: havana),
            havanaFallBack)
        XCTAssertEqual(
            havanaSchedule.nextTransitionDate(after: havanaFallBack, calendar: havana),
            havanaFallBack.addingTimeInterval(30 * 60))
        XCTAssertEqual(
            havanaSchedule.nextTransitionDate(after: havanaFallBack.addingTimeInterval(30 * 60), calendar: havana),
            havanaFallBack.addingTimeInterval(120 * 60))

        // America/Santiago falls back at late evening: 2026-04-04 24:00-03:00 -> 23:00-04:00 (2026-04-05T03:00:00Z).
        var santiago = calendar
        santiago.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        let santiagoFallBack = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 4, day: 5, hour: 3)))
        var santiagoSchedule = WorkSchedule()
        santiagoSchedule.isEnabled = true
        santiagoSchedule.days = [.saturday]
        santiagoSchedule.sharedHours = WorkHours(startMinute: 23 * 60 + 30, endMinute: 2 * 60)
        XCTAssertEqual(
            santiagoSchedule.nextTransitionDate(
                after: santiagoFallBack.addingTimeInterval(-15 * 60), calendar: santiago),
            santiagoFallBack)
        XCTAssertEqual(
            santiagoSchedule.nextTransitionDate(after: santiagoFallBack, calendar: santiago),
            santiagoFallBack.addingTimeInterval(30 * 60))
        XCTAssertEqual(
            santiagoSchedule.nextTransitionDate(
                after: santiagoFallBack.addingTimeInterval(30 * 60), calendar: santiago),
            santiagoFallBack.addingTimeInterval(180 * 60))
    }
}
