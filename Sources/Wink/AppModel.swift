import AppKit
import Combine
import CoreGraphics
import ImageIO
import ServiceManagement
import UniformTypeIdentifiers
import WinkCore

enum ReminderKind: Equatable {
    case headsUp, posture, blink
    case custom(CustomWellnessReminder)

    var message: String {
        switch self {
        case .headsUp: "Break coming up"
        case .posture: "Sit up straight"
        case .blink: "Blink a few times"
        case .custom(let reminder): reminder.message
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    private enum WakeMode: Equatable {
        case full
        case fastCountdown
        case idleReturn
    }

    private struct PlannedBreakCache {
        let generation: Int
        let calendar: Calendar
        let from: Date
        let through: Date
        let occurrence: PlannedBreakOccurrence?
    }

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()
    private static let settingsBreakImageMaxPixels = 600

    @Published var settings: AppSettings {
        didSet { settingsDidChange(oldValue: oldValue) }
    }
    private(set) var settingsRevision: UInt64 = 0
    @Published private(set) var engine: BreakEngine
    @Published private(set) var records: [BreakRecord] {
        didSet {
            if !isAppendingRecord {
                completedDays = nil
                recentRecords = nil
            }
        }
    }
    @Published var selectedPage = "general" {
        didSet { selectedPageDidChange(oldValue: oldValue) }
    }
    @Published var reminderText: String?
    @Published private(set) var reminderKind: ReminderKind = .posture
    @Published private(set) var isReminderPreview = false
    @Published private(set) var recordingAwareness = RecordingAwareness()
    @Published var launchAtLoginError: String?
    @Published private(set) var breakImage: NSImage? {
        didSet { breakImageRevision &+= 1 }
    }
    private(set) var breakImageRevision: UInt64 = 0
    @Published private(set) var breakImageError: String?
    @Published private(set) var isPreviewing = false
    @Published private(set) var previewBreakKind: BreakKind = .short
    @Published private var previewBreakTitle: String?
    @Published private var activeBreakTitle: String?
    @Published private(set) var escapeArmed = false
    @Published private(set) var isStopped = false
    @Published var unavailableShortcuts = Set<ShortcutAction>()
    @Published private(set) var breakShortcutResult: String?
    @Published private(set) var settingsResetCount = 0

    weak var coordinator: AppDelegate?
    private let defaults: UserDefaults
    private let persists: Bool
    private let publishesWidget: Bool
    private let inputIdleSecondsProvider: () -> TimeInterval
    private let adaptivePauseReasonProvider: (() -> String?)?
    private let continuousNowProvider: () -> ContinuousClock.Instant
    private let uptimeProvider: () -> TimeInterval
    private let nowProvider: () -> Date
    private let breakImageDirectory: URL
    private let breakSoundPlayer: BreakSoundPlayer
    private lazy var breakWidgetPublisher = BreakWidgetPublisher()
    private let activityMonitor = ActivityMonitor()
    private let focusFilterAvailable = FocusPauseIntent.isPackaged
    private var focusReloadTask: Task<Void, Never>?
    private var focusReloadGeneration = 0
    private var pendingForcedFocusReload = false
    private var displayConfigurationObserver: DisplayConfigurationObserver?
    private var lastFocusReloadAt = Date.distantPast
    private var adaptivePauseActive = false
    private var adaptivePauseEndedAt: Date?
    private(set) var isSchedulerRunning = false
    private var pulseTimer: Timer?
    private var wakeMode: WakeMode = .full
    private var scheduledWakeDate: Date?
    private var scheduledTolerance: TimeInterval = 0
    private var fullWakeDate: Date?
    private var fullWakeTolerance: TimeInterval = 0.05
    private var synchronizingSettings = false
    private var manuallyPaused = false
    private var manualPauseUntil: Date?
    private var pauseAfterBreak = false
    private var focusPausedAt: Date?
    private var scheduledPausedAt: Date?
    private var schedulingUsage = ScheduleUsage()
    private var snoozesForCurrentBreak = 0
    private var pausedForIdle = false
    private var idlePauseStartedAt: Date?
    private var longestIdlePause: TimeInterval = 0
    private var activeIdleThreshold: TimeInterval = 0
    private var isSleeping = false
    private var isDisplaySleeping = false
    private var isLocked = false
    private var lockStartedAt: Date?
    private var lastPulseAt = Date()
    private var lastPulseUptime = ProcessInfo.processInfo.systemUptime
    private var lastObservedIdle: TimeInterval = 0
    private var wasIdleBeyondScreenTime = false
    private var lastTrackedApp: (bundleID: String, name: String)?
    private var strictBreakStartedAt: ContinuousClock.Instant?
    private var resumePlannedFloor: Date?
    private var blinkElapsed: TimeInterval = 0
    private var postureElapsed: TimeInterval = 0
    private var customWellnessElapsed: [UUID: TimeInterval] = [:]
    private var reminderExpiresAt: Date?
    private(set) var expiredReminderPreview = false
    private var escapeExpiresAt: Date?
    private var completedDays: [Date: (count: Int, seconds: Int, skipped: Int)]?
    private var historyCalendar: Calendar?
    private var recentRecords: (day: DateInterval, records: [BreakRecord])?
    private var isAppendingRecord = false
    private var systemCalendar = Calendar.current
    private var nextMidnight = Date.distantPast
    private var activityCalendar = Calendar.current
    private var activityDay = Date.distantPast
    private var lastPublishedPlannedSecond: Int?
    private var plannedBreakCacheGeneration = 0
    private var plannedBreakCache: PlannedBreakCache?
    private var manualPauseReasonCache: (until: Date, day: Date, calendar: Calendar, text: String)?
    private var breakImagePrewarmTask: Task<Void, Never>?
    private var breakImageLoadGeneration = 0
    private var breakImageLoadedMaxPixels = 0
    private var importingBreakImage = false
    private var isSliderEditing = false
    private var hasPendingSliderPersistence = false
    private var sliderPersistTimer: Timer?
    let screenTime: ScreenTimeTracker
    private let browserBridge: BrowserBridge
    private let breakShortcutRunner = BreakShortcutRunner()

    var currentCalendar: Calendar { isSchedulerRunning ? systemCalendar : .current }

    init(
        defaults: UserDefaults = .standard, persists: Bool = true, breakImageDirectory: URL? = nil,
        inputIdleSecondsProvider: (() -> TimeInterval)? = nil,
        adaptivePauseReasonProvider: (() -> String?)? = nil,
        continuousNowProvider: (() -> ContinuousClock.Instant)? = nil,
        uptimeProvider: (() -> TimeInterval)? = nil,
        nowProvider: (() -> Date)? = nil,
        eagerBreakImage: Bool = true
    ) {
        self.defaults = defaults
        self.persists = persists
        self.publishesWidget = persists && breakImageDirectory == nil
        self.inputIdleSecondsProvider = inputIdleSecondsProvider ?? { Self.inputIdleSeconds }
        self.adaptivePauseReasonProvider = adaptivePauseReasonProvider
        self.continuousNowProvider = continuousNowProvider ?? { ContinuousClock().now }
        self.uptimeProvider = uptimeProvider ?? { ProcessInfo.processInfo.systemUptime }
        let nowProvider = nowProvider ?? { Date() }
        self.nowProvider = nowProvider
        let initialNow = nowProvider()
        self.breakImageDirectory =
            breakImageDirectory
            ?? (persists
                ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("org.wink.Wink", isDirectory: true)
                : FileManager.default.temporaryDirectory.appendingPathComponent(
                    "Wink-\(UUID().uuidString)", isDirectory: true))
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
        engine = BreakEngine(settings: restored, now: initialNow)
        records =
            persists
            ? Self.decode(LossyArray<BreakRecord>.self, key: "history.v1", defaults: defaults)?.elements ?? [] : []
        if persists {
            schedulingUsage =
                Self.decode(ScheduleUsage.self, key: "scheduleUsage.v1", defaults: defaults)
                ?? ScheduleUsage()
            isStopped = defaults.bool(forKey: "remindersStopped.v1")
        }
        screenTime = ScreenTimeTracker(directory: persists ? self.breakImageDirectory : nil)
        browserBridge = BrowserBridge(dataDirectory: persists ? self.breakImageDirectory : nil)
        if eagerBreakImage, let path = restored.breakImagePath {
            let initialMaxPixels = Self.maxBreakImagePixels()
            let loaded = Self.loadBreakImage(at: path, maxPixelSize: initialMaxPixels)
            breakImage = loaded
            breakImageLoadedMaxPixels = loaded != nil ? initialMaxPixels : 0
        } else {
            breakImage = nil
            breakImageLoadedMaxPixels = 0
        }
        lastPulseAt = initialNow
        lastPulseUptime = self.uptimeProvider()
        if persists && SMAppService.mainApp.status == .requiresApproval {
            launchAtLoginError = "Allow Wink in System Settings → General → Login Items."
        }
    }

    func begin() {
        guard !isSchedulerRunning else { return }
        refreshDisplayMirroring()
        if persists && focusFilterAvailable {
            FocusPauseIntent.onChange = { [weak self] in
                self?.handleFocusFilterChanged()
            }
        }
        activityMonitor.onChange = { [weak self] in
            self?.handleMonitorChange()
        }
        let now = nowProvider()
        isSchedulerRunning = true
        systemCalendar = .current
        resetElapsedAnchor(now: now)
        lastTrackedApp = currentFrontmostApp()
        browserBridge.invalidateRegistrationCache()
        synchronizeDisplayObserver()
        reloadFocusFilter(now: now, force: true)
        pulse(now: now)
    }

    func stop() {
        let now = nowProvider()
        isSliderEditing = false
        flushPendingSettingsPersist()
        if isSchedulerRunning {
            flushPreTransitionElapsed(now: now)
        }
        focusReloadGeneration += 1
        pendingForcedFocusReload = false
        focusReloadTask?.cancel()
        focusReloadTask = nil
        if persists && focusFilterAvailable {
            FocusPauseIntent.onChange = nil
        }
        activityMonitor.onChange = nil
        activityMonitor.stop()
        displayConfigurationObserver?.invalidate()
        displayConfigurationObserver = nil
        cancelBreakImagePrewarm()
        breakSoundPlayer.stop()
        breakShortcutRunner.cancelAll()
        if publishesWidget { breakWidgetPublisher.stop() }
        pulseTimer?.invalidate()
        pulseTimer = nil
        isSchedulerRunning = false
        scheduledWakeDate = nil
        fullWakeDate = nil
        lastPublishedPlannedSecond = nil
        screenTime.save(now: now)
        browserBridge.stop()
    }

    private func synchronizeDisplayObserver() {
        let shouldObserve = isSchedulerRunning && settings.adaptivePause.pauseForDisplayMirroring
        if let observer = displayConfigurationObserver {
            observer.setActive(shouldObserve)
        } else if shouldObserve {
            displayConfigurationObserver = DisplayConfigurationObserver(active: true) { [weak self] in
                self?.refreshDisplayMirroring()
            }
        }
    }

    private func selectedPageDidChange(oldValue: String) {
        guard oldValue != selectedPage, selectedPage == "insights", isSchedulerRunning else { return }
        let now = nowProvider()
        flushPreTransitionElapsed(now: now)
        rescheduleTimer(now: now)
    }

    var isShowingHeadsUp: Bool { engine.phase == .preparing && !isPreviewing }
    var canShowWellnessDuringAdaptivePause: Bool {
        adaptivePauseActive && settings.adaptivePause.keepWellnessReminders && !isQuietForRecording
    }
    var isQuietForRecording: Bool { recordingAwareness.pauseReason != nil }
    var hidesStrictBreakWindows: Bool { engine.isStrictBreak && (isSleeping || isDisplaySleeping || isLocked) }
    var isManuallyPaused: Bool { manuallyPaused && !pauseAfterBreak }
    func recentBreaks(on date: Date) -> [BreakRecord] {
        let calendar = currentCalendar
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        if let recentRecords, recentRecords.day == day { return recentRecords.records }
        let entries = records.filter { $0.date >= day.start && $0.date < day.end }.sorted { $0.date > $1.date }
        let recent = Array(entries.prefix(8))
        recentRecords = (day, recent)
        return recent
    }
    func completedCount(on date: Date) -> Int {
        completedHistory[currentCalendar.startOfDay(for: date)]?.count ?? 0
    }
    func restedSeconds(on date: Date) -> Int {
        completedHistory[currentCalendar.startOfDay(for: date)]?.seconds ?? 0
    }
    func skippedCount(on date: Date) -> Int {
        completedHistory[currentCalendar.startOfDay(for: date)]?.skipped ?? 0
    }

    private var completedHistory: [Date: (count: Int, seconds: Int, skipped: Int)] {
        let calendar = currentCalendar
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

    private func appendRecord(_ record: BreakRecord) {
        isAppendingRecord = true
        defer { isAppendingRecord = false }
        records.append(record)
        // Keep several years of ordinary daily use without unbounded storage.
        if records.count > 20_000 {
            records.removeFirst(records.count - 20_000)
            completedDays = nil
            recentRecords = nil
            return
        }
        if var days = completedDays, let calendar = historyCalendar {
            let day = calendar.startOfDay(for: record.date)
            if record.completed {
                days[day, default: (0, 0, 0)].count += 1
                days[day, default: (0, 0, 0)].seconds += record.durationSeconds
            } else {
                days[day, default: (0, 0, 0)].skipped += 1
            }
            completedDays = days
        }
        if var cachedRecent = recentRecords,
            record.date >= cachedRecent.day.start && record.date < cachedRecent.day.end
        {
            let index = cachedRecent.records.firstIndex { record.date > $0.date } ?? cachedRecent.records.endIndex
            cachedRecent.records.insert(record, at: index)
            if cachedRecent.records.count > 8 { cachedRecent.records.removeLast() }
            recentRecords = cachedRecent
        }
    }
    func startBreak(kind: BreakKind = .short, now: Date = Date()) {
        beginManualBreak(now: now) { engine, now in engine.startBreak(now: now, kind: kind) }
    }

    var canStartCustomBreak: Bool { !engine.hasActiveBreak && !isQuietForRecording }

    var canRestartCycle: Bool {
        !isStopped && !isPreviewing && (engine.phase == .focusing || engine.phase == .preparing)
    }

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
        let plannedBreak = nextPlannedBreak(now: now, calendar: currentCalendar)
        beginManualBreak(now: now) { engine, now in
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
        guard canRestartCycle else { return }
        let now = Date()
        if isSchedulerRunning { flushPreTransitionElapsed(now: now) }
        engine.restartCycle(now: now)
        snoozesForCurrentBreak = 0
        dismissReminder(now: now)
        refreshPresentation(now: now)
    }

    private func beginManualBreak(now: Date = Date(), _ start: (inout BreakEngine, Date) -> [EngineEvent]) {
        guard canStartCustomBreak else { return }
        if isSchedulerRunning { flushPreTransitionElapsed(now: now) }
        isPreviewing = false
        pauseAfterBreak = manuallyPaused
        focusPausedAt = nil
        scheduledPausedAt = nil
        clearIdlePause()
        dismissReminder(now: now)
        consume(start(&engine, now), now: now)
        resetElapsedAnchor(now: now)
        refreshPresentation(now: now)
    }

    var canSnooze: Bool { canSnooze(at: Date(), calendar: currentCalendar) }

    var canSkipUpcomingBreak: Bool {
        canSkipUpcomingBreak(at: Date(), calendar: currentCalendar)
    }

    private func canSkipUpcomingBreak(at now: Date, calendar: Calendar) -> Bool {
        guard !isStopped, !engine.hasActiveBreak, !isPreviewing else { return false }
        return settings.allowsAdvanceSkips
            && (settings.advanceSkipsPerDay == 0
                || schedulingUsage.today(at: now, calendar: calendar).advanceSkips < settings.advanceSkipsPerDay)
    }

    private func canSnooze(at now: Date, calendar: Calendar) -> Bool {
        !isStopped && !engine.isStrictBreak && !engine.isHoldingCompletedBreak
            && (engine.phase != .paused || isManuallyPaused)
            && (settings.snoozesPerBreak == 0 || snoozesForCurrentBreak < settings.snoozesPerBreak)
            && (settings.snoozesPerDay == 0
                || schedulingUsage.today(at: now, calendar: calendar).snoozes < settings.snoozesPerDay)
    }

    func skipUpcomingBreak(now: Date = Date()) {
        let calendar = currentCalendar
        guard canSkipUpcomingBreak(at: now, calendar: calendar) else { return }
        let previousPulse = lastPulseAt
        let wasPaused = engine.phase == .paused
        if isSchedulerRunning { flushPreTransitionElapsed(now: now) }
        var today = schedulingUsage.today(at: now, calendar: calendar)
        today.advanceSkips += 1
        schedulingUsage.daily = today
        snoozesForCurrentBreak = 0
        if let planned = nextPlannedBreak(
            now: now, calendar: calendar, pulseBaseline: wasPaused ? now : previousPulse)
        {
            // Save the skipped occurrence and the daily allowance together.
            resolvePlannedBreak(planned, now: now)
            if engine.plannedBreak == planned {
                consume(engine.skipBreak(now: now), now: now)
                scheduledPausedAt = nil
            }
        } else {
            persistSchedulingUsage()
            consume(engine.skipBreak(now: now), now: now)
            scheduledPausedAt = nil
        }
        synchronizePause(now: now, previousPulse: previousPulse)
        dismissReminder(now: now)
        refreshPresentation(now: now)
    }

    func snooze(minutes: Int) {
        snooze(seconds: min(max(minutes, 1), 180) * 60)
    }

    func snooze(seconds: Int, now: Date = Date()) {
        if isPreviewing {
            closePreview(now: now)
            return
        }
        let calendar = currentCalendar
        guard canSnooze(at: now, calendar: calendar) else { return }
        let wasResting = engine.hasActiveBreak
        if wasResting {
            // Leaving resting state must not credit break duration as active focus time.
            resetElapsedAnchor(now: now)
            syncObservedIdle()
            lastTrackedApp = currentFrontmostApp()
        } else if isSchedulerRunning {
            flushPreTransitionElapsed(now: now)
        }
        let upcoming =
            engine.phase == .focusing || engine.phase == .paused
            ? nextPlannedBreak(now: now, calendar: calendar, pulseBaseline: engine.phase == .paused ? now : nil) : nil
        if !wasResting && engine.phase == .paused, upcoming != nil || engine.snoozedDurationSeconds != nil {
            // Time spent paused before snoozing must not expire the targeted plan or retry on resume,
            // while focusPausedAt retains the full pause duration for wellness reset and grace-period checks.
            scheduledPausedAt = now
        }
        let used = snoozesForCurrentBreak
        consume(engine.snooze(seconds: seconds, now: now, upcomingPlan: upcoming), now: now)
        guard !engine.isHoldingCompletedBreak else {
            refreshPresentation(now: now)
            return
        }
        snoozesForCurrentBreak = used + 1
        var today = schedulingUsage.today(at: now, calendar: calendar)
        today.snoozes += 1
        schedulingUsage.daily = today
        persistSchedulingUsage()
        if wasResting && !engine.hasActiveBreak {
            synchronizePause(now: now, previousPulse: lastPulseAt)
        }
        dismissReminder(now: now)
        refreshPresentation(now: now)
    }

    func skipBreak(now: Date = Date()) {
        guard !engine.isStrictBreak else { return }
        if isPreviewing {
            closePreview(now: now)
            return
        }
        if !engine.hasActiveBreak {
            skipUpcomingBreak(now: now)
            return
        }
        // Leaving resting state must not credit break time as active screen time or wellness elapsed.
        let previousPulse = lastPulseAt
        resetElapsedAnchor(now: now)
        syncObservedIdle()
        lastTrackedApp = currentFrontmostApp()
        consume(engine.skipBreak(now: now), now: now)
        synchronizePause(now: now, previousPulse: previousPulse)
        dismissReminder(now: now)
        refreshPresentation(now: now)
    }

    func handleEscape(isRepeat: Bool = false, now: Date = Date()) {
        guard !isRepeat else { return }
        if isPreviewing {
            closePreview(now: now)
            return
        }
        guard engine.phase == .resting, !engine.isStrictBreak else { return }
        if let expiry = escapeExpiresAt, now < expiry, expiry.timeIntervalSince(now) <= 2 {
            skipBreak(now: now)
        } else {
            escapeExpiresAt = now.addingTimeInterval(2)
            escapeArmed = true
            coordinator?.announce(engine.isHoldingCompletedBreak ? "Escape again to end" : "Escape again to skip")
            rescheduleTimer(now: now)
        }
    }

    func endHeldBreak(now: Date = Date()) {
        guard engine.isHoldingCompletedBreak else { return }
        // Leaving held break must not credit break time as active screen time or wellness elapsed.
        let previousPulse = lastPulseAt
        resetElapsedAnchor(now: now)
        syncObservedIdle()
        lastTrackedApp = currentFrontmostApp()
        consume(engine.endHeldBreak(now: now), now: now)
        synchronizePause(now: now, previousPulse: previousPulse)
        refreshPresentation(now: now)
    }

    func togglePause() {
        if isManuallyPaused { resume() } else { pause(minutes: nil) }
    }

    func pause(minutes: Int?, now: Date = Date()) {
        pause(seconds: minutes.map { min(max($0, 1), 1440) * 60 }, now: now)
    }

    func pause(seconds: Int?, now: Date = Date()) {
        pause(until: seconds.map { now.addingTimeInterval(TimeInterval(min(max(1, $0), 86_400))) }, now: now)
    }

    func pause(until date: Date?, now: Date = Date()) {
        guard !engine.isStrictBreak, !(isStopped && !engine.hasActiveBreak) else { return }
        let previousPulse = lastPulseAt
        let idle = isSchedulerRunning && !isPreviewing ? flushPreTransitionElapsed(now: now) : nil
        closePreview(now: now)
        pauseAfterBreak = false
        manuallyPaused = true
        manualPauseUntil = date
        manualPauseReasonCache = nil
        synchronizePause(now: now, inputIdleSeconds: idle, previousPulse: previousPulse)
        clearReminderState(now: now)
        refreshPresentation(now: now, idle: idle)
    }

    func resume(now: Date = Date()) {
        guard !engine.isStrictBreak else { return }
        let previousPulse = lastPulseAt
        let idle = isSchedulerRunning ? flushPreTransitionElapsed(now: now) : nil
        pauseAfterBreak = false
        manuallyPaused = false
        manualPauseUntil = nil
        manualPauseReasonCache = nil
        reloadFocusFilter(now: now, force: true)
        synchronizePause(now: now, inputIdleSeconds: idle, previousPulse: previousPulse)
        refreshPresentation(now: now, idle: idle)
    }

    func setRemindersEnabled(_ enabled: Bool) {
        let stopped = !enabled
        guard !engine.isStrictBreak, isStopped != stopped else { return }
        let now = nowProvider()
        let previousPulse = lastPulseAt
        if isSchedulerRunning { flushPreTransitionElapsed(now: now) }
        isStopped = stopped
        if persists { defaults.set(isStopped, forKey: "remindersStopped.v1") }
        if !isStopped {
            if !engine.hasActiveBreak {
                manuallyPaused = false
                manualPauseUntil = nil
                manualPauseReasonCache = nil
                pauseAfterBreak = false
            }
            if settings.adaptivePause.pauseForDisplayMirroring {
                refreshDisplayMirroring()
            }
            reloadFocusFilter(now: now, force: true)
        } else {
            manuallyPaused = false
            manualPauseUntil = nil
            manualPauseReasonCache = nil
            pauseAfterBreak = false
            if engine.hasActiveBreak && engine.phase == .paused {
                // Turning reminders off during a paused break must not resume its overlay;
                // end the suspended break cleanly so reminders enter the stopped state.
                resetElapsedAnchor(now: now)
                syncObservedIdle()
                lastTrackedApp = currentFrontmostApp()
                consume(engine.skipBreak(now: now), now: now)
            }
            closePreview(now: now)
        }
        synchronizePause(now: now, previousPulse: previousPulse)
        refreshPresentation(now: now)
    }

    func resetSettings() {
        NSApp?.keyWindow?.makeFirstResponder(nil)
        isSliderEditing = false
        settings = AppSettings()
        settingsResetCount += 1
    }

    func handleFocusFilterChanged() {
        let now = nowProvider()
        let previousPulse = lastPulseAt
        let idle = isSchedulerRunning ? flushPreTransitionElapsed(now: now) : nil
        synchronizePause(now: now, inputIdleSeconds: idle, previousPulse: previousPulse)
        refreshPresentation(now: now, idle: idle)
    }

    func clearHistory() {
        // Close the pending interval while preserving the independent wellness timers.
        if isSchedulerRunning && settings.recordScreenTime {
            flushPreTransitionElapsed(now: nowProvider())
        }
        screenTime.clear()
        records = []
        persistHistory()
    }
    func dismissReminder(previewExpired: Bool = false, now: Date = Date()) {
        guard clearReminderState(previewExpired: previewExpired, now: now) else { return }
        coordinator?.synchronizeReminder()
        rescheduleTimer(now: now)
    }

    @discardableResult
    private func clearReminderState(previewExpired: Bool = false, now: Date) -> Bool {
        let wasReminderPreview = isReminderPreview
        guard
            reminderText != nil || wasReminderPreview || reminderExpiresAt != nil
                || expiredReminderPreview != previewExpired
        else {
            return false
        }
        if wasReminderPreview && isSchedulerRunning {
            // Flush using pre-transition isReminderPreview == true so preview time is not credited to wellness.
            flushPreTransitionElapsed(now: now)
        }
        if wasReminderPreview && engine.hasPendingAutomaticBreak { engine.restartWarning(now: now) }
        expiredReminderPreview = previewExpired
        if reminderText != nil { reminderText = nil }
        if isReminderPreview { isReminderPreview = false }
        reminderExpiresAt = nil
        return true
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
        let now = nowProvider()
        let previousPulse = lastPulseAt
        if isSchedulerRunning { flushPreTransitionElapsed(now: now) }
        let wasQuiet = isQuietForRecording
        recordingAwareness = updated
        if !wasQuiet && isQuietForRecording {
            isPreviewing = false
            breakSoundPlayer.stop()
            dismissReminder(now: now)
        }
        synchronizePause(now: now, previousPulse: previousPulse)
        refreshPresentation(now: now)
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
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let limit = 15 * 1024 * 1024
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, 0 < size, size <= limit else {
            throw CocoaError(.fileReadTooLarge)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw CocoaError(.fileReadTooLarge)
        }
        guard let rawImage = NSImage(data: data), rawImage.isValid else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: breakImageDirectory, withIntermediateDirectories: true)
        let destination = breakImageDirectory.appendingPathComponent("break-background")
        try data.write(to: destination, options: .atomic)
        let targetPixels = desiredBreakImageMaxPixels
        let decoded = Self.loadBreakImage(at: destination.path, maxPixelSize: targetPixels) ?? rawImage
        cancelBreakImagePrewarm()
        var updated = settings
        updated.breakImagePath = destination.path
        updated.breakImageName = url.lastPathComponent
        updated.breakTheme = "blurImage"
        breakImageLoadedMaxPixels = targetPixels
        breakImage = decoded
        if breakImageError != nil { breakImageError = nil }
        importingBreakImage = true
        defer { importingBreakImage = false }
        settings = updated
    }

    private var needsBreakImageInMemory: Bool {
        guard let coordinator else { return true }
        return coordinator.hasLoadedDashboardContent || coordinator.hasOpenBreakWindows
            || isPreviewing || engine.phase == .resting || isShowingHeadsUp
    }

    private var needsFullResolutionBreakImage: Bool {
        guard let coordinator else { return true }
        return coordinator.hasOpenBreakWindows || isPreviewing || engine.phase == .resting || isShowingHeadsUp
    }

    private var desiredBreakImageMaxPixels: Int {
        needsFullResolutionBreakImage ? Self.maxBreakImagePixels() : Self.settingsBreakImageMaxPixels
    }

    private func cancelBreakImagePrewarm() {
        breakImagePrewarmTask?.cancel()
        breakImagePrewarmTask = nil
        breakImageLoadGeneration += 1
    }

    func ensureBreakImageLoaded() {
        guard let path = settings.breakImagePath else { return }
        let targetPixels = desiredBreakImageMaxPixels
        guard breakImage == nil || breakImageLoadedMaxPixels < targetPixels else { return }
        cancelBreakImagePrewarm()
        let loaded = Self.loadBreakImage(at: path, maxPixelSize: targetPixels)
        breakImageLoadedMaxPixels = loaded != nil ? targetPixels : 0
        breakImage = loaded
    }

    func prewarmBreakImageAsync() {
        let maxPixelSize = Self.maxBreakImagePixels()
        guard settings.breakTheme == "blurImage",
            breakImage == nil || breakImageLoadedMaxPixels < maxPixelSize,
            let path = settings.breakImagePath, breakImagePrewarmTask == nil
        else { return }
        breakImageLoadGeneration += 1
        let generation = breakImageLoadGeneration
        breakImagePrewarmTask = Task { [weak self] in
            let cgImage = await Task.detached(priority: .userInitiated) {
                Self.loadBreakCGImage(at: path, maxPixelSize: maxPixelSize)
            }.value
            guard !Task.isCancelled, let self, self.breakImageLoadGeneration == generation else { return }
            self.breakImagePrewarmTask = nil
            guard self.settings.breakImagePath == path,
                self.breakImage == nil || self.breakImageLoadedMaxPixels < maxPixelSize
            else { return }
            if let cgImage {
                self.breakImageLoadedMaxPixels = maxPixelSize
                self.breakImage = NSImage(
                    cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            } else if let fallback = NSImage(contentsOfFile: path), fallback.isValid {
                self.breakImageLoadedMaxPixels = maxPixelSize
                self.breakImage = fallback
            }
        }
    }

    func evictBreakImageIfIdle() {
        flushPendingSettingsPersist()
        guard !needsBreakImageInMemory else { return }
        cancelBreakImagePrewarm()
        breakImageLoadedMaxPixels = 0
        if breakImage != nil { breakImage = nil }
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
        let now = nowProvider()
        guard engine.phase != .resting, !isQuietForRecording else {
            refreshPresentation(now: now)
            return
        }
        if isSchedulerRunning && !isPreviewing {
            flushPreTransitionElapsed(now: now)
        }
        previewBreakKind = kind
        previewBreakTitle = breakTitle(for: kind)
        isPreviewing = true
        dismissReminder(now: now)
        refreshPresentation(now: now)
    }

    func closePreview(now: Date = Date()) {
        guard isPreviewing else { return }
        if engine.hasPendingAutomaticBreak { engine.restartWarning(now: now) }
        isPreviewing = false
        previewBreakTitle = nil
        resetElapsedAnchor(now: now)
        syncObservedIdle()
        lastTrackedApp = currentFrontmostApp()
        refreshPresentation(now: now)
    }

    func chooseBreakSound(_ stage: BreakSoundStage) throws {
        let panel = NSOpenPanel()
        panel.title = "Choose \(stage.title.lowercased()) sound"
        panel.prompt = "Import Sound"
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try breakSoundPlayer.importSound(from: url, for: stage)
        settings.breakSounds[keyPath: stage.customName] = url.lastPathComponent
    }

    func previewBreakSound(_ stage: BreakSoundStage) {
        guard !isQuietForRecording, settings.soundEnabled, settings.breakSounds[keyPath: stage.enabled] else { return }
        breakSoundPlayer.play(stage, settings: settings.breakSounds)
    }

    func setSleeping(_ value: Bool, now: Date = Date()) {
        guard isSleeping != value else { return }
        let idle = value && isSchedulerRunning ? flushPreTransitionElapsed(now: now) : nil
        isSleeping = value
        applySystemPauseTransition(paused: value, reloadFocus: !value, now: now, idle: idle)
    }

    func setLocked(_ value: Bool, now: Date = Date()) {
        guard isLocked != value else { return }
        var sampledIdle: TimeInterval?
        if value {
            sampledIdle = isSchedulerRunning ? flushPreTransitionElapsed(now: now) : nil
            if !engine.hasActiveBreak && settings.idlePauseEnabled && lockStartedAt == nil {
                let currentIdle = sampledIdle ?? inputIdleSecondsProvider()
                sampledIdle = currentIdle
                let priorIdle = currentIdle.isFinite ? max(0, currentIdle) : 0
                lockStartedAt = now.addingTimeInterval(-priorIdle)
            }
        } else if let lockedAt = lockStartedAt {
            lockStartedAt = nil
            if !engine.hasActiveBreak && settings.idlePauseEnabled {
                let lockedDuration = max(0, now.timeIntervalSince(lockedAt))
                let threshold = TimeInterval(settings.idleThresholdMinutes * 60)
                if lockedDuration >= threshold {
                    pausedForIdle = true
                    longestIdlePause = max(longestIdlePause, lockedDuration)
                }
            }
        }
        isLocked = value
        applySystemPauseTransition(paused: value, reloadFocus: !value, now: now, idle: sampledIdle)
    }

    func setDisplaySleeping(_ value: Bool, now: Date = Date()) {
        guard isDisplaySleeping != value else { return }
        let idle = value && isSchedulerRunning ? flushPreTransitionElapsed(now: now) : nil
        isDisplaySleeping = value
        applySystemPauseTransition(paused: value, reloadFocus: false, now: now, idle: idle)
    }

    private func applySystemPauseTransition(
        paused: Bool, reloadFocus: Bool, now: Date = Date(), idle: TimeInterval? = nil
    ) {
        let previousPulse = lastPulseAt
        let observedIdle = idle ?? inputIdleSecondsProvider()
        if paused {
            closePreview(now: now)
            clearReminderState(now: now)
        } else if reloadFocus {
            reloadFocusFilter(now: now, force: true)
        }
        resetElapsedAnchor(now: now)
        if !paused {
            lastTrackedApp = currentFrontmostApp()
        }
        synchronizePause(now: now, inputIdleSeconds: observedIdle, previousPulse: previousPulse)
        refreshPresentation(now: now, idle: observedIdle)
    }

    func activeApplicationChanged() {
        let now = nowProvider()
        let previousPulse = lastPulseAt
        let outgoingApp: (bundleID: String, name: String)? =
            lastTrackedApp
            ?? FrontmostAppCache.shared.previous.flatMap { info in
                info.bundleIdentifier.map { ($0, info.localizedName ?? $0) }
            }
        let idle =
            isSchedulerRunning
            ? flushPreTransitionElapsed(now: now, appOverride: outgoingApp, attributeToCurrentApp: outgoingApp != nil)
            : nil
        lastTrackedApp = currentFrontmostApp()
        reloadFocusFilter(now: now, force: false)
        synchronizePause(now: now, inputIdleSeconds: idle, previousPulse: previousPulse)
        refreshPresentation(now: now, idle: idle)
    }

    func handleClockOrCalendarChange() {
        HourMinuteFormatterCache.shared.clear()
        systemCalendar = .current
        plannedBreakCache = nil
        manualPauseReasonCache = nil
        let now = nowProvider()
        nextMidnight = systemCalendar.dateInterval(of: .day, for: now)?.end ?? .distantPast
        if isSchedulerRunning {
            pulse(now: now)
        } else {
            let previousPulse = lastPulseAt
            synchronizePause(now: now, previousPulse: previousPulse)
            refreshPresentation(now: now)
        }
    }

    func handleMonitorChange() {
        let now = nowProvider()
        if isSchedulerRunning {
            pulse(now: now)
        } else {
            let previousPulse = lastPulseAt
            synchronizePause(now: now, previousPulse: previousPulse)
            refreshPresentation(now: now)
        }
    }

    func refreshForUI() {
        let now = nowProvider()
        if isSchedulerRunning {
            pulse(now: now)
        } else {
            refreshPresentation(now: now)
        }
    }

    private func currentFrontmostApp() -> (bundleID: String, name: String)? {
        let foreground = FrontmostAppCache.shared.current
        guard let bundleID = foreground.bundleIdentifier else { return nil }
        return (bundleID, foreground.localizedName ?? bundleID)
    }

    private func resetElapsedAnchor(now: Date) {
        lastPulseAt = now
        lastPulseUptime = uptimeProvider()
    }

    private func syncObservedIdle(_ idle: TimeInterval? = nil) {
        let observed = idle ?? inputIdleSecondsProvider()
        lastObservedIdle = observed.isFinite ? max(0, observed) : 0
        wasIdleBeyondScreenTime = observed.isFinite && observed >= 120
    }

    private var isWaitingForScreenTimeIdleReturn: Bool {
        (wasIdleBeyondScreenTime || lastObservedIdle >= 120)
            && persists && settings.recordScreenTime && !isPreviewing && engine.phase == .focusing
            && !(settings.browser.tracksDomains && hasRegisteredBrowser)
    }

    private func liveElapsed(at now: Date) -> TimeInterval {
        let uptime = uptimeProvider()
        let maxElapsed =
            isSchedulerRunning
            ? max(2.0, min(max(0, uptime - lastPulseUptime) + 0.5, 86_400))
            : 2.0
        return max(0, min(now.timeIntervalSince(lastPulseAt), maxElapsed))
    }

    private func sampleScreenTime(
        now: Date, recordedEnd: Date? = nil, elapsed: TimeInterval, tracking: Bool, perApp: Bool,
        browser: BrowserBridge?, calendar: Calendar, appOverride: (bundleID: String, name: String)? = nil,
        respectNilOverride: Bool = false
    ) {
        screenTime.sample(
            now: now, recordedEnd: recordedEnd, elapsed: elapsed, tracking: tracking, perApp: perApp,
            browser: browser, calendar: calendar, appOverride: appOverride, respectNilOverride: respectNilOverride)
    }

    @discardableResult
    private func flushPreTransitionElapsed(
        now: Date,
        settings activeSettings: AppSettings? = nil,
        idle: TimeInterval? = nil,
        dayChanged: Bool = false,
        appOverride: (bundleID: String, name: String)? = nil,
        attributeToCurrentApp: Bool = true
    ) -> TimeInterval {
        let settingsToUse = activeSettings ?? settings
        let calendar = currentCalendar
        let elapsed = liveElapsed(at: now)
        let observedIdle = idle ?? inputIdleSecondsProvider()
        lastObservedIdle = observedIdle.isFinite ? max(0, observedIdle) : 0
        let isScreenTimeEligible =
            settingsToUse.recordScreenTime && !isPreviewing
            && (engine.phase == .focusing || engine.phase == .preparing)
        // A late sample can straddle the idle cutoff. Trim the tail, keeping the
        // credited time on its original calendar day. Never backfill time away on return.
        var trackedElapsed: TimeInterval = 0
        var trackedEnd = now
        if isScreenTimeEligible && observedIdle.isFinite {
            if !wasIdleBeyondScreenTime {
                let idleTail = max(0, observedIdle - 120)
                if idleTail < elapsed {
                    trackedElapsed = elapsed - idleTail
                    trackedEnd = now.addingTimeInterval(-idleTail)
                }
            }
            wasIdleBeyondScreenTime = observedIdle >= 120
        }

        if persists && (settingsToUse.recordScreenTime || dayChanged) {
            sampleScreenTime(
                now: now,
                recordedEnd: trackedEnd,
                elapsed: trackedElapsed,
                tracking: trackedElapsed > 0,
                perApp: settingsToUse.recordAppUsage,
                browser: settingsToUse.browser.tracksDomains ? browserBridge : nil,
                calendar: calendar,
                appOverride: appOverride,
                respectNilOverride: !attributeToCurrentApp)
        }

        let canShowWellnessForSettings =
            adaptivePauseActive && settingsToUse.adaptivePause.keepWellnessReminders && !isQuietForRecording
        let canAccumulateWellness =
            (engine.phase == .focusing || canShowWellnessForSettings) && !isReminderPreview && !isPreviewing
        if canAccumulateWellness && elapsed > 0 {
            blinkElapsed += elapsed
            postureElapsed += elapsed
            for reminder in settingsToUse.customWellnessReminders where reminder.isEnabled {
                customWellnessElapsed[reminder.id, default: 0] += elapsed
            }
        }

        if isSchedulerRunning || now >= lastPulseAt {
            resetElapsedAnchor(now: now)
        }
        return observedIdle
    }

    private func pulse(now: Date? = nil, inputIdleSeconds: TimeInterval? = nil) {
        let now = now ?? nowProvider()
        fullWakeDate = nil
        let calendar = currentCalendar
        let idle = inputIdleSeconds ?? inputIdleSecondsProvider()
        lastObservedIdle = idle.isFinite ? max(0, idle) : 0
        let previousPulse = lastPulseAt
        let wasPaused = engine.phase == .paused

        let day = calendar.startOfDay(for: now)
        let dayChanged = activityCalendar != calendar || activityDay != day
        // Flush [previousPulse, now] using pre-transition state/settings before mutating phase.
        flushPreTransitionElapsed(now: now, idle: idle, dayChanged: dayChanged)

        reloadFocusFilter(now: now)
        synchronizePause(now: now, inputIdleSeconds: idle, previousPulse: previousPulse)

        if engine.phase != .paused && !engine.isStrictBreak {
            let wasResting = engine.hasActiveBreak
            var updated = engine
            let events: [EngineEvent]
            let plan = nextPlannedBreak(
                now: now, calendar: calendar, pulseBaseline: wasPaused ? now : previousPulse)
            if let plan, updated.plannedBreak == nil,
                plan.date.timeIntervalSince(now) <= TimeInterval(BreakEngine.headsUpSeconds)
            {
                events = updated.preparePlannedBreak(plan, now: now)
            } else {
                events = updated.tick(
                    now: now, allowAutomaticBreak: idle.isFinite && idle >= 3 && !isPreviewing && !isReminderPreview,
                    deferRegularBreak: plan != nil)
            }
            publishCountdown(updated, plan: plan, now: now, hasEvents: !events.isEmpty)
            consume(events, now: now, idle: idle)
            if wasResting && !engine.hasActiveBreak && engine.phase != .paused {
                synchronizePause(now: now, inputIdleSeconds: idle, previousPulse: previousPulse)
            }
        } else {
            lastPublishedPlannedSecond = nil
        }
        resumePlannedFloor = nil
        resetElapsedAnchor(now: now)
        if dayChanged {
            // Activity totals still roll over while the timer stays paused.
            objectWillChange.send()
        }
        if dayChanged || nextMidnight <= now {
            nextMidnight = calendar.dateInterval(of: .day, for: day)?.end ?? .distantPast
        }
        activityCalendar = calendar
        activityDay = day
        if (engine.phase == .focusing || canShowWellnessDuringAdaptivePause) && !isReminderPreview && !isPreviewing {
            triggerDueWellnessReminder(now: now)
        }
        if let expiry = reminderExpiresAt, now >= expiry || expiry.timeIntervalSince(now) > 10 {
            clearReminderState(previewExpired: isReminderPreview, now: now)
        }
        if let expiry = escapeExpiresAt, now >= expiry || expiry.timeIntervalSince(now) > 2 {
            escapeExpiresAt = nil
            if escapeArmed { escapeArmed = false }
        }
        refreshPresentation(now: now, idle: idle)
    }

    private func publishCountdown(
        _ updated: BreakEngine, plan: PlannedBreakOccurrence?, now: Date, hasEvents: Bool = false
    ) {
        // A scheduled break can cross a second boundary between regular countdown ticks.
        let planSeconds =
            updated.phase == .focusing && updated.plannedBreak == nil
            ? plan.map { max(0, Int(ceil($0.date.timeIntervalSince(now)))) } : nil
        let planChanged = planSeconds != lastPublishedPlannedSecond
        lastPublishedPlannedSecond = planSeconds
        if hasEvents || updated.phase != engine.phase || updated.remainingSeconds != engine.remainingSeconds {
            engine = updated
        } else if planChanged {
            objectWillChange.send()
        }
    }

    private var canTickFocusCountdown: Bool {
        engine.phase == .focusing && !isPreviewing
    }

    private func fastCountdownTick(now: Date? = nil) {
        let now = now ?? nowProvider()
        let calendar = systemCalendar
        guard isSchedulerRunning, canTickFocusCountdown,
            activityCalendar == calendar, now < nextMidnight,
            fullWakeDate.map({ now < $0 }) ?? true
        else {
            pulse(now: now)
            return
        }
        if isWaitingForScreenTimeIdleReturn {
            let idle = inputIdleSecondsProvider()
            if !idle.isFinite || idle < 120 {
                pulse(now: now, inputIdleSeconds: idle)
                return
            }
            lastObservedIdle = idle
        }
        var updated = engine
        let plan =
            updated.plannedBreak == nil && !updated.settings.plannedBreaks.isEmpty
            ? nextPlannedBreak(now: now, calendar: calendar) : nil
        let events = updated.tick(now: now, allowAutomaticBreak: false, deferRegularBreak: plan != nil)
        if !events.isEmpty || updated.phase != .focusing {
            pulse(now: now)
            return
        }
        publishCountdown(updated, plan: plan, now: now)
        if let coordinator {
            coordinator.updateStatusItem(
                timerStatus(at: now),
                fastTick: !coordinator.isStatusMenuOpen && !coordinator.isStatusItemHovered)
        }
        rescheduleTimer(now: now, keepFullWake: true)
    }

    private func idleReturnTick(now: Date? = nil) {
        let now = now ?? nowProvider()
        guard isSchedulerRunning, engine.phase == .paused, engine.pauseReason == "Away from your Mac",
            fullWakeDate.map({ now < $0 }) ?? true
        else {
            pulse(now: now)
            return
        }
        let threshold = activeIdleThreshold > 0 ? activeIdleThreshold : TimeInterval(settings.idleThresholdMinutes * 60)
        let idle = inputIdleSecondsProvider()
        if idle.isFinite && idle >= threshold {
            lastObservedIdle = idle
            rescheduleTimer(now: now, keepFullWake: true)
            return
        }
        pulse(now: now, inputIdleSeconds: idle)
    }

    private var hasRegisteredBrowser: Bool {
        browserBridge.hasRegisteredBrowser
    }

    private func nextBrowserHeartbeatDate(now: Date) -> Date? {
        browserBridge.nextHeartbeatDate(now: now)
    }

    private func nextActivityMonitorWake(now: Date) -> Date? {
        guard adaptivePauseReasonProvider == nil else { return nil }
        return activityMonitor.nextReevalDate(after: now)
    }

    func nextWorkScheduleTransition(after date: Date, calendar: Calendar) -> Date? {
        settings.workSchedule.nextTransitionDate(after: date, calendar: calendar)
    }

    private var shouldPollFocusFilter: Bool {
        !isManuallyPaused && !isStopped
            && (settings.adaptivePause.requiresFocusToRun || FocusPauseIntent.pausesCurrentFocus
                || FocusPauseIntent.enablesCurrentFocus)
    }

    private func computeFullWake(
        now: Date, idle: TimeInterval
    ) -> (date: Date?, tolerance: TimeInterval, idleReturn: Bool) {
        if engine.isStrictBreak {
            let remaining = max(
                0.05, engine.countdownDeadline.map { $0.timeIntervalSince(now) } ?? Double(engine.remainingSeconds))
            var next = now.addingTimeInterval(remaining)
            if !hidesStrictBreakWindows, let browserWake = nextBrowserHeartbeatDate(now: now) {
                next = min(next, browserWake)
            }
            return (next, 0.05, false)
        }
        if isSleeping || isDisplaySleeping || isLocked {
            return (nil, 0, false)
        }
        var next: Date?
        var tight = false
        func cap(_ candidate: Date?, tight isTight: Bool = true) {
            guard let candidate else { return }
            if next == nil || candidate < next! {
                next = candidate
                tight = isTight
            } else if abs(candidate.timeIntervalSince(next!)) <= 0.1 && isTight {
                tight = true
            }
        }
        let calendar = currentCalendar
        if let expiry = reminderExpiresAt { cap(max(now.addingTimeInterval(0.02), expiry), tight: true) }
        if let expiry = escapeExpiresAt { cap(max(now.addingTimeInterval(0.02), expiry), tight: true) }
        if let browserWake = nextBrowserHeartbeatDate(now: now) {
            cap(browserWake, tight: true)
        }
        if isStopped && !engine.hasActiveBreak {
            return (next, next != nil ? 0.05 : 0, false)
        }
        if manuallyPaused, let until = manualPauseUntil {
            cap(max(now.addingTimeInterval(0.02), until), tight: true)
            if !calendar.isDate(until, inSameDayAs: now),
                let midnight = calendar.dateInterval(of: .day, for: now)?.end
            {
                cap(midnight, tight: true)
            }
        }
        if engine.phase == .resting {
            if !engine.isHoldingCompletedBreak {
                let fallback = now.addingTimeInterval(Double(max(1, engine.remainingSeconds)))
                cap(max(now.addingTimeInterval(0.02), engine.countdownDeadline ?? fallback), tight: true)
            }
            return (next, tight ? 0.05 : 0.2, false)
        }
        if engine.phase == .preparing && engine.phase != .paused {
            if engine.remainingSeconds > 0 {
                let remaining = max(
                    0.05,
                    engine.countdownDeadline.map { $0.timeIntervalSince(now) } ?? Double(engine.remainingSeconds))
                let dropIn = remaining - Double(max(0, Int(ceil(remaining)) - 1))
                cap(now.addingTimeInterval(min(0.5, max(0.05, dropIn + 0.02))), tight: true)
            } else {
                let wait = idle.isFinite ? max(0.25, min(0.5, 3.0 - idle)) : 0.5
                cap(now.addingTimeInterval(wait), tight: true)
            }
            return (next, 0.05, false)
        }
        if let endedAt = adaptivePauseEndedAt, settings.adaptivePause.resumeDelaySeconds > 0 {
            let resumeAt = endedAt.addingTimeInterval(Double(settings.adaptivePause.resumeDelaySeconds))
            if resumeAt > now {
                cap(resumeAt, tight: true)
            } else if engine.phase == .paused && engine.pauseReason == "Resuming after automatic pause" {
                cap(now.addingTimeInterval(0.02), tight: true)
            }
        }
        if !manuallyPaused && settings.workSchedule.isEnabled {
            let allowsNow = settings.workSchedule.allowsBreaks(at: now, calendar: calendar)
            if (engine.phase == .paused && engine.pauseReason == "Outside scheduled hours" && allowsNow)
                || (engine.phase != .paused && !allowsNow)
            {
                cap(now.addingTimeInterval(0.02), tight: true)
            } else {
                cap(nextWorkScheduleTransition(after: now, calendar: calendar), tight: true)
            }
        }
        if engine.phase == .focusing {
            let nextPlan = engine.plannedBreak == nil ? nextPlannedBreak(now: now, calendar: calendar) : nil
            if let due = nextPlan?.date ?? engine.focusDeadline {
                cap(
                    max(now.addingTimeInterval(0.25), due.addingTimeInterval(-Double(BreakEngine.headsUpSeconds))),
                    tight: true)
            }
        }
        if (engine.phase == .focusing || canShowWellnessDuringAdaptivePause)
            && !isReminderPreview && !isPreviewing && reminderText == nil
        {
            let pendingElapsed = liveElapsed(at: now)
            if settings.blinkReminderEnabled {
                let remaining = max(0.02, Double(settings.blinkIntervalMinutes * 60) - (blinkElapsed + pendingElapsed))
                cap(now.addingTimeInterval(remaining), tight: remaining <= 0.25)
            }
            if settings.postureReminderEnabled {
                let remaining = max(
                    0.02, Double(settings.postureIntervalMinutes * 60) - (postureElapsed + pendingElapsed))
                cap(now.addingTimeInterval(remaining), tight: remaining <= 0.25)
            }
            for reminder in settings.customWellnessReminders where reminder.isEnabled {
                let elapsed = customWellnessElapsed[reminder.id, default: 0] + pendingElapsed
                let remaining = max(0.02, Double(reminder.intervalMinutes * 60) - elapsed)
                cap(now.addingTimeInterval(remaining), tight: remaining <= 0.25)
            }
        }
        var idleReturn = false
        if settings.idlePauseEnabled && !engine.hasActiveBreak {
            let threshold = TimeInterval(settings.idleThresholdMinutes * 60)
            let curIdle = idle.isFinite ? max(0, idle) : 0
            if engine.phase == .focusing {
                cap(now.addingTimeInterval(max(1.0, threshold - curIdle)), tight: false)
            } else if engine.phase == .paused && engine.pauseReason == "Away from your Mac" {
                idleReturn = true
            } else if engine.phase == .paused && settings.resetAfterIdle
                && !(isManuallyPaused && manualPauseUntil == nil)
            {
                let resetThreshold = TimeInterval(settings.adaptivePause.idleResetThresholdMinutes * 60)
                let alreadyReached =
                    pausedForIdle
                    && (resetThreshold == 0 || longestIdlePause >= resetThreshold
                        || (idlePauseStartedAt.map { now.timeIntervalSince($0) >= resetThreshold } ?? false))
                if !alreadyReached {
                    if let startedAt = idlePauseStartedAt {
                        let remaining = min(10.0, max(1.0, resetThreshold - now.timeIntervalSince(startedAt)))
                        cap(now.addingTimeInterval(remaining), tight: false)
                    } else {
                        cap(now.addingTimeInterval(max(1.0, threshold - curIdle)), tight: false)
                    }
                }
            }
        }
        if persists && settings.recordScreenTime && !isPreviewing && engine.phase == .focusing {
            let curIdle = idle.isFinite ? max(0, idle) : 0
            if settings.browser.tracksDomains && hasRegisteredBrowser {
                cap(now.addingTimeInterval(2.0), tight: false)
            } else if wasIdleBeyondScreenTime && curIdle < 120 {
                cap(now.addingTimeInterval(0.02), tight: true)
            } else if curIdle < 120 {
                // After the cutoff, the live countdown tick already checks for returning input.
                cap(now.addingTimeInterval(min(60.0, max(1.0, 120.0 - curIdle))), tight: false)
            }
        }
        if persists && focusFilterAvailable && shouldPollFocusFilter {
            cap(max(now.addingTimeInterval(1.0), lastFocusReloadAt.addingTimeInterval(15.0)), tight: false)
        }
        if let monitorWake = nextActivityMonitorWake(now: now) {
            cap(max(now.addingTimeInterval(0.02), monitorWake), tight: true)
        }
        guard let next else { return (nil, 0, idleReturn) }
        let delay = max(0, next.timeIntervalSince(now))
        return (next, tight ? 0.05 : min(2.0, max(0.15, delay * 0.1)), idleReturn)
    }

    private func rescheduleTimer(now: Date, idle: TimeInterval? = nil, keepFullWake: Bool = false) {
        guard isSchedulerRunning else { return }
        let fullDate: Date?
        let fullTol: TimeInterval
        let idleRet: Bool
        if keepFullWake {
            fullDate = fullWakeDate
            fullTol = fullWakeTolerance
            idleRet = engine.phase == .paused && engine.pauseReason == "Away from your Mac"
        } else {
            let priorFullWake = fullWakeDate
            let needsLiveIdle =
                !isStopped && !engine.hasActiveBreak
                && !(isSleeping || isDisplaySleeping || isLocked)
                && (settings.idlePauseEnabled
                    || (persists && settings.recordScreenTime && !isPreviewing && engine.phase == .focusing))
            let observedIdle = idle ?? (needsLiveIdle ? inputIdleSecondsProvider() : lastObservedIdle)
            let computed = computeFullWake(now: now, idle: observedIdle)
            var computedFullDate = computed.date
            var computedFullTol = computed.tolerance
            let overdueFullWake =
                !(isSleeping || isDisplaySleeping || isLocked)
                && !(isStopped && !engine.hasActiveBreak)
                && !(isManuallyPaused && manualPauseUntil == nil)
                && (priorFullWake.map { $0 <= now } ?? false)
            if overdueFullWake {
                let immediate = now.addingTimeInterval(0.02)
                if computedFullDate == nil || immediate < computedFullDate! {
                    computedFullDate = immediate
                    computedFullTol = 0.05
                }
            }
            fullDate = computedFullDate
            fullTol = computedFullTol
            idleRet = computed.idleReturn
            fullWakeDate = fullDate
            fullWakeTolerance = fullTol
        }

        var fireAt = fullDate
        var tolerance = fullTol
        var mode = WakeMode.full
        let engine = self.engine
        if engine.phase == .resting && !engine.isHoldingCompletedBreak && !hidesStrictBreakWindows {
            let remaining = max(
                0.05,
                engine.countdownDeadline.map { $0.timeIntervalSince(now) } ?? Double(engine.remainingSeconds))
            let dropIn = remaining - Double(max(0, Int(ceil(remaining)) - 1))
            let secondDate = now.addingTimeInterval(max(0.05, dropIn + 0.02))
            fireAt = fullDate.map { min($0, secondDate) } ?? secondDate
            tolerance = 0.05
            mode = .full
        } else if canTickFocusCountdown,
            let due =
                (engine.plannedBreak == nil && !engine.settings.plannedBreaks.isEmpty
                    ? nextPlannedBreak(now: now, calendar: currentCalendar)?.date : nil)
                ?? engine.focusDeadline
        {
            let remaining = max(0, due.timeIntervalSince(now))
            let dropIn = remaining - Double(max(0, Int(ceil(remaining)) - 1))
            let secondDate = now.addingTimeInterval(max(0.05, dropIn + 0.02))
            if fullDate == nil || secondDate.addingTimeInterval(0.05) < fullDate! {
                fireAt = secondDate
                tolerance = remaining > 10 ? 0.15 : 0.05
                mode = .fastCountdown
            }
        } else if idleRet {
            let returnDate = now.addingTimeInterval(1.5)
            if fullDate == nil || returnDate.addingTimeInterval(0.05) < fullDate! {
                fireAt = returnDate
                tolerance = 0.5
                mode = .idleReturn
            }
        }

        guard let fireAt else {
            pulseTimer?.invalidate()
            pulseTimer = nil
            scheduledWakeDate = nil
            wakeMode = .full
            return
        }
        if pulseTimer != nil, wakeMode == mode, let currentWake = scheduledWakeDate,
            abs(fireAt.timeIntervalSince(currentWake)) <= 0.05,
            abs(scheduledTolerance - tolerance) <= 0.05
        {
            return
        }
        pulseTimer?.invalidate()
        let delay = max(0.02, fireAt.timeIntervalSince(now))
        scheduledWakeDate = fireAt
        scheduledTolerance = tolerance
        wakeMode = mode
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
            let timerID = ObjectIdentifier(timer)
            MainActor.assumeIsolated {
                guard let self, let activeTimer = self.pulseTimer,
                    ObjectIdentifier(activeTimer) == timerID
                else { return }
                self.pulseTimer = nil
                self.scheduledWakeDate = nil
                switch mode {
                case .full: self.pulse()
                case .fastCountdown: self.fastCountdownTick()
                case .idleReturn: self.idleReturnTick()
                }
            }
        }
        timer.tolerance = tolerance
        pulseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static var inputIdleSeconds: TimeInterval {
        // Read activity timing only: no event tap, keystrokes, or input permission.
        // A held mouse button also counts as working, even while the pointer is still.
        let anyInput = CGEventType(rawValue: UInt32.max)!
        return inputIdleSeconds(
            pressedMouseButtons: NSEvent.pressedMouseButtons,
            secondsSinceLastInput: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput))
    }

    private static func inputIdleSeconds(
        pressedMouseButtons: Int, secondsSinceLastInput: TimeInterval
    ) -> TimeInterval {
        pressedMouseButtons != 0 ? 0 : secondsSinceLastInput
    }

    private var strictBreakElapsedSeconds: TimeInterval? {
        guard engine.isStrictBreak, let startedAt = strictBreakStartedAt else { return nil }
        let (seconds, attoseconds) = startedAt.duration(to: continuousNowProvider()).components
        return max(0, Double(seconds) + Double(attoseconds) * 1e-18)
    }

    private func advanceStrictBreak(now: Date, idle: TimeInterval? = nil) {
        guard engine.isStrictBreak else { return }
        var updated = engine
        let events = updated.tick(now: now, strictElapsed: strictBreakElapsedSeconds)
        if updated.remainingSeconds != engine.remainingSeconds || updated.phase != engine.phase
            || updated.countdownDeadline != engine.countdownDeadline || !events.isEmpty
        {
            engine = updated
        }
        consume(events, now: now, idle: idle)
    }

    private func synchronizePause(
        now: Date, inputIdleSeconds: TimeInterval? = nil, previousPulse: Date? = nil
    ) {
        if engine.isStrictBreak {
            advanceStrictBreak(now: now, idle: inputIdleSeconds)
            if engine.isStrictBreak {
                activityMonitor.setMonitoring(
                    active: false, meetings: false, video: false,
                    calendar: settings.adaptivePause.pauseForCalendar && !isStopped)
                return
            }
        }
        let priorPulse = previousPulse ?? lastPulseAt
        let calendar = currentCalendar
        let idle = inputIdleSeconds ?? inputIdleSecondsProvider()
        let expiredManualUntil: Date?
        if let until = manualPauseUntil, now >= until {
            expiredManualUntil = until
            manuallyPaused = false
            manualPauseUntil = nil
            manualPauseReasonCache = nil
            reloadFocusFilter(now: now, force: true)
        } else {
            expiredManualUntil = nil
        }
        let resting = engine.hasActiveBreak
        let sleeping = isSleeping || isDisplaySleeping
        let wasAdaptive = adaptivePauseActive
        adaptivePauseActive = false
        var higherPriorityReason: String?
        if sleeping {
            higherPriorityReason = "Computer is asleep"
        } else if isLocked {
            higherPriorityReason = "Screen is locked"
        } else if isStopped && !resting {
            higherPriorityReason = "Reminders are off"
        } else if isManuallyPaused {
            if let until = manualPauseUntil {
                let day = calendar.startOfDay(for: now)
                if let cached = manualPauseReasonCache,
                    cached.until == until && cached.day == day && cached.calendar == calendar
                {
                    higherPriorityReason = cached.text
                } else {
                    let time = HourMinuteFormatterCache.shared.format(until)
                    let text =
                        calendar.isDate(until, inSameDayAs: now)
                        ? "Paused until \(time)" : "Paused until tomorrow at \(time)"
                    manualPauseReasonCache = (until, day, calendar, text)
                    higherPriorityReason = text
                }
            } else {
                higherPriorityReason = "Paused"
            }
        } else if let recordingReason = recordingAwareness.pauseReason {
            adaptivePauseActive = true
            higherPriorityReason = recordingReason
        } else if !resting && persists && focusFilterAvailable && settings.adaptivePause.requiresFocusToRun
            && !FocusPauseIntent.enablesCurrentFocus
        {
            higherPriorityReason = "Waiting for a Focus that enables breaks"
        } else if !resting && !settings.workSchedule.allowsBreaks(at: now, calendar: calendar) {
            higherPriorityReason = "Outside scheduled hours"
        }

        if higherPriorityReason != nil || resting || adaptivePauseReasonProvider != nil {
            activityMonitor.setMonitoring(
                active: false, meetings: false, video: false,
                calendar: settings.adaptivePause.pauseForCalendar && !isStopped)
        } else {
            activityMonitor.setMonitoring(
                active: isSchedulerRunning,
                meetings: isSchedulerRunning && settings.pauseForMeetings,
                video: isSchedulerRunning && settings.pauseForVideo,
                calendar: settings.adaptivePause.pauseForCalendar && !isStopped)
        }

        if higherPriorityReason == nil && !resting,
            let activity = adaptivePauseReasonProvider?()
                ?? activityMonitor.pauseReason(
                    settings: settings, now: now, focusIsPaused: persists && FocusPauseIntent.pausesCurrentFocus)
        {
            adaptivePauseActive = true
            higherPriorityReason = activity
        }
        let allowNaturalShortcut =
            higherPriorityReason == nil
            && (engine.phase == .focusing || (engine.phase == .paused && engine.pauseReason == "Away from your Mac"))
        let idleThreshold =
            allowNaturalShortcut
            ? idlePauseThreshold(now: now) : TimeInterval(settings.idleThresholdMinutes * 60)
        activeIdleThreshold = idleThreshold
        let idlePause = !resting && settings.idlePauseEnabled && idle.isFinite && idle >= idleThreshold
        // Remember genuine time away even if a meeting or a lock screen takes
        // precedence over the idle pause in the menu.
        if idlePause || (sleeping && !resting && settings.idlePauseEnabled) {
            pausedForIdle = true
            if idlePauseStartedAt == nil { idlePauseStartedAt = idlePause ? now.addingTimeInterval(-idle) : now }
        }
        var reason = higherPriorityReason ?? (idlePause ? "Away from your Mac" : nil)
        if !sleeping && !isLocked, let startedAt = idlePauseStartedAt, !idle.isFinite || idle < idleThreshold {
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
        if let endedAt = adaptivePauseEndedAt, now < endedAt {
            adaptivePauseEndedAt = nil
        }
        if reason == nil, let endedAt = adaptivePauseEndedAt,
            now < endedAt.addingTimeInterval(Double(settings.adaptivePause.resumeDelaySeconds))
        {
            reason = "Resuming after automatic pause"
        }
        if let reason {
            if !resting && focusPausedAt == nil { focusPausedAt = now }
            if engine.phase != .paused || engine.pauseReason != reason {
                consume(engine.pause(now: now, reason: reason, until: nil), now: now)
                dismissReminder(now: now)
            }
        } else if engine.phase == .paused {
            let wasAway = pausedForIdle && !resting
            let idleDuration = max(longestIdlePause, idlePauseStartedAt.map { now.timeIntervalSince($0) } ?? 0)
            let resetIdle =
                wasAway && settings.idlePauseEnabled && settings.resetAfterIdle
                && idleDuration >= Double(settings.adaptivePause.idleResetThresholdMinutes * 60)
            let pausedFor = focusPausedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
            let scheduledPausedFor = (scheduledPausedAt ?? focusPausedAt).map { max(0, now.timeIntervalSince($0)) } ?? 0
            let previousPauseReason = engine.pauseReason
            focusPausedAt = nil
            scheduledPausedAt = nil
            let outsideFloor: Date? =
                previousPauseReason == "Outside scheduled hours"
                ? (now.timeIntervalSince(priorPulse) <= 2.0
                    ? priorPulse
                    : nextWorkScheduleTransition(after: now.addingTimeInterval(-2.0), calendar: calendar)
                        .flatMap { $0 <= now ? $0 : nil })
                : nil
            let manualFloor: Date? = expiredManualUntil.flatMap { until in
                guard until >= priorPulse && until <= now && now.timeIntervalSince(until) <= 2.0 else { return nil }
                return now.timeIntervalSince(priorPulse) <= 2.0 ? priorPulse : until
            }
            resumePlannedFloor = outsideFloor ?? manualFloor
            // Leaving paused state must reset elapsed anchor without crediting paused time.
            resetElapsedAnchor(now: now)
            syncObservedIdle(idle)
            lastTrackedApp = currentFrontmostApp()
            // An unfinished snooze still belongs to the user. Discard it only
            // when its deadline passed while reminders were suspended.
            let scheduled = engine.plannedBreak != nil || engine.snoozedDurationSeconds != nil
            let reset = !resting && (scheduled ? scheduledPausedFor >= Double(engine.remainingSeconds) : resetIdle)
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
                    deferRegularBreak: nextPlannedBreak(now: now, calendar: calendar) != nil),
                now: now)
            clearIdlePause()
        } else if focusPausedAt != nil || scheduledPausedAt != nil {
            let pausedFor = focusPausedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
            focusPausedAt = nil
            scheduledPausedAt = nil
            if !resting && pausedFor >= 300 {
                blinkElapsed = 0
                postureElapsed = 0
                customWellnessElapsed.removeAll()
            }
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
            nextPlannedBreak(now: now, calendar: currentCalendar) == nil
        else { return threshold }
        return min(threshold, TimeInterval(settings.breakDurationSeconds))
    }

    private func clearIdlePause() {
        pausedForIdle = false
        idlePauseStartedAt = nil
        longestIdlePause = 0
    }

    private func consume(_ events: [EngineEvent], now: Date = Date(), idle: TimeInterval? = nil) {
        for event in events {
            switch event {
            case .headsUp:
                // The advance notice follows the preparing phase, including waiting
                // at zero. It has no expiry and is restored after pauses or previews.
                if !isReminderPreview { dismissReminder(now: now) }
                prewarmBreakImageAsync()
            case .breakStarted(let kind):
                activityMonitor.setMonitoring(
                    active: false, meetings: false, video: false,
                    calendar: settings.adaptivePause.pauseForCalendar && !isStopped)
                strictBreakStartedAt = engine.isStrictBreak ? continuousNowProvider() : nil
                activeBreakTitle = breakTitle(for: kind)
                if persists { runBreakShortcut(.started) }
                if let planned = engine.plannedBreak { resolvePlannedBreak(planned, now: now) }
                isPreviewing = false
                dismissReminder(now: now)
                blinkElapsed = 0
                previewBreakSound(.start)
                coordinator?.announce(timerStatus(at: now).spokenSummary)
            case .breakFinished(let record):
                strictBreakStartedAt = nil
                activeBreakTitle = nil
                pauseAfterBreak = false
                if isStopped {
                    // A manual pause applied to a one-off break while reminders are off
                    // must not survive into a later re-enable of reminders.
                    manuallyPaused = false
                    manualPauseUntil = nil
                    manualPauseReasonCache = nil
                }
                if persists { runBreakShortcut(.finished) }
                snoozesForCurrentBreak = 0
                appendRecord(record)
                persistHistory()
                resetElapsedAnchor(now: now)
                syncObservedIdle(idle)
                lastTrackedApp = currentFrontmostApp()
                if record.completed {
                    previewBreakSound(.end)
                    if !isQuietForRecording { coordinator?.announce("Break complete") }
                }
                if manuallyPaused || isStopped { synchronizePause(now: record.date, previousPulse: lastPulseAt) }
            }
        }
    }

    func runBreakShortcut(_ event: BreakShortcutEvent) {
        let name = event == .started ? settings.breakStartShortcut : settings.breakEndShortcut
        guard !name.isEmpty else { return }
        breakShortcutResult = nil
        breakShortcutRunner.run(name, event: event) { [weak self] result in self?.breakShortcutResult = result }
    }

    func nextPlannedBreak(
        now: Date, calendar: Calendar, pulseBaseline: Date? = nil
    ) -> PlannedBreakOccurrence? {
        let engine = self.engine
        guard !engine.hasActiveBreak else { return nil }
        if let planned = engine.plannedBreak { return planned }
        guard engine.snoozedDurationSeconds == nil, !settings.plannedBreaks.isEmpty else { return nil }
        // Count the five-minute overlap from the focus deadline, including during the
        // warning and idle wait. Allow a late pulse, but never replay breaks missed during a pause.
        let deadline = engine.focusDeadline ?? now.addingTimeInterval(Double(engine.remainingSeconds))
        let through = min(deadline.addingTimeInterval(300), now.addingTimeInterval(8 * 86_400))
        let effectiveBaseline =
            resumePlannedFloor.flatMap { now.timeIntervalSince($0) <= 2.0 ? $0 : nil }
            ?? pulseBaseline ?? lastPulseAt
        let start = max(min(effectiveBaseline, now), now.addingTimeInterval(-Double(BreakEngine.headsUpSeconds)))
        if let cached = plannedBreakCache,
            cached.generation == plannedBreakCacheGeneration,
            cached.calendar == calendar,
            start >= cached.from
        {
            if let occurrence = cached.occurrence {
                if occurrence.date >= start && occurrence.date <= through { return occurrence }
            } else if through <= cached.through {
                return nil
            }
        }
        let result = BreakPlanner.next(
            in: settings.plannedBreaks, from: start, through: through, calendar: calendar,
            handled: schedulingUsage.handledPlans)
        plannedBreakCache = PlannedBreakCache(
            generation: plannedBreakCacheGeneration, calendar: calendar, from: start, through: through,
            occurrence: result)
        return result
    }

    private func resolvePlannedBreak(_ occurrence: PlannedBreakOccurrence, now: Date) {
        schedulingUsage.handledPlans = schedulingUsage.handledPlans.filter {
            $0.value >= now.addingTimeInterval(-172_800)
        }
        schedulingUsage.handledPlans[occurrence.plan.id] = occurrence.date
        plannedBreakCacheGeneration += 1
        plannedBreakCache = nil
        persistSchedulingUsage()
    }

    private func persistSchedulingUsage() {
        if persists, let data = try? Self.encoder.encode(schedulingUsage) {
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
            ("Midnight rollover", midnightRolloverSmokeCheck()),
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
            ("Reset settings", resetSettingsSmokeCheck()),
            ("Break image import", breakImageSmokeCheck { $0.breakImage != nil }),
            ("Browser bridge", BrowserBridge.smokeCheck()),
            ("Break sound player", BreakSoundPlayer.smokeCheck()),
            ("Activity monitor", ActivityMonitor.smokeCheck()),
            ("Work hours and grace period", workHoursAndGraceSmokeCheck()),
            ("Snooze limits", snoozeLimitsSmokeCheck()),
            ("Resume delay after automatic pause", resumeDelaySmokeCheck()),
            ("Wellness during adaptive pause", wellnessAdaptivePauseSmokeCheck()),
            ("Sound-only custom wellness reminders", soundOnlyCustomWellnessSmokeCheck()),
            ("ScreenTimeTracker persistence and pruning", screenTimeTrackerSmokeCheck()),
            ("Break widget snapshot state", breakWidgetSnapshotSmokeCheck()),
            ("Break widget publisher", BreakWidgetPublisher.smokeCheck()),
            ("Break shortcut runner", BreakShortcutRunner.smokeCheck()),
            ("Calendar pause monitor", CalendarPauseMonitor.smokeCheck()),
            (
                "AppleScript commands",
                Bundle.main.object(forInfoDictionaryKey: "OSAScriptingDefinition") == nil
                    || WinkScriptCommand.smokeCheck()
            ),
            ("Toggle pause and backward clock guards", togglePauseAndClockGuardSmokeCheck()),
            ("ScheduleUsage corrupt JSON recovery", ScheduleUsage.smokeCheck()),
            ("Adaptive scheduler and formatting", adaptiveSchedulerSmokeCheck()),
            ("Pre-transition elapsed flushing and idle screen time", elapsedFlushAndScreenTimeSmokeCheck()),
            ("Repeated snooze preserves long-pause duration", repeatedSnoozePauseDurationSmokeCheck()),
            ("Timer state edge cases and stopped breaks", timerStateEdgeCasesSmokeCheck()),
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
        configureWorkflowModel(model, start: start, plans: plans, configure: configure)
        return model
    }

    private static func adaptiveWorkflowModel(
        start: Date, adaptivePauseReasonProvider: @escaping () -> String?,
        configure: (inout AppSettings) -> Void = { _ in }
    ) -> AppModel {
        let model = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 },
            adaptivePauseReasonProvider: adaptivePauseReasonProvider)
        configureWorkflowModel(model, start: start, plans: [], configure: configure)
        return model
    }

    private static func configureWorkflowModel(
        _ model: AppModel, start: Date, plans: [PlannedBreak], configure: (inout AppSettings) -> Void
    ) {
        var settings = AppSettings()
        settings.pauseForMeetings = false
        settings.pauseForVideo = false
        settings.soundEnabled = false
        settings.plannedBreaks = plans
        configure(&settings)
        model.settings = settings
        model.engine = BreakEngine(settings: settings, now: start)
        model.resetElapsedAnchor(now: start)
        model.focusPausedAt = nil
        model.scheduledPausedAt = nil
        model.adaptivePauseEndedAt = nil
        model.clearIdlePause()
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
        guard overlap.engine.currentBreakSource == .planned, overlap.engine.remainingSeconds == 900 else {
            return false
        }

        // Idle wait past a noon regular deadline must not drift into a 12:06 plan.
        var laterPlan = plan
        laterPlan.startMinute = 12 * 60 + 6
        let waiting = workflowModel(start: noon.addingTimeInterval(-1200), plans: [laterPlan])
        let afterNoon = noon.addingTimeInterval(60)
        waiting.pulse(now: noon.addingTimeInterval(-5), inputIdleSeconds: 0)
        waiting.pulse(now: noon, inputIdleSeconds: 0)
        waiting.pulse(now: afterNoon, inputIdleSeconds: 0)
        guard waiting.isShowingHeadsUp, waiting.engine.remainingSeconds == 0,
            waiting.engine.countdownDeadline == nil, waiting.engine.focusDeadline == noon,
            waiting.nextPlannedBreak(now: afterNoon, calendar: .current) == nil
        else { return false }
        waiting.pulse(now: afterNoon.addingTimeInterval(3), inputIdleSeconds: 3)
        guard waiting.engine.phase == .resting, waiting.engine.currentBreakSource == nil else { return false }

        // Snoozing while manually paused targets the upcoming plan and survives immediate resume.
        let pausedAt = noon.addingTimeInterval(-1800)
        let snoozedAt = noon.addingTimeInterval(-600)
        let delayedStart = noon.addingTimeInterval(300)
        let pausedSnooze = workflowModel(start: pausedAt, plans: [plan])
        pausedSnooze.pause(minutes: nil, now: pausedAt)
        pausedSnooze.snooze(seconds: 300, now: snoozedAt)
        guard pausedSnooze.engine.phase == .paused, pausedSnooze.engine.plannedBreak?.date == noon,
            pausedSnooze.engine.remainingSeconds == 900, pausedSnooze.schedulingUsage.daily?.snoozes == 1
        else { return false }
        pausedSnooze.resume(now: snoozedAt)
        guard pausedSnooze.engine.phase == .focusing, pausedSnooze.engine.countdownDeadline == delayedStart else {
            return false
        }
        pausedSnooze.pulse(now: noon, inputIdleSeconds: 3)
        guard pausedSnooze.engine.phase == .focusing, pausedSnooze.records.isEmpty else { return false }
        pausedSnooze.pulse(now: delayedStart.addingTimeInterval(-5), inputIdleSeconds: 0)
        pausedSnooze.pulse(now: delayedStart, inputIdleSeconds: 3)
        guard pausedSnooze.engine.phase == .resting, pausedSnooze.engine.currentBreakSource == .planned,
            pausedSnooze.schedulingUsage.handledPlans[plan.id] == noon,
            pausedSnooze.schedulingUsage.daily?.snoozes == 1
        else { return false }
        pausedSnooze.pulse(now: delayedStart.addingTimeInterval(900), inputIdleSeconds: 3)
        pausedSnooze.pulse(now: delayedStart.addingTimeInterval(905), inputIdleSeconds: 3)
        guard pausedSnooze.engine.phase == .focusing, pausedSnooze.engine.plannedBreak == nil,
            pausedSnooze.records.count == 1, pausedSnooze.records[0].completed,
            pausedSnooze.schedulingUsage.daily?.snoozes == 1
        else { return false }

        // Snoozing a paused, already-prepared plan retains it on resume and charges once.
        let preparedSnooze = noon.addingTimeInterval(600)
        let preparedDeadline = preparedSnooze.addingTimeInterval(304)
        let prepared = workflowModel(start: noon.addingTimeInterval(-600), plans: [plan])
        prepared.pulse(now: noon.addingTimeInterval(-5), inputIdleSeconds: 0)
        prepared.pause(minutes: nil, now: noon.addingTimeInterval(-4))
        prepared.snooze(seconds: 300, now: preparedSnooze)
        guard prepared.engine.phase == .paused, prepared.engine.plannedBreak?.date == noon,
            prepared.engine.remainingSeconds == 304, prepared.schedulingUsage.daily?.snoozes == 1
        else { return false }
        prepared.resume(now: preparedSnooze)
        guard prepared.engine.phase == .focusing, prepared.engine.plannedBreak?.date == noon,
            prepared.engine.countdownDeadline == preparedDeadline, prepared.schedulingUsage.handledPlans.isEmpty
        else { return false }
        prepared.pulse(now: preparedDeadline.addingTimeInterval(-5), inputIdleSeconds: 0)
        prepared.pulse(now: preparedDeadline, inputIdleSeconds: 3)
        guard prepared.engine.phase == .resting, prepared.engine.currentBreakSource == .planned,
            prepared.schedulingUsage.handledPlans[plan.id] == noon, prepared.schedulingUsage.daily?.snoozes == 1
        else { return false }
        prepared.pulse(now: preparedDeadline.addingTimeInterval(900), inputIdleSeconds: 3)
        prepared.pulse(now: preparedDeadline.addingTimeInterval(905), inputIdleSeconds: 3)
        return prepared.engine.phase == .focusing && prepared.engine.plannedBreak == nil
            && prepared.records.count == 1 && prepared.records[0].completed
            && prepared.schedulingUsage.daily?.snoozes == 1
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
        guard retry.engine.phase == .focusing, retry.engine.remainingSeconds == 180,
            retry.engine.nextBreakDurationSeconds == 90, retry.timerStatus().title == "Custom break"
        else { return false }

        // A second snooze during a long pause keeps the custom break on resume.
        let pausedRetry = workflowModel(start: now) { $0.idlePauseEnabled = false }
        pausedRetry.startCustomBreak(durationSeconds: 90, message: "Stretch")
        pausedRetry.snooze(seconds: 300, now: now.addingTimeInterval(1))
        pausedRetry.pause(minutes: nil, now: now.addingTimeInterval(1))
        let resnoozedAt = now.addingTimeInterval(602)
        pausedRetry.snooze(seconds: 300, now: resnoozedAt)
        pausedRetry.resume(now: resnoozedAt)
        return pausedRetry.engine.phase == .focusing && pausedRetry.engine.remainingSeconds == 600
            && pausedRetry.engine.nextBreakDurationSeconds == 90
    }

    private static func repeatedSnoozePauseDurationSmokeCheck() -> Bool {
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) else { return false }

        // 1. Snoozing a previously snoozed break retry after a 10-minute pause resets wellness reminders
        //    on resume (does not fire blink after 1s) while keeping the snoozed retry intact.
        var customReminder = CustomWellnessReminder()
        customReminder.message = "Hydrate"
        customReminder.intervalMinutes = 2
        let retryStart = noon.addingTimeInterval(-1800)
        var retryNow = retryStart
        var retryUptime: TimeInterval = 50_000
        let retry = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, adaptivePauseReasonProvider: { nil },
            uptimeProvider: { retryUptime }, nowProvider: { retryNow }, eagerBreakImage: false)
        configureWorkflowModel(retry, start: retryStart, plans: []) {
            $0.idlePauseEnabled = false
            $0.blinkReminderEnabled = true
            $0.blinkIntervalMinutes = 1
            $0.postureReminderEnabled = true
            $0.postureIntervalMinutes = 2
            $0.customWellnessReminders = [customReminder]
        }
        retry.begin()
        defer { retry.stop() }
        retry.startCustomBreak(durationSeconds: 90, message: "Stretch")
        retryNow = retryStart.addingTimeInterval(1)
        retryUptime += 1
        retry.snooze(seconds: 300, now: retryNow)
        // Work 59 seconds with 1-minute blink interval.
        retryNow = retryNow.addingTimeInterval(59)
        retryUptime += 59
        retry.pulse(now: retryNow, inputIdleSeconds: 0)
        guard abs(retry.blinkElapsed - 59) < 0.01, retry.reminderText == nil else { return false }
        // Pause for 10 minutes, snooze again, and resume.
        retry.pause(minutes: nil, now: retryNow)
        retryNow = retryNow.addingTimeInterval(600)
        retryUptime += 600
        retry.snooze(seconds: 300, now: retryNow)
        retry.resume(now: retryNow)
        guard retry.engine.phase == .focusing, retry.engine.remainingSeconds == 541,
            retry.engine.nextBreakDurationSeconds == 90,
            retry.blinkElapsed == 0, retry.postureElapsed == 0, retry.customWellnessElapsed.isEmpty
        else { return false }
        // 1 second after resume, blink must NOT fire immediately.
        retryNow = retryNow.addingTimeInterval(1)
        retryUptime += 1
        retry.pulse(now: retryNow, inputIdleSeconds: 0)
        guard retry.reminderText == nil, abs(retry.blinkElapsed - 1) < 0.01 else { return false }

        // 2. Snoozing an upcoming planned break after a 10-minute pause resets wellness and keeps the plan,
        //    while staying paused past the new snoozed deadline after snoozing still expires it.
        var lunch = PlannedBreak()
        lunch.days = Set(ScheduleDay.allCases)
        lunch.title = "Lunch"
        let planStart = noon.addingTimeInterval(-1200)
        var planNow = planStart
        var planUptime: TimeInterval = 60_000
        let planModel = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, adaptivePauseReasonProvider: { nil },
            uptimeProvider: { planUptime }, nowProvider: { planNow }, eagerBreakImage: false)
        configureWorkflowModel(planModel, start: planStart, plans: [lunch]) {
            $0.idlePauseEnabled = false
            $0.blinkReminderEnabled = true
            $0.blinkIntervalMinutes = 1
        }
        planModel.begin()
        defer { planModel.stop() }
        planNow = planStart.addingTimeInterval(59)
        planUptime += 59
        planModel.pulse(now: planNow, inputIdleSeconds: 0)
        guard abs(planModel.blinkElapsed - 59) < 0.01 else { return false }
        planModel.pause(minutes: nil, now: planNow)
        planNow = planNow.addingTimeInterval(600)
        planUptime += 600
        planModel.snooze(seconds: 300, now: planNow)
        planModel.resume(now: planNow)
        guard planModel.engine.phase == .focusing, planModel.engine.plannedBreak?.date == noon,
            planModel.engine.countdownDeadline == noon.addingTimeInterval(300),
            planModel.blinkElapsed == 0
        else { return false }
        planNow = planNow.addingTimeInterval(1)
        planUptime += 1
        planModel.pulse(now: planNow, inputIdleSeconds: 0)
        guard planModel.reminderText == nil else { return false }

        // Post-snooze pause longer than the snoozed remaining time expires the planned break on resume.
        let expiring = workflowModel(start: noon.addingTimeInterval(-1200), plans: [lunch]) {
            $0.idlePauseEnabled = false
            $0.blinkReminderEnabled = true
            $0.blinkIntervalMinutes = 1
        }
        expiring.blinkElapsed = 59
        expiring.pause(minutes: nil, now: noon.addingTimeInterval(-1200))
        expiring.snooze(seconds: 300, now: noon.addingTimeInterval(-600))
        guard expiring.engine.remainingSeconds == 900 else { return false }
        expiring.resume(now: noon.addingTimeInterval(300))
        guard expiring.engine.phase == .focusing, expiring.engine.plannedBreak == nil,
            expiring.schedulingUsage.handledPlans[lunch.id] == noon, expiring.blinkElapsed == 0
        else { return false }

        // 3. Regular focus break with <60s left paused 10 min, snoozed by 20s (<60s total), still gets 60s grace + wellness reset.
        let grace = workflowModel(start: noon.addingTimeInterval(-1190)) {
            $0.idlePauseEnabled = false
            $0.blinkReminderEnabled = true
            $0.blinkIntervalMinutes = 1
        }
        grace.blinkElapsed = 59
        grace.pause(minutes: nil, now: noon)
        guard grace.engine.remainingSeconds == 10 else { return false }
        grace.snooze(seconds: 20, now: noon.addingTimeInterval(600))
        guard grace.engine.remainingSeconds == 30 else { return false }
        grace.resume(now: noon.addingTimeInterval(600))
        guard grace.engine.phase == .focusing, grace.engine.remainingSeconds == 60, grace.blinkElapsed == 0 else {
            return false
        }

        // 4. Removing a snoozed planned break while paused preserves focusPausedAt for wellness reset on resume.
        let removed = workflowModel(start: noon.addingTimeInterval(-1200), plans: [lunch]) {
            $0.idlePauseEnabled = false
            $0.blinkReminderEnabled = true
            $0.blinkIntervalMinutes = 1
        }
        removed.blinkElapsed = 59
        removed.pause(minutes: nil, now: noon.addingTimeInterval(-1200))
        removed.snooze(seconds: 300, now: noon.addingTimeInterval(-600))
        removed.settings.plannedBreaks = []
        guard removed.engine.phase == .paused, removed.engine.plannedBreak == nil else { return false }
        removed.resume(now: noon.addingTimeInterval(-590))
        guard removed.engine.phase == .focusing, removed.blinkElapsed == 0 else { return false }

        // 5. Skipping an upcoming break when a timed 10-minute pause expires simultaneously clears pause state and resets wellness.
        let simultaneous = workflowModel(start: noon.addingTimeInterval(-1200)) {
            $0.idlePauseEnabled = false
            $0.blinkReminderEnabled = true
            $0.blinkIntervalMinutes = 1
        }
        simultaneous.blinkElapsed = 59
        simultaneous.pause(seconds: 600, now: noon)
        simultaneous.skipUpcomingBreak(now: noon.addingTimeInterval(600))
        guard simultaneous.engine.phase == .focusing, simultaneous.blinkElapsed == 0,
            simultaneous.focusPausedAt == nil, simultaneous.scheduledPausedAt == nil
        else { return false }

        // 6. Snoozing during a pause does not resurrect a planned break that already passed during the pause.
        let missedPlan = workflowModel(start: noon.addingTimeInterval(-1200), plans: [lunch]) {
            $0.idlePauseEnabled = false
        }
        missedPlan.pause(minutes: nil, now: noon.addingTimeInterval(-600))
        missedPlan.snooze(seconds: 300, now: noon.addingTimeInterval(3))
        return missedPlan.engine.plannedBreak == nil && missedPlan.engine.phase == .paused
    }

    private static func timerStateEdgeCasesSmokeCheck() -> Bool {
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) else { return false }

        // 1. Disabling idlePauseEnabled while paused for idle (or after accumulating idle during a meeting)
        //    must not reset the focus timer even when resetAfterIdle remains enabled.
        let idleDisabled = workflowModel(start: noon.addingTimeInterval(-600)) {
            $0.idlePauseEnabled = true
            $0.idleThresholdMinutes = 2
            $0.resetAfterIdle = true
        }
        idleDisabled.pulse(now: noon, inputIdleSeconds: 180)
        guard idleDisabled.engine.phase == .paused, idleDisabled.engine.remainingSeconds == 600 else { return false }
        idleDisabled.settings.idlePauseEnabled = false
        guard idleDisabled.engine.phase == .focusing, idleDisabled.engine.remainingSeconds == 600 else { return false }

        var inMeeting = true
        let meetingIdle = adaptiveWorkflowModel(
            start: noon.addingTimeInterval(-600),
            adaptivePauseReasonProvider: { inMeeting ? "Meeting app audio" : nil },
            configure: {
                $0.idlePauseEnabled = true
                $0.idleThresholdMinutes = 2
                $0.resetAfterIdle = true
            })
        meetingIdle.pulse(now: noon, inputIdleSeconds: 180)
        guard meetingIdle.engine.phase == .paused, meetingIdle.pausedForIdle else { return false }
        meetingIdle.settings.idlePauseEnabled = false
        inMeeting = false
        meetingIdle.pulse(now: noon.addingTimeInterval(10), inputIdleSeconds: 0)
        guard meetingIdle.engine.phase == .focusing, meetingIdle.engine.remainingSeconds == 600 else { return false }

        // 2. Turning Reminders Off during a manually paused break must not resume the break overlay.
        let pausedBreakStop = workflowModel(start: noon) { $0.idlePauseEnabled = false }
        pausedBreakStop.startBreak(now: noon)
        pausedBreakStop.pause(minutes: nil, now: noon.addingTimeInterval(5))
        guard pausedBreakStop.engine.phase == .paused, pausedBreakStop.engine.hasActiveBreak else { return false }
        pausedBreakStop.setRemindersEnabled(false)
        guard pausedBreakStop.isStopped, pausedBreakStop.engine.phase == .paused,
            !pausedBreakStop.engine.hasActiveBreak, pausedBreakStop.engine.pauseReason == "Reminders are off",
            !pausedBreakStop.isManuallyPaused, pausedBreakStop.records.count == 1, !pausedBreakStop.records[0].completed
        else { return false }

        // 3. Pausing then finishing/skipping a one-off break while Reminders are Off must not trap Wink in "Paused" on re-enable.
        for holding in [false, true] {
            let oneOffStopped = workflowModel(start: noon) {
                $0.idlePauseEnabled = false
                $0.breakPresentation.holdUntilEnded = holding
            }
            oneOffStopped.setRemindersEnabled(false)
            guard oneOffStopped.isStopped else { return false }
            oneOffStopped.startBreak(now: noon)
            if holding {
                oneOffStopped.pulse(now: noon.addingTimeInterval(20), inputIdleSeconds: 0)
                guard oneOffStopped.engine.isHoldingCompletedBreak else { return false }
            }
            oneOffStopped.pause(minutes: 5, now: noon.addingTimeInterval(holding ? 21 : 5))
            guard oneOffStopped.isManuallyPaused, oneOffStopped.engine.phase == .paused else { return false }
            if holding {
                oneOffStopped.endHeldBreak(now: noon.addingTimeInterval(22))
            } else {
                oneOffStopped.skipBreak(now: noon.addingTimeInterval(6))
            }
            guard oneOffStopped.isStopped, !oneOffStopped.isManuallyPaused, oneOffStopped.manualPauseUntil == nil
            else { return false }
            oneOffStopped.setRemindersEnabled(true)
            guard !oneOffStopped.isStopped, oneOffStopped.engine.phase == .focusing, !oneOffStopped.isManuallyPaused
            else { return false }
        }

        // 4. Backward wall-clock jump during a non-strict warning keeps the remaining warning seconds without inflating.
        let warningRollback = workflowModel(start: noon.addingTimeInterval(-1195)) { $0.idlePauseEnabled = false }
        warningRollback.pulse(now: noon, inputIdleSeconds: 0)
        warningRollback.pulse(now: noon.addingTimeInterval(2), inputIdleSeconds: 0)
        guard warningRollback.isShowingHeadsUp, warningRollback.engine.remainingSeconds == 3 else { return false }
        let rolledBack = noon.addingTimeInterval(-300)
        warningRollback.pulse(now: rolledBack, inputIdleSeconds: 0)
        guard warningRollback.isShowingHeadsUp, warningRollback.engine.remainingSeconds == 3,
            warningRollback.timerStatus(at: rolledBack).seconds == 3
        else { return false }

        // 5. Strict break completion forwards inputIdleSeconds so post-break screen time idle cutoff matches non-strict breaks.
        var strictClock = ContinuousClock().now
        let strictIdle = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, continuousNowProvider: { strictClock })
        configureWorkflowModel(strictIdle, start: noon, plans: []) {
            $0.idlePauseEnabled = false
            $0.recordScreenTime = true
            $0.longBreakDurationMinutes = 5
            $0.breakPresentation.strictLockoutEnabled = true
        }
        strictIdle.startBreak(kind: .long, now: noon)
        strictClock = strictClock.advanced(by: .seconds(300))
        strictIdle.pulse(now: noon.addingTimeInterval(300), inputIdleSeconds: 300)
        return !strictIdle.engine.isStrictBreak && strictIdle.engine.phase == .focusing
            && strictIdle.wasIdleBeyondScreenTime && strictIdle.records.count == 1 && strictIdle.records[0].completed
    }

    private static func workHoursAndGraceSmokeCheck() -> Bool {
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()),
            let weekday = ScheduleDay(rawValue: calendar.component(.weekday, from: noon))
        else { return false }
        var plan = PlannedBreak()
        plan.days = Set(ScheduleDay.allCases)
        plan.title = "Noon"
        let start = noon.addingTimeInterval(-0.5)
        let boundary = workflowModel(start: start, plans: [plan]) {
            $0.workSchedule.isEnabled = true
            $0.workSchedule.days = [weekday]
            $0.workSchedule.sharedHours = WorkHours(startMinute: 12 * 60, endMinute: 17 * 60)
        }
        boundary.pulse(now: start, inputIdleSeconds: 0)
        guard boundary.engine.phase == .paused, boundary.engine.pauseReason == "Outside scheduled hours" else {
            return false
        }
        boundary.pulse(now: noon.addingTimeInterval(0.2), inputIdleSeconds: 0)
        guard boundary.engine.phase == .preparing, boundary.engine.plannedBreak?.plan.id == plan.id else {
            return false
        }

        let grace = workflowModel(start: noon.addingTimeInterval(-1180)) {
            $0.idlePauseEnabled = false
            $0.workSchedule.isEnabled = true
            $0.workSchedule.days = [weekday]
            $0.workSchedule.sharedHours = WorkHours(startMinute: 0, endMinute: 11 * 60)
        }
        grace.pulse(now: noon, inputIdleSeconds: 0)
        guard grace.engine.phase == .paused, grace.engine.remainingSeconds == 20 else { return false }
        grace.synchronizingSettings = true
        grace.settings.workSchedule.sharedHours = WorkHours(startMinute: 0, endMinute: 23 * 60)
        grace.synchronizingSettings = false
        grace.pulse(now: noon.addingTimeInterval(300), inputIdleSeconds: 0)
        guard grace.engine.phase == .focusing, grace.engine.remainingSeconds == 60,
            grace.schedulingUsage.daily == nil
        else { return false }

        var pausedForVideo = true
        let video = adaptiveWorkflowModel(
            start: noon.addingTimeInterval(-1196),
            adaptivePauseReasonProvider: { pausedForVideo ? "Video or browser audio" : nil })
        video.pulse(now: noon, inputIdleSeconds: 25)
        guard video.engine.phase == .paused, video.engine.pauseReason == "Video or browser audio" else { return false }
        pausedForVideo = false
        video.pulse(now: noon.addingTimeInterval(10), inputIdleSeconds: 0)
        guard video.engine.phase == .preparing, video.engine.remainingSeconds == 5 else { return false }

        let lockIdle = workflowModel(start: noon.addingTimeInterval(-120)) {
            $0.idleThresholdMinutes = 1
            $0.adaptivePause.idleResetThresholdMinutes = 5
        }
        lockIdle.pulse(now: noon, inputIdleSeconds: 90)
        guard lockIdle.engine.phase == .paused else { return false }
        lockIdle.isLocked = true
        lockIdle.pulse(now: noon.addingTimeInterval(30), inputIdleSeconds: 0)
        lockIdle.isLocked = false
        lockIdle.pulse(now: noon.addingTimeInterval(250), inputIdleSeconds: 0)
        return lockIdle.engine.phase == .focusing && lockIdle.engine.remainingSeconds == 1200
    }

    private static func snoozeLimitsSmokeCheck() -> Bool {
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()),
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: noon)
        else { return false }
        let model = workflowModel(start: noon) {
            $0.idlePauseEnabled = false
            $0.snoozesPerBreak = 1
            $0.snoozesPerDay = 2
        }
        guard model.canSnooze(at: noon, calendar: calendar) else { return false }
        model.snooze(seconds: 60, now: noon)
        guard !model.canSnooze(at: noon, calendar: calendar), model.schedulingUsage.daily?.snoozes == 1 else {
            return false
        }
        let blockedRemaining = model.engine.remainingSeconds
        model.snooze(seconds: 60, now: noon.addingTimeInterval(1))
        guard model.engine.remainingSeconds == blockedRemaining, model.schedulingUsage.daily?.snoozes == 1 else {
            return false
        }
        model.startBreak()
        model.skipBreak()
        guard model.canSnooze(at: noon, calendar: calendar) else { return false }
        model.snooze(seconds: 60, now: noon.addingTimeInterval(5))
        model.startBreak()
        model.skipBreak()
        guard model.schedulingUsage.daily?.snoozes == 2, !model.canSnooze(at: noon, calendar: calendar),
            model.canSnooze(at: tomorrow, calendar: calendar)
        else { return false }

        model.pause(minutes: 5)
        model.startBreak()
        model.setRemindersEnabled(false)
        guard !model.canSnooze(at: noon, calendar: calendar), !model.canSkipUpcomingBreak(at: noon, calendar: calendar)
        else { return false }
        model.skipBreak()
        model.pause(until: noon.addingTimeInterval(600))
        guard !model.isManuallyPaused else { return false }
        model.setRemindersEnabled(true)
        return model.engine.phase == .focusing
    }

    private static func resumeDelaySmokeCheck() -> Bool {
        let now = Date()
        var paused = false
        let model = adaptiveWorkflowModel(
            start: now.addingTimeInterval(-1195),
            adaptivePauseReasonProvider: { paused ? "Meeting app audio" : nil },
            configure: {
                $0.idlePauseEnabled = false
                $0.adaptivePause.resumeDelaySeconds = 15
            })
        model.pulse(now: now, inputIdleSeconds: 0)
        guard model.isShowingHeadsUp else { return false }
        paused = true
        model.pulse(now: now.addingTimeInterval(1), inputIdleSeconds: 0)
        guard model.engine.phase == .paused else { return false }
        paused = false
        model.pulse(now: now.addingTimeInterval(2), inputIdleSeconds: 0)
        guard model.engine.phase == .paused, model.engine.pauseReason == "Resuming after automatic pause" else {
            return false
        }
        model.pulse(now: now.addingTimeInterval(16), inputIdleSeconds: 0)
        guard model.engine.phase == .paused else { return false }
        model.pulse(now: now.addingTimeInterval(17), inputIdleSeconds: 0)
        return model.isShowingHeadsUp && model.engine.remainingSeconds == 5
    }

    private static func wellnessAdaptivePauseSmokeCheck() -> Bool {
        let now = Date()
        var excluded = true
        let model = adaptiveWorkflowModel(
            start: now,
            adaptivePauseReasonProvider: { excluded ? "Paused for an excluded app" : nil },
            configure: {
                $0.idlePauseEnabled = false
                $0.blinkReminderEnabled = true
                $0.blinkIntervalMinutes = 1
                $0.adaptivePause.keepWellnessReminders = true
            })
        model.pulse(now: now, inputIdleSeconds: 0)
        guard model.engine.phase == .paused, model.canShowWellnessDuringAdaptivePause else { return false }
        for step in 1...30 {
            model.pulse(now: now.addingTimeInterval(Double(step) * 2), inputIdleSeconds: 0)
        }
        guard model.reminderText == ReminderKind.blink.message, model.reminderKind == .blink else { return false }
        model.dismissReminder(now: now.addingTimeInterval(60))
        model.blinkElapsed = 59
        model.previewBreak()
        model.pulse(now: now.addingTimeInterval(62), inputIdleSeconds: 0)
        guard model.blinkElapsed == 59, model.reminderText == nil else { return false }
        model.closePreview(now: now.addingTimeInterval(62))
        model.pulse(now: now.addingTimeInterval(63), inputIdleSeconds: 0)
        guard model.reminderText == ReminderKind.blink.message, model.blinkElapsed == 0 else { return false }
        model.dismissReminder(now: now.addingTimeInterval(63))
        model.settings.adaptivePause.keepWellnessReminders = false
        model.pulse(now: now.addingTimeInterval(65), inputIdleSeconds: 0)
        excluded = false
        return !model.canShowWellnessDuringAdaptivePause && model.blinkElapsed == 0
    }

    private static func soundOnlyCustomWellnessSmokeCheck() -> Bool {
        let now = Date()
        var reminder = CustomWellnessReminder()
        reminder.message = "Breathe"
        reminder.intervalMinutes = 1
        reminder.showsOnScreen = false
        reminder.tone = .ping
        var forcedVisible = CustomWellnessReminder()
        forcedVisible.showsOnScreen = false
        forcedVisible.tone = .none
        let model = workflowModel(start: now) {
            $0.idlePauseEnabled = false
            $0.customWellnessReminders = [reminder, forcedVisible]
        }
        guard model.settings.customWellnessReminders.count == 2,
            !model.settings.customWellnessReminders[0].showsOnScreen,
            model.settings.customWellnessReminders[1].showsOnScreen
        else { return false }
        model.settings.customWellnessReminders = [reminder]
        for step in 1...30 {
            model.pulse(now: now.addingTimeInterval(Double(step) * 2), inputIdleSeconds: 0)
        }
        return model.customWellnessElapsed[reminder.id] == 0 && model.reminderText == nil
    }

    private static func screenTimeTrackerSmokeCheck() -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Wink-screentime-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()),
            let retained = calendar.date(byAdding: .day, value: -89, to: noon),
            let pruned = calendar.date(byAdding: .day, value: -95, to: noon)
        else { return false }
        let tracker = ScreenTimeTracker(directory: directory)
        tracker.sample(now: pruned, elapsed: 10, tracking: true, perApp: false, browser: nil, calendar: calendar)
        tracker.sample(now: retained, elapsed: 10, tracking: true, perApp: false, browser: nil, calendar: calendar)
        tracker.sample(now: noon, elapsed: 10, tracking: true, perApp: false, browser: nil, calendar: calendar)
        tracker.save(now: noon)
        let reloaded = ScreenTimeTracker(directory: directory)
        guard reloaded.log.day(containing: noon, calendar: calendar).total == 10,
            reloaded.log.day(containing: retained, calendar: calendar).total == 10,
            reloaded.log.day(containing: pruned, calendar: calendar).total == 0
        else { return false }

        // Valid snapshots larger than 16 MiB must reload and keep saving normally.
        let file = directory.appendingPathComponent("screen-time.json")
        do {
            var padded = try Data(contentsOf: file)
            padded.append(Data(repeating: 0x20, count: 16 * 1024 * 1024))
            try padded.write(to: file, options: .atomic)
        } catch {
            return false
        }
        let large = ScreenTimeTracker(directory: directory)
        guard large.log.day(containing: noon, calendar: calendar).total == 10,
            large.log.day(containing: retained, calendar: calendar).total == 10
        else { return false }
        large.sample(now: noon, elapsed: 5, tracking: true, perApp: false, browser: nil, calendar: calendar)
        large.save(now: noon)
        let afterLargeSave = ScreenTimeTracker(directory: directory)
        guard afterLargeSave.log.day(containing: noon, calendar: calendar).total == 15,
            afterLargeSave.log.day(containing: retained, calendar: calendar).total == 10
        else { return false }

        // Corrupt files stay untouched by ordinary saves until clear() explicitly replaces them.
        let corrupt = Data("{corrupt".utf8)
        guard (try? corrupt.write(to: file, options: .atomic)) != nil else { return false }
        let failed = ScreenTimeTracker(directory: directory)
        guard failed.log.isEmpty else { return false }
        failed.sample(now: noon, elapsed: 20, tracking: true, perApp: false, browser: nil, calendar: calendar)
        failed.save(now: noon)
        guard (try? Data(contentsOf: file)) == corrupt else { return false }
        failed.clear()
        guard (try? Data(contentsOf: file)) != corrupt, ScreenTimeTracker(directory: directory).log.isEmpty else {
            return false
        }
        failed.sample(now: noon, elapsed: 7, tracking: true, perApp: false, browser: nil, calendar: calendar)
        failed.save(now: noon)
        guard ScreenTimeTracker(directory: directory).log.day(containing: noon, calendar: calendar).total == 7 else {
            return false
        }
        failed.clear()
        return ScreenTimeTracker(directory: directory).log.isEmpty
    }

    private static func breakWidgetSnapshotSmokeCheck() -> Bool {
        let now = Date()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Wink-widget-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var plan = PlannedBreak()
        plan.days = Set(ScheduleDay.allCases)
        let calendar = Calendar.current
        let target = now.addingTimeInterval(300)
        plan.startMinute = calendar.component(.hour, from: target) * 60 + calendar.component(.minute, from: target)
        let model = workflowModel(start: now, plans: [plan]) {
            $0.idlePauseEnabled = false
            $0.breakPresentation.holdUntilEnded = true
        }
        guard let scheduled = model.timerStatus(at: now).scheduledDate else { return false }
        let focus = BreakWidgetSnapshot(status: .focusing, deadline: scheduled)
        let waiting = BreakWidgetSnapshot(status: .waiting, deadline: nil)
        let completed = BreakWidgetSnapshot(status: .completed, deadline: nil)
        let stopped = BreakWidgetSnapshot(status: .stopped, deadline: nil)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("widget.json")
            try JSONEncoder().encode(focus).write(to: file, options: .atomic)
            let decoded = try JSONDecoder().decode(BreakWidgetSnapshot.self, from: Data(contentsOf: file))
            guard decoded == focus, decoded.display(at: scheduled).status == .unavailable,
                waiting.display(at: scheduled).status == .waiting,
                completed.display(at: scheduled).status == .completed,
                stopped.display(at: scheduled).status == .stopped
            else { return false }
        } catch {
            return false
        }
        let origin = now.addingTimeInterval(-1225)
        let lifecycle = workflowModel(start: origin) {
            $0.idlePauseEnabled = false
            $0.breakPresentation.holdUntilEnded = true
        }
        lifecycle.pulse(now: origin.addingTimeInterval(1195), inputIdleSeconds: 0)
        guard lifecycle.engine.phase == .preparing, lifecycle.engine.countdownDeadline != nil else { return false }
        lifecycle.pulse(now: origin.addingTimeInterval(1200), inputIdleSeconds: 0)
        guard lifecycle.engine.phase == .preparing, lifecycle.engine.countdownDeadline == nil,
            lifecycle.timerStatus(at: origin.addingTimeInterval(1200)).title == "Waiting for a pause"
        else { return false }
        lifecycle.pulse(now: origin.addingTimeInterval(1205), inputIdleSeconds: 3)
        guard lifecycle.engine.phase == .resting, lifecycle.engine.countdownDeadline != nil else { return false }
        lifecycle.pulse(now: now, inputIdleSeconds: 3)
        guard lifecycle.engine.isHoldingCompletedBreak, lifecycle.engine.countdownDeadline == nil else { return false }
        lifecycle.endHeldBreak(now: now)
        lifecycle.setRemindersEnabled(false)
        return lifecycle.isStopped && lifecycle.engine.phase == .paused && lifecycle.engine.countdownDeadline == nil
    }

    private func triggerDueWellnessReminder(now: Date) {
        guard !isPreviewing, reminderText == nil else { return }
        if settings.postureReminderEnabled && postureElapsed >= Double(settings.postureIntervalMinutes * 60) {
            postureElapsed = 0
            showReminder(.posture, now: now)
            return
        }
        if settings.blinkReminderEnabled && blinkElapsed >= Double(settings.blinkIntervalMinutes * 60) {
            blinkElapsed = 0
            showReminder(.blink, now: now)
            return
        }
        if let due = settings.customWellnessReminders.first(where: {
            $0.isEnabled && customWellnessElapsed[$0.id, default: 0] >= TimeInterval($0.intervalMinutes * 60)
        }) {
            customWellnessElapsed[due.id] = 0
            presentCustomWellness(due, now: now)
        }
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
            preview || engine.phase != .paused || canShowWellnessDuringAdaptivePause
        else { return }
        if preview && !isReminderPreview && isSchedulerRunning {
            flushPreTransitionElapsed(now: now)
        }
        expiredReminderPreview = false
        reminderKind = kind
        isReminderPreview = preview
        reminderText = kind.message
        reminderExpiresAt = now.addingTimeInterval(duration)
        if kind == .blink || kind == .posture {
            let wellness = settings.wellnessPresentation
            let tone = kind == .blink ? wellness.blinkTone : wellness.postureTone
            breakSoundPlayer.playWellnessTone(tone, volume: wellness.volume)
        }
        coordinator?.synchronizeReminder()
        rescheduleTimer(now: now)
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
        guard model.completedCount(on: today) == 3, model.restedSeconds(on: today) == 60,
            model.completedCount(on: yesterday) == 3, model.skippedCount(on: yesterday) == 1,
            model.recentBreaks(on: today) == Array(records.prefix(4)),
            model.recentBreaks(on: yesterday) == Array(records[4..<8])
        else { return false }
        // A different calendar must invalidate already populated day buckets.
        model.historyCalendar = Calendar(identifier: calendar.identifier == .gregorian ? .buddhist : .gregorian)
        model.completedDays = [:]
        guard model.completedCount(on: today) == 3 else { return false }
        let newest = BreakRecord(date: today.addingTimeInterval(60), durationSeconds: 30, kind: .short, completed: true)
        model.records.append(newest)
        guard model.completedCount(on: today) == 4, model.restedSeconds(on: today) == 90,
            model.recentBreaks(on: today).first == newest
        else {
            return false
        }
        model.clearHistory()
        return model.completedCount(on: today) == 0 && model.restedSeconds(on: today) == 0
            && model.recentBreaks(on: today).isEmpty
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
        var modelClock = ContinuousClock().now
        let model = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, continuousNowProvider: { modelClock })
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
        modelClock = modelClock.advanced(by: .seconds(duration))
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
        guard model.engine.phase == .focusing, model.records.count == 2, !model.records[1].completed else {
            return false
        }

        // Strict breaks finish by continuous elapsed time even when wall time rolls back.
        var clockNow = ContinuousClock().now
        let rollback = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, continuousNowProvider: { clockNow })
        rollback.settings.pauseForMeetings = false
        rollback.settings.pauseForVideo = false
        rollback.settings.idlePauseEnabled = false
        rollback.settings.soundEnabled = false
        rollback.settings.breakIntervalMinutes = 20
        rollback.settings.breakDurationSeconds = 20
        rollback.settings.breakPresentation.strictLockoutEnabled = true
        let origin = Date(timeIntervalSince1970: 1_700_000_000)
        rollback.engine = BreakEngine(settings: rollback.settings, now: origin)
        rollback.resetElapsedAnchor(now: origin)
        rollback.startBreak(now: origin)
        guard rollback.engine.isStrictBreak, rollback.engine.countdownDeadline == origin.addingTimeInterval(20) else {
            return false
        }
        clockNow = clockNow.advanced(by: .milliseconds(505))
        rollback.pulse(now: origin.addingTimeInterval(0.5), inputIdleSeconds: 0)
        guard rollback.engine.countdownDeadline == origin.addingTimeInterval(20) else { return false }
        clockNow = clockNow.advanced(by: .milliseconds(495))
        let jumpedForward = origin.addingTimeInterval(3_601)
        rollback.pulse(now: jumpedForward, inputIdleSeconds: 0)
        guard rollback.engine.isStrictBreak, rollback.engine.remainingSeconds == 19,
            rollback.engine.countdownDeadline == jumpedForward.addingTimeInterval(19), rollback.records.isEmpty
        else { return false }
        clockNow = clockNow.advanced(by: .seconds(9))
        let rolledBack = origin.addingTimeInterval(10 - 3_600)
        rollback.pulse(now: rolledBack, inputIdleSeconds: 0)
        let expectedEnd = rolledBack.addingTimeInterval(10)
        guard rollback.engine.isStrictBreak, rollback.engine.remainingSeconds == 10,
            rollback.engine.countdownDeadline == expectedEnd,
            abs(rollback.engine.progress - 0.5) < 0.001, rollback.records.isEmpty
        else { return false }
        clockNow = clockNow.advanced(by: .seconds(5))
        rollback.pulse(now: rolledBack.addingTimeInterval(5), inputIdleSeconds: 0)
        guard rollback.engine.isStrictBreak, rollback.engine.remainingSeconds == 5,
            rollback.engine.countdownDeadline == expectedEnd
        else { return false }
        rollback.setSleeping(true, now: rolledBack.addingTimeInterval(5))
        guard rollback.hidesStrictBreakWindows else { return false }
        clockNow = clockNow.advanced(by: .seconds(5))
        let wakeAt = rolledBack.addingTimeInterval(-600)
        rollback.setSleeping(false, now: wakeAt)
        guard !rollback.engine.isStrictBreak, !rollback.hidesStrictBreakWindows,
            rollback.engine.phase == .focusing, rollback.records.count == 1,
            rollback.records[0].completed, rollback.records[0].durationSeconds == 20,
            rollback.records[0].date == wakeAt,
            rollback.engine.countdownDeadline == wakeAt.addingTimeInterval(1200)
        else { return false }
        clockNow = clockNow.advanced(by: .seconds(1))
        rollback.pulse(now: wakeAt.addingTimeInterval(1), inputIdleSeconds: 0)
        return rollback.records.count == 1 && rollback.engine.phase == .focusing
            && rollback.engine.remainingSeconds == 1199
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
        for bit in 0..<Int.bitWidth {
            let idle = inputIdleSeconds(pressedMouseButtons: 1 << bit, secondsSinceLastInput: 10)
            guard idle == 0 else { return false }
            model.pulse(now: warning.addingTimeInterval(5.5), inputIdleSeconds: idle)
            guard model.isShowingHeadsUp, model.engine.remainingSeconds == 0, publications == count,
                model.records.isEmpty
            else { return false }
        }
        let releasedIdle = inputIdleSeconds(pressedMouseButtons: 0, secondsSinceLastInput: 3)
        guard releasedIdle == 3 else { return false }
        model.pulse(now: warning.addingTimeInterval(6), inputIdleSeconds: releasedIdle)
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
        let calendar = Calendar.current
        guard
            let noon = DateComponents(
                calendar: Calendar(identifier: .gregorian), timeZone: calendar.timeZone,
                year: 2026, month: 6, day: 15, hour: 12, minute: 0, second: 0
            ).date
        else { return false }
        model.engine = BreakEngine(settings: model.settings, now: noon)
        model.resetElapsedAnchor(now: noon)
        model.activityDay = calendar.startOfDay(for: noon)
        model.pause(minutes: 1, now: noon)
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

    static func midnightRolloverSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.pauseForMeetings = false
        model.settings.pauseForVideo = false
        model.settings.idlePauseEnabled = false
        let calendar = Calendar.current
        guard
            let beforeMidnight = DateComponents(
                calendar: Calendar(identifier: .gregorian), timeZone: calendar.timeZone,
                year: 2026, month: 6, day: 15, hour: 23, minute: 59, second: 30
            ).date
        else { return false }
        model.engine = BreakEngine(settings: model.settings, now: beforeMidnight)
        model.resetElapsedAnchor(now: beforeMidnight)
        model.activityDay = calendar.startOfDay(for: beforeMidnight)
        model.pause(minutes: 1, now: beforeMidnight)
        guard let expiry = model.manualPauseUntil else { return false }
        let expectedTime = expiry.formatted(.dateTime.hour().minute())
        guard model.engine.phase == .paused,
            model.engine.pauseReason == "Paused until tomorrow at \(expectedTime)"
        else { return false }
        var enginePublications = 0
        let engineSubscription = model.$engine.dropFirst().sink { _ in enginePublications += 1 }
        defer { engineSubscription.cancel() }
        var modelUpdates = 0
        let modelSubscription = model.objectWillChange.sink { modelUpdates += 1 }
        defer { modelSubscription.cancel() }
        let afterMidnight = expiry.addingTimeInterval(-1)
        model.pulse(now: afterMidnight, inputIdleSeconds: 0)
        guard model.engine.phase == .paused,
            model.engine.pauseReason == "Paused until \(expectedTime)",
            model.activityDay == calendar.startOfDay(for: afterMidnight),
            enginePublications > 0, modelUpdates > 0
        else { return false }
        model.pulse(now: expiry, inputIdleSeconds: 0)
        return model.engine.phase == .focusing && model.manualPauseUntil == nil
    }

    static func togglePauseAndClockGuardSmokeCheck() -> Bool {
        let now = Date()
        var autoPaused = true
        let model = adaptiveWorkflowModel(
            start: now.addingTimeInterval(-1195),
            adaptivePauseReasonProvider: { autoPaused ? "Meeting app audio" : nil },
            configure: {
                $0.idlePauseEnabled = false
                $0.adaptivePause.resumeDelaySeconds = 15
            })
        model.pulse(now: now, inputIdleSeconds: 0)
        guard model.engine.phase == .paused, !model.isManuallyPaused else { return false }
        model.togglePause()
        guard model.isManuallyPaused, model.engine.phase == .paused else { return false }
        autoPaused = false
        model.pulse(now: now.addingTimeInterval(1), inputIdleSeconds: 0)
        guard model.isManuallyPaused, model.engine.phase == .paused else { return false }
        model.togglePause()
        guard !model.isManuallyPaused, model.engine.phase != .paused else { return false }

        // canRestartCycle must stay false while previewing a break.
        model.previewBreak()
        guard !model.canRestartCycle else { return false }
        model.closePreview()

        // Backward system-clock steps must clear short-lived deadlines instead of stalling.
        let backwardModel = adaptiveWorkflowModel(
            start: now.addingTimeInterval(-1195),
            adaptivePauseReasonProvider: { autoPaused ? "Meeting app audio" : nil },
            configure: {
                $0.idlePauseEnabled = false
                $0.adaptivePause.resumeDelaySeconds = 15
            })
        backwardModel.pulse(now: now, inputIdleSeconds: 0)
        autoPaused = true
        backwardModel.pulse(now: now.addingTimeInterval(1), inputIdleSeconds: 0)
        autoPaused = false
        backwardModel.pulse(now: now.addingTimeInterval(2), inputIdleSeconds: 0)
        guard backwardModel.engine.pauseReason == "Resuming after automatic pause" else { return false }
        backwardModel.pulse(now: now.addingTimeInterval(-30), inputIdleSeconds: 0)
        guard backwardModel.engine.phase != .paused else { return false }

        backwardModel.showReminder(.blink, now: now, preview: true)
        backwardModel.pulse(now: now.addingTimeInterval(-30), inputIdleSeconds: 0)
        guard backwardModel.reminderText == nil else { return false }

        backwardModel.startBreak()
        backwardModel.handleEscape(now: now)
        guard backwardModel.escapeArmed else { return false }
        backwardModel.pulse(now: now.addingTimeInterval(-30), inputIdleSeconds: 0)
        return !backwardModel.escapeArmed
    }

    static func resetSettingsSmokeCheck() -> Bool {
        let model = AppModel(persists: false)
        model.settings.soundEnabled = false
        model.settings.breakIntervalMinutes = 45
        model.settings.breakTheme = "blur"
        model.settings.breakMessage = "Custom message"
        model.settings.excludedBundleIDs = ["org.example.Focus"]
        model.settings.breakStartShortcut = "Start Break"
        model.settings.breakEndShortcut = ""
        model.breakShortcutResult = "Couldn’t run Start Break."
        // Finishing a break with no end shortcut configured must preserve the start shortcut result.
        model.runBreakShortcut(.finished)
        guard model.breakShortcutResult == "Couldn’t run Start Break." else { return false }
        model.startBreak()
        model.skipBreak()
        let history = model.records
        model.resetSettings()
        return model.settings == AppSettings() && model.records == history && !history.isEmpty
            && model.settingsResetCount == 1 && model.breakShortcutResult == nil
    }

    static func breakImageSmokeCheck(presentationMatches: (AppModel) -> Bool) -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Wink-picture-test-\(UUID().uuidString)")
        let suiteName = "org.wink.picture-test.\(UUID().uuidString)"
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
            guard !model.publishesWidget else { return false }
            let revBeforeFirstImport = model.breakImageRevision
            try model.importBreakImage(from: source)
            guard model.settings.breakTheme == "blurImage", model.breakImage != nil,
                model.breakImageRevision > revBeforeFirstImport,
                model.settings.breakImageName == "Picture.png", let path = model.settings.breakImagePath,
                try Data(contentsOf: URL(fileURLWithPath: path)) == data,
                presentationMatches(model)
            else { return false }
            model.settings.breakTheme = "blurImage"
            model.settings.breakImageBlurRadius = 40
            let revBeforeReimport = model.breakImageRevision
            try model.importBreakImage(from: source)
            guard model.settings.breakTheme == "blurImage", model.settings.breakImageBlurRadius == 40,
                model.breakImageRevision > revBeforeReimport
            else {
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
            let revBeforeRemove = restored.breakImageRevision
            restored.removeBreakImage()
            guard restored.settings.breakTheme == "blur", restored.breakImage == nil,
                restored.breakImageRevision > revBeforeRemove,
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

    private func reloadFocusFilter(now: Date = Date(), force: Bool = false) {
        guard persists, focusFilterAvailable, isSchedulerRunning else { return }
        guard !isSleeping && !isLocked && !isStopped && !isManuallyPaused else { return }
        guard force || (shouldPollFocusFilter && abs(now.timeIntervalSince(lastFocusReloadAt)) >= 15) else { return }
        if focusReloadTask != nil {
            if force && abs(now.timeIntervalSince(lastFocusReloadAt)) >= 0.5 {
                pendingForcedFocusReload = true
            }
            return
        }
        if force && !shouldPollFocusFilter && abs(now.timeIntervalSince(lastFocusReloadAt)) < 1.0 {
            return
        }
        pendingForcedFocusReload = false
        focusReloadGeneration += 1
        let generation = focusReloadGeneration
        lastFocusReloadAt = now
        focusReloadTask = Task { [weak self] in
            let changed = await FocusPauseIntent.reloadCurrent()
            guard !Task.isCancelled, let self, self.focusReloadGeneration == generation else { return }
            self.focusReloadTask = nil
            let rerunForced = self.pendingForcedFocusReload
            self.pendingForcedFocusReload = false
            guard self.isSchedulerRunning else { return }
            if changed {
                self.handleFocusFilterChanged()
            }
            if rerunForced {
                self.reloadFocusFilter(now: self.nowProvider(), force: true)
            }
        }
    }

    private func publishBrowserBridge(now: Date = Date()) {
        browserBridge.publish(
            preferences: settings.browser, tracksScreenTime: settings.recordScreenTime,
            resting: engine.phase == .resting && !isPreviewing, strict: engine.isStrictBreak,
            strictDeadline: engine.isStrictBreak ? engine.countdownDeadline : nil, now: now)
    }

    func invalidateBrowserRegistrationCache() {
        browserBridge.invalidateRegistrationCache()
    }

    func refreshBrowserBridge(now: Date = Date()) {
        browserBridge.invalidateRegistrationCache()
        publishBrowserBridge(now: now)
        rescheduleTimer(now: now)
    }

    func refreshLaunchAtLoginStatus() {
        guard persists else { return }
        let status = SMAppService.mainApp.status
        let expected = status == .enabled || status == .requiresApproval
        if settings.launchAtLogin != expected {
            synchronizingSettings = true
            settings.launchAtLogin = expected
            settingsRevision &+= 1
            synchronizingSettings = false
        }
        if status == .requiresApproval {
            launchAtLoginError = "Allow Wink in System Settings → General → Login Items."
        } else {
            launchAtLoginError = nil
        }
    }

    private func refreshPresentation(now: Date = Date(), idle: TimeInterval? = nil) {
        publishBrowserBridge(now: now)
        let status = timerStatus(at: now)
        if publishesWidget {
            breakWidgetPublisher.publish(engine: engine, stopped: isStopped, scheduledDate: status.scheduledDate)
        }
        if engine.phase != .resting || isPreviewing || engine.isStrictBreak {
            escapeExpiresAt = nil
            if escapeArmed { escapeArmed = false }
        }
        coordinator?.synchronizeBreakWindows()
        coordinator?.synchronizeReminder()
        coordinator?.updateStatusItem(status)
        if !isShowingHeadsUp && engine.phase != .resting && !isPreviewing {
            evictBreakImageIfIdle()
        }
        rescheduleTimer(now: now, idle: idle)
    }

    func setSliderEditing(_ editing: Bool) {
        isSliderEditing = editing
        if !editing {
            flushPendingSettingsPersist()
        }
    }

    func flushPendingSettingsPersist() {
        sliderPersistTimer?.invalidate()
        sliderPersistTimer = nil
        guard hasPendingSliderPersistence else { return }
        hasPendingSliderPersistence = false
        persistSettings()
    }

    func updateSlider(_ keyPath: WritableKeyPath<AppSettings, Double>, to value: Double) {
        let current = settings[keyPath: keyPath]
        let clamped: Double =
            if keyPath == \.breakImageBlurRadius {
                value.isFinite ? min(max(value, 0), 80) : 0
            } else if keyPath == \.wellnessPresentation.volume {
                value.isFinite ? min(max(value, 0), 1) : 1
            } else {
                value.isFinite ? min(max(value, 0), 1) : 0.5
            }
        guard current != clamped else { return }
        synchronizingSettings = true
        settings[keyPath: keyPath] = clamped
        settingsRevision &+= 1
        persistSliderSettings()
        synchronizingSettings = false
    }

    private func persistSliderSettings() {
        guard persists else { return }
        guard isSliderEditing else {
            persistSettings()
            return
        }
        hasPendingSliderPersistence = true
        guard sliderPersistTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingSettingsPersist()
            }
        }
        timer.tolerance = 0.05
        sliderPersistTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func onlySlidersChanged(from previous: AppSettings, to updated: AppSettings) -> Bool {
        guard
            previous.breakImageBlurRadius != updated.breakImageBlurRadius
                || previous.breakSounds.volume != updated.breakSounds.volume
                || previous.wellnessPresentation.volume != updated.wellnessPresentation.volume
        else { return false }
        var projected = previous
        projected.breakImageBlurRadius = updated.breakImageBlurRadius
        projected.breakSounds.volume = updated.breakSounds.volume
        projected.wellnessPresentation.volume = updated.wellnessPresentation.volume
        return projected == updated
    }

    private func persistSettings() {
        sliderPersistTimer?.invalidate()
        sliderPersistTimer = nil
        hasPendingSliderPersistence = false
        if persists, let data = try? Self.encoder.encode(settings) { defaults.set(data, forKey: "settings.v1") }
    }

    private func settingsDidChange(oldValue: AppSettings) {
        guard !synchronizingSettings else { return }
        if oldValue == settings { return }
        // Continuous blur and volume edits do not change scheduling or activity attribution;
        // `oldValue` is already normalized so we only clamp the three slider values in O(1).
        if Self.onlySlidersChanged(from: oldValue, to: settings) {
            let clampedBlur =
                settings.breakImageBlurRadius.isFinite ? min(max(settings.breakImageBlurRadius, 0), 80) : 0
            let clampedBreakVolume =
                settings.breakSounds.volume.isFinite ? min(max(settings.breakSounds.volume, 0), 1) : 0.5
            let clampedWellnessVolume =
                settings.wellnessPresentation.volume.isFinite
                ? min(max(settings.wellnessPresentation.volume, 0), 1) : 1
            synchronizingSettings = true
            if settings.breakImageBlurRadius != clampedBlur {
                settings.breakImageBlurRadius = clampedBlur
            }
            if settings.breakSounds.volume != clampedBreakVolume {
                settings.breakSounds.volume = clampedBreakVolume
            }
            if settings.wellnessPresentation.volume != clampedWellnessVolume {
                settings.wellnessPresentation.volume = clampedWellnessVolume
            }
            settingsRevision &+= 1
            persistSliderSettings()
            synchronizingSettings = false
            return
        }
        var normalized = settings
        normalized.normalize()
        let now = nowProvider()
        let previousPulse = lastPulseAt
        let idle = isSchedulerRunning ? flushPreTransitionElapsed(now: now, settings: oldValue) : nil
        synchronizingSettings = true
        if normalized != settings { settings = normalized }
        settingsRevision &+= 1
        if oldValue.plannedBreaks != settings.plannedBreaks {
            plannedBreakCacheGeneration += 1
            plannedBreakCache = nil
            lastPublishedPlannedSecond = nil
        }
        if oldValue.recordScreenTime != settings.recordScreenTime {
            if settings.recordScreenTime {
                syncObservedIdle()
            } else {
                wasIdleBeyondScreenTime = false
                screenTime.save(now: now)
            }
        }
        if oldValue.breakImagePath != settings.breakImagePath {
            if !importingBreakImage {
                cancelBreakImagePrewarm()
                let targetPixels = desiredBreakImageMaxPixels
                let loaded =
                    needsBreakImageInMemory
                    ? Self.loadBreakImage(at: settings.breakImagePath, maxPixelSize: targetPixels) : nil
                breakImageLoadedMaxPixels = loaded != nil ? targetPixels : 0
                breakImage = loaded
            }
            if breakImageError != nil { breakImageError = nil }
            if settings.breakImagePath == nil {
                try? FileManager.default.removeItem(at: breakImageDirectory.appendingPathComponent("break-background"))
            }
        } else if oldValue.breakTheme != settings.breakTheme && settings.breakTheme == "blurImage"
            && needsBreakImageInMemory
        {
            ensureBreakImageLoaded()
        }
        for stage in BreakSoundStage.allCases
        where oldValue.breakSounds[keyPath: stage.customName] != nil
            && settings.breakSounds[keyPath: stage.customName] == nil
        {
            breakSoundPlayer.removeCustomSound(stage)
        }
        if (oldValue.breakStartShortcut != settings.breakStartShortcut && settings.breakStartShortcut.isEmpty)
            || (oldValue.breakEndShortcut != settings.breakEndShortcut && settings.breakEndShortcut.isEmpty)
        {
            breakShortcutResult = nil
        }
        if oldValue.idlePauseEnabled && !settings.idlePauseEnabled {
            clearIdlePause()
            lockStartedAt = nil
        }
        engine.updateSettings(settings, now: now, strictElapsed: strictBreakElapsedSeconds)
        if let planned = engine.plannedBreak, !engine.hasActiveBreak, !settings.plannedBreaks.contains(planned.plan) {
            consume(engine.skipBreak(now: now), now: now)
            snoozesForCurrentBreak = 0
            scheduledPausedAt = nil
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
        persistSettings()
        synchronizingSettings = false
        if oldValue.appearance != settings.appearance { coordinator?.applyAppearance() }
        if oldValue.globalShortcuts != settings.globalShortcuts { coordinator?.refreshGlobalShortcuts() }
        if oldValue.adaptivePause.pauseForDisplayMirroring != settings.adaptivePause.pauseForDisplayMirroring {
            synchronizeDisplayObserver()
            refreshDisplayMirroring()
        }
        if !oldValue.adaptivePause.requiresFocusToRun && settings.adaptivePause.requiresFocusToRun {
            reloadFocusFilter(now: now, force: true)
        }
        synchronizePause(now: now, inputIdleSeconds: idle, previousPulse: previousPulse)
        refreshPresentation(now: now, idle: idle)
    }

    private func updateLoginItem() {
        launchAtLoginError = nil
        do {
            if settings.launchAtLogin {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
                if SMAppService.mainApp.status == .requiresApproval {
                    launchAtLoginError = "Allow Wink in System Settings → General → Login Items."
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginError =
                "Could not update launch at login. Keep Wink in Applications and try again. \(error.localizedDescription)"
            let status = SMAppService.mainApp.status
            settings.launchAtLogin = status == .enabled || status == .requiresApproval
            settingsRevision &+= 1
        }
    }

    private func persistHistory() {
        if persists, let data = try? Self.encoder.encode(records) { defaults.set(data, forKey: "history.v1") }
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? Self.decoder.decode(type, from: data)
    }

    private static func maxBreakImagePixels() -> Int {
        let pixels = NSScreen.screens.reduce(0) { largest, screen in
            let frame = screen.frame
            let scale = max(1, screen.backingScaleFactor)
            return max(largest, Int(ceil(max(frame.width, frame.height) * scale)))
        }
        return pixels > 0 ? min(max(pixels, 1920), 6144) : 3840
    }

    private nonisolated static func loadBreakCGImage(at path: String?, maxPixelSize: Int) -> CGImage? {
        guard let path, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        if width > 0, height > 0, max(width, height) > maxPixelSize || orientation != 1 {
            let cap = min(max(width, height), maxPixelSize)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: cap,
            ]
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return thumbnail
            }
        }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    private static func loadBreakImage(at path: String?, maxPixelSize: Int) -> NSImage? {
        if let cgImage = loadBreakCGImage(at: path, maxPixelSize: maxPixelSize) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        guard let path, let image = NSImage(contentsOfFile: path), image.isValid else { return nil }
        return image
    }

    private static func adaptiveSchedulerSmokeCheck() -> Bool {
        let timeCases = [
            (-5, "0:00"), (0, "0:00"), (5, "0:05"), (59, "0:59"), (60, "1:00"), (1200, "20:00"), (3665, "1:01:05"),
        ]
        guard timeCases.allSatisfy({ timeString($0.0) == $0.1 }) else { return false }

        let now = Date()
        let model = workflowModel(start: now) {
            $0.idlePauseEnabled = false
        }
        model.begin()
        defer { model.stop() }

        // Even without Settings or an open menu, keep ticking while the full pulse waits for the warning.
        guard let focusWake = model.fullWakeDate, focusWake.timeIntervalSince(now) > 1000,
            model.wakeMode == .fastCountdown, let tick = model.scheduledWakeDate,
            tick.timeIntervalSince(Date()) <= 1.2
        else { return false }

        // Backward wall-clock jump must clamp liveRemaining in timerStatus(at:).
        let backwardStatus = model.timerStatus(at: now.addingTimeInterval(-3600))
        guard let backwardSeconds = backwardStatus.seconds,
            backwardSeconds <= model.settings.breakIntervalMinutes * 60
        else { return false }

        // Reminders stopped -> 0 Hz deep sleep (pulseTimer == nil).
        model.setRemindersEnabled(false)
        guard model.pulseTimer == nil, model.scheduledWakeDate == nil else { return false }

        // Re-enable -> schedules again; indefinite pause stays 0 Hz even with default idle pausing on.
        model.setRemindersEnabled(true)
        guard model.pulseTimer != nil else { return false }
        model.settings.idlePauseEnabled = true
        model.settings.resetAfterIdle = true
        model.pause(minutes: nil)
        guard model.pulseTimer == nil, model.scheduledWakeDate == nil else { return false }
        model.settings.idlePauseEnabled = false

        // Focus polling stays disabled during indefinite manual pause and resumes when unpaused.
        let focusModel = workflowModel(start: now) {
            $0.idlePauseEnabled = false
            $0.adaptivePause.requiresFocusToRun = true
        }
        guard focusModel.shouldPollFocusFilter else { return false }
        focusModel.pause(minutes: nil, now: now)
        guard !focusModel.shouldPollFocusFilter,
            focusModel.computeFullWake(now: now, idle: 0).date == nil
        else { return false }
        focusModel.resume(now: now.addingTimeInterval(1))
        guard focusModel.shouldPollFocusFilter else { return false }
        focusModel.setRemindersEnabled(false)
        guard !focusModel.shouldPollFocusFilter else { return false }
        focusModel.setRemindersEnabled(true)
        guard focusModel.shouldPollFocusFilter else { return false }

        // Preview reminder while paused -> arms exact 1.5s expiry wake.
        model.previewReminder(.blink)
        guard model.pulseTimer != nil, let previewWake = model.scheduledWakeDate,
            previewWake.timeIntervalSince(Date()) < 2.0
        else { return false }
        model.dismissReminder()
        guard model.pulseTimer == nil else { return false }

        // Resuming restores the aligned menu bar countdown.
        model.resume()
        guard model.pulseTimer != nil, model.wakeMode == .fastCountdown,
            let tickWake = model.scheduledWakeDate, tickWake.timeIntervalSince(Date()) <= 1.2
        else { return false }

        // Screen lock -> 0 Hz deep sleep; short lock preserves timer; long lock triggers resetAfterIdle.
        model.settings.idlePauseEnabled = true
        model.settings.idleThresholdMinutes = 2
        model.settings.resetAfterIdle = true
        model.settings.adaptivePause.idleResetThresholdMinutes = 5
        let lockOrigin = Date()
        model.engine = BreakEngine(settings: model.settings, now: lockOrigin.addingTimeInterval(-120))
        model.pulse(now: lockOrigin, inputIdleSeconds: 0)
        let beforeLockRemaining = model.engine.remainingSeconds
        model.setLocked(true, now: lockOrigin)
        guard model.pulseTimer == nil, model.engine.phase == .paused else { return false }
        model.setLocked(false, now: lockOrigin.addingTimeInterval(30))
        guard model.engine.phase == .focusing, model.engine.remainingSeconds == beforeLockRemaining else {
            return false
        }
        model.setLocked(true, now: lockOrigin.addingTimeInterval(30))
        guard model.pulseTimer == nil else { return false }
        model.setLocked(false, now: lockOrigin.addingTimeInterval(400))
        guard model.engine.phase == .focusing,
            model.engine.remainingSeconds == model.settings.breakIntervalMinutes * 60
        else { return false }

        // Snoozed and overlapping planned breaks must never enter a 4 Hz (0.25s) wake spin loop.
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) else { return false }
        var lunch = PlannedBreak()
        lunch.days = Set(ScheduleDay.allCases)
        lunch.title = "Lunch"
        let snoozedPlan = workflowModel(start: noon.addingTimeInterval(-600), plans: [lunch]) {
            $0.idlePauseEnabled = false
        }
        snoozedPlan.isSchedulerRunning = true
        snoozedPlan.snooze(seconds: 1800, now: noon.addingTimeInterval(-600))
        let snoozedWake = snoozedPlan.computeFullWake(now: noon.addingTimeInterval(60), idle: 0)
        guard let snoozedDate = snoozedWake.date,
            snoozedDate.timeIntervalSince(noon.addingTimeInterval(60)) > 600
        else { return false }

        let overlappingPlan = workflowModel(start: noon.addingTimeInterval(-1440), plans: [lunch]) {
            $0.idlePauseEnabled = false
        }
        overlappingPlan.isSchedulerRunning = true
        let overlapAt = noon.addingTimeInterval(-200)
        overlappingPlan.pulse(now: overlapAt, inputIdleSeconds: 0)
        let overlapWake = overlappingPlan.computeFullWake(now: overlapAt, idle: 0)
        guard let overlapDate = overlapWake.date, overlapDate.timeIntervalSince(overlapAt) > 150 else {
            return false
        }

        // Prioritized planned break with sub-second offset notifies SwiftUI when its displayed second decrements.
        let offsetStart = noon.addingTimeInterval(-1200.4)
        var planClock = noon.addingTimeInterval(-600.2)
        let offsetPlanModel = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, adaptivePauseReasonProvider: { nil },
            nowProvider: { planClock }, eagerBreakImage: false)
        configureWorkflowModel(offsetPlanModel, start: offsetStart, plans: [lunch]) {
            $0.idlePauseEnabled = false
        }
        offsetPlanModel.begin()
        defer { offsetPlanModel.stop() }
        var planUpdates = 0
        let planSubscription = offsetPlanModel.objectWillChange.sink { planUpdates += 1 }
        defer { planSubscription.cancel() }
        let beforeFocusSeconds = offsetPlanModel.engine.remainingSeconds
        planClock = noon.addingTimeInterval(-599.95)
        offsetPlanModel.fastCountdownTick(now: planClock)
        guard offsetPlanModel.engine.remainingSeconds == beforeFocusSeconds, planUpdates == 1 else { return false }
        planClock = noon.addingTimeInterval(-599.75)
        offsetPlanModel.fastCountdownTick(now: planClock)
        guard planUpdates == 1 else { return false }

        // Natural eye break stores the shorter breakDurationSeconds threshold for idleReturnTick.
        var naturalIdle: TimeInterval = 25
        let natural = AppModel(persists: false, inputIdleSecondsProvider: { naturalIdle })
        natural.settings.pauseForMeetings = false
        natural.settings.pauseForVideo = false
        natural.settings.soundEnabled = false
        natural.settings.idlePauseEnabled = true
        natural.settings.idleThresholdMinutes = 5
        natural.settings.resetAfterIdle = true
        natural.settings.adaptivePause.idleResetThresholdMinutes = 0
        natural.settings.breakDurationSeconds = 20
        natural.engine = BreakEngine(settings: natural.settings, now: now.addingTimeInterval(-1196))
        natural.isSchedulerRunning = true
        natural.pulse(now: now, inputIdleSeconds: 25)
        guard natural.engine.phase == .paused, natural.engine.pauseReason == "Away from your Mac",
            natural.activeIdleThreshold == 20
        else { return false }
        natural.idleReturnTick(now: now.addingTimeInterval(1.5))
        guard natural.engine.phase == .paused, natural.wakeMode == .idleReturn else { return false }
        naturalIdle = 0
        natural.idleReturnTick(now: now.addingTimeInterval(3.0))
        guard natural.engine.phase == .focusing,
            natural.engine.remainingSeconds == natural.settings.breakIntervalMinutes * 60
        else { return false }
        natural.stop()

        // Overnight work-hours open catches an exact-minute planned break even after long sleep.
        guard let weekday = ScheduleDay(rawValue: calendar.component(.weekday, from: noon)) else { return false }
        let overnight = workflowModel(start: noon.addingTimeInterval(-36_000), plans: [lunch]) {
            $0.idlePauseEnabled = false
            $0.workSchedule.isEnabled = true
            $0.workSchedule.days = [weekday]
            $0.workSchedule.sharedHours = WorkHours(startMinute: 12 * 60, endMinute: 17 * 60)
        }
        overnight.pulse(now: noon.addingTimeInterval(-36_000), inputIdleSeconds: 0)
        guard overnight.engine.phase == .paused, overnight.engine.pauseReason == "Outside scheduled hours" else {
            return false
        }
        overnight.pulse(now: noon.addingTimeInterval(0.1), inputIdleSeconds: 0)
        guard overnight.engine.phase == .preparing, overnight.engine.plannedBreak?.plan.title == "Lunch" else {
            return false
        }

        // Rescheduling right after a work-hours open boundary wakes immediately instead of skipping hours ahead.
        let workBoundary = workflowModel(start: noon.addingTimeInterval(-60)) {
            $0.idlePauseEnabled = false
            $0.workSchedule.isEnabled = true
            $0.workSchedule.days = [weekday]
            $0.workSchedule.sharedHours = WorkHours(startMinute: 12 * 60, endMinute: 17 * 60)
        }
        workBoundary.isSchedulerRunning = true
        defer { workBoundary.stop() }
        workBoundary.pulse(now: noon.addingTimeInterval(-1), inputIdleSeconds: 0)
        guard workBoundary.engine.phase == .paused, workBoundary.engine.pauseReason == "Outside scheduled hours",
            workBoundary.fullWakeDate == noon
        else { return false }
        let afterWorkOpen = noon.addingTimeInterval(0.001)
        workBoundary.fullWakeDate = nil
        let workWakeDirect = workBoundary.computeFullWake(now: afterWorkOpen, idle: 0)
        guard let directWorkDate = workWakeDirect.date,
            directWorkDate.timeIntervalSince(afterWorkOpen) <= 0.1
        else { return false }
        workBoundary.fullWakeDate = noon
        workBoundary.rescheduleTimer(now: afterWorkOpen)
        guard workBoundary.pulseTimer != nil, workBoundary.wakeMode == .full,
            let workWake = workBoundary.scheduledWakeDate,
            workWake.timeIntervalSince(afterWorkOpen) <= 0.1
        else { return false }

        // Rescheduling right after a resume-delay boundary wakes immediately instead of dropping to 0 Hz.
        var meetingPaused = true
        let delayOrigin = noon
        let resumeDelay = adaptiveWorkflowModel(
            start: delayOrigin.addingTimeInterval(-1195),
            adaptivePauseReasonProvider: { meetingPaused ? "Meeting app audio" : nil },
            configure: {
                $0.idlePauseEnabled = false
                $0.adaptivePause.resumeDelaySeconds = 15
            })
        resumeDelay.isSchedulerRunning = true
        defer { resumeDelay.stop() }
        meetingPaused = false
        resumeDelay.pulse(now: delayOrigin, inputIdleSeconds: 0)
        meetingPaused = true
        resumeDelay.pulse(now: delayOrigin.addingTimeInterval(1), inputIdleSeconds: 0)
        meetingPaused = false
        resumeDelay.pulse(now: delayOrigin.addingTimeInterval(2), inputIdleSeconds: 0)
        let resumeAt = delayOrigin.addingTimeInterval(17)
        guard resumeDelay.engine.phase == .paused,
            resumeDelay.engine.pauseReason == "Resuming after automatic pause",
            resumeDelay.fullWakeDate == resumeAt
        else { return false }
        let afterResume = resumeAt.addingTimeInterval(0.001)
        resumeDelay.fullWakeDate = nil
        let directResume = resumeDelay.computeFullWake(now: afterResume, idle: 0)
        guard let directResumeDate = directResume.date,
            directResumeDate.timeIntervalSince(afterResume) <= 0.1
        else { return false }
        resumeDelay.fullWakeDate = resumeAt
        resumeDelay.rescheduleTimer(now: afterResume)
        guard resumeDelay.pulseTimer != nil, resumeDelay.wakeMode == .full,
            let scheduledResume = resumeDelay.scheduledWakeDate,
            scheduledResume.timeIntervalSince(afterResume) <= 0.1
        else { return false }

        // Preserves an already-due fullWakeDate across direct rescheduleTimer() even when computeFullWake returns nil.
        let overdueCheck = adaptiveWorkflowModel(
            start: delayOrigin,
            adaptivePauseReasonProvider: { "Meeting app audio" },
            configure: {
                $0.idlePauseEnabled = false
            })
        overdueCheck.isSchedulerRunning = true
        defer { overdueCheck.stop() }
        overdueCheck.pulse(now: delayOrigin, inputIdleSeconds: 0)
        guard overdueCheck.engine.phase == .paused, overdueCheck.pulseTimer == nil else { return false }
        overdueCheck.fullWakeDate = delayOrigin.addingTimeInterval(5)
        overdueCheck.rescheduleTimer(now: delayOrigin.addingTimeInterval(5.001))
        guard overdueCheck.pulseTimer != nil, overdueCheck.wakeMode == .full,
            let overdueWake = overdueCheck.scheduledWakeDate,
            overdueWake.timeIntervalSince(delayOrigin.addingTimeInterval(5.001)) <= 0.1
        else { return false }

        // Same-day handleClockOrCalendarChange() refreshes nextMidnight so fastCountdownTick stays active.
        var clockNow = noon
        let clockModel = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, adaptivePauseReasonProvider: { nil },
            nowProvider: { clockNow }, eagerBreakImage: false)
        clockModel.settings.pauseForMeetings = false
        clockModel.settings.pauseForVideo = false
        clockModel.settings.soundEnabled = false
        clockModel.settings.idlePauseEnabled = false
        clockModel.begin()
        defer { clockModel.stop() }
        clockNow = noon.addingTimeInterval(1)
        clockModel.handleClockOrCalendarChange()
        guard clockModel.nextMidnight > clockNow, clockModel.wakeMode == .fastCountdown else { return false }
        let anchorAfterClockChange = clockModel.lastPulseAt
        clockNow = noon.addingTimeInterval(2)
        clockModel.fastCountdownTick(now: clockNow)
        guard clockModel.lastPulseAt == anchorAfterClockChange, clockModel.wakeMode == .fastCountdown else {
            return false
        }

        // Both wellness reminders and their previews keep the focus countdown running.
        for preview in [false, true] {
            clockModel.showReminder(.custom(CustomWellnessReminder()), now: clockNow, preview: preview, duration: 4)
            let expiry = clockNow.addingTimeInterval(4)
            let initialSeconds = clockModel.engine.remainingSeconds
            for second in 1...3 {
                guard clockModel.wakeMode == .fastCountdown, clockModel.fullWakeDate == expiry,
                    let wake = clockModel.scheduledWakeDate,
                    abs(wake.timeIntervalSince(clockNow) - Double(second)) < 0.1
                else { return false }
                clockModel.fastCountdownTick(now: wake)
                guard clockModel.reminderText != nil, clockModel.engine.remainingSeconds == initialSeconds - second,
                    clockModel.timerStatus(at: wake).seconds == initialSeconds - second
                else { return false }
            }
            guard clockModel.wakeMode == .full, clockModel.scheduledWakeDate == expiry else { return false }
            clockNow = expiry
            clockModel.pulse(now: clockNow, inputIdleSeconds: 0)
            guard clockModel.reminderText == nil, clockModel.wakeMode == .fastCountdown else { return false }
        }

        // A paused rest cannot enter idle pause. A timed resume must still fire.
        clockModel.settings.idlePauseEnabled = true
        clockModel.startBreak(now: clockNow)
        clockModel.pause(minutes: nil, now: clockNow)
        clockNow = clockNow.addingTimeInterval(180)
        clockModel.pulse(now: clockNow, inputIdleSeconds: 180)
        guard clockModel.engine.hasActiveBreak, clockModel.engine.phase == .paused, clockModel.pulseTimer == nil
        else { return false }
        let resume = clockNow.addingTimeInterval(120)
        clockModel.pause(until: resume, now: clockNow)
        guard clockModel.computeFullWake(now: clockNow, idle: 180).date == resume else { return false }

        // Direct rescheduleTimer() preserves absolute blink, posture, and custom wellness deadlines across unflushed time.
        var wellnessNow = noon
        var wellnessUptime: TimeInterval = 20_000
        var customReminder = CustomWellnessReminder()
        customReminder.message = "Stretch shoulders"
        customReminder.intervalMinutes = 7
        customReminder.isEnabled = true
        let wellnessModel = AppModel(
            persists: false, inputIdleSecondsProvider: { 0 }, adaptivePauseReasonProvider: { nil },
            uptimeProvider: { wellnessUptime }, nowProvider: { wellnessNow }, eagerBreakImage: false)
        wellnessModel.settings.pauseForMeetings = false
        wellnessModel.settings.pauseForVideo = false
        wellnessModel.settings.soundEnabled = false
        wellnessModel.settings.idlePauseEnabled = false
        wellnessModel.settings.recordScreenTime = false
        wellnessModel.settings.blinkReminderEnabled = true
        wellnessModel.settings.blinkIntervalMinutes = 5
        wellnessModel.settings.postureReminderEnabled = true
        wellnessModel.settings.postureIntervalMinutes = 6
        wellnessModel.settings.customWellnessReminders = [customReminder]
        wellnessModel.begin()
        defer { wellnessModel.stop() }
        // Reschedule after four minutes without a full pulse.
        wellnessNow = noon.addingTimeInterval(240)
        wellnessUptime += 240
        wellnessModel.rescheduleTimer(now: wellnessNow)
        guard let blinkDue = wellnessModel.fullWakeDate,
            abs(blinkDue.timeIntervalSince(noon.addingTimeInterval(300))) < 0.05
        else { return false }
        // Disable blink to verify posture deadline stays at minute 6 (120s remaining).
        wellnessModel.settings.blinkReminderEnabled = false
        wellnessModel.blinkElapsed = 0
        wellnessModel.postureElapsed = 0
        wellnessModel.customWellnessElapsed = [:]
        wellnessModel.lastPulseAt = noon
        wellnessModel.lastPulseUptime = 20_000
        wellnessModel.rescheduleTimer(now: wellnessNow)
        guard let postureDue = wellnessModel.fullWakeDate,
            abs(postureDue.timeIntervalSince(noon.addingTimeInterval(360))) < 0.05
        else { return false }
        // Disable posture to verify custom wellness deadline stays at minute 7 (180s remaining).
        wellnessModel.settings.postureReminderEnabled = false
        wellnessModel.customWellnessElapsed = [:]
        wellnessModel.lastPulseAt = noon
        wellnessModel.lastPulseUptime = 20_000
        wellnessModel.rescheduleTimer(now: wellnessNow)
        guard let customDue = wellnessModel.fullWakeDate,
            abs(customDue.timeIntervalSince(noon.addingTimeInterval(420))) < 0.05
        else { return false }
        return true
    }

    private static func elapsedFlushAndScreenTimeSmokeCheck() -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Wink-elapsed-test-\(UUID().uuidString)")
        let suiteName = "org.wink.elapsed-test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return false }
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let calendar = Calendar.current
        guard let base = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) else { return false }
        var syntheticNow = base
        var syntheticUptime: TimeInterval = 10_000
        var syntheticIdle: TimeInterval = 0
        var adaptiveReason: String?

        let model = AppModel(
            defaults: defaults, persists: true, breakImageDirectory: directory,
            inputIdleSecondsProvider: { syntheticIdle },
            adaptivePauseReasonProvider: { adaptiveReason },
            uptimeProvider: { syntheticUptime },
            nowProvider: { syntheticNow },
            eagerBreakImage: false)
        var settings = AppSettings()
        settings.pauseForMeetings = false
        settings.pauseForVideo = false
        settings.soundEnabled = false
        settings.idlePauseEnabled = false
        settings.recordScreenTime = true
        settings.recordAppUsage = false
        settings.blinkReminderEnabled = true
        settings.blinkIntervalMinutes = 5
        settings.postureReminderEnabled = true
        settings.postureIntervalMinutes = 5
        settings.breakPresentation.holdUntilEnded = true
        model.settings = settings
        model.begin()
        defer { model.stop() }

        func todayScreenTime() -> Double {
            model.screenTime.log.day(containing: base, calendar: calendar).total
        }

        // Reset clean baseline on our synthetic clock with scheduler running.
        model.clearHistory()
        model.engine = BreakEngine(settings: model.settings, now: base)
        model.blinkElapsed = 0
        model.postureElapsed = 0
        model.resetElapsedAnchor(now: base)
        model.wasIdleBeyondScreenTime = false

        // 1. Pause -> Focus over 600s must NOT credit paused time or fire wellness reminders.
        model.pause(minutes: 10, now: base)
        guard model.engine.phase == .paused else { return false }
        syntheticNow = base.addingTimeInterval(600)
        syntheticUptime += 600
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard model.engine.phase == .focusing,
            abs(todayScreenTime()) < 0.01,
            model.blinkElapsed == 0, model.postureElapsed == 0, model.reminderText == nil
        else { return false }

        // 2. Focus -> Pause over 120s must preserve prior focused screen time and wellness elapsed.
        let t1 = base.addingTimeInterval(600)
        syntheticNow = t1.addingTimeInterval(120)
        syntheticUptime += 120
        adaptiveReason = "Meeting app audio"
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard model.engine.phase == .paused,
            abs(todayScreenTime() - 120) < 0.5,
            abs(model.blinkElapsed - 120) < 0.5,
            abs(model.postureElapsed - 120) < 0.5
        else { return false }
        // Staying paused for 100s then resuming must not credit those 100s.
        let t2 = t1.addingTimeInterval(120)
        syntheticNow = t2.addingTimeInterval(100)
        syntheticUptime += 100
        adaptiveReason = nil
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard model.engine.phase == .focusing,
            abs(todayScreenTime() - 120) < 0.5,
            abs(model.blinkElapsed - 120) < 0.5
        else { return false }

        // 3. HeldBreak -> Focus over 300s must NOT credit held break time.
        let t3 = t2.addingTimeInterval(100)
        model.startBreak(kind: .short, now: t3)
        syntheticNow = t3.addingTimeInterval(20)
        syntheticUptime += 20
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard model.engine.isHoldingCompletedBreak else { return false }
        let beforeHeldScreenTime = todayScreenTime()
        let beforeHeldPosture = model.postureElapsed
        syntheticNow = t3.addingTimeInterval(320)
        syntheticUptime += 300
        model.endHeldBreak(now: syntheticNow)
        guard model.engine.phase == .focusing,
            abs(todayScreenTime() - beforeHeldScreenTime) < 0.5,
            model.blinkElapsed == 0,
            abs(model.postureElapsed - beforeHeldPosture) < 0.5
        else { return false }

        // 4. Break preview flushes pre-preview elapsed and does NOT credit preview duration.
        syntheticNow = base.addingTimeInterval(1200)
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow.addingTimeInterval(-45))
        model.lastPulseAt = syntheticNow.addingTimeInterval(-45)
        model.lastPulseUptime = syntheticUptime - 45
        model.blinkElapsed = 0
        let beforePreviewTotal = todayScreenTime()
        model.previewBreak()
        guard model.isPreviewing,
            abs(model.blinkElapsed - 45) < 0.5,
            abs(todayScreenTime() - (beforePreviewTotal + 45)) < 0.5
        else { return false }
        let afterPreviewStartTotal = todayScreenTime()
        let afterPreviewStartBlink = model.blinkElapsed
        syntheticNow = syntheticNow.addingTimeInterval(180)
        syntheticUptime += 180
        model.closePreview(now: syntheticNow)
        guard !model.isPreviewing,
            abs(todayScreenTime() - afterPreviewStartTotal) < 0.5,
            abs(model.blinkElapsed - afterPreviewStartBlink) < 0.5
        else { return false }

        // Reminder preview flushes pre-preview elapsed before entering preview.
        let remStart = syntheticNow
        model.resetElapsedAnchor(now: remStart)
        let beforeRemPosture = model.postureElapsed
        syntheticNow = remStart.addingTimeInterval(30)
        syntheticUptime += 30
        model.showReminder(.blink, now: syntheticNow, preview: true)
        guard model.isReminderPreview, abs(model.postureElapsed - (beforeRemPosture + 30)) < 0.5 else { return false }
        syntheticNow = remStart.addingTimeInterval(31.5)
        model.dismissReminder(now: syntheticNow)

        // 5. Toggling wellness and recordScreenTime ON must not retroactively credit prior focus time.
        syntheticNow = base.addingTimeInterval(2000)
        model.settings.recordScreenTime = false
        model.settings.blinkReminderEnabled = false
        model.settings.postureReminderEnabled = false
        model.clearHistory()
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow.addingTimeInterval(-400))
        model.lastPulseAt = syntheticNow.addingTimeInterval(-400)
        model.lastPulseUptime = syntheticUptime - 400
        model.blinkElapsed = 0
        model.postureElapsed = 0
        var enabled = model.settings
        enabled.recordScreenTime = true
        enabled.blinkReminderEnabled = true
        enabled.blinkIntervalMinutes = 5
        model.settings = enabled
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard todayScreenTime() < 0.5, model.blinkElapsed < 0.5, model.reminderText == nil else { return false }

        // 6. With idle pausing disabled, countdown ticks detect returning input without crediting time away.
        model.settings.blinkReminderEnabled = false
        model.clearHistory()
        syntheticNow = base.addingTimeInterval(2400)
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow)
        model.resetElapsedAnchor(now: syntheticNow)
        model.wasIdleBeyondScreenTime = false
        syntheticIdle = 60
        syntheticNow = syntheticNow.addingTimeInterval(60)
        syntheticUptime += 60
        model.pulse(now: syntheticNow, inputIdleSeconds: syntheticIdle)
        guard abs(todayScreenTime() - 60) < 0.5 else { return false }
        // Check the exact boundary with samples at 60 and 120 seconds.
        syntheticIdle = 120
        syntheticNow = syntheticNow.addingTimeInterval(60)
        syntheticUptime += 60
        model.pulse(now: syntheticNow, inputIdleSeconds: 120)
        guard model.wasIdleBeyondScreenTime, model.wakeMode == .fastCountdown, model.pulseTimer != nil,
            abs(todayScreenTime() - 120) < 0.5
        else { return false }
        // Still idle. The countdown keeps ticking without crediting time.
        syntheticIdle = 180
        syntheticNow = syntheticNow.addingTimeInterval(60)
        syntheticUptime += 60
        model.fastCountdownTick(now: syntheticNow)
        guard model.wasIdleBeyondScreenTime, model.wakeMode == .fastCountdown, abs(todayScreenTime() - 120) < 0.5 else {
            return false
        }
        // Returning input restores the 60-second screen-time sample.
        syntheticIdle = 0
        syntheticNow = syntheticNow.addingTimeInterval(2)
        syntheticUptime += 2
        model.fastCountdownTick(now: syntheticNow)
        guard !model.wasIdleBeyondScreenTime, model.lastObservedIdle == 0, model.wakeMode == .fastCountdown,
            let screenWake = model.fullWakeDate, screenWake.timeIntervalSince(syntheticNow) <= 61,
            abs(todayScreenTime() - 120) < 0.5
        else { return false }
        syntheticNow = syntheticNow.addingTimeInterval(30)
        syntheticUptime += 30
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard abs(todayScreenTime() - 150) < 0.5 else { return false }

        // A late sample still credits only the interval before the cutoff.
        syntheticIdle = 119
        syntheticNow = syntheticNow.addingTimeInterval(119)
        syntheticUptime += 119
        model.pulse(now: syntheticNow, inputIdleSeconds: syntheticIdle)
        syntheticIdle = 125
        syntheticNow = syntheticNow.addingTimeInterval(6)
        syntheticUptime += 6
        model.pulse(now: syntheticNow, inputIdleSeconds: syntheticIdle)
        guard model.wasIdleBeyondScreenTime, model.wakeMode == .fastCountdown,
            abs(todayScreenTime() - 270) < 0.5
        else { return false }
        syntheticIdle = 0
        syntheticNow = syntheticNow.addingTimeInterval(1)
        syntheticUptime += 1
        model.fastCountdownTick(now: syntheticNow)
        guard !model.wasIdleBeyondScreenTime, model.lastObservedIdle == 0, abs(todayScreenTime() - 270) < 0.5 else {
            return false
        }

        // Active app switch after returning from >= 120s idle with !idlePauseEnabled refreshes lastObservedIdle
        // so the 60s screen-time wake stays armed instead of going dark.
        syntheticIdle = 120
        syntheticNow = syntheticNow.addingTimeInterval(120)
        syntheticUptime += 120
        model.pulse(now: syntheticNow, inputIdleSeconds: 120)
        guard model.wasIdleBeyondScreenTime, model.lastObservedIdle == 120 else { return false }
        syntheticIdle = 0
        syntheticNow = syntheticNow.addingTimeInterval(10)
        syntheticUptime += 10
        model.activeApplicationChanged()
        guard !model.wasIdleBeyondScreenTime, model.lastObservedIdle == 0,
            let postSwitchWake = model.fullWakeDate, postSwitchWake.timeIntervalSince(syntheticNow) <= 61
        else { return false }

        // 7. Post-5-minute Long Break screen time is preserved on both natural completion and early skip.
        model.clearHistory()
        model.settings.breakPresentation.holdUntilEnded = false
        model.settings.longBreakDurationMinutes = 5
        syntheticNow = base.addingTimeInterval(3200)
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow)
        model.resetElapsedAnchor(now: syntheticNow)
        model.wasIdleBeyondScreenTime = false
        model.startBreak(kind: .long, now: syntheticNow)
        syntheticIdle = 150
        syntheticNow = syntheticNow.addingTimeInterval(150)
        syntheticUptime += 150
        model.pulse(now: syntheticNow, inputIdleSeconds: 150)
        guard model.engine.phase == .resting, !model.wasIdleBeyondScreenTime else { return false }
        // After natural completion while away, the countdown detects returning input.
        syntheticIdle = 300
        syntheticNow = syntheticNow.addingTimeInterval(150)
        syntheticUptime += 150
        model.pulse(now: syntheticNow, inputIdleSeconds: 300)
        guard model.engine.phase == .focusing, model.wasIdleBeyondScreenTime, model.wakeMode == .fastCountdown,
            abs(todayScreenTime()) < 0.01
        else { return false }
        syntheticIdle = 0
        syntheticNow = syntheticNow.addingTimeInterval(1.5)
        syntheticUptime += 1.5
        model.fastCountdownTick(now: syntheticNow)
        guard !model.wasIdleBeyondScreenTime, model.lastObservedIdle == 0, abs(todayScreenTime()) < 0.01 else {
            return false
        }
        syntheticNow = syntheticNow.addingTimeInterval(60)
        syntheticUptime += 60
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard abs(todayScreenTime() - 60) < 0.5 else { return false }
        // Early skip of a 5-min Long Break at 3 min (idle == 0): zero post-break seconds dropped.
        model.startBreak(kind: .long, now: syntheticNow)
        syntheticIdle = 180
        syntheticNow = syntheticNow.addingTimeInterval(180)
        syntheticUptime += 180
        model.pulse(now: syntheticNow, inputIdleSeconds: 180)
        syntheticIdle = 0
        model.skipBreak(now: syntheticNow)
        guard model.engine.phase == .focusing, !model.wasIdleBeyondScreenTime, model.lastObservedIdle == 0 else {
            return false
        }
        syntheticNow = syntheticNow.addingTimeInterval(60)
        syntheticUptime += 60
        model.pulse(now: syntheticNow, inputIdleSeconds: 0)
        guard abs(todayScreenTime() - 120) < 0.5 else { return false }

        // 8. Switching to Activity ("insights") and stop() flush pending focused screen time.
        syntheticNow = base.addingTimeInterval(4200)
        model.clearHistory()
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow.addingTimeInterval(-40))
        model.lastPulseAt = syntheticNow.addingTimeInterval(-40)
        model.lastPulseUptime = syntheticUptime - 40
        model.selectedPage = "general"
        model.selectedPage = "insights"
        guard abs(todayScreenTime() - 40) < 0.5 else { return false }
        syntheticNow = syntheticNow.addingTimeInterval(25)
        syntheticUptime += 25
        model.stop()
        guard abs(todayScreenTime() - 65) < 0.5 else { return false }

        // Clearing with unsampled time must survive an immediate quit without resetting wellness.
        model.settings.postureReminderEnabled = true
        model.begin()
        let beforeClear = model.postureElapsed
        syntheticNow = syntheticNow.addingTimeInterval(30)
        syntheticUptime += 30
        model.clearHistory()
        model.stop()
        guard model.screenTime.log.isEmpty, ScreenTimeTracker(directory: directory).log.isEmpty,
            abs(model.postureElapsed - beforeClear - 30) < 0.01
        else { return false }

        // 9. Per-app attribution credits outgoing appOverride and avoids falling back to incoming app when omitted.
        let appRevBefore = model.screenTime.revision
        model.sampleScreenTime(
            now: base.addingTimeInterval(4300), elapsed: 15, tracking: true, perApp: true, browser: nil,
            calendar: calendar, appOverride: ("org.example.Outgoing", "Outgoing"))
        guard model.screenTime.revision > appRevBefore,
            let outgoing = model.screenTime.log.day(containing: base, calendar: calendar)
                .applications["org.example.Outgoing"],
            abs(outgoing.seconds - 15) < 0.01
        else { return false }
        model.settings.recordAppUsage = true
        let appsBeforeNoApp = model.screenTime.log.day(containing: base, calendar: calendar).applications.count
        let totalBeforeNoApp = todayScreenTime()
        model.lastPulseAt = base.addingTimeInterval(4300)
        model.lastPulseUptime = syntheticUptime
        syntheticUptime += 2
        model.flushPreTransitionElapsed(
            now: base.addingTimeInterval(4302), idle: 0, appOverride: nil, attributeToCurrentApp: false)
        guard abs(todayScreenTime() - (totalBeforeNoApp + 2)) < 0.1,
            model.screenTime.log.day(containing: base, calendar: calendar).applications.count == appsBeforeNoApp
        else { return false }

        // 10. Monotonic settingsRevision increments even when normalization clamps back to same value.
        model.settings.breakIntervalMinutes = 180
        let revisionBeforeClamp = model.settingsRevision
        model.settings.breakIntervalMinutes = 999
        guard model.settings.breakIntervalMinutes == 180, model.settingsRevision > revisionBeforeClamp else {
            return false
        }

        // 11. Late sample straddling 120s idle cutoff still attributes website using actual now.
        let domainNow = base.addingTimeInterval(4350)
        let browserFiles = BrowserBridgeFiles(dataDirectory: directory)
        model.settings.browser.tracksDomains = true
        syntheticNow = domainNow.addingTimeInterval(-10)
        syntheticIdle = 115
        model.clearHistory()
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow)
        model.begin()
        let report = browserFiles.report(for: .chrome, connection: UUID())
        guard (try? browserFiles.prepare()) != nil,
            (try? BrowserBridgeFiles.write(
                BrowserDomainReport(date: domainNow, hostname: "example.com", changedAt: syntheticNow),
                at: report)) != nil,
            (try? FileManager.default.setAttributes([.modificationDate: domainNow], ofItemAtPath: report.path)) != nil
        else { return false }
        syntheticNow = domainNow
        syntheticIdle = 125
        syntheticUptime += 10
        model.flushPreTransitionElapsed(
            now: domainNow, idle: 125,
            appOverride: (SupportedBrowser.chrome.bundleIdentifier, "Google Chrome"))
        model.stop()
        let websiteSeconds = model.screenTime.log.day(containing: domainNow, calendar: calendar).websites["example.com"]
        guard model.wasIdleBeyondScreenTime, abs((websiteSeconds ?? 0) - 5) < 0.01 else { return false }

        // Delayed idle sample (115-125s -> [t-10, t-5]) with tab opened at idle second 119 (t-6)
        // credits only 1s to the website while preserving 5s total and app screen time.
        syntheticNow = domainNow.addingTimeInterval(-10)
        syntheticIdle = 115
        model.clearHistory()
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow)
        model.begin()
        guard
            (try? BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: domainNow, hostname: "partial.example", changedAt: domainNow.addingTimeInterval(-6)),
                at: report)) != nil,
            (try? FileManager.default.setAttributes([.modificationDate: domainNow], ofItemAtPath: report.path)) != nil
        else { return false }
        syntheticNow = domainNow
        syntheticIdle = 125
        syntheticUptime += 10
        model.flushPreTransitionElapsed(
            now: domainNow, idle: 125,
            appOverride: (SupportedBrowser.chrome.bundleIdentifier, "Google Chrome"))
        model.stop()
        let partialDay = model.screenTime.log.day(containing: domainNow, calendar: calendar)
        guard abs(partialDay.total - 5) < 0.01,
            abs((partialDay.applications[SupportedBrowser.chrome.bundleIdentifier]?.seconds ?? 0) - 5) < 0.01,
            abs((partialDay.websites["partial.example"] ?? 0) - 1) < 0.01
        else { return false }
        model.settings.browser.tracksDomains = false

        // 12. Slider edits persist immediately and leave the pending focus interval intact.
        syntheticNow = base.addingTimeInterval(4400)
        syntheticIdle = 0
        model.clearHistory()
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow)
        model.begin()
        let anchorBeforeSlider = model.lastPulseAt
        let screenTimeRevBeforeSlider = model.screenTime.revision
        let settingsRevBeforeSlider = model.settingsRevision
        syntheticNow = syntheticNow.addingTimeInterval(15)
        syntheticUptime += 15
        model.settings.breakImageBlurRadius = 25
        model.settings.breakSounds.volume = 0.75
        model.settings.wellnessPresentation.volume = 0.25
        let reloadedDefaults = AppModel(defaults: defaults, persists: true, breakImageDirectory: directory)
        guard model.lastPulseAt == anchorBeforeSlider,
            model.screenTime.revision == screenTimeRevBeforeSlider,
            model.settingsRevision > settingsRevBeforeSlider,
            reloadedDefaults.settings.breakImageBlurRadius == 25,
            reloadedDefaults.settings.breakSounds.volume == 0.75,
            reloadedDefaults.settings.wellnessPresentation.volume == 0.25
        else {
            model.stop()
            return false
        }
        model.stop()
        guard abs(todayScreenTime() - 15) < 0.01 else { return false }

        // Active slider drag coalesces persistence until drag ends or stop(), while updating settings live.
        model.begin()
        model.setSliderEditing(true)
        model.updateSlider(\.breakImageBlurRadius, to: 42)
        guard model.settings.breakImageBlurRadius == 42, model.hasPendingSliderPersistence else {
            model.stop()
            return false
        }
        model.setSliderEditing(false)
        let afterDragEnd = AppModel(defaults: defaults, persists: true, breakImageDirectory: directory)
        guard !model.hasPendingSliderPersistence, afterDragEnd.settings.breakImageBlurRadius == 42 else {
            model.stop()
            return false
        }
        model.setSliderEditing(true)
        model.updateSlider(\.breakSounds.volume, to: 0.4)
        model.stop()
        let afterStopFlush = AppModel(defaults: defaults, persists: true, breakImageDirectory: directory)
        guard !model.hasPendingSliderPersistence, afterStopFlush.settings.breakSounds.volume == 0.4 else {
            return false
        }
        // Non-finite wellness volume matches WellnessPresentationSettings.normalize() fallback (1.0),
        // and out-of-range slider clamps onto the current value do not bump settingsRevision.
        model.settings.wellnessPresentation.volume = .nan
        guard model.settings.wellnessPresentation.volume == 1.0 else { return false }
        model.updateSlider(\.breakImageBlurRadius, to: 80)
        let revAtMaxBlur = model.settingsRevision
        model.updateSlider(\.breakImageBlurRadius, to: 120)
        guard model.settings.breakImageBlurRadius == 80, model.settingsRevision == revAtMaxBlur else { return false }

        // A late wake after midnight must keep the eligible prefix on the previous day.
        let midnight = calendar.startOfDay(for: base)
        syntheticNow = midnight.addingTimeInterval(-10)
        syntheticIdle = 115
        model.clearHistory()
        model.engine = BreakEngine(settings: model.settings, now: syntheticNow)
        model.begin()
        syntheticNow = midnight.addingTimeInterval(5)
        syntheticIdle = 130
        syntheticUptime += 15
        model.stop()
        let yesterday = model.screenTime.log.day(containing: midnight.addingTimeInterval(-1), calendar: calendar)
        return abs(yesterday.total - 5) < 0.01 && todayScreenTime() == 0
    }
}
