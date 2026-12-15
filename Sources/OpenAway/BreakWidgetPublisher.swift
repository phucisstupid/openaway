import Foundation
import OpenAwayCore
import WidgetKit

@MainActor
final class BreakWidgetPublisher {
    private let destination: URL?
    private let reloadTimelines: @MainActor () -> Void
    private var lastSnapshot: BreakWidgetSnapshot?
    private var pendingSnapshot: BreakWidgetSnapshot?
    private var retryAfter = Date.distantPast
    private var retryTask: Task<Void, Never>?

    convenience init() {
        self.init(destination: Self.defaultDestination())
    }

    init(
        destination: URL?,
        reloadTimelines: @escaping @MainActor () -> Void = {
            WidgetCenter.shared.reloadTimelines(ofKind: BreakWidgetSnapshot.kind)
        }
    ) {
        self.destination = destination
        self.reloadTimelines = reloadTimelines
    }

    private static func defaultDestination() -> URL? {
        guard
            let extensionURL = Bundle.main.builtInPlugInsURL?
                .appendingPathComponent(BreakWidgetSnapshot.extensionName),
            FileManager.default.fileExists(atPath: extensionURL.path)
        else { return nil }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(BreakWidgetSnapshot.relativePath)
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
        retryTask?.cancel()
        retryTask = nil
        retryAfter = .distantPast
        pendingSnapshot = nil
        write(BreakWidgetSnapshot(status: .unavailable), bypassBackoff: true)
    }

    private func write(_ snapshot: BreakWidgetSnapshot, bypassBackoff: Bool = false) {
        guard let destination else { return }
        guard snapshot != lastSnapshot else {
            pendingSnapshot = nil
            retryAfter = .distantPast
            retryTask?.cancel()
            retryTask = nil
            return
        }
        let now = Date()
        let statusChanged = snapshot.status != (pendingSnapshot?.status ?? lastSnapshot?.status)
        let backoffElapsed = now >= retryAfter || retryAfter > now.addingTimeInterval(2)
        guard bypassBackoff || statusChanged || backoffElapsed else {
            pendingSnapshot = snapshot
            scheduleRetryIfNeeded()
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: destination, options: .atomic)
            lastSnapshot = snapshot
            pendingSnapshot = nil
            retryAfter = .distantPast
            retryTask?.cancel()
            retryTask = nil
            reloadTimelines()
        } catch {
            // Retry shortly on transient write errors; critical phase transitions retry immediately.
            pendingSnapshot = snapshot
            retryAfter = now.addingTimeInterval(2)
            if !bypassBackoff { scheduleRetryIfNeeded() }
        }
    }

    static func smokeCheck() -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OpenAway-widget-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("break-widget.v1.json")
        var reloads = 0
        let publisher = BreakWidgetPublisher(destination: file) { reloads += 1 }
        let now = Date()
        var engine = BreakEngine(settings: AppSettings(), now: now)
        publisher.publish(engine: engine, stopped: false, scheduledDate: nil)
        guard reloads == 1,
            let initialData = try? Data(contentsOf: file),
            let initial = try? JSONDecoder().decode(BreakWidgetSnapshot.self, from: initialData),
            initial.status == .focusing, initial.deadline != nil
        else { return false }
        _ = engine.pause(now: now.addingTimeInterval(1))
        publisher.publish(engine: engine, stopped: false, scheduledDate: now.addingTimeInterval(300))
        guard reloads == 2,
            let pausedData = try? Data(contentsOf: file),
            let paused = try? JSONDecoder().decode(BreakWidgetSnapshot.self, from: pausedData),
            paused.status == .paused, paused.deadline == nil
        else { return false }
        publisher.retryAfter = Date().addingTimeInterval(30)
        publisher.stop()
        guard reloads == 3,
            let stoppedData = try? Data(contentsOf: file),
            let stopped = try? JSONDecoder().decode(BreakWidgetSnapshot.self, from: stoppedData),
            stopped.status == .unavailable, stopped.deadline == nil
        else { return false }

        // A failing write respects the retry backoff for repeated pulses of the same status,
        // bypasses backoff on a new phase transition, and recovers from backward clock jumps.
        let blocker = directory.appendingPathComponent("blocker")
        guard (try? Data("x".utf8).write(to: blocker)) != nil else { return false }
        let blockedFile = blocker.appendingPathComponent("break-widget.v1.json")
        var failingReloads = 0
        let failing = BreakWidgetPublisher(destination: blockedFile) { failingReloads += 1 }
        defer { failing.stop() }
        let focusing = BreakEngine(settings: AppSettings(), now: now)
        failing.publish(engine: focusing, stopped: false, scheduledDate: nil)
        guard failingReloads == 0, failing.pendingSnapshot?.status == .focusing else { return false }
        let pinnedRetry = Date().addingTimeInterval(1.5)
        failing.retryAfter = pinnedRetry
        failing.publish(engine: focusing, stopped: false, scheduledDate: nil)
        guard failingReloads == 0, failing.retryAfter == pinnedRetry else { return false }
        try? FileManager.default.removeItem(at: blocker)
        failing.publish(engine: engine, stopped: false, scheduledDate: nil)
        guard failingReloads == 1, failing.pendingSnapshot == nil else { return false }
        failing.publish(engine: focusing, stopped: false, scheduledDate: nil)
        guard failingReloads == 2 else { return false }
        failing.retryAfter = Date().addingTimeInterval(30)
        failing.publish(engine: focusing, stopped: false, scheduledDate: now.addingTimeInterval(600))
        return failingReloads == 3
    }

    private func scheduleRetryIfNeeded() {
        guard retryTask == nil, destination != nil else { return }
        let delay = min(2, max(0.25, retryAfter.timeIntervalSinceNow))
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            if let pending = self.pendingSnapshot {
                self.write(pending, bypassBackoff: true)
            }
        }
    }
}
