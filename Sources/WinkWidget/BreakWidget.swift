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
        let hourly = now.addingTimeInterval(3600)
        // Recover from a throttled update even when the next countdown spans several hours.
        let policy = TimelineReloadPolicy.after(min(snapshot.deadline ?? hourly, hourly))
        completion(Timeline(entries: entries, policy: policy))
    }

    private func readSnapshot() -> BreakWidgetSnapshot {
        guard let file = Self.homeDirectory()?.appendingPathComponent(BreakWidgetSnapshot.relativePath) else {
            return BreakWidgetSnapshot(status: .unavailable)
        }
        var fd: Int32 = -1
        repeat {
            fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        } while fd < 0 && errno == EINTR
        guard fd >= 0 else { return BreakWidgetSnapshot(status: .unavailable) }
        defer { _ = Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
            (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
            info.st_size >= 0 && info.st_size <= 65_536
        else { return BreakWidgetSnapshot(status: .unavailable) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: 65_537), data.count <= 65_536,
            let snapshot = try? JSONDecoder().decode(BreakWidgetSnapshot.self, from: data)
        else { return BreakWidgetSnapshot(status: .unavailable) }
        return snapshot
    }

    private static func homeDirectory() -> URL? {
        // Foundation's home path in a sandbox points at the extension container.
        let suggested = sysconf(_SC_GETPW_R_SIZE_MAX)
        var size = suggested > 0 ? min(max(Int(suggested), 4_096), 16_384) : 4_096
        let uid = getuid()
        while size <= 262_144 {
            var user = passwd()
            var result: UnsafeMutablePointer<passwd>?
            var buffer = [CChar](repeating: 0, count: size)
            let lookup: (status: Int32, home: URL?) = buffer.withUnsafeMutableBufferPointer { bytes in
                let status = getpwuid_r(uid, &user, bytes.baseAddress, bytes.count, &result)
                guard status == 0, result != nil, let path = user.pw_dir else {
                    return (status, nil)
                }
                return (0, URL(fileURLWithPath: String(cString: path), isDirectory: true))
            }
            if lookup.status == 0 {
                return lookup.home
            }
            guard lookup.status == ERANGE else { return nil }
            size *= 2
        }
        return nil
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
        .accessibilityElement(children: .combine)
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
