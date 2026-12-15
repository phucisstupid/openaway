import Foundation

public struct BreakPresentationSettings: Codable, Equatable, Sendable {
    private static let defaultLongBreakMessage = "Stand up and stretch"

    public enum Timer: String, Codable, CaseIterable, Sendable {
        case countdown, progress, hidden
    }

    public var timer: Timer = .countdown
    public var showsClock = true
    public var showsTitle = true
    public var longBreakMessage = BreakPresentationSettings.defaultLongBreakMessage
    public var display = "all"
    public var holdUntilEnded = false
    public var strictLockoutEnabled = false

    public init() {}

    mutating func normalize() {
        longBreakMessage = String(longBreakMessage.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        if longBreakMessage.isEmpty { longBreakMessage = Self.defaultLongBreakMessage }
        if display != "all" && display != "active" { display = UUID(uuidString: display)?.uuidString ?? "all" }
    }

    enum LegacyTitleKey: String, CodingKey {
        case randomShortTitles, randomLongTitles, shortTitles, longTitles
    }

    static func legacyTitle(in values: KeyedDecodingContainer<LegacyTitleKey>, for kind: BreakKind) -> String? {
        let enabled: LegacyTitleKey = kind == .long ? .randomLongTitles : .randomShortTitles
        let key: LegacyTitleKey = kind == .long ? .longTitles : .shortTitles
        guard (try? values.decode(Bool.self, forKey: enabled)) == true,
            let titles = try? values.decode([String].self, forKey: key)
        else { return nil }
        return titles.lazy.map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        }.first { !$0.isEmpty }
    }

    private enum CodingKeys: String, CodingKey {
        case timer, showsClock, longBreakMessage, display, holdUntilEnded
        case strictLockoutEnabled
        case showsTitle
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let rawTimer = try? values.decodeIfPresent(String.self, forKey: .timer) {
            timer = Timer(rawValue: rawTimer) ?? timer
        }
        showsClock = (try? values.decodeIfPresent(Bool.self, forKey: .showsClock)) ?? showsClock
        showsTitle = (try? values.decodeIfPresent(Bool.self, forKey: .showsTitle)) ?? showsTitle
        longBreakMessage = (try? values.decodeIfPresent(String.self, forKey: .longBreakMessage)) ?? longBreakMessage
        display = (try? values.decodeIfPresent(String.self, forKey: .display)) ?? display
        holdUntilEnded = (try? values.decodeIfPresent(Bool.self, forKey: .holdUntilEnded)) ?? holdUntilEnded
        strictLockoutEnabled =
            (try? values.decodeIfPresent(Bool.self, forKey: .strictLockoutEnabled)) ?? strictLockoutEnabled
        normalize()
        if longBreakMessage == Self.defaultLongBreakMessage || longBreakMessage == "Time to stretch.",
            let legacy = try? decoder.container(keyedBy: LegacyTitleKey.self),
            let title = Self.legacyTitle(in: legacy, for: .long)
        {
            longBreakMessage = title
        }
    }
}

public struct BreakSoundSettings: Codable, Equatable, Sendable {
    public enum Pair: String, Codable, CaseIterable, Sendable {
        case glass, light, soft
    }

    public var pair: Pair = .glass
    public var playsStart = false
    public var playsEnd = true
    public var volume = 0.5
    public var customStartName: String?
    public var customEndName: String?

    public init() {}

    mutating func normalize() {
        volume = volume.isFinite ? min(max(volume, 0), 1) : 1
    }

    private enum CodingKeys: String, CodingKey {
        case pair, playsStart, playsEnd, volume, customStartName, customEndName
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let rawPair = try? values.decodeIfPresent(String.self, forKey: .pair) {
            pair = Pair(rawValue: rawPair) ?? pair
        }
        playsStart = (try? values.decodeIfPresent(Bool.self, forKey: .playsStart)) ?? playsStart
        playsEnd = (try? values.decodeIfPresent(Bool.self, forKey: .playsEnd)) ?? playsEnd
        volume = (try? values.decodeIfPresent(Double.self, forKey: .volume)) ?? volume
        customStartName = try? values.decodeIfPresent(String.self, forKey: .customStartName)
        customEndName = try? values.decodeIfPresent(String.self, forKey: .customEndName)
        normalize()
    }
}
