import SwiftUI
import WinkCore

struct WellnessView: View {
    private struct Slice: Equatable {
        let blinkReminderEnabled: Bool
        let blinkIntervalMinutes: Int
        let postureReminderEnabled: Bool
        let postureIntervalMinutes: Int
        let followsPointer: Bool
        let blinkAppearance: WellnessReminderAppearance
        let postureAppearance: WellnessReminderAppearance
        let blinkTone: CustomWellnessReminder.Tone
        let postureTone: CustomWellnessReminder.Tone
        let keepWellnessReminders: Bool
        let hasCustomWellnessSound: Bool
        let previewUnavailable: Bool

        @MainActor init(_ model: AppModel) {
            let settings = model.settings
            let presentation = settings.wellnessPresentation
            blinkReminderEnabled = settings.blinkReminderEnabled
            blinkIntervalMinutes = settings.blinkIntervalMinutes
            postureReminderEnabled = settings.postureReminderEnabled
            postureIntervalMinutes = settings.postureIntervalMinutes
            followsPointer = presentation.followsPointer
            blinkAppearance = presentation.blink
            postureAppearance = presentation.posture
            blinkTone = presentation.blinkTone
            postureTone = presentation.postureTone
            keepWellnessReminders = settings.adaptivePause.keepWellnessReminders
            hasCustomWellnessSound = settings.customWellnessReminders.contains { $0.tone != .none }
            previewUnavailable = model.isQuietForRecording || model.isPreviewing || model.engine.phase == .resting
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
        let followsPointer = state.followsPointer
        Form {
            Section {
                Toggle("Follow pointer", isOn: model.settingsBinding(\.wellnessPresentation.followsPointer))
            } footer: {
                if followsPointer {
                    Text("Turn this off to choose where each reminder appears.")
                }
            }
            WellnessReminderSection(
                title: "Blink reminder", icon: .blink, intervalRange: 1...60,
                previewUnavailable: state.previewUnavailable, followsPointer: followsPointer,
                isEnabled: model.settingsBinding(\.blinkReminderEnabled),
                interval: model.settingsBinding(\.blinkIntervalMinutes),
                appearance: model.settingsBinding(\.wellnessPresentation.blink),
                tone: model.settingsBinding(\.wellnessPresentation.blinkTone)
            ) { model.previewReminder(.blink) }
            WellnessReminderSection(
                title: "Posture reminder", icon: .posture, intervalRange: 1...180,
                previewUnavailable: state.previewUnavailable, followsPointer: followsPointer,
                isEnabled: model.settingsBinding(\.postureReminderEnabled),
                interval: model.settingsBinding(\.postureIntervalMinutes),
                appearance: model.settingsBinding(\.wellnessPresentation.posture),
                tone: model.settingsBinding(\.wellnessPresentation.postureTone)
            ) { model.previewReminder(.posture) }
            CustomWellnessSection(model: model)
            Section("All reminders") {
                Toggle(
                    "Keep reminders on during automatic pauses",
                    isOn: model.settingsBinding(\.adaptivePause.keepWellnessReminders))
                WellnessVolumeRow(model: model)
                    .disabled(!hasWellnessSound)
            }
        }
    }

    private var hasWellnessSound: Bool {
        let state = observer.state
        return state.blinkTone != .none || state.postureTone != .none || state.hasCustomWellnessSound
    }
}

private struct WellnessVolumeRow: View {
    let model: AppModel
    @StateObject private var volumeObserver: ModelSliceObserver<Double>

    init(model: AppModel) {
        self.model = model
        _volumeObserver = StateObject(
            wrappedValue: ModelSliceObserver(model) { $0.settings.wellnessPresentation.volume })
    }

    var body: some View {
        let _ = volumeObserver.state
        VolumePreference(
            title: "Sound volume", accessibilityLabel: "Wellness reminder volume",
            value: model.settingsBinding(\.wellnessPresentation.volume),
            onEditingChanged: { model.setSliderEditing($0) }
        )
        .onDisappear { model.setSliderEditing(false) }
    }
}

private struct WellnessReminderSection: View {
    let title: String
    let icon: BuiltInWellnessIcon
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
            HStack {
                WellnessIcon(kind: icon, size: 18)
                    .foregroundStyle(.tint)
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
