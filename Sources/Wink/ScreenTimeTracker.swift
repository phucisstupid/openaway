import AppKit
import WinkCore

/// Serializes asynchronous and synchronous disk writes for `ScreenTimeTracker` on a utility queue
/// while tracking in-flight async failures so a synchronous `save()` on quit always retries them.
private final class ScreenTimeIO: @unchecked Sendable {
    let queue = DispatchQueue(label: "org.wink.screen-time.io", qos: .utility)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var lastAsyncWriteFailed = false
    private let encoder = JSONEncoder()

    func nextGeneration() -> UInt64 {
        lock.withLock {
            generation &+= 1
            return generation
        }
    }

    func isCurrent(_ candidate: UInt64) -> Bool {
        lock.withLock { generation == candidate }
    }

    func recordAsyncResult(generation candidate: UInt64, failed: Bool) {
        lock.withLock {
            guard generation == candidate else { return }
            lastAsyncWriteFailed = failed
        }
    }

    func consumeAsyncFailure() -> Bool {
        lock.withLock {
            let failed = lastAsyncWriteFailed
            lastAsyncWriteFailed = false
            return failed
        }
    }

    func clearAsyncFailure() {
        lock.withLock { lastAsyncWriteFailed = false }
    }

    func writeNow(_ log: ScreenTimeLog, to file: URL) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(log)
        try data.write(to: file, options: .atomic)
    }
}

@MainActor
final class ScreenTimeTracker {
    private struct DayBounds {
        let calendar: Calendar
        let start: Date
        let end: Date
    }

    private(set) var log: ScreenTimeLog
    private(set) var revision: UInt64 = 0

    private let file: URL?
    private let io = ScreenTimeIO()
    private var cachedDayBounds: DayBounds?
    private var lastSavedAt = Date()
    private var dirty = false
    private var preservesExistingFile = false

    init(directory: URL?) {
        file = directory?.appendingPathComponent("screen-time.json")
        if let file {
            do {
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                log = try JSONDecoder().decode(ScreenTimeLog.self, from: data)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                log = ScreenTimeLog()
            } catch {
                log = ScreenTimeLog()
                preservesExistingFile = true
                NSLog("Could not load Wink screen time: %@", error.localizedDescription)
            }
        } else {
            log = ScreenTimeLog()
        }
        let now = Date()
        let calendar = Calendar.current
        prune(now: now, calendar: calendar)
        updateDayBounds(for: now, calendar: calendar)
    }

    func sample(
        now: Date,
        recordedEnd: Date? = nil,
        elapsed: TimeInterval,
        tracking: Bool,
        perApp: Bool,
        browser: BrowserBridge?,
        calendar: Calendar,
        appOverride: (bundleID: String, name: String)? = nil,
        respectNilOverride: Bool = false
    ) {
        if !tracking && !dirty && log.isEmpty { return }
        if let bounds = cachedDayBounds, bounds.calendar == calendar, now >= bounds.start, now < bounds.end {
            // Same day; skip pruning and day-interval recalculation.
        } else {
            prune(now: now, calendar: calendar)
            updateDayBounds(for: now, calendar: calendar)
        }
        if tracking && elapsed.isFinite && elapsed > 0 {
            let end = recordedEnd ?? now
            let start = end.addingTimeInterval(-elapsed)
            let bundleID: String?
            let appName: String?
            if let appOverride {
                bundleID = appOverride.bundleID
                appName = appOverride.name
            } else if respectNilOverride {
                bundleID = nil
                appName = nil
            } else if perApp || browser != nil {
                let foreground = FrontmostAppCache.shared.current
                bundleID = foreground.bundleIdentifier
                appName = foreground.localizedName ?? bundleID
            } else {
                bundleID = nil
                appName = nil
            }
            let app: (id: String, name: String)? =
                if perApp, let bundleID {
                    (bundleID, appName ?? bundleID)
                } else {
                    nil
                }
            let website = bundleID.flatMap {
                browser?.activeDomainSample(bundleID: $0, now: now, recordedEnd: recordedEnd)
            }
            log.record(
                from: start, to: end, application: app, website: website?.hostname, websiteSince: website?.changedAt,
                calendar: calendar)
            dirty = true
            revision &+= 1
        }
        if dirty && abs(now.timeIntervalSince(lastSavedAt)) >= 60 {
            flushAsync(now: now)
        }
    }

    func clear() {
        log = ScreenTimeLog()
        preservesExistingFile = false
        dirty = true
        revision &+= 1
        save()
    }

    func save(now: Date = Date()) {
        lastSavedAt = now
        guard !preservesExistingFile, let file else { return }
        if !dirty {
            io.queue.sync {}
            guard io.consumeAsyncFailure() else { return }
            dirty = true
        }
        let snapshot = log
        _ = io.nextGeneration()
        io.clearAsyncFailure()
        do {
            try io.queue.sync {
                try io.writeNow(snapshot, to: file)
            }
            dirty = false
        } catch {
            NSLog("Could not save Wink screen time: %@", error.localizedDescription)
        }
    }

    private func flushAsync(now: Date) {
        lastSavedAt = now
        guard dirty, !preservesExistingFile, let file else { return }
        let snapshot = log
        let generation = io.nextGeneration()
        io.clearAsyncFailure()
        dirty = false
        let io = self.io
        io.queue.async { [weak self] in
            guard io.isCurrent(generation) else { return }
            do {
                try io.writeNow(snapshot, to: file)
                io.recordAsyncResult(generation: generation, failed: false)
            } catch {
                io.recordAsyncResult(generation: generation, failed: true)
                NSLog("Could not save Wink screen time: %@", error.localizedDescription)
                Task { @MainActor [weak self] in
                    if let self, io.isCurrent(generation) {
                        self.dirty = true
                    }
                }
            }
        }
    }

    private func updateDayBounds(for date: Date, calendar: Calendar) {
        if let interval = calendar.dateInterval(of: .day, for: date) {
            cachedDayBounds = DayBounds(calendar: calendar, start: interval.start, end: interval.end)
        } else {
            cachedDayBounds = nil
        }
    }

    private func prune(now: Date, calendar: Calendar) {
        if let cutoff = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now)) {
            if log.prune(before: cutoff, calendar: calendar) {
                dirty = true
                revision &+= 1
            }
        }
    }
}
