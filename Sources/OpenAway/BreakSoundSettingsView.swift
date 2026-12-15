import OpenAwayCore
import SwiftUI

struct BreakSoundSettingsView: View {
    @ObservedObject var model: AppModel
    @ViewState private var importError: String?

    var body: some View {
        Section("Break sounds") {
            Toggle("Play break sounds", isOn: $model.settings.soundEnabled)
            Group {
                Picker("Sound pair", selection: $model.settings.breakSounds.pair) {
                    ForEach(BreakSoundSettings.Pair.allCases, id: \.self) { pair in
                        Text(pair.title).tag(pair)
                    }
                }
                LabeledContent("Volume") {
                    HStack {
                        Slider(value: $model.settings.breakSounds.volume)
                            .accessibilityLabel("Break sounds volume")
                            .accessibilityValue(
                                model.settings.breakSounds.volume.formatted(.percent.precision(.fractionLength(0))))
                        Text(model.settings.breakSounds.volume.formatted(.percent.precision(.fractionLength(0))))
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            .frame(minWidth: 36, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: 220)
                }
                .accessibilityElement(children: .contain)
                ForEach(BreakSoundStage.allCases) { stage in stageControls(stage) }
            }
            .disabled(!model.settings.soundEnabled)
            if let importError {
                Text(importError).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: model.settings.soundEnabled) { enabled in
            if !enabled { importError = nil }
        }
        .onChange(of: model.settingsResetCount) { _ in
            importError = nil
        }
    }

    private func stageControls(_ stage: BreakSoundStage) -> some View {
        let name = model.settings.breakSounds[keyPath: stage.customName]
        let sound = name ?? model.settings.breakSounds.pair.systemSound(for: stage)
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
                }
                .disabled(!model.settings.breakSounds[keyPath: stage.enabled])
                Toggle(
                    "Play at \(stage.title.lowercased())",
                    isOn: $model.settings.breakSounds[dynamicMember: stage.enabled]
                )
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
