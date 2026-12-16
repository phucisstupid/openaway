import AppKit
import SwiftUI
import WinkCore

struct CustomWellnessSection: View {
    private struct Slice: Equatable {
        let reminders: [CustomWellnessReminder]
        let previewUnavailable: Bool

        @MainActor init(_ model: AppModel) {
            reminders = model.settings.customWellnessReminders
            previewUnavailable = model.isQuietForRecording || model.isPreviewing || model.engine.phase == .resting
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var draft: CustomWellnessReminder?

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        let reminders = state.reminders
        Section("Custom reminders") {
            ForEach(reminders) { reminder in
                LabeledContent {
                    HStack {
                        Button {
                            model.previewReminder(.custom(reminder))
                        } label: {
                            Image(systemName: "play.fill")
                        }
                        .help("Preview reminder")
                        .accessibilityLabel("Preview \(reminder.message)")
                        .disabled(state.previewUnavailable)
                        Button("Edit…") { draft = reminder }
                            .accessibilityLabel("Edit \(reminder.message)")
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Label(reminder.message, systemImage: reminder.resolvedIcon).lineLimit(2)
                        Text(reminderSummary(reminder))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button {
                draft = CustomWellnessReminder()
            } label: {
                Label("Add Reminder…", systemImage: "plus")
            }
            .disabled(reminders.count >= CustomWellnessReminder.limit)
        }
        .sheet(item: $draft) { reminder in
            let existing = model.settings.customWellnessReminders.contains { $0.id == reminder.id }
            CustomWellnessEditor(model: model, reminder: reminder, existing: existing)
        }
    }

    private func reminderSummary(_ reminder: CustomWellnessReminder) -> String {
        guard reminder.isEnabled else { return "Disabled" }
        let presentation =
            reminder.showsOnScreen
            ? (reminder.tone == .none ? "On screen" : "On screen and sound") : "Sound only"
        return "Every \(reminder.intervalMinutes) min · \(presentation)"
    }
}

private struct CustomWellnessEditor: View {
    private struct Slice: Equatable {
        let followsPointer: Bool
        let previewUnavailable: Bool

        @MainActor init(_ model: AppModel) {
            followsPointer = model.settings.wellnessPresentation.followsPointer
            previewUnavailable = model.isQuietForRecording || model.isPreviewing || model.engine.phase == .resting
        }
    }

    private static let symbols = [
        ("leaf", "Leaf"), ("drop", "Water"), ("eye", "Eyes"), ("figure.walk", "Walk"),
        ("figure.stand", "Stand"), ("cup.and.saucer", "Coffee"), ("bell", "Bell"),
    ]
    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var reminder: CustomWellnessReminder
    @Environment(\.dismiss) private var dismiss
    let existing: Bool

    init(model: AppModel, reminder: CustomWellnessReminder, existing: Bool) {
        self.model = model
        self.existing = existing
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
        _reminder = ViewState(initialValue: reminder)
    }

    private var canSave: Bool {
        !reminder.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (reminder.showsOnScreen || reminder.tone != .none)
    }

    var body: some View {
        let state = observer.state
        VStack(alignment: .leading) {
            Text(existing ? "Edit Reminder" : "Add Reminder").font(.headline)
                .accessibilityAddTraits(.isHeader)
                .scenePadding(.horizontal)
            Form {
                TextField("Message", text: $reminder.message, prompt: Text("Time for some water"))
                Toggle("Enabled", isOn: $reminder.isEnabled)
                NumberPreference(title: "Repeat every", value: $reminder.intervalMinutes, range: 1...180)
                    .disabled(!reminder.isEnabled)
                Toggle("Show on screen", isOn: $reminder.showsOnScreen)
                Picker("Symbol", selection: $reminder.icon) {
                    if !Self.symbols.contains(where: { $0.0 == reminder.icon }) {
                        Label("Custom", systemImage: reminder.resolvedIcon).tag(reminder.icon)
                    }
                    ForEach(Self.symbols, id: \.0) { symbol, title in
                        Label(title, systemImage: symbol).tag(symbol)
                    }
                }
                .disabled(!reminder.showsOnScreen)
                WellnessAppearanceFields(
                    appearance: $reminder.appearance, followsPointer: state.followsPointer
                )
                .disabled(!reminder.showsOnScreen)
                WellnessTonePicker(tone: $reminder.tone)
            }
            .formStyle(.grouped)
            .frame(minHeight: 310)
            if !canSave {
                Text(
                    reminder.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Enter a reminder message." : "Turn on Show on screen or choose a sound."
                )
                .font(.caption).foregroundStyle(.secondary)
                .scenePadding(.horizontal)
            }
            HStack {
                if existing {
                    Button("Remove", role: .destructive) {
                        model.settings.customWellnessReminders.removeAll { $0.id == reminder.id }
                        dismiss()
                    }
                }
                Spacer()
                Button {
                    NSApp?.keyWindow?.endFieldEditing()
                    var preview = reminder
                    preview.normalize()
                    model.previewReminder(.custom(preview))
                } label: {
                    Label("Preview", systemImage: "play.fill")
                }
                .disabled(!canSave || state.previewUnavailable)
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    NSApp?.keyWindow?.endFieldEditing()
                    var saved = reminder
                    saved.normalize()
                    if let index = model.settings.customWellnessReminders.firstIndex(where: { $0.id == saved.id }) {
                        model.settings.customWellnessReminders[index] = saved
                    } else {
                        model.settings.customWellnessReminders.append(saved)
                    }
                    dismiss()
                }
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
            .scenePadding(.horizontal)
        }
        .scenePadding(.vertical)
        .frame(minWidth: 468)
    }
}

@MainActor
private enum ValidSymbolCache {
    private static var cache: [String: Bool] = [:]

    static func isValid(_ name: String) -> Bool {
        if let valid = cache[name] { return valid }
        let valid = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
        cache[name] = valid
        return valid
    }
}

extension CustomWellnessReminder {
    @MainActor var resolvedIcon: String {
        ValidSymbolCache.isValid(icon) ? icon : "leaf"
    }
}
