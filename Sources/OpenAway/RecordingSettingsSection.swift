import SwiftUI

struct RecordingSettingsSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section {
            Toggle(
                "Recording Mode",
                isOn: Binding(
                    get: { model.recordingAwareness.manualModeEnabled },
                    set: { model.setManualRecordingMode($0) }))
            Toggle("Pause while a display is mirrored", isOn: $model.settings.adaptivePause.pauseForDisplayMirroring)
            if model.recordingAwareness.hasReportedSessions {
                LabeledContent("Reported recording sessions", value: "Active")
                Button("Clear Reported Sessions") { model.clearReportedRecordingSessions() }
            }
        } header: {
            Text("Recording and mirroring")
        } footer: {
            Text("Turn on Recording Mode to silence reminders while you record or share your screen.")
        }
    }
}
