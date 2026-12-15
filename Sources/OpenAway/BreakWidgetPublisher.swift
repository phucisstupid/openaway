import Foundation
import OpenAwayCore
import WidgetKit

@MainActor
final class BreakWidgetPublisher {
    private let destination: URL?
    private var lastSnapshot: BreakWidgetSnapshot?
    private var retryAfter = Date.distantPast

    init() {
        let extensionURL = Bundle.main.builtInPlugInsURL?
            .appendingPathComponent(BreakWidgetSnapshot.extensionName)
        if let extensionURL, FileManager.default.fileExists(atPath: extensionURL.path) {
            destination = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(BreakWidgetSnapshot.relativePath)
        } else {
            destination = nil
        }
    }

    func publish(engine: BreakEngine, stopped: Bool, scheduledDate: Date?) {
        let status: BreakWidgetSnapshot.Status
        switch engine.phase {
        case .focusing: status = .focusing
        case .preparing: status = engine.countdownDeadline == nil ? .waiting : .preparing
        case .resting: status = engine.isHoldingCompletedBreak ? .completed : .resting
        case .paused: status = stopped ? .stopped : .paused
        }
        write(BreakWidgetSnapshot(status: status, deadline: scheduledDate ?? engine.countdownDeadline))
    }

    func stop() {
        write(BreakWidgetSnapshot(status: .unavailable))
    }

    private func write(_ snapshot: BreakWidgetSnapshot) {
        guard let destination, snapshot != lastSnapshot, Date() >= retryAfter else { return }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: destination, options: .atomic)
            lastSnapshot = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: BreakWidgetSnapshot.kind)
        } catch {
            // Packaging or filesystem restrictions can leave the widget unavailable.
            retryAfter = Date().addingTimeInterval(30)
        }
    }
}
