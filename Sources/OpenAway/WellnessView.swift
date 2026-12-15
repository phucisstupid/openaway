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
            HStack {
                Image(systemName: symbol)
                    .foregroundStyle(.tint)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Preview", action: preview)
                    .accessibilityLabel("Preview \(title.lowercased())")
                    .disabled(previewUnavailable)
                Toggle(title, isOn: $isEnabled)
                    .labelsHidden()
            }
            .accessibilityElement(children: .contain)
            NumberPreference(title: "Repeat every", value: $interval, range: intervalRange)
                .disabled(!isEnabled)
        }
    }
}
