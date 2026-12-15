import AppIntents

public struct FocusPauseIntent: SetFocusFilterIntent {
    public static let title: LocalizedStringResource = "OpenAway Breaks"
    public static let description = IntentDescription("Set whether OpenAway runs during this Focus.")

    @Parameter(title: "Pause breaks", default: false) public var pauseBreaks: Bool
    @Parameter(title: "Enable breaks", default: false) public var enableBreaks: Bool

    public var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource =
            if pauseBreaks {
                "Pause breaks during this Focus"
            } else if enableBreaks {
                "Allow breaks during this Focus"
            } else {
                "Use default break behavior"
            }
        return DisplayRepresentation(title: "OpenAway Breaks", subtitle: subtitle)
    }

    @MainActor static var onChange: (() -> Void)?
    @MainActor private(set) static var pausesCurrentFocus = false
    @MainActor private(set) static var enablesCurrentFocus = false
    @MainActor private static var revision = 0

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        Self.revision += 1
        Self.pausesCurrentFocus = pauseBreaks
        Self.enablesCurrentFocus = enableBreaks
        Self.onChange?()
        return .result()
    }

    @MainActor
    static func reloadCurrent() async {
        let previousRevision = revision
        let currentFilter = try? await current
        guard revision == previousRevision else { return }
        pausesCurrentFocus = currentFilter?.pauseBreaks ?? false
        enablesCurrentFocus = currentFilter?.enableBreaks ?? false
    }

    static var isPackaged: Bool {
        guard let resources = Bundle.main.resourceURL else { return false }
        return FileManager.default.fileExists(
            atPath: resources.appendingPathComponent("Metadata.appintents/extract.actionsdata").path)
    }
}
