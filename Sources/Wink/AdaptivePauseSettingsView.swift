import AppKit
import EventKit
import SwiftUI
import WinkCore

struct AutomaticPauseView: View {
    private static let isPackagedApp = FocusPauseIntent.isPackaged

    private struct CalendarReloadKey: Equatable {
        let hasAccess: Bool
        let token: Int
    }

    private struct Slice: Equatable {
        let idlePauseEnabled: Bool
        let idleThresholdMinutes: Int
        let resetAfterIdle: Bool
        let pauseForMeetings: Bool
        let pauseForVideo: Bool
        let adaptivePause: AdaptivePausePreferences
        let breakStartShortcut: String
        let breakEndShortcut: String
        let breakShortcutResult: String?
        let settingsRevision: UInt64

        @MainActor init(_ model: AppModel) {
            let settings = model.settings
            idlePauseEnabled = settings.idlePauseEnabled
            idleThresholdMinutes = settings.idleThresholdMinutes
            resetAfterIdle = settings.resetAfterIdle
            pauseForMeetings = settings.pauseForMeetings
            pauseForVideo = settings.pauseForVideo
            adaptivePause = settings.adaptivePause
            breakStartShortcut = settings.breakStartShortcut
            breakEndShortcut = settings.breakEndShortcut
            breakShortcutResult = model.breakShortcutResult
            settingsRevision = model.settingsRevision
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var calendarAccess = CalendarPauseMonitor.hasAccess
    @ViewState private var canRequestAccess = CalendarPauseMonitor.canRequestAccess
    @ViewState private var isRequestingAccess = false
    @ViewState private var calendars: [PauseCalendar] = []
    @ViewState private var calendarReloadToken = 0

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        Form {
            idle
            media
            Section("Pause in these apps") { PauseAppsSettingsView(model: model) }
            RecordingSettingsSection(model: model)
            calendar
            if Self.isPackagedApp {
                Section("Focus") {
                    Toggle(
                        "Run only during an enabled Focus",
                        isOn: model.settingsBinding(\.adaptivePause.requiresFocusToRun)
                    )
                    .help("Add Wink under Focus Filters in System Settings.")
                }
            }
            Section {
                BreakShortcutField(
                    model: model, title: "When a break starts", event: .started,
                    name: model.settingsBinding(\.breakStartShortcut))
                BreakShortcutField(
                    model: model, title: "When a break ends", event: .finished,
                    name: model.settingsBinding(\.breakEndShortcut))
                if let result = state.breakShortcutResult {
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
        let state = observer.state
        return Section {
            Toggle("Meetings", isOn: model.settingsBinding(\.pauseForMeetings))
            Toggle("Video playback", isOn: model.settingsBinding(\.pauseForVideo))
            Toggle(
                "Only when the video app is in front",
                isOn: model.settingsBinding(\.adaptivePause.videoFrontmostOnly)
            )
            .disabled(!state.pauseForVideo)
            Toggle("Games", isOn: model.settingsBinding(\.adaptivePause.pauseForGames))
            NumberPreference(
                title: "Delay pending breaks after a pause",
                value: model.settingsBinding(\.adaptivePause.resumeDelaySeconds), range: 0...300, unit: "sec", step: 5)
        } header: {
            Text("Pause reminders during")
        } footer: {
            Text(
                "Wink detects microphone, camera, and audio activity without recording it. Muted video may be missed."
            )
        }
    }

    private var idle: some View {
        let state = observer.state
        return Section("While you’re away") {
            Toggle("Pause when idle", isOn: model.settingsBinding(\.idlePauseEnabled))
            Group {
                NumberPreference(
                    title: "Pause after", value: model.settingsBinding(\.idleThresholdMinutes), range: 1...60)
                Toggle("Restart timer when I return", isOn: model.settingsBinding(\.resetAfterIdle))
                NumberPreference(
                    title: "Minimum time away", detail: "At 0, time away can count as a due eye break.",
                    value: model.settingsBinding(\.adaptivePause.idleResetThresholdMinutes), range: 0...180
                )
                .disabled(!state.resetAfterIdle)
            }
            .disabled(!state.idlePauseEnabled)
        }
    }

    private var calendar: some View {
        let state = observer.state
        return Section("Calendar") {
            Toggle(
                "Pause during calendar events",
                isOn: model.settingsBinding(\.adaptivePause.pauseForCalendar))
            if state.adaptivePause.pauseForCalendar && !calendarAccess { calendarAccessControl }
            calendarOptions
                .disabled(!state.adaptivePause.pauseForCalendar || !calendarAccess)
        }
    }

    @ViewBuilder private var calendarAccessControl: some View {
        if canRequestAccess {
            Button("Allow Calendar Access…") {
                isRequestingAccess = true
                Task {
                    _ = await CalendarPauseMonitor.requestAccess()
                    model.handleMonitorChange()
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
        let usesAllCalendars = observer.state.adaptivePause.selectedCalendarIDs == nil
        Toggle(
            "Only accepted calendar events",
            isOn: model.settingsBinding(\.adaptivePause.acceptedCalendarEventsOnly))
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
    let model: AppModel
    let title: String
    let event: BreakShortcutEvent
    @Binding var name: String
    @StateObject private var resetObserver: ModelSliceObserver<Int>
    @ViewState private var draft: String
    @ViewState private var lastResetCount: Int
    @ViewState private var wasEditing = false
    @FocusState private var editing: Bool

    init(model: AppModel, title: String, event: BreakShortcutEvent, name: Binding<String>) {
        self.model = model
        self.title = title
        self.event = event
        self._name = name
        _resetObserver = StateObject(wrappedValue: ModelSliceObserver(model) { $0.settingsResetCount })
        _draft = ViewState(initialValue: name.wrappedValue)
        _lastResetCount = ViewState(initialValue: model.settingsResetCount)
    }

    var body: some View {
        let resetCount = resetObserver.state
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
                        wasEditing = false
                        draft = name
                    }
                    .onChange(of: name) { if !editing { draft = $0 } }
                    .onChange(of: editing) { focused in
                        if !focused, model.settingsResetCount == lastResetCount { commit() }
                        wasEditing = focused
                    }
                    .onChange(of: resetCount) { count in
                        lastResetCount = count
                        wasEditing = false
                        editing = false
                        draft = name
                    }
                    .onDisappear {
                        if wasEditing || editing, model.settingsResetCount == lastResetCount { commit() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .winkCommitDashboardEditing)) { _ in
                        if wasEditing || editing, model.settingsResetCount == lastResetCount { commit() }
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

@MainActor
private enum ExcludedAppNameCache {
    private static var names: [String: String] = [:]

    static func displayName(for bundleID: String) -> String {
        if let cached = names[bundleID] { return cached }
        let resolved =
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?
            .deletingPathExtension().lastPathComponent ?? bundleID
        if names.count >= 256 { names.removeAll(keepingCapacity: true) }
        names[bundleID] = resolved
        return resolved
    }
}

private struct PauseAppsSettingsView: View {
    private struct Slice: Equatable {
        let excludedBundleIDs: [String]
        let fullscreenOnlyBundleIDs: Set<String>

        @MainActor init(_ model: AppModel) {
            excludedBundleIDs = model.settings.excludedBundleIDs
            fullscreenOnlyBundleIDs = model.settings.adaptivePause.fullscreenOnlyBundleIDs
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let excludedBundleIDs = observer.state.excludedBundleIDs
        ForEach(excludedBundleIDs, id: \.self) { id in
            let name = ExcludedAppNameCache.displayName(for: id)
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
}
