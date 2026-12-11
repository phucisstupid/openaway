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
            TextField("Break message", text: $messageDraft)
                .textFieldStyle(.roundedBorder).focused($messageFocused)
                .onSubmit { saveMessage() }
                .onChange(of: messageFocused) { focused in if !focused { saveMessage() } }
        }
        .onAppear { messageDraft = model.settings.breakMessage }
        .onDisappear { saveMessage() }
        .onChange(of: model.settings.breakMessage) { value in messageDraft = value }
    }

    private var preview: some View {
        VStack(spacing: 12) {
            BreakScreenMiniature(model: model, kind: previewKind)
                .frame(maxWidth: .infinity)
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack(spacing: 12) {
                Picker("Preview break type", selection: $previewKind) {
                    Text("Short break").tag(BreakKind.short)
                    Text("Long break").tag(BreakKind.long)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer(minLength: 4)
                Button {
                    if model.isPreviewing {
                        model.closePreview()
                    } else {
                        saveMessage()
                        model.previewBreak(kind: previewKind)
                    }
                } label: {
                    Label(
                        model.isPreviewing ? "Close preview" : "Preview",
                        systemImage: model.isPreviewing ? "xmark" : "play.fill")
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel(
                    model.isPreviewing
                        ? "Close preview" : previewKind == .short ? "Preview short break" : "Preview long break"
                )
                .disabled(!model.isPreviewing && model.engine.phase == .resting)
            }
            .padding(.horizontal, 3)
        }
        .padding(.vertical, 3)
        .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
    }

    private var pictureControls: some View {
        let usesPicture = model.settings.breakTheme == "blurImage"
        return Group {
            LabeledContent {
                HStack(spacing: 8) {
                    Button(model.breakImage == nil ? "Choose image…" : "Change image…") {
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
                VStack(alignment: .leading, spacing: 3) {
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
            if let error = model.breakImageError, usesPicture {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Image blur") {
                HStack(spacing: 8) {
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
            .disabled(model.breakImage == nil)
        }
        .disabled(!usesPicture)
    }

    private func saveMessage() {
        model.settings.breakMessage = messageDraft
        messageDraft = model.settings.breakMessage
    }
}
