import AppIntents

public struct ReportOpenAwayRecordingIntent: AppIntent {
    public static let title: LocalizedStringResource = "Report a Recording Session to OpenAway"
    public static let description = IntentDescription(
        "Keep OpenAway quiet during a recording. Use the same session name when you finish.")

    @Parameter(title: "Recording Is Active") public var active: Bool
    @Parameter(title: "Session Name") public var sessionName: String
    @Dependency private var model: AppModel

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Set OpenAway recording session \(\.$sessionName) active to \(\.$active)")
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        try model.reportRecordingSession(sessionName, active: active)
        return .result()
    }
}
