import Foundation

public struct ScreenTimeLog: Codable, Sendable {
    public struct Application: Codable, Identifiable, Sendable {
        public let id: String
        public var name: String
        public var seconds: TimeInterval

        public init(id: String, name: String, seconds: TimeInterval) {
            self.id = id
            self.name = name
            self.seconds = seconds.isFinite ? max(0, seconds) : 0
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, seconds
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let id = try values.decode(String.self, forKey: .id)
            let name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? id
            let seconds = (try? values.decodeIfPresent(TimeInterval.self, forKey: .seconds)) ?? 0
            self.init(id: id, name: name, seconds: seconds)
        }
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
            if let savedTotal = try? values.decodeIfPresent(TimeInterval.self, forKey: .total) {
                total = savedTotal.isFinite ? max(0, savedTotal) : 0
            } else {
                let legacyHours = try? values.decodeIfPresent(
                    LossyPairDictionary<Date, TimeInterval>.self, forKey: .hours)
                total = legacyHours?.values.values.filter { $0.isFinite && $0 > 0 }.reduce(0, +) ?? 0
            }
            applications =
                (try? values.decodeIfPresent(LossyDictionary<Application>.self, forKey: .applications))?.values ?? [:]
            if let websites =
                (try? values.decodeIfPresent(LossyDictionary<TimeInterval>.self, forKey: .websiteSeconds))?
                .values
            {
                websiteSeconds = websites.compactMapValues { $0.isFinite ? max(0, $0) : nil }
            }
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

    private enum CodingKeys: String, CodingKey {
        case days
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        days = (try? values.decodeIfPresent(LossyPairDictionary<Date, Day>.self, forKey: .days))?.values ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(days, forKey: .days)
    }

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
