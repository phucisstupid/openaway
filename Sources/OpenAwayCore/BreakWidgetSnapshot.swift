import Foundation

public struct BreakWidgetSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case focusing, preparing, waiting, resting, completed, paused, stopped, unavailable
    }

    public static let kind = "org.openaway.OpenAway.break-status"
    public static let extensionName = "OpenAwayWidget.appex"
    public static let relativePath = "Library/Application Support/org.openaway.OpenAway/break-widget.v1.json"
    public static let launchURL = URL(string: "openaway://timer")

    public let status: Status
    public let deadline: Date?

    public init(status: Status, deadline: Date? = nil) {
        self.status = status
        self.deadline = deadline
    }

    public func display(at date: Date) -> Self {
        if let deadline, deadline <= date { return Self(status: .unavailable) }
        return self
    }
}
