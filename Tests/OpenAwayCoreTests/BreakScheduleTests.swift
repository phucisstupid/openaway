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
    }
}
