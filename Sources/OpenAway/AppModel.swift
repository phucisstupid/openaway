import AppKit
import Combine
import CoreGraphics
import OpenAwayCore
import ServiceManagement
import UniformTypeIdentifiers

enum ReminderKind {
    case posture, blink

    var message: String { self == .posture ? "Relax your shoulders" : "Blink slowly" }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: AppSettings {
        didSet { settingsDidChange(oldValue: oldValue) }
    }
    @Published private(set) var engine: BreakEngine
    @Published private(set) var records: [BreakRecord] {
        didSet {
            completedDays = nil
            recentRecords = nil
        }
    }
    @Published var selectedPage = "general"
    @Published private(set) var isShowingWellnessReminder = false
    @Published private(set) var reminderKind: ReminderKind = .posture
    @Published private(set) var isReminderPreview = false
    @Published var launchAtLoginError: String?
    @Published private(set) var breakImage: NSImage?
    @Published private(set) var breakImageError: String?
    @Published private(set) var previewKind: BreakKind = .short
    @Published private(set) var isPreviewing = false
    @Published private(set) var escapeArmed = false

    weak var coordinator: AppDelegate?
    private let defaults: UserDefaults
    private let persists: Bool
    private let breakImageDirectory: URL
    private let activityMonitor = ActivityMonitor()
    private var timer: Timer?
    private var synchronizingSettings = false
    private(set) var manuallyPaused = false
    private var manualPauseUntil: Date?
    private var pausedDuringRest = false
    private var pausedForIdle = false
    private var isSleeping = false
    private var isDisplaySleeping = false
    private var isLocked = false
    private var lastPulse = Date()
    private var blinkElapsed: TimeInterval = 0
    private var postureElapsed: TimeInterval = 0
    private var reminderExpiresAt: Date?
    private var escapeExpiresAt: Date?
    private var completedDays: [Date: (count: Int, seconds: Int)]?
    private var historyCalendar: Calendar?
    private var recentRecords: [BreakRecord]?
    private var activityCalendar = Calendar.current
    private var activityDay = Date.distantPast

    init(defaults: UserDefaults = .standard, persists: Bool = true, breakImageDirectory: URL? = nil) {
        self.defaults = defaults
        self.persists = persists
        self.breakImageDirectory =
            breakImageDirectory
            ?? (persists
                ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("org.openaway.OpenAway", isDirectory: true)
                : FileManager.default.temporaryDirectory.appendingPathComponent(
                    "OpenAway-\(UUID().uuidString)", isDirectory: true))
        var restored =
            persists
            ? Self.decode(AppSettings.self, key: "settings.v1", defaults: defaults) ?? AppSettings() : AppSettings()
        restored.normalize()
        if persists {
            restored.launchAtLogin =
                SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval
        }
        settings = restored
        engine = BreakEngine(settings: restored)
        records = persists ? Self.decode([BreakRecord].self, key: "history.v1", defaults: defaults) ?? [] : []
        breakImage = Self.loadBreakImage(at: restored.breakImagePath)
        if persists && SMAppService.mainApp.status == .requiresApproval {
            launchAtLoginError = "Allow OpenAway in System Settings → General → Login Items."
        }
    }

    func begin() {
        guard timer == nil else { return }
        lastPulse = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pulse() }
        }
        if let timer {
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
        }
        pulse()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    var isShowingHeadsUp: Bool { engine.phase == .preparing && !isPreviewing }
    var completedToday: Int { completedCount(on: Date()) }
    var restedTodaySeconds: Int { completedHistory[Calendar.current.startOfDay(for: Date())]?.seconds ?? 0 }
    var recentBreaks: [BreakRecord] {
        if recentRecords == nil { recentRecords = Array(records.sorted { $0.date > $1.date }.prefix(8)) }
        return recentRecords ?? []
    }
    func completedCount(on date: Date) -> Int { completedHistory[Calendar.current.startOfDay(for: date)]?.count ?? 0 }

    private var completedHistory: [Date: (count: Int, seconds: Int)] {
        let calendar = Calendar.current
        if completedDays == nil || historyCalendar != calendar {
            completedDays = records.reduce(into: [:]) { days, record in
                guard record.completed else { return }
                let day = calendar.startOfDay(for: record.date)
                days[day, default: (0, 0)].count += 1
                days[day, default: (0, 0)].seconds += record.durationSeconds
            }
            historyCalendar = calendar
        }
        return completedDays ?? [:]
    }
    var streakDays: Int {
        let calendar = Calendar.current
        let dates = completedHistory
        var day = calendar.startOfDay(for: Date())
        if dates[day] == nil, let yesterday = calendar.date(byAdding: .day, value: -1, to: day) { day = yesterday }
        var count = 0
        while dates[day] != nil {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    var canSnooze: Bool {
        !isPreviewing && (engine.phase != .paused || (manuallyPaused && !pausedDuringRest))
    }

    var canStartBreak: Bool {
        !isPreviewing && (engine.phase == .focusing || engine.phase == .preparing)
    }

    func startBreak(kind: BreakKind = .short) {
        guard canStartBreak else { return }
        pausedForIdle = false
        dismissReminder()
        consume(engine.startBreak(now: Date(), kind: kind))
        refreshPresentation()
    }

    func snooze(minutes: Int) {
        guard canSnooze else { return }
        // Extending a paused focus timer preserves the user's pause intent.
        consume(engine.snooze(minutes: minutes, now: Date()))
        dismissReminder()
        refreshPresentation()
    }

    func skipBreak() {
        if isPreviewing {
            closePreview()
            return
        }
        guard engine.phase == .resting || engine.phase == .preparing else { return }
        consume(engine.skipBreak(now: Date()))
        dismissReminder()
        refreshPresentation()
    }

    func handleEscape(isRepeat: Bool = false, now: Date = Date()) {
        guard !isRepeat else { return }
        if isPreviewing {
            closePreview()
            return
        }
        guard engine.phase == .resting else { return }
        if let expiry = escapeExpiresAt, now < expiry {
            skipBreak()
        } else {
            escapeExpiresAt = now.addingTimeInterval(2)
            escapeArmed = true
        }
    }

    func togglePause() {
        guard !isPreviewing else { return }
        if manuallyPaused { resume() } else { pause(for: .untilResumed) }
    }

    func pause(for option: PauseOption, now: Date = Date()) {
        guard !isPreviewing, engine.phase != .paused else { return }
        manuallyPaused = true
        manualPauseUntil = option.deadline(from: now)
        synchronizePause(now: now)
        dismissReminder()
        refreshPresentation()
    }

    func resume() {
        manuallyPaused = false
        manualPauseUntil = nil
        synchronizePause(now: Date())
        refreshPresentation()
    }

    func resetSettings() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        settings = AppSettings()
    }
    func clearHistory() {
        records = []
        persistHistory()
    }
    func dismissReminder() {
        isShowingWellnessReminder = false
        isReminderPreview = false
        reminderExpiresAt = nil
        coordinator?.synchronizeReminder()
    }
    func previewReminder(_ kind: ReminderKind) {
        showReminder(kind, now: Date(), preview: true)
    }
    func showDashboard() { coordinator?.showDashboard() }

    func addExcludedApp() {
        let panel = NSOpenPanel()
        panel.title = "Pause when this app is active"
        panel.prompt = "Add App"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
            let id = Bundle(url: url)?.bundleIdentifier,
            id != Bundle.main.bundleIdentifier,
            !settings.excludedBundleIDs.contains(id)
        else { return }
        settings.excludedBundleIDs.append(id)
    }

    func removeExcludedApp(_ id: String) { settings.excludedBundleIDs.removeAll { $0 == id } }

    func chooseBreakImage() {
        breakImageError = nil
        let panel = NSOpenPanel()
        panel.title = "Choose a break picture"
        panel.prompt = "Choose Picture"
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try importBreakImage(from: url)
        } catch {
            breakImageError = "Could not use this picture. \(error.localizedDescription)"
        }
    }

    func importBreakImage(from url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let image = NSImage(data: data), image.isValid else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: breakImageDirectory, withIntermediateDirectories: true)
        let destination = breakImageDirectory.appendingPathComponent("break-background")
        try data.write(to: destination, options: .atomic)
        var updated = settings
        updated.breakImagePath = destination.path
        updated.breakImageName = url.lastPathComponent
        updated.breakTheme = "blurImage"
        settings = updated
        breakImage = image
        breakImageError = nil
    }

    func removeBreakImage() {
        var updated = settings
        updated.breakImagePath = nil
        updated.breakImageName = nil
        if updated.breakTheme == "blurImage" { updated.breakTheme = "blur" }
        settings = updated
        breakImageError = nil
    }

    func previewBreak(kind: BreakKind = .short) {
        // A preview only changes presentation. The real session continues untouched.
        guard engine.phase != .resting else {
            refreshPresentation()
            return
        }
        previewKind = kind
        isPreviewing = true
        dismissReminder()
        refreshPresentation()
    }

    func closePreview() {
        guard isPreviewing else { return }
        isPreviewing = false
        refreshPresentation()
    }

    func setSleeping(_ value: Bool) {
        isSleeping = value
        if value {
            closePreview()
            dismissReminder()
        }
        lastPulse = Date()
        synchronizePause(now: Date())
        refreshPresentation()
    }

    func setLocked(_ value: Bool) {
        isLocked = value
        if value {
            closePreview()
            dismissReminder()
        }
        lastPulse = Date()
        synchronizePause(now: Date())
        refreshPresentation()
    }

    func setDisplaySleeping(_ value: Bool) {
        isDisplaySleeping = value
        if value {
            closePreview()
            dismissReminder()
        }
        lastPulse = Date()
        synchronizePause(now: Date())
        refreshPresentation()
    }

    func activeApplicationChanged() {
        synchronizePause(now: Date())
        refreshPresentation()
    }

    private func pulse(now: Date = Date(), inputIdleSeconds: TimeInterval? = nil) {
        let idle = inputIdleSeconds ?? Self.inputIdleSeconds
        let elapsed = max(0, min(now.timeIntervalSince(lastPulse), 2))
        lastPulse = now
        synchronizePause(now: now, inputIdleSeconds: idle)
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        if engine.phase != .paused {
            var updated = engine
            let events = updated.tick(now: now, allowAutomaticBreak: idle.isFinite && idle >= 3 && !isPreviewing)
            if updated.remainingSeconds != engine.remainingSeconds || updated.phase != engine.phase || !events.isEmpty {
                engine = updated
            }
            consume(events)
        }
        if activityCalendar != calendar || activityDay != day {
            // Activity totals still roll over while the timer stays paused.
            objectWillChange.send()
        }
        activityCalendar = calendar
        activityDay = day
        if engine.phase == .focusing && !isReminderPreview {
            blinkElapsed += elapsed
            postureElapsed += elapsed
            if !isShowingWellnessReminder && settings.postureReminderEnabled
                && postureElapsed >= Double(settings.postureIntervalMinutes * 60)
            {
                postureElapsed = 0
                showReminder(.posture, now: now)
            } else if !isShowingWellnessReminder && settings.blinkReminderEnabled
                && blinkElapsed >= Double(settings.blinkIntervalMinutes * 60)
            {
                blinkElapsed = 0
                showReminder(.blink, now: now)
            }
        }
        if let expiry = reminderExpiresAt, now >= expiry { dismissReminder() }
        if let expiry = escapeExpiresAt, now >= expiry {
            escapeExpiresAt = nil
            escapeArmed = false
        }
        refreshPresentation()
    }

    private static var inputIdleSeconds: TimeInterval {
        // Read activity timing only: no event tap, keystrokes, or input permission.
        // A held mouse button also counts as working, even while the pointer is still.
        let anyInput = CGEventType(rawValue: UInt32.max)!
        return inputIdleSeconds(
            pressedMouseButtons: NSEvent.pressedMouseButtons,
            secondsSinceLastInput: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput))
    }

    private static func inputIdleSeconds(pressedMouseButtons: Int, secondsSinceLastInput: TimeInterval) -> TimeInterval
    {
        pressedMouseButtons == 0 ? secondsSinceLastInput : 0
    }

    private func synchronizePause(now: Date, inputIdleSeconds: TimeInterval? = nil) {
        let idle = inputIdleSeconds ?? Self.inputIdleSeconds
        if let until = manualPauseUntil, now >= until {
            manuallyPaused = false
            manualPauseUntil = nil
        }
        let resting = engine.phase == .resting || (engine.phase == .paused && pausedDuringRest)
        var reason: String?
        if isSleeping || isDisplaySleeping {
            if !resting && settings.idlePauseEnabled { pausedForIdle = true }
            reason = "Computer is asleep"
        } else if isLocked {
            reason = "Screen is locked"
        } else if manuallyPaused {
            if let until = manualPauseUntil {
                let time = until.formatted(.dateTime.hour().minute())
                reason =
                    Calendar.current.isDate(until, inSameDayAs: now)
                    ? "Paused until \(time)" : "Paused until tomorrow at \(time)"
            } else {
                reason = "Paused"
            }
        } else if !resting, !settings.excludedBundleIDs.isEmpty,
            let active = NSWorkspace.shared.frontmostApplication,
            let id = active.bundleIdentifier,
            settings.excludedBundleIDs.contains(id)
        {
            reason = "Paused for \(active.localizedName ?? "an excluded app")"
        } else if !resting, let activity = activityMonitor.pauseReason(settings: settings, now: now) {
            reason = activity
        } else if !resting && settings.idlePauseEnabled {
            if idle.isFinite && idle >= Double(settings.idleThresholdMinutes * 60) {
                reason = "Away from your Mac"
                pausedForIdle = true
            }
        }
        if let reason {
            if engine.phase != .paused { pausedDuringRest = engine.phase == .resting }
            if engine.phase != .paused || engine.pauseReason != reason {
                consume(engine.pause(now: now, reason: reason, until: nil))
                dismissReminder()
            }
        } else if engine.phase == .paused {
            consume(
                engine.resume(
                    now: now, reset: pausedForIdle && settings.resetAfterIdle && !pausedDuringRest,
                    allowAutomaticBreak: idle.isFinite && idle >= 3 && !isPreviewing))
            pausedDuringRest = false
            pausedForIdle = false
        }
    }

    private func consume(_ events: [EngineEvent]) {
        for event in events {
            switch event {
            case .headsUp:
                // The advance notice follows the preparing phase, including waiting
                // at zero. It has no expiry and is restored after pauses or previews.
                dismissReminder()
            case .breakStarted:
                isPreviewing = false
                dismissReminder()
                blinkElapsed = 0
                if settings.soundEnabled { NSSound(named: NSSound.Name("Glass"))?.play() }
            case .breakFinished(let record):
                records.append(record)
                // Keep several years of ordinary daily use without unbounded storage.
                if records.count > 20_000 { records.removeFirst(records.count - 20_000) }
                persistHistory()
                if record.completed && settings.soundEnabled { NSSound(named: NSSound.Name("Pop"))?.play() }
            }
        }
    }

    private func showReminder(_ kind: ReminderKind, now: Date, preview: Bool = false) {
        guard !isPreviewing && engine.phase != .resting && (preview || engine.phase != .paused) else { return }
        reminderKind = kind
        isReminderPreview = preview
        isShowingWellnessReminder = true
        reminderExpiresAt = now.addingTimeInterval(1.5)
        coordinator?.synchronizeReminder()
    }

    static func smokeTestFailures() -> [String] {
        let checks = [
            ("Break history", historySmokeCheck()),
            ("Sleep and wake", sleepResetSmokeCheck()),
            ("Active timer", activePulseSmokeCheck()),
            ("Paused timer", pausedPulseSmokeCheck()),
            ("Timer controls", timerControlsSmokeCheck()),
            ("Reminder expiry", reminderSmokeCheck()),
            ("Short and long break previews", previewKindSmokeCheck()),
        ]
        return checks.compactMap { name, passed in passed ? nil : name }
    }

    private static func timerControlsSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.idlePauseEnabled = false
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.soundEnabled = false
        let now = Date()
        let tomorrow = Calendar.current.dateInterval(of: .day, for: now)?.end
        let deadlines: [Date?] = [
            now.addingTimeInterval(300), now.addingTimeInterval(900),
            now.addingTimeInterval(3600), tomorrow, nil,
        ]
        guard PauseOption.allCases.count == deadlines.count, tomorrow != nil,
            timeString(3601) == "1:00:01", model.canStartBreak
        else { return false }
        for (option, deadline) in zip(PauseOption.allCases, deadlines) {
            model.pause(for: option, now: now)
            let remaining = model.engine.remainingSeconds
            model.startBreak()
            guard model.manualPauseUntil == deadline, model.engine.phase == .paused,
                model.timerStatus().seconds == nil, model.manuallyPaused
            else { return false }
            model.resume()
            guard model.engine.phase == .focusing, model.engine.remainingSeconds == remaining else { return false }
        }
        model.pause(for: .untilResumed)
        model.previewBreak()
        model.togglePause()
        guard model.manuallyPaused else { return false }
        model.closePreview()
        model.resume()
        model.previewBreak()
        model.togglePause()
        model.startBreak()
        guard model.isPreviewing, model.timerStatus().seconds == nil else { return false }
        model.handleEscape()
        model.startBreak()
        model.handleEscape(now: now)
        model.handleEscape(isRepeat: true, now: now.addingTimeInterval(0.1))
        guard model.engine.phase == .resting, model.escapeArmed, model.records.isEmpty else { return false }
        model.handleEscape(now: now.addingTimeInterval(0.5))
        return model.engine.phase == .focusing && model.records.count == 1 && !model.records[0].completed
    }

    private static func previewKindSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        let remaining = model.engine.remainingSeconds
        for kind in [BreakKind.long, .short] {
            model.previewBreak(kind: kind)
            guard model.isPreviewing, model.previewKind == kind else { return false }
            model.closePreview()
            guard !model.isPreviewing, model.engine.phase == .focusing,
                model.engine.remainingSeconds == remaining, model.records.isEmpty
            else { return false }
        }
        return true
    }

    static func reminderSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.idlePauseEnabled = false
        model.settings.postureReminderEnabled = true
        model.settings.blinkReminderEnabled = true
        model.blinkElapsed = Double(model.settings.blinkIntervalMinutes * 60)
        model.postureElapsed = Double(model.settings.postureIntervalMinutes * 60)
        model.pulse()
        guard model.reminderKind == .posture, model.isShowingWellnessReminder else { return false }
        model.pulse()
        guard model.reminderKind == .posture else { return false }
        model.dismissReminder()
        model.pulse()
        guard model.reminderKind == .blink, model.isShowingWellnessReminder else { return false }
        model.pause(for: .untilResumed)
        let remaining = model.engine.remainingSeconds
        let history = model.records
        for kind in [ReminderKind.blink, .posture] {
            let presentedAt = Date()
            model.previewReminder(kind)
            guard let expiry = model.reminderExpiresAt,
                abs(expiry.timeIntervalSince(presentedAt) - 1.5) < 0.1
            else { return false }
            model.pulse(now: expiry.addingTimeInterval(-0.01), inputIdleSeconds: 0)
            guard model.isShowingWellnessReminder, model.isReminderPreview else { return false }
            model.pulse(now: expiry, inputIdleSeconds: 0)
            guard !model.isShowingWellnessReminder, !model.isReminderPreview,
                model.engine.remainingSeconds == remaining, model.records == history
            else { return false }
        }
        return true
    }

    static func historySmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
            let earlier = calendar.date(byAdding: .day, value: -3, to: today)
        else { return false }
        let records: [BreakRecord] = (0..<12).map { index in
            let day = index < 4 ? today : index < 8 ? yesterday : earlier
            return BreakRecord(
                date: day.addingTimeInterval(Double(12 - index)),
                durationSeconds: 20, kind: .short, completed: index % 4 != 0)
        }
        model.records = Array(records.reversed())
        guard model.completedToday == 3, model.restedTodaySeconds == 60,
            model.completedCount(on: yesterday) == 3, model.streakDays == 2,
            model.recentBreaks == Array(model.records.sorted { $0.date > $1.date }.prefix(8))
        else { return false }
        // A different calendar must invalidate already populated day buckets.
        model.historyCalendar = Calendar(identifier: calendar.identifier == .gregorian ? .buddhist : .gregorian)
        model.completedDays = [:]
        guard model.completedToday == 3 else { return false }
        let newest = BreakRecord(date: today.addingTimeInterval(60), durationSeconds: 30, kind: .short, completed: true)
        model.records.append(newest)
        guard model.completedToday == 4, model.restedTodaySeconds == 90, model.recentBreaks.first == newest else {
            return false
        }
        model.clearHistory()
        return model.completedToday == 0 && model.restedTodaySeconds == 0 && model.streakDays == 0
            && model.recentBreaks.isEmpty
    }

    static func sleepResetSmokeCheck() -> Bool {
        for (idleEnabled, resetEnabled) in [(true, true), (true, false), (false, true)] {
            for duringBreak in [false, true] {
                let model = AppModel(persists: false)
                model.settings.pauseForMeetings = false
                model.settings.pauseForVideo = false
                model.settings.idlePauseEnabled = idleEnabled
                model.settings.resetAfterIdle = resetEnabled
                model.settings.idleThresholdMinutes = 60
                model.settings.soundEnabled = false
                let now = Date()
                model.engine = BreakEngine(settings: model.settings, now: now.addingTimeInterval(-60))
                if duringBreak {
                    _ = model.engine.startBreak(now: now.addingTimeInterval(-5))
                }
                _ = model.engine.tick(now: now)
                let remaining = model.engine.remainingSeconds
                model.setDisplaySleeping(true)
                model.setSleeping(true)
                model.setLocked(true)
                guard model.engine.phase == .paused else { return false }
                model.setSleeping(false)
                model.setDisplaySleeping(false)
                guard model.engine.phase == .paused else { return false }
                model.setLocked(false)
                model.synchronizePause(now: Date(), inputIdleSeconds: 0)
                let expected =
                    !duringBreak && idleEnabled && resetEnabled
                    ? model.settings.breakIntervalMinutes * 60 : remaining
                guard model.engine.phase == (duringBreak ? .resting : .focusing),
                    model.engine.remainingSeconds == expected, model.records.isEmpty
                else { return false }
            }
        }
        return true
    }

    static func activePulseSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.soundEnabled = false
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.idlePauseEnabled = false
        model.settings.postureReminderEnabled = false
        let now = Date()
        model.engine = BreakEngine(settings: model.settings, now: now)
        model.activityDay = Calendar.current.startOfDay(for: now)
        var publications = 0
        let subscription = model.$engine.dropFirst().sink { _ in publications += 1 }
        defer { subscription.cancel() }
        model.pulse(now: now.addingTimeInterval(0.25), inputIdleSeconds: 0)
        model.pulse(now: now.addingTimeInterval(0.5), inputIdleSeconds: 0)
        guard publications == 0 else { return false }
        model.pulse(now: now.addingTimeInterval(1), inputIdleSeconds: 0)
        guard publications == 1,
            model.engine.remainingSeconds == model.settings.breakIntervalMinutes * 60 - 1
        else { return false }
        let warning = now.addingTimeInterval(Double(model.settings.breakIntervalMinutes * 60))
        model.pulse(now: warning, inputIdleSeconds: 0)
        guard model.isShowingHeadsUp, model.engine.remainingSeconds == 5 else { return false }
        model.pulse(now: warning.addingTimeInterval(5), inputIdleSeconds: 0)
        guard model.isShowingHeadsUp, model.engine.remainingSeconds == 0 else { return false }
        let count = publications
        model.pulse(now: warning.addingTimeInterval(5.5), inputIdleSeconds: 2.9)
        guard publications == count, model.records.isEmpty else { return false }
        for button in 0..<Int.bitWidth {
            let idle = inputIdleSeconds(pressedMouseButtons: 1 << button, secondsSinceLastInput: 10)
            model.pulse(now: warning.addingTimeInterval(6), inputIdleSeconds: idle)
            guard model.isShowingHeadsUp, publications == count, model.records.isEmpty else { return false }
        }
        let idle = inputIdleSeconds(pressedMouseButtons: 0, secondsSinceLastInput: 3)
        model.pulse(now: warning.addingTimeInterval(6), inputIdleSeconds: idle)
        guard model.engine.phase == .resting,
            model.engine.remainingSeconds == model.settings.breakDurationSeconds
        else { return false }
        model.pulse(
            now: warning.addingTimeInterval(6 + Double(model.settings.breakDurationSeconds)), inputIdleSeconds: 3)
        return model.engine.phase == .focusing && model.records.count == 1 && model.records[0].completed
    }

    static func pausedPulseSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.idlePauseEnabled = false
        model.pause(for: .fiveMinutes)
        guard let expiry = model.manualPauseUntil else { return false }
        let remaining = model.engine.remainingSeconds
        var publications = 0
        let subscription = model.$engine.dropFirst().sink { _ in publications += 1 }
        defer { subscription.cancel() }
        model.pulse(now: expiry.addingTimeInterval(-1), inputIdleSeconds: 0)
        model.pulse(now: expiry.addingTimeInterval(-0.5), inputIdleSeconds: 0)
        guard publications == 0, model.engine.remainingSeconds == remaining else { return false }
        var updates = 0
        let activitySubscription = model.objectWillChange.sink { updates += 1 }
        defer { activitySubscription.cancel() }
        // Simulate a day/calendar boundary without changing the paused timer.
        model.activityDay = .distantPast
        model.pulse(now: expiry.addingTimeInterval(-0.25), inputIdleSeconds: 0)
        guard updates == 1, publications == 0 else { return false }
        model.activityCalendar = Calendar(
            identifier: Calendar.current.identifier == .gregorian ? .buddhist : .gregorian)
        model.pulse(now: expiry.addingTimeInterval(-0.1), inputIdleSeconds: 0)
        guard updates == 2, publications == 0 else { return false }
        model.pulse(now: expiry, inputIdleSeconds: 0)
        return publications > 0 && model.engine.phase == .focusing && model.engine.remainingSeconds == remaining
    }

    static func resetSettingsSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.soundEnabled = false
        model.settings.idlePauseEnabled = false
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.breakIntervalMinutes = 45
        model.settings.breakTheme = "blur"
        model.settings.breakMessage = "Custom message"
        model.settings.excludedBundleIDs = ["org.example.Focus"]
        model.startBreak()
        model.skipBreak()
        let history = model.records
        model.resetSettings()
        return model.settings == AppSettings() && model.records == history && !history.isEmpty
    }

    static func breakImageSmokeCheck(presentationMatches: (AppModel) -> Bool) -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenAway-picture-test-\(UUID().uuidString)")
        let suiteName = "org.openaway.picture-test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName),
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return false }
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        }
        for x in 0..<2 {
            for y in 0..<2 { bitmap.setColor(NSColor(calibratedRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) }
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let source = directory.appendingPathComponent("Picture.png")
            try data.write(to: source)
            let storage = directory.appendingPathComponent("Imported")
            let model = AppModel(defaults: defaults, persists: true, breakImageDirectory: storage)
            try model.importBreakImage(from: source)
            guard model.settings.breakTheme == "blurImage", model.breakImage != nil,
                model.settings.breakImageName == "Picture.png", let path = model.settings.breakImagePath,
                try Data(contentsOf: URL(fileURLWithPath: path)) == data,
                presentationMatches(model)
            else { return false }
            model.settings.breakTheme = "blurImage"
            model.settings.breakImageBlurRadius = 40
            try model.importBreakImage(from: source)
            guard model.settings.breakTheme == "blurImage", model.settings.breakImageBlurRadius == 40 else {
                return false
            }
            let saved = model.settings
            let invalid = directory.appendingPathComponent("Invalid.png")
            try Data("not an image".utf8).write(to: invalid)
            do {
                try model.importBreakImage(from: invalid)
                return false
            } catch {}
            guard model.settings == saved, model.breakImage != nil else { return false }
            try FileManager.default.removeItem(at: source)
            let restored = AppModel(defaults: defaults, persists: true, breakImageDirectory: storage)
            guard restored.breakImage != nil, restored.settings.breakImagePath == path,
                restored.settings.breakTheme == "blurImage", restored.settings.breakImageBlurRadius == 40,
                presentationMatches(restored)
            else { return false }
            restored.removeBreakImage()
            guard restored.settings.breakTheme == "blur", restored.breakImage == nil,
                restored.settings.breakImagePath == nil, restored.settings.breakImageName == nil,
                !FileManager.default.fileExists(atPath: path)
            else { return false }
            let missing = AppModel(persists: false, breakImageDirectory: storage)
            missing.settings = saved
            guard missing.breakImage == nil else { return false }
            missing.resetSettings()
            return missing.settings == AppSettings() && missing.breakImage == nil
        } catch {
            return false
        }
    }

    func countdownSmokeCheck(presentationMatches: () -> Bool) -> Bool {
        stop()
        let now = Date().addingTimeInterval(-30)
        engine = BreakEngine(
            settings: settings, now: now.addingTimeInterval(-Double(settings.breakIntervalMinutes * 60)))
        pulse(now: now, inputIdleSeconds: 0)
        guard isShowingHeadsUp, engine.remainingSeconds == 5, presentationMatches() else { return false }
        previewReminder(.blink)
        guard isShowingHeadsUp, isReminderPreview, engine.remainingSeconds == 5, records.isEmpty,
            presentationMatches()
        else { return false }
        dismissReminder()
        guard isShowingHeadsUp, presentationMatches() else { return false }
        pulse(now: now.addingTimeInterval(5), inputIdleSeconds: 0)
        guard isShowingHeadsUp, engine.remainingSeconds == 0, presentationMatches() else { return false }
        pulse(now: now.addingTimeInterval(20), inputIdleSeconds: 2.9)
        guard isShowingHeadsUp, records.isEmpty, presentationMatches() else { return false }
        pause(for: .untilResumed)
        guard !isShowingHeadsUp, presentationMatches() else { return false }
        manuallyPaused = false
        let resumedAt = Date()
        synchronizePause(now: resumedAt, inputIdleSeconds: 2.9)
        refreshPresentation()
        guard isShowingHeadsUp, presentationMatches() else { return false }
        previewBreak()
        guard isPreviewing, presentationMatches() else { return false }
        closePreview()
        guard isShowingHeadsUp, presentationMatches() else { return false }
        pulse(now: resumedAt.addingTimeInterval(1), inputIdleSeconds: 3)
        guard engine.phase == .resting, engine.remainingSeconds == settings.breakDurationSeconds,
            presentationMatches()
        else { return false }
        skipBreak()
        clearHistory()
        return presentationMatches()
    }

    private func refreshPresentation() {
        if engine.phase != .resting || isPreviewing {
            escapeExpiresAt = nil
            if escapeArmed { escapeArmed = false }
        }
        coordinator?.synchronizeBreakWindows()
        coordinator?.synchronizeReminder()
        coordinator?.updateStatusItem()
    }

    private func settingsDidChange(oldValue: AppSettings) {
        guard !synchronizingSettings else { return }
        synchronizingSettings = true
        settings.normalize()
        if oldValue.breakImagePath != settings.breakImagePath {
            breakImage = Self.loadBreakImage(at: settings.breakImagePath)
            breakImageError = nil
            if settings.breakImagePath == nil {
                try? FileManager.default.removeItem(at: breakImageDirectory.appendingPathComponent("break-background"))
            }
        }
        engine.updateSettings(settings, now: Date())
        if oldValue.blinkReminderEnabled != settings.blinkReminderEnabled { blinkElapsed = 0 }
        if oldValue.postureReminderEnabled != settings.postureReminderEnabled { postureElapsed = 0 }
        if oldValue.launchAtLogin != settings.launchAtLogin && persists { updateLoginItem() }
        if persists, let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: "settings.v1") }
        synchronizingSettings = false
        if oldValue.appearance != settings.appearance { coordinator?.applyAppearance() }
        synchronizePause(now: Date())
        refreshPresentation()
    }

    private func updateLoginItem() {
        launchAtLoginError = nil
        do {
            if settings.launchAtLogin {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
                if SMAppService.mainApp.status == .requiresApproval {
                    launchAtLoginError = "Allow OpenAway in System Settings → General → Login Items."
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginError =
                "Could not update launch at login. Keep OpenAway in Applications and try again. \(error.localizedDescription)"
            settings.launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func persistHistory() {
        if persists, let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: "history.v1") }
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func loadBreakImage(at path: String?) -> NSImage? {
        guard let path, let image = NSImage(contentsOfFile: path), image.isValid else { return nil }
        return image
    }
}
