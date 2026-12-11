import Charts
import OpenAwayCore
import SwiftUI

struct InsightsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var showingClear = false

    private struct DailyBreaks: Identifiable {
        let date: Date
        let completed: Int
        var id: Date { date }
    }

    private var dataColor: Color { colorScheme == .dark ? Color(hex: 0x69d8be) : Color(hex: 0x15705f) }

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let streak = model.streakDays
        let week = (0..<7).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map {
                DailyBreaks(date: $0, completed: model.completedCount(on: $0))
            }
        }
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    metric("Breaks taken", value: String(model.completedToday))
                    metric("Rest time", value: activityDuration(TimeInterval(model.restedTodaySeconds)))
                    metric("Current streak", value: "\(streak) \(streak == 1 ? "day" : "days")")
                }
                .padding(.vertical, 8)
            } header: {
                Text("Today")
            }
            weeklyBreaks(week, selected: today)
            recentBreaks
            activityData
        }
        .formStyle(SettingsFormStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .buttonStyle(.bordered)
        .alert("Clear all activity history?", isPresented: $showingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { model.clearHistory() }
        } message: {
            Text("This permanently removes your break history and resets your statistics.")
        }
    }

    private func metric(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    @ViewBuilder
    private func weeklyBreaks(_ week: [DailyBreaks], selected: Date) -> some View {
        let total = week.reduce(0) { $0 + $1.completed }
        if total > 0 {
            let mostInDay = week.map(\.completed).max() ?? 0
            let step = max(1, (mostInDay + 3) / 4)
            let limit = step * 4
            Section("Last 7 days") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Completed breaks", value: String(total))
                    Chart(week) { day in
                        BarMark(
                            x: .value("Day", day.date, unit: .day),
                            y: .value("Completed breaks", day.completed)
                        )
                        .foregroundStyle(dataColor.opacity(day.date == selected ? 1 : 0.5))
                        .cornerRadius(3)
                        .accessibilityLabel(Text(day.date, format: .dateTime.weekday(.wide).month().day()))
                        .accessibilityValue(
                            day.completed == 1 ? "1 completed break" : "\(day.completed) completed breaks")
                    }
                    .chartYScale(domain: 0...limit)
                    .chartXAxis {
                        AxisMarks(values: week.map(\.date)) {
                            AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading, values: Array(stride(from: 0, through: limit, by: step))) {
                            AxisGridLine()
                            AxisValueLabel()
                        }
                    }
                    .frame(height: 126)
                    .accessibilityLabel("Completed breaks over the last seven days")
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var recentBreaks: some View {
        Section("Recent breaks") {
            let recent = model.recentBreaks
            if recent.isEmpty {
                HStack {
                    Text("No breaks recorded yet.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Take an eye break") { model.startBreak() }
                        .disabled(model.engine.phase == .resting || model.isPreviewing)
                }
            } else {
                ForEach(recent) { record in
                    let long = record.kind == .long
                    HStack(spacing: 10) {
                        Image(systemName: long ? "figure.walk" : "eye")
                            .foregroundStyle(record.completed ? dataColor : .secondary)
                            .frame(width: 21)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(long ? "Long break" : "Eye break")
                            Text(record.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(activityDuration(TimeInterval(record.durationSeconds)))
                                .font(.subheadline.weight(.medium).monospacedDigit())
                            Text(record.completed ? "Completed" : "Ended early")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var activityData: some View {
        Section {
            Button("Clear History…", role: .destructive) { showingClear = true }
                .disabled(model.records.isEmpty)
        } header: {
            Text("Activity data")
        } footer: {
            Text("Break history is stored only on this Mac.")
        }
    }

}

private func activityDuration(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2))
}
