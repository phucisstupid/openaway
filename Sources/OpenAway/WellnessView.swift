import OpenAwayCore
import SwiftUI

struct WellnessView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            WellnessReminderSection(
                title: "Blink reminder", symbol: "eye", intervalRange: 1...60,
                previewUnavailable: previewUnavailable,
                isEnabled: $model.settings.blinkReminderEnabled, interval: $model.settings.blinkIntervalMinutes
            ) { model.previewReminder(.blink) }
            WellnessReminderSection(
                title: "Posture reminder", symbol: "figure.seated.side", intervalRange: 1...180,
                previewUnavailable: previewUnavailable,
                isEnabled: $model.settings.postureReminderEnabled, interval: $model.settings.postureIntervalMinutes
            ) { model.previewReminder(.posture) }
        }
        .formStyle(SettingsFormStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .toggleStyle(.switch)
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }

    private var previewUnavailable: Bool {
        model.isPreviewing || model.engine.phase == .resting
    }

}

private struct WellnessReminderSection: View {
    let title: String
    let symbol: String
    let intervalRange: ClosedRange<Int>
    let previewUnavailable: Bool
    @Binding var isEnabled: Bool
    @Binding var interval: Int
    let preview: () -> Void

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: 10) {
                    Toggle(title, isOn: $isEnabled)
                        .labelsHidden()
                        .accessibilityLabel("Enable \(title.lowercased())")
                    Button(action: preview) {
                        Label("Preview", systemImage: "play.fill")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityLabel("Preview \(title.lowercased())")
                    .disabled(previewUnavailable)
                }
            } label: {
                Label {
                    Text(title).font(.headline)
                } icon: {
                    Image(systemName: symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 28, height: 28)
                        .background(Palette.soft, in: RoundedRectangle(cornerRadius: 7))
                }
            }
            NumberPreference(title: "Repeat every", value: $interval, range: intervalRange)
                .disabled(!isEnabled)
        }
    }
}
