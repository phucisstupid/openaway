import OpenAwayCore
import SwiftUI

struct ScheduleView: View {
    @ObservedObject var model: AppModel
    @ViewState private var confirmingStrictLockout = false

    var body: some View {
        Form {
            timing
            Section("Work hours") {
                WorkScheduleControls(schedule: $model.settings.workSchedule)
            }
            Section("Planned breaks") {
                PlannedBreakControls(plans: $model.settings.plannedBreaks)
            }
            breakBehavior
            snoozeAndSkipLimits
        }
    }

    @ViewBuilder private var timing: some View {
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

    private var breakBehavior: some View {
        Section("Break behavior") {
            Toggle("Keep breaks open until I end them", isOn: $model.settings.breakPresentation.holdUntilEnded)
                .disabled(model.settings.breakPresentation.strictLockoutEnabled)
            Toggle(
                "Strict Lockout",
                isOn: Binding {
                    model.settings.breakPresentation.strictLockoutEnabled
                } set: { enabled in
                    if enabled {
                        confirmingStrictLockout = true
                    } else {
                        model.settings.breakPresentation.strictLockoutEnabled = false
                    }
                }
            )
            .alert("Enable Strict Lockout?", isPresented: $confirmingStrictLockout) {
                Button("Cancel", role: .cancel) {}
                Button("Enable Strict Lockout") { model.settings.breakPresentation.strictLockoutEnabled = true }
            } message: {
                Text(
                    "During a break, OpenAway covers all displays and disables Command-Tab and its skip controls. The break ends when the countdown finishes. Connected browsers block new website visits."
                )
            }
        }
    }

    private var snoozeAndSkipLimits: some View {
        Section {
            limit("Snoozes per break", $model.settings.snoozesPerBreak)
            limit("Snoozes per day", $model.settings.snoozesPerDay)
            Toggle("Allow skipping the next break", isOn: $model.settings.allowsAdvanceSkips)
            limit("Skips per day", $model.settings.advanceSkipsPerDay)
                .disabled(!model.settings.allowsAdvanceSkips)
        } header: {
            Text("Snooze and skip limits")
        } footer: {
            Text("Skip limits apply to upcoming breaks, including planned breaks. Enter 0 to remove a limit.")
        }
    }

    private func limit(_ title: String, _ value: Binding<Int>) -> some View {
        NumberPreference(title: title, value: value, range: 0...99, unit: "", unlimitedAtZero: true)
    }
}
