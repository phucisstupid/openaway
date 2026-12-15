import Foundation

public struct CustomWellnessReminder: Codable, Equatable, Identifiable, Sendable {
    public enum Tone: String, Codable, CaseIterable, Sendable {
        case none, glass, ping, tink
    }

    public static let limit = 20

    public let id: UUID
    public var message = ""
    public var icon = "leaf"
    public var intervalMinutes = 30
    public var isEnabled = true
    public var showsOnScreen = true
    public var tone: Tone = .none
    public var appearance = WellnessReminderAppearance()

    public init(id: UUID = UUID()) {
        self.id = id
    }

    public mutating func normalize() {
        message = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        if message.isEmpty { message = "Take a breath." }
        icon = String(icon.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        if icon.isEmpty { icon = "leaf" }
        intervalMinutes = min(max(intervalMinutes, 1), 180)
        if tone == .none { showsOnScreen = true }
    }

    private enum CodingKeys: String, CodingKey {
        case id, message, icon, intervalMinutes, isEnabled, showsOnScreen, tone, appearance
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID())
        message = (try? values.decodeIfPresent(String.self, forKey: .message)) ?? message
        icon = (try? values.decodeIfPresent(String.self, forKey: .icon)) ?? icon
        intervalMinutes = (try? values.decodeIfPresent(Int.self, forKey: .intervalMinutes)) ?? intervalMinutes
        isEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? isEnabled
        showsOnScreen = (try? values.decodeIfPresent(Bool.self, forKey: .showsOnScreen)) ?? showsOnScreen
        appearance = (try? values.decodeIfPresent(WellnessReminderAppearance.self, forKey: .appearance)) ?? appearance
        if let rawTone = try? values.decodeIfPresent(String.self, forKey: .tone) {
            tone = Tone(rawValue: rawTone) ?? tone
        }
        normalize()
    }
}
