import Charts
import OpenAwayCore
import SwiftUI

struct InsightsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var showingClear = false
    @ViewState private var selectedDate: Date?

    private struct DailyBreaks: Identifiable {
        let date: Date
        let completed: Int
        var id: Date { date }
    }

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let date = min(selectedDate ?? today, today)
        let log = model.screenTime.log.day(containing: date, calendar: calendar)
        let total = log.total
        let completed = model.completedCount(on: date)
        let skipped = model.skippedCount(on: date)
        let week = (0..<7).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map {
                DailyBreaks(date: $0, completed: model.completedCount(on: $0))
            }
        }
        Form {
            Section {
                dailyOverview(
                    date: date, today: today, calendar: calendar, total: total, completed: completed, skipped: skipped)
            }
            weeklyBreaks(week, selected: date, today: today, calendar: calendar)
            recentBreaks(on: date)
            usageBreakdown(log: log, total: total)
            activityData
        }
        .alert("Clear all activity history?", isPresented: $showingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) {
                model.clearHistory()
                selectedDate = nil
            }
        } message: {
            Text(
                "This permanently deletes your break history and saved screen time, including app and website activity."
            )
        }
    }

    private func dailyOverview(
        date: Date, today: Date, calendar: Calendar, total: TimeInterval, completed: Int, skipped: Int
    ) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Group {
                    if date == today {
                        Text("Today")
                    } else if calendar.isDateInYesterday(date) {
                        Text("Yesterday")
                    } else if let weekStart = calendar.date(byAdding: .day, value: -6, to: today), date >= weekStart {
                        Text(date, format: .dateTime.weekday(.wide))
                    } else if calendar.isDate(date, equalTo: today, toGranularity: .year) {
                        Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    } else {
                        Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                    }
                }
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                Spacer()
                dayButton(
                    "Previous day", symbol: "chevron.left", date: date, offset: -1, today: today, calendar: calendar)
                DatePicker(
                    "Activity date",
                    selection: Binding(get: { date }, set: { select($0, today: today, calendar: calendar) }),
                    in: ...today, displayedComponents: .date
                )
                .labelsHidden()
                .fixedSize()
                dayButton("Next day", symbol: "chevron.right", date: date, offset: 1, today: today, calendar: calendar)
                    .disabled(date == today)
            }
            if completed + skipped == 0 && total == 0 {
                Text(date == today ? "No breaks yet today." : "No breaks recorded on this day.")
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top) {
                    metric("Completed", value: String(completed))
                    metric("Rest time", value: activityDuration(TimeInterval(model.restedSeconds(on: date))))
                    metric("Ended early", value: String(skipped))
                    if total > 0 || model.settings.recordScreenTime {
                        metric("Focused time", value: activityDuration(total))
                    }
                }
            }
        }
    }

    private func dayButton(
        _ title: String, symbol: String, date: Date, offset: Int, today: Date, calendar: Calendar
    ) -> some View {
        Button {
            if let day = calendar.date(byAdding: .day, value: offset, to: date) {
                select(day, today: today, calendar: calendar)
            }
        } label: {
            Image(systemName: symbol).frame(width: 12)
        }
        .controlSize(.small)
        .help(title)
        .accessibilityLabel(title)
    }

    private func select(_ date: Date, today: Date, calendar: Calendar) {
        let day = min(calendar.startOfDay(for: date), today)
        selectedDate = day == today ? nil : day
    }

    private func metric(_ label: String, value: String) -> some View {
        VStack(alignment: .leading) {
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
    private func weeklyBreaks(_ week: [DailyBreaks], selected: Date, today: Date, calendar: Calendar) -> some View {
        let total = week.reduce(0) { $0 + $1.completed }
        if total > 0 {
            let mostInDay = week.map(\.completed).max() ?? 0
            let step = max(1, (mostInDay + 3) / 4)
            let limit = step * 4
            Section("Last 7 days") {
                VStack(alignment: .leading) {
                    LabeledContent("Completed breaks", value: String(total))
                    Chart(week) { day in
                        BarMark(
                            x: .value("Day", day.date, unit: .day),
                            y: .value("Completed breaks", day.completed)
                        )
                        .foregroundStyle(
                            Color.accentColor.opacity(day.date == selected ? 1 : (contrast == .increased ? 0.65 : 0.45))
                        )
                        .accessibilityLabel(Text(day.date, format: .dateTime.weekday(.wide).month().day()))
                        .accessibilityValue(
                            (day.completed == 1 ? "1 completed break" : "\(day.completed) completed breaks")
                                + (day.date == selected ? ", selected" : ""))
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
                    .chartOverlay { proxy in
                        GeometryReader { geometry in
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture { location in
                                    let plot: CGRect?
                                    if #available(macOS 14, *) {
                                        plot = proxy.plotFrame.map { geometry[$0] }
                                    } else {
                                        plot = geometry[proxy.plotAreaFrame]
                                    }
                                    guard let plot, plot.contains(location),
                                        let day: Date = proxy.value(atX: location.x - plot.minX),
                                        week.contains(where: { calendar.isDate($0.date, inSameDayAs: day) })
                                    else { return }
                                    select(day, today: today, calendar: calendar)
                                }
                        }
                        .accessibilityHidden(true)
                    }
                    .frame(height: 126)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Completed breaks over the last seven days")
                    .help("Select a day to see its activity.")
                }
            }
        }
    }

    @ViewBuilder
    private func usageBreakdown(log: ScreenTimeLog.Day, total: TimeInterval) -> some View {
        let applications = log.applications.values.map {
            ActivityUsage(id: $0.id, name: $0.name, seconds: $0.seconds)
        }
        let websites = log.websites.map {
            ActivityUsage(id: $0.key, name: $0.key, seconds: $0.value)
        }
        if !applications.isEmpty {
            Section("Foreground apps") {
                UsageRanking(entries: applications, total: total, moreTitle: "More apps")
            }
        }
        if !websites.isEmpty {
            Section("Websites") {
                UsageRanking(entries: websites, total: total, moreTitle: "More websites")
            }
        }
    }

    @ViewBuilder private func recentBreaks(on date: Date) -> some View {
        let recent = model.recentBreaks(on: date)
        if !recent.isEmpty {
            Section("Recent breaks") {
                ForEach(recent) { record in
                    let illustration = breakPresentation(for: record)
                    HStack {
                        Image(systemName: illustration.symbol)
                            .foregroundStyle(record.completed ? Color.accentColor : .secondary)
                            .frame(width: 21)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(record.title ?? illustration.title)
                            Text(record.date, format: .dateTime.hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(activityDuration(TimeInterval(record.durationSeconds)))
                                .font(.subheadline.weight(.medium).monospacedDigit())
                            Text(record.completed ? "Completed" : "Ended early")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var activityData: some View {
        Section {
            Toggle("Record focused screen time", isOn: $model.settings.recordScreenTime)
            Toggle("Include foreground app names", isOn: $model.settings.recordAppUsage)
                .disabled(!model.settings.recordScreenTime)
            Button("Clear History…", role: .destructive) { showingClear = true }
                .disabled(model.records.isEmpty && model.screenTime.log.isEmpty)
        } header: {
            Text("Activity data")
        } footer: {
            Text("Activity stays on this Mac. Screen time is saved for 90 days.")
        }
    }

    private func breakPresentation(for record: BreakRecord) -> (title: String, symbol: String) {
        switch record.source {
        case .planned: ("Planned break", "calendar")
        case .custom: ("Custom break", "timer")
        case nil: record.kind == .long ? ("Long break", "figure.walk") : ("Eye break", "eye")
        }
    }
}

private struct ActivityUsage: Identifiable {
    let id: String
    let name: String
    let seconds: TimeInterval
}

private struct UsageRanking: View {
    let entries: [ActivityUsage]
    let total: TimeInterval
    let moreTitle: String

    var body: some View {
        let ranked = entries.sorted {
            $0.seconds == $1.seconds
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.seconds > $1.seconds
        }
        ForEach(ranked.prefix(4)) { row($0) }
        if ranked.count > 4 {
            DisclosureGroup("\(moreTitle) (\(ranked.count - 4))") {
                ForEach(ranked.dropFirst(4)) { row($0) }
            }
        }
    }

    private func row(_ entry: ActivityUsage) -> some View {
        let fraction = entry.seconds / max(total, 1)
        return LabeledContent {
            HStack {
                ProgressView(value: min(max(fraction, 0), 1))
                    .frame(width: 70)
                    .accessibilityHidden(true)
                Text(activityDuration(entry.seconds))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(minWidth: 92, alignment: .trailing)
            }
        } label: {
            Text(entry.name).lineLimit(1).truncationMode(.middle).help(entry.name)
        }
        .accessibilityElement(children: .combine)
    }
}

private func activityDuration(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2))
}
