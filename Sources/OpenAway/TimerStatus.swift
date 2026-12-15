import Foundation
import OpenAwayCore

struct TimerStatus {
    let title: String
    let symbol: String
    var seconds: Int?
    var detail: String?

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

    func deadline(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .fiveMinutes, .fifteenMinutes, .oneHour: now.addingTimeInterval(TimeInterval(rawValue * 60))
        case .tomorrow: calendar.dateInterval(of: .day, for: now)?.end
        case .untilResumed: nil
        }
    }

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

    func timerStatus() -> TimerStatus {
        if isPreviewing { return TimerStatus(title: "Break preview", symbol: "eye") }
        let seconds = engine.remainingSeconds
        switch engine.phase {
        case .paused:
            return TimerStatus(
                title: engine.pauseReason ?? "Paused", symbol: "pause.circle",
                detail: seconds > 0 ? "\(spokenDuration(seconds)) left on the timer" : nil)
        case .resting:
            return TimerStatus(title: "Break ends", symbol: "eye.fill", seconds: seconds)
        case .preparing where seconds == 0:
            return TimerStatus(
                title: "Waiting for a pause", symbol: "hourglass", detail: "Starts after 3 seconds of inactivity.")
        case .focusing, .preparing:
            let long = engine.currentBreakKind == .long
            let duration = long ? settings.longBreakDurationMinutes * 60 : settings.breakDurationSeconds
            return TimerStatus(
                title: long ? "Long break" : "Eye break", symbol: long ? "figure.walk" : "eye",
                seconds: seconds, detail: spokenDuration(duration))
        }
    }
}
