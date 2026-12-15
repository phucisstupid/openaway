import CoreGraphics
import Foundation

struct RecordingAwareness: Equatable {
    var manualModeEnabled = false
    var isDisplayMirrored = false
    private var reportedSessionIDs = Set<String>()

    var hasReportedSessions: Bool { !reportedSessionIDs.isEmpty }

    var pauseReason: String? {
        if manualModeEnabled { return "Recording Mode is on" }
        if hasReportedSessions { return "Recording session reported" }
        if isDisplayMirrored { return "Display is mirrored" }
        return nil
    }

    mutating func setReportedSession(_ rawID: String, active: Bool) throws {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 80, id.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw RecordingSessionError.invalidIdentifier
        }
        if active {
            reportedSessionIDs.insert(id)
        } else {
            reportedSessionIDs.remove(id)
        }
    }

    mutating func clearReportedSessions() {
        reportedSessionIDs.removeAll()
    }

    static func displayIsMirrored() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsInMirrorSet($0) != 0 }
    }
}

enum RecordingSessionError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? { "Use a recording session name of 1 to 80 characters." }
}
