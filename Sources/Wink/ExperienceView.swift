import SwiftUI
import WinkCore

struct ExperienceView: View {
    private struct DisplayChoice: Identifiable, Equatable {
        let id: String
        let name: String
    }

    private struct Slice: Equatable {
        let showsClock: Bool
        let showsTitle: Bool
        let breakMessage: String
        let longBreakMessage: String
        let display: String
        let breakTheme: String
        let breakImagePath: String?
        let breakImageName: String?
        let hasBreakImage: Bool
        let breakImageError: String?
        let isPreviewing: Bool
        let isQuietForRecording: Bool
        let isResting: Bool
        let settingsResetCount: Int

        @MainActor init(_ model: AppModel) {
            let presentation = model.settings.breakPresentation
            showsClock = presentation.showsClock
            showsTitle = presentation.showsTitle
            breakMessage = model.settings.breakMessage
            longBreakMessage = presentation.longBreakMessage
            display = presentation.display
            breakTheme = model.settings.breakTheme
            breakImagePath = model.settings.breakImagePath
            breakImageName = model.settings.breakImageName
            hasBreakImage = model.breakImage != nil
            breakImageError = model.breakImageError
            isPreviewing = model.isPreviewing
            isQuietForRecording = model.isQuietForRecording
            isResting = model.engine.phase == .resting
            settingsResetCount = model.settingsResetCount
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var previewKind = BreakKind.short
    @ViewState private var displayChoices = ExperienceView.makeDisplayChoices()
    @ViewState private var messageDraft: String
    @ViewState private var longMessageDraft: String
    @ViewState private var focusedMessage: BreakKind?
    @ViewState private var lastResetCount: Int
    @FocusState private var messageFocus: BreakKind?

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
        _messageDraft = ViewState(initialValue: model.settings.breakMessage)
        _longMessageDraft = ViewState(initialValue: model.settings.breakPresentation.longBreakMessage)
        _lastResetCount = ViewState(initialValue: model.settingsResetCount)
    }

    var body: some View {
        let state = observer.state
        Section("Break screen") {
            preview
            displayPicker
            Toggle("Show time of day", isOn: model.settingsBinding(\.breakPresentation.showsClock))
            Toggle("Show message", isOn: model.settingsBinding(\.breakPresentation.showsTitle))
            Group {
                TextField("Eye break", text: $messageDraft, prompt: Text("Look into the distance"))
                    .textFieldStyle(.roundedBorder).focused($messageFocus, equals: .short)
                    .onSubmit { saveMessage(.short) }
                TextField("Long break", text: $longMessageDraft, prompt: Text("Stand up and stretch"))
                    .textFieldStyle(.roundedBorder).focused($messageFocus, equals: .long)
                    .onSubmit { saveMessage(.long) }
            }
            .disabled(!state.showsTitle)
            LabeledContent("Background") {
                Picker("Background", selection: model.settingsBinding(\.breakTheme)) {
                    Text("Blur Desktop").tag("blur")
                    Text("Image").tag("blurImage")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }
            pictureControls
        }
        .onAppear {
            lastResetCount = model.settingsResetCount
            messageDraft = model.settings.breakMessage
            longMessageDraft = model.settings.breakPresentation.longBreakMessage
        }
        .onDisappear {
            if let active = focusedMessage ?? messageFocus, model.settingsResetCount == lastResetCount {
                saveMessage(active)
            }
        }
        .onChange(of: messageFocus) { current in
            if let focusedMessage, model.settingsResetCount == lastResetCount { saveMessage(focusedMessage) }
            focusedMessage = current
            if let current { previewKind = current }
        }
        .onChange(of: state.breakMessage) { value in messageDraft = value }
        .onChange(of: state.longBreakMessage) { value in longMessageDraft = value }
        .onChange(of: state.settingsResetCount) { count in
            lastResetCount = count
            focusedMessage = nil
            messageFocus = nil
            messageDraft = model.settings.breakMessage
            longMessageDraft = model.settings.breakPresentation.longBreakMessage
        }
        .onReceive(NotificationCenter.default.publisher(for: .winkCommitDashboardEditing)) { _ in
            if let active = focusedMessage ?? messageFocus, model.settingsResetCount == lastResetCount {
                saveMessage(active)
            }
        }
    }

    private var preview: some View {
        let state = observer.state
        return VStack {
            previewImage
            HStack {
                Picker("Preview break type", selection: $previewKind) {
                    Text("Eye break").tag(BreakKind.short)
                    Text("Long break").tag(BreakKind.long)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
                Button {
                    if model.isPreviewing {
                        model.closePreview()
                    } else {
                        if let active = focusedMessage ?? messageFocus, model.settingsResetCount == lastResetCount {
                            saveMessage(active)
                        }
                        model.previewBreak(kind: previewKind)
                    }
                } label: {
                    Label(
                        state.isPreviewing ? "Close Preview" : "Preview",
                        systemImage: state.isPreviewing ? "xmark" : "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(
                    state.isPreviewing
                        ? "Close preview" : previewKind == .short ? "Preview eye break" : "Preview long break"
                )
                .disabled(!state.isPreviewing && (state.isQuietForRecording || state.isResting))
            }
        }
    }

    @ViewBuilder private var previewImage: some View {
        let image = BreakScreenMiniature(model: model, kind: previewKind)
            .frame(maxWidth: .infinity)
            .frame(height: 146)
        // A grouped form doesn't expose its section shape to the preview.
        let container = RoundedRectangle(
            cornerRadius: ViewSpacing.standardDistance(along: .horizontal), style: .continuous)
        #if compiler(>=6.2)
            if #available(macOS 26, *) {
                image.clipShape(.rect(corners: .concentric)).containerShape(container)
            } else {
                image.clipShape(container)
            }
        #else
            image.clipShape(container)
        #endif
    }

    private static func makeDisplayChoices() -> [DisplayChoice] {
        let valid = NSScreen.screens.compactMap { screen in
            screen.preferenceID.map { DisplayChoice(id: $0, name: screen.localizedName) }
        }
        var counts: [String: Int] = [:]
        for entry in valid { counts[entry.name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return valid.map { entry in
            guard (counts[entry.name] ?? 0) > 1 else { return entry }
            let index = (seen[entry.name] ?? 0) + 1
            seen[entry.name] = index
            return DisplayChoice(id: entry.id, name: "\(entry.name) (\(index))")
        }
    }

    private var displayPicker: some View {
        let selected = observer.state.display
        return Picker("Display", selection: model.settingsBinding(\.breakPresentation.display)) {
            Text("All displays").tag("all")
            Text("Active display").tag("active")
            ForEach(displayChoices) { choice in
                Text(choice.name).tag(choice.id)
            }
            if selected != "all" && selected != "active" && !displayChoices.contains(where: { $0.id == selected }) {
                Text("Disconnected display").tag(selected)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) {
            _ in
            displayChoices = Self.makeDisplayChoices()
        }
    }

    private var pictureControls: some View {
        let state = observer.state
        let usesPicture = state.breakTheme == "blurImage"
        return Group {
            LabeledContent {
                HStack {
                    Button(state.hasBreakImage ? "Change Image…" : "Choose Image…") {
                        model.chooseBreakImage()
                    }
                    if state.breakImagePath != nil {
                        Button {
                            model.removeBreakImage()
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove image").accessibilityLabel("Remove image")
                    }
                }
            } label: {
                VStack(alignment: .leading) {
                    Text("Image")
                    if state.hasBreakImage, let name = state.breakImageName {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(name)
                    } else if usesPicture {
                        Text(
                            state.breakImagePath == nil
                                ? "Using desktop blur until you choose an image."
                                : "Image unavailable. Using desktop blur."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            if let error = state.breakImageError, usesPicture {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            BreakImageBlurControl(model: model)
                .disabled(!state.hasBreakImage)
        }
        .disabled(!usesPicture)
    }

    private func saveMessage(_ kind: BreakKind) {
        if kind == .short {
            guard messageDraft != model.settings.breakMessage else { return }
            model.settings.breakMessage = messageDraft
            messageDraft = model.settings.breakMessage
        } else {
            guard longMessageDraft != model.settings.breakPresentation.longBreakMessage else { return }
            model.settings.breakPresentation.longBreakMessage = longMessageDraft
            longMessageDraft = model.settings.breakPresentation.longBreakMessage
        }
    }
}

private struct BreakImageBlurControl: View {
    let model: AppModel
    @StateObject private var blurObserver: ModelSliceObserver<Double>

    init(model: AppModel) {
        self.model = model
        _blurObserver = StateObject(wrappedValue: ModelSliceObserver(model) { $0.settings.breakImageBlurRadius })
    }

    var body: some View {
        let blurRadius = blurObserver.state
        LabeledContent("Image blur") {
            HStack {
                Text("None").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(
                    value: model.settingsBinding(\.breakImageBlurRadius), in: 0...80,
                    onEditingChanged: { model.setSliderEditing($0) }
                )
                .accessibilityLabel("Image blur")
                .accessibilityValue(
                    blurRadius == 0
                        ? "None"
                        : "\(blurRadius.formatted(.number.precision(.fractionLength(0)))) points"
                )
                Text("Strong").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: 220)
        }
        .accessibilityElement(children: .contain)
        .onDisappear { model.setSliderEditing(false) }
    }
}
