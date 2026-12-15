import Foundation

public struct ScreenTimeLog: Codable, Sendable {
    public struct Application: Codable, Identifiable, Sendable {
        public let id: String
        public var name: String
        public var seconds: TimeInterval
    }

    public struct Day: Codable, Sendable {
        public fileprivate(set) var total: TimeInterval = 0
        public fileprivate(set) var applications: [String: Application] = [:]
        private var websiteSeconds: [String: TimeInterval]?
        public var websites: [String: TimeInterval] { websiteSeconds ?? [:] }

        private enum CodingKeys: String, CodingKey {
            case total, applications, websiteSeconds, hours
        }

        fileprivate init() {}

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let savedTotal = try values.decodeIfPresent(TimeInterval.self, forKey: .total) {
                total = savedTotal
            } else {
                total = try values.decodeIfPresent([Date: TimeInterval].self, forKey: .hours)?.values.reduce(0, +) ?? 0
            }
            applications = try values.decodeIfPresent([String: Application].self, forKey: .applications) ?? [:]
            websiteSeconds = try values.decodeIfPresent([String: TimeInterval].self, forKey: .websiteSeconds)
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(total, forKey: .total)
            try values.encode(applications, forKey: .applications)
            try values.encodeIfPresent(websiteSeconds, forKey: .websiteSeconds)
        }

        fileprivate mutating func recordWebsite(_ website: String, seconds: TimeInterval) {
            if websiteSeconds == nil { websiteSeconds = [:] }
            websiteSeconds?[website, default: 0] += seconds
        }
    }

    private var days: [Date: Day] = [:]

    public init() {}

    public var isEmpty: Bool { days.isEmpty }

    public func day(containing date: Date, calendar: Calendar) -> Day {
        days[calendar.startOfDay(for: date)] ?? Day()
    }

    public mutating func record(
        from start: Date, to end: Date, application: (id: String, name: String)?, website: String? = nil,
        calendar: Calendar
    ) {
        let website = website.flatMap(BrowserDomain.normalize)
        var cursor = start
        while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor) {
            let stop = min(end, day.end)
            let seconds = stop.timeIntervalSince(cursor)
            guard seconds > 0 else { break }
            days[day.start, default: Day()].total += seconds
            if let application {
                var entry =
                    days[day.start]?.applications[application.id]
                    ?? Application(id: application.id, name: application.name, seconds: 0)
                entry.name = application.name
                entry.seconds += seconds
                days[day.start]?.applications[application.id] = entry
            }
            if let website { days[day.start]?.recordWebsite(website, seconds: seconds) }
            cursor = stop
        }
    }

    @discardableResult
    public mutating func prune(before cutoff: Date) -> Bool {
        let previousCount = days.count
        days = days.filter { $0.key >= cutoff }
        return days.count < previousCount
    }
}
