import Foundation

public struct BreakWidgetSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case focusing, preparing, waiting, resting, completed, paused, stopped, unavailable
        public var showsCountdown: Bool { self == .focusing || self == .preparing || self == .resting }
    }
    public static let (kind, extensionName) = ("org.wink.Wink.break-status", "WinkWidget.appex")
    public static let relativePath = "Library/Application Support/org.wink.Wink/break-widget.v1.json"
    public static let launchURL = URL(string: "wink://timer")
    public let status: Status
    public let deadline: Date?
    public init(status s: Status, deadline d: Date? = nil) { (status, deadline) = (s, s.showsCountdown ? d : nil) }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let s = try c.decode(Status.self, forKey: .status)
        self.init(status: s, deadline: try c.decodeIfPresent(Date.self, forKey: .deadline))
    }
    public func display(at d: Date) -> Self {
        !status.showsCountdown || deadline.map { $0 > d } == true ? self : Self(status: .unavailable)
    }
}
