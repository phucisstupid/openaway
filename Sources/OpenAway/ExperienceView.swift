import OpenAwayCore
import SwiftUI

struct ExperienceView: View {
    @ObservedObject var model: AppModel
    @ViewState private var previewKind = BreakKind.short
    @ViewState private var screens = NSScreen.screens
    @ViewState private var messageDraft = ""
    @ViewState private var longMessageDraft = ""
    @ViewState private var focusedMessage: BreakKind?
    @ViewState private var lastResetCount = 0
    @FocusState private var messageFocus: BreakKind?

    var body: some View {
        Section("Break screen") {
            preview
            displayPicker
            Picker("Timer", selection: $model.settings.breakPresentation.timer) {
                Text("Countdown").tag(BreakPresentationSettings.Timer.countdown)
                Text("Progress bar").tag(BreakPresentationSettings.Timer.progress)
                Text("Hidden").tag(BreakPresentationSettings.Timer.hidden)
            }
            Toggle("Show time of day", isOn: $model.settings.breakPresentation.showsClock)
            Toggle("Show message", isOn: $model.settings.breakPresentation.showsTitle)
            Group {
                TextField("Eye break", text: $messageDraft, prompt: Text("Look into the distance"))
                    .textFieldStyle(.roundedBorder).focused($messageFocus, equals: .short)
                    .onSubmit { saveMessage(.short) }
                TextField("Long break", text: $longMessageDraft, prompt: Text("Stand up and stretch"))
                    .textFieldStyle(.roundedBorder).focused($messageFocus, equals: .long)
                    .onSubmit { saveMessage(.long) }
            }
            .disabled(!model.settings.breakPresentation.showsTitle)
            LabeledContent("Background") {
                Picker("Background", selection: $model.settings.breakTheme) {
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
            if let focusedMessage, model.settingsResetCount == lastResetCount { saveMessage(focusedMessage) }
        }
        .onChange(of: messageFocus) { current in
            if let focusedMessage, model.settingsResetCount == lastResetCount { saveMessage(focusedMessage) }
            focusedMessage = current
            if let current { previewKind = current }
        }
        .onChange(of: model.settings.breakMessage) { value in messageDraft = value }
        .onChange(of: model.settings.breakPresentation.longBreakMessage) { value in longMessageDraft = value }
        .onChange(of: model.settingsResetCount) { count in
            lastResetCount = count
            focusedMessage = nil
            messageFocus = nil
            messageDraft = model.settings.breakMessage
            longMessageDraft = model.settings.breakPresentation.longBreakMessage
        }
    }

    private var preview: some View {
        VStack {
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
                        if let focusedMessage { saveMessage(focusedMessage) }
                        model.previewBreak(kind: previewKind)
                    }
                } label: {
                    Label(
                        model.isPreviewing ? "Close Preview" : "Preview",
                        systemImage: model.isPreviewing ? "xmark" : "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(
                    model.isPreviewing
                        ? "Close preview" : previewKind == .short ? "Preview eye break" : "Preview long break"
                )
                .disabled(!model.isPreviewing && (model.isQuietForRecording || model.engine.phase == .resting))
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

    private var displayChoices: [(id: String, name: String)] {
        let valid = screens.compactMap { screen in
            screen.preferenceID.map { (id: $0, name: screen.localizedName) }
        }
        var counts: [String: Int] = [:]
        for entry in valid { counts[entry.name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return valid.map { entry in
            guard (counts[entry.name] ?? 0) > 1 else { return entry }
            let index = (seen[entry.name] ?? 0) + 1
            seen[entry.name] = index
            return (id: entry.id, name: "\(entry.name) (\(index))")
        }
    }

    private var displayPicker: some View {
        let choices = displayChoices
        return Picker("Display", selection: $model.settings.breakPresentation.display) {
            Text("All displays").tag("all")
            Text("Active display").tag("active")
            ForEach(choices, id: \.id) { choice in
                Text(choice.name).tag(choice.id)
            }
            let selected = model.settings.breakPresentation.display
            if selected != "all" && selected != "active" && !choices.contains(where: { $0.id == selected }) {
                Text("Disconnected display").tag(selected)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) {
            _ in
            screens = NSScreen.screens
        }
    }

    private var pictureControls: some View {
        let usesPicture = model.settings.breakTheme == "blurImage"
        return Group {
            LabeledContent {
                HStack {
                    Button(model.breakImage == nil ? "Choose Image…" : "Change Image…") {
                        model.chooseBreakImage()
                    }
                    if model.settings.breakImagePath != nil {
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
                    if model.breakImage != nil, let name = model.settings.breakImageName {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(name)
                    } else if usesPicture {
                        Text(
                            model.settings.breakImagePath == nil
                                ? "Using desktop blur until you choose an image."
                                : "Image unavailable. Using desktop blur."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            if let error = model.breakImageError, usesPicture {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Image blur") {
                HStack {
                    Text("None").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(value: $model.settings.breakImageBlurRadius, in: 0...80)
                        .accessibilityLabel("Image blur")
                        .accessibilityValue(
                            "\(model.settings.breakImageBlurRadius.formatted(.number.precision(.fractionLength(0)))) points"
                        )
                    Text("Strong").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: 220)
            }
            .accessibilityElement(children: .contain)
            .disabled(model.breakImage == nil)
        }
        .disabled(!usesPicture)
    }

    private func saveMessage(_ kind: BreakKind) {
        if kind == .short {
            model.settings.breakMessage = messageDraft
            messageDraft = model.settings.breakMessage
        } else {
            model.settings.breakPresentation.longBreakMessage = longMessageDraft
            longMessageDraft = model.settings.breakPresentation.longBreakMessage
        }
    }
}
