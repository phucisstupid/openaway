import Foundation
import OpenAwayCore

struct TimerStatus {
    let title: String
    let symbol: String
    var seconds: Int?
    var detail: String?
    var scheduledDate: Date?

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
    let time = max(0, seconds)
    if time >= 3600 { return String(format: "%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60) }
    return String(format: "%d:%02d", time / 60, time % 60)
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
        guard let plan = nextPlannedBreak(now: Date(), calendar: .current) else { return nil }
        return "Start Planned Break (\(plan.plan.durationMinutes) min)"
    }

    func pause(for option: PauseOption) {
        switch option {
        case .tomorrow:
            guard let tomorrow = Calendar.current.dateInterval(of: .day, for: Date())?.end else { return }
            pause(until: tomorrow)
        case .untilResumed:
            pause(until: nil)
        case .fiveMinutes, .fifteenMinutes, .oneHour:
            pause(minutes: option.rawValue)
        }
    }

    func timerStatus(at now: Date = Date()) -> TimerStatus {
        // A plan can take priority over the focus deadline. After the warning,
        // the engine owns its countdown, including any snooze.
        let scheduled =
            engine.phase == .focusing && engine.plannedBreak == nil
            ? nextPlannedBreak(now: now, calendar: .current) : nil
        if isPreviewing {
            return TimerStatus(title: "Break preview", symbol: "eye", scheduledDate: scheduled?.date)
        }
        if engine.isHoldingCompletedBreak { return TimerStatus(title: "Break complete", symbol: "checkmark.circle") }
        if isStopped && !engine.hasActiveBreak {
            return TimerStatus(title: "Reminders are off", symbol: "eye.slash")
        }

        let seconds = engine.remainingSeconds
        switch engine.phase {
        case .paused:
            return TimerStatus(
                title: engine.pauseReason ?? "Paused", symbol: "pause.circle",
                detail: seconds > 0 ? "\(spokenDuration(seconds)) left on the timer" : nil)
        case .resting:
            return TimerStatus(
                title: engine.isStrictBreak ? "Strict break ends" : "Break ends",
                symbol: engine.isStrictBreak ? "lock" : "eye.fill", seconds: seconds)
        case .preparing where seconds == 0:
            return TimerStatus(
                title: "Waiting for a pause", symbol: "hourglass", detail: "Starts after 3 seconds of inactivity.")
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
            let remaining = scheduled.map { max(0, Int(ceil($0.date.timeIntervalSince(now)))) } ?? seconds
            let deadline = scheduled?.date ?? engine.countdownDeadline
            let time = deadline.map { " at \($0.formatted(.dateTime.hour().minute()))" } ?? ""
            return TimerStatus(
                title: title, symbol: symbol, seconds: remaining,
                detail: "\(spokenDuration(duration))\(time)", scheduledDate: scheduled?.date)
        }
    }
}
