import SwiftUI

struct FocusOverview: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    private var heading: String {
        switch model.engine.phase {
        case .focusing: return "Next break"
        case .preparing: return model.engine.remainingSeconds == 0 ? "Waiting for a pause" : "Break starts in"
        case .resting: return "Break ends in"
        case .paused: return "Timer paused"
        }
    }

    private var detail: String? {
        if model.engine.phase == .paused { return model.engine.pauseReason }
        if model.engine.phase == .preparing && model.engine.remainingSeconds == 0 {
            return "Starts after three seconds of idle time."
        }
        return nil
    }

    private var tint: Color { colorScheme == .dark ? Color(hex: 0x8DD5B9) : Color(hex: 0x23644F) }
    private var showsTime: Bool {
        model.engine.remainingSeconds > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                progress
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if showsTime {
                    Text(timeString(model.engine.remainingSeconds))
                        .font(.system(size: 36, weight: .regular, design: .rounded))
                        .monospacedDigit().foregroundStyle(tint)
                        .accessibilityLabel(
                            Duration.seconds(model.engine.remainingSeconds).formatted(
                                .units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2)))
                }
            }
            actions
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var progress: some View {
        let symbol =
            switch model.engine.phase {
            case .paused: "pause.fill"
            case .resting: "leaf.fill"
            case .focusing, .preparing: "hourglass"
            }
        return ZStack {
            Circle().fill(tint.opacity(0.08))
            Circle().strokeBorder(tint.opacity(0.17), lineWidth: 2)
            Circle().inset(by: 1).trim(from: 0, to: model.engine.progress)
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: 37, height: 37)
        .accessibilityHidden(true)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button {
                model.startBreak()
            } label: {
                Label("Take an Eye Break", systemImage: "eye")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.engine.phase == .resting || model.engine.phase == .paused || model.isPreviewing)
            Button {
                model.togglePause()
            } label: {
                Label(
                    model.engine.phase == .paused ? "Resume" : "Pause",
                    systemImage: model.engine.phase == .paused ? "play" : "pause")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(model.engine.phase == .paused && !model.manuallyPaused)
        }
        .controlSize(.regular)
    }
}
