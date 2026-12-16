import Foundation
import WidgetKit
import WinkCore

@MainActor
final class BreakWidgetPublisher {
    private let destination: URL?
    private let reloadTimelines: @MainActor () -> Void
    private let encoder = JSONEncoder()
    private var lastSnapshot: BreakWidgetSnapshot?
    private var pendingSnapshot: BreakWidgetSnapshot?
    private var retryAfter = Date.distantPast
    private var retryAttempt = 0
    private var retriesExhausted = false
    private var retryGeneration: UInt64 = 0
    private var retryTask: Task<Void, Never>?
    private var directoryCreated = false
    private static let retryDelays: [TimeInterval] = [2, 4, 8, 16]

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
        guard destination != nil else { return }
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
        clearPendingRetry()
        write(BreakWidgetSnapshot(status: .unavailable), bypassBackoff: true, allowRetry: false)
    }

    private func cancelRetryTask() {
        retryGeneration &+= 1
        retryTask?.cancel()
        retryTask = nil
    }

    private func clearPendingRetry() {
        cancelRetryTask()
        retryAfter = .distantPast
        retryAttempt = 0
        retriesExhausted = false
        pendingSnapshot = nil
    }

    private var backoffWindow: TimeInterval {
        Self.retryDelays[max(0, retryAttempt - 1)]
    }

    private func write(
        _ snapshot: BreakWidgetSnapshot,
        bypassBackoff: Bool = false,
        allowRetry: Bool = true,
        now: Date = Date()
    ) {
        guard let destination else { return }
        if snapshot == lastSnapshot {
            if pendingSnapshot != nil || retryTask != nil || retryAfter != .distantPast || retriesExhausted {
                clearPendingRetry()
            }
            return
        }
        let snapshotChanged = pendingSnapshot.map { $0 != snapshot } ?? false
        let statusChanged = snapshot.status != (pendingSnapshot?.status ?? lastSnapshot?.status)
        if !bypassBackoff && !snapshotChanged && !statusChanged {
            if retriesExhausted { return }
            let backoffElapsed = now >= retryAfter || retryAfter > now.addingTimeInterval(backoffWindow)
            guard backoffElapsed else {
                pendingSnapshot = snapshot
                return
            }
        }
        cancelRetryTask()
        if snapshotChanged || statusChanged {
            retryAttempt = 0
            retriesExhausted = false
        }
        do {
            let payload = try encoder.encode(snapshot)
            if directoryCreated {
                do {
                    try payload.write(to: destination, options: .atomic)
                } catch {
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try payload.write(to: destination, options: .atomic)
                }
            } else {
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try payload.write(to: destination, options: .atomic)
                directoryCreated = true
            }
            lastSnapshot = snapshot
            clearPendingRetry()
            reloadTimelines()
        } catch {
            // Retry failed writes with bounded backoff. Distinct snapshots get a fresh recovery opportunity.
            directoryCreated = false
            pendingSnapshot = snapshot
            let shouldRetry = allowRetry && retryAttempt < Self.retryDelays.count
            if shouldRetry {
                retryAttempt += 1
                retriesExhausted = false
                retryAfter = now.addingTimeInterval(backoffWindow)
                scheduleRetryIfNeeded(now: now)
            } else {
                retriesExhausted = true
                retryAfter = now.addingTimeInterval(backoffWindow)
            }
        }
    }

    static func smokeCheck() -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Wink-widget-\(UUID())")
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
        // Publishing an identical snapshot is a fast no-op.
        publisher.publish(engine: engine, stopped: false, scheduledDate: nil)
        guard reloads == 1 else { return false }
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
        // A backward clock jump while retries remain recovers without waiting for the stale retryAfter.
        try? FileManager.default.removeItem(at: blocker)
        failing.retryAfter = Date().addingTimeInterval(30)
        failing.publish(engine: focusing, stopped: false, scheduledDate: nil)
        guard failingReloads == 1, failing.pendingSnapshot == nil, failing.retryAttempt == 0 else { return false }
        // A phase transition also bypasses backoff immediately.
        guard (try? FileManager.default.removeItem(at: blocker)) != nil,
            (try? Data("x".utf8).write(to: blocker)) != nil
        else { return false }
        failing.publish(engine: focusing, stopped: false, scheduledDate: now.addingTimeInterval(300))
        guard failingReloads == 1, failing.pendingSnapshot?.status == .focusing else { return false }
        try? FileManager.default.removeItem(at: blocker)
        failing.publish(engine: engine, stopped: false, scheduledDate: nil)
        guard failingReloads == 2, failing.pendingSnapshot == nil else { return false }
        failing.publish(engine: focusing, stopped: false, scheduledDate: nil)
        guard failingReloads == 3 else { return false }
        failing.retryAfter = Date().addingTimeInterval(30)
        failing.publish(engine: focusing, stopped: false, scheduledDate: now.addingTimeInterval(600))
        guard failingReloads == 4 else { return false }

        // Exhausting all 4 retries strictly bounds identical snapshots (no writes or retries even after backoff),
        // while a distinct deadline for the same .focusing status recovers immediately once storage is healthy.
        guard (try? FileManager.default.removeItem(at: blocker)) != nil,
            (try? Data("x".utf8).write(to: blocker)) != nil
        else { return false }
        let failedFocus = BreakWidgetSnapshot(status: .focusing, deadline: now.addingTimeInterval(900))
        failing.write(failedFocus, now: now)
        guard failing.retryAttempt == 1, !failing.retriesExhausted, failing.retryTask != nil else { return false }
        for expectedAttempt in 2...Self.retryDelays.count {
            failing.write(failedFocus, bypassBackoff: true, now: now)
            guard failing.retryAttempt == expectedAttempt, !failing.retriesExhausted, failing.retryTask != nil else {
                return false
            }
        }
        failing.write(failedFocus, bypassBackoff: true, now: now)
        guard failing.retryAttempt == Self.retryDelays.count, failing.retriesExhausted, failing.retryTask == nil else {
            return false
        }
        let exhaustedRetryAfter = failing.retryAfter
        try? FileManager.default.removeItem(at: blocker)
        // Identical snapshot must not trigger new writes or retries before backoff, after backoff, or on clock jump.
        failing.write(failedFocus, now: now)
        failing.write(failedFocus, now: exhaustedRetryAfter.addingTimeInterval(30))
        failing.write(failedFocus, now: now.addingTimeInterval(-60))
        guard failingReloads == 4, failing.retryTask == nil, failing.retriesExhausted,
            failing.retryAfter == exhaustedRetryAfter
        else { return false }

        // Snooze/restart changes deadline while keeping .focusing status and active retryAfter: must publish now.
        let snoozedDeadline = now.addingTimeInterval(1500)
        failing.publish(engine: focusing, stopped: false, scheduledDate: snoozedDeadline)
        guard failingReloads == 5, failing.retryAttempt == 0, !failing.retriesExhausted,
            failing.pendingSnapshot == nil, failing.retryTask == nil,
            let recoveredData = try? Data(contentsOf: blockedFile),
            let recovered = try? JSONDecoder().decode(BreakWidgetSnapshot.self, from: recoveredData),
            recovered == BreakWidgetSnapshot(status: .focusing, deadline: snoozedDeadline)
        else { return false }

        // A distinct deadline arriving while storage is still broken receives one fresh, strictly bounded retry budget.
        guard (try? FileManager.default.removeItem(at: blocker)) != nil,
            (try? Data("x".utf8).write(to: blocker)) != nil
        else { return false }
        let brokenFocus = BreakWidgetSnapshot(status: .focusing, deadline: now.addingTimeInterval(1800))
        failing.write(brokenFocus, now: now)
        for _ in 2...Self.retryDelays.count { failing.write(brokenFocus, bypassBackoff: true, now: now) }
        failing.write(brokenFocus, bypassBackoff: true, now: now)
        guard failing.retriesExhausted, failing.retryTask == nil else { return false }

        let distinctBrokenFocus = BreakWidgetSnapshot(status: .focusing, deadline: now.addingTimeInterval(2100))
        failing.write(distinctBrokenFocus, now: now)
        guard failing.pendingSnapshot == distinctBrokenFocus, failing.retryAttempt == 1,
            !failing.retriesExhausted, failing.retryTask != nil
        else { return false }
        for expectedAttempt in 2...Self.retryDelays.count {
            failing.write(distinctBrokenFocus, bypassBackoff: true, now: now)
            guard failing.retryAttempt == expectedAttempt, failing.retryTask != nil else { return false }
        }
        failing.write(distinctBrokenFocus, bypassBackoff: true, now: now)
        guard failing.retryAttempt == Self.retryDelays.count, failing.retriesExhausted, failing.retryTask == nil else {
            return false
        }
        failing.write(distinctBrokenFocus, now: failing.retryAfter.addingTimeInterval(60))
        guard failing.retryTask == nil, failing.retriesExhausted else { return false }

        // Reverting to the last published snapshot cancels pending retries; distinct snapshot mid-backoff recovers.
        let revertedPending = BreakWidgetSnapshot(status: .paused)
        failing.write(revertedPending, now: now)
        guard failing.retryTask != nil else { return false }
        failing.publish(engine: focusing, stopped: false, scheduledDate: snoozedDeadline)
        guard failingReloads == 5, failing.pendingSnapshot == nil, failing.retryTask == nil,
            failing.retryAttempt == 0, !failing.retriesExhausted
        else { return false }

        failing.write(revertedPending, now: now)
        guard failing.retryTask != nil else { return false }
        try? FileManager.default.removeItem(at: blocker)
        let midBackoffFocus = BreakWidgetSnapshot(status: .focusing, deadline: now.addingTimeInterval(2400))
        failing.write(midBackoffFocus, now: now)
        guard failingReloads == 6, failing.pendingSnapshot == nil, failing.retryTask == nil else { return false }

        // stop() cancels any pending retry task and never schedules a retry on failure.
        guard (try? FileManager.default.removeItem(at: blocker)) != nil,
            (try? Data("x".utf8).write(to: blocker)) != nil
        else { return false }
        failing.write(revertedPending, now: now)
        guard failing.retryTask != nil else { return false }
        failing.stop()
        return failing.retryTask == nil && failing.retriesExhausted && failing.pendingSnapshot?.status == .unavailable
    }

    private func scheduleRetryIfNeeded(now: Date = Date()) {
        guard retryTask == nil, destination != nil else { return }
        let delay = min(backoffWindow, max(0.25, retryAfter.timeIntervalSince(now)))
        retryGeneration &+= 1
        let generation = retryGeneration
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.retryGeneration == generation else { return }
            self.retryTask = nil
            if let pending = self.pendingSnapshot {
                self.write(pending, bypassBackoff: true)
            }
        }
    }
}
