import Foundation

public struct WellnessReminderAppearance: Codable, Equatable, Sendable {
    public enum Position: String, Codable, CaseIterable, Sendable {
        case center, topLeft, topCenter, topRight
    }

    public enum Size: String, Codable, CaseIterable, Sendable {
        case small, standard, large
    }

    public var position: Position = .center
    public var size: Size = .standard

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case position, size
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let rawPosition = try? values.decodeIfPresent(String.self, forKey: .position) {
            position = Position(rawValue: rawPosition) ?? position
        }
        if let rawSize = try? values.decodeIfPresent(String.self, forKey: .size) {
            size = Size(rawValue: rawSize) ?? size
        }
    }
}

public struct WellnessPresentationSettings: Codable, Equatable, Sendable {
    public var followsPointer = true
    public var blink = WellnessReminderAppearance()
    public var posture = WellnessReminderAppearance()
    public var blinkTone: CustomWellnessReminder.Tone = .none
    public var postureTone: CustomWellnessReminder.Tone = .none
    public var volume = 1.0

    public init() {}

    mutating func normalize() {
        volume = volume.isFinite ? min(max(volume, 0), 1) : 1
    }

    private enum CodingKeys: String, CodingKey {
        case followsPointer, blink, posture, blinkTone, postureTone, volume
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        followsPointer = (try? values.decodeIfPresent(Bool.self, forKey: .followsPointer)) ?? followsPointer
        blink = (try? values.decodeIfPresent(WellnessReminderAppearance.self, forKey: .blink)) ?? blink
        posture = (try? values.decodeIfPresent(WellnessReminderAppearance.self, forKey: .posture)) ?? posture
        if let rawTone = try? values.decodeIfPresent(String.self, forKey: .blinkTone) {
            blinkTone = CustomWellnessReminder.Tone(rawValue: rawTone) ?? blinkTone
        }
        if let rawTone = try? values.decodeIfPresent(String.self, forKey: .postureTone) {
            postureTone = CustomWellnessReminder.Tone(rawValue: rawTone) ?? postureTone
        }
        volume = (try? values.decodeIfPresent(Double.self, forKey: .volume)) ?? volume
        normalize()
    }
}
