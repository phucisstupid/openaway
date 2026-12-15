import AppKit
import SwiftUI

struct AutomaticPauseView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            smartPause
            excludedApps
        }
    }

    private var smartPause: some View {
        Section {
            Toggle("Pause during meetings", isOn: $model.settings.pauseForMeetings)
            Toggle("Pause while watching video", isOn: $model.settings.pauseForVideo)
            Toggle("Pause when I’m away", isOn: $model.settings.idlePauseEnabled)
            NumberPreference(title: "Idle after", value: $model.settings.idleThresholdMinutes, range: 1...60)
                .disabled(!model.settings.idlePauseEnabled)
            Toggle("Start a fresh timer when I return", isOn: $model.settings.resetAfterIdle)
                .disabled(!model.settings.idlePauseEnabled)
        } header: {
            Text("Automatic pauses")
        } footer: {
            Text(
                "OpenAway checks whether the microphone or camera is in use. Video detection relies on app and browser audio, so muted videos may be missed."
            )
        }
    }

    private var excludedApps: some View {
        Section {
            if model.settings.excludedBundleIDs.isEmpty {
                Text("No apps added").foregroundStyle(.secondary)
            }
            ForEach(model.settings.excludedBundleIDs, id: \.self) { id in
                HStack {
                    Text(appName(id)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button {
                        model.removeExcludedApp(id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless).help("Remove \(appName(id))")
                    .accessibilityLabel("Remove \(appName(id))")
                }
            }
            Button {
                model.addExcludedApp()
            } label: {
                Label("Add App…", systemImage: "plus")
            }
        } header: {
            Text("Pause in apps")
        } footer: {
            Text("Pause reminders while one of these apps is in front.")
        }
    }

    private func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.deletingPathExtension().lastPathComponent
            ?? bundleID
    }
}
