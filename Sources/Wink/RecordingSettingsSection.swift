import SwiftUI

struct RecordingSettingsSection: View {
    private struct Slice: Equatable {
        let recordingAwareness: RecordingAwareness
        let pauseForDisplayMirroring: Bool

        @MainActor init(_ model: AppModel) {
            recordingAwareness = model.recordingAwareness
            pauseForDisplayMirroring = model.settings.adaptivePause.pauseForDisplayMirroring
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        Section {
            Toggle(
                "Recording Mode",
                isOn: Binding(
                    get: { model.recordingAwareness.manualModeEnabled },
                    set: { model.setManualRecordingMode($0) }))
            Toggle(
                "Pause while a display is mirrored",
                isOn: model.settingsBinding(\.adaptivePause.pauseForDisplayMirroring))
            let sessions = state.recordingAwareness.reportedSessionNames
            if !sessions.isEmpty {
                let summary =
                    sessions.count == 1
                    ? sessions[0] : "\(sessions.count) active (\(sessions.joined(separator: ", ")))"
                LabeledContent("Reported recording sessions") {
                    Text(summary)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.trailing)
                        .help(sessions.joined(separator: ", "))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Reported recording sessions")
                .accessibilityValue(
                    sessions.count == 1
                        ? sessions[0] : "\(sessions.count) active: \(sessions.joined(separator: ", "))")
                Button("Clear Reported Sessions") { model.clearReportedRecordingSessions() }
                    .accessibilityHint("Resumes reminders if no other pause applies.")
            }
        } header: {
            Text("Recording and mirroring")
        } footer: {
            Text("Turn on Recording Mode to silence reminders while you record or share your screen.")
        }
    }
}
