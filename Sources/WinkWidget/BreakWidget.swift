import SwiftUI
import WidgetKit

private typealias Snap = BreakWidgetSnapshot
@MainActor private let labels: [Snap.Status: LocalizedStringKey] = [
    .focusing: "Until next break", .preparing: "Break starting", .waiting: "Waiting for a pause",
    .resting: "Until break ends", .completed: "Break complete", .paused: "Reminders paused",
    .stopped: "Reminders off", .unavailable: "Open the timer",
]
private struct E: TimelineEntry {
    let date: Date
    let s: Snap
}
private struct Provider: TimelineProvider {
    func placeholder(in _: Context) -> E { ({ E(date: $0, s: Snap(status: .focusing, deadline: $0 + 480)) })(Date()) }
    func getSnapshot(in c: Context, completion f: @escaping (E) -> Void) { f(c.isPreview ? placeholder(in: c) : mk()) }
    func getTimeline(in _: Context, completion f: @escaping (Timeline<E>) -> Void) {
        let (a, s) = ({ ($0, $0.s) })(mk())
        let b = s.deadline.flatMap {
            s.status.showsCountdown && $0 > a.date ? [E(date: $0, s: s.display(at: $0))] : nil
        }
        let policy: TimelineReloadPolicy = s.deadline.map { .after($0) } ?? .never
        f(Timeline(entries: [a] + (b ?? []), policy: policy))
    }
    private func mk(_ d: Date = Date()) -> E { E(date: d, s: read().display(at: d)) }
    private func read() -> Snap {
        var (u, r, buf) = (passwd(), nil as UnsafeMutablePointer<passwd>?, [CChar](repeating: 0, count: 16_384))
        let h = buf.withUnsafeMutableBufferPointer {
            getpwuid_r(getuid(), &u, $0.baseAddress, $0.count, &r) == 0 && r != nil
                ? u.pw_dir.map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) } : nil
        }.flatMap { try? FileHandle(forReadingFrom: $0.appendingPathComponent(Snap.relativePath)) }
        defer { try? h?.close() }
        return ((try? h?.read(upToCount: 65_537)) ?? nil).flatMap {
            $0.count <= 65_536 ? try? JSONDecoder().decode(Snap.self, from: $0) : nil
        } ?? Snap(status: .unavailable)
    }
}
private struct WidgetView: View {
    let e: E
    var body: some View {
        if #available(macOS 14.0, *) {
            v.containerBackground(.fill.tertiary, for: .widget)
        } else {
            v.padding().background(.background)
        }
    }
    private var label: Text { Text(labels[e.s.status] ?? "Open the timer") }
    private var v: some View {
        VStack(alignment: .leading) {
            Label("Wink", systemImage: "eye").font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if e.s.status.showsCountdown, let end = e.s.deadline, end > e.date {
                Text(timerInterval: e.date...end, countsDown: true)
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold)).monospacedDigit()
                    .minimumScaleFactor(0.65).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                label.font(.caption).foregroundStyle(.secondary)
            } else {
                label.font(.headline).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityHint("Opens Wink").widgetURL(Snap.launchURL)
    }
}
@main struct WinkWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Snap.kind, provider: Provider()) { WidgetView(e: $0) }
            .configurationDisplayName("Wink Timer").supportedFamilies([.systemSmall])
            .description("See your next break or the time remaining in your current break.")
    }
}
