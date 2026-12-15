import OpenAwayCore
import SwiftUI

struct ExperienceView: View {
    @ObservedObject var model: AppModel
    @ViewState private var previewKind = BreakKind.short
    @ViewState private var messageDraft = ""
    @FocusState private var messageFocused: Bool

    var body: some View {
        Section("Break screen") {
            preview
            TextField("Break message", text: $messageDraft)
                .textFieldStyle(.roundedBorder).focused($messageFocused)
                .onSubmit { saveMessage() }
                .onChange(of: messageFocused) { focused in if !focused { saveMessage() } }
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
        .onAppear { messageDraft = model.settings.breakMessage }
        .onDisappear { saveMessage() }
        .onChange(of: model.settings.breakMessage) { value in messageDraft = value }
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
                        saveMessage()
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
                .disabled(!model.isPreviewing && model.engine.phase == .resting)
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
                    Slider(value: $model.settings.breakImageBlurRadius, in: 0...80)
                        .accessibilityLabel("Image blur")
                        .accessibilityValue(
                            "\(model.settings.breakImageBlurRadius.formatted(.number.precision(.fractionLength(0)))) points"
                        )
                    Text("Strong").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 220)
            }
            .accessibilityElement(children: .contain)
            .disabled(model.breakImage == nil)
        }
        .disabled(!usesPicture)
    }

    private func saveMessage() {
        guard messageDraft != model.settings.breakMessage else { return }
        model.settings.breakMessage = messageDraft
        messageDraft = model.settings.breakMessage
    }
}
