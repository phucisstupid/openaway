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
            let rawName = try? values.decodeIfPresent(String.self, forKey: .name)
            let name = (rawName?.isEmpty == false) ? rawName! : id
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

        fileprivate mutating func record(
            seconds: TimeInterval,
            application: (id: String, name: String)?,
            website: (hostname: String, seconds: TimeInterval)?
        ) {
            total += seconds
            if let application {
                if let index = applications.index(forKey: application.id) {
                    if !application.name.isEmpty {
                        applications.values[index].name = application.name
                    }
                    applications.values[index].seconds += seconds
                } else {
                    let name = application.name.isEmpty ? application.id : application.name
                    applications[application.id] = Application(id: application.id, name: name, seconds: seconds)
                }
            }
            if let website, website.seconds > 0 {
                recordWebsite(website.hostname, seconds: website.seconds)
            }
        }

        fileprivate mutating func recordWebsite(_ website: String, seconds: TimeInterval) {
            if websiteSeconds == nil {
                websiteSeconds = [website: seconds]
            } else {
                websiteSeconds?[website, default: 0] += seconds
            }
        }

        fileprivate mutating func merge(_ other: Day) {
            total += other.total
            applications.merge(other.applications) { current, incoming in
                Application(
                    id: current.id, name: incoming.name.isEmpty ? current.name : incoming.name,
                    seconds: current.seconds + incoming.seconds)
            }
            for (site, seconds) in other.websites {
                recordWebsite(site, seconds: seconds)
            }
        }
    }

    private static let civilDayKeyFormat = "utcCalendarDay"
    private static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private var days: [Date: Day] = [:]

    private enum CodingKeys: String, CodingKey {
        case days, dayKeyFormat
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try values.decode(LossyPairDictionary<Date, Day>.self, forKey: .days).values
        let format = try values.decodeIfPresent(String.self, forKey: .dayKeyFormat)
        if format == Self.civilDayKeyFormat {
            days = decoded
        } else if let format {
            throw DecodingError.dataCorruptedError(
                forKey: .dayKeyFormat, in: values, debugDescription: "Unsupported dayKeyFormat: \(format)")
        } else {
            days = decoded.sorted { $0.key < $1.key }.reduce(into: [:]) { migrated, entry in
                guard let key = Self.legacyDayKey(for: entry.key) else { return }
                migrated[key, default: Day()].merge(entry.value)
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.civilDayKeyFormat, forKey: .dayKeyFormat)
        try values.encode(days, forKey: .days)
    }

    public var isEmpty: Bool { days.isEmpty }

    public func day(containing date: Date, calendar: Calendar) -> Day {
        days[Self.dayKey(for: date, calendar: calendar)] ?? Day()
    }

    public mutating func record(
        from start: Date, to end: Date, application: (id: String, name: String)?, website: String? = nil,
        websiteSince: Date? = nil,
        calendar: Calendar
    ) {
        guard start < end,
            start.timeIntervalSinceReferenceDate.isFinite,
            end.timeIntervalSinceReferenceDate.isFinite
        else { return }
        let normalizedWebsite = website.flatMap(BrowserDomain.normalize)
        let websiteStart: Date? =
            if normalizedWebsite != nil {
                if let websiteSince {
                    websiteSince.timeIntervalSinceReferenceDate.isFinite && websiteSince < end
                        ? max(start, websiteSince) : nil
                } else {
                    start
                }
            } else {
                nil
            }
        var cursor = start
        while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor) {
            let stop = min(end, day.end)
            let seconds = stop.timeIntervalSince(cursor)
            guard seconds > 0 else { break }
            let key = Self.dayKey(for: day.start, calendar: calendar)
            let websiteChunk: (hostname: String, seconds: TimeInterval)? =
                if let normalizedWebsite, let websiteStart, websiteStart < stop {
                    (normalizedWebsite, stop.timeIntervalSince(max(cursor, websiteStart)))
                } else {
                    nil
                }
            days[key, default: Day()].record(seconds: seconds, application: application, website: websiteChunk)
            cursor = stop
        }
    }

    @discardableResult
    public mutating func prune(before cutoff: Date, calendar: Calendar) -> Bool {
        let cutoffKey = Self.dayKey(for: cutoff, calendar: calendar)
        let previousCount = days.count
        days = days.filter { $0.key >= cutoffKey }
        return days.count < previousCount
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> Date {
        // Shift the instant by its local UTC offset so UTC start-of-day matches its civil calendar date.
        let shifted = date.addingTimeInterval(TimeInterval(calendar.timeZone.secondsFromGMT(for: date)))
        return utcGregorian.startOfDay(for: shifted)
    }

    private static func legacyDayKey(for date: Date) -> Date? {
        let seconds = date.timeIntervalSinceReferenceDate
        guard seconds.isFinite else { return nil }
        // Legacy files stored local-midnight instants without a timezone.
        // Nearest UTC midnight preserves UTC keys and offsets strictly inside (-12h, +12h).
        let daySeconds: TimeInterval = 86_400
        let nearestMidnight = floor((seconds + daySeconds / 2) / daySeconds) * daySeconds
        return Date(timeIntervalSinceReferenceDate: nearestMidnight)
    }
}
