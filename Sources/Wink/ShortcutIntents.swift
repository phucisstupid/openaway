import AppIntents
import WinkCore

@MainActor
func registerShortcutDependencies(_ model: AppModel) {
    AppDependencyManager.shared.add(dependency: model)
}

public enum WinkTimerAction: String, AppEnum {
    case start, stop, pause, resume, snooze, skip, restart

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Timer Action"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .start: "Start reminders", .stop: "Stop reminders", .pause: "Pause", .resume: "Resume",
        .snooze: "Delay next break", .skip: "Skip upcoming break", .restart: "Restart timer",
    ]
}

public struct ControlWinkIntent: AppIntent {
    public static let title: LocalizedStringResource = "Control Wink Timer"

    @Parameter(title: "Action") public var action: WinkTimerAction
    @Parameter(title: "Duration in seconds") public var seconds: Int?
    @Dependency private var model: AppModel

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("\(\.$action) in Wink") { \.$seconds }
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard !model.engine.isStrictBreak else { throw WinkIntentError("A strict break is in progress.") }
        switch action {
        case .start: model.setRemindersEnabled(true)
        case .stop: model.setRemindersEnabled(false)
        case .pause:
            if let seconds, !(1...86_400).contains(seconds) {
                throw WinkIntentError("Use a pause duration of 1 to 86400 seconds.")
            }
            guard !model.isStopped || model.engine.hasActiveBreak else {
                throw WinkIntentError("Reminders are turned off.")
            }
            model.pause(seconds: seconds)
        case .resume: model.resume()
        case .snooze:
            if let seconds, !(1...10_800).contains(seconds) {
                throw WinkIntentError("Use a delay of 1 to 10800 seconds.")
            }
            guard !model.isStopped, !model.isPreviewing, model.engine.phase != .paused || model.isManuallyPaused,
                model.canSnooze
            else {
                throw WinkIntentError("No break can be delayed right now.")
            }
            model.snooze(seconds: seconds ?? 300)
        case .skip:
            guard !model.isStopped, model.canSkipUpcomingBreak else {
                throw WinkIntentError("No upcoming break can be skipped.")
            }
            model.skipUpcomingBreak()
        case .restart:
            guard model.canRestartCycle, !model.isPreviewing else {
                throw WinkIntentError("The timer can’t be restarted right now.")
            }
            model.restartCycle()
        }
        return .result()
    }
}

public enum WinkBreakSelection: String, AppEnum {
    case next, short, long, custom

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Break Type"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .next: "Next scheduled type", .short: "Eye break", .long: "Long break", .custom: "Custom break",
    ]
}

public struct TakeWinkBreakIntent: AppIntent {
    public static let title: LocalizedStringResource = "Take a Wink Break"

    @Parameter(title: "Break type", default: .short) public var kind: WinkBreakSelection
    @Parameter(title: "Custom duration in seconds") public var seconds: Int?
    @Parameter(title: "Custom message") public var message: String?
    @Dependency private var model: AppModel

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Take \(\.$kind) with Wink") {
            \.$seconds
            \.$message
        }
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard !model.engine.isStrictBreak else { throw WinkIntentError("A strict break is in progress.") }
        if model.isQuietForRecording {
            throw WinkIntentError("Breaks are paused for recording or display mirroring.")
        }
        guard model.canStartCustomBreak else { throw WinkIntentError("A break is already in progress.") }
        switch kind {
        case .next: model.startNextBreak()
        case .short: model.startBreak(kind: .short)
        case .long: model.startBreak(kind: .long)
        case .custom:
            guard let seconds else { throw WinkIntentError("Choose a duration for the custom break.") }
            guard (5...7200).contains(seconds) else {
                throw WinkIntentError("Use a break duration of 5 to 7200 seconds.")
            }
            model.startCustomBreak(durationSeconds: seconds, message: message)
        }
        return .result()
    }
}

public struct SetWinkBreaksIntent: AppIntent {
    public static let title: LocalizedStringResource = "Set Wink Break Preferences"

    @Parameter(title: "Focus interval in minutes") public var focusMinutes: Int?
    @Parameter(title: "Eye break duration in seconds") public var breakSeconds: Int?
    @Parameter(title: "Long break duration in minutes") public var longMinutes: Int?
    @Parameter(title: "Eye breaks before a long break") public var cadence: Int?
    @Parameter(title: "Long breaks enabled") public var longBreaks: Bool?
    @Dependency private var model: AppModel

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        if let focusMinutes, !(1...180).contains(focusMinutes) {
            throw WinkIntentError("Use a focus interval of 1 to 180 minutes.")
        }
        if let breakSeconds, !(5...600).contains(breakSeconds) {
            throw WinkIntentError("Use an eye break duration of 5 to 600 seconds.")
        }
        if let longMinutes, !(1...60).contains(longMinutes) {
            throw WinkIntentError("Use a long break duration of 1 to 60 minutes.")
        }
        if let cadence, !(1...12).contains(cadence) {
            throw WinkIntentError("Use a long-break cadence of 1 to 12 eye breaks.")
        }
        var settings = model.settings
        if let focusMinutes { settings.breakIntervalMinutes = focusMinutes }
        if let breakSeconds { settings.breakDurationSeconds = breakSeconds }
        if let longMinutes { settings.longBreakDurationMinutes = longMinutes }
        if let cadence { settings.longBreakEvery = cadence }
        if let longBreaks { settings.longBreakEnabled = longBreaks }
        model.settings = settings
        return .result()
    }
}

public struct GetWinkStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Wink Status"
    @Dependency private var model: AppModel

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: model.timerStatus().spokenSummary)
    }
}

public struct GetWinkActivityIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Wink Activity"

    @Parameter(title: "Date") public var date: Date?
    @Dependency private var model: AppModel

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let day = date ?? Date()
        let logged = model.screenTime.log.day(containing: day, calendar: .current)
        let completed = model.completedCount(on: day)
        let skipped = model.skippedCount(on: day)
        let value =
            "Focused screen time: \(timeString(Int(logged.total))) · Breaks taken: \(completed) · Ended early: \(skipped)"
        return .result(value: value)
    }
}

public struct WinkAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TakeWinkBreakIntent(),
            phrases: ["Take an eye break with \(.applicationName)", "Take a break with \(.applicationName)"],
            shortTitle: "Take an Eye Break", systemImageName: "leaf")
        AppShortcut(
            intent: GetWinkStatusIntent(), phrases: ["Get \(.applicationName) timer status"],
            shortTitle: "Timer Status", systemImageName: "timer")
        AppShortcut(
            intent: GetWinkActivityIntent(), phrases: ["Get activity from \(.applicationName)"],
            shortTitle: "Activity", systemImageName: "chart.bar")
    }
}

private struct WinkIntentError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
