import AppIntents

public struct FocusPauseIntent: SetFocusFilterIntent {
    public static let title: LocalizedStringResource = "Wink Breaks"
    public static let description = IntentDescription("Set whether Wink runs during this Focus.")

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
        return DisplayRepresentation(title: "Wink Breaks", subtitle: subtitle)
    }

    @MainActor static var onChange: (() -> Void)?
    @MainActor private(set) static var pausesCurrentFocus = false
    @MainActor private(set) static var enablesCurrentFocus = false
    @MainActor private static var revision = 0

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        Self.revision += 1
        let changed = Self.pausesCurrentFocus != pauseBreaks || Self.enablesCurrentFocus != enableBreaks
        Self.pausesCurrentFocus = pauseBreaks
        Self.enablesCurrentFocus = enableBreaks
        if changed {
            Self.onChange?()
        }
        return .result()
    }

    @discardableResult
    @MainActor
    static func reloadCurrent() async -> Bool {
        let previousRevision = revision
        let currentFilter = try? await current
        guard revision == previousRevision else { return false }
        let nextPauses = currentFilter?.pauseBreaks ?? false
        let nextEnables = currentFilter?.enableBreaks ?? false
        let changed = pausesCurrentFocus != nextPauses || enablesCurrentFocus != nextEnables
        if changed {
            pausesCurrentFocus = nextPauses
            enablesCurrentFocus = nextEnables
        }
        return changed
    }

    static let isPackaged: Bool = {
        guard let resources = Bundle.main.resourceURL else { return false }
        return FileManager.default.fileExists(
            atPath: resources.appendingPathComponent("Metadata.appintents/extract.actionsdata").path)
    }()
}
