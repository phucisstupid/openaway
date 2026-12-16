import SwiftUI
import WinkCore

struct BreakSoundSettingsView: View {
    private struct Slice: Equatable {
        let soundEnabled: Bool
        let pair: BreakSoundSettings.Pair
        let playsStart: Bool
        let playsEnd: Bool
        let customStartName: String?
        let customEndName: String?
        let isQuietForRecording: Bool
        let settingsResetCount: Int

        @MainActor init(_ model: AppModel) {
            let sounds = model.settings.breakSounds
            soundEnabled = model.settings.soundEnabled
            pair = sounds.pair
            playsStart = sounds.playsStart
            playsEnd = sounds.playsEnd
            customStartName = sounds.customStartName
            customEndName = sounds.customEndName
            isQuietForRecording = model.isQuietForRecording
            settingsResetCount = model.settingsResetCount
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var importError: String?

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        Section("Break sounds") {
            Toggle("Play break sounds", isOn: model.settingsBinding(\.soundEnabled))
            Group {
                Picker("Sound pair", selection: model.settingsBinding(\.breakSounds.pair)) {
                    ForEach(BreakSoundSettings.Pair.allCases, id: \.self) { pair in
                        Text(pair.title).tag(pair)
                    }
                }
                BreakSoundVolumeRow(model: model)
                ForEach(BreakSoundStage.allCases) { stage in stageControls(stage) }
            }
            .disabled(!state.soundEnabled)
            if let importError {
                Text(importError).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: state.soundEnabled) { enabled in
            if !enabled { importError = nil }
        }
        .onChange(of: state.settingsResetCount) { _ in
            importError = nil
        }
    }

    private func stageControls(_ stage: BreakSoundStage) -> some View {
        let state = observer.state
        let name = stage == .start ? state.customStartName : state.customEndName
        let enabled = stage == .start ? state.playsStart : state.playsEnd
        let sound = name ?? state.pair.systemSound(for: stage)
        return HStack {
            Text(stage.title)
            Spacer()
            HStack {
                Group {
                    Menu {
                        Button("Choose audio file…") {
                            do {
                                try model.chooseBreakSound(stage)
                                importError = nil
                            } catch {
                                importError = error.localizedDescription
                            }
                        }
                        if name != nil {
                            Button("Use sound pair") {
                                model.settings.breakSounds[keyPath: stage.customName] = nil
                                importError = nil
                            }
                        }
                    } label: {
                        Text(sound).lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityLabel("Change \(stage.title.lowercased()) sound")
                    .accessibilityValue(sound)
                    .help("Change \(stage.title.lowercased()) sound")
                    .menuStyle(.borderlessButton)
                    .frame(maxWidth: 140, alignment: .trailing)
                    Button {
                        model.previewBreakSound(stage)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .help("Play \(sound)")
                    .accessibilityLabel("Preview \(stage.title.lowercased()) sound")
                    .disabled(state.isQuietForRecording)
                }
                .disabled(!enabled)
                Toggle(
                    "Play at \(stage.title.lowercased())",
                    isOn: Binding(
                        get: { model.settings.breakSounds[keyPath: stage.enabled] },
                        set: { model.settings.breakSounds[keyPath: stage.enabled] = $0 }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct BreakSoundVolumeRow: View {
    let model: AppModel
    @StateObject private var volumeObserver: ModelSliceObserver<Double>

    init(model: AppModel) {
        self.model = model
        _volumeObserver = StateObject(wrappedValue: ModelSliceObserver(model) { $0.settings.breakSounds.volume })
    }

    var body: some View {
        let _ = volumeObserver.state
        VolumePreference(
            title: "Volume", accessibilityLabel: "Break sounds volume",
            value: model.settingsBinding(\.breakSounds.volume),
            onEditingChanged: { model.setSliderEditing($0) }
        )
        .onDisappear { model.setSliderEditing(false) }
    }
}
