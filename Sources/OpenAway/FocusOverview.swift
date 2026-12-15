import SwiftUI

struct FocusOverview: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let status = model.timerStatus()
        let upcoming = model.engine.phase == .focusing && status.seconds != nil
        VStack(alignment: .leading) {
            HStack {
                Image(systemName: status.symbol)
                    .font(.title)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(upcoming ? "Next \(status.title.lowercased())" : status.title)
                        .font(.headline)
                    if let detail = status.detail {
                        Text(detail).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if let seconds = status.seconds {
                    Text(timeString(seconds))
                        .font(.system(.largeTitle, design: .rounded).weight(.medium))
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.spokenSummary)
            .accessibilityValue(status.detail ?? "")
            .accessibilityAddTraits(.isHeader)
            actions
        }
    }

    private var actions: some View {
        HStack {
            if model.isPreviewing {
                Button("Close Preview") { model.closePreview() }
            } else if model.manuallyPaused {
                Button("Resume") { model.resume() }
                    .buttonStyle(BreakButtonStyle(prominent: true))
            } else if model.engine.phase != .paused {
                if model.engine.phase == .resting {
                    Button("Skip Break") { model.skipBreak() }
                } else if model.canStartBreak {
                    Button("Take an Eye Break") { model.startBreak() }
                        .buttonStyle(BreakButtonStyle(prominent: true))
                }
                Menu("Pause") {
                    ForEach(PauseOption.allCases, id: \.self) { option in
                        if option == .untilResumed { Divider() }
                        Button(option.title) { model.pause(for: option) }
                    }
                }
                .fixedSize()
            }
        }
        .controlSize(.large)
    }
}
