import OpenAwayCore
import SwiftUI

struct ScheduleView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            timing
        }
        .formStyle(SettingsFormStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .toggleStyle(.switch)
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }

    private var timing: some View {
        Section {
            BreakCycleSummary(settings: model.settings)
            NumberPreference(title: "Focus interval", value: $model.settings.breakIntervalMinutes, range: 1...180)
            NumberPreference(
                title: "Eye break duration", value: $model.settings.breakDurationSeconds,
                range: 5...600, unit: "seconds", step: 5)
            Toggle("Include long breaks", isOn: $model.settings.longBreakEnabled)
            Group {
                NumberPreference(
                    title: "Long break after", value: $model.settings.longBreakEvery, range: 1...12,
                    unit: "eye breaks")
                NumberPreference(
                    title: "Long break duration", value: $model.settings.longBreakDurationMinutes, range: 1...60)
            }
            .disabled(!model.settings.longBreakEnabled)
        } header: {
            Text("Break timing")
        } footer: {
            Text("Scheduled breaks give you five seconds’ notice and then wait for three seconds of inactivity.")
        }
    }

}

private struct BreakCycleSummary: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let eyeBreaks = settings.longBreakEnabled ? settings.longBreakEvery : 1
        let eyeSeconds = eyeBreaks * settings.breakDurationSeconds
        let longSeconds = settings.longBreakEnabled ? settings.longBreakDurationMinutes * 60 : 0
        let duration = Duration.seconds(eyeSeconds + longSeconds)
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        let eyeColor = colorScheme == .dark ? Color(hex: 0x88C9B6) : Color(hex: 0x367F70)
        let longColor = colorScheme == .dark ? Color(hex: 0xB7A7D6) : Color(hex: 0x81709D)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Rest per cycle").font(.headline)
                Spacer()
                Text(duration).font(.system(.title3, design: .rounded).weight(.medium)).monospacedDigit()
            }
            GeometryReader { geometry in
                let gap: CGFloat = 3
                let gaps = eyeBreaks - 1 + (longSeconds > 0 ? 1 : 0)
                let available = max(0, geometry.size.width - gap * CGFloat(gaps))
                let eyeWidth = available * CGFloat(settings.breakDurationSeconds) / CGFloat(eyeSeconds + longSeconds)
                HStack(spacing: gap) {
                    ForEach(0..<eyeBreaks, id: \.self) { _ in
                        Capsule().fill(eyeColor).frame(width: eyeWidth)
                    }
                    if longSeconds > 0 { Capsule().fill(longColor) }
                }
            }
            .frame(height: 7)
            .accessibilityHidden(true)
            HStack(spacing: 14) {
                Label(eyeBreaks == 1 ? "1 eye break" : "\(eyeBreaks) eye breaks", systemImage: "eye")
                    .foregroundStyle(eyeColor)
                if longSeconds > 0 {
                    Label("1 long break", systemImage: "figure.walk")
                        .foregroundStyle(longColor)
                }
            }
            .font(.caption.weight(.medium))
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}
