import Charts
import Combine
import SwiftUI
import WinkCore

@MainActor
private final class InsightsStore: ObservableObject {
    struct DailyBreaks: Identifiable {
        let date: Date
        let completed: Int
        var id: Date { date }
    }

    struct Key: Equatable {
        let selectedDate: Date?
        let today: Date
        let calendarIdentifier: Calendar.Identifier
        let timeZoneIdentifier: String
        let timeZoneSecondsFromGMT: Int
        let localeIdentifier: String?
        let modelCalendar: Calendar
        let recordCount: Int
        let firstRecordID: UUID?
        let lastRecordID: UUID?
        let recordScreenTime: Bool
        let recordAppUsage: Bool
        let screenTimeRevision: UInt64
    }

    struct Snapshot {
        let calendar: Calendar
        let today: Date
        let date: Date
        let total: TimeInterval
        let completed: Int
        let restedSeconds: Int
        let skipped: Int
        let weekTotal: Int
        let week: [DailyBreaks]
        let recentBreaks: [BreakRecord]
        let applications: [ActivityUsage]
        let websites: [ActivityUsage]
        let isEmpty: Bool
    }

    private weak var model: AppModel?
    private var selectedDate: Date?
    private var dayEnd: Date?
    private var lastKey: Key
    private(set) var snapshot: Snapshot
    private var subscription: AnyCancellable?

    init(model: AppModel) {
        self.model = model
        let built = Self.build(model: model, selectedDate: nil)
        self.lastKey = built.key
        self.snapshot = built.snapshot
        self.dayEnd = built.dayEnd
        self.subscription = observeAppModel(model) { [weak self] in
            self?.refreshNow()
        }
    }

    func selectDay(_ date: Date?) {
        selectedDate = date
        refreshNow()
    }

    func refreshNow() {
        guard let model else { return }
        let nextKey = Self.makeKey(
            model: model, selectedDate: selectedDate, cachedToday: lastKey.today, dayEnd: dayEnd, lastKey: lastKey)
        if nextKey != lastKey {
            objectWillChange.send()
            let built = Self.build(model: model, selectedDate: selectedDate)
            lastKey = built.key
            snapshot = built.snapshot
            dayEnd = built.dayEnd
        }
    }

    private static func makeKey(
        model: AppModel, selectedDate: Date?, cachedToday: Date?, dayEnd: Date?, lastKey: Key?
    ) -> Key {
        let calendar = Calendar.current
        let now = Date()
        let timeZoneIdentifier = calendar.timeZone.identifier
        let timeZoneSeconds = calendar.timeZone.secondsFromGMT(for: now)
        let localeIdentifier = calendar.locale?.identifier
        let today: Date =
            if let cachedToday, let dayEnd, let lastKey,
                now >= cachedToday, now < dayEnd,
                calendar.identifier == lastKey.calendarIdentifier,
                timeZoneIdentifier == lastKey.timeZoneIdentifier,
                timeZoneSeconds == lastKey.timeZoneSecondsFromGMT,
                localeIdentifier == lastKey.localeIdentifier
            {
                cachedToday
            } else {
                calendar.startOfDay(for: now)
            }
        return Key(
            selectedDate: selectedDate,
            today: today,
            calendarIdentifier: calendar.identifier,
            timeZoneIdentifier: timeZoneIdentifier,
            timeZoneSecondsFromGMT: timeZoneSeconds,
            localeIdentifier: localeIdentifier,
            modelCalendar: model.currentCalendar,
            recordCount: model.records.count,
            firstRecordID: model.records.first?.id,
            lastRecordID: model.records.last?.id,
            recordScreenTime: model.settings.recordScreenTime,
            recordAppUsage: model.settings.recordAppUsage,
            screenTimeRevision: model.screenTime.revision
        )
    }

    private static func rank(_ entries: [ActivityUsage]) -> [ActivityUsage] {
        entries.sorted {
            $0.seconds == $1.seconds
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.seconds > $1.seconds
        }
    }

    private static func build(model: AppModel, selectedDate: Date?) -> (key: Key, snapshot: Snapshot, dayEnd: Date?) {
        let calendar = Calendar.current
        let key = makeKey(model: model, selectedDate: selectedDate, cachedToday: nil, dayEnd: nil, lastKey: nil)
        let today = key.today
        let date = InsightsView.resolvedSelectedDate(selectedDate, today: today, calendar: calendar)
        let day = model.screenTime.log.day(containing: date, calendar: calendar)
        let week: [DailyBreaks] = (0..<7).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map {
                DailyBreaks(date: $0, completed: model.completedCount(on: $0))
            }
        }
        let applications = rank(
            day.applications.values.map { ActivityUsage(id: $0.id, name: $0.name, seconds: $0.seconds) })
        let websites = rank(day.websites.map { ActivityUsage(id: $0.key, name: $0.key, seconds: $0.value) })
        let snapshot = Snapshot(
            calendar: calendar,
            today: today,
            date: date,
            total: day.total,
            completed: model.completedCount(on: date),
            restedSeconds: model.restedSeconds(on: date),
            skipped: model.skippedCount(on: date),
            weekTotal: week.reduce(0) { $0 + $1.completed },
            week: week,
            recentBreaks: model.recentBreaks(on: date),
            applications: applications,
            websites: websites,
            isEmpty: model.records.isEmpty && model.screenTime.log.isEmpty
        )
        let dayEnd = calendar.dateInterval(of: .day, for: today)?.end
        return (key, snapshot, dayEnd)
    }
}

struct InsightsView: View {
    let model: AppModel
    @StateObject private var store: InsightsStore
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var showingClear = false

    init(model: AppModel) {
        self.model = model
        _store = StateObject(wrappedValue: InsightsStore(model: model))
    }

    static func resolvedSelectedDate(_ selectedDate: Date?, today: Date, calendar: Calendar) -> Date {
        min(selectedDate.map { calendar.startOfDay(for: $0) } ?? today, today)
    }

    var body: some View {
        let snapshot = store.snapshot
        let calendar = snapshot.calendar
        let today = snapshot.today
        let date = snapshot.date
        Form {
            Section {
                dailyOverview(snapshot: snapshot)
            }
            weeklyBreaks(
                snapshot.week, total: snapshot.weekTotal, selected: date, today: today, calendar: calendar)
            recentBreaks(snapshot.recentBreaks)
            usageBreakdown(applications: snapshot.applications, websites: snapshot.websites, total: snapshot.total)
            activityData(isEmpty: snapshot.isEmpty)
        }
        .alert("Clear all activity history?", isPresented: $showingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) {
                model.clearHistory()
                store.selectDay(nil)
            }
        } message: {
            Text(
                "This permanently deletes your break history and saved screen time, including app and website activity."
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in store.refreshNow() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in store.refreshNow() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in store.refreshNow() }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            store.refreshNow()
        }
    }

    private func dailyOverview(snapshot: InsightsStore.Snapshot) -> some View {
        let date = snapshot.date
        let today = snapshot.today
        let calendar = snapshot.calendar
        let total = snapshot.total
        let completed = snapshot.completed
        let skipped = snapshot.skipped
        return VStack(alignment: .leading) {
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
                    metric("Rest time", value: activityDuration(TimeInterval(snapshot.restedSeconds)))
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
        store.selectDay(day == today ? nil : day)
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
    private func weeklyBreaks(
        _ week: [InsightsStore.DailyBreaks], total: Int, selected: Date, today: Date, calendar: Calendar
    ) -> some View {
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
    private func usageBreakdown(applications: [ActivityUsage], websites: [ActivityUsage], total: TimeInterval)
        -> some View
    {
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

    @ViewBuilder private func recentBreaks(_ recent: [BreakRecord]) -> some View {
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

    private func activityData(isEmpty: Bool) -> some View {
        Section {
            Toggle("Record focused screen time", isOn: model.settingsBinding(\.recordScreenTime))
            Toggle("Include foreground app names", isOn: model.settingsBinding(\.recordAppUsage))
                .disabled(!model.settings.recordScreenTime)
            Button("Clear History…", role: .destructive) { showingClear = true }
                .disabled(isEmpty)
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
        ForEach(entries.prefix(4)) { row($0) }
        if entries.count > 4 {
            DisclosureGroup("\(moreTitle) (\(entries.count - 4))") {
                ForEach(entries.dropFirst(4)) { row($0) }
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
