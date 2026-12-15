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
    private var message: String { kind == .long ? "Stand up and stretch" : model.settings.breakMessage }
    private var escapeHint: String {
        if model.isPreviewing { return "Esc to close preview" }
        return model.escapeArmed ? "Press Esc again to skip" : "Press Esc twice to skip"
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let compact = size.height < 500
            let width = min(960, size.width)
            VStack {
                clock(compact: compact)

                VStack {
                    Text(message)
                        .font(.system(size: min(compact ? 38 : 56, width * 0.075), weight: .medium))
                        .multilineTextAlignment(.center)
                        .lineLimit(compact ? 4 : 6)
                        .minimumScaleFactor(0.35)
                        .accessibilityAddTraits(.isHeader)
                    Text(timeString(seconds))
                        .font(.system(size: compact ? 54 : 88, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .layoutPriority(1)
                        .accessibilityLabel("Time remaining")
                        .accessibilityValue(spokenDuration(seconds))
                }
                .frame(width: width)
                .foregroundStyle(.white)
                if sampleKind == nil {
                    VStack {
                        breakActions(compact: compact)
                        Text(escapeHint)
                            .font(.callout.weight(model.escapeArmed ? .semibold : .regular))
                            .foregroundStyle(.white)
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
            } else {
                Button("Snooze 5 min") { model.snooze(minutes: 5) }
                    .accessibilityLabel("Snooze for 5 minutes")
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
        let long = kind == .long
        let message = long ? "Stand up and stretch" : model.settings.breakMessage
        let seconds = long ? model.settings.longBreakDurationMinutes * 60 : model.settings.breakDurationSeconds
        return "\(message), countdown \(spokenDuration(seconds)), time of day shown"
    }
}

struct WellnessReminderView: View {
    @ObservedObject var model: AppModel
    @ViewState private var cornerRadius = ViewSpacing.standardDistance(along: .horizontal)

    var body: some View {
        let isWarning = model.isShowingHeadsUp && !model.isReminderPreview
        Group {
            if isWarning {
                headsUp
            } else {
                wellnessReminder
            }
        }
        .padding()
        .coordinateSpace(name: "reminder")
        .modifier(ReminderSurface(cornerRadius: cornerRadius))
        .padding()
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
                Button("Start Now") { model.startBreak(kind: model.engine.currentBreakKind) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            #if compiler(>=6.0)
                .onGeometryChange(for: CGFloat.self, of: Self.leadingCorner) { cornerRadius = $0 }
            #endif
        }
        .fixedSize()
    }

    // A borderless panel has no parent corners. Align its curve with the
    // padded leading symbol or the end of the native large control group.
    @Sendable private nonisolated static func leadingCorner(_ proxy: GeometryProxy) -> CGFloat {
        let frame = proxy.frame(in: .named("reminder"))
        return frame.minX + frame.height / 2
    }

    private var wellnessReminder: some View {
        HStack {
            Image(systemName: model.reminderKind == .posture ? "figure.seated.side" : "eye")
                .font(.title)
                .accessibilityHidden(true)
                #if compiler(>=6.0)
                    .onGeometryChange(for: CGFloat.self, of: Self.leadingCorner) { cornerRadius = $0 }
                #endif
            Text(model.reminderKind.message)
                .font(.headline)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
