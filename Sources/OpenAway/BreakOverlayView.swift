import OpenAwayCore
import SwiftUI

struct BreakOverlayView: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    var sampleKind: BreakKind?

    private var kind: BreakKind {
        sampleKind ?? (model.isPreviewing ? model.previewBreakKind : model.engine.currentBreakKind)
    }
    private var seconds: Int {
        if sampleKind == nil && !model.isPreviewing { return model.engine.remainingSeconds }
        return kind == .long ? model.settings.longBreakDurationMinutes * 60 : model.settings.breakDurationSeconds
    }
    private var live: Bool { sampleKind == nil && !model.isPreviewing }
    private var holding: Bool { live && model.engine.isHoldingCompletedBreak }
    private var strict: Bool { live && model.engine.isStrictBreak }
    private var timerStyle: BreakPresentationSettings.Timer {
        strict ? .countdown : model.settings.breakPresentation.timer
    }
    private var message: String {
        if holding { return "Break complete" }
        if !model.settings.breakPresentation.showsTitle { return kind == .long ? "Long break" : "Eye break" }
        guard sampleKind != nil else { return model.displayBreakMessage }
        return kind == .long ? model.settings.breakPresentation.longBreakMessage : model.settings.breakMessage
    }
    private var escapeHint: String {
        if model.isPreviewing { return "Esc to close preview" }
        if model.escapeArmed { return holding ? "Press Esc again to end" : "Press Esc again to skip" }
        return holding ? "Press Esc twice to end" : "Press Esc twice to skip"
    }

    var body: some View {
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
                    if holding || model.settings.breakPresentation.showsTitle || timerStyle == .hidden {
                        Text(message)
                            .font(.system(size: min(compact ? 38 : 56, width * 0.075), weight: .medium))
                            .multilineTextAlignment(.center)
                            .lineLimit(compact ? 4 : 6)
                            .minimumScaleFactor(0.35)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !holding { timer(compact: compact) }
                }
                .frame(width: width)
                .foregroundStyle(.white)

                if !strict && sampleKind == nil {
                    VStack {
                        breakActions(compact: compact)
                        Text(escapeHint)
                            .font(.callout.weight(model.escapeArmed ? .semibold : .regular))
                            .foregroundStyle(.white)
                            .opacity(model.escapeArmed || contrast == .increased ? 1 : 0.8)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: model.escapeArmed)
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

    @ViewBuilder
    private func timer(compact: Bool) -> some View {
        switch timerStyle {
        case .countdown:
            let countdown = Text(timeString(seconds))
                .font(.system(size: compact ? 54 : 88, weight: .light, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .layoutPriority(1)
                .accessibilityLabel("Time remaining")
                .accessibilityValue(spokenDuration(seconds))
            if #available(macOS 14.0, *), live, !reduceMotion {
                countdown
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.default, value: seconds)
            } else {
                countdown
            }
        case .progress:
            ProgressView(value: live ? model.engine.progress : 0.5)
                .progressViewStyle(.linear)
                .tint(.white)
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: 240)
                .accessibilityLabel(live ? "Time remaining" : "Progress bar preview")
                .accessibilityValue(live ? spokenDuration(seconds) : "")
        case .hidden:
            EmptyView()
        }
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
    @ObservedObject var model: AppModel
    let kind: BreakKind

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
        let settings = model.settings
        let presentation = settings.breakPresentation
        var parts: [String] = []
        if presentation.showsTitle {
            parts.append(kind == .long ? presentation.longBreakMessage : settings.breakMessage)
        }
        switch presentation.timer {
        case .countdown:
            let seconds = kind == .long ? settings.longBreakDurationMinutes * 60 : settings.breakDurationSeconds
            parts.append("Countdown, \(spokenDuration(seconds))")
        case .progress:
            parts.append("Progress bar")
        case .hidden:
            parts.append("Timer hidden")
        }
        if presentation.showsClock { parts.append("Time of day shown") }
        return parts.joined(separator: ", ")
    }
}

struct WellnessReminderView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var cornerRadius = ViewSpacing.standardDistance(along: .horizontal)

    var body: some View {
        let isWarning = model.isShowingHeadsUp && !model.isReminderPreview
        let isBuiltInWellness = !isWarning && (model.reminderKind == .blink || model.reminderKind == .posture)
        Group {
            if isWarning {
                headsUp
                    .padding()
            } else {
                wellnessReminder
            }
        }
        .coordinateSpace(name: "reminder")
        .modifier(ReminderSurface(cornerRadius: cornerRadius, isCapsule: isBuiltInWellness))
        .padding(isWarning ? 16 : 10)
        // Keep controls legible in the nonactivating panel.
        .environment(\.controlActiveState, .key)
    }

    private var headsUp: some View {
        let status = model.timerStatus()
        let seconds = model.engine.remainingSeconds
        return VStack(alignment: .leading) {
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
            .onGeometryChange(for: CGFloat.self, of: Self.leadingCorner) { cornerRadius = $0 }
        }
        .fixedSize()
    }

    // A borderless panel has no parent corners. Align its curve with the
    // padded leading badge or the end of the native large control group.
    @Sendable private nonisolated static func leadingCorner(_ proxy: GeometryProxy) -> CGFloat {
        let frame = proxy.frame(in: .named("reminder"))
        return frame.minX + frame.height / 2
    }

    private var wellnessReminder: some View {
        let kind = model.reminderKind
        let scale = model.wellnessAppearance(for: kind).size.scale
        let symbol: String
        let accent: Color
        let custom: Bool
        switch kind {
        case .custom(let reminder):
            symbol = reminder.resolvedIcon
            accent = .accentColor
            custom = true
        case .posture:
            symbol = WellnessSymbols.posture
            accent = .indigo
            custom = false
        case .blink, .headsUp:
            symbol = WellnessSymbols.blink
            accent = .teal
            custom = false
        }
        let edgePad = (custom ? 8 : 7) * scale
        let trailingPad = (custom ? 15 : 16) * scale
        return HStack(spacing: 10 * scale) {
            WellnessIconBadge(symbol: symbol, accent: accent, diameter: 34 * scale)
                .onGeometryChange(for: CGFloat.self, of: Self.leadingCorner) { cornerRadius = $0 }
            if custom {
                Text(kind.message)
                    .font(.system(size: 13.5 * scale, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 1.5 * scale) {
                    Text(kind.message)
                        .font(.system(size: 13.5 * scale, weight: .semibold))
                        .foregroundStyle(.primary)
                    if let subtitle = kind.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5 * scale, weight: .regular))
                            .foregroundStyle(
                                contrast == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    }
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
        .padding(.leading, edgePad)
        .padding(.trailing, trailingPad)
        .padding(.vertical, edgePad)
        .frame(maxWidth: custom ? 320 * scale : nil, alignment: .leading)
        .fixedSize(horizontal: !custom, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
