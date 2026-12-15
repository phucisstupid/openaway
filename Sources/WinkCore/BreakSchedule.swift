import Foundation

public enum ScheduleDay: Int, CaseIterable, Codable, Sendable, Identifiable {
    case sunday = 1
    case monday, tuesday, wednesday, thursday, friday, saturday

    public var id: Int { rawValue }
}

public struct WorkHours: Codable, Equatable, Sendable {
    public var startMinute = 9 * 60
    public var endMinute = 17 * 60

    public init(startMinute: Int = 9 * 60, endMinute: Int = 17 * 60) {
        self.startMinute = startMinute
        self.endMinute = endMinute
        normalize()
    }

    private enum CodingKeys: String, CodingKey {
        case startMinute, endMinute
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        startMinute = (try? values.decodeIfPresent(Int.self, forKey: .startMinute)) ?? startMinute
        endMinute = (try? values.decodeIfPresent(Int.self, forKey: .endMinute)) ?? endMinute
        normalize()
    }

    mutating func normalize() {
        startMinute = min(max(startMinute, 0), 1439)
        endMinute = min(max(endMinute, 0), 1439)
    }
}

public struct WorkSchedule: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var usesIndividualHours = false
    public var days: Set<ScheduleDay> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    public var sharedHours = WorkHours()
    public var dailyHours: [ScheduleDay: WorkHours] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case isEnabled, usesIndividualHours, days, sharedHours, dailyHours
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? isEnabled
        usesIndividualHours =
            (try? values.decodeIfPresent(Bool.self, forKey: .usesIndividualHours)) ?? usesIndividualHours
        if let rawDays = try? values.decodeIfPresent(LossyArray<Int>.self, forKey: .days) {
            days = Set(rawDays.elements.compactMap(ScheduleDay.init(rawValue:)))
        }
        sharedHours = (try? values.decodeIfPresent(WorkHours.self, forKey: .sharedHours)) ?? sharedHours
        dailyHours =
            (try? values.decodeIfPresent(LossyPairDictionary<ScheduleDay, WorkHours>.self, forKey: .dailyHours))?
            .values
            ?? dailyHours
        normalize()
    }

    public func allowsBreaks(at date: Date, calendar: Calendar) -> Bool {
        if !isEnabled { return true }
        let components = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = components.weekday, let day = ScheduleDay(rawValue: weekday),
            let hour = components.hour, let minute = components.minute
        else { return false }
        let time = hour * 60 + minute
        let hours = hours(on: day)
        if days.contains(day) {
            if hours.startMinute < hours.endMinute, time >= hours.startMinute, time < hours.endMinute {
                return true
            }
            if hours.startMinute > hours.endMinute, time >= hours.startMinute { return true }
        }
        guard let previous = ScheduleDay(rawValue: weekday == 1 ? 7 : weekday - 1), days.contains(previous)
        else { return false }
        let previousHours = self.hours(on: previous)
        return previousHours.startMinute > previousHours.endMinute && time < previousHours.endMinute
    }

    private func hours(on day: ScheduleDay) -> WorkHours {
        usesIndividualHours ? dailyHours[day] ?? sharedHours : sharedHours
    }

    mutating func normalize() {
        sharedHours.normalize()
        for key in dailyHours.keys { dailyHours[key]?.normalize() }
    }
}

public struct PlannedBreak: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var title = ""
    public var startMinute = 12 * 60
    public var durationMinutes = 15
    public var days: Set<ScheduleDay> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    public var isEnabled = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case id, title, startMinute, durationMinutes, days, isEnabled
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? id
        title = (try? values.decodeIfPresent(String.self, forKey: .title)) ?? title
        startMinute = (try? values.decodeIfPresent(Int.self, forKey: .startMinute)) ?? startMinute
        durationMinutes = (try? values.decodeIfPresent(Int.self, forKey: .durationMinutes)) ?? durationMinutes
        if let rawDays = try? values.decodeIfPresent(LossyArray<Int>.self, forKey: .days) {
            days = Set(rawDays.elements.compactMap(ScheduleDay.init(rawValue:)))
        }
        isEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? isEnabled
        normalize()
    }

    public mutating func normalize() {
        title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        startMinute = min(max(startMinute, 0), 1439)
        durationMinutes = min(max(durationMinutes, 1), 120)
    }
}

public struct PlannedBreakOccurrence: Equatable, Sendable {
    public let plan: PlannedBreak
    public let date: Date
}

public enum BreakPlanner {
    /// Returns at most one local-time occurrence per day and plan. An hour that is
    /// repeated at a daylight saving transition is scheduled on its first pass.
    public static func next(
        in plans: [PlannedBreak], from start: Date, through end: Date, calendar: Calendar,
        handled: [UUID: Date] = [:]
    ) -> PlannedBreakOccurrence? {
        guard start <= end else { return nil }
        var day = calendar.startOfDay(for: start)
        while day <= end {
            let weekday = ScheduleDay(rawValue: calendar.component(.weekday, from: day))
            let dayComponents = calendar.dateComponents([.era, .year, .month, .day], from: day)
            let occurrence = plans.compactMap { plan -> PlannedBreakOccurrence? in
                guard plan.isEnabled, let weekday, plan.days.contains(weekday) else { return nil }
                var components = dayComponents
                components.hour = plan.startMinute / 60
                components.minute = plan.startMinute % 60
                components.second = 0
                guard let date = calendar.date(from: components),
                    calendar.isDate(date, inSameDayAs: day), date >= start, date <= end,
                    handled[plan.id].map({ !calendar.isDate($0, inSameDayAs: date) }) ?? true
                else { return nil }
                return PlannedBreakOccurrence(plan: plan, date: date)
            }.min { $0.date < $1.date }
            if let occurrence { return occurrence }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            day = next
        }
        return nil
    }
}
