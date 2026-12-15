import Foundation

public enum ShortcutAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case takeBreak, takeLongBreak, customBreak, pauseResume, snooze, skipUpcoming, restartCycle, showActivity

    public var id: String { rawValue }
}

public struct ShortcutBinding: Codable, Equatable, Sendable {
    public static let control: UInt32 = 1 << 0
    public static let option: UInt32 = 1 << 1
    public static let shift: UInt32 = 1 << 2
    public static let command: UInt32 = 1 << 3

    public let keyCode: UInt32
    public let modifiers: UInt32
    public let keyName: String

    public init(keyCode: UInt32, modifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    public var isValid: Bool {
        let commandAndShift = Self.command | Self.shift
        let usesCommandAndShift = modifiers & commandAndShift == commandAndShift
        return keyCode < 128 && modifiers <= 15
            && (usesCommandAndShift || modifiers & (Self.control | Self.option) != 0)
            && !keyName.isEmpty && keyName.count <= 12
    }

    public func matches(_ other: Self) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    public var label: String {
        let symbols = [(Self.control, "⌃"), (Self.option, "⌥"), (Self.shift, "⇧"), (Self.command, "⌘")]
        return symbols.filter { modifiers & $0.0 != 0 }.map(\.1).joined() + keyName
    }
}
