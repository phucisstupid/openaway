import AppKit
import EventKit
import SwiftUI

struct AutomaticPauseView: View {
    private struct CalendarReloadKey: Equatable {
        let hasAccess: Bool
        let token: Int
    }

    @ObservedObject var model: AppModel
    @ViewState private var calendarAccess = CalendarPauseMonitor.hasAccess
    @ViewState private var canRequestAccess = CalendarPauseMonitor.canRequestAccess
    @ViewState private var isRequestingAccess = false
    @ViewState private var calendars: [PauseCalendar] = []
    @ViewState private var calendarReloadToken = 0

    var body: some View {
        Form {
            idle
            media
            Section("Pause in these apps") { PauseAppsSettingsView(model: model) }
            RecordingSettingsSection(model: model)
            calendar
            if FocusPauseIntent.isPackaged {
                Section("Focus") {
                    Toggle("Run only during an enabled Focus", isOn: $model.settings.adaptivePause.requiresFocusToRun)
                        .help("Add OpenAway under Focus Filters in System Settings.")
                }
            }
            Section {
                BreakShortcutField(
                    model: model, title: "When a break starts", event: .started,
                    name: $model.settings.breakStartShortcut)
                BreakShortcutField(
                    model: model, title: "When a break ends", event: .finished,
                    name: $model.settings.breakEndShortcut)
                if let result = model.breakShortcutResult {
                    Text(result).font(.caption)
                        .foregroundStyle(result.hasPrefix("Ran ") ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Apple Shortcuts")
            } footer: {
                Text("Enter the name of a shortcut from the Shortcuts app.")
            }
            BrowserSettingsView(model: model)
        }
        .task(id: CalendarReloadKey(hasAccess: calendarAccess, token: calendarReloadToken)) {
            guard calendarAccess else {
                calendars = []
                return
            }
            let loaded = await CalendarPauseMonitor.availableCalendars()
            guard !Task.isCancelled else { return }
            calendars = loaded
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            updateCalendarAccess()
            if calendarAccess { calendarReloadToken &+= 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            updateCalendarAccess()
            if calendarAccess { calendarReloadToken &+= 1 }
        }
    }

    private var media: some View {
        Section {
            Toggle("Meetings", isOn: $model.settings.pauseForMeetings)
            Toggle("Video playback", isOn: $model.settings.pauseForVideo)
            Toggle(
                "Only when the video app is in front",
                isOn: $model.settings.adaptivePause.videoFrontmostOnly
            )
            .disabled(!model.settings.pauseForVideo)
            Toggle("Games", isOn: $model.settings.adaptivePause.pauseForGames)
            NumberPreference(
                title: "Delay pending breaks after a pause",
                value: $model.settings.adaptivePause.resumeDelaySeconds, range: 0...300, unit: "sec", step: 5)
        } header: {
            Text("Pause reminders during")
        } footer: {
            Text(
                "OpenAway detects microphone, camera, and audio activity without recording it. Muted video may be missed."
            )
        }
    }

    private var idle: some View {
        Section("While you’re away") {
            Toggle("Pause when idle", isOn: $model.settings.idlePauseEnabled)
            Group {
                NumberPreference(title: "Pause after", value: $model.settings.idleThresholdMinutes, range: 1...60)
                Toggle("Restart timer when I return", isOn: $model.settings.resetAfterIdle)
                NumberPreference(
                    title: "Minimum time away", detail: "At 0, time away can count as a due eye break.",
                    value: $model.settings.adaptivePause.idleResetThresholdMinutes, range: 0...180
                )
                .disabled(!model.settings.resetAfterIdle)
            }
            .disabled(!model.settings.idlePauseEnabled)
        }
    }

    private var calendar: some View {
        Section("Calendar") {
            Toggle("Pause during calendar events", isOn: $model.settings.adaptivePause.pauseForCalendar)
            if model.settings.adaptivePause.pauseForCalendar && !calendarAccess { calendarAccessControl }
            calendarOptions
                .disabled(!model.settings.adaptivePause.pauseForCalendar || !calendarAccess)
        }
    }

    @ViewBuilder private var calendarAccessControl: some View {
        if canRequestAccess {
            Button("Allow Calendar Access…") {
                isRequestingAccess = true
                Task {
                    _ = await CalendarPauseMonitor.requestAccess()
                    updateCalendarAccess()
                    isRequestingAccess = false
                }
            }
            .disabled(isRequestingAccess)
        } else {
            Text("Allow calendar access in System Settings → Privacy & Security → Calendars.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var calendarOptions: some View {
        let usesAllCalendars = model.settings.adaptivePause.selectedCalendarIDs == nil
        Toggle("Only accepted calendar events", isOn: $model.settings.adaptivePause.acceptedCalendarEventsOnly)
        Toggle(
            "All calendars",
            isOn: Binding(
                get: { model.settings.adaptivePause.selectedCalendarIDs == nil },
                set: { useAll in
                    model.settings.adaptivePause.selectedCalendarIDs = useAll ? nil : Set(calendars.map(\.id))
                })
        )
        .disabled(calendars.isEmpty && usesAllCalendars)
        ForEach(calendars) { calendar in
            Toggle(
                calendar.name,
                isOn: Binding(
                    get: { model.settings.adaptivePause.selectedCalendarIDs?.contains(calendar.id) ?? true },
                    set: { include in
                        guard var selected = model.settings.adaptivePause.selectedCalendarIDs else { return }
                        if include { selected.insert(calendar.id) } else { selected.remove(calendar.id) }
                        model.settings.adaptivePause.selectedCalendarIDs = selected
                    })
            )
            .disabled(usesAllCalendars)
        }
        if calendarAccess && calendars.isEmpty && !usesAllCalendars {
            Text("No calendars available").foregroundStyle(.secondary)
        }
    }

    private func updateCalendarAccess() {
        calendarAccess = CalendarPauseMonitor.hasAccess
        canRequestAccess = CalendarPauseMonitor.canRequestAccess
    }
}

private struct BreakShortcutField: View {
    @ObservedObject var model: AppModel
    let title: String
    let event: BreakShortcutEvent
    @Binding var name: String
    @ViewState private var draft = ""
    @ViewState private var lastResetCount = 0
    @FocusState private var editing: Bool

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(title, text: $draft, prompt: Text("Shortcut name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 140, maxWidth: 220)
                    .focused($editing)
                    .onSubmit(commit)
                    .onAppear {
                        lastResetCount = model.settingsResetCount
                        draft = name
                    }
                    .onChange(of: name) { if !editing { draft = $0 } }
                    .onChange(of: editing) { focused in
                        if !focused, model.settingsResetCount == lastResetCount { commit() }
                    }
                    .onChange(of: model.settingsResetCount) { count in
                        lastResetCount = count
                        editing = false
                        draft = name
                    }
                    .onDisappear {
                        if editing, model.settingsResetCount == lastResetCount { commit() }
                    }
                Button("Run") {
                    commit()
                    model.runBreakShortcut(event)
                }
                .fixedSize()
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Test the shortcut for \(title.lowercased())")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func commit() {
        guard draft != name else { return }
        name = draft
        draft = name
    }
}

private struct PauseAppsSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ForEach(model.settings.excludedBundleIDs, id: \.self) { id in
            let name = appName(id)
            HStack {
                Text(name).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Picker(
                    "When to pause for \(name)",
                    selection: Binding(
                        get: { model.settings.adaptivePause.fullscreenOnlyBundleIDs.contains(id) },
                        set: { fullscreenOnly in
                            if fullscreenOnly {
                                model.settings.adaptivePause.fullscreenOnlyBundleIDs.insert(id)
                            } else {
                                model.settings.adaptivePause.fullscreenOnlyBundleIDs.remove(id)
                            }
                        })
                ) {
                    Text("In front").tag(false)
                    Text("In front and full screen").tag(true)
                }
                .labelsHidden()
                .fixedSize()
                Button {
                    model.removeExcludedApp(id)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless).help("Remove \(name)")
                .accessibilityLabel("Remove \(name)")
            }
        }
        Button {
            model.addExcludedApp()
        } label: {
            Label("Add App…", systemImage: "plus")
        }
    }

    private func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.deletingPathExtension().lastPathComponent
            ?? bundleID
    }
}
