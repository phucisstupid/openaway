import Foundation

public struct BreakWidgetSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case focusing, preparing, waiting, resting, completed, paused, stopped, unavailable

        public var showsCountdown: Bool {
            switch self {
            case .focusing, .preparing, .resting: true
            case .waiting, .completed, .paused, .stopped, .unavailable: false
            }
        }
    }

    public static let kind = "org.openaway.OpenAway.break-status"
    public static let extensionName = "OpenAwayWidget.appex"
    public static let relativePath = "Library/Application Support/org.openaway.OpenAway/break-widget.v1.json"
    public static let launchURL = URL(string: "openaway://timer")

    public let status: Status
    public let deadline: Date?

    public init(status: Status, deadline: Date? = nil) {
        self.status = status
        self.deadline = status.showsCountdown ? deadline : nil
    }

    private enum CodingKeys: String, CodingKey {
        case status, deadline
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let status = try values.decode(Status.self, forKey: .status)
        let deadline = try values.decodeIfPresent(Date.self, forKey: .deadline)
        self.init(status: status, deadline: deadline)
    }

    public func display(at date: Date) -> Self {
        guard status.showsCountdown else { return Self(status: status) }
        guard let deadline, deadline > date else { return Self(status: .unavailable) }
        return self
    }
}
