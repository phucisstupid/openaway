import SwiftUI
import WinkCore

struct ScheduleView: View {
    private struct Slice: Equatable {
        let breakIntervalMinutes: Int
        let breakDurationSeconds: Int
        let longBreakEnabled: Bool
        let longBreakEvery: Int
        let longBreakDurationMinutes: Int
        let workSchedule: WorkSchedule
        let plannedBreaks: [PlannedBreak]
        let holdUntilEnded: Bool
        let strictLockoutEnabled: Bool
        let snoozesPerBreak: Int
        let snoozesPerDay: Int
        let allowsAdvanceSkips: Bool
        let advanceSkipsPerDay: Int
        let settingsRevision: UInt64

        @MainActor init(_ model: AppModel) {
            let settings = model.settings
            breakIntervalMinutes = settings.breakIntervalMinutes
            breakDurationSeconds = settings.breakDurationSeconds
            longBreakEnabled = settings.longBreakEnabled
            longBreakEvery = settings.longBreakEvery
            longBreakDurationMinutes = settings.longBreakDurationMinutes
            workSchedule = settings.workSchedule
            plannedBreaks = settings.plannedBreaks
            holdUntilEnded = settings.breakPresentation.holdUntilEnded
            strictLockoutEnabled = settings.breakPresentation.strictLockoutEnabled
            snoozesPerBreak = settings.snoozesPerBreak
            snoozesPerDay = settings.snoozesPerDay
            allowsAdvanceSkips = settings.allowsAdvanceSkips
            advanceSkipsPerDay = settings.advanceSkipsPerDay
            settingsRevision = model.settingsRevision
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var confirmingStrictLockout = false

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let _ = observer.state
        Form {
            timing
            Section("Work hours") {
                WorkScheduleControls(schedule: model.settingsBinding(\.workSchedule))
            }
            Section("Planned breaks") {
                PlannedBreakControls(plans: model.settingsBinding(\.plannedBreaks))
            }
            breakBehavior
            snoozeAndSkipLimits
        }
    }

    @ViewBuilder private var timing: some View {
        let state = observer.state
        Section {
            NumberPreference(
                title: "Remind me every", value: model.settingsBinding(\.breakIntervalMinutes), range: 1...180)
            NumberPreference(
                title: "Eye break duration", value: model.settingsBinding(\.breakDurationSeconds),
                range: 5...600, unit: "sec", step: 5)
        } header: {
            Text("Eye breaks")
        } footer: {
            Text("You get 5 seconds’ notice. Breaks start once you’ve been idle for 3 seconds.")
        }
        Section("Long breaks") {
            Toggle("Include long breaks", isOn: model.settingsBinding(\.longBreakEnabled))
            Group {
                NumberPreference(
                    title: "Long break after", value: model.settingsBinding(\.longBreakEvery), range: 1...12,
                    unit: state.longBreakEvery == 1 ? "eye break" : "eye breaks")
                NumberPreference(
                    title: "Long break duration", value: model.settingsBinding(\.longBreakDurationMinutes),
                    range: 1...60)
            }
            .disabled(!state.longBreakEnabled)
        }
    }

    private var breakBehavior: some View {
        let state = observer.state
        return Section("Break behavior") {
            Toggle(
                "Keep breaks open until I end them",
                isOn: model.settingsBinding(\.breakPresentation.holdUntilEnded)
            )
            .disabled(state.strictLockoutEnabled)
            Toggle(
                "Strict Lockout",
                isOn: Binding {
                    confirmingStrictLockout || model.settings.breakPresentation.strictLockoutEnabled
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
                    "During a break, Wink covers all displays and disables Command-Tab and its skip controls. The break ends when the countdown finishes. Connected browsers block new website visits."
                )
            }
        }
    }

    private var snoozeAndSkipLimits: some View {
        let state = observer.state
        return Section {
            limit("Snoozes per break", model.settingsBinding(\.snoozesPerBreak))
            limit("Snoozes per day", model.settingsBinding(\.snoozesPerDay))
            Toggle("Allow skipping the next break", isOn: model.settingsBinding(\.allowsAdvanceSkips))
            limit("Skips per day", model.settingsBinding(\.advanceSkipsPerDay))
                .disabled(!state.allowsAdvanceSkips)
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
