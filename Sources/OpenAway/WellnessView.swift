import OpenAwayCore
import SwiftUI

struct WellnessView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let volume = model.settings.wellnessPresentation.volume
        let followsPointer = model.settings.wellnessPresentation.followsPointer
        Form {
            Section {
                Toggle("Follow pointer", isOn: $model.settings.wellnessPresentation.followsPointer)
            } footer: {
                if followsPointer {
                    Text("Turn this off to choose where each reminder appears.")
                }
            }
            WellnessReminderSection(
                title: "Blink reminder", promptPreview: "Blink slowly · Soften your gaze",
                symbol: WellnessSymbols.blink, accent: .teal, intervalRange: 1...60,
                previewUnavailable: previewUnavailable, followsPointer: followsPointer,
                isEnabled: $model.settings.blinkReminderEnabled, interval: $model.settings.blinkIntervalMinutes,
                appearance: $model.settings.wellnessPresentation.blink,
                tone: $model.settings.wellnessPresentation.blinkTone
            ) { model.previewReminder(.blink) }
            WellnessReminderSection(
                title: "Posture reminder", promptPreview: "Relax your shoulders · Sit tall and breathe",
                symbol: WellnessSymbols.posture, accent: .indigo, intervalRange: 1...180,
                previewUnavailable: previewUnavailable, followsPointer: followsPointer,
                isEnabled: $model.settings.postureReminderEnabled, interval: $model.settings.postureIntervalMinutes,
                appearance: $model.settings.wellnessPresentation.posture,
                tone: $model.settings.wellnessPresentation.postureTone
            ) { model.previewReminder(.posture) }
            CustomWellnessSection(model: model)
            Section("All reminders") {
                Toggle(
                    "Keep reminders on during automatic pauses",
                    isOn: $model.settings.adaptivePause.keepWellnessReminders)
                LabeledContent("Sound volume") {
                    HStack {
                        Slider(value: $model.settings.wellnessPresentation.volume)
                            .accessibilityLabel("Wellness reminder volume")
                            .accessibilityValue(volume.formatted(.percent.precision(.fractionLength(0))))
                        Text(volume.formatted(.percent.precision(.fractionLength(0))))
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            .frame(minWidth: 36, alignment: .trailing)
                            .accessibilityHidden(true)
                    }.frame(maxWidth: 220)
                }
                .accessibilityElement(children: .contain)
                .disabled(!hasWellnessSound)
            }
        }
    }

    private var previewUnavailable: Bool {
        model.isQuietForRecording || model.isPreviewing || model.engine.phase == .resting
    }

    private var hasWellnessSound: Bool {
        let settings = model.settings
        return settings.wellnessPresentation.blinkTone != .none || settings.wellnessPresentation.postureTone != .none
            || settings.customWellnessReminders.contains { $0.tone != .none }
    }
}

private struct WellnessReminderSection: View {
    let title: String
    let promptPreview: String
    let symbol: String
    let accent: Color
    let intervalRange: ClosedRange<Int>
    let previewUnavailable: Bool
    let followsPointer: Bool
    @Binding var isEnabled: Bool
    @Binding var interval: Int
    @Binding var appearance: WellnessReminderAppearance
    @Binding var tone: CustomWellnessReminder.Tone
    let preview: () -> Void

    var body: some View {
        Section {
            HStack(spacing: 10) {
                WellnessIconBadge(symbol: symbol, accent: accent, diameter: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(promptPreview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
            WellnessAppearanceFields(appearance: $appearance, followsPointer: followsPointer)
                .disabled(!isEnabled)
            WellnessTonePicker(tone: $tone)
                .disabled(!isEnabled)
        }
    }
}

struct WellnessAppearanceFields: View {
    @Binding var appearance: WellnessReminderAppearance
    let followsPointer: Bool

    var body: some View {
        Picker("Position", selection: $appearance.position) {
            if followsPointer {
                Text("Near pointer").tag(appearance.position)
            } else {
                ForEach(WellnessReminderAppearance.Position.allCases, id: \.self) { position in
                    Text(position.title).tag(position)
                }
            }
        }
        .disabled(followsPointer)
        Picker("Size", selection: $appearance.size) {
            ForEach(WellnessReminderAppearance.Size.allCases, id: \.self) { size in
                Text(size.rawValue.capitalized).tag(size)
            }
        }
    }
}

struct WellnessTonePicker: View {
    @Binding var tone: CustomWellnessReminder.Tone

    var body: some View {
        Picker("Sound", selection: $tone) {
            ForEach(CustomWellnessReminder.Tone.allCases, id: \.self) { tone in
                Text(tone.rawValue.capitalized).tag(tone)
            }
        }
    }
}

extension WellnessReminderAppearance.Size {
    var scale: CGFloat {
        switch self {
        case .small: 0.75
        case .standard: 1
        case .large: 1.25
        }
    }
}

extension WellnessReminderAppearance.Position {
    fileprivate var title: String {
        switch self {
        case .center: "Center"
        case .topLeft: "Top left"
        case .topCenter: "Top center"
        case .topRight: "Top right"
        }
    }
}
