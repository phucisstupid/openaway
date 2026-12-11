import OpenAwayCore
import SwiftUI

struct BreakOverlayView: View {
    @ObservedObject var model: AppModel
    var sampleKind: BreakKind?

    private var kind: BreakKind {
        sampleKind ?? (model.isPreviewing ? model.previewKind : model.engine.currentBreakKind)
    }
    private var seconds: Int {
        if sampleKind == nil && !model.isPreviewing { return model.engine.remainingSeconds }
        return kind == .long ? model.settings.longBreakDurationMinutes * 60 : model.settings.breakDurationSeconds
    }
    private var message: String { kind == .long ? "Time to stretch." : model.settings.breakMessage }
    private var usesPicture: Bool { model.settings.breakTheme == "blurImage" && model.breakImage != nil }
    private var heading: LocalizedStringKey {
        if sampleKind == nil && model.isPreviewing {
            return kind == .long ? "Long break preview" : "Short break preview"
        }
        return kind == .long ? "Long break" : "Eye break"
    }
    private var headingIcon: String { kind == .long ? "figure.walk" : "eye" }
    private var instruction: LocalizedStringKey {
        kind == .long ? "Stand up and move at a comfortable pace." : "Rest your eyes on something in the distance."
    }
    private var escapeHint: LocalizedStringKey {
        if model.isPreviewing { return "Esc to close preview" }
        return model.escapeArmed ? "Press Esc again to skip" : "Press Esc twice to skip"
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let short = size.height < 500
            let inset: CGFloat = short ? 14 : min(40, size.width * 0.06)
            ZStack {
                if sampleKind != nil && !usesPicture {
                    LinearGradient(
                        colors: [Color(hex: 0x677F9D), Color(hex: 0xA6B4C3), Color(hex: 0x666E86)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    BreakBackgroundView(model: model)
                }
                VStack(spacing: short ? 8 : 18) {
                    clock.font(.system(size: short ? 14 : 18, weight: .medium))
                        .padding(.horizontal, 13).padding(.vertical, 7)
                        .modifier(BreakSurface(cornerRadius: 18))
                    Spacer(minLength: 0)
                    messagePanel(width: size.width - 2 * inset, height: size.height, short: short)
                    Spacer(minLength: 0)
                    if sampleKind == nil {
                        VStack(spacing: 8) {
                            actions.controlSize(short ? .regular : .large)
                            Text(escapeHint)
                                .font(.caption)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
                                .accessibilityAddTraits(model.escapeArmed ? .updatesFrequently : [])
                        }
                    }
                }
                .padding(inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
    }

    private func messagePanel(width: CGFloat, height: CGFloat, short: Bool) -> some View {
        let panelWidth = min(short ? 640 : 860, max(1, width))
        let titleSize = min(short ? 48 : 78, max(30, panelWidth * 0.094))
        return VStack(spacing: short ? 8 : 13) {
            Label(heading, systemImage: headingIcon)
                .font(.system(size: short ? 15 : 19, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.system(size: titleSize, weight: .semibold))
                .lineLimit(short ? 5 : 7).minimumScaleFactor(0.45)
            Text(instruction)
                .font(.system(size: short ? 17 : 24))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider().frame(width: 60)
                .padding(.vertical, short ? 1 : 5)
            Text(timeString(seconds))
                .font(.system(size: short ? 44 : 70, weight: .medium, design: .rounded))
                .monospacedDigit()
                .accessibilityLabel("Time remaining")
                .accessibilityValue(
                    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, min(short ? 24 : 48, panelWidth * 0.07))
        .padding(.vertical, short ? 18 : 32)
        .frame(width: panelWidth)
        .frame(minHeight: min(440, height * 0.46))
        .modifier(BreakSurface(cornerRadius: short ? 24 : 32))
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Label(context.date.formatted(.dateTime.hour().minute()), systemImage: "clock")
                .monospacedDigit()
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if model.isPreviewing {
                Button {
                    model.closePreview()
                } label: {
                    Label("Close preview", systemImage: "xmark")
                }
            } else {
                Button {
                    model.skipBreak()
                } label: {
                    Label {
                        Text("Skip break").bold()
                    } icon: {
                        Image(systemName: "forward")
                    }
                }
                Button {
                    model.snooze(minutes: 5)
                } label: {
                    Label {
                        Text("Snooze 5 min").bold()
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                }
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .breakButtonShape()
    }
}

private struct BreakSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(
                Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            content.nativeGlass(cornerRadius: cornerRadius)
        }
    }
}

/// Inline preview of the break screen using an illustrative background for desktop blur.
struct BreakScreenMiniature: View {
    @ObservedObject var model: AppModel
    let kind: BreakKind

    var body: some View {
        GeometryReader { geometry in
            let height: CGFloat = 352
            let scale = max(0.001, geometry.size.height / height)
            BreakOverlayView(model: model, sampleKind: kind)
                .frame(width: geometry.size.width / scale, height: height)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(kind == .long ? "Long break appearance" : "Short break appearance")
        .accessibilityValue(kind == .long ? "Time to stretch." : model.settings.breakMessage)
    }
}

struct WellnessReminderView: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var hoveredMinutes: Int?
    var body: some View {
        Group {
            if model.isShowingHeadsUp && !model.isReminderPreview {
                headsUp
            } else {
                ReminderSymbol(
                    kind: model.reminderKind, active: model.reminderText != nil,
                    animationStart: model.reminderStartedAt
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.reminderText ?? "Wellness reminder")
                .accessibilityAddTraits(.isImage)
            }
        }
        .padding(14)
        .preferredColorScheme(
            model.settings.appearance == "dark" ? .dark : model.settings.appearance == "light" ? .light : nil
        )
        // The nonactivating panel keeps typing focus elsewhere, but its controls are available.
        .environment(\.controlActiveState, .key)
    }

    private var headsUp: some View {
        let waiting = model.engine.remainingSeconds <= 0
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 15) {
                Image(systemName: waiting ? "pause" : "clock")
                    .font(.system(size: 25, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(
                        LinearGradient(
                            colors: [Color.pink.opacity(0.65), Color.pink], startPoint: .topLeading,
                            endPoint: .bottomTrailing), in: Circle()
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(waiting ? "Waiting for a pause" : timeString(model.engine.remainingSeconds))
                        .font(.system(size: 23, weight: .semibold)).monospacedDigit()
                        .accessibilityLabel(
                            waiting ? "Waiting for a pause" : "Break in \(model.engine.remainingSeconds) seconds")
                    Text(
                        waiting
                            ? "Starts after 3 seconds without typing or mouse activity."
                            : "Almost time. Finish your thought—we’ll wait for a pause."
                    )
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 280, alignment: .leading)
            HStack(spacing: 8) {
                Button("Start now") { model.startBreak(kind: model.engine.currentBreakKind) }
                    .buttonStyle(PrimaryButtonStyle())
                    .brightness(hoveredMinutes == 0 ? hoverBrightness : 0)
                    .onHover { if $0 || hoveredMinutes == 0 { hoveredMinutes = $0 ? 0 : nil } }
                ForEach([1, 5, 15], id: \.self) { minutes in
                    Button("+\(minutes)m") { model.snooze(minutes: minutes) }
                        .buttonStyle(SecondaryButtonStyle())
                        .brightness(hoveredMinutes == minutes ? hoverBrightness : 0)
                        .onHover { if $0 || hoveredMinutes == minutes { hoveredMinutes = $0 ? minutes : nil } }
                        .accessibilityLabel("Snooze \(minutes) minutes")
                }
            }
            .controlSize(.large).breakButtonShape()
            .fixedSize()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: hoveredMinutes)
        }
        .padding(20)
        .nativeGlass(cornerRadius: 28)
        .onDisappear { hoveredMinutes = nil }
    }

    private var hoverBrightness: Double {
        let dark =
            model.settings.appearance == "dark" || (model.settings.appearance == "system" && colorScheme == .dark)
        return dark ? 0.08 : -0.05
    }
}

extension View {
    @ViewBuilder
    fileprivate func breakButtonShape() -> some View {
        if #available(macOS 14.0, *) {
            self.buttonBorderShape(.capsule)
        } else {
            self.buttonBorderShape(.roundedRectangle)
        }
    }
}

private struct ReminderSymbol: View {
    let kind: ReminderKind
    let active: Bool
    let animationStart: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !active || kind == .headsUp)) {
            context in
            let seconds = max(0, context.date.timeIntervalSince(animationStart))
            let eyelidHeight = reduceMotion ? 9 : max(0, 4 + 5 * cos(seconds * 2 * .pi / 0.4))
            let straighten = reduceMotion ? 1 : (1 - cos(min(seconds / 0.8, 1) * .pi)) / 2
            ZStack {
                Circle().fill(Color(hex: 0x291D38).opacity(0.90))
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0xFFA943), Color(hex: 0xF65BB3), Color(hex: 0xDB54D5)],
                            startPoint: .topTrailing, endPoint: .bottomLeading)
                    )
                    .padding(14)
                if kind == .blink {
                    Path { path in
                        for (x, direction) in [(CGFloat(12), CGFloat(1)), (CGFloat(68), CGFloat(-1))] {
                            path.move(to: CGPoint(x: x, y: 24 - eyelidHeight))
                            path.addLine(to: CGPoint(x: x + 18 * direction, y: 24))
                            path.addLine(to: CGPoint(x: x, y: 24 + eyelidHeight))
                        }
                    }
                    .stroke(Color(hex: 0x39223F), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                    .frame(width: 80, height: 48)
                } else if kind == .posture {
                    ZStack {
                        Path { path in
                            path.move(to: CGPoint(x: 20, y: 36))
                            path.addLine(to: CGPoint(x: 20, y: 62))
                            path.addLine(to: CGPoint(x: 51, y: 62))
                            path.move(to: CGPoint(x: 24, y: 62))
                            path.addLine(to: CGPoint(x: 24, y: 78))
                        }
                        .stroke(
                            Color(hex: 0x39223F).opacity(0.55),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        Path { path in
                            path.addEllipse(
                                in: CGRect(x: 43.5 - 16 * straighten, y: 11.5 - 6 * straighten, width: 15, height: 15))
                        }
                        .fill(Color(hex: 0x39223F))
                        Path { path in
                            path.move(to: CGPoint(x: 49 - 16 * straighten, y: 29 - 6 * straighten))
                            path.addCurve(
                                to: CGPoint(x: 34, y: 55),
                                control1: CGPoint(x: 42 - 10 * straighten, y: 36),
                                control2: CGPoint(x: 26 + 8 * straighten, y: 45))
                            path.addLine(to: CGPoint(x: 60, y: 55))
                            path.addLine(to: CGPoint(x: 60, y: 78))
                            path.addLine(to: CGPoint(x: 68, y: 78))
                            path.move(to: CGPoint(x: 44 - 10 * straighten, y: 35 - 5 * straighten))
                            path.addLine(to: CGPoint(x: 49 - 5 * straighten, y: 46))
                            path.addLine(to: CGPoint(x: 61, y: 46))
                        }
                        .stroke(
                            Color(hex: 0x39223F), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    }
                    .frame(width: 88, height: 88)
                } else {
                    Image(systemName: "leaf").font(.system(size: 46, weight: .medium))
                        .foregroundStyle(Color(hex: 0x39223F))
                }
            }
            .frame(width: 160, height: 160)
        }
    }
}
