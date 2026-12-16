import SwiftUI

struct GeneralView: View {
    private struct Slice: Equatable {
        let breakDurationSeconds: Int
        let breakIntervalMinutes: Int
        let launchAtLogin: Bool
        let launchAtLoginError: String?
        let settingsRevision: UInt64

        @MainActor init(_ model: AppModel) {
            breakDurationSeconds = model.settings.breakDurationSeconds
            breakIntervalMinutes = model.settings.breakIntervalMinutes
            launchAtLogin = model.settings.launchAtLogin
            launchAtLoginError = model.launchAtLoginError
            settingsRevision = model.settingsRevision
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var showingReset = false
    @ViewState private var launchAtLoginRevertGeneration = 0

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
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
                Toggle(
                    "Launch at login",
                    isOn: Binding(
                        get: { model.settings.launchAtLogin },
                        set: { enabled in
                            model.settings.launchAtLogin = enabled
                            // Re-sync the switch when ServiceManagement synchronously reverts the value.
                            if model.settings.launchAtLogin != enabled {
                                launchAtLoginRevertGeneration &+= 1
                            }
                        }
                    )
                )
                .id(launchAtLoginRevertGeneration)
                if let error = state.launchAtLoginError {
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
