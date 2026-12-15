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
                                .multilineTextAlignment(.trailing)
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
                .accessibilityHint("Opens Breaks settings")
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
            BreakSoundSettingsView(model: model)
            Section {
                Button("Reset to Defaults…") {
                    model.coordinator?.endDashboardEditing()
                    showingReset = true
                }
            }
        }
        .onAppear { model.refreshLaunchAtLoginStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLaunchAtLoginStatus()
        }
        .alert("Reset settings to defaults?", isPresented: $showingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset to Defaults", role: .destructive) {
                model.coordinator?.endDashboardEditing()
                model.resetSettings()
            }
        } message: {
            Text("This resets all preferences and removes imported images and sounds. Your activity history is kept.")
        }
    }
}
