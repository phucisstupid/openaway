import SwiftUI

struct GeneralView: View {
    @ObservedObject var model: AppModel
    @ViewState private var showingReset = false

    var body: some View {
        let schedule = model.eyeBreakSchedule
        Form {
            Section {
                FocusOverview(model: model)
                Button {
                    model.selectedPage = "breaks"
                } label: {
                    LabeledContent("Eye break schedule") {
                        HStack {
                            Text(schedule)
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Eye break schedule")
                .accessibilityValue(schedule)
                .help("Open Breaks settings")
            }
            Section {
                Toggle("Launch at login", isOn: $model.settings.launchAtLogin)
                if let error = model.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            AppearanceSection(model: model)
            ExperienceView(model: model)
            Section("Break sounds") {
                Toggle("Play break sounds", isOn: $model.settings.soundEnabled)
            }
            Section {
                Button("Reset to Defaults…") { showingReset = true }
            }
        }
        .alert("Reset settings to defaults?", isPresented: $showingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset to Defaults", role: .destructive) { model.resetSettings() }
        } message: {
            Text("This resets all preferences and removes the imported image. Your activity history is kept.")
        }
    }
}
