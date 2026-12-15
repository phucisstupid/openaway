import AppKit
import WinkCore

@MainActor
final class ScreenTimeTracker {
    private(set) var log: ScreenTimeLog
    private let file: URL?
    private var retentionDay: Date?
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
        preservesExistingFile = false
        dirty = true
        save()
    }

    func save(now: Date = Date()) {
        lastSavedAt = now
        guard dirty, !preservesExistingFile, let file else { return }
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
