import AppKit
import SwiftUI
import WinkCore

struct WorkScheduleControls: View {
    @Binding var schedule: WorkSchedule

    var body: some View {
        Toggle("Only remind me during work hours", isOn: $schedule.isEnabled)
        Group {
            ScheduleDaysPicker(days: $schedule.days)
            Toggle("Different hours for each day", isOn: $schedule.usesIndividualHours)
            if schedule.usesIndividualHours {
                let scheduleBinding = $schedule
                ForEach(schedule.days.sorted { $0.rawValue < $1.rawValue }) { day in
                    LabeledContent(day.name) {
                        hoursRow(
                            Binding(
                                get: {
                                    // Read live through the binding so rapid Start/End edits never see a stale snapshot.
                                    let current = scheduleBinding.wrappedValue
                                    return current.dailyHours[day] ?? current.sharedHours
                                },
                                set: { scheduleBinding.wrappedValue.dailyHours[day] = $0 }))
                    }
                }
            } else {
                LabeledContent("Hours") { hoursRow($schedule.sharedHours) }
            }
            if schedule.days.isEmpty {
                Text("Select at least one day to receive reminders.").foregroundStyle(.secondary)
            }
        }
        .disabled(!schedule.isEnabled)
    }

    private func hoursRow(_ hours: Binding<WorkHours>) -> some View {
        HStack {
            ScheduleTimePicker(title: "Start", minute: hours.startMinute).labelsHidden()
            Text("to").foregroundStyle(.secondary).fixedSize().accessibilityHidden(true)
            ScheduleTimePicker(title: "End", minute: hours.endMinute).labelsHidden()
            if hours.wrappedValue.endMinute < hours.wrappedValue.startMinute {
                Text("next day").foregroundStyle(.secondary).fixedSize()
            } else if hours.wrappedValue.endMinute == hours.wrappedValue.startMinute {
                Text("No hours").foregroundStyle(.secondary).fixedSize()
            }
        }
    }
}

struct PlannedBreakControls: View {
    @Binding var plans: [PlannedBreak]
    @ViewState private var editing: PlannedBreak?

    var body: some View {
        Group {
            ForEach(plans) { plan in
                LabeledContent {
                    Button("Edit…") { editing = plan }
                        .accessibilityLabel("Edit \(plan.title.isEmpty ? "planned break" : plan.title)")
                } label: {
                    VStack(alignment: .leading) {
                        Text(plan.title.isEmpty ? "Planned Break" : plan.title)
                        Text(detail(for: plan)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button {
                editing = PlannedBreak()
            } label: {
                Label("Add Planned Break…", systemImage: "plus")
            }
        }
        .sheet(item: $editing) { plan in
            let existing = plans.contains { $0.id == plan.id }
            PlannedBreakEditor(plan: plan, editing: existing) { edited in
                if let index = plans.firstIndex(where: { $0.id == edited.id }) {
                    plans[index] = edited
                } else {
                    plans.append(edited)
                }
            } remove: {
                plans.removeAll { $0.id == plan.id }
            }
        }
    }

    private func detail(for plan: PlannedBreak) -> String {
        let days = plan.days.sorted { $0.rawValue < $1.rawValue }.map(\.shortName).joined(separator: ", ")
        let start = ScheduleTimePicker.date(for: plan.startMinute).formatted(date: .omitted, time: .shortened)
        let time = "\(start) · \(plan.durationMinutes) min"
        return plan.isEnabled ? "\(time) · \(days)" : "Disabled · \(time) · \(days)"
    }
}

private struct PlannedBreakEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState var plan: PlannedBreak
    let editing: Bool
    let save: (PlannedBreak) -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading) {
            Text(editing ? "Edit Planned Break" : "Add Planned Break").font(.headline)
                .accessibilityAddTraits(.isHeader)
                .scenePadding(.horizontal)
            Form {
                TextField("Name", text: $plan.title, prompt: Text("Optional"))
                Toggle("Enabled", isOn: $plan.isEnabled)
                ScheduleDaysPicker(days: $plan.days)
                ScheduleTimePicker(title: "Start time", minute: $plan.startMinute)
                NumberPreference(title: "Duration", value: $plan.durationMinutes, range: 1...120)
            }
            .formStyle(.grouped)
            .frame(minHeight: 230)
            if plan.days.isEmpty {
                Text("Select at least one day.")
                    .font(.caption).foregroundStyle(.secondary)
                    .scenePadding(.horizontal)
            }
            HStack {
                if editing {
                    Button("Remove", role: .destructive) {
                        remove()
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    NSApp?.keyWindow?.endFieldEditing()
                    plan.normalize()
                    save(plan)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.days.isEmpty)
            }
            .scenePadding(.horizontal)
        }
        .scenePadding(.vertical)
        .frame(minWidth: 468)
    }
}

private struct ScheduleDaysPicker: View {
    @Binding var days: Set<ScheduleDay>

    var body: some View {
        LabeledContent("Days") {
            HStack {
                ForEach(ScheduleDay.allCases) { day in
                    Toggle(
                        day.shortName,
                        isOn: Binding(
                            get: { days.contains(day) },
                            set: { enabled in
                                if enabled { days.insert(day) } else { days.remove(day) }
                            })
                    )
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .accessibilityLabel(day.name)
                }
            }
        }
    }
}

extension ScheduleDay {
    fileprivate var name: String { Calendar.current.weekdaySymbols[rawValue - 1] }
    fileprivate var shortName: String { Calendar.current.shortWeekdaySymbols[rawValue - 1] }
}

private struct ScheduleTimePicker: View {
    let title: String
    @Binding var minute: Int

    var body: some View {
        DatePicker(
            title,
            selection: Binding(
                get: { Self.date(for: minute) },
                set: { date in
                    let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                    minute = (components.hour ?? 0) * 60 + (components.minute ?? 0)
                }),
            displayedComponents: .hourAndMinute)
    }

    static func date(for minute: Int) -> Date {
        let clamped = min(max(0, minute), 1439)
        return Calendar.current.date(
            from: DateComponents(year: 2001, month: 1, day: 15, hour: clamped / 60, minute: clamped % 60))
            ?? Date(timeIntervalSinceReferenceDate: 0)
    }
}

extension AppModel {
    func showCustomBreakDialog() {
        guard canStartCustomBreak else { return }
        let prompt = NSAlert()
        prompt.messageText = "Take a Custom Break"
        prompt.addButton(withTitle: "Start Break")
        prompt.addButton(withTitle: "Cancel")
        let minutes = NSTextField(string: String(settings.breakDurationSeconds / 60))
        let seconds = NSTextField(string: String(settings.breakDurationSeconds % 60))
        minutes.setAccessibilityLabel("Minutes")
        seconds.setAccessibilityLabel("Seconds")
        let duration = NSStackView(views: [
            minutes, NSTextField(labelWithString: "min"), seconds, NSTextField(labelWithString: "sec"),
        ])
        duration.alignment = .firstBaseline
        minutes.widthAnchor.constraint(equalTo: seconds.widthAnchor).isActive = true
        let message = NSTextField(string: "")
        message.placeholderString = "Message (optional)"
        message.setAccessibilityLabel("Optional break message")
        let fields = NSStackView(views: [duration, message])
        fields.orientation = .vertical
        fields.alignment = .leading
        for field in fields.arrangedSubviews {
            field.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        }
        // NSAlert measures its accessory again. Editable fields have no intrinsic width.
        fields.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        fields.setFrameSize(fields.fittingSize)
        prompt.accessoryView = fields
        prompt.window.initialFirstResponder = minutes
        NSApp.activate(ignoringOtherApps: true)
        while prompt.runModal() == .alertFirstButtonReturn {
            if let total = Self.customBreakSeconds(minutes: minutes.stringValue, seconds: seconds.stringValue) {
                startCustomBreak(durationSeconds: total, message: message.stringValue)
                return
            }
            prompt.informativeText = "Use whole numbers for a break between 5 seconds and 2 hours."
        }
    }

    static func customBreakSeconds(minutes: String, seconds: String) -> Int? {
        func number(_ text: String) -> Int? {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? 0 : Int(value)
        }
        guard let minutes = number(minutes), (0...120).contains(minutes),
            let seconds = number(seconds), (0...7200).contains(seconds)
        else { return nil }
        let total = minutes * 60 + seconds
        return (5...7200).contains(total) ? total : nil
    }
}

struct ScheduleUsage: Codable {
    struct Daily: Codable {
        var date: Date
        var snoozes = 0
        var advanceSkips = 0

        init(date: Date) {
            self.date = date
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            date = try values.decode(Date.self, forKey: .date)
            snoozes = max(0, (try? values.decode(Int.self, forKey: .snoozes)) ?? 0)
            advanceSkips = max(0, (try? values.decode(Int.self, forKey: .advanceSkips)) ?? 0)
        }
    }

    var daily: Daily?
    var handledPlans: [UUID: Date] = [:]

    init() {}

    init(from decoder: Decoder) {
        guard let values = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        daily = try? values.decodeIfPresent(Daily.self, forKey: .daily)
        if let pairs = try? values.decodeIfPresent(LossyPairDictionary<UUID, Date>.self, forKey: .handledPlans) {
            handledPlans = pairs.values
        } else if let keyed = try? values.decodeIfPresent(LossyDictionary<Date>.self, forKey: .handledPlans) {
            handledPlans = Dictionary(
                keyed.values.compactMap { key, value in
                    UUID(uuidString: key).map { ($0, value) }
                },
                uniquingKeysWith: max)
        }
    }

    func today(at date: Date, calendar: Calendar) -> Daily {
        if let daily, calendar.isDate(daily.date, inSameDayAs: date) { return daily }
        return Daily(date: calendar.startOfDay(for: date))
    }

    static func smokeCheck() -> Bool {
        let keptID = UUID()
        let json = """
            {
              "daily": { "date": 1000, "snoozes": 2, "advanceSkips": "bad" },
              "handledPlans": ["\(keptID.uuidString)", 1000, "not-a-uuid", 1000, "\(UUID().uuidString)", "bad-date"]
            }
            """
        guard let decoded = try? JSONDecoder().decode(ScheduleUsage.self, from: Data(json.utf8)),
            let daily = decoded.daily, daily.snoozes == 2, daily.advanceSkips == 0,
            decoded.handledPlans.count == 1, decoded.handledPlans[keptID] != nil
        else { return false }
        let roundTripData = try? JSONEncoder().encode(decoded)
        guard let roundTripData, let restored = try? JSONDecoder().decode(ScheduleUsage.self, from: roundTripData),
            restored.daily?.snoozes == 2, restored.handledPlans[keptID] == decoded.handledPlans[keptID]
        else { return false }
        let legacyCaseJSON = """
            {
              "handledPlans": {
                "\(keptID.uuidString.lowercased())": 1000,
                "\(keptID.uuidString.uppercased())": 2000,
                "not-a-uuid": 3000
              }
            }
            """
        guard
            let legacy = try? JSONDecoder().decode(ScheduleUsage.self, from: Data(legacyCaseJSON.utf8)),
            legacy.handledPlans.count == 1,
            legacy.handledPlans[keptID] == Date(timeIntervalSinceReferenceDate: 2000)
        else { return false }
        return true
    }
}
