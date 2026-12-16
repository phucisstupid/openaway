import CoreGraphics
import Foundation

struct RecordingAwareness: Equatable {
    var manualModeEnabled = false
    var isDisplayMirrored = false
    private var reportedSessionIDs = Set<String>()

    var hasReportedSessions: Bool { !reportedSessionIDs.isEmpty }
    var reportedSessionNames: [String] {
        reportedSessionIDs.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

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
        var capacity = Int(count) + 4
        for _ in 0..<4 {
            var displays = [CGDirectDisplayID](repeating: 0, count: capacity)
            var returned: UInt32 = 0
            guard CGGetOnlineDisplayList(UInt32(capacity), &displays, &returned) == .success else { return false }
            if Int(returned) < capacity {
                return displays.prefix(Int(returned)).contains { CGDisplayIsInMirrorSet($0) != 0 }
            }
            capacity *= 2
        }
        return false
    }
}

@MainActor
final class DisplayConfigurationObserver {
    private let handler: @MainActor @Sendable () -> Void
    nonisolated(unsafe) private var registrationID: Int?

    init(active: Bool = true, handler: @escaping @MainActor @Sendable () -> Void) {
        self.handler = handler
        if active {
            registrationID = DisplayReconfigurationRegistry.shared.register(handler)
        }
    }

    func setActive(_ active: Bool) {
        if active {
            guard registrationID == nil else { return }
            registrationID = DisplayReconfigurationRegistry.shared.register(handler)
        } else if let currentID = registrationID {
            registrationID = nil
            DisplayReconfigurationRegistry.shared.unregister(currentID)
        }
    }

    func invalidate() {
        setActive(false)
    }

    deinit {
        if let registrationID {
            DisplayReconfigurationRegistry.shared.unregister(registrationID)
        }
    }
}

private final class DisplayReconfigurationRegistry: @unchecked Sendable {
    static let shared = DisplayReconfigurationRegistry()

    private let lock = NSLock()
    private var nextID = 1
    private var handlers: [Int: @MainActor @Sendable () -> Void] = [:]

    func register(_ handler: @escaping @MainActor @Sendable () -> Void) -> Int? {
        let id: Int = lock.withLock {
            let current = nextID
            nextID += 1
            handlers[current] = handler
            return current
        }
        let status = CGDisplayRegisterReconfigurationCallback(
            displayReconfigurationCallback, UnsafeMutableRawPointer(bitPattern: id))
        guard status == .success else {
            lock.withLock { _ = handlers.removeValue(forKey: id) }
            return nil
        }
        return id
    }

    func unregister(_ id: Int) {
        let removed: Bool = lock.withLock { handlers.removeValue(forKey: id) != nil }
        guard removed else { return }
        CGDisplayRemoveReconfigurationCallback(
            displayReconfigurationCallback, UnsafeMutableRawPointer(bitPattern: id))
    }

    func notify(_ id: Int) {
        let handler: (@MainActor @Sendable () -> Void)? = lock.withLock { handlers[id] }
        guard let handler else { return }
        Task { @MainActor in handler() }
    }
}

private func displayReconfigurationCallback(
    _ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ userInfo: UnsafeMutableRawPointer?
) {
    guard !flags.contains(.beginConfigurationFlag), let userInfo else { return }
    DisplayReconfigurationRegistry.shared.notify(Int(bitPattern: userInfo))
}

enum RecordingSessionError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? { "Use a recording session name of 1 to 80 characters." }
}
