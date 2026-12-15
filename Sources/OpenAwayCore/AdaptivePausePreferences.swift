import Foundation

public struct AdaptivePausePreferences: Codable, Equatable, Sendable {
    public var videoFrontmostOnly = false
    public var pauseForGames = false
    public var pauseForDisplayMirroring = false
    public var pauseForCalendar = false
    public var requiresFocusToRun = false
    public var acceptedCalendarEventsOnly = false
    public var selectedCalendarIDs: Set<String>?
    public var keepWellnessReminders = false
    public var resumeDelaySeconds = 0
    public var idleResetThresholdMinutes = 0
    public var fullscreenOnlyBundleIDs: Set<String> = []

    public init() {}

    mutating func normalize(excludedBundleIDs: [String]) {
        resumeDelaySeconds = min(max(resumeDelaySeconds, 0), 300)
        idleResetThresholdMinutes = min(max(idleResetThresholdMinutes, 0), 180)
        fullscreenOnlyBundleIDs.formIntersection(excludedBundleIDs)
    }

    private enum CodingKeys: String, CodingKey {
        case videoFrontmostOnly, pauseForGames, pauseForDisplayMirroring
        case pauseForCalendar, acceptedCalendarEventsOnly, selectedCalendarIDs
        case keepWellnessReminders, resumeDelaySeconds, fullscreenOnlyBundleIDs
        case idleResetThresholdMinutes, requiresFocusToRun
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        videoFrontmostOnly = (try? values.decodeIfPresent(Bool.self, forKey: .videoFrontmostOnly)) ?? videoFrontmostOnly
        pauseForGames = (try? values.decodeIfPresent(Bool.self, forKey: .pauseForGames)) ?? pauseForGames
        pauseForDisplayMirroring =
            (try? values.decodeIfPresent(Bool.self, forKey: .pauseForDisplayMirroring)) ?? pauseForDisplayMirroring
        pauseForCalendar = (try? values.decodeIfPresent(Bool.self, forKey: .pauseForCalendar)) ?? pauseForCalendar
        requiresFocusToRun = (try? values.decodeIfPresent(Bool.self, forKey: .requiresFocusToRun)) ?? requiresFocusToRun
        acceptedCalendarEventsOnly =
            (try? values.decodeIfPresent(Bool.self, forKey: .acceptedCalendarEventsOnly)) ?? acceptedCalendarEventsOnly
        selectedCalendarIDs =
            (try? values.decodeIfPresent(LossyArray<String>.self, forKey: .selectedCalendarIDs)).map {
                Set($0.elements)
            }
        keepWellnessReminders =
            (try? values.decodeIfPresent(Bool.self, forKey: .keepWellnessReminders)) ?? keepWellnessReminders
        resumeDelaySeconds = (try? values.decodeIfPresent(Int.self, forKey: .resumeDelaySeconds)) ?? resumeDelaySeconds
        idleResetThresholdMinutes =
            (try? values.decodeIfPresent(Int.self, forKey: .idleResetThresholdMinutes)) ?? idleResetThresholdMinutes
        fullscreenOnlyBundleIDs =
            (try? values.decodeIfPresent(LossyArray<String>.self, forKey: .fullscreenOnlyBundleIDs)).map {
                Set($0.elements)
            } ?? fullscreenOnlyBundleIDs
        resumeDelaySeconds = min(max(resumeDelaySeconds, 0), 300)
        idleResetThresholdMinutes = min(max(idleResetThresholdMinutes, 0), 180)
    }
}
