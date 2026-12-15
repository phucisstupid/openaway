import AppKit
import WinkCore

@MainActor
final class ScreenTimeTracker {
    private(set) var log: ScreenTimeLog
    private let file: URL?
    private var retentionDay: Date?
    private var lastSavedAt = Date()
    private var dirty = false

    private static let maxLogBytes = 16 * 1024 * 1024

    init(directory: URL?) {
        file = directory?.appendingPathComponent("screen-time.json")
        if let file, let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: Self.maxLogBytes + 1),
                data.count <= Self.maxLogBytes,
                let saved = try? JSONDecoder().decode(ScreenTimeLog.self, from: data)
            {
                log = saved
            } else {
                log = ScreenTimeLog()
            }
        } else {
            log = ScreenTimeLog()
        }
        let now = Date()
        let calendar = Calendar.current
        prune(now: now, calendar: calendar)
        retentionDay = calendar.startOfDay(for: now)
    }

    func sample(
        now: Date, elapsed: TimeInterval, tracking: Bool, perApp: Bool, browser: BrowserBridge?, calendar: Calendar
    ) {
        let day = calendar.startOfDay(for: now)
        if retentionDay != day {
            prune(now: now, calendar: calendar)
            retentionDay = day
        }
        if tracking && elapsed > 0 {
            let start = now.addingTimeInterval(-elapsed)
            var app: (id: String, name: String)?
            var website: String?
            if perApp || browser != nil, let foreground = NSWorkspace.shared.frontmostApplication,
                let id = foreground.bundleIdentifier
            {
                if perApp { app = (id, foreground.localizedName ?? id) }
                website = browser?.activeDomain(bundleID: id, now: now)
            }
            log.record(from: start, to: now, application: app, website: website, calendar: calendar)
            dirty = true
        }
        if abs(now.timeIntervalSince(lastSavedAt)) >= 60 { save(now: now) }
    }

    func clear() {
        log = ScreenTimeLog()
        dirty = true
        save()
    }

    func save(now: Date = Date()) {
        lastSavedAt = now
        guard dirty, let file else { return }
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(log)
            try data.write(to: file, options: .atomic)
            dirty = false
        } catch {
            NSLog("Could not save Wink screen time: %@", error.localizedDescription)
        }
    }

    private func prune(now: Date, calendar: Calendar) {
        if let cutoff = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now)) {
            if log.prune(before: cutoff, calendar: calendar) { dirty = true }
        }
    }
}
