import Foundation
import WinkCore

final class HourMinuteFormatterCache: @unchecked Sendable {
    static let shared = HourMinuteFormatterCache()

    private struct Key: Hashable {
        let minuteBucket: Int64
        let gmtOffset: Int
        let localeIdentifier: String
    }

    private let lock = NSLock()
    private var entries: [Key: String] = [:]

    func format(_ date: Date) -> String {
        let key = Key(
            minuteBucket: Int64(floor(date.timeIntervalSinceReferenceDate / 60)),
            gmtOffset: TimeZone.current.secondsFromGMT(for: date),
            localeIdentifier: Locale.current.identifier)
        if let cached = lock.withLock({ entries[key] }) {
            return cached
        }
        let formatted = date.formatted(.dateTime.hour().minute())
        lock.withLock {
            if entries.count >= 16 { entries.removeAll(keepingCapacity: true) }
            entries[key] = formatted
        }
        return formatted
    }

    func clear() {
        lock.withLock { entries.removeAll() }
    }
}

struct TimerStatus: Equatable {
    enum DetailSpec: Equatable {
        case none
        case text(String)
        case pausedRemaining(Int)
        case scheduled(duration: Int, at: Date?)
    }

    let title: String
    let symbol: String
    var seconds: Int?
    var scheduledDate: Date?
    private let detailSpec: DetailSpec

    init(
        title: String, symbol: String, seconds: Int? = nil, detail: DetailSpec = .none,
        scheduledDate: Date? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.seconds = seconds
        self.detailSpec = detail
        self.scheduledDate = scheduledDate
    }

    var detail: String? {
        switch detailSpec {
        case .none:
            return nil
        case .text(let value):
            return value
        case .pausedRemaining(let remaining):
            return "\(spokenDuration(remaining)) left on the timer"
        case .scheduled(let duration, let deadline):
            let time = deadline.map { " at \(HourMinuteFormatterCache.shared.format($0))" } ?? ""
            return "\(spokenDuration(duration))\(time)"
        }
    }

    var summary: String {
        guard let seconds else { return title }
        return "\(title) in \(timeString(seconds))"
    }

    var spokenSummary: String {
        guard let seconds else { return title }
        return "\(title) in \(spokenDuration(seconds))"
    }
}

func timeString(_ seconds: Int) -> String {
    let clamped = max(0, seconds)
    let hours = clamped / 3600
    let minutes = (clamped / 60) % 60
    let remainingSeconds = clamped % 60
    let secondText = remainingSeconds < 10 ? "0\(remainingSeconds)" : "\(remainingSeconds)"
    if hours > 0 {
        let minuteText = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        return "\(hours):\(minuteText):\(secondText)"
    }
    return "\(minutes):\(secondText)"
}

func spokenDuration(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
}

enum PauseOption: Int, CaseIterable {
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case oneHour = 60
    case tomorrow = -1
    case untilResumed = 0

    var title: String {
        switch self {
        case .fiveMinutes, .fifteenMinutes: "\(rawValue) Minutes"
        case .oneHour: "1 Hour"
        case .tomorrow: "Until Tomorrow"
        case .untilResumed: "Until I Resume"
        }
    }
}

extension AppModel {
    var eyeBreakSchedule: String {
        "\(spokenDuration(settings.breakDurationSeconds)) every \(spokenDuration(settings.breakIntervalMinutes * 60))"
    }

    var plannedBreakActionTitle: String? {
        guard let plan = nextPlannedBreak(now: Date(), calendar: currentCalendar) else { return nil }
        return "Start Planned Break (\(plan.plan.durationMinutes) min)"
    }

    func pause(for option: PauseOption) {
        switch option {
        case .tomorrow:
            guard let tomorrow = currentCalendar.dateInterval(of: .day, for: Date())?.end else { return }
            pause(until: tomorrow)
        case .untilResumed:
            pause(until: nil)
        case .fiveMinutes, .fifteenMinutes, .oneHour:
            pause(minutes: option.rawValue)
        }
    }

    func timerStatus(at now: Date = Date()) -> TimerStatus {
        // Use one snapshot of the published engine for this entire status update.
        let engine = self.engine
        // A plan can take priority over the focus deadline. After the warning,
        // the engine owns its countdown, including any snooze.
        let scheduled =
            engine.phase == .focusing && engine.plannedBreak == nil && !engine.settings.plannedBreaks.isEmpty
            ? nextPlannedBreak(now: now, calendar: currentCalendar) : nil
        if isPreviewing {
            return TimerStatus(title: "Break preview", symbol: "eye", scheduledDate: scheduled?.date)
        }
        if engine.isHoldingCompletedBreak { return TimerStatus(title: "Break complete", symbol: "checkmark.circle") }
        if isStopped && !engine.hasActiveBreak {
            return TimerStatus(title: "Reminders are off", symbol: "eye.slash")
        }

        let engineSeconds = max(0, engine.remainingSeconds)
        if engine.phase == .paused {
            return TimerStatus(
                title: engine.pauseReason ?? "Paused", symbol: "pause.circle",
                detail: engineSeconds > 0 ? .pausedRemaining(engineSeconds) : .none)
        }

        // Clamp live remaining seconds to the engine's interval so backward wall-clock jumps
        // cannot display a duration larger than the active focus or break interval.
        let liveRemaining: Int
        if isSchedulerRunning && !engine.isHoldingCompletedBreak && !engine.isStrictBreak,
            let deadline = engine.countdownDeadline
        {
            liveRemaining = min(engineSeconds, max(0, Int(ceil(deadline.timeIntervalSince(now)))))
        } else {
            liveRemaining = engineSeconds
        }

        switch engine.phase {
        case .paused:
            return TimerStatus(title: engine.pauseReason ?? "Paused", symbol: "pause.circle")
        case .resting:
            return TimerStatus(
                title: engine.isStrictBreak ? "Strict break ends" : "Break ends",
                symbol: engine.isStrictBreak ? "lock" : "eye.fill", seconds: liveRemaining)
        case .preparing where liveRemaining == 0:
            return TimerStatus(
                title: "Waiting for a pause", symbol: "hourglass",
                detail: .text("Starts after 3 seconds of inactivity."))
        case .focusing, .preparing:
            let title: String
            let symbol: String
            let duration = scheduled.map { $0.plan.durationMinutes * 60 } ?? engine.nextBreakDurationSeconds
            if engine.plannedBreak != nil || scheduled != nil {
                title = "Planned break"
                symbol = "calendar"
            } else if engine.currentBreakSource == .custom {
                title = "Custom break"
                symbol = "timer"
            } else if engine.currentBreakKind == .long {
                title = "Long break"
                symbol = "figure.walk"
            } else {
                title = "Eye break"
                symbol = "eye"
            }
            let remaining = scheduled.map { max(0, Int(ceil($0.date.timeIntervalSince(now)))) } ?? liveRemaining
            let deadline = scheduled?.date ?? engine.countdownDeadline
            return TimerStatus(
                title: title, symbol: symbol, seconds: remaining,
                detail: .scheduled(duration: duration, at: deadline), scheduledDate: scheduled?.date)
        }
    }
}
