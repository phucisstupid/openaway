import SwiftUI

struct FocusOverview: View {
    private struct ActionsSlice: Equatable {
        let isStrictBreak: Bool
        let isPreviewing: Bool
        let isHoldingCompletedBreak: Bool
        let isStopped: Bool
        let hasActiveBreak: Bool
        let isManuallyPaused: Bool
        let canStartCustomBreak: Bool
        let plannedBreakActionTitle: String?
        let canRestartCycle: Bool

        @MainActor init(_ model: AppModel) {
            isStrictBreak = model.engine.isStrictBreak
            isPreviewing = model.isPreviewing
            isHoldingCompletedBreak = model.engine.isHoldingCompletedBreak
            isStopped = model.isStopped
            hasActiveBreak = model.engine.hasActiveBreak
            isManuallyPaused = model.isManuallyPaused
            canStartCustomBreak = model.canStartCustomBreak
            plannedBreakActionTitle = model.plannedBreakActionTitle
            canRestartCycle = model.canRestartCycle
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<ActionsSlice>

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: ActionsSlice.init))
    }

    var body: some View {
        VStack(alignment: .leading) {
            FocusCountdownHeader(model: model)
            if !observer.state.isStrictBreak { actions }
        }
    }

    private var actions: some View {
        let state = observer.state
        return HStack {
            if state.isPreviewing {
                Button("Close Preview") { model.closePreview() }
            } else if state.isHoldingCompletedBreak {
                Button("End Break") { model.endHeldBreak() }
                    .buttonStyle(BreakButtonStyle(prominent: true))
            } else if state.isStopped && !state.hasActiveBreak {
                Button("Start Reminders") { model.setRemindersEnabled(true) }
                    .buttonStyle(BreakButtonStyle(prominent: true))
            } else {
                if state.isManuallyPaused {
                    Button("Resume") { model.resume() }
                        .buttonStyle(BreakButtonStyle(prominent: true))
                } else if state.hasActiveBreak {
                    Button("Skip Break") { model.skipBreak() }
                } else if state.canStartCustomBreak {
                    Button("Take an Eye Break") { model.startBreak() }
                        .buttonStyle(BreakButtonStyle(prominent: true))
                }
                if !state.isManuallyPaused {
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
                    if state.isManuallyPaused && state.canStartCustomBreak {
                        Button("Take an Eye Break") { model.startBreak() }
                    }
                    if state.canStartCustomBreak, let title = state.plannedBreakActionTitle {
                        Button(title) { model.startNextBreak() }
                    }
                    Button("Restart Timer") { model.restartCycle() }
                        .disabled(!state.canRestartCycle)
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
}

private struct FocusCountdownHeader: View {
    private struct Slice: Equatable {
        let title: String
        let symbol: String
        let detail: String?
        let seconds: Int?
        let upcoming: Bool
        let spokenSummary: String

        @MainActor init(_ model: AppModel) {
            let status = model.timerStatus()
            title = status.title
            symbol = status.symbol
            detail = status.detail
            seconds = status.seconds
            upcoming = model.engine.phase == .focusing && status.seconds != nil
            spokenSummary = status.spokenSummary
        }
    }

    @StateObject private var observer: ModelSliceObserver<Slice>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel) {
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        HStack {
            Image(systemName: state.symbol)
                .font(.title)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(state.upcoming ? "Next \(state.title.lowercased())" : state.title)
                    .font(.headline)
                if let detail = state.detail {
                    Text(detail).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let seconds = state.seconds {
                countdownLabel(seconds)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spokenSummary)
        .accessibilityValue(state.detail ?? "")
        .accessibilityAddTraits(.isHeader)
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
