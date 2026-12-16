import Foundation

public enum BreakKind: String, Codable, Equatable, Sendable {
    case short, long
}

public enum BreakSource: String, Codable, Equatable, Sendable {
    case custom, planned
}

public enum SessionPhase: Equatable, Sendable {
    case focusing, preparing, resting, paused
}

public struct BreakRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// The time this break ended.
    public var date: Date
    /// Active rest time, excluding time spent paused.
    public var durationSeconds: Int
    public var kind: BreakKind
    public var completed: Bool
    public var source: BreakSource?
    public var title: String?

    public init(
        id: UUID = UUID(), date: Date, durationSeconds: Int, kind: BreakKind, completed: Bool,
        source: BreakSource? = nil, title: String? = nil
    ) {
        self.id = id
        self.date = date
        self.durationSeconds = max(0, durationSeconds)
        self.kind = kind
        self.completed = completed
        self.source = source
        self.title = title
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, durationSeconds, kind, completed, source, title
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        let date = try values.decode(Date.self, forKey: .date)
        let durationSeconds = (try? values.decodeIfPresent(Int.self, forKey: .durationSeconds)) ?? 0
        let kind =
            (try? values.decodeIfPresent(String.self, forKey: .kind)).flatMap(BreakKind.init(rawValue:)) ?? .short
        let completed = (try? values.decodeIfPresent(Bool.self, forKey: .completed)) ?? false
        let source = (try? values.decodeIfPresent(String.self, forKey: .source)).flatMap(BreakSource.init(rawValue:))
        let title = try? values.decodeIfPresent(String.self, forKey: .title)
        self.init(
            id: id, date: date, durationSeconds: durationSeconds, kind: kind, completed: completed, source: source,
            title: title)
    }
}

public enum EngineEvent: Equatable, Sendable {
    case headsUp
    case breakStarted(BreakKind)
    case breakFinished(BreakRecord)
}

/// A deterministic timer state machine. The host supplies time and performs side effects.
/// Deadlines prevent a delayed timer callback from slowing the countdown. A newly
/// presented break always starts at `now`, so a late callback cannot consume unseen rest.
public struct BreakEngine: Sendable {
    public static let headsUpSeconds = 5

    public private(set) var settings: AppSettings
    public private(set) var phase: SessionPhase = .focusing
    public private(set) var currentBreakKind: BreakKind = .short
    public private(set) var currentBreakSource: BreakSource?
    public private(set) var currentBreakMessage: String?
    public private(set) var plannedBreak: PlannedBreakOccurrence?
    public private(set) var snoozedDurationSeconds: Int?
    public private(set) var completedBreaks = 0
    public private(set) var pauseReason: String?
    public private(set) var isStrictBreak = false

    private var deadline: Date
    private var observedTime: Date
    private var timerDuration: TimeInterval
    private var strictElapsedSeconds: TimeInterval = 0
    private var focusSnoozeSeconds: TimeInterval = 0
    private var shortBreaksSinceLong = 0
    private var suspendedPhase: SessionPhase?
    private var suspendedRemaining: TimeInterval?
    private var resumeAt: Date?

    public var remainingSeconds: Int { Int(ceil(remainingInterval)) }
    public var countdownDeadline: Date? {
        phase != .paused && remainingInterval > 0 ? deadline : nil
    }
    public var focusDeadline: Date? {
        phase == .focusing || phase == .preparing ? deadline : nil
    }
    public var hasPendingAutomaticBreak: Bool { effectivePhase == .preparing }
    public var hasActiveBreak: Bool { effectivePhase == .resting }
    public var nextBreakDurationSeconds: Int {
        if let snoozedDurationSeconds { return snoozedDurationSeconds }
        if let plannedBreak { return plannedBreak.plan.durationMinutes * 60 }
        return currentBreakKind == .long ? settings.longBreakDurationMinutes * 60 : settings.breakDurationSeconds
    }
    public var isHoldingCompletedBreak: Bool {
        hasActiveBreak && !isStrictBreak && remainingInterval == 0 && settings.breakPresentation.holdUntilEnded
    }

    /// Elapsed fraction of the current focus or rest timer.
    public var progress: Double {
        guard timerDuration > 0 else { return 1 }
        return min(1, max(0, 1 - remainingInterval / timerDuration))
    }

    private var remainingInterval: TimeInterval {
        if isStrictBreak {
            return max(0, timerDuration - strictElapsedSeconds)
        }
        let remaining = suspendedRemaining ?? deadline.timeIntervalSince(observedTime)
        return min(timerDuration, max(0, remaining))
    }

    private var effectivePhase: SessionPhase { suspendedPhase ?? phase }

    public init(settings: AppSettings = AppSettings(), now: Date = Date()) {
        var normalized = settings
        normalized.normalize()
        self.settings = normalized
        self.observedTime = now
        self.timerDuration = TimeInterval(normalized.breakIntervalMinutes * 60)
        self.deadline = now.addingTimeInterval(timerDuration)
    }

    public mutating func tick(
        now: Date, allowAutomaticBreak: Bool = true, deferRegularBreak: Bool = false,
        strictElapsed: TimeInterval? = nil
    ) -> [EngineEvent] {
        observe(now: now, strictElapsed: strictElapsed)
        if phase == .paused {
            guard let resumeAt, now >= resumeAt else { return [] }
            // Resume at the promised deadline even if this callback arrives late.
            restorePausedTimer(at: resumeAt)
            observedTime = now
        }
        switch phase {
        case .focusing, .preparing:
            if deferRegularBreak, plannedBreak == nil, snoozedDurationSeconds == nil {
                phase = .focusing
                return []
            }
            if remainingInterval <= TimeInterval(Self.headsUpSeconds), phase == .focusing {
                phase = .preparing
                // Even a late callback must give the user the full visible warning.
                timerDuration = max(timerDuration, TimeInterval(Self.headsUpSeconds))
                deadline = now.addingTimeInterval(TimeInterval(Self.headsUpSeconds))
                return [.headsUp]
            }
            if remainingInterval <= 0, allowAutomaticBreak {
                return startNextBreak(now: now)
            }
        case .resting:
            if remainingInterval <= 0, isStrictBreak || !settings.breakPresentation.holdUntilEnded {
                return finishBreak(now: now)
            }
        case .paused:
            break
        }
        return []
    }

    /// A warning hidden by a preview or a pause must be visible for its full duration.
    public mutating func restartWarning(now: Date) {
        guard hasPendingAutomaticBreak else { return }
        observedTime = now
        let warning = TimeInterval(Self.headsUpSeconds)
        if phase == .paused {
            suspendedRemaining = warning
        } else {
            deadline = now.addingTimeInterval(warning)
        }
    }

    public mutating func updateSettings(_ settings: AppSettings, now: Date, strictElapsed: TimeInterval? = nil) {
        observe(now: now, strictElapsed: strictElapsed)
        var normalized = settings
        normalized.normalize()
        let oldSettings = self.settings
        let elapsed = timerDuration - remainingInterval
        self.settings = normalized
        // A strict break retains its original deadline even if preferences change.
        guard !isStrictBreak else { return }

        var newDuration: TimeInterval?
        if effectivePhase == .resting, currentBreakSource == nil {
            if currentBreakKind == .short, oldSettings.breakDurationSeconds != normalized.breakDurationSeconds {
                newDuration = TimeInterval(normalized.breakDurationSeconds)
            } else if currentBreakKind == .long,
                oldSettings.longBreakDurationMinutes != normalized.longBreakDurationMinutes
            {
                newDuration = TimeInterval(normalized.longBreakDurationMinutes * 60)
            }
        } else if effectivePhase != .resting, plannedBreak == nil, snoozedDurationSeconds == nil {
            currentBreakKind = nextBreakKind
            if oldSettings.breakIntervalMinutes != normalized.breakIntervalMinutes {
                newDuration = TimeInterval(normalized.breakIntervalMinutes * 60) + focusSnoozeSeconds
            }
        }
        if let newDuration {
            // Preserve a live warning countdown, waiting focus deadline, and elapsed rest time when shortening a timer.
            let minimumDuration = effectivePhase == .preparing ? timerDuration : elapsed
            let adjustedDuration = max(newDuration, minimumDuration)
            if effectivePhase != .preparing || adjustedDuration != timerDuration {
                timerDuration = adjustedDuration
                let remaining = max(0, timerDuration - elapsed)
                if phase == .paused {
                    suspendedRemaining = remaining
                } else {
                    deadline = now.addingTimeInterval(remaining)
                }
                if effectivePhase == .preparing, remainingInterval > TimeInterval(Self.headsUpSeconds) {
                    // A longer interval can move an already announced break back into focus.
                    // Re-arm the heads-up so it is announced at the new deadline as well.
                    if phase == .paused { suspendedPhase = .focusing } else { phase = .focusing }
                }
            }
        }
    }

    public mutating func startBreak(now: Date, kind: BreakKind = .short) -> [EngineEvent] {
        guard !isStrictBreak else { return [] }
        // Repeated menu actions must not restart a break or create duplicate records.
        if effectivePhase == .resting {
            return phase == .paused ? resume(now: now) : tick(now: now)
        }
        return beginBreak(now: now, kind: kind)
    }

    public mutating func startNextBreak(now: Date) -> [EngineEvent] {
        if let duration = snoozedDurationSeconds {
            return beginBreak(
                now: now, kind: currentBreakKind, duration: TimeInterval(duration),
                source: currentBreakSource, message: currentBreakMessage, planned: plannedBreak)
        }
        if let plannedBreak, !hasActiveBreak { return startPlannedBreak(plannedBreak, now: now) }
        return startBreak(now: now, kind: nextBreakKind)
    }

    public mutating func startCustomBreak(durationSeconds: Int, message: String?, now: Date) -> [EngineEvent] {
        guard !hasActiveBreak else { return [] }
        return beginBreak(
            now: now, kind: .short, duration: TimeInterval(min(max(durationSeconds, 5), 7200)),
            source: .custom, message: message)
    }

    public mutating func startPlannedBreak(_ occurrence: PlannedBreakOccurrence, now: Date) -> [EngineEvent] {
        guard !hasActiveBreak else { return [] }
        return beginBreak(
            now: now, kind: .short, duration: TimeInterval(occurrence.plan.durationMinutes * 60),
            source: .planned, message: occurrence.plan.title, planned: occurrence)
    }

    public mutating func preparePlannedBreak(_ occurrence: PlannedBreakOccurrence, now: Date) -> [EngineEvent] {
        guard phase == .focusing || phase == .preparing, plannedBreak == nil, snoozedDurationSeconds == nil
        else { return [] }
        plannedBreak = occurrence
        currentBreakKind = .short
        phase = .preparing
        observedTime = now
        deadline = max(occurrence.date, now.addingTimeInterval(TimeInterval(Self.headsUpSeconds)))
        timerDuration = deadline.timeIntervalSince(now)
        return [.headsUp]
    }

    public mutating func restartCycle(now: Date) {
        guard phase == .focusing || phase == .preparing else { return }
        shortBreaksSinceLong = 0
        beginFocus(now: now)
    }

    public mutating func endHeldBreak(now: Date) -> [EngineEvent] {
        guard !isStrictBreak else { return [] }
        observe(now: now)
        guard isHoldingCompletedBreak else { return [] }
        return finishBreak(now: now)
    }

    public mutating func snooze(minutes: Int, now: Date) -> [EngineEvent] {
        snooze(seconds: min(max(minutes, 1), 180) * 60, now: now)
    }

    public mutating func snooze(
        seconds: Int, now: Date, upcomingPlan: PlannedBreakOccurrence? = nil
    ) -> [EngineEvent] {
        guard !isStrictBreak else { return [] }
        observe(now: now)
        let delay = TimeInterval(min(max(seconds, 1), 10_800))
        if effectivePhase == .resting {
            if isHoldingCompletedBreak { return [] }
            let record = makeRecord(now: now, completed: false)
            // Keep the original kind, title, source and full duration for the retry.
            snoozedDurationSeconds = Int(floor(max(0, timerDuration) + 1e-6))
            focusSnoozeSeconds = 0
            clearPause()
            phase = .focusing
            timerDuration = delay
            deadline = now.addingTimeInterval(delay)
            return [.breakFinished(record)]
        }
        if let upcomingPlan, plannedBreak == nil, snoozedDurationSeconds == nil {
            // The menu can show a calendar occurrence before its warning begins.
            plannedBreak = upcomingPlan
            currentBreakKind = .short
            focusSnoozeSeconds = 0
            timerDuration = max(0, upcomingPlan.date.timeIntervalSince(now))
            if phase == .paused { suspendedRemaining = timerDuration } else { deadline = upcomingPlan.date }
        }
        // During focus, "delay five minutes" means adding time to the current
        // schedule. Retain elapsed focus time in the progress denominator.
        let extendedRemaining = remainingInterval + delay
        timerDuration += delay
        if plannedBreak == nil && snoozedDurationSeconds == nil {
            focusSnoozeSeconds += delay
        }
        if phase == .paused {
            suspendedRemaining = extendedRemaining
            suspendedPhase = .focusing
        } else {
            phase = .focusing
            deadline = now.addingTimeInterval(extendedRemaining)
        }
        return []
    }

    public mutating func skipBreak(now: Date) -> [EngineEvent] {
        guard !isStrictBreak else { return [] }
        observe(now: now)
        if isHoldingCompletedBreak { return finishBreak(now: now) }
        let events: [EngineEvent] =
            effectivePhase == .resting
            ? [.breakFinished(makeRecord(now: now, completed: false))] : []
        beginFocus(now: now)
        return events
    }

    public mutating func pause(now: Date, reason: String = "Paused", until: Date? = nil) -> [EngineEvent] {
        guard !isStrictBreak else { return [] }
        observe(now: now)
        if phase != .paused {
            suspendedRemaining = remainingInterval
            suspendedPhase = phase
            phase = .paused
        }
        pauseReason = reason
        resumeAt = until.map { max(now, $0) }
        return []
    }

    public mutating func resume(
        now: Date, reset: Bool = false, allowAutomaticBreak: Bool = true, deferRegularBreak: Bool = false
    ) -> [EngineEvent] {
        guard !isStrictBreak else { return [] }
        observe(now: now)
        guard phase == .paused else { return [] }
        if reset {
            if isHoldingCompletedBreak { return finishBreak(now: now) }
            let events: [EngineEvent] =
                effectivePhase == .resting
                ? [.breakFinished(makeRecord(now: now, completed: false))] : []
            beginFocus(now: now)
            return events
        }
        restorePausedTimer(at: now)
        return tick(now: now, allowAutomaticBreak: allowAutomaticBreak, deferRegularBreak: deferRegularBreak)
    }

    private var nextBreakKind: BreakKind {
        settings.longBreakEnabled && shortBreaksSinceLong >= settings.longBreakEvery ? .long : .short
    }

    private mutating func beginBreak(
        now: Date, kind: BreakKind, duration: TimeInterval? = nil, source: BreakSource? = nil, message: String? = nil,
        planned: PlannedBreakOccurrence? = nil
    ) -> [EngineEvent] {
        clearPause()
        phase = .resting
        isStrictBreak = settings.breakPresentation.strictLockoutEnabled
        strictElapsedSeconds = 0
        currentBreakKind = kind
        currentBreakSource = source
        currentBreakMessage = message.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)) }
        plannedBreak = planned
        snoozedDurationSeconds = nil
        focusSnoozeSeconds = 0
        observedTime = now
        timerDuration =
            duration
            ?? TimeInterval(
                kind == .short ? settings.breakDurationSeconds : settings.longBreakDurationMinutes * 60)
        deadline = now.addingTimeInterval(timerDuration)
        return [.breakStarted(kind)]
    }

    private mutating func beginFocus(now: Date) {
        clearPause()
        phase = .focusing
        isStrictBreak = false
        strictElapsedSeconds = 0
        currentBreakKind = nextBreakKind
        currentBreakSource = nil
        currentBreakMessage = nil
        plannedBreak = nil
        snoozedDurationSeconds = nil
        focusSnoozeSeconds = 0
        observedTime = now
        timerDuration = TimeInterval(settings.breakIntervalMinutes * 60)
        deadline = now.addingTimeInterval(timerDuration)
    }

    private mutating func finishBreak(now: Date) -> [EngineEvent] {
        let record = makeRecord(now: now, completed: true)
        completedBreaks += 1
        if currentBreakSource == nil {
            if currentBreakKind == .short { shortBreaksSinceLong += 1 } else { shortBreaksSinceLong = 0 }
        }
        beginFocus(now: now)
        return [.breakFinished(record)]
    }

    private mutating func restorePausedTimer(at now: Date) {
        phase = suspendedPhase ?? .focusing
        deadline = now.addingTimeInterval(suspendedRemaining ?? timerDuration)
        clearPause()
        observedTime = now
    }

    private mutating func observe(now: Date, strictElapsed: TimeInterval? = nil) {
        if phase != .paused && !isStrictBreak && now < observedTime {
            // Rebase active non-strict deadlines on backward wall-clock steps so focus timers,
            // five-second warnings, and breaks neither freeze nor inflate.
            let previousRemaining = remainingInterval
            observedTime = now
            if deadline > now {
                deadline = now.addingTimeInterval(previousRemaining)
            }
            return
        }
        observedTime = now
        guard phase == .resting && isStrictBreak else { return }
        let wallRemaining = deadline.timeIntervalSince(now)
        if let strictElapsed, strictElapsed.isFinite, strictElapsed >= 0 {
            // Authoritative monotonic elapsed time overrides any inferred wall-clock estimate.
            strictElapsedSeconds = strictElapsed
        } else {
            strictElapsedSeconds = max(strictElapsedSeconds, timerDuration - wallRemaining)
        }
        let remaining = max(0, timerDuration - strictElapsedSeconds)
        if abs(wallRemaining - remaining) >= 1 || (remaining > 0 && wallRemaining <= 0) {
            deadline = now.addingTimeInterval(remaining)
        }
    }

    private mutating func clearPause() {
        suspendedPhase = nil
        suspendedRemaining = nil
        pauseReason = nil
        resumeAt = nil
    }

    private func makeRecord(now: Date, completed: Bool) -> BreakRecord {
        BreakRecord(
            date: now,
            durationSeconds: Int(
                floor(max(0, completed ? timerDuration : timerDuration - remainingInterval) + 1e-6)),
            kind: currentBreakKind,
            completed: completed,
            source: currentBreakSource,
            title: currentBreakMessage.flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}
