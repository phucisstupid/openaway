import SwiftUI
import WinkCore

@MainActor
@ViewBuilder
private func breakCountdownText(_ seconds: Int, compact: Bool, animate: Bool) -> some View {
    let countdown = Text(timeString(seconds))
        .font(.system(size: compact ? 54 : 88, weight: .light, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .layoutPriority(1)
        .accessibilityLabel("Time remaining")
        .accessibilityValue(spokenDuration(seconds))
    if #available(macOS 14.0, *), animate {
        countdown
            .contentTransition(.numericText(countsDown: true))
            .animation(.default, value: seconds)
    } else {
        countdown
    }
}

private struct BreakCountdownLeaf: View {
    let compact: Bool
    let animate: Bool
    @StateObject private var secondsObserver: ModelSliceObserver<Int>

    init(model: AppModel, compact: Bool, animate: Bool) {
        self.compact = compact
        self.animate = animate
        _secondsObserver = StateObject(wrappedValue: ModelSliceObserver(model) { $0.engine.remainingSeconds })
    }

    var body: some View {
        breakCountdownText(secondsObserver.state, compact: compact, animate: animate)
    }
}

private struct BreakEscapeHintLeaf: View {
    let holding: Bool
    let isPreviewing: Bool
    let reduceMotion: Bool
    let contrast: ColorSchemeContrast
    @StateObject private var escapeObserver: ModelSliceObserver<Bool>

    init(model: AppModel, holding: Bool, isPreviewing: Bool, reduceMotion: Bool, contrast: ColorSchemeContrast) {
        self.holding = holding
        self.isPreviewing = isPreviewing
        self.reduceMotion = reduceMotion
        self.contrast = contrast
        _escapeObserver = StateObject(wrappedValue: ModelSliceObserver(model) { $0.escapeArmed })
    }

    var body: some View {
        let armed = escapeObserver.state
        let hint: String =
            if isPreviewing {
                "Esc to close preview"
            } else if armed {
                holding ? "Press Esc again to end" : "Press Esc again to skip"
            } else {
                holding ? "Press Esc twice to end" : "Press Esc twice to skip"
            }
        Text(hint)
            .font(.callout.weight(armed ? .semibold : .regular))
            .foregroundStyle(.white)
            .opacity(armed || contrast == .increased ? 1 : 0.8)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: armed)
    }
}

struct BreakOverlayView: View {
    private enum OverlaySlice: Equatable {
        case sample(
            showsClock: Bool, showsTitle: Bool, breakMessage: String, longBreakMessage: String,
            breakDurationSeconds: Int, longBreakDurationMinutes: Int)
        case live(
            isPreviewing: Bool, previewBreakKind: BreakKind, currentBreakKind: BreakKind,
            isHoldingCompletedBreak: Bool, isStrictBreak: Bool, showsClock: Bool, showsTitle: Bool,
            displayBreakMessage: String, canSnooze: Bool, previewDurationSeconds: Int)

        @MainActor init(_ model: AppModel, isSample: Bool) {
            let settings = model.settings
            let presentation = settings.breakPresentation
            if isSample {
                self = .sample(
                    showsClock: presentation.showsClock,
                    showsTitle: presentation.showsTitle,
                    breakMessage: settings.breakMessage,
                    longBreakMessage: presentation.longBreakMessage,
                    breakDurationSeconds: settings.breakDurationSeconds,
                    longBreakDurationMinutes: settings.longBreakDurationMinutes
                )
            } else {
                let kind = model.isPreviewing ? model.previewBreakKind : model.engine.currentBreakKind
                let previewSeconds =
                    kind == .long ? settings.longBreakDurationMinutes * 60 : settings.breakDurationSeconds
                self = .live(
                    isPreviewing: model.isPreviewing,
                    previewBreakKind: model.previewBreakKind,
                    currentBreakKind: model.engine.currentBreakKind,
                    isHoldingCompletedBreak: model.engine.isHoldingCompletedBreak,
                    isStrictBreak: model.engine.isStrictBreak,
                    showsClock: presentation.showsClock,
                    showsTitle: presentation.showsTitle,
                    displayBreakMessage: model.displayBreakMessage,
                    canSnooze: model.canSnooze,
                    previewDurationSeconds: previewSeconds
                )
            }
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<OverlaySlice>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    var sampleKind: BreakKind?

    init(model: AppModel, sampleKind: BreakKind? = nil) {
        self.model = model
        self.sampleKind = sampleKind
        let isSample = sampleKind != nil
        _observer = StateObject(wrappedValue: ModelSliceObserver(model) { OverlaySlice($0, isSample: isSample) })
    }

    private var kind: BreakKind {
        sampleKind ?? (model.isPreviewing ? model.previewBreakKind : model.engine.currentBreakKind)
    }
    private var defaultDurationSeconds: Int {
        kind == .long ? model.settings.longBreakDurationMinutes * 60 : model.settings.breakDurationSeconds
    }
    private var live: Bool { sampleKind == nil && !model.isPreviewing }
    private var holding: Bool { live && model.engine.isHoldingCompletedBreak }
    private var strict: Bool { live && model.engine.isStrictBreak }
    private var message: String {
        if holding { return "Break complete" }
        guard sampleKind != nil else { return model.displayBreakMessage }
        return kind == .long ? model.settings.breakPresentation.longBreakMessage : model.settings.breakMessage
    }

    var body: some View {
        let _ = observer.state
        GeometryReader { geometry in
            let size = geometry.size
            let compact = size.height < 500
            let width = min(960, size.width)
            VStack {
                if model.settings.breakPresentation.showsClock {
                    clock(compact: compact)
                } else {
                    Spacer().frame(maxHeight: .infinity)
                }

                VStack {
                    if strict {
                        Label("Strict break", systemImage: "lock.fill")
                            .font(compact ? .headline : .title3)
                    }
                    if holding || model.settings.breakPresentation.showsTitle {
                        Text(message)
                            .font(.system(size: min(compact ? 38 : 56, width * 0.075), weight: .medium))
                            .multilineTextAlignment(.center)
                            .lineLimit(compact ? 4 : 6)
                            .minimumScaleFactor(0.35)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !holding {
                        if live {
                            BreakCountdownLeaf(model: model, compact: compact, animate: !reduceMotion)
                        } else {
                            breakCountdownText(defaultDurationSeconds, compact: compact, animate: false)
                        }
                    }
                }
                .frame(width: width)
                .foregroundStyle(.white)

                if !strict && sampleKind == nil {
                    VStack {
                        breakActions(compact: compact)
                        BreakEscapeHintLeaf(
                            model: model, holding: holding, isPreviewing: model.isPreviewing,
                            reduceMotion: reduceMotion, contrast: contrast)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                } else {
                    Spacer().frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .scenePadding()
        .background {
            BreakBackgroundView(model: model, isSample: sampleKind != nil)
                .equatable()
                .ignoresSafeArea()
        }
    }

    private func clock(compact: Bool) -> some View {
        TimelineView(.everyMinute) { context in
            let time = Text(context.date, format: .dateTime.hour().minute())
            Label {
                time.monospacedDigit()
            } icon: {
                Image(systemName: "clock")
            }
            .font(compact ? .title2 : .title)
            .fontWeight(.medium)
            .foregroundStyle(.white)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Current time")
            .accessibilityValue(time)
        }
        .padding(.top)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func breakActions(compact: Bool) -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26, *) {
                GlassEffectContainer {
                    actions.controlSize(compact ? .regular : .extraLarge)
                }
            } else {
                actions.controlSize(compact ? .regular : .large)
            }
        #else
            actions.controlSize(compact ? .regular : .large)
        #endif
    }

    private var actions: some View {
        HStack {
            if model.isPreviewing {
                Button("Close Preview") { model.closePreview() }
            } else if holding {
                Button("End Break") { model.endHeldBreak() }
            } else {
                Button("Snooze 5 min") { model.snooze(minutes: 5) }
                    .accessibilityLabel("Snooze for 5 minutes")
                    .disabled(!model.canSnooze)
                Button("Skip Break") { model.skipBreak() }
            }
        }
        .buttonStyle(BreakButtonStyle())
        .environment(\.colorScheme, .dark)
    }
}

/// A scaled, noninteractive preview of the full-screen break.
struct BreakScreenMiniature: View {
    private struct Slice: Equatable {
        let showsTitle: Bool
        let showsClock: Bool
        let breakMessage: String
        let longBreakMessage: String
        let breakDurationSeconds: Int
        let longBreakDurationMinutes: Int

        @MainActor init(_ model: AppModel) {
            let settings = model.settings
            let presentation = settings.breakPresentation
            showsTitle = presentation.showsTitle
            showsClock = presentation.showsClock
            breakMessage = settings.breakMessage
            longBreakMessage = presentation.longBreakMessage
            breakDurationSeconds = settings.breakDurationSeconds
            longBreakDurationMinutes = settings.longBreakDurationMinutes
        }
    }

    let model: AppModel
    let kind: BreakKind
    @StateObject private var observer: ModelSliceObserver<Slice>

    init(model: AppModel, kind: BreakKind) {
        self.model = model
        self.kind = kind
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        GeometryReader { geometry in
            let height: CGFloat = 352
            let scale = max(0.001, geometry.size.height / height)
            let width = geometry.size.width / scale
            BreakOverlayView(model: model, sampleKind: kind)
                .frame(width: width, height: height)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(kind == .long ? "Long break appearance" : "Eye break appearance")
        .accessibilityValue(accessibleAppearance)
    }

    private var accessibleAppearance: String {
        let state = observer.state
        var parts: [String] = []
        if state.showsTitle {
            parts.append(kind == .long ? state.longBreakMessage : state.breakMessage)
        }
        let seconds = kind == .long ? state.longBreakDurationMinutes * 60 : state.breakDurationSeconds
        parts.append("Countdown, \(spokenDuration(seconds))")
        if state.showsClock { parts.append("Time of day shown") }
        return parts.joined(separator: ", ")
    }
}

private struct HeadsUpLeaf: View {
    // Observes `AppModel` directly so SwiftUI invalidates synchronously before
    // `AppDelegate.sizeReminderPanel` measures `fittingSize` on heads-up text
    // transitions (for example "Eye break in 1s" -> "Waiting for a pause").
    // Mounted only while the warning panel is showing; `WellnessReminderView`
    // isolates all non-heads-up states via `ModelSliceObserver`.
    @ObservedObject var model: AppModel
    let onCorner: (CGFloat) -> Void

    var body: some View {
        let status = model.timerStatus()
        let seconds = model.engine.remainingSeconds
        VStack(alignment: .leading) {
            HStack {
                Image(systemName: status.symbol)
                    .font(.title)
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(seconds > 0 ? "\(status.title) in \(seconds)s" : status.title)
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityLabel(status.spokenSummary)
                        .accessibilityAddTraits(.isHeader)
                    Text("Starts after 3 seconds without input.")
                        .font(.subheadline)
                }
            }
            HStack {
                ControlGroup {
                    ForEach([1, 5, 15], id: \.self) { minutes in
                        Button("+\(minutes) min") { model.snooze(minutes: minutes) }
                            .accessibilityLabel("Snooze for \(spokenDuration(minutes * 60))")
                    }
                }
                .disabled(!model.canSnooze)
                Button("Start Now") { model.startNextBreak() }
                    .buttonStyle(BreakButtonStyle(prominent: true))
            }
            .controlSize(.large)
            .onGeometryChange(for: CGFloat.self, of: WellnessReminderView.leadingCorner, action: onCorner)
        }
        .fixedSize()
    }
}

struct WellnessReminderView: View {
    private struct Slice: Equatable {
        let isWarning: Bool
        let reminderKind: ReminderKind
        let appearance: WellnessReminderAppearance

        @MainActor init(_ model: AppModel) {
            isWarning = model.isShowingHeadsUp && !model.isReminderPreview
            reminderKind = model.reminderKind
            appearance = model.wellnessAppearance(for: model.reminderKind)
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var cornerRadius = ViewSpacing.standardDistance(along: .horizontal)

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        Group {
            if state.isWarning {
                HeadsUpLeaf(model: model) { cornerRadius = $0 }
            } else {
                wellnessReminder(kind: state.reminderKind, appearance: state.appearance)
            }
        }
        .padding()
        .coordinateSpace(name: "reminder")
        .modifier(ReminderSurface(cornerRadius: cornerRadius))
        .padding()
        // Keep controls legible in the nonactivating panel.
        .environment(\.controlActiveState, .key)
    }

    // A borderless panel has no parent corners. Align its curve with the
    // padded leading symbol or the end of the native large control group.
    @Sendable fileprivate nonisolated static func leadingCorner(_ proxy: GeometryProxy) -> CGFloat {
        let frame = proxy.frame(in: .named("reminder"))
        return frame.minX + frame.height / 2
    }

    private func wellnessReminder(kind: ReminderKind, appearance: WellnessReminderAppearance) -> some View {
        let scale = appearance.size.scale
        let custom: Bool
        if case .custom = kind {
            custom = true
        } else {
            custom = false
        }
        return HStack {
            wellnessIcon(for: kind, scale: scale)
                .onGeometryChange(for: CGFloat.self, of: Self.leadingCorner) { cornerRadius = $0 }
            Text(kind.message)
                .font(.system(size: 14 * scale, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: custom ? 320 * scale : nil)
        .fixedSize(horizontal: !custom, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func wellnessIcon(for kind: ReminderKind, scale: CGFloat) -> some View {
        switch kind {
        case .custom(let reminder):
            Image(systemName: reminder.resolvedIcon)
                .font(.system(size: 20 * scale))
                .accessibilityHidden(true)
        case .posture:
            WellnessIcon(kind: .posture, size: 22 * scale)
        case .blink, .headsUp:
            WellnessIcon(kind: .blink, size: 22 * scale)
        }
    }
}
