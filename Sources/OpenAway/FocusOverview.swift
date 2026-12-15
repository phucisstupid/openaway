import SwiftUI

struct FocusOverview: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    countdownLabel(seconds)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.spokenSummary)
            .accessibilityValue(status.detail ?? "")
            .accessibilityAddTraits(.isHeader)
            if !model.engine.isStrictBreak { actions }
        }
    }

    private var actions: some View {
        HStack {
            if model.isPreviewing {
                Button("Close Preview") { model.closePreview() }
            } else if model.engine.isHoldingCompletedBreak {
                Button("End Break") { model.endHeldBreak() }
                    .buttonStyle(BreakButtonStyle(prominent: true))
            } else if model.isStopped && !model.engine.hasActiveBreak {
                Button("Start Reminders") { model.setRemindersEnabled(true) }
                    .buttonStyle(BreakButtonStyle(prominent: true))
            } else {
                if model.isManuallyPaused {
                    Button("Resume") { model.resume() }
                        .buttonStyle(BreakButtonStyle(prominent: true))
                } else if model.engine.hasActiveBreak {
                    Button("Skip Break") { model.skipBreak() }
                } else if model.canStartCustomBreak {
                    Button("Take an Eye Break") { model.startBreak() }
                        .buttonStyle(BreakButtonStyle(prominent: true))
                }
                if !model.isManuallyPaused {
                    Menu("Pause") {
                        ForEach(PauseOption.allCases, id: \.self) { option in
                            if option == .untilResumed { Divider() }
                            Button(option.title) { model.pause(for: option) }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
                Menu {
                    if model.isManuallyPaused && model.canStartCustomBreak {
                        Button("Take an Eye Break") { model.startBreak() }
                    }
                    if model.canStartCustomBreak, let title = model.plannedBreakActionTitle {
                        Button(title) { model.startNextBreak() }
                    }
                    Button("Restart Timer") { model.restartCycle() }
                        .disabled(!model.canRestartCycle)
                    Button("Turn Off Reminders") { model.setRemindersEnabled(false) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More timer actions")
                .accessibilityLabel("More timer actions")
            }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private func countdownLabel(_ seconds: Int) -> some View {
        let label = Text(timeString(seconds))
            .font(.system(.largeTitle, design: .rounded).weight(.medium))
            .monospacedDigit()
            .fixedSize()
        if #available(macOS 14.0, *), !reduceMotion {
            label
                .contentTransition(.numericText(countsDown: true))
                .animation(.default, value: seconds)
        } else {
            label
        }
    }
}
