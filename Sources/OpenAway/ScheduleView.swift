import SwiftUI

struct ScheduleView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                NumberPreference(title: "Remind me every", value: $model.settings.breakIntervalMinutes, range: 1...180)
                NumberPreference(
                    title: "Eye break duration", value: $model.settings.breakDurationSeconds,
                    range: 5...600, unit: "sec", step: 5)
            } header: {
                Text("Eye breaks")
            } footer: {
                Text("You get 5 seconds’ notice. Breaks start once you’ve been idle for 3 seconds.")
            }
            Section("Long breaks") {
                Toggle("Include long breaks", isOn: $model.settings.longBreakEnabled)
                Group {
                    NumberPreference(
                        title: "Long break after", value: $model.settings.longBreakEvery, range: 1...12,
                        unit: model.settings.longBreakEvery == 1 ? "eye break" : "eye breaks")
                    NumberPreference(
                        title: "Long break duration", value: $model.settings.longBreakDurationMinutes, range: 1...60)
                }
                .disabled(!model.settings.longBreakEnabled)
            }
        }
    }
}
