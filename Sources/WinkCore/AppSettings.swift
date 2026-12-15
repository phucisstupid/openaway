import Foundation

private struct LossyBox<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: Decoder) {
        value = try? Element(from: decoder)
    }
}

public struct LossyArray<Element: Decodable>: Decodable {
    public let elements: [Element]

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        while !container.isAtEnd {
            if let item = try? container.decode(LossyBox<Element>.self), let value = item.value {
                decoded.append(value)
            }
        }
        elements = decoded
    }
}

public struct LossyDictionary<Value: Decodable>: Decodable {
    public let values: [String: Value]

    public init(from decoder: Decoder) throws {
        let raw = try [String: LossyBox<Value>](from: decoder)
        values = raw.compactMapValues(\.value)
    }
}

public struct LossyPairDictionary<Key: Hashable & Decodable, Value: Decodable>: Decodable {
    public let values: [Key: Value]

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Key: Value] = [:]
        while !container.isAtEnd {
            let keyBox = try? container.decode(LossyBox<Key>.self)
            guard !container.isAtEnd else { break }
            let valueBox = try? container.decode(LossyBox<Value>.self)
            if let key = keyBox?.value, let value = valueBox?.value {
                decoded[key] = value
            }
        }
        values = decoded
    }
}

/// All user preferences. Decoding older preferences preserves defaults for new keys.
public struct AppSettings: Codable, Equatable, Sendable {
    private static let defaultBreakMessage = "Look into the distance"

    public var breakIntervalMinutes = 20
    public var breakDurationSeconds = 20
    public var longBreakEnabled = false
    public var longBreakEvery = 4
    public var longBreakDurationMinutes = 5
    public var workSchedule = WorkSchedule()
    public var plannedBreaks: [PlannedBreak] = []
    public var snoozesPerBreak = 0
    public var snoozesPerDay = 0
    public var allowsAdvanceSkips = true
    public var advanceSkipsPerDay = 0
    public var idlePauseEnabled = true
    public var pauseForMeetings = true
    public var pauseForVideo = true
    public var adaptivePause = AdaptivePausePreferences()
    public var idleThresholdMinutes = 2
    public var resetAfterIdle = true
    public var soundEnabled = true
    public var breakSounds = BreakSoundSettings()
    public var blinkReminderEnabled = false
    public var blinkIntervalMinutes = 5
    public var postureReminderEnabled = false
    public var postureIntervalMinutes = 30
    public var wellnessPresentation = WellnessPresentationSettings()
    public var customWellnessReminders: [CustomWellnessReminder] = []
    public var showCountdownInMenuBar = true
    public var recordScreenTime = false
    public var recordAppUsage = false
    public var browser = BrowserPreferences()
    public var globalShortcuts: [String: ShortcutBinding] = [:]
    public var breakStartShortcut = ""
    public var breakEndShortcut = ""
    public var launchAtLogin = false
    public var appearance = "system"
    public var breakTheme = "blur"
    public var breakImagePath: String?
    public var breakImageName: String?
    public var breakImageBlurRadius = 0.0
    public var breakMessage = AppSettings.defaultBreakMessage
    public var breakPresentation = BreakPresentationSettings()
    public var excludedBundleIDs: [String] = []

    public init() {}

    public mutating func normalize() {
        browser.normalize()
        breakStartShortcut = String(breakStartShortcut.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        breakEndShortcut = String(breakEndShortcut.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        var acceptedShortcuts: [ShortcutBinding] = []
        globalShortcuts = ShortcutAction.allCases.reduce(into: [:]) { accepted, action in
            guard let binding = globalShortcuts[action.rawValue], binding.isValid,
                !acceptedShortcuts.contains(where: { $0.matches(binding) })
            else { return }
            accepted[action.rawValue] = binding
            acceptedShortcuts.append(binding)
        }
        breakIntervalMinutes = min(max(breakIntervalMinutes, 1), 180)
        breakDurationSeconds = min(max(breakDurationSeconds, 5), 600)
        longBreakEvery = min(max(longBreakEvery, 1), 12)
        longBreakDurationMinutes = min(max(longBreakDurationMinutes, 1), 60)
        workSchedule.normalize()
        var planIDs = Set<UUID>()
        plannedBreaks = plannedBreaks.compactMap { plan in
            var normalized = plan
            normalized.normalize()
            return planIDs.insert(plan.id).inserted ? normalized : nil
        }
        snoozesPerBreak = min(max(snoozesPerBreak, 0), 99)
        snoozesPerDay = min(max(snoozesPerDay, 0), 99)
        advanceSkipsPerDay = min(max(advanceSkipsPerDay, 0), 99)
        idleThresholdMinutes = min(max(idleThresholdMinutes, 1), 60)
        blinkIntervalMinutes = min(max(blinkIntervalMinutes, 1), 60)
        postureIntervalMinutes = min(max(postureIntervalMinutes, 1), 180)
        if !["system", "light", "dark"].contains(appearance) { appearance = "system" }
        if breakTheme == "wallpaper" { breakTheme = "blurImage" }
        if breakTheme == "picture" {
            breakTheme = "blurImage"
            breakImageBlurRadius = 0
        }
        if !["blur", "blurImage"].contains(breakTheme) { breakTheme = "blur" }
        breakImageBlurRadius = breakImageBlurRadius.isFinite ? min(max(breakImageBlurRadius, 0), 80) : 0
        breakMessage = String(breakMessage.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        if breakMessage.isEmpty { breakMessage = Self.defaultBreakMessage }
        breakPresentation.normalize()
        breakSounds.normalize()
        wellnessPresentation.normalize()
        var reminderIDs = Set<UUID>()
        customWellnessReminders = Array(
            customWellnessReminders.compactMap { reminder -> CustomWellnessReminder? in
                guard reminderIDs.insert(reminder.id).inserted else { return nil }
                var reminder = reminder
                reminder.normalize()
                return reminder
            }.prefix(CustomWellnessReminder.limit))
        var seen = Set<String>()
        excludedBundleIDs = excludedBundleIDs.compactMap { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && seen.insert(trimmed).inserted ? trimmed : nil
        }
        adaptivePause.normalize(excludedBundleIDs: excludedBundleIDs)
    }

    private enum CodingKeys: String, CodingKey {
        case breakIntervalMinutes, breakDurationSeconds, longBreakEnabled, longBreakEvery
        case workSchedule, plannedBreaks, snoozesPerBreak, snoozesPerDay, allowsAdvanceSkips, advanceSkipsPerDay
        case longBreakDurationMinutes, idlePauseEnabled, idleThresholdMinutes
        case pauseForMeetings, pauseForVideo, adaptivePause
        case resetAfterIdle, soundEnabled, blinkReminderEnabled, blinkIntervalMinutes
        case breakSounds, breakPresentation
        case customWellnessReminders, wellnessPresentation
        case postureReminderEnabled, postureIntervalMinutes, showCountdownInMenuBar
        case recordScreenTime, recordAppUsage
        case browser
        case globalShortcuts
        case breakStartShortcut, breakEndShortcut
        case launchAtLogin, appearance, breakTheme, breakImagePath, breakImageName, breakImageBlurRadius, breakMessage,
            excludedBundleIDs
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        breakIntervalMinutes =
            (try? values.decodeIfPresent(Int.self, forKey: .breakIntervalMinutes)) ?? breakIntervalMinutes
        breakDurationSeconds =
            (try? values.decodeIfPresent(Int.self, forKey: .breakDurationSeconds)) ?? breakDurationSeconds
        // Settings saved before this key existed used the original enabled default.
        longBreakEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .longBreakEnabled)) ?? true
        longBreakEvery = (try? values.decodeIfPresent(Int.self, forKey: .longBreakEvery)) ?? longBreakEvery
        longBreakDurationMinutes =
            (try? values.decodeIfPresent(Int.self, forKey: .longBreakDurationMinutes)) ?? longBreakDurationMinutes
        workSchedule = (try? values.decodeIfPresent(WorkSchedule.self, forKey: .workSchedule)) ?? workSchedule
        plannedBreaks =
            (try? values.decodeIfPresent(LossyArray<PlannedBreak>.self, forKey: .plannedBreaks))?.elements
            ?? plannedBreaks
        snoozesPerBreak = (try? values.decodeIfPresent(Int.self, forKey: .snoozesPerBreak)) ?? snoozesPerBreak
        snoozesPerDay = (try? values.decodeIfPresent(Int.self, forKey: .snoozesPerDay)) ?? snoozesPerDay
        allowsAdvanceSkips = (try? values.decodeIfPresent(Bool.self, forKey: .allowsAdvanceSkips)) ?? allowsAdvanceSkips
        advanceSkipsPerDay = (try? values.decodeIfPresent(Int.self, forKey: .advanceSkipsPerDay)) ?? advanceSkipsPerDay
        idlePauseEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .idlePauseEnabled)) ?? idlePauseEnabled
        pauseForMeetings = (try? values.decodeIfPresent(Bool.self, forKey: .pauseForMeetings)) ?? pauseForMeetings
        pauseForVideo = (try? values.decodeIfPresent(Bool.self, forKey: .pauseForVideo)) ?? pauseForVideo
        adaptivePause =
            (try? values.decodeIfPresent(AdaptivePausePreferences.self, forKey: .adaptivePause)) ?? adaptivePause
        idleThresholdMinutes =
            (try? values.decodeIfPresent(Int.self, forKey: .idleThresholdMinutes)) ?? idleThresholdMinutes
        resetAfterIdle = (try? values.decodeIfPresent(Bool.self, forKey: .resetAfterIdle)) ?? resetAfterIdle
        soundEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .soundEnabled)) ?? soundEnabled
        breakSounds = (try? values.decodeIfPresent(BreakSoundSettings.self, forKey: .breakSounds)) ?? breakSounds
        breakPresentation =
            (try? values.decodeIfPresent(BreakPresentationSettings.self, forKey: .breakPresentation))
            ?? breakPresentation
        blinkReminderEnabled =
            (try? values.decodeIfPresent(Bool.self, forKey: .blinkReminderEnabled)) ?? blinkReminderEnabled
        blinkIntervalMinutes =
            (try? values.decodeIfPresent(Int.self, forKey: .blinkIntervalMinutes)) ?? blinkIntervalMinutes
        postureReminderEnabled =
            (try? values.decodeIfPresent(Bool.self, forKey: .postureReminderEnabled)) ?? postureReminderEnabled
        postureIntervalMinutes =
            (try? values.decodeIfPresent(Int.self, forKey: .postureIntervalMinutes)) ?? postureIntervalMinutes
        wellnessPresentation =
            (try? values.decodeIfPresent(WellnessPresentationSettings.self, forKey: .wellnessPresentation))
            ?? wellnessPresentation
        customWellnessReminders =
            (try? values.decodeIfPresent(LossyArray<CustomWellnessReminder>.self, forKey: .customWellnessReminders))?
            .elements
            ?? customWellnessReminders
        showCountdownInMenuBar =
            (try? values.decodeIfPresent(Bool.self, forKey: .showCountdownInMenuBar)) ?? showCountdownInMenuBar
        recordScreenTime = (try? values.decodeIfPresent(Bool.self, forKey: .recordScreenTime)) ?? recordScreenTime
        recordAppUsage = (try? values.decodeIfPresent(Bool.self, forKey: .recordAppUsage)) ?? recordAppUsage
        browser = (try? values.decodeIfPresent(BrowserPreferences.self, forKey: .browser)) ?? BrowserPreferences()
        globalShortcuts =
            (try? values.decodeIfPresent(LossyDictionary<ShortcutBinding>.self, forKey: .globalShortcuts))?.values
            ?? [:]
        breakStartShortcut = (try? values.decodeIfPresent(String.self, forKey: .breakStartShortcut)) ?? ""
        breakEndShortcut = (try? values.decodeIfPresent(String.self, forKey: .breakEndShortcut)) ?? ""
        launchAtLogin = (try? values.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? launchAtLogin
        appearance = (try? values.decodeIfPresent(String.self, forKey: .appearance)) ?? appearance
        breakTheme = (try? values.decodeIfPresent(String.self, forKey: .breakTheme)) ?? breakTheme
        breakImagePath = try? values.decodeIfPresent(String.self, forKey: .breakImagePath)
        breakImageName = try? values.decodeIfPresent(String.self, forKey: .breakImageName)
        breakImageBlurRadius =
            (try? values.decodeIfPresent(Double.self, forKey: .breakImageBlurRadius)) ?? breakImageBlurRadius
        breakMessage = (try? values.decodeIfPresent(String.self, forKey: .breakMessage)) ?? breakMessage
        excludedBundleIDs =
            (try? values.decodeIfPresent(LossyArray<String>.self, forKey: .excludedBundleIDs))?.elements
            ?? excludedBundleIDs
        normalize()
        if breakMessage == Self.defaultBreakMessage || breakMessage == "Look up. Breathe out.",
            let legacy = try? values.nestedContainer(
                keyedBy: BreakPresentationSettings.LegacyTitleKey.self, forKey: .breakPresentation),
            let title = BreakPresentationSettings.legacyTitle(in: legacy, for: .short)
        {
            breakMessage = title
        }
    }
}
