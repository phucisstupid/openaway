import SwiftUI

struct GeneralView: View {
    @ObservedObject var model: AppModel
    @ViewState private var showingReset = false

    var body: some View {
        Form {
            Section {
                FocusOverview(model: model)
            }
            AppearanceSection(model: model)
            ExperienceView(model: model)
            Section("Break sounds") {
                Toggle("Play break sounds", isOn: $model.settings.soundEnabled)
            }
            Section("Application") {
                Toggle("Launch at login", isOn: $model.settings.launchAtLogin)
                if let error = model.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                LabeledContent {
                    Button("Reset to Defaults…") { showingReset = true }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Preferences")
                        Text("Restores defaults and keeps your activity history.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .formStyle(SettingsFormStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .toggleStyle(.switch)
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .alert("Reset settings to defaults?", isPresented: $showingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset to Defaults") { model.resetSettings() }
        } message: {
            Text(
                "This resets your break routine, reminders, appearance, and application preferences. Your activity history is kept."
            )
        }
    }
}
