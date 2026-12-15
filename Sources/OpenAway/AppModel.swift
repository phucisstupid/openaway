import AppKit
import Combine
import CoreGraphics
import OpenAwayCore
import ServiceManagement
import UniformTypeIdentifiers

enum ReminderKind: Equatable {
    case headsUp, posture, blink
    case custom(CustomWellnessReminder)

    var message: String {
        switch self {
        case .headsUp: "Break coming up"
        case .posture: "Relax your shoulders"
        case .blink: "Blink slowly"
        case .custom(let reminder): reminder.message
        }
    }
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
    @Published var reminderText: String?
    @Published private(set) var reminderKind: ReminderKind = .posture
    @Published private(set) var isReminderPreview = false
    @Published private(set) var recordingAwareness = RecordingAwareness()
    @Published var launchAtLoginError: String?
    @Published private(set) var breakImage: NSImage?
    @Published private(set) var breakImageError: String?
    @Published private(set) var isPreviewing = false
    @Published private(set) var previewBreakKind: BreakKind = .short
    @Published private var previewBreakTitle: String?
    @Published private var activeBreakTitle: String?
    @Published private(set) var escapeArmed = false
    @Published private(set) var isStopped = false
    @Published var unavailableShortcuts = Set<ShortcutAction>()
    @Published private(set) var breakShortcutResult: String?

    weak var coordinator: AppDelegate?
    private let defaults: UserDefaults
    private let persists: Bool
    private let inputIdleSecondsProvider: () -> TimeInterval
    private let breakImageDirectory: URL
    private let breakSoundPlayer: BreakSoundPlayer
    private lazy var breakWidgetPublisher = BreakWidgetPublisher()
    private let activityMonitor = ActivityMonitor()
    private let focusFilterAvailable = FocusPauseIntent.isPackaged
    private var adaptivePauseActive = false
    private var adaptivePauseEndedAt: Date?
    private var timer: Timer?
    private var synchronizingSettings = false
    private var manuallyPaused = false
    private var manualPauseUntil: Date?
    private var pauseAfterBreak = false
    private var focusPausedAt: Date?
    private var schedulingUsage = ScheduleUsage()
    private var snoozesForCurrentBreak = 0
    private var pausedForIdle = false
    private var idlePauseStartedAt: Date?
    private var longestIdlePause: TimeInterval = 0
    private var isSleeping = false
    private var isDisplaySleeping = false
    private var isLocked = false
    private var lastPulse = Date()
    private var blinkElapsed: TimeInterval = 0
    private var postureElapsed: TimeInterval = 0
    private var customWellnessElapsed: [UUID: TimeInterval] = [:]
    private var reminderExpiresAt: Date?
    private(set) var expiredReminderPreview = false
    private var escapeExpiresAt: Date?
    private var completedDays: [Date: (count: Int, seconds: Int, skipped: Int)]?
    private var historyCalendar: Calendar?
    private var recentRecords: (day: DateInterval, records: [BreakRecord])?
    private var activityCalendar = Calendar.current
    private var activityDay = Date.distantPast
    let screenTime: ScreenTimeTracker
    private let browserBridge: BrowserBridge
    private let breakShortcutRunner = BreakShortcutRunner()

    init(
        defaults: UserDefaults = .standard, persists: Bool = true, breakImageDirectory: URL? = nil,
        inputIdleSecondsProvider: (() -> TimeInterval)? = nil
    ) {
        self.defaults = defaults
        self.persists = persists
        self.inputIdleSecondsProvider = inputIdleSecondsProvider ?? { Self.inputIdleSeconds }
        self.breakImageDirectory =
            breakImageDirectory
            ?? (persists
                ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("org.openaway.OpenAway", isDirectory: true)
                : FileManager.default.temporaryDirectory.appendingPathComponent(
                    "OpenAway-\(UUID().uuidString)", isDirectory: true))
        breakSoundPlayer = BreakSoundPlayer(directory: self.breakImageDirectory)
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
        if persists {
            schedulingUsage =
                Self.decode(ScheduleUsage.self, key: "scheduleUsage.v1", defaults: defaults)
                ?? ScheduleUsage()
            isStopped = defaults.bool(forKey: "remindersStopped.v1")
        }
        screenTime = ScreenTimeTracker(directory: persists ? self.breakImageDirectory : nil)
        browserBridge = BrowserBridge(dataDirectory: persists ? self.breakImageDirectory : nil)
        breakImage = Self.loadBreakImage(at: restored.breakImagePath)
        if persists && SMAppService.mainApp.status == .requiresApproval {
            launchAtLoginError = "Allow OpenAway in System Settings → General → Login Items."
        }
    }

    func begin() {
        guard timer == nil else { return }
        refreshDisplayMirroring()
        if persists && focusFilterAvailable {
            Task { [weak self] in
                await FocusPauseIntent.reloadCurrent()
                self?.activeApplicationChanged()
            }
        }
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
        if persists { breakWidgetPublisher.stop() }
        timer?.invalidate()
        timer = nil
        screenTime.save()
        browserBridge.stop()
    }

    var isShowingHeadsUp: Bool { engine.phase == .preparing && !isPreviewing }
    var canShowWellnessDuringAdaptivePause: Bool {
        adaptivePauseActive && settings.adaptivePause.keepWellnessReminders && !isQuietForRecording
    }
    var isQuietForRecording: Bool { recordingAwareness.pauseReason != nil }
    var hidesStrictBreakWindows: Bool { engine.isStrictBreak && (isSleeping || isDisplaySleeping || isLocked) }
    var isManuallyPaused: Bool { manuallyPaused && !pauseAfterBreak }
    var completedToday: Int { completedCount(on: Date()) }
    var restedTodaySeconds: Int { restedSeconds(on: Date()) }
    func recentBreaks(on date: Date) -> [BreakRecord] {
        guard let day = Calendar.current.dateInterval(of: .day, for: date) else { return [] }
        if let recentRecords, recentRecords.day == day { return recentRecords.records }
        let entries = records.filter { $0.date >= day.start && $0.date < day.end }.sorted { $0.date > $1.date }
        let recent = Array(entries.prefix(8))
        recentRecords = (day, recent)
        return recent
    }
    func completedCount(on date: Date) -> Int { completedHistory[Calendar.current.startOfDay(for: date)]?.count ?? 0 }
    func restedSeconds(on date: Date) -> Int { completedHistory[Calendar.current.startOfDay(for: date)]?.seconds ?? 0 }
    func skippedCount(on date: Date) -> Int { completedHistory[Calendar.current.startOfDay(for: date)]?.skipped ?? 0 }

    private var completedHistory: [Date: (count: Int, seconds: Int, skipped: Int)] {
        let calendar = Calendar.current
        if completedDays == nil || historyCalendar != calendar {
            completedDays = records.reduce(into: [:]) { days, record in
                let day = calendar.startOfDay(for: record.date)
                if record.completed {
                    days[day, default: (0, 0, 0)].count += 1
                    days[day, default: (0, 0, 0)].seconds += record.durationSeconds
                } else {
                    days[day, default: (0, 0, 0)].skipped += 1
                }
            }
            historyCalendar = calendar
        }
        return completedDays ?? [:]
    }
    func startBreak(kind: BreakKind = .short) {
        beginManualBreak { engine, now in engine.startBreak(now: now, kind: kind) }
    }

    var canStartCustomBreak: Bool { !engine.hasActiveBreak && !isQuietForRecording }

    var canRestartCycle: Bool { !isStopped && (engine.phase == .focusing || engine.phase == .preparing) }

    var displayBreakMessage: String {
        if isPreviewing { return previewBreakTitle ?? breakTitle(for: previewBreakKind) }
        if let message = engine.currentBreakMessage, !message.isEmpty { return message }
        return activeBreakTitle ?? breakTitle(for: engine.currentBreakKind)
    }

    private func breakTitle(for kind: BreakKind) -> String {
        kind == .long ? settings.breakPresentation.longBreakMessage : settings.breakMessage
    }

    func startNextBreak() {
        guard !engine.isStrictBreak else { return }
        let now = Date()
        let plannedBreak = nextPlannedBreak(now: now, calendar: .current)
        beginManualBreak { engine, now in
            if let plannedBreak, engine.plannedBreak == nil {
                return engine.startPlannedBreak(plannedBreak, now: now)
            }
            return engine.startNextBreak(now: now)
        }
    }

    func startCustomBreak(durationSeconds: Int, message: String? = nil) {
        guard canStartCustomBreak else { return }
        beginManualBreak { engine, now in
            engine.startCustomBreak(durationSeconds: durationSeconds, message: message, now: now)
        }
    }

    func restartCycle() {
        guard canRestartCycle, !isPreviewing else { return }
        engine.restartCycle(now: Date())
        snoozesForCurrentBreak = 0
        dismissReminder()
        refreshPresentation()
    }

    private func beginManualBreak(_ start: (inout BreakEngine, Date) -> [EngineEvent]) {
        guard canStartCustomBreak else { return }
        isPreviewing = false
        pauseAfterBreak = manuallyPaused
        focusPausedAt = nil
        clearIdlePause()
        dismissReminder()
        consume(start(&engine, Date()))
        refreshPresentation()
    }

    var canSnooze: Bool { canSnooze(at: Date(), calendar: .current) }

    var canSkipUpcomingBreak: Bool {
        canSkipUpcomingBreak(at: Date(), calendar: .current)
    }

    private func canSkipUpcomingBreak(at now: Date, calendar: Calendar) -> Bool {
        guard !engine.hasActiveBreak, !isPreviewing else { return false }
        return settings.allowsAdvanceSkips
            && (settings.advanceSkipsPerDay == 0
                || schedulingUsage.today(at: now, calendar: calendar).advanceSkips < settings.advanceSkipsPerDay)
    }

    private func canSnooze(at now: Date, calendar: Calendar) -> Bool {
        !engine.isStrictBreak && !engine.isHoldingCompletedBreak
            && (settings.snoozesPerBreak == 0 || snoozesForCurrentBreak < settings.snoozesPerBreak)
            && (settings.snoozesPerDay == 0
                || schedulingUsage.today(at: now, calendar: calendar).snoozes < settings.snoozesPerDay)
    }

    func skipUpcomingBreak(now: Date = Date()) {
        let calendar = Calendar.current
        guard canSkipUpcomingBreak(at: now, calendar: calendar) else { return }
        var today = schedulingUsage.today(at: now, calendar: calendar)
        today.advanceSkips += 1
        schedulingUsage.daily = today
        snoozesForCurrentBreak = 0
        if let planned = nextPlannedBreak(now: now, calendar: calendar) {
            // Save the skipped occurrence and the daily allowance together.
            resolvePlannedBreak(planned, now: now)
            if engine.plannedBreak == planned {
                consume(engine.skipBreak(now: now))
            }
        } else {
            persistSchedulingUsage()
            consume(engine.skipBreak(now: now))
        }
        synchronizePause(now: now)
        dismissReminder()
        refreshPresentation()
    }

    func snooze(minutes: Int) {
        snooze(seconds: min(max(minutes, 1), 180) * 60)
    }

    func snooze(seconds: Int, now: Date = Date()) {
        if isPreviewing {
            closePreview()
            return
        }
        let calendar = Calendar.current
        guard canSnooze(at: now, calendar: calendar) else { return }
        let upcoming = engine.phase == .focusing ? nextPlannedBreak(now: now, calendar: calendar) : nil
        let used = snoozesForCurrentBreak
        consume(engine.snooze(seconds: seconds, now: now, upcomingPlan: upcoming))
        guard !engine.isHoldingCompletedBreak else {
            refreshPresentation()
            return
        }
        snoozesForCurrentBreak = used + 1
        var today = schedulingUsage.today(at: now, calendar: calendar)
        today.snoozes += 1
        schedulingUsage.daily = today
        persistSchedulingUsage()
        dismissReminder()
        refreshPresentation()
    }

    func skipBreak() {
        guard !engine.isStrictBreak else { return }
        if isPreviewing {
            closePreview()
            return
        }
        if !engine.hasActiveBreak {
            skipUpcomingBreak()
            return
        }
        let now = Date()
        consume(engine.skipBreak(now: now))
        synchronizePause(now: now)
        dismissReminder()
        refreshPresentation()
    }

    func handleEscape(isRepeat: Bool = false, now: Date = Date()) {
        guard !isRepeat else { return }
        if isPreviewing {
            closePreview()
            return
        }
        guard engine.phase == .resting, !engine.isStrictBreak else { return }
        if let expiry = escapeExpiresAt, now < expiry {
            skipBreak()
        } else {
            escapeExpiresAt = now.addingTimeInterval(2)
            escapeArmed = true
            coordinator?.announce(engine.isHoldingCompletedBreak ? "Escape again to end" : "Escape again to skip")
        }
    }

    func endHeldBreak() {
        guard engine.isHoldingCompletedBreak else { return }
        let now = Date()
        consume(engine.endHeldBreak(now: now))
        synchronizePause(now: now)
        refreshPresentation()
    }

    func togglePause() {
        if engine.phase == .paused { resume() } else { pause(minutes: nil) }
    }

    func pause(minutes: Int?) {
        pause(seconds: minutes.map { min(max($0, 1), 1440) * 60 })
    }

    func pause(seconds: Int?) {
        let now = Date()
        pause(until: seconds.map { now.addingTimeInterval(TimeInterval(min(max(1, $0), 86_400))) })
    }

    func pause(until date: Date?) {
        guard !engine.isStrictBreak else { return }
        closePreview()
        pauseAfterBreak = false
        manuallyPaused = true
        manualPauseUntil = date
        synchronizePause(now: Date())
        dismissReminder()
        refreshPresentation()
    }

    func resume() {
        guard !engine.isStrictBreak else { return }
        pauseAfterBreak = false
        manuallyPaused = false
        manualPauseUntil = nil
        synchronizePause(now: Date())
        refreshPresentation()
    }

    func setRemindersEnabled(_ enabled: Bool) {
        let stopped = !enabled
        guard !engine.isStrictBreak, isStopped != stopped else { return }
        isStopped = stopped
        if persists { defaults.set(isStopped, forKey: "remindersStopped.v1") }
        if isStopped && !engine.hasActiveBreak {
            manuallyPaused = false
            manualPauseUntil = nil
        }
        if isStopped { closePreview() }
        synchronizePause(now: Date())
        refreshPresentation()
    }

    func resetSettings() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        settings = AppSettings()
    }
    func clearHistory() {
        screenTime.clear()
        records = []
        persistHistory()
    }
    func dismissReminder(previewExpired: Bool = false, now: Date = Date()) {
        if isReminderPreview && engine.hasPendingAutomaticBreak { engine.restartWarning(now: now) }
        expiredReminderPreview = previewExpired
        reminderText = nil
        isReminderPreview = false
        reminderExpiresAt = nil
        coordinator?.synchronizeReminder()
    }

    func setManualRecordingMode(_ enabled: Bool) {
        var updated = recordingAwareness
        updated.manualModeEnabled = enabled
        applyRecordingAwareness(updated)
    }

    func reportRecordingSession(_ sessionName: String, active: Bool) throws {
        var updated = recordingAwareness
        try updated.setReportedSession(sessionName, active: active)
        applyRecordingAwareness(updated)
    }

    func clearReportedRecordingSessions() {
        var updated = recordingAwareness
        updated.clearReportedSessions()
        applyRecordingAwareness(updated)
    }

    func refreshDisplayMirroring() {
        var updated = recordingAwareness
        updated.isDisplayMirrored =
            settings.adaptivePause.pauseForDisplayMirroring && RecordingAwareness.displayIsMirrored()
        applyRecordingAwareness(updated)
    }

    private func applyRecordingAwareness(_ updated: RecordingAwareness) {
        guard updated != recordingAwareness else { return }
        let wasQuiet = isQuietForRecording
        recordingAwareness = updated
        if !wasQuiet && isQuietForRecording {
            isPreviewing = false
            breakSoundPlayer.stop()
            dismissReminder()
        }
        synchronizePause(now: Date())
        refreshPresentation()
    }

    func wellnessAppearance(for kind: ReminderKind) -> WellnessReminderAppearance {
        switch kind {
        case .blink: settings.wellnessPresentation.blink
        case .posture: settings.wellnessPresentation.posture
        case .custom(let reminder): reminder.appearance
        case .headsUp: WellnessReminderAppearance()
        }
    }

    func previewReminder(_ kind: ReminderKind) {
        guard !isQuietForRecording else { return }
        if case .custom(let reminder) = kind {
            presentCustomWellness(reminder, now: Date(), preview: true)
            return
        }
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
        guard engine.phase != .resting, !isQuietForRecording else {
            refreshPresentation()
            return
        }
        previewBreakKind = kind
        previewBreakTitle = breakTitle(for: kind)
        isPreviewing = true
        dismissReminder()
        refreshPresentation()
    }

    func closePreview(now: Date = Date()) {
        guard isPreviewing else { return }
        if engine.hasPendingAutomaticBreak { engine.restartWarning(now: now) }
        isPreviewing = false
        previewBreakTitle = nil
        refreshPresentation()
    }

    func chooseBreakSound(_ stage: BreakSoundStage) throws {
        let panel = NSOpenPanel()
        panel.title = "Choose \(stage.title.lowercased()) sound"
        panel.prompt = "Import Sound"
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try breakSoundPlayer.importSound(from: url, for: stage)
        settings.breakSounds[keyPath: stage.customName] = url.lastPathComponent
    }

    func previewBreakSound(_ stage: BreakSoundStage) {
        guard !isQuietForRecording, settings.soundEnabled, settings.breakSounds[keyPath: stage.enabled] else { return }
        breakSoundPlayer.play(stage, settings: settings.breakSounds)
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
        let idle = inputIdleSeconds ?? inputIdleSecondsProvider()
        let elapsed = max(0, min(now.timeIntervalSince(lastPulse), 2))
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        synchronizePause(now: now, inputIdleSeconds: idle)
        if persists {
            screenTime.sample(
                now: now, elapsed: elapsed,
                tracking: settings.recordScreenTime && !isPreviewing && idle.isFinite && idle < 120
                    && (engine.phase == .focusing || engine.phase == .preparing),
                perApp: settings.recordAppUsage, browser: settings.browser.tracksDomains ? browserBridge : nil,
                calendar: calendar)
        }
        if engine.phase != .paused {
            var updated = engine
            let events: [EngineEvent]
            let plan = nextPlannedBreak(now: now, calendar: calendar)
            if let plan, updated.plannedBreak == nil,
                plan.date.timeIntervalSince(now) <= TimeInterval(BreakEngine.headsUpSeconds)
            {
                events = updated.preparePlannedBreak(plan, now: now)
            } else {
                events = updated.tick(
                    now: now, allowAutomaticBreak: idle.isFinite && idle >= 3 && !isPreviewing && !isReminderPreview,
                    deferRegularBreak: plan != nil)
            }
            if updated.remainingSeconds != engine.remainingSeconds || updated.phase != engine.phase || !events.isEmpty {
                engine = updated
            } else if let plan, updated.phase == .focusing, updated.remainingSeconds == 0,
                ceil(plan.date.timeIntervalSince(now)) != ceil(plan.date.timeIntervalSince(lastPulse))
            {
                // General still counts down to the plan after the ordinary timer reaches zero.
                objectWillChange.send()
            }
            consume(events)
        }
        lastPulse = now
        if activityCalendar != calendar || activityDay != day {
            // Activity totals still roll over while the timer stays paused.
            objectWillChange.send()
        }
        activityCalendar = calendar
        activityDay = day
        if (engine.phase == .focusing || canShowWellnessDuringAdaptivePause) && !isReminderPreview {
            blinkElapsed += elapsed
            postureElapsed += elapsed
            if reminderText == nil && settings.postureReminderEnabled
                && postureElapsed >= Double(settings.postureIntervalMinutes * 60)
            {
                postureElapsed = 0
                showReminder(.posture, now: now)
            } else if reminderText == nil && settings.blinkReminderEnabled
                && blinkElapsed >= Double(settings.blinkIntervalMinutes * 60)
            {
                blinkElapsed = 0
                showReminder(.blink, now: now)
            }
            advanceCustomWellness(elapsed: elapsed, now: now)
        }
        if let expiry = reminderExpiresAt, now >= expiry {
            dismissReminder(previewExpired: isReminderPreview, now: now)
        }
        if let expiry = escapeExpiresAt, now >= expiry {
            escapeExpiresAt = nil
            escapeArmed = false
        }
        refreshPresentation()
    }

    private static var inputIdleSeconds: TimeInterval {
        // Read activity timing only: no event tap, keystrokes, or input permission.
        // A held mouse button also counts as working, even while the pointer is still.
        if [CGMouseButton.left, .right, .center].contains(where: {
            CGEventSource.buttonState(.combinedSessionState, button: $0)
        }) {
            return 0
        }
        let anyInput = CGEventType(rawValue: UInt32.max)!
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    private func synchronizePause(now: Date, inputIdleSeconds: TimeInterval? = nil) {
        if engine.isStrictBreak {
            if let deadline = engine.countdownDeadline, now < deadline { return }
            consume(engine.tick(now: now))
        }
        let idle = inputIdleSeconds ?? inputIdleSecondsProvider()
        if let until = manualPauseUntil, now >= until {
            manuallyPaused = false
            manualPauseUntil = nil
        }
        let resting = engine.hasActiveBreak
        let sleeping = isSleeping || isDisplaySleeping
        let idleThreshold = idlePauseThreshold(now: now)
        let idlePause = !resting && settings.idlePauseEnabled && idle.isFinite && idle >= idleThreshold
        // Remember genuine time away even if a meeting or a lock screen takes
        // precedence over the idle pause in the menu.
        if idlePause || (sleeping && !resting && settings.idlePauseEnabled) {
            pausedForIdle = true
            if idlePauseStartedAt == nil { idlePauseStartedAt = idlePause ? now.addingTimeInterval(-idle) : now }
        }
        let wasAdaptive = adaptivePauseActive
        adaptivePauseActive = false
        var reason: String?
        if sleeping {
            reason = "Computer is asleep"
        } else if isLocked {
            reason = "Screen is locked"
        } else if isStopped && !resting {
            reason = "Reminders are off"
        } else if isManuallyPaused {
            if let until = manualPauseUntil {
                let time = until.formatted(.dateTime.hour().minute())
                reason =
                    Calendar.current.isDate(until, inSameDayAs: now)
                    ? "Paused until \(time)" : "Paused until tomorrow at \(time)"
            } else {
                reason = "Paused"
            }
        } else if let recordingReason = recordingAwareness.pauseReason {
            adaptivePauseActive = true
            reason = recordingReason
        } else if !resting && persists && focusFilterAvailable && settings.adaptivePause.requiresFocusToRun
            && !FocusPauseIntent.enablesCurrentFocus
        {
            reason = "Waiting for a Focus that enables breaks"
        } else if !resting && !settings.workSchedule.allowsBreaks(at: now, calendar: .current) {
            reason = "Outside scheduled hours"
        } else if !resting,
            let activity = activityMonitor.pauseReason(
                settings: settings, now: now, focusIsPaused: persists && FocusPauseIntent.pausesCurrentFocus)
        {
            adaptivePauseActive = true
            reason = activity
        } else if idlePause {
            reason = "Away from your Mac"
        }
        if !sleeping, let startedAt = idlePauseStartedAt, !idle.isFinite || idle < idleThreshold {
            let inputAt = idle.isFinite ? now.addingTimeInterval(-max(0, idle)) : now
            let endedAt = inputAt >= startedAt ? inputAt : now
            longestIdlePause = max(longestIdlePause, endedAt.timeIntervalSince(startedAt))
            idlePauseStartedAt = nil
        }
        let pendingAutomaticBreak = engine.hasPendingAutomaticBreak
        if adaptivePauseActive || !pendingAutomaticBreak {
            adaptivePauseEndedAt = nil
        } else if wasAdaptive {
            adaptivePauseEndedAt = now
        }
        if reason == nil, let endedAt = adaptivePauseEndedAt,
            now < endedAt.addingTimeInterval(Double(settings.adaptivePause.resumeDelaySeconds))
        {
            reason = "Resuming after automatic pause"
        }
        if let reason {
            if !resting && focusPausedAt == nil { focusPausedAt = now }
            if engine.phase != .paused || engine.pauseReason != reason {
                consume(engine.pause(now: now, reason: reason, until: nil))
                dismissReminder()
            }
        } else if engine.phase == .paused {
            let wasAway = pausedForIdle && !resting
            let idleDuration = max(longestIdlePause, idlePauseStartedAt.map { now.timeIntervalSince($0) } ?? 0)
            let resetIdle =
                wasAway && settings.resetAfterIdle
                && idleDuration >= Double(settings.adaptivePause.idleResetThresholdMinutes * 60)
            let pausedFor = focusPausedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
            focusPausedAt = nil
            lastPulse = now
            // An unfinished snooze still belongs to the user. Discard it only
            // when its deadline passed while reminders were suspended.
            let scheduled = engine.plannedBreak != nil || engine.snoozedDurationSeconds != nil
            let reset = !resting && (scheduled ? pausedFor >= Double(engine.remainingSeconds) : resetIdle)
            if reset {
                if let plan = engine.plannedBreak { resolvePlannedBreak(plan, now: now) }
                snoozesForCurrentBreak = 0
            } else if !resting, !scheduled, pausedFor >= 300, engine.remainingSeconds < 60 {
                // Give someone returning from a long interruption a minute to
                // settle in. Extending the frozen timer costs no snooze allowance.
                _ = engine.snooze(seconds: 60 - engine.remainingSeconds, now: now)
            } else if pendingAutomaticBreak {
                engine.restartWarning(now: now)
            }
            if reset || (!resting && pausedFor >= 300) {
                blinkElapsed = 0
                postureElapsed = 0
                customWellnessElapsed.removeAll()
            }
            consume(
                engine.resume(
                    now: now, reset: reset, allowAutomaticBreak: false,
                    deferRegularBreak: nextPlannedBreak(now: now, calendar: .current) != nil))
            clearIdlePause()
        }
    }

    private func idlePauseThreshold(now: Date) -> TimeInterval {
        let threshold = TimeInterval(settings.idleThresholdMinutes * 60)
        // Just before a regular eye break, a full rest already taken away from
        // the keyboard counts. Leave scheduled, long and explicitly delayed rests alone.
        guard settings.resetAfterIdle, settings.adaptivePause.idleResetThresholdMinutes == 0,
            !isPreviewing, !isReminderPreview, !engine.hasActiveBreak, !engine.hasPendingAutomaticBreak,
            engine.currentBreakKind == .short, engine.snoozedDurationSeconds == nil,
            (engine.countdownDeadline?.timeIntervalSince(now) ?? Double(engine.remainingSeconds))
                <= Double(BreakEngine.headsUpSeconds),
            nextPlannedBreak(now: now, calendar: .current) == nil
        else { return threshold }
        return min(threshold, TimeInterval(settings.breakDurationSeconds))
    }

    private func clearIdlePause() {
        pausedForIdle = false
        idlePauseStartedAt = nil
        longestIdlePause = 0
    }

    private func consume(_ events: [EngineEvent]) {
        for event in events {
            switch event {
            case .headsUp:
                // The advance notice follows the preparing phase, including waiting
                // at zero. It has no expiry and is restored after pauses or previews.
                if !isReminderPreview { dismissReminder() }
            case .breakStarted(let kind):
                activeBreakTitle = breakTitle(for: kind)
                if persists { runBreakShortcut(.started) }
                if let planned = engine.plannedBreak { resolvePlannedBreak(planned, now: Date()) }
                isPreviewing = false
                dismissReminder()
                blinkElapsed = 0
                previewBreakSound(.start)
                coordinator?.announce(timerStatus().spokenSummary)
            case .breakFinished(let record):
                activeBreakTitle = nil
                pauseAfterBreak = false
                if persists { runBreakShortcut(.finished) }
                snoozesForCurrentBreak = 0
                records.append(record)
                // Keep several years of ordinary daily use without unbounded storage.
                if records.count > 20_000 { records.removeFirst(records.count - 20_000) }
                persistHistory()
                if record.completed {
                    previewBreakSound(.end)
                    if !isQuietForRecording { coordinator?.announce("Break complete") }
                }
                if manuallyPaused || isStopped { synchronizePause(now: record.date) }
            }
        }
    }

    func runBreakShortcut(_ event: BreakShortcutEvent) {
        let name = event == .started ? settings.breakStartShortcut : settings.breakEndShortcut
        guard !name.isEmpty else { return }
        breakShortcutRunner.run(name, event: event) { [weak self] result in self?.breakShortcutResult = result }
    }

    func nextPlannedBreak(now: Date, calendar: Calendar) -> PlannedBreakOccurrence? {
        guard !engine.hasActiveBreak else { return nil }
        if let planned = engine.plannedBreak { return planned }
        guard engine.snoozedDurationSeconds == nil, !settings.plannedBreaks.isEmpty else { return nil }
        // Count the five-minute overlap from the focus deadline, including during the
        // warning. Allow a late pulse, but never replay breaks missed during a pause.
        let deadline = engine.countdownDeadline ?? now.addingTimeInterval(Double(engine.remainingSeconds))
        let horizon = min(max(0, deadline.timeIntervalSince(now)) + 300, 8 * 86_400)
        let start = max(min(lastPulse, now), now.addingTimeInterval(-Double(BreakEngine.headsUpSeconds)))
        return BreakPlanner.next(
            in: settings.plannedBreaks, from: start, through: now.addingTimeInterval(horizon), calendar: calendar,
            handled: schedulingUsage.handledPlans)
    }

    private func resolvePlannedBreak(_ occurrence: PlannedBreakOccurrence, now: Date) {
        schedulingUsage.handledPlans = schedulingUsage.handledPlans.filter {
            $0.value >= now.addingTimeInterval(-172_800)
        }
        schedulingUsage.handledPlans[occurrence.plan.id] = occurrence.date
        persistSchedulingUsage()
    }

    private func persistSchedulingUsage() {
        if persists, let data = try? JSONEncoder().encode(schedulingUsage) {
            defaults.set(data, forKey: "scheduleUsage.v1")
        }
    }

    static func smokeTestFailures() -> [String] {
        let checks = [
            ("Break history", historySmokeCheck()),
            ("Sleep and wake", sleepResetSmokeCheck()),
            ("Ending a paused break", finishingPausedBreakSmokeCheck()),
            ("Strict break countdown", strictLockoutSmokeCheck()),
            ("Break and preview titles", breakTitleSmokeCheck()),
            ("Active timer", activePulseSmokeCheck()),
            ("Paused timer", pausedPulseSmokeCheck()),
            ("Menu bar and General timer", timerStatusSmokeCheck()),
            (
                "Custom break duration",
                customBreakSeconds(minutes: "1", seconds: " 30 ") == 90
                    && customBreakSeconds(minutes: "", seconds: "5") == 5
                    && customBreakSeconds(minutes: "120", seconds: "") == 7200
                    && customBreakSeconds(minutes: "120", seconds: "1") == nil
                    && customBreakSeconds(minutes: "0", seconds: "4") == nil
                    && customBreakSeconds(minutes: "-1", seconds: "90") == nil
            ),
            ("Planned break timing", plannedBreakSmokeCheck()),
            ("Advance skip limits", advanceSkipSmokeCheck()),
            ("Missed breaks on wake", plannedBreakWakeSmokeCheck()),
            ("One-off breaks during a pause", oneOffBreakSmokeCheck()),
            ("Visible break warning", previewWarningSmokeCheck()),
            ("Natural eye breaks", naturalBreakSmokeCheck()),
            ("Returning after interruptions", returnFromPauseSmokeCheck()),
            ("Recording pauses", recordingAwarenessSmokeCheck()),
            ("Reminder expiry", reminderSmokeCheck()),
        ]
        return checks.compactMap { name, passed in passed ? nil : name }
    }

    private static func timerStatusSmokeCheck() -> Bool {
        let model = AppModel(persists: false, inputIdleSecondsProvider: { 0 })
        var settings = AppSettings()
        settings.pauseForMeetings = false
        settings.pauseForVideo = false
        settings.soundEnabled = false
        settings.longBreakEnabled = true
        settings.longBreakEvery = 1
        model.settings = settings
        let now = Date()
        model.engine = BreakEngine(settings: settings, now: now)
        guard model.timerStatus(at: now).summary == "Eye break in 20:00" else { return false }
        model.pause(for: .untilResumed)
        guard model.isManuallyPaused, model.manualPauseUntil == nil else { return false }
        model.resume()
        model.pause(for: .fifteenMinutes)
        guard let until = model.manualPauseUntil, model.timerStatus().seconds == nil,
            model.timerStatus().title.contains(until.formatted(.dateTime.hour().minute()))
        else { return false }
        model.setRemindersEnabled(false)
        guard model.timerStatus().title == "Reminders are off", !model.isManuallyPaused else { return false }
        model.startBreak()
        guard model.timerStatus().summary == "Break ends in 0:20", let end = model.engine.countdownDeadline else {
            return false
        }
        model.pulse(now: end, inputIdleSeconds: 0)
        guard model.isStopped, model.records.count == 1, model.records[0].completed else { return false }
        model.setRemindersEnabled(true)
        guard model.engine.phase == .focusing, model.timerStatus().title == "Long break" else { return false }
        model.previewBreak()
        guard model.timerStatus().title == "Break preview" else { return false }
        model.closePreview()
        return model.timerStatus().title == "Long break" && model.records.count == 1
    }

    private static func workflowModel(
        start: Date, plans: [PlannedBreak] = [], configure: (inout AppSettings) -> Void = { _ in }
    ) -> AppModel {
        let model = AppModel(persists: false, inputIdleSecondsProvider: { 0 })
        var settings = AppSettings()
        settings.pauseForMeetings = false
        settings.pauseForVideo = false
        settings.soundEnabled = false
        settings.plannedBreaks = plans
        configure(&settings)
        model.settings = settings
        model.engine = BreakEngine(settings: settings, now: start)
        model.lastPulse = start
        return model
    }

    private static func plannedBreakSmokeCheck() -> Bool {
        guard let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) else {
            return false
        }
        var plan = PlannedBreak()
        plan.days = Set(ScheduleDay.allCases)
        plan.title = "Lunch"
        let before = noon.addingTimeInterval(-600)
        let model = workflowModel(start: before, plans: [plan])
        guard model.timerStatus(at: before).summary == "Planned break in 10:00" else { return false }
        model.snooze(seconds: 300, now: before)
        guard model.timerStatus(at: before).summary == "Planned break in 15:00",
            model.schedulingUsage.daily?.snoozes == 1
        else { return false }
        model.pulse(now: noon, inputIdleSeconds: 3)
        guard model.engine.phase == .focusing, model.engine.remainingSeconds == 300 else { return false }
        model.pulse(now: noon.addingTimeInterval(295), inputIdleSeconds: 0)
        model.pulse(now: noon.addingTimeInterval(300), inputIdleSeconds: 3)
        guard model.engine.currentBreakSource == .planned, model.engine.remainingSeconds == 900,
            model.schedulingUsage.handledPlans[plan.id] == noon
        else { return false }
        model.snooze(seconds: 300, now: noon.addingTimeInterval(310))
        model.pulse(now: noon.addingTimeInterval(605), inputIdleSeconds: 0)
        model.pulse(now: noon.addingTimeInterval(610), inputIdleSeconds: 3)
        guard model.engine.phase == .resting, model.engine.remainingSeconds == 900,
            model.displayBreakMessage == "Lunch", model.records.count == 1, !model.records[0].completed
        else { return false }

        // A regular break 4:58 before lunch must never announce or wait at zero.
        let overlap = workflowModel(start: noon.addingTimeInterval(-1498), plans: [plan])
        for offset in [-303.0, -298, -60, -6] {
            let now = noon.addingTimeInterval(offset)
            overlap.pulse(now: now, inputIdleSeconds: 3)
            guard overlap.engine.phase == .focusing, overlap.timerStatus(at: now).scheduledDate == noon
            else { return false }
        }
        overlap.pulse(now: noon.addingTimeInterval(-5), inputIdleSeconds: 3)
        guard overlap.isShowingHeadsUp, overlap.engine.remainingSeconds == 5 else { return false }
        overlap.pulse(now: noon, inputIdleSeconds: 2.9)
        guard overlap.isShowingHeadsUp else { return false }
        overlap.pulse(now: noon.addingTimeInterval(1), inputIdleSeconds: 3)
        return overlap.engine.currentBreakSource == .planned && overlap.engine.remainingSeconds == 900
    }

    private static func advanceSkipSmokeCheck() -> Bool {
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()),
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: noon)
        else { return false }
        var plan = PlannedBreak()
        plan.days = Set(ScheduleDay.allCases)
        let start = noon.addingTimeInterval(-600)
        let disabled = workflowModel(start: start, plans: [plan]) { $0.allowsAdvanceSkips = false }
        disabled.skipUpcomingBreak(now: start)
        guard disabled.schedulingUsage.daily == nil,
            disabled.nextPlannedBreak(now: start, calendar: calendar)?.date == noon
        else { return false }

        let model = workflowModel(start: start, plans: [plan]) { $0.advanceSkipsPerDay = 1 }
        let deadline = model.engine.countdownDeadline
        model.skipUpcomingBreak(now: start)
        guard model.schedulingUsage.handledPlans[plan.id] == noon,
            model.schedulingUsage.daily?.advanceSkips == 1, model.engine.countdownDeadline == deadline,
            !model.canSkipUpcomingBreak(at: start, calendar: calendar),
            model.canSkipUpcomingBreak(at: tomorrow, calendar: calendar)
        else { return false }
        model.skipUpcomingBreak(now: start.addingTimeInterval(1))
        guard model.engine.countdownDeadline == deadline, model.records.isEmpty else { return false }

        // A plan already showing its warning must respect the same limit.
        let warning = workflowModel(start: start, plans: [plan]) { $0.advanceSkipsPerDay = 1 }
        let notice = noon.addingTimeInterval(-5)
        warning.pulse(now: notice, inputIdleSeconds: 0)
        guard warning.isShowingHeadsUp, warning.engine.plannedBreak?.plan.id == plan.id else { return false }
        warning.schedulingUsage.daily = model.schedulingUsage.daily
        warning.skipUpcomingBreak(now: notice)
        guard warning.isShowingHeadsUp, warning.schedulingUsage.handledPlans.isEmpty else { return false }
        warning.settings.advanceSkipsPerDay = 0
        warning.skipUpcomingBreak(now: notice)
        return !warning.isShowingHeadsUp && warning.engine.plannedBreak == nil
            && warning.schedulingUsage.daily?.advanceSkips == 2 && warning.records.isEmpty
    }

    private static func plannedBreakWakeSmokeCheck() -> Bool {
        guard let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) else {
            return false
        }
        var lunch = PlannedBreak()
        lunch.days = Set(ScheduleDay.allCases)
        var stretch = PlannedBreak()
        stretch.days = lunch.days
        stretch.startMinute = 13 * 60
        for offset in [-1200.0, -5] {
            let asleep = noon.addingTimeInterval(offset)
            let awake = noon.addingTimeInterval(10800)
            let model = workflowModel(start: asleep, plans: [lunch, stretch])
            model.pulse(now: asleep, inputIdleSeconds: 0)
            model.isSleeping = true
            model.pulse(now: asleep, inputIdleSeconds: 0)
            model.isSleeping = false
            model.pulse(now: awake, inputIdleSeconds: 0)
            guard model.engine.phase == .focusing, model.engine.remainingSeconds == 1200 else { return false }
            model.pulse(now: awake.addingTimeInterval(6), inputIdleSeconds: 3)
            guard model.engine.phase == .focusing, model.engine.plannedBreak == nil, model.records.isEmpty
            else { return false }
        }
        return true
    }

    private static func oneOffBreakSmokeCheck() -> Bool {
        let now = Date()
        let calendar = Calendar.current
        let upcoming = now.addingTimeInterval(600)
        var plan = PlannedBreak()
        plan.days = Set(ScheduleDay.allCases)
        plan.startMinute = calendar.component(.hour, from: upcoming) * 60 + calendar.component(.minute, from: upcoming)
        let model = workflowModel(start: now, plans: [plan])
        guard model.plannedBreakActionTitle != nil else { return false }
        let until = now.addingTimeInterval(3600)
        model.pause(until: until)
        model.startBreak()
        guard let end = model.engine.countdownDeadline, model.engine.remainingSeconds == 20,
            model.schedulingUsage.handledPlans.isEmpty
        else { return false }
        model.pulse(now: end, inputIdleSeconds: 0)
        guard model.engine.phase == .paused, model.manualPauseUntil == until, model.isManuallyPaused,
            model.records.count == 1, model.records[0].completed
        else { return false }
        model.pause(minutes: nil)
        model.startBreak(kind: .long)
        model.skipBreak()
        guard model.engine.phase == .paused, model.isManuallyPaused, model.manualPauseUntil == nil else { return false }
        model.pause(seconds: 5)
        model.startBreak()
        guard let expiry = model.engine.countdownDeadline else { return false }
        model.pulse(now: expiry, inputIdleSeconds: 0)
        guard model.engine.phase == .focusing, !model.isManuallyPaused else { return false }
        model.startNextBreak()
        return model.engine.currentBreakSource == .planned && model.engine.remainingSeconds == 900
    }

    private static func previewWarningSmokeCheck() -> Bool {
        let now = Date()
        let model = workflowModel(start: now.addingTimeInterval(-1195))
        model.previewBreak()
        model.pulse(now: now, inputIdleSeconds: 0)
        model.pulse(now: now.addingTimeInterval(6), inputIdleSeconds: 6)
        guard model.isPreviewing, !model.isShowingHeadsUp, model.records.isEmpty else { return false }
        model.closePreview(now: now.addingTimeInterval(6))
        guard model.isShowingHeadsUp, model.engine.remainingSeconds == 5 else { return false }
        model.pulse(now: now.addingTimeInterval(10), inputIdleSeconds: 4)
        guard model.isShowingHeadsUp, model.engine.remainingSeconds == 1 else { return false }
        model.pulse(now: now.addingTimeInterval(11), inputIdleSeconds: 5)
        return model.engine.phase == .resting && model.engine.remainingSeconds == 20 && model.records.isEmpty
    }

    private static func naturalBreakSmokeCheck() -> Bool {
        let now = Date()
        let model = workflowModel(start: now.addingTimeInterval(-1195))
        model.pulse(now: now, inputIdleSeconds: 25)
        guard model.engine.phase == .paused else { return false }
        model.pulse(now: now.addingTimeInterval(10), inputIdleSeconds: 0)
        guard model.engine.phase == .focusing, model.engine.remainingSeconds == 1200, model.records.isEmpty
        else { return false }
        model.settings.resetAfterIdle = false
        model.engine = BreakEngine(settings: model.settings, now: now.addingTimeInterval(-1195))
        model.pulse(now: now, inputIdleSeconds: 25)
        return model.isShowingHeadsUp && model.engine.remainingSeconds == 5
    }

    private static func returnFromPauseSmokeCheck() -> Bool {
        let now = Date()
        let model = workflowModel(start: now.addingTimeInterval(-1195))
        model.pulse(now: now, inputIdleSeconds: 0)
        model.setManualRecordingMode(true)
        guard model.engine.phase == .paused else { return false }
        model.recordingAwareness.manualModeEnabled = false
        model.pulse(now: now.addingTimeInterval(600), inputIdleSeconds: 0)
        guard model.engine.phase == .focusing, model.engine.remainingSeconds == 60,
            model.schedulingUsage.daily == nil
        else { return false }

        let retry = workflowModel(start: now)
        retry.startCustomBreak(durationSeconds: 90, message: "Stretch")
        retry.snooze(seconds: 300, now: now.addingTimeInterval(1))
        retry.pulse(now: now.addingTimeInterval(121), inputIdleSeconds: 120)
        retry.pulse(now: now.addingTimeInterval(130), inputIdleSeconds: 0)
        return retry.engine.phase == .focusing && retry.engine.remainingSeconds == 180
            && retry.engine.nextBreakDurationSeconds == 90 && retry.timerStatus().title == "Custom break"
    }

    private func advanceCustomWellness(elapsed: TimeInterval, now: Date) {
        let reminders = settings.customWellnessReminders.filter(\.isEnabled)
        for reminder in reminders {
            customWellnessElapsed[reminder.id, default: 0] += elapsed
        }
        guard !isPreviewing, reminderText == nil,
            let due = reminders.first(where: {
                customWellnessElapsed[$0.id, default: 0] >= TimeInterval($0.intervalMinutes * 60)
            })
        else { return }
        customWellnessElapsed[due.id] = 0
        presentCustomWellness(due, now: now)
    }

    private func presentCustomWellness(
        _ reminder: CustomWellnessReminder, now: Date, preview: Bool = false
    ) {
        guard !isPreviewing, engine.phase != .resting, !isQuietForRecording else { return }
        if reminder.showsOnScreen {
            showReminder(.custom(reminder), now: now, preview: preview, duration: 4)
        }
        breakSoundPlayer.playWellnessTone(reminder.tone, volume: settings.wellnessPresentation.volume)
    }

    private func showReminder(
        _ kind: ReminderKind, now: Date, preview: Bool = false, duration: TimeInterval = 1.5
    ) {
        guard !isPreviewing && engine.phase != .resting && !isQuietForRecording,
            preview || engine.phase != .paused || (kind != .headsUp && canShowWellnessDuringAdaptivePause)
        else { return }
        expiredReminderPreview = false
        reminderKind = kind
        isReminderPreview = preview
        reminderText = kind.message
        reminderExpiresAt = now.addingTimeInterval(kind == .headsUp ? 10 : duration)
        if kind == .blink || kind == .posture {
            let wellness = settings.wellnessPresentation
            let tone = kind == .blink ? wellness.blinkTone : wellness.postureTone
            breakSoundPlayer.playWellnessTone(tone, volume: wellness.volume)
        }
        coordinator?.synchronizeReminder()
    }

    static func reminderSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.idlePauseEnabled = false
        model.settings.blinkReminderEnabled = true
        model.settings.postureReminderEnabled = true
        model.blinkElapsed = Double(model.settings.blinkIntervalMinutes * 60)
        model.postureElapsed = Double(model.settings.postureIntervalMinutes * 60)
        model.pulse()
        guard model.reminderKind == .posture, model.reminderText != nil else { return false }
        model.pulse()
        guard model.reminderKind == .posture else { return false }
        model.dismissReminder()
        model.pulse()
        guard model.reminderKind == .blink, model.reminderText != nil else { return false }
        model.pause(minutes: nil)
        let remaining = model.engine.remainingSeconds
        let history = model.records
        var custom = CustomWellnessReminder()
        custom.message = "Drink water."
        custom.intervalMinutes = 2
        for (kind, duration) in [(ReminderKind.blink, 1.5), (.posture, 1.5), (.custom(custom), 4)] {
            let presentedAt = Date()
            model.previewReminder(kind)
            guard model.reminderText == kind.message, let expiry = model.reminderExpiresAt,
                abs(expiry.timeIntervalSince(presentedAt) - duration) < 0.1
            else { return false }
            model.pulse(now: expiry.addingTimeInterval(-0.01), inputIdleSeconds: 0)
            guard model.reminderText != nil, model.isReminderPreview else { return false }
            model.pulse(now: expiry, inputIdleSeconds: 0)
            guard model.reminderText == nil, !model.isReminderPreview,
                model.engine.remainingSeconds == remaining, model.records == history
            else { return false }
        }
        model.settings.customWellnessReminders = [custom]
        model.customWellnessElapsed[custom.id] = 120
        model.pulse(now: Date(), inputIdleSeconds: 0)
        guard model.reminderText == nil, model.customWellnessElapsed[custom.id] == 120 else { return false }
        model.resume()
        model.pulse(now: Date(), inputIdleSeconds: 0)
        return model.reminderKind == .custom(custom) && model.reminderText == custom.message
            && model.customWellnessElapsed[custom.id] == 0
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
            model.completedCount(on: yesterday) == 3, model.skippedCount(on: yesterday) == 1,
            model.recentBreaks(on: today) == Array(records.prefix(4)),
            model.recentBreaks(on: yesterday) == Array(records[4..<8])
        else { return false }
        // A different calendar must invalidate already populated day buckets.
        model.historyCalendar = Calendar(identifier: calendar.identifier == .gregorian ? .buddhist : .gregorian)
        model.completedDays = [:]
        guard model.completedToday == 3 else { return false }
        let newest = BreakRecord(date: today.addingTimeInterval(60), durationSeconds: 30, kind: .short, completed: true)
        model.records.append(newest)
        guard model.completedToday == 4, model.restedTodaySeconds == 90, model.recentBreaks(on: today).first == newest
        else {
            return false
        }
        model.clearHistory()
        return model.completedToday == 0 && model.restedTodaySeconds == 0 && model.recentBreaks(on: today).isEmpty
    }

    static func breakTitleSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.idlePauseEnabled = false
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.soundEnabled = false
        model.settings.breakMessage = "Rest your eyes."
        model.settings.breakPresentation.longBreakMessage = "Take a walk."

        model.previewBreak(kind: .long)
        let preview = model.displayBreakMessage
        guard preview == "Take a walk." else { return false }
        model.settings.breakPresentation.longBreakMessage = "New long-break title"
        guard model.displayBreakMessage == preview, model.records.isEmpty else { return false }
        model.closePreview()

        model.startBreak()
        let active = model.displayBreakMessage
        guard active == "Rest your eyes." else { return false }
        model.settings.breakMessage = "New short-break title"
        model.pause(minutes: nil)
        model.previewBreak(kind: .long)
        model.closePreview()
        model.resume()
        guard model.displayBreakMessage == active else { return false }
        model.skipBreak()

        model.startCustomBreak(durationSeconds: 25, message: "Drink water.")
        return model.displayBreakMessage == "Drink water."
    }

    static func finishingPausedBreakSmokeCheck() -> Bool {
        for holding in [false, true] {
            let model = AppModel(persists: false)
            model.settings.idlePauseEnabled = false
            model.settings.pauseForMeetings = false
            model.settings.pauseForVideo = false
            model.settings.soundEnabled = false
            model.settings.breakPresentation.holdUntilEnded = holding
            let now = Date()
            let began = holding ? now.addingTimeInterval(-Double(model.settings.breakDurationSeconds)) : now
            _ = model.engine.startBreak(now: began)
            _ = model.engine.tick(now: now)
            model.pause(minutes: nil)
            guard model.engine.phase == .paused, model.engine.isHoldingCompletedBreak == holding else { return false }
            if holding { model.endHeldBreak() } else { model.skipBreak() }
            guard model.engine.phase == .paused, !model.engine.hasActiveBreak, model.records.count == 1,
                model.records[0].completed == holding
            else { return false }
        }
        return true
    }

    static func recordingAwarenessSmokeCheck() -> Bool {
        let model = AppModel(persists: false, inputIdleSecondsProvider: { 0 })
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.soundEnabled = false
        model.settings.adaptivePause.keepWellnessReminders = true
        model.previewReminder(.blink)
        guard model.reminderText != nil else { return false }
        model.setManualRecordingMode(true)
        guard model.engine.phase == .paused, model.reminderText == nil,
            !model.canShowWellnessDuringAdaptivePause
        else { return false }
        model.previewBreak()
        model.previewReminder(.posture)
        model.startBreak()
        guard !model.isPreviewing, model.reminderText == nil, !model.engine.hasActiveBreak else { return false }
        do {
            try model.reportRecordingSession("first", active: true)
            try model.reportRecordingSession("first", active: true)
            try model.reportRecordingSession("second", active: true)
            model.setManualRecordingMode(false)
            try model.reportRecordingSession("first", active: false)
            guard model.isQuietForRecording, model.engine.phase == .paused else { return false }
            try model.reportRecordingSession("second", active: false)
            guard !model.isQuietForRecording, model.engine.phase == .focusing else { return false }
        } catch {
            return false
        }
        model.startBreak()
        let remaining = model.engine.remainingSeconds
        var mirrored = model.recordingAwareness
        mirrored.isDisplayMirrored = true
        model.applyRecordingAwareness(mirrored)
        guard model.engine.phase == .paused, model.engine.hasActiveBreak, model.engine.remainingSeconds == remaining
        else { return false }
        model.pause(minutes: nil)
        mirrored.isDisplayMirrored = false
        model.applyRecordingAwareness(mirrored)
        guard model.engine.phase == .paused, !model.isQuietForRecording else { return false }
        model.resume()
        return model.engine.phase == .resting && model.engine.remainingSeconds == remaining && model.records.isEmpty
    }

    static func strictLockoutSmokeCheck() -> Bool {
        let model = AppModel(persists: false, inputIdleSecondsProvider: { 0 })
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.soundEnabled = false
        model.settings.breakPresentation.strictLockoutEnabled = true
        model.settings.breakPresentation.holdUntilEnded = true

        model.previewBreak()
        guard model.isPreviewing, !model.engine.isStrictBreak else { return false }
        model.handleEscape()
        guard !model.isPreviewing, model.records.isEmpty else { return false }

        model.startBreak()
        guard model.engine.isStrictBreak, let deadline = model.engine.countdownDeadline else { return false }
        let duration = model.engine.remainingSeconds
        model.handleEscape()
        model.handleEscape()
        model.skipBreak()
        model.snooze(minutes: 5)
        model.pause(minutes: nil)
        model.setRemindersEnabled(false)
        model.startBreak(kind: .long)
        model.setManualRecordingMode(true)
        model.settings.breakPresentation.strictLockoutEnabled = false
        model.settings.breakDurationSeconds = 5
        model.setSleeping(true)
        guard model.engine.isStrictBreak, model.engine.phase == .resting, model.engine.countdownDeadline == deadline,
            !model.escapeArmed, !model.canSnooze, !model.isStopped, model.hidesStrictBreakWindows, model.records.isEmpty
        else { return false }
        model.pulse(now: deadline, inputIdleSeconds: 0)
        guard !model.engine.isStrictBreak, model.engine.phase == .paused, model.records.count == 1,
            model.records[0].completed, model.records[0].durationSeconds == duration
        else { return false }
        model.setSleeping(false)
        guard model.engine.phase == .paused else { return false }
        model.setManualRecordingMode(false)
        model.startBreak()
        guard model.engine.phase == .resting, !model.engine.isStrictBreak else { return false }
        let now = Date()
        model.handleEscape(now: now)
        guard model.escapeArmed else { return false }
        model.handleEscape(now: now.addingTimeInterval(1))
        return model.engine.phase == .focusing && model.records.count == 2 && !model.records[1].completed
    }

    static func sleepResetSmokeCheck() -> Bool {
        for (idleEnabled, resetEnabled) in [(true, true), (true, false), (false, true)] {
            for duringBreak in [false, true] {
                let model = AppModel(persists: false, inputIdleSecondsProvider: { 0 })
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
        for (threshold, resets) in [(1, true), (5, false)] {
            let model = AppModel(persists: false, inputIdleSecondsProvider: { 0 })
            model.settings.pauseForMeetings = false
            model.settings.pauseForVideo = false
            model.settings.idleThresholdMinutes = 1
            model.settings.adaptivePause.idleResetThresholdMinutes = threshold
            let now = Date()
            model.engine = BreakEngine(settings: model.settings, now: now.addingTimeInterval(-120))
            model.synchronizePause(now: now, inputIdleSeconds: 90)
            guard model.engine.phase == .paused else { return false }
            let remaining = model.engine.remainingSeconds
            model.synchronizePause(now: now.addingTimeInterval(5), inputIdleSeconds: 0)
            let expected = resets ? model.settings.breakIntervalMinutes * 60 : remaining
            guard model.engine.phase == .focusing, model.engine.remainingSeconds == expected else { return false }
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
        guard model.isShowingHeadsUp, model.engine.remainingSeconds == 0,
            model.timerStatus().summary == "Waiting for a pause"
        else { return false }
        let count = publications
        model.pulse(now: warning.addingTimeInterval(5.5), inputIdleSeconds: 2.9)
        guard publications == count, model.records.isEmpty else { return false }
        model.pulse(now: warning.addingTimeInterval(6), inputIdleSeconds: 3)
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
        model.pause(minutes: 1)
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
        dismissReminder(now: now)
        guard isShowingHeadsUp, presentationMatches() else { return false }
        pulse(now: now.addingTimeInterval(5), inputIdleSeconds: 0)
        guard isShowingHeadsUp, engine.remainingSeconds == 0, presentationMatches() else { return false }
        pulse(now: now.addingTimeInterval(20), inputIdleSeconds: 2.9)
        guard isShowingHeadsUp, records.isEmpty, presentationMatches() else { return false }
        pause(minutes: nil)
        guard !isShowingHeadsUp, presentationMatches() else { return false }
        manuallyPaused = false
        let resumedAt = Date()
        synchronizePause(now: resumedAt, inputIdleSeconds: 2.9)
        refreshPresentation()
        guard isShowingHeadsUp, presentationMatches() else { return false }
        previewBreak()
        guard isPreviewing, presentationMatches() else { return false }
        closePreview(now: resumedAt)
        guard isShowingHeadsUp, engine.remainingSeconds == 5, presentationMatches() else { return false }
        pulse(now: resumedAt.addingTimeInterval(5), inputIdleSeconds: 3)
        guard engine.phase == .resting, engine.remainingSeconds == settings.breakDurationSeconds,
            presentationMatches()
        else { return false }
        skipBreak()
        clearHistory()
        return presentationMatches()
    }

    private func refreshPresentation() {
        browserBridge.publish(
            preferences: settings.browser, tracksScreenTime: settings.recordScreenTime,
            resting: engine.phase == .resting && !isPreviewing, strict: engine.isStrictBreak,
            strictDeadline: engine.isStrictBreak ? engine.countdownDeadline : nil)
        let status = timerStatus()
        if persists {
            breakWidgetPublisher.publish(engine: engine, stopped: isStopped, scheduledDate: status.scheduledDate)
        }
        if engine.phase != .resting || isPreviewing || engine.isStrictBreak {
            escapeExpiresAt = nil
            if escapeArmed { escapeArmed = false }
        }
        coordinator?.synchronizeBreakWindows()
        coordinator?.synchronizeReminder()
        coordinator?.updateStatusItem(status)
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
        for stage in BreakSoundStage.allCases
        where oldValue.breakSounds[keyPath: stage.customName] != nil
            && settings.breakSounds[keyPath: stage.customName] == nil
        {
            breakSoundPlayer.removeCustomSound(stage)
        }
        engine.updateSettings(settings, now: Date())
        if let planned = engine.plannedBreak, !engine.hasActiveBreak, !settings.plannedBreaks.contains(planned.plan) {
            consume(engine.skipBreak(now: Date()))
            snoozesForCurrentBreak = 0
        }
        if oldValue.blinkReminderEnabled != settings.blinkReminderEnabled { blinkElapsed = 0 }
        if oldValue.postureReminderEnabled != settings.postureReminderEnabled { postureElapsed = 0 }
        if oldValue.customWellnessReminders != settings.customWellnessReminders {
            let unchanged = settings.customWellnessReminders.filter { reminder in
                oldValue.customWellnessReminders.contains {
                    $0.id == reminder.id && $0.isEnabled == reminder.isEnabled
                        && $0.intervalMinutes == reminder.intervalMinutes
                }
            }
            customWellnessElapsed = customWellnessElapsed.filter { entry in unchanged.contains { $0.id == entry.key } }
        }
        if oldValue.launchAtLogin != settings.launchAtLogin && persists { updateLoginItem() }
        if persists, let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: "settings.v1") }
        synchronizingSettings = false
        if oldValue.appearance != settings.appearance { coordinator?.applyAppearance() }
        if oldValue.globalShortcuts != settings.globalShortcuts { coordinator?.refreshGlobalShortcuts() }
        if oldValue.adaptivePause.pauseForDisplayMirroring != settings.adaptivePause.pauseForDisplayMirroring {
            refreshDisplayMirroring()
        }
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
