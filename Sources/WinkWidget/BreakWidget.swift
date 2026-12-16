import Darwin
import SwiftUI
import WidgetKit

private struct BreakStatusEntry: TimelineEntry {
    let date: Date
    let snapshot: BreakWidgetSnapshot
}

private struct BreakStatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> BreakStatusEntry {
        let now = Date()
        return BreakStatusEntry(
            date: now, snapshot: BreakWidgetSnapshot(status: .focusing, deadline: now.addingTimeInterval(480)))
    }

    func getSnapshot(in context: Context, completion: @escaping (BreakStatusEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
        } else {
            let now = Date()
            completion(BreakStatusEntry(date: now, snapshot: readSnapshot().display(at: now)))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BreakStatusEntry>) -> Void) {
        let now = Date()
        let snapshot = readSnapshot().display(at: now)
        var entries = [BreakStatusEntry(date: now, snapshot: snapshot)]
        if snapshot.status.showsCountdown, let deadline = snapshot.deadline, deadline > now {
            entries.append(BreakStatusEntry(date: deadline, snapshot: snapshot.display(at: deadline)))
        }
        let policy: TimelineReloadPolicy =
            if let deadline = snapshot.deadline {
                .after(deadline)
            } else {
                // Keep a conservative hourly reload so WidgetKit self-heals if a background reload is throttled.
                .after(now.addingTimeInterval(3600))
            }
        completion(Timeline(entries: entries, policy: policy))
    }

    private func readSnapshot() -> BreakWidgetSnapshot {
        var user = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        // Foundation's home path in a sandbox points at the extension container.
        let home = buffer.withUnsafeMutableBufferPointer { bytes -> URL? in
            guard getpwuid_r(getuid(), &user, bytes.baseAddress, bytes.count, &result) == 0,
                result != nil, let path = user.pw_dir
            else { return nil }
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
        guard let file = home?.appendingPathComponent(BreakWidgetSnapshot.relativePath),
            let handle = try? FileHandle(forReadingFrom: file)
        else { return BreakWidgetSnapshot(status: .unavailable) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65_537), data.count <= 65_536,
            let snapshot = try? JSONDecoder().decode(BreakWidgetSnapshot.self, from: data)
        else { return BreakWidgetSnapshot(status: .unavailable) }
        return snapshot
    }
}

private struct BreakStatusView: View {
    let entry: BreakStatusEntry

    var body: some View {
        if #available(macOS 14.0, *) {
            content.containerBackground(.fill.tertiary, for: .widget)
        } else {
            content.padding().background(.background)
        }
    }

    private var content: some View {
        VStack(alignment: .leading) {
            Label("Wink", systemImage: "eye")
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if entry.snapshot.status.showsCountdown, let deadline = entry.snapshot.deadline, deadline > entry.date {
                Text(timerInterval: entry.date...deadline, countsDown: true)
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                    .monospacedDigit().minimumScaleFactor(0.65).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                statusLabel.font(.caption).foregroundStyle(.secondary)
            } else {
                statusLabel.font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityHint("Opens Wink")
        .widgetURL(BreakWidgetSnapshot.launchURL)
    }

    private var statusLabel: Text {
        switch entry.snapshot.status {
        case .focusing: Text("Until next break")
        case .preparing: Text("Break starting")
        case .waiting: Text("Waiting for a pause")
        case .resting: Text("Until break ends")
        case .completed: Text("Break complete")
        case .paused: Text("Reminders paused")
        case .stopped: Text("Reminders off")
        case .unavailable: Text("Open the timer")
        }
    }
}

@main
struct WinkWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: BreakWidgetSnapshot.kind, provider: BreakStatusProvider()) { entry in
            BreakStatusView(entry: entry)
        }
        .configurationDisplayName("Wink Timer")
        .description("See your next break or the time remaining in your current break.")
        .supportedFamilies([.systemSmall])
    }
}
