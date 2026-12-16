import AppKit
import Carbon
import Combine
import CoreGraphics
import ImageIO
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import WinkCore

@main enum WinkEntry {
    @MainActor static func main() {
        let a = CommandLine.arguments
        if a.count > 1, a[1] == "--browser-bridge" {
            return z(a.count > 2 ? SupportedBrowser(rawValue: a[2]).map(BrowserNativeHost.run) : nil)
        }
        if a.contains("--smoke-test") && !a.contains("--show-windows") && !a.contains("--interactive") {
            let f = AppModel.smokeTestFailures()
            if f.isEmpty { return print("Wink background smoke test passed.") }
            exit(q(EXIT_FAILURE, fputs("Wink background smoke test failed: \(f.joined(separator: ", ")).\n", stderr)))
        }
        us((NSApplication.shared, AppDelegate())) { a, d in z(j(&a.delegate, d), withExtendedLifetime(d) { a.run() }) }
    }
}
extension NSScreen {
    var preferenceID: String? {
        (deviceDescription[.init("NSScreenNumber")] as? NSNumber).flatMap {
            CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue()
        }.map { CFUUIDCreateString(kCFAllocatorDefault, $0) as String }
    }
    static var activeBreakDisplay: NSScreen? { display(containing: NSEvent.mouseLocation) }
    static func display(containing p: NSPoint) -> NSScreen? {
        screens.first { $0.frame.contains(p) } ?? main ?? screens.first
    }
}
enum ReminderKind: Equatable {
    case headsUp, posture, blink
    case custom(CustomWellnessReminder)
    var message: String {
        if case .custom(let r) = self { return r.message }
        return self == .headsUp ? "Break coming up" : self == .posture ? "Sit up straight" : "Blink a few times"
    }
}
struct TimerStatus {
    enum DetailSpec {
        case none
        case text(String)
        case pausedRemaining(Int)
        case scheduled(duration: Int, at: Date?)
    }
    let title, symbol: String
    var seconds: Int?, scheduledDate: Date?
    private let detailSpec: DetailSpec
    init(
        title: String, symbol: String, seconds: Int? = nil, detail: DetailSpec = .none, scheduledDate: Date? = nil
    ) {
        (self.title, self.symbol, self.seconds, self.detailSpec, self.scheduledDate) = (
            title, symbol, seconds, detail, scheduledDate
        )
    }
    var detail: String? {
        switch detailSpec {
        case .none: nil
        case .text(let s): s
        case .pausedRemaining(let r): "\(spokenDuration(r)) left on the timer"
        case .scheduled(let dur, let at): "\(spokenDuration(dur))\(at.map { " at \(hm($0))" } ?? "")"
        }
    }
    var summary: String { seconds.map { "\(title) in \(timeString($0))" } ?? title }
    var spokenSummary: String { seconds.map { "\(title) in \(spokenDuration($0))" } ?? title }
}
func timeString(_ s: Int) -> String {
    let t = max(0, s)
    let (h, m, sec) = (t / 3600, t / 60 % 60, t % 60)
    let ss = sec < 10 ? "0\(sec)" : "\(sec)"
    if h > 0 { return "\(h):\(m < 10 ? "0\(m)" : "\(m)"):\(ss)" }
    return "\(m):\(ss)"
}
func spokenDuration(_ s: Int) -> String {
    Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
}
enum PauseOption: Int, CaseIterable {
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case oneHour = 60
    case tomorrow = -1
    case untilResumed = 0
    var title: String { [60: "1 Hour", -1: "Until Tomorrow", 0: "Until I Resume"][rawValue] ?? "\(rawValue) Minutes" }
}
private typealias FPI = FocusPauseIntent
private typealias CCI = ContinuousClock.Instant
private typealias PO = NSApplication.PresentationOptions
private typealias CWR = CustomWellnessReminder
private typealias DA = @Sendable @MainActor (AppDelegate) -> Void
private typealias FA = @Sendable @MainActor (AppDelegate, CGFloat) -> Bool
private typealias OI = ObjectIdentifier
private var fm: FileManager { .default }
private var ws: NSWorkspace { .shared }
private var cal: Calendar { .current }
private var redMot: Bool { ws.accessibilityDisplayShouldReduceMotion }
private let (je, jd) = (JSONEncoder(), JSONDecoder())
private func z(_ _: Any?...) {}
private func q<T>(_ v: T, _ _: Any?...) -> T { v }
private func j<T>(_ t: inout T, _ v: T) { t = v }
private func us<T, R>(_ v: T, _ f: (T) throws -> R) rethrows -> R { try f(v) }
private func md<T>(_ v: T, _ f: (inout T) throws -> Void) rethrows -> T {
    var x = v
    try f(&x)
    return x
}
private func dt(_ a: Date, _ b: Date) -> Double { a.timeIntervalSince(b) }
private func cl(_ x: Int, _ a: Int, _ b: Int) -> Int { min(max(a, x), b) }
private func wr(_ d: Data, _ u: URL) throws { try d.write(to: u, options: .atomic) }
private func dec<T: Decodable>(_ d: Data?) -> T? { d.flatMap { try? jd.decode(T.self, from: $0) } }
private final class HMCache: @unchecked Sendable {
    static let shared = HMCache()
    private let lock = NSLock()
    private var key: (Int64, Int, String)?
    private var val = ""
    func format(_ d: Date) -> String {
        let k = (
            Int64(floor(d.timeIntervalSinceReferenceDate / 60)), TimeZone.current.secondsFromGMT(for: d),
            Locale.current.identifier
        )
        if let hit = lock.withLock({ key.map { $0 == k ? val : nil } ?? nil }) { return hit }
        let s = d.formatted(.dateTime.hour().minute())
        return lock.withLock {
            (key, val) = (k, s)
            return s
        }
    }
    func clear() { lock.withLock { key = nil } }
}
private func hm(_ d: Date) -> String { HMCache.shared.format(d) }
@MainActor private func maxBreakImagePixels() -> Int {
    let px = NSScreen.screens.reduce(0) { acc, sc in
        let f = sc.frame
        let scale = max(1, sc.backingScaleFactor)
        return max(acc, Int(ceil(max(f.width, f.height) * scale)))
    }
    return px > 0 ? min(max(px, 1920), 6144) : 3840
}
private func loadBreakCGImage(at path: String?, maxPixelSize: Int) -> CGImage? {
    guard let path, !path.isEmpty else { return nil }
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
    let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
    let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
    let orient = props?[kCGImagePropertyOrientation] as? UInt32 ?? 1
    if w > 0, h > 0, max(w, h) > maxPixelSize || orient != 1 {
        let cap = min(max(w, h), maxPixelSize)
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: cap,
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) { return cg }
    }
    let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
    return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
}
@MainActor private func loadBreakImage(at path: String?, maxPixelSize: Int) -> NSImage? {
    if let cg = loadBreakCGImage(at: path, maxPixelSize: maxPixelSize) {
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
    return path.flatMap(NSImage.init(contentsOfFile:)).flatMap { $0.isValid ? $0 : nil }
}
extension URL { fileprivate func sub(_ p: String) -> URL { appendingPathComponent(p) } }
@MainActor private func tmr(_ iv: Double, _ t: Double = 0, _ f: @escaping @Sendable @MainActor (OI) -> Bool) -> Timer {
    let tm = Timer(timeInterval: iv, repeats: true) { tm in
        if !us(OI(tm), { id in MainActor.assumeIsolated { f(id) } }) { tm.invalidate() }
    }
    return q(tm, t > 0 ? j(&tm.tolerance, t) : (), RunLoop.main.add(tm, forMode: .common))
}
@MainActor private func once(_ iv: Double, _ t: Double = 0, _ f: @escaping @Sendable @MainActor (OI) -> Void) -> Timer {
    let tm = Timer(timeInterval: max(0.01, iv), repeats: false) { tm in
        us(OI(tm)) { id in MainActor.assumeIsolated { f(id) } }
    }
    return q(tm, t > 0 ? j(&tm.tolerance, t) : (), RunLoop.main.add(tm, forMode: .common))
}
@MainActor final class AppModel: ObservableObject {
    private static let loginTxt = "Allow Wink in System Settings → General → Login Items."
    @Published var settings: AppSettings { didSet { onSettings(oldValue) } }
    @Published fileprivate(set) var engine: BreakEngine
    @Published fileprivate(set) var records: [BreakRecord] {
        didSet { if !sched.appRec { (c.h, cx.cr) = (nil, nil) } }
    }
    @Published var selectedPage = "general" { didSet { if oldValue != selectedPage { rescheduleTimer() } } }
    @Published var reminderText: String?
    @Published private(set) var reminderKind: ReminderKind = .posture
    @Published private(set) var isReminderPreview = false
    @Published fileprivate(set) var recordingAwareness = RecordingAwareness()
    @Published var launchAtLoginError: String?
    @Published private(set) var breakImage: NSImage?
    @Published private(set) var breakImageError: String?
    @Published private(set) var isPreviewing = false
    @Published private(set) var previewBreakKind: BreakKind = .short
    @Published private(set) var escapeArmed = false
    @Published private(set) var isStopped = false
    @Published var unavailableShortcuts = Set<ShortcutAction>()
    @Published private(set) var breakShortcutResult: String?
    @Published private(set) var settingsResetCount = 0
    weak var coordinator: AppDelegate?
    let screenTime: ScreenTimeTracker
    private(set) var expiredReminderPreview = false
    fileprivate let cf: (u: UserDefaults, p: Bool, wid: Bool, foc: Bool, dir: URL)
    private let prov: (idle: () -> Double, ad: (() -> String?)?, clk: () -> CCI)
    private let svc: (snd: BreakSoundPlayer, act: ActivityMonitor, br: BrowserBridge, sc: BreakShortcutRunner)
    private lazy var wpb = BreakWidgetPublisher()
    fileprivate enum WakeMode: Equatable { case full, fastCountdown, idleReturn }
    fileprivate var t = (pl: Timer?.none, sc: CCI?.none, snz: 0, use: ScheduleUsage(), sy: false)
    private var f = (dp: DisplayConfigurationObserver?.none, ft: Task<Void, Never>?.none, fg: 0, fa: Date.distantPast)
    fileprivate var st = (ad: false, ae: Date?.none, man: false, un: Date?.none, af: false, sl: false)
    fileprivate var id = (ds: false, lk: false, on: false, t0: Date?.none, mx: 0.0)
    fileprivate var d = (fp: Date?.none, fl: Date?.none, re: Date?.none, ee: Date?.none, pl: Date())
    fileprivate var w = (b: 0.0, p: 0.0, c: [UUID: Double]())
    fileprivate var c = (cal: cal, day: Date.distantPast, h: (cal: Calendar, d: [Date: (Int, Int, Int)])?.none)
    private var cx = (cr: (day: DateInterval, l: [BreakRecord])?.none, pt: String?.none, at: String?.none)
    fileprivate var sched = (
        run: false, up: ProcessInfo.processInfo.systemUptime, wake: Date?.none, fullAt: Date?.none, fullTol: 0.05,
        tol: 0.0, mode: WakeMode.full, sysCal: Calendar.current, nextMid: Date.distantPast, appRec: false,
        pGen: 0, pCache: (gen: Int, cal: Calendar, from: Date, through: Date, occ: PBO?)?.none,
        pmCache: (un: Date, day: Date, cal: Calendar, text: String)?.none,
        imgTask: Task<Void, Never>?.none, imgGen: 0, lastIdle: 0.0
    )
    private var currentCal: Calendar { sched.run ? sched.sysCal : cal }
    init(
        defaults ud: UserDefaults = .standard, persists p: Bool = true, breakImageDirectory bid: URL? = nil,
        inputIdleSecondsProvider ip: (() -> Double)? = nil, adaptivePauseReasonProvider ap: (() -> String?)? = nil,
        continuousNowProvider cp: (() -> ContinuousClock.Instant)? = nil, eagerBreakImage: Bool = true
    ) {
        func rd<T: Decodable>(_ k: String) -> T? { p ? dec(ud.data(forKey: k)) : nil }
        let b = p ? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] : fm.temporaryDirectory
        let dir = bid ?? b.appendingPathComponent(p ? "org.wink.Wink" : "Wink-\(UUID().uuidString)", isDirectory: true)
        let (pDir, sm) = (p ? dir : nil, p ? SMAppService.mainApp.status : .notFound)
        cf = (ud, p, p && bid == nil, FPI.isPackaged, dir)
        prov = (ip ?? { Self.inputIdleSeconds }, ap, cp ?? { ContinuousClock().now })
        svc = (BreakSoundPlayer(directory: dir), ActivityMonitor(), BrowserBridge(dataDirectory: pDir), .init())
        var r: AppSettings = rd("settings.v1") ?? .init()
        z(r.normalize(), p ? j(&r.launchAtLogin, sm == .enabled || sm == .requiresApproval) : ())
        let initImg = eagerBreakImage ? loadBreakImage(at: r.breakImagePath, maxPixelSize: maxBreakImagePixels()) : nil
        (settings, engine, breakImage) = (r, BreakEngine(settings: r), initImg)
        (screenTime, records) = (.init(directory: pDir), (rd("history.v1") as LossyArray<BreakRecord>?)?.elements ?? [])
        if p { (isStopped, t.use) = (ud.bool(forKey: "remindersStopped.v1"), rd("scheduleUsage.v1") ?? .init()) }
        if p && sm == .requiresApproval { launchAtLoginError = Self.loginTxt }
    }
    func begin() {
        guard !sched.run else { return }
        let n = q(Date(), refreshDisplayMirroring(), f.dp?.invalidate())
        (sched.run, sched.up, sched.sysCal) = (true, ProcessInfo.processInfo.systemUptime, .current)
        z(j(&d.pl, n), cf.p && cf.foc ? j(&FPI.onChange, { [weak self] in self?.handleFocusFilterChanged() }) : ())
        svc.act.onChange = { [weak self] in self?.handleMonitorChange() }
        f.dp = DisplayConfigurationObserver(active: ap.pauseForDisplayMirroring && !isStopped) { [weak self] in
            self?.refreshDisplayMirroring()
        }
        z(reloadFocus(n, force: true), pulse(now: n))
    }
    func stop() {
        z(cf.p && cf.foc ? j(&FPI.onChange, nil) : (), j(&f.fg, f.fg + 1), f.ft?.cancel(), f.dp?.invalidate())
        z(j(&svc.act.onChange, nil), svc.act.stop())
        z(sched.imgTask?.cancel(), j(&sched.imgTask, nil), j(&sched.imgGen, sched.imgGen + 1))
        z(svc.sc.cancelAll(), t.pl?.invalidate(), cf.wid ? wpb.stop() : (), screenTime.save(), svc.br.stop())
        (f.ft, f.dp, t.pl, sched.run, sched.wake, sched.fullAt) = (nil, nil, nil, false, nil, nil)
    }
    private func syncDisplayObserver() { f.dp?.setActive(sched.run && ap.pauseForDisplayMirroring && !isStopped) }
    private func syncActivityMonitoring(_ n: Date) {
        guard sched.run, prov.ad == nil else { return }
        let sleep = st.sl || id.ds || id.lk
        let inactive =
            sleep || (isStopped && !act) || man || qt
            || (cf.p && cf.foc && ap.requiresFocusToRun && !FPI.enablesCurrentFocus)
            || !s.workSchedule.allowsBreaks(at: n, calendar: currentCal)
        let active = !inactive
        svc.act.setMonitoring(active: active, meetings: active && s.pauseForMeetings, video: active && s.pauseForVideo)
    }
    var isShowingHeadsUp: Bool { e.phase == .preparing && !pv }
    var canShowWellnessDuringAdaptivePause: Bool { st.ad && ap.keepWellnessReminders && !qt }
    var isQuietForRecording: Bool { recordingAwareness.pauseReason != nil }
    var hidesStrictBreakWindows: Bool { sr && (st.sl || id.ds || id.lk) }
    var isManuallyPaused: Bool { st.man && !st.af }
    var canStartCustomBreak: Bool { !act && !qt }
    var canRestartCycle: Bool { !isStopped && !pv && (fc || e.phase == .preparing) }
    var canSnooze: Bool { cZ(Date()) }
    var canSkipUpcomingBreak: Bool { cS(Date()) }
    var eyeBreakSchedule: String { "\(spokenDuration(s.breakDurationSeconds)) every \(spokenDuration(bs))" }
    var plannedBreakActionTitle: String? { npb(Date()).map { "Start Planned Break (\($0.plan.durationMinutes) min)" } }
    var displayBreakMessage: String {
        pv
            ? (cx.pt ?? bt(previewBreakKind))
            : e.currentBreakMessage.flatMap { $0.isEmpty ? nil : $0 } ?? cx.at ?? bt(e.currentBreakKind)
    }
    func recentBreaks(on date: Date) -> [BreakRecord] {
        let k = currentCal
        guard let day = k.dateInterval(of: .day, for: date) else { return [] }
        if let r = cx.cr, r.day == day { return r.l }
        let l = records.filter { $0.date >= day.start && $0.date < day.end }.sorted { $0.date > $1.date }
        return us(Array(l.prefix(8))) { q($0, j(&cx.cr, (day, $0))) }
    }
    func completedCount(on date: Date) -> Int { history[currentCal.startOfDay(for: date)]?.0 ?? 0 }
    func restedSeconds(on date: Date) -> Int { history[currentCal.startOfDay(for: date)]?.1 ?? 0 }
    func skippedCount(on date: Date) -> Int { history[currentCal.startOfDay(for: date)]?.2 ?? 0 }
    private var history: [Date: (Int, Int, Int)] {
        let k = currentCal
        if c.h?.cal == k, let d = c.h?.d { return d }
        let d = records.reduce(into: [Date: (Int, Int, Int)]()) { a, r in
            let (day, v) = us(k.startOfDay(for: r.date)) { ($0, a[$0, default: (0, 0, 0)]) }
            a[day] = r.completed ? (v.0 + 1, v.1 + r.durationSeconds, v.2) : (v.0, v.1, v.2 + 1)
        }
        return q(d, j(&c.h, (k, d)))
    }
    private func appendRecord(_ rec: BreakRecord) {
        sched.appRec = true
        defer { sched.appRec = false }
        records.append(rec)
        if records.count > 20_000 {
            records.removeFirst(records.count - 20_000)
            (c.h, cx.cr) = (nil, nil)
            return
        }
        if var cached = c.h {
            let day = cached.cal.startOfDay(for: rec.date)
            let v = cached.d[day, default: (0, 0, 0)]
            cached.d[day] = rec.completed ? (v.0 + 1, v.1 + rec.durationSeconds, v.2) : (v.0, v.1, v.2 + 1)
            c.h = cached
        }
        if var recent = cx.cr, rec.date >= recent.day.start && rec.date < recent.day.end {
            let idx = recent.l.firstIndex { rec.date > $0.date } ?? recent.l.endIndex
            recent.l.insert(rec, at: idx)
            if recent.l.count > 8 { recent.l.removeLast() }
            cx.cr = recent
        }
    }
    fileprivate typealias PBO = PlannedBreakOccurrence
    private func bt(_ k: BreakKind) -> String { k == .long ? s.breakPresentation.longBreakMessage : s.breakMessage }
    private func npb(_ n: Date, _ k: Calendar? = nil) -> PBO? { nextPlannedBreak(now: n, calendar: k ?? currentCal) }
    private func setMan(_ on: Bool, _ u: Date? = nil) { (st.man, st.un, st.af) = (on, u, false) }
    private func fin(_ n: Date, _ p: Bool = true, _ r: Bool = false) {
        if sched.run && (!pd || cw) { flushActiveElapsed(now: n) }
        z(p ? syncPause(n) : (), r ? dm(n) : (), ui(n))
    }
    func startBreak(kind k: BreakKind = .short, now n: Date = Date()) { man(n) { $0.startBreak(now: $1, kind: k) } }
    func startNextBreak() {
        guard !sr else { return }
        let (n, p) = us(Date()) { ($0, npb($0)) }
        man(n) { p != nil && $0.plannedBreak == nil ? $0.startPlannedBreak(p!, now: $1) : $0.startNextBreak(now: $1) }
    }
    func startCustomBreak(durationSeconds d: Int, message m: String? = nil) {
        man { $0.startCustomBreak(durationSeconds: d, message: m, now: $1) }
    }
    func restartCycle() {
        if canRestartCycle { us(Date()) { z(j(&t.snz, 0), engine.restartCycle(now: $0), fin($0, false, true)) } }
    }
    private func man(_ n: Date = Date(), _ start: (inout BreakEngine, Date) -> [EngineEvent]) {
        guard canStartCustomBreak else { return }
        (isPreviewing, st.af, d.fp, id.on, id.t0, id.mx) = (false, st.man, nil, false, nil, 0)
        z(dm(n), cs(start(&engine, n), n), ui(n))
    }
    fileprivate func cS(_ n: Date) -> Bool {
        !isStopped && !act && !pv && s.allowsAdvanceSkips
            && (s.advanceSkipsPerDay == 0 || t.use.today(at: n, calendar: cal).advanceSkips < s.advanceSkipsPerDay)
    }
    fileprivate func cZ(_ n: Date) -> Bool {
        !isStopped && !sr && !hold && (!pd || man) && (s.snoozesPerBreak == 0 || t.snz < s.snoozesPerBreak)
            && (s.snoozesPerDay == 0 || t.use.today(at: n, calendar: cal).snoozes < s.snoozesPerDay)
    }
    func skipUpcomingBreak(now n: Date = Date()) {
        guard cS(n) else { return }
        let p = q(npb(n), j(&t.use.daily, md(t.use.today(at: n, calendar: cal)) { $0.advanceSkips += 1 }), j(&t.snz, 0))
        z(p.map { markPlan($0, n) } ?? sv(t.use, "scheduleUsage.v1"))
        z(p == nil || pb == p ? cs(engine.skipBreak(now: n), n) : (), fin(n, true, true))
    }
    func snooze(minutes m: Int) { snooze(seconds: cl(m, 1, 180) * 60) }
    func snooze(seconds d: Int, now n: Date = Date()) {
        if pv { return closePreview(now: n) }
        guard cZ(n) else { return }
        let (used, up) = (t.snz, fc || pd ? npb(n) : nil)
        z(pd && up != nil ? j(&self.d.fp, n) : (), cs(engine.snooze(seconds: d, now: n, upcomingPlan: up), n))
        guard !hold else { return ui(n) }
        (t.snz, t.use.daily) = (used + 1, md(t.use.today(at: n, calendar: cal)) { $0.snoozes += 1 })
        z(sv(t.use, "scheduleUsage.v1"), fin(n, false, true))
    }
    func skipBreak(now n: Date = Date()) {
        guard !sr else { return }
        if pv { return closePreview(now: n) }
        act ? z(cs(engine.skipBreak(now: n), n), fin(n, true, true)) : skipUpcomingBreak(now: n)
    }
    func handleEscape(isRepeat: Bool = false, now n: Date = Date()) {
        guard !isRepeat, pv || (rs && !sr) else { return }
        if pv || d.ee.map({ n < $0 && dt($0, n) <= 2 }) == true { return pv ? closePreview(now: n) : skipBreak(now: n) }
        (d.ee, escapeArmed) = (n + 2, true)
        coordinator?.announce(hold ? "Escape again to end" : "Escape again to skip")
        rescheduleTimer(now: n)
    }
    func endHeldBreak(now n: Date = Date()) { if hold { z(cs(engine.endHeldBreak(now: n), n), fin(n)) } }
    func togglePause() { man ? resume() : pause(minutes: nil) }
    func pause(minutes m: Int?, now n: Date = Date()) { pause(seconds: m.map { cl($0, 1, 1440) * 60 }, now: n) }
    func pause(seconds d: Int?, now n: Date = Date()) { pause(until: d.map { n + Double(cl($0, 1, 86400)) }, now: n) }
    func pause(for o: PauseOption) {
        if o != .tomorrow { return pause(minutes: o == .untilResumed ? nil : o.rawValue) }
        if let end = cal.dateInterval(of: .day, for: Date())?.end { pause(until: end) }
    }
    func pause(until u: Date?, now n: Date = Date()) {
        if !sr, !(isStopped && !act) { z(closePreview(now: n), setMan(true, u), fin(n, true, true)) }
    }
    func resume(now n: Date = Date()) { if !sr { z(setMan(false), fin(n)) } }
    func setRemindersEnabled(_ on: Bool) {
        guard !sr, isStopped != !on else { return }
        let n = q(Date(), j(&isStopped, !on), cf.p ? cf.u.set(!on, forKey: "remindersStopped.v1") : ())
        syncDisplayObserver()
        if !isStopped && ap.pauseForDisplayMirroring { refreshDisplayMirroring() }
        z(isStopped ? z(setMan(false), closePreview(now: n)) : (), fin(n))
    }
    func resetSettings() {
        z(NSApp?.keyWindow?.makeFirstResponder(nil), j(&settings, .init()))
        z(j(&settingsResetCount, settingsResetCount + 1))
    }
    func handleFocusFilterChanged() { fin(Date()) }
    func clearHistory() { z(j(&records, []), screenTime.clear(), sv(records, "history.v1")) }
    func dismissReminder(previewExpired: Bool = false, now n: Date = Date()) {
        z(rpv && pen ? engine.restartWarning(now: n) : (), j(&expiredReminderPreview, previewExpired), j(&d.re, nil))
        z(
            j(&reminderText, nil), j(&isReminderPreview, false), coordinator?.synchronizeReminder(),
            rescheduleTimer(now: n))
    }
    fileprivate func updateRecording(_ f: (inout RecordingAwareness) throws -> Void) rethrows {
        let (u, n, wasQ) = (try md(recordingAwareness, f), Date(), qt)
        guard u != recordingAwareness else { return }
        z(j(&recordingAwareness, u), !wasQ && qt ? z(j(&isPreviewing, false), svc.snd.stop(), dm(n)) : (), fin(n))
    }
    func setManualRecordingMode(_ on: Bool) { updateRecording { $0.manualModeEnabled = on } }
    func reportRecordingSession(_ n: String, active a: Bool) throws {
        try updateRecording { try $0.setReportedSession(n, active: a) }
    }
    func clearReportedRecordingSessions() { updateRecording { $0.clearReportedSessions() } }
    func refreshDisplayMirroring() {
        updateRecording { $0.isDisplayMirrored = ap.pauseForDisplayMirroring && RecordingAwareness.displayIsMirrored() }
    }
    func wellnessAppearance(for k: ReminderKind) -> WellnessReminderAppearance {
        if case .custom(let r) = k { return r.appearance }
        return k == .blink ? wp.blink : k == .posture ? wp.posture : .init()
    }
    func previewReminder(_ k: ReminderKind) { showReminder(k, now: Date(), preview: true) }
    private func chooseFile(_ t: String, _ p: String, _ types: [UTType], dir: URL? = nil) -> URL? {
        let o = NSOpenPanel()
        (o.title, o.prompt, o.allowedContentTypes, o.canChooseDirectories) = (t, p, types, false)
        (o.allowsMultipleSelection, o.directoryURL) = (false, dir ?? o.directoryURL)
        return o.runModal() == .OK ? o.url : nil
    }
    func addExcludedApp() {
        let d0 = URL(fileURLWithPath: "/Applications")
        guard let u = chooseFile("Pause when this app is active", "Add App", [.application], dir: d0),
            let id = Bundle(url: u)?.bundleIdentifier, id != Bundle.main.bundleIdentifier
        else { return }
        if !s.excludedBundleIDs.contains(id) { settings.excludedBundleIDs.append(id) }
    }
    func removeExcludedApp(_ id: String) { settings.excludedBundleIDs.removeAll { $0 == id } }
    func chooseBreakImage() {
        let u = us(j(&breakImageError, nil)) { chooseFile("Choose a break picture", "Choose Picture", [.image]) }
        guard let u else { return }
        do { try importBreakImage(from: u) } catch {
            breakImageError = "Could not use this picture. \(error.localizedDescription)"
        }
    }
    func importBreakImage(from url: URL) throws {
        let (lim, err, acc) = (15_728_640, CocoaError(.fileReadTooLarge), url.startAccessingSecurityScopedResource())
        defer { if acc { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let sz = info.fileSize, 0 < sz, sz <= lim else { throw err }
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        guard let data = try h.read(upToCount: lim + 1), !data.isEmpty, data.count <= lim else { throw err }
        guard let rawImg = NSImage(data: data), rawImg.isValid else { throw CocoaError(.fileReadCorruptFile) }
        let (dest, nm) = (cf.dir.sub("break-background"), url.lastPathComponent)
        try z(fm.createDirectory(at: cf.dir, withIntermediateDirectories: true), wr(data, dest))
        let img = loadBreakImage(at: dest.path, maxPixelSize: maxBreakImagePixels()) ?? rawImg
        sched.imgTask?.cancel()
        (sched.imgTask, sched.imgGen) = (nil, sched.imgGen + 1)
        let ns = md(s) { ($0.breakImagePath, $0.breakImageName, $0.breakTheme) = (dest.path, nm, "blurImage") }
        (breakImage, breakImageError, settings) = (img, nil, ns)
    }
    func ensureBreakImageLoaded() {
        guard breakImage == nil, let p = s.breakImagePath else { return }
        sched.imgTask?.cancel()
        (sched.imgTask, sched.imgGen) = (nil, sched.imgGen + 1)
        breakImage = loadBreakImage(at: p, maxPixelSize: maxBreakImagePixels())
    }
    func prewarmBreakImageAsync() {
        guard s.breakTheme == "blurImage", breakImage == nil, let p = s.breakImagePath, sched.imgTask == nil else {
            return
        }
        let (gen, maxPx) = (sched.imgGen + 1, maxBreakImagePixels())
        sched.imgGen = gen
        sched.imgTask = Task { [weak self] in
            let cg = await Task.detached(priority: .userInitiated) {
                loadBreakCGImage(at: p, maxPixelSize: maxPx)
            }.value
            guard !Task.isCancelled, let self, self.sched.imgGen == gen else { return }
            self.sched.imgTask = nil
            guard self.s.breakImagePath == p, self.breakImage == nil else { return }
            if let cg {
                self.breakImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                self.breakImage = loadBreakImage(at: p, maxPixelSize: maxPx)
            }
        }
    }
    func evictBreakImageIfIdle() {
        guard let cd = coordinator, cd.dash?.isVisible != true, cd.brk.w.isEmpty, !pv, !rs, !hu else { return }
        sched.imgTask?.cancel()
        (sched.imgTask, sched.imgGen) = (nil, sched.imgGen + 1)
        if breakImage != nil { breakImage = nil }
    }
    func removeBreakImage() {
        let th = s.breakTheme == "blurImage" ? "blur" : s.breakTheme
        let ns = md(s) { ($0.breakImagePath, $0.breakImageName, $0.breakTheme) = (nil, nil, th) }
        (settings, breakImageError) = (ns, nil)
    }
    func previewBreak(kind k: BreakKind = .short) {
        let n = Date()
        !rs && !qt ? z(j(&previewBreakKind, k), j(&cx.pt, bt(k)), j(&isPreviewing, true), fin(n, false, true)) : ui(n)
    }
    func closePreview(now n: Date = Date()) {
        if pv { z(pen ? engine.restartWarning(now: n) : (), j(&isPreviewing, false), j(&cx.pt, nil), ui(n)) }
    }
    func chooseBreakSound(_ st: BreakSoundStage) throws {
        guard let u = chooseFile("Choose \(st.title.lowercased()) sound", "Import Sound", [.audio]) else { return }
        try svc.snd.importSound(from: u, for: st)
        settings.breakSounds[keyPath: st.customName] = u.lastPathComponent
    }
    func previewBreakSound(_ st: BreakSoundStage) {
        if !qt, s.soundEnabled, s.breakSounds[keyPath: st.enabled] { svc.snd.play(st, settings: s.breakSounds) }
    }
    func setSleeping(_ v: Bool, now n: Date = Date()) { z(j(&st.sl, v), sysPause(v, !v, n)) }
    func setLocked(_ v: Bool) { z(j(&id.lk, v), sysPause(v, !v)) }
    func setDisplaySleeping(_ v: Bool) { z(j(&id.ds, v), sysPause(v, false)) }
    private func sysPause(_ p: Bool, _ rel: Bool, _ n: Date = Date()) {
        if sched.run && p && (!pd || cw) { flushActiveElapsed(now: n) }
        (d.pl, sched.up) = (n, ProcessInfo.processInfo.systemUptime)
        z(p ? z(closePreview(now: n), dm(n)) : rel ? reloadFocus(n, force: true) : (), fin(n))
    }
    func activeApplicationChanged() {
        let n = Date()
        reloadFocus(n, force: false)
        fin(n)
    }
    func handleClockOrCalendarChange() {
        HMCache.shared.clear()
        (sched.sysCal, sched.pCache, sched.pmCache) = (.current, nil, nil)
        let n = Date()
        sched.run ? pulse(now: n) : fin(n)
    }
    func handleMonitorChange() {
        let n = Date()
        sched.run ? pulse(now: n) : fin(n)
    }
    func refreshForUI() {
        let n = Date()
        if sched.run { pulse(now: n) } else { ui(n) }
    }
    func timerStatus(at n: Date = Date()) -> TimerStatus {
        func mk(
            _ t: String, _ y: String, _ s: Int? = nil, _ d: TimerStatus.DetailSpec = .none, _ dt: Date? = nil
        ) -> TimerStatus {
            .init(title: t, symbol: y, seconds: s, detail: d, scheduledDate: dt)
        }
        let sc = fc && pb == nil ? npb(n) : nil
        if pv { return mk("Break preview", "eye", nil, .none, sc?.date) }
        if hold { return mk("Break complete", "checkmark.circle") }
        if isStopped && !act { return mk("Reminders are off", "eye.slash") }
        if pd { return mk(pr ?? "Paused", "pause.circle", nil, r > 0 ? .pausedRemaining(r) : .none) }
        let liveR = sched.run && !pd && !hold && !sr ? dl.map { max(0, Int(ceil(dt($0, n)))) } ?? r : r
        if rs { return mk(sr ? "Strict break ends" : "Break ends", sr ? "lock" : "eye.fill", liveR) }
        if e.phase == .preparing && liveR == 0 {
            return mk("Waiting for a pause", "hourglass", nil, .text("Starts after 3 seconds of inactivity."))
        }
        let dur = sc.map { $0.plan.durationMinutes * 60 } ?? e.nextBreakDurationSeconds
        let rem = sc.map { max(0, Int(ceil(dt($0.date, n)))) } ?? liveR
        let i = pb != nil || sc != nil ? 0 : e.currentBreakSource == .custom ? 1 : e.currentBreakKind == .long ? 2 : 3
        let tb = [("Planned break", "calendar"), ("Custom break", "timer")]
        let (tt, sy) = i < 2 ? tb[i] : i == 2 ? ("Long break", "figure.walk") : ("Eye break", "eye")
        return mk(tt, sy, rem, .scheduled(duration: dur, at: sc?.date ?? dl), sc?.date)
    }
    private func liveElapsed(_ n: Date) -> Double {
        let up = ProcessInfo.processInfo.systemUptime
        let maxEl = sched.run ? max(2.0, min(max(0, up - sched.up) + 0.5, 86_400)) : 2.0
        return max(0, min(dt(n, d.pl), maxEl))
    }
    private func flushActiveElapsed(now n: Date) {
        let el = liveElapsed(n)
        guard el > 0 else { return }
        let k = currentCal
        if cf.p && s.recordScreenTime {
            let isec = prov.idle()
            let trk = !pv && isec.isFinite && isec < 120 && (fc || e.phase == .preparing)
            let br = s.browser.tracksDomains ? svc.br : nil
            screenTime.sample(now: n, elapsed: el, tracking: trk, perApp: s.recordAppUsage, browser: br, calendar: k)
        }
        if (fc || cw) && !rpv && !pv {
            w.b += el
            w.p += el
            for cr in s.customWellnessReminders where cr.isEnabled { w.c[cr.id, default: 0] += el }
        }
        (d.pl, sched.up) = (n, ProcessInfo.processInfo.systemUptime)
    }
    fileprivate func pulse(now n: Date = Date(), inputIdleSeconds: Double? = nil) {
        let k = currentCal
        let (isec, el) = (inputIdleSeconds ?? prov.idle(), liveElapsed(n))
        sched.lastIdle = isec.isFinite ? max(0, isec) : 0
        z(reloadFocus(n), syncPause(n, isec))
        let day = k.startOfDay(for: n)
        if cf.p && (s.recordScreenTime || c.day != day) {
            let trk = s.recordScreenTime && !pv && isec.isFinite && isec < 120 && (fc || e.phase == .preparing)
            let br = s.browser.tracksDomains ? svc.br : nil
            screenTime.sample(now: n, elapsed: el, tracking: trk, perApp: s.recordAppUsage, browser: br, calendar: k)
        }
        if !pd && !sr {
            var u = e
            let (p, a) = (npb(n, k), isec.isFinite && isec >= 3 && !pv && !rpv)
            let pre = p.map { u.plannedBreak == nil && dt($0.date, n) <= 5 } == true
            var ev = pre ? u.preparePlannedBreak(p!, now: n) : []
            if !pre { ev = u.tick(now: n, allowAutomaticBreak: a, deferRegularBreak: p != nil) }
            let zf = u.phase == .focusing && u.remainingSeconds == 0
            let pt = zf && p.map { ceil(dt($0.date, n)) != ceil(dt($0.date, d.pl)) } == true
            let chg = u.remainingSeconds != r || u.phase != e.phase || !ev.isEmpty
            z(chg ? j(&engine, u) : pt ? objectWillChange.send() : (), cs(ev, n))
        }
        if c.cal != k || c.day != day {
            objectWillChange.send()
            sched.nextMid = k.dateInterval(of: .day, for: day)?.end ?? .distantPast
        }
        (d.fl, d.pl, c.cal, c.day) = (nil, n, k, day)
        sched.up = ProcessInfo.processInfo.systemUptime
        if (fc || cw) && !rpv && !pv {
            w.b += el
            w.p += el
            for cr in s.customWellnessReminders where cr.isEnabled { w.c[cr.id, default: 0] += el }
            if rt == nil {
                let p = s.postureReminderEnabled && w.p >= Double(s.postureIntervalMinutes * 60)
                let b = !p && s.blinkReminderEnabled && w.b >= Double(s.blinkIntervalMinutes * 60)
                p ? z(j(&w.p, 0), showReminder(.posture, now: n)) : b ? z(j(&w.b, 0), showReminder(.blink, now: n)) : ()
                if !p, !b,
                    let cr = s.customWellnessReminders.first(where: {
                        $0.isEnabled && w.c[$0.id, default: 0] >= Double($0.intervalMinutes * 60)
                    })
                {
                    z(j(&w.c[cr.id], 0), showReminder(.custom(cr), now: n))
                }
            }
        }
        if let e = d.re, n >= e || dt(e, n) > 10 { dismissReminder(previewExpired: rpv, now: n) }
        z(
            d.ee.map { n >= $0 || dt($0, n) > 2 } == true ? z(j(&d.ee, nil), j(&escapeArmed, false)) : (),
            ui(n, idle: isec))
    }
    private func fastCountdownTick(now n: Date = Date()) {
        let k = sched.sysCal
        guard sched.run, fc, !pd, !pv, rt == nil, c.cal == k, n < sched.nextMid,
            sched.fullAt.map({ n < $0 }) ?? true
        else { return pulse(now: n) }
        var u = e
        let p = npb(n, k)
        let ev = u.tick(now: n, allowAutomaticBreak: false, deferRegularBreak: p != nil)
        if !ev.isEmpty || u.phase != e.phase { return pulse(now: n) }
        let zf = u.phase == .focusing && u.remainingSeconds == 0
        if u.remainingSeconds != r {
            engine = u
        } else if zf, p != nil {
            objectWillChange.send()
        }
        if let cd = coordinator { cd.updateStatusItem(ts(n), fastTick: !cd.st.o && !cd.stW.hv) }
        rescheduleTimer(now: n, keepFull: true)
    }
    private func idleReturnTick(now n: Date = Date()) {
        guard sched.run, pd, pr == "Away from your Mac", sched.fullAt.map({ n < $0 }) ?? true else {
            return pulse(now: n)
        }
        let isec = prov.idle()
        let th = Double(s.idleThresholdMinutes * 60)
        if isec.isFinite && isec >= th {
            sched.lastIdle = isec
            return rescheduleTimer(now: n, keepFull: true)
        }
        pulse(now: n, inputIdleSeconds: isec)
    }
    private func computeFullWake(now n: Date, idle isec: Double) -> (date: Date?, tol: Double, idleReturn: Bool) {
        if sr {
            let rem = max(0.05, dl.map { dt($0, n) } ?? Double(r))
            var next = n + rem
            if !hidesStrictBreakWindows && svc.br.hasRegisteredBrowser { next = min(next, n + 3.5) }
            return (next, 0.05, false)
        }
        if st.sl || id.ds || id.lk { return (nil, 0, false) }
        var next: Date?
        var tight = false
        func cap(_ d: Date?, _ isTight: Bool = true) {
            guard let d else { return }
            if next == nil || d < next! {
                (next, tight) = (d, isTight)
            } else if abs(dt(d, next!)) <= 0.1 && isTight {
                tight = true
            }
        }
        let k = currentCal
        if let re = d.re { cap(max(n + 0.02, re), true) }
        if let ee = d.ee { cap(max(n + 0.02, ee), true) }
        if isStopped && !act { return (next, next != nil ? 0.05 : 0, false) }
        if st.man, let un = st.un {
            cap(max(n + 0.02, un), true)
            if !k.isDate(un, inSameDayAs: n), let mid = k.dateInterval(of: .day, for: n)?.end { cap(mid, true) }
        }
        if rs {
            if !hold { cap(max(n + 0.02, dl ?? n + Double(max(1, r))), true) }
            if svc.br.hasRegisteredBrowser { cap(n + 3.5, false) }
            return (next, tight ? 0.05 : 0.2, false)
        }
        if e.phase == .preparing && !pd {
            if r > 0 {
                let rem = max(0.05, dl.map { dt($0, n) } ?? Double(r))
                let dropIn = rem - Double(max(0, Int(ceil(rem)) - 1))
                cap(n + min(0.5, max(0.05, dropIn + 0.02)), true)
            } else {
                cap(n + (isec.isFinite ? max(0.25, min(0.5, 3.0 - isec)) : 0.5), true)
            }
            return (next, 0.05, false)
        }
        if let ae = st.ae, ap.resumeDelaySeconds > 0 {
            let resumeAt = ae + Double(ap.resumeDelaySeconds)
            if resumeAt > n { cap(resumeAt, true) }
        }
        if !st.man && s.workSchedule.isEnabled { cap(s.workSchedule.nextTransitionDate(after: n, calendar: k), true) }
        if fc {
            if let fd = e.focusDeadline { cap(max(n + 0.25, fd - Double(BreakEngine.headsUpSeconds)), true) }
            if let p = npb(n, k) { cap(max(n + 0.25, p.date - Double(BreakEngine.headsUpSeconds)), true) }
        }
        if (fc || cw) && !rpv && !pv && rt == nil {
            if s.blinkReminderEnabled { cap(n + max(0.25, Double(s.blinkIntervalMinutes * 60) - w.b), false) }
            if s.postureReminderEnabled { cap(n + max(0.25, Double(s.postureIntervalMinutes * 60) - w.p), false) }
            for cr in s.customWellnessReminders where cr.isEnabled {
                cap(n + max(0.25, Double(cr.intervalMinutes * 60) - w.c[cr.id, default: 0]), false)
            }
        }
        var idleReturn = false
        if s.idlePauseEnabled {
            let th = Double(s.idleThresholdMinutes * 60)
            let curIdle = isec.isFinite ? max(0, isec) : 0
            if fc {
                cap(n + max(1.0, th - curIdle), false)
            } else if pd && pr == "Away from your Mac" {
                idleReturn = true
            } else if pd && s.resetAfterIdle {
                let rTh = Double(ap.idleResetThresholdMinutes * 60)
                let done = id.on && (rTh == 0 || id.mx >= rTh || (id.t0.map { dt(n, $0) >= rTh } ?? false))
                if !done {
                    if let t0 = id.t0 {
                        cap(n + min(10.0, max(1.0, rTh - dt(n, t0))), false)
                    } else {
                        cap(n + max(1.0, th - curIdle), false)
                    }
                }
            }
        }
        if cf.p && s.recordScreenTime && !pv && fc {
            let curIdle = isec.isFinite ? max(0, isec) : 0
            if s.browser.tracksDomains {
                cap(n + 2.0, false)
            } else if curIdle < 120 {
                cap(n + min(60.0, max(2.0, 120.0 - curIdle)), false)
            }
        }
        if svc.br.hasRegisteredBrowser { cap(n + 3.5, false) }
        if cf.p && cf.foc && (ap.requiresFocusToRun || FPI.pausesCurrentFocus || FPI.enablesCurrentFocus) {
            cap(max(n + 1.0, f.fa + 60.0), false)
        }
        if prov.ad == nil, let monNext = svc.act.nextReevalDate, monNext > n { cap(monNext, true) }
        guard let next else { return (nil, 0, idleReturn) }
        let delay = max(0, dt(next, n))
        return (next, tight ? 0.05 : min(2.0, max(0.15, delay * 0.1)), idleReturn)
    }
    func rescheduleTimer(now n: Date = Date(), idle: Double? = nil, keepFull: Bool = false) {
        guard sched.run else { return }
        let fullDate: Date?
        let fullTol: Double
        let idleRet: Bool
        if keepFull {
            (fullDate, fullTol, idleRet) = (sched.fullAt, sched.fullTol, pd && pr == "Away from your Mac")
        } else {
            let isec =
                idle
                ?? (s.idlePauseEnabled && !isStopped && !act && !(st.sl || id.ds || id.lk)
                    ? prov.idle() : sched.lastIdle)
            (fullDate, fullTol, idleRet) = computeFullWake(now: n, idle: isec)
            (sched.fullAt, sched.fullTol) = (fullDate, fullTol)
        }
        var fireAt = fullDate
        var tol = fullTol
        var mode = WakeMode.full
        let cd = coordinator
        let liveUI =
            s.showCountdownInMenuBar || cd?.st.o == true || cd?.stW.hv == true
            || (cd?.dash?.isVisible == true && selectedPage == "general")
        if rs && !hold && !hidesStrictBreakWindows {
            let rem = max(0.05, dl.map { dt($0, n) } ?? Double(r))
            let dropIn = rem - Double(max(0, Int(ceil(rem)) - 1))
            let secDate = n + max(0.05, dropIn + 0.02)
            fireAt = fullDate.map { min($0, secDate) } ?? secDate
            (tol, mode) = (0.05, .full)
        } else if fc && liveUI && !pv && rt == nil, let due = (pb == nil ? npb(n)?.date : nil) ?? e.focusDeadline {
            let rem = max(0, dt(due, n))
            let dropIn = rem - Double(max(0, Int(ceil(rem)) - 1))
            let secDate = n + max(0.05, dropIn + 0.02)
            if fullDate == nil || secDate + 0.05 < fullDate! {
                (fireAt, tol, mode) = (secDate, rem > 10 ? 0.15 : 0.05, .fastCountdown)
            }
        } else if idleRet {
            let retDate = n + 1.5
            if fullDate == nil || retDate + 0.05 < fullDate! {
                (fireAt, tol, mode) = (retDate, 0.5, .idleReturn)
            }
        }
        guard let fireAt else {
            t.pl?.invalidate()
            (t.pl, sched.wake, sched.mode) = (nil, nil, .full)
            return
        }
        if t.pl != nil, sched.mode == mode, let cur = sched.wake, abs(dt(fireAt, cur)) <= 0.05,
            abs(sched.tol - tol) <= 0.05
        {
            return
        }
        t.pl?.invalidate()
        let delay = max(0.02, dt(fireAt, n))
        (sched.wake, sched.tol, sched.mode) = (fireAt, tol, mode)
        t.pl = once(delay, tol) { [weak self] id in
            guard let self, self.t.pl.map(OI.init) == id else { return }
            (self.t.pl, self.sched.wake) = (nil, nil)
            switch mode {
            case .full: self.pulse()
            case .fastCountdown: self.fastCountdownTick()
            case .idleReturn: self.idleReturnTick()
            }
        }
    }
    private static var inputIdleSeconds: Double {
        let s = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: .max)!)
        return inputIdleSeconds(NSEvent.pressedMouseButtons, s)
    }
    fileprivate static func inputIdleSeconds(_ b: Int, _ s: Double) -> Double { b != 0 ? 0 : s }
    private var strictElapsed: Double? {
        guard sr, let s = t.sc else { return nil }
        return us(s.duration(to: prov.clk()).components) { max(0, Double($0.seconds) + Double($0.attoseconds) * 1e-18) }
    }
    fileprivate func syncPause(_ n: Date, _ inputIdle: Double? = nil) {
        if sr {
            var u = e
            let ev = u.tick(now: n, strictElapsed: strictElapsed)
            if u.remainingSeconds != r || u.phase != e.phase || u.countdownDeadline != dl || !ev.isEmpty { engine = u }
            if us(cs(ev, n), { sr }) { return }
        }
        let (prev, isec, k, expU) = (d.pl, inputIdle ?? prov.idle(), currentCal, st.un.flatMap { n >= $0 ? $0 : nil })
        if expU != nil { (st.man, st.un, sched.pmCache) = (false, nil, nil) }
        syncActivityMonitoring(n)
        let (rest, sleep, wasAd, fp) = (act, st.sl || id.ds, q(st.ad, j(&st.ad, false)), cf.p && FPI.pausesCurrentFocus)
        let higher: String? = {
            if sleep || id.lk { return sleep ? "Computer is asleep" : "Screen is locked" }
            if isStopped && !rest { return "Reminders are off" }
            if man {
                guard let un = st.un else { return "Paused" }
                let day = k.startOfDay(for: n)
                if let pc = sched.pmCache, pc.un == un && pc.day == day && pc.cal == k { return pc.text }
                let txt = "Paused until \(k.isDate(un, inSameDayAs: n) ? "" : "tomorrow at ")\(hm(un))"
                sched.pmCache = (un, day, k, txt)
                return txt
            }
            if let r = recordingAwareness.pauseReason { return q(r, j(&st.ad, true)) }
            if rest { return nil }
            let wf = cf.p && cf.foc && ap.requiresFocusToRun && !FPI.enablesCurrentFocus
            if wf { return "Waiting for a Focus that enables breaks" }
            if !s.workSchedule.allowsBreaks(at: n, calendar: k) { return "Outside scheduled hours" }
            let r = prov.ad?() ?? svc.act.pauseReason(settings: s, now: n, focusIsPaused: fp)
            return r.map { q($0, j(&st.ad, true)) }
        }()
        let (th, rem) = (Double(s.idleThresholdMinutes * 60), dl.map { dt($0, n) } ?? Double(r))
        let nat =
            higher == nil && (fc || (pd && pr == "Away from your Mac")) && s.resetAfterIdle
            && ap.idleResetThresholdMinutes == 0 && !pv && !rpv && !act && !pen && e.currentBreakKind == .short
            && e.snoozedDurationSeconds == nil && rem <= Double(BreakEngine.headsUpSeconds) && npb(n, k) == nil
        let thresh = nat ? min(th, Double(s.breakDurationSeconds)) : th
        let ip = !rest && s.idlePauseEnabled && isec.isFinite && isec >= thresh
        if ip || (sleep && !rest && s.idlePauseEnabled) { (id.on, id.t0) = (true, id.t0 ?? (ip ? n - isec : n)) }
        if !sleep && !id.lk, let s0 = id.t0, !isec.isFinite || isec < thresh {
            (id.mx, id.t0) = (max(id.mx, dt(isec.isFinite && n - max(0, isec) >= s0 ? n - max(0, isec) : n, s0)), nil)
        }
        st.ae = st.ad || !pen ? nil : wasAd ? n : st.ae.flatMap { n < $0 ? nil : $0 }
        let dly = st.ae.map { n < $0 + Double(ap.resumeDelaySeconds) } == true ? "Resuming after automatic pause" : nil
        if let rsn = higher ?? (ip ? "Away from your Mac" : nil) ?? dly {
            if !rest && d.fp == nil { d.fp = n }
            if !pd || pr != rsn { z(cs(engine.pause(now: n, reason: rsn, until: nil), n), dm(n)) }
        } else if pd {
            let (idleDur, pausedFor) = (max(id.mx, id.t0.map { dt(n, $0) } ?? 0), d.fp.map { max(0, dt(n, $0)) } ?? 0)
            let outFl: Date? =
                pr == "Outside scheduled hours"
                ? (dt(n, prev) <= 2.0
                    ? prev
                    : s.workSchedule.nextTransitionDate(after: n - 2.0, calendar: k).flatMap { $0 <= n ? $0 : nil })
                : nil
            let expFl: Date? = expU.flatMap {
                $0 >= prev && $0 <= n && dt(n, $0) <= 2.0 ? (dt(n, prev) <= 2.0 ? prev : $0) : nil
            }
            (d.fp, d.fl, d.pl, sched.up) = (nil, outFl ?? expFl, n, ProcessInfo.processInfo.systemUptime)
            let schedBreak = pb != nil || e.snoozedDurationSeconds != nil
            let rIdle = id.on && s.resetAfterIdle && idleDur >= Double(ap.idleResetThresholdMinutes * 60)
            let rst = !rest && (schedBreak ? pausedFor >= Double(r) : rIdle)
            let snz = !rst && !rest && !schedBreak && pausedFor >= 300 && r < 60
            if rst { z(pb.map { markPlan($0, n) }, j(&t.snz, 0)) }
            z(snz ? engine.snooze(seconds: 60 - r, now: n) : !rst && pen ? engine.restartWarning(now: n) : ())
            if rst || (!rest && pausedFor >= 300) { w = (0, 0, [:]) }
            let ev = engine.resume(now: n, reset: rst, allowAutomaticBreak: false, deferRegularBreak: npb(n, k) != nil)
            z(cs(ev, n), j(&id.on, false), j(&id.t0, nil), j(&id.mx, 0))
        }
    }
    private func cs(_ events: [EngineEvent], _ n: Date = Date()) {
        for ev in events {
            switch ev {
            case .headsUp:
                if !rpv { dm(n) }
                prewarmBreakImageAsync()
            case .breakStarted(let k):
                (t.sc, cx.at, isPreviewing, w.b) = (sr ? prov.clk() : nil, bt(k), false, 0)
                z(pb.map { markPlan($0, n) }, cf.p ? runBreakShortcut(.started) : (), dm(n), previewBreakSound(.start))
                coordinator?.announce(ts(n).spokenSummary)
            case .breakFinished(let rec):
                (t.sc, cx.at, st.af, t.snz) = (nil, nil, false, 0)
                z(cf.p ? runBreakShortcut(.finished) : (), appendRecord(rec), sv(records, "history.v1"))
                if rec.completed { z(previewBreakSound(.end), !qt ? coordinator?.announce("Break complete") : nil) }
                if st.man || isStopped { syncPause(rec.date) }
            }
        }
    }
    func runBreakShortcut(_ ev: BreakShortcutEvent) {
        let name = q(ev == .started ? s.breakStartShortcut : s.breakEndShortcut, j(&breakShortcutResult, nil))
        if !name.isEmpty { svc.sc.run(name, event: ev) { [weak self] in self?.breakShortcutResult = $0 } }
    }
    func nextPlannedBreak(now n: Date, calendar k: Calendar) -> PlannedBreakOccurrence? {
        if !act, let plan = pb { return plan }
        guard !act, e.snoozedDurationSeconds == nil, !s.plannedBreaks.isEmpty else { return nil }
        let (end, base) = (e.focusDeadline ?? n + Double(r), d.fl.flatMap { dt(n, $0) <= 2.0 ? $0 : nil } ?? d.pl)
        let (from, through) = (
            max(min(base, n), n - Double(BreakEngine.headsUpSeconds)), min(end + 300, n + 8 * 86_400)
        )
        if let pc = sched.pCache, pc.gen == sched.pGen, pc.cal == k, from >= pc.from {
            if let occ = pc.occ {
                if occ.date >= from && occ.date <= through { return occ }
            } else if through <= pc.through {
                return nil
            }
        }
        let res = BreakPlanner.next(in: s.plannedBreaks, from: from, through: through, calendar: k, handled: hp)
        sched.pCache = (sched.pGen, k, from, through, res)
        return res
    }
    private func markPlan(_ occ: PBO, _ n: Date) {
        t.use.handledPlans = md(hp.filter { $0.value >= n - 172_800 }) { $0[occ.plan.id] = occ.date }
        (sched.pGen, sched.pCache) = (sched.pGen + 1, nil)
        sv(t.use, "scheduleUsage.v1")
    }
    fileprivate func showReminder(_ k: ReminderKind, now n: Date, preview: Bool = false) {
        guard !pv && !rs && !qt && (preview || !pd || cw) else { return }
        var (show, dur, tone) = (true, 1.5, k == .blink ? wp.blinkTone : wp.postureTone)
        if case .custom(let r) = k { (show, dur, tone) = (r.showsOnScreen, 4, r.tone) }
        if show {
            (expiredReminderPreview, reminderKind, isReminderPreview) = (false, k, preview)
            z(
                j(&reminderText, k.message), j(&d.re, n + dur), coordinator?.synchronizeReminder(),
                rescheduleTimer(now: n))
        }
        if k != .headsUp { svc.snd.playWellnessTone(tone, volume: wp.volume) }
    }
    private func reloadFocus(_ n: Date = Date(), force: Bool = false) {
        let fp = FPI.pausesCurrentFocus || FPI.enablesCurrentFocus
        guard cf.p, cf.foc, sched.run, f.ft == nil, force || ((ap.requiresFocusToRun || fp) && abs(dt(n, f.fa)) >= 60)
        else { return }
        let gen = q(f.fg + 1, j(&f.fg, f.fg + 1), j(&f.fa, n))
        f.ft = Task { [weak self] in
            let changed = await FPI.reloadCurrent()
            guard !Task.isCancelled, let self, self.f.fg == gen else { return }
            self.f.ft = nil
            if self.sched.run, changed { self.handleFocusFilterChanged() }
        }
    }
    func refreshBrowserBridge(now n: Date = Date()) {
        svc.br.publish(
            preferences: s.browser, tracksScreenTime: s.recordScreenTime, resting: rs && !pv,
            strict: sr, strictDeadline: sr ? dl : nil, now: n)
    }
    func refreshLaunchAtLoginStatus() {
        guard cf.p else { return }
        let (sm, exp) = us(SMAppService.mainApp.status) { ($0, $0 == .enabled || $0 == .requiresApproval) }
        z(s.launchAtLogin != exp ? z(j(&t.sy, true), j(&settings.launchAtLogin, exp), j(&t.sy, false)) : ())
        z(j(&launchAtLoginError, sm == .requiresApproval ? Self.loginTxt : nil))
    }
    fileprivate func ui(_ n: Date = Date(), idle: Double? = nil) {
        let st = q(ts(n), refreshBrowserBridge(now: n))
        z(cf.wid ? wpb.publish(engine: e, stopped: isStopped, scheduledDate: st.scheduledDate) : ())
        z(!rs || pv || sr ? z(j(&d.ee, nil), escapeArmed ? j(&escapeArmed, false) : ()) : ())
        if let cd = coordinator { z(cd.synchronizeBreakWindows(), cd.synchronizeReminder(), cd.updateStatusItem(st)) }
        if !hu && !rs && !pv { evictBreakImageIfIdle() }
        rescheduleTimer(now: n, idle: idle)
    }
    private func onSettings(_ o: AppSettings) {
        guard !t.sy else { return }
        let n = q(Date(), j(&t.sy, true), settings.normalize())
        if o.plannedBreaks != s.plannedBreaks { (sched.pGen, sched.pCache) = (sched.pGen + 1, nil) }
        if o.browser != s.browser { svc.br.invalidateRegistrationCache() }
        if o.recordScreenTime && !s.recordScreenTime { screenTime.save(now: n) }
        if o.breakImagePath != s.breakImagePath {
            sched.imgTask?.cancel()
            (sched.imgTask, sched.imgGen) = (nil, sched.imgGen + 1)
            let needImg =
                coordinator == nil || coordinator?.dash?.isVisible == true || !(coordinator?.brk.w.isEmpty ?? true)
            let img = needImg ? loadBreakImage(at: s.breakImagePath, maxPixelSize: maxBreakImagePixels()) : nil
            z(j(&breakImage, img), j(&breakImageError, nil))
            z(s.breakImagePath == nil ? try? fm.removeItem(at: cf.dir.sub("break-background")) : nil)
        } else if o.breakTheme != s.breakTheme && s.breakTheme == "blurImage" {
            if coordinator == nil || coordinator?.dash?.isVisible == true || !(coordinator?.brk.w.isEmpty ?? true) {
                ensureBreakImageLoaded()
            }
        }
        for k in BreakSoundStage.allCases where o.breakSounds[keyPath: k.customName] != nil {
            if s.breakSounds[keyPath: k.customName] == nil { svc.snd.removeCustomSound(k) }
        }
        let c = o.breakStartShortcut != s.breakStartShortcut && s.breakStartShortcut.isEmpty
        if c || (o.breakEndShortcut != s.breakEndShortcut && s.breakEndShortcut.isEmpty) { breakShortcutResult = nil }
        engine.updateSettings(s, now: n, strictElapsed: strictElapsed)
        if let p = pb, !act, !s.plannedBreaks.contains(p.plan) {
            z(cs(engine.skipBreak(now: n), n), j(&t.snz, 0), j(&d.fp, nil))
        }
        if o.blinkReminderEnabled != s.blinkReminderEnabled { w.b = 0 }
        if o.postureReminderEnabled != s.postureReminderEnabled { w.p = 0 }
        if o.customWellnessReminders != s.customWellnessReminders {
            let k: (CWR) -> String = { "\($0.id)|\($0.isEnabled)|\($0.intervalMinutes)" }
            let keep = Set(o.customWellnessReminders.map(k))
            w.c = w.c.filter { id, _ in s.customWellnessReminders.contains { $0.id == id && keep.contains(k($0)) } }
        }
        if o.launchAtLogin != s.launchAtLogin && cf.p {
            let sm = q(SMAppService.mainApp, j(&launchAtLoginError, nil))
            do {
                if s.launchAtLogin { if sm.status != .enabled { try sm.register() } } else { try sm.unregister() }
                if s.launchAtLogin && sm.status == .requiresApproval { launchAtLoginError = Self.loginTxt }
            } catch {
                let p = "Could not update launch at login. Keep Wink in Applications and try again."
                launchAtLoginError = "\(p) \(error.localizedDescription)"
                settings.launchAtLogin = sm.status == .enabled
            }
        }
        z(sv(s, "settings.v1"), j(&t.sy, false), o.appearance != s.appearance ? coordinator?.applyAppearance() : nil)
        if o.globalShortcuts != s.globalShortcuts { coordinator?.refreshGlobalShortcuts() }
        if o.adaptivePause.pauseForDisplayMirroring != ap.pauseForDisplayMirroring {
            syncDisplayObserver()
            refreshDisplayMirroring()
        }
        fin(n)
    }
    private func sv<T: Encodable>(_ x: T, _ k: String) { if cf.p, let d = try? je.encode(x) { cf.u.set(d, forKey: k) } }
    static func smokeTestFailures() -> [String] { runSmokeSuite() }
    static func breakImageSmokeCheck(presentationMatches f: (AppModel) -> Bool) -> Bool { runImageSmoke(f) }
    func countdownSmokeCheck(presentationMatches: () -> Bool) -> Bool { runCountdownSmoke(self, presentationMatches) }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private typealias M = NSMenu
    fileprivate static let gap = NSSize(
        width: ViewSpacing.standardDistance(along: .horizontal), height: ViewSpacing.standardDistance(along: .vertical))
    fileprivate static let strictO: PO = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableHideApplication]
    fileprivate struct StatusWidthKey: Hashable {
        let digits: Int
        let symbol: String
    }
    private(set) var model: AppModel!
    private var m: AppModel { model }
    fileprivate var st = (i: NSStatusItem?.none, y: String?.none, o: false, t: String?.none)
    fileprivate var stW = (hv: false, ta: NSTrackingArea?.none, k: StatusWidthKey?.none, c: [StatusWidthKey: CGFloat]())
    fileprivate var dash: NSWindow?
    fileprivate var brk = (w: [NSWindow](), f: Timer?.none, p: NSRunningApplication?.none, sg: "", id: String?.none)
    private var bSt = (pr: (o: PO, p: NSApplication.ActivationPolicy)?.none, rb: false, dv: false, st: false)
    fileprivate var rem = (p: NSPanel?.none, pt: Timer?.none, sh: false, loc: { NSEvent.mouseLocation })
    private var rSt = (f: Timer?.none, tp: String?.none, k: ReminderKind?.none, a: WellnessReminderAppearance())
    fileprivate var flg = (sm: false, op: false, an: true, rk: false, fl: false)
    private var obs: [(NotificationCenter, NSObjectProtocol)] = []
    private lazy var keys = GlobalShortcuts { [weak self] in self?.runKey($0) }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let (a, k, ud) = (CommandLine.arguments, "hasLaunched.v1", UserDefaults.standard)
        let (sm, inter) = (a.contains("--smoke-test"), a.contains("--smoke-test") && a.contains("--interactive"))
        let m = q(AppModel(persists: !sm, eagerBreakImage: false), NSApp.setActivationPolicy(.accessory))
        (flg.sm, flg.an, model, WinkScriptCommand.model, m.coordinator) = (sm, !sm || inter, m, m, self)
        if !sm { registerShortcutDependencies(m) }
        let off: [WritableKeyPath<AppSettings, Bool>] = [
            \.idlePauseEnabled, \.soundEnabled, \.postureReminderEnabled, \.pauseForMeetings, \.pauseForVideo,
        ]
        if sm { m.settings = md(m.s) { for k in off { $0[keyPath: k] = false } } }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let f = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        item.button.map { b in
            z(b.setAccessibilityLabel("Wink"), j(&b.imagePosition, .imageOnly), j(&b.font, f))
            let ta = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self,
                userInfo: nil)
            z(b.addTrackingArea(ta), j(&stW.ta, ta))
        }
        z(j(&item.menu, md(M()) { $0.delegate = self }), j(&st.i, item), updateStatusItem(m.ts()))
        typealias W = NSWorkspace
        let dc = DistributedNotificationCenter.default()
        func on(_ n: Notification.Name, _ c: NotificationCenter = ws.notificationCenter, _ f: @escaping DA) {
            let o = c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in if let self { f(self) } }
            }
            obs.append((c, o))
        }
        on(W.didActivateApplicationNotification) { $0.m.activeApplicationChanged() }
        on(W.activeSpaceDidChangeNotification) { $0.m.activeApplicationChanged() }
        z(on(W.willSleepNotification) { $0.m.sl(true) }, on(W.didWakeNotification) { $0.m.sl(false) })
        z(on(W.screensDidSleepNotification) { $0.m.ds(true) }, on(W.screensDidWakeNotification) { $0.m.ds(false) })
        on(.init("com.apple.screenIsLocked"), dc) { $0.m.setLocked(true) }
        on(.init("com.apple.screenIsUnlocked"), dc) { $0.m.setLocked(false) }
        on(NSApplication.didChangeScreenParametersNotification, .default) {
            z($0.m.refreshDisplayMirroring(), $0.synchronizeBreakWindows(), $0.rem.sh ? $0.rem.p.map($0.placeRem) : nil)
        }
        for n in [
            Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ] {
            on(n, .default) { $0.m.handleClockOrCalendarChange() }
        }
        z(refreshGlobalShortcuts(), applyAppearance(), m.begin(), inter ? j(&m.selectedPage, "general") : ())
        if !ud.bool(forKey: k) || a.contains("--show-dashboard") || flg.op || sm {
            z(showDashboard(), !sm ? ud.set(true, forKey: k) : ())
        }
        if sm && !inter { Task { @MainActor [weak self] in if let self { await runPlatformSmokeTest(self) } } }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        q(true, !m.sr ? showDashboard() : ())
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let u = BreakWidgetSnapshot.launchURL, urls.contains(u) else { return }
        model == nil ? j(&flg.op, true) : showDashboard(page: "general")
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        if let ta = stW.ta, let b = st.i?.button { b.removeTrackingArea(ta) }
        stW.ta = nil
        z(endDashboardEditing(), model?.stop(), keys.invalidate(), closeBrk(restore: false), hideRem())
        z(rem.p.map { z(j(&$0.contentView, nil), $0.close()) }, obs.map { $0.0.removeObserver($0.1) })
    }
    @objc func mouseEntered(with _: NSEvent) {
        stW.hv = true
        m.refreshForUI()
    }
    @objc func mouseExited(with _: NSEvent) {
        stW.hv = false
        m.rescheduleTimer()
    }
    func endDashboardEditing() { dash?.endFieldEditing() }
    private func ctr(_ sz: NSSize, in v: NSRect) -> NSRect {
        let av = v.insetBy(dx: Self.gap.width, dy: Self.gap.height)
        let (w, h) = (min(sz.width, av.width), min(sz.height, av.height))
        return .init(x: v.midX - w / 2, y: v.midY - h / 2, width: w, height: h)
    }
    func showDashboard(page: String? = nil) {
        guard !m.sr else { return }
        if let page { m.selectedPage = page }
        m.ensureBreakImageLoaded()
        if dash == nil {
            let msk: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            let r = NSRect(x: 0, y: 0, width: 740, height: 750)
            let w = DashboardWindow(contentRect: r, styleMask: msk, backing: .buffered, defer: false)
            (w.title, w.titleVisibility, w.titlebarAppearsTransparent) = ("Wink", .hidden, true)
            (w.titlebarSeparatorStyle, w.isMovableByWindowBackground) = (.none, false)
            (w.isReleasedWhenClosed, w.minSize, w.delegate) = (false, .init(width: 740, height: 500), self)
            let name = q(flg.sm ? "WinkDashboardSmoke-\(UUID().uuidString)" : "WinkDashboardExpanded", fillDash(w))
            let vis = (w.screen ?? NSScreen.main)?.visibleFrame ?? .init(x: 0, y: 0, width: 1440, height: 960)
            if !w.setFrameUsingName(name) { w.setFrame(ctr(.init(width: 740, height: 780), in: vis), display: false) }
            z(w.setFrameAutosaveName(name), j(&dash, w))
            if flg.sm { z(w.setFrameAutosaveName(""), NSWindow.removeFrame(usingName: name)) }
        }
        if let w = dash, w.contentViewController == nil {
            let (f0, scs) = (w.frame, NSScreen.screens)
            let v = (w.screen ?? NSScreen.main ?? scs.first)?.visibleFrame
            let f = v != nil && !scs.contains { $0.visibleFrame.intersects(f0) } ? ctr(f0.size, in: v!) : f0
            z(fillDash(w), w.setFrame(f, display: false))
        }
        if dash?.isMiniaturized == true { dash?.deminiaturize(nil) }
        z(dash?.makeKeyAndOrderFront(nil), NSApp.activate(ignoringOtherApps: true), m.refreshForUI())
    }
    private func fillDash(_ win: NSWindow) {
        let sp = md(NSSplitViewController()) { ($0.splitView.isVertical, $0.splitView.dividerStyle) = (true, .thin) }
        let sbVC = NSHostingController(rootView: DashboardSidebarView(model: m))
        let sb = md(NSSplitViewItem(sidebarWithViewController: sbVC)) {
            ($0.minimumThickness, $0.maximumThickness, $0.canCollapse) = (200, 200, false)
            ($0.allowsFullHeightLayout, $0.titlebarSeparatorStyle) = (true, .none)
        }
        let det = NSSplitViewItem(viewController: NSHostingController(rootView: DashboardView(model: m)))
        det.minimumThickness = 522
        #if compiler(>=6.2)
            if #available(macOS 26, *) { det.automaticallyAdjustsSafeAreaInsets = true }
        #endif
        z(sp.addSplitViewItem(sb), sp.addSplitViewItem(det), j(&win.contentViewController, sp))
        win.contentView?.layoutSubtreeIfNeeded()
        if let l = sbVC.view.nextValidKeyView, l.isDescendant(of: sbVC.view) { win.initialFirstResponder = l }
    }
    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow, w === dash else { return }
        z(endDashboardEditing(), j(&w.contentViewController, nil), j(&w.contentView, nil))
        m.evictBreakImageIfIdle()
        m.rescheduleTimer()
    }
    func applyAppearance() {
        let a = m.s.appearance
        NSApp.appearance = a == "light" ? .init(named: .aqua) : a == "dark" ? .init(named: .darkAqua) : nil
    }
    func announce(_ text: String) {
        guard !flg.sm, ws.isVoiceOverEnabled else { return }
        NSAccessibility.post(
            element: NSApp!, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    func synchronizeBreakWindows() {
        guard !bSt.rb else { return }
        bSt.rb = true
        defer { bSt.rb = false }
        let (strict, front) = (m.sr, m.sr && !bSt.st ? ws.frontmostApplication : nil)
        if strict != bSt.st {
            if strict { z(j(&bSt.dv, dash?.isVisible == true), st.i?.menu?.cancelTracking(), dash?.orderOut(nil)) }
            z(strict && NSApp.modalWindow != nil ? NSApp.abortModal() : (), j(&bSt.st, strict))
            refreshGlobalShortcuts()
        }
        guard (m.pv || m.rs) && !m.hidesStrictBreakWindows else {
            let open = !brk.w.isEmpty || bSt.pr != nil
            if open { closeBrk(restore: !m.hidesStrictBreakWindows) }
            if !open && !bSt.st && bSt.dv { z(j(&bSt.dv, false), dash?.orderFront(nil)) }
            return z(!m.act ? z(j(&brk.p, nil), j(&brk.id, nil)) : ())
        }
        let (all, sel) = (NSScreen.screens, strict ? "all" : m.s.breakPresentation.display)
        let pick = all.first { $0.preferenceID == sel } ?? all.first { brk.id != nil && $0.preferenceID == brk.id }
        let scs =
            sel == "all"
            ? all : (pick ?? NSScreen.activeBreakDisplay.map { q($0, j(&brk.id, $0.preferenceID)) }).map { [$0] } ?? []
        guard !scs.isEmpty else { return z(!brk.w.isEmpty || bSt.pr != nil ? closeBrk(restore: true) : ()) }
        let sig = "\(strict)|" + scs.map { "\($0.preferenceID ?? $0.localizedName):\($0.frame)" }.joined(separator: "|")
        if !brk.w.isEmpty && sig == brk.sg { return strict ? enterStrict() : () }
        if !brk.w.isEmpty { closeBrk(restore: false, keepStrict: strict) }
        if m.s.breakTheme == "blurImage" { m.ensureBreakImageLoaded() }
        if brk.p == nil { brk.p = front ?? ws.frontmostApplication }
        z(j(&brk.sg, sig), st.i?.menu?.cancelTracking(), hideRem())
        let lvl = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        let beh: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        for sc in scs {
            let host = md(NSHostingView(rootView: BreakOverlayView(model: m))) { $0.sizingOptions = [] }
            let w = BreakWindow(contentRect: sc.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            if !strict { w.onEscape = { [weak self] in self?.m.handleEscape(isRepeat: $0) } }
            (w.level, w.collectionBehavior, w.isOpaque, w.hasShadow) = (lvl, beh, false, false)
            (w.backgroundColor, w.isReleasedWhenClosed, w.alphaValue) = (.clear, false, flg.an ? 0 : 1)
            z(j(&w.contentView, host), w.setFrame(sc.frame, display: true), brk.w.append(w), w.orderFrontRegardless())
        }
        if let w = brk.w.first(where: { $0.frame == NSScreen.activeBreakDisplay?.frame }) ?? brk.w.first {
            z(strict ? enterStrict() : (), w.makeKey(), NSApp.activate(ignoringOtherApps: true))
        }
        if flg.an { fade(true, redMot ? 0.12 : 0.55) { me, o in q(true, me.brk.w.map { $0.alphaValue = o }) } }
    }
    private func enterStrict() {
        let p = (NSApp.presentationOptions, NSApp.activationPolicy())
        if bSt.pr == nil, NSApp.setActivationPolicy(.regular) {
            (bSt.pr, NSApp.presentationOptions) = (p, Self.strictO)
        }
    }
    fileprivate func closeBrk(restore: Bool, keepStrict keep: Bool = false) {
        let (a, wasAct, wins) = (NSApp!, NSApp.isActive, brk.w)
        z(brk.f?.invalidate(), j(&brk.w, []), j(&brk.f, nil), j(&brk.sg, ""))
        for w in wins { z(w.orderOut(nil), j(&w.contentView, nil), w.close()) }
        if !keep, let p = bSt.pr { z(a.setActivationPolicy(p.p), j(&a.presentationOptions, p.o), j(&bSt.pr, nil)) }
        let prev = restore ? q(brk.p, j(&brk.p, nil)) : nil
        let isSelf = prev?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        if !keep && !bSt.st && bSt.dv {
            z(j(&bSt.dv, false), isSelf ? dash?.makeKeyAndOrderFront(nil) : dash?.orderFront(nil))
        }
        if !keep { m.evictBreakImageIfIdle() }
        guard restore, wasAct, let prev, !isSelf, !prev.isTerminated else { return }
        if #available(macOS 14.0, *) { return z(a.yieldActivation(to: prev), prev.activate()) }
        _ = prev.activate(options: [.activateIgnoringOtherApps])
    }
    func synchronizeReminder() {
        let (clear, may) = us(!m.qt && !m.pv && !m.rs) { ($0, $0 && (m.rpv || !m.pd || m.cw)) }
        if !may && !(clear && m.expiredReminderPreview) { return z(j(&rem.sh, false), hideRem()) }
        let (show, hu) = ((m.hu || m.rt != nil) && may, m.hu && !m.rpv)
        let st = show && hu ? m.ts() : nil
        let topic = show ? (st.map { "headsUp:\($0.title)" } ?? "reminder:\(m.reminderKind.message)") : nil
        let spoken = { st?.spokenSummary ?? self.m.reminderKind.message }
        if show, let p = rem.p {
            if p.contentView == nil { p.contentView = NSHostingView(rootView: WellnessReminderView(model: m)) }
            z(sizeRem(p), rem.sh ? trackPtr(p) : ())
            if rem.sh, let topic, topic != rSt.tp { z(j(&rSt.tp, topic), announce(spoken())) }
        }
        guard show != rem.sh else { return }
        z(rSt.f?.invalidate(), j(&rem.sh, show), j(&rSt.f, nil))
        guard show else {
            guard let p = q(rem.p, j(&rSt.tp, nil)) else { return }
            if !flg.an || rSt.k == .headsUp { return hideRem() }
            let bi = rSt.k == .blink || rSt.k == .posture
            return animRem(p, 0, redMot || bi || flg.fl ? 0 : 10, redMot ? 0.12 : bi ? 0.18 : 0.25)
        }
        if rem.p == nil {
            let ms: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
            let p = ReminderPanel(contentRect: .zero, styleMask: ms, backing: .buffered, defer: false)
            (p.isFloatingPanel, p.hidesOnDeactivate, p.level, p.hasShadow) = (true, false, .floating, true)
            (p.collectionBehavior, p.isOpaque) = ([.canJoinAllSpaces, .fullScreenAuxiliary], false)
            (p.backgroundColor, p.isReleasedWhenClosed) = (.clear, false)
            rem.p = p
        }
        if rem.p?.contentView == nil { rem.p?.contentView = NSHostingView(rootView: WellnessReminderView(model: m)) }
        let p = us(rem.p!) { q($0, sizeRem($0)) }
        guard let dest = remOrigin(p) else { return z(j(&rem.sh, false), hideRem()) }
        let (vis, bi) = (p.isVisible && p.alphaValue > 0, rSt.k == .blink || rSt.k == .posture)
        let dy: CGFloat = vis || redMot || !flg.an || bi || flg.fl ? 0 : 12
        z(p.setFrameOrigin(.init(x: dest.x, y: dest.y + dy)), !vis ? j(&p.alphaValue, flg.an ? 0 : 1) : ())
        z(p.orderFrontRegardless(), j(&rSt.tp, topic), announce(spoken()), trackPtr(p))
        if flg.an { animRem(p, 1, -dy, redMot ? 0.12 : bi ? 0.16 : 0.30) }
    }
    private func fade(_ b: Bool, _ dur: Double, _ hide: Bool = false, _ step: @escaping FA) {
        let start = ProcessInfo.processInfo.systemUptime
        let t = tmr(1.0 / 60) { [weak self] id in
            guard let self, (b ? self.brk.f : self.rSt.f).map(OI.init) == id else { return false }
            let p = min((ProcessInfo.processInfo.systemUptime - start) / dur, 1)
            guard step(self, CGFloat(p * p * (3 - 2 * p))) else { return false }
            return p < 1 ? true : q(false, b ? j(&self.brk.f, nil) : j(&self.rSt.f, nil), hide ? self.hideRem() : ())
        }
        if b { brk.f = t } else { rSt.f = t }
    }
    private func animRem(_ p: NSPanel, _ op: CGFloat, _ dy: CGFloat, _ dur: Double) {
        let (a0, y0) = (p.alphaValue, p.frame.minY)
        fade(false, dur, op == 0) { [weak p] _, e in
            guard let p else { return false }
            if dy != 0 { p.setFrameOrigin(.init(x: p.frame.minX, y: y0 + dy * e)) }
            return q(true, j(&p.alphaValue, a0 + (op - a0) * e))
        }
    }
    private func trackPtr(_ p: NSPanel) {
        guard flg.fl else { return z(rem.pt?.invalidate(), j(&rem.pt, nil)) }
        guard rem.pt == nil else { return }
        rem.pt = tmr(1.0 / 60) { [weak self, weak p] id in
            guard let self, self.rem.pt.map(OI.init) == id else { return false }
            guard let p, p.isVisible else { return q(false, j(&self.rem.pt, nil)) }
            return q(true, self.remOrigin(p).flatMap { p.frame.origin != $0 ? p.setFrameOrigin($0) : nil })
        }
    }
    private func hideRem() {
        z(rem.pt?.invalidate(), rSt.f?.invalidate(), rem.p?.isVisible == true ? rem.p?.orderOut(nil) : ())
        if let p = rem.p, p.contentView != nil { p.contentView = nil }
        (rem.pt, rSt.f, rSt.tp, rSt.k) = (nil, nil, nil, nil)
    }
    private func sizeRem(_ p: NSPanel) {
        let (hu, kind): (Bool, ReminderKind) = us(m.hu && !m.rpv) { ($0, $0 ? .headsUp : m.reminderKind) }
        let (app, fol) = (m.wellnessAppearance(for: kind), !hu && m.wp.followsPointer)
        let (lc, pc) = (rSt.k != kind || rSt.a != app, q(flg.fl != fol, j(&flg.fl, fol), j(&p.ignoresMouseEvents, !hu)))
        if lc {
            (p.contentView as? NSHostingView<WellnessReminderView>)?.rootView = WellnessReminderView(model: m)
            (rSt.k, rSt.a) = (kind, app)
        }
        p.contentView?.layoutSubtreeIfNeeded()
        guard let sz = p.contentView?.fittingSize, sz.width > 0, sz.height > 0 else { return }
        let sc = p.frame.size != sz
        z(sc ? p.setContentSize(sz) : (), lc || sc ? p.invalidateShadow() : (), lc || sc || pc ? placeRem(p) : ())
    }
    private func placeRem(_ p: NSPanel) {
        if rem.sh, rSt.f != nil { z(rSt.f?.invalidate(), j(&rSt.f, nil), j(&p.alphaValue, 1)) }
        if let o = remOrigin(p) { p.setFrameOrigin(o) }
    }
    fileprivate func remOrigin(_ p: NSPanel) -> NSPoint? {
        let (pt, sz) = (rem.loc(), p.frame.size)
        if flg.fl { return NSScreen.display(containing: pt).map { Self.ptrOrigin(pt, sz, $0.visibleFrame) } }
        let sc = NSApp.keyWindow?.screen ?? NSScreen.display(containing: pt) ?? NSScreen.main ?? NSScreen.screens.first
        guard let sc else { return nil }
        let vis = sc.visibleFrame.insetBy(dx: Self.gap.width, dy: Self.gap.height)
        let pos = m.hu && !m.rpv ? .topCenter : m.wellnessAppearance(for: m.reminderKind).position
        let cx = (pos == .center ? sc.frame.midX : vis.midX) - sz.width / 2
        let x: CGFloat = pos == .topLeft ? vis.minX : pos == .topRight ? vis.maxX - sz.width : cx
        return .init(x: x, y: pos == .center ? sc.frame.midY - sz.height / 2 : vis.maxY - sz.height)
    }
    fileprivate static func ptrOrigin(_ pt: NSPoint, _ sz: NSSize, _ v: NSRect) -> NSPoint {
        let (r, b) = (pt.x + gap.width, pt.y - gap.height - sz.height)
        let (x, y) = (r + sz.width <= v.maxX ? r : pt.x - gap.width - sz.width, b >= v.minY ? b : pt.y + gap.height)
        return .init(x: max(v.minX, min(x, v.maxX - sz.width)), y: max(v.minY, min(y, v.maxY - sz.height)))
    }
    func updateStatusItem(_ s: TimerStatus, fastTick: Bool = false) {
        guard let item = st.i, let b = item.button else { return }
        if st.y != s.symbol {
            let img = NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)
            z(img.map { $0.isTemplate = true }, j(&b.image, img), j(&st.y, s.symbol))
        }
        let t = m.s.showCountdownInMenuBar ? s.seconds.map(timeString) ?? "" : ""
        let pos: NSControl.ImagePosition = t.isEmpty ? .imageOnly : .imageLeading
        z(b.imagePosition != pos ? j(&b.imagePosition, pos) : (), b.title != t ? j(&b.title, t) : ())
        let wk = StatusWidthKey(digits: t.count, symbol: s.symbol)
        if stW.k != wk {
            let len: CGFloat
            if t.isEmpty {
                len = NSStatusItem.squareLength
            } else if let cached = stW.c[wk] {
                len = cached
            } else {
                let h = NSStatusBar.system.thickness
                let w = max(
                    b.fittingSize.width, b.sizeThatFits(.init(width: .greatestFiniteMagnitude, height: h)).width)
                len = max(h, ceil(w) + 4)
                stW.c[wk] = len
            }
            if item.length != len { item.length = len }
            stW.k = wk
        }
        let vo = ws.isVoiceOverEnabled
        if !fastTick {
            let tip = "Wink — \(s.summary)"
            if b.toolTip != tip {
                b.toolTip = tip
                if vo { b.setAccessibilityValue(s.spokenSummary) }
            }
        } else if vo {
            b.setAccessibilityValue(s.spokenSummary)
        }
        guard st.o, let menu = item.menu else { return }
        guard st.t == s.title else { return menuNeedsUpdate(menu) }
        if let it = menu.items.first, it.title != s.summary {
            z(j(&it.title, s.summary), vo ? it.setAccessibilityLabel(s.spokenSummary) : ())
        }
    }
    func menuWillOpen(_ menu: NSMenu) {
        st.o = true
        m.refreshForUI()
    }
    func menuDidClose(_ menu: NSMenu) {
        (st.o, st.t) = (false, nil)
        m.rescheduleTimer()
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        let s = m.ts()
        func mi(_ t: String, _ sel: String, _ k: String = "", _ sh: Bool = false) { add(menu, t, sel, k, sh) }
        let sum = NSMenuItem(title: s.summary, action: nil, keyEquivalent: "")
        z(menu.removeAllItems(), j(&menu.autoenablesItems, false), j(&st.t, s.title))
        z(sum.setAccessibilityLabel(s.spokenSummary), j(&sum.isEnabled, false), menu.addItem(sum))
        guard !m.sr else { return }
        menu.addItem(.separator())
        if m.pv || m.hold || m.act {
            mi(m.pv ? "Close Preview" : m.hold ? "End Break" : "Skip This Break", m.hold ? "endHeldBreak" : "skip")
        } else if m.isStopped {
            mi("Start Reminders", "startReminders")
            if m.canStartCustomBreak { mi("Take an Eye Break", "takeBreak") }
        } else {
            let c = M()
            if m.canStartCustomBreak {
                mi("Take an Eye Break", "takeBreak", localShortcutKey(for: .takeBreak), true)
                if let t = m.plannedBreakActionTitle { add(c, t, "takePlannedBreak") }
                z(add(c, "Take a Long Break", "takeLongBreak"), add(c, "Take a Custom Break…", "takeCustomBreak"))
            }
            if m.canSkipUpcomingBreak { add(c, "Skip Next Break", "skipUpcoming") }
            if m.canSnooze { add(c, "Snooze 5 Minutes", "snoozeFiveMinutes") }
            if !c.items.isEmpty { sb("Break Options", c, menu) }
        }
        let (canP, k) = (!m.isStopped && !m.pv && !m.hold, localShortcutKey(for: .pauseResume))
        if canP && m.man { mi("Resume", "resume", k, true) }
        if canP && !m.man {
            let c = M()
            for o in PauseOption.allCases {
                if o == .untilResumed { c.addItem(.separator()) }
                add(c, o.title, "pauseFor:", o == .untilResumed ? k : "", true, o.rawValue)
            }
            sb("Pause", c, menu)
        }
        z(menu.addItem(.separator()), mi("Settings…", "openSettings", ","), mi("Quit Wink", "quit", "q"))
    }
    private func setupMenu() {
        let main = M()
        guard !m.sr else { return j(&NSApp.mainMenu, main) }
        let (tk, pk) = (localShortcutKey(for: .takeBreak), localShortcutKey(for: .pauseResume))
        let wink = [
            ("About Wink", "openAbout", ""), ("Settings…", "openSettings", ","), ("", "", ""),
            ("Take an Eye Break", "takeBreak", "^\(tk)"), ("Pause or Resume", "togglePause", "^\(pk)"),
            ("", "", ""), ("Quit Wink", "quit", "q"),
        ]
        let edit = [
            ("Undo", "undo:", "z"), ("Redo", "redo:", "^z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
        ]
        let win = [("Close", "performClose:", "w"), ("Minimize", "performMiniaturize:", "m")]
        for (name, own, rows) in [("Wink", true, wink), ("Edit", false, edit), ("Window", false, win)] {
            let s = M(title: name)
            for (t, sel, k) in rows {
                let sh = k.hasPrefix("^")
                t.isEmpty ? s.addItem(.separator()) : add(s, t, sel, sh ? String(k.dropFirst()) : k, sh, own: own)
            }
            sb("", s, main)
        }
        NSApp.mainMenu = main
    }
    private func sb(_ t: String, _ s: M, _ m: M) { m.addItem(md(.init()) { ($0.title, $0.submenu) = (t, s) }) }
    private func add(
        _ m: M, _ t: String, _ s: String, _ k: String = "", _ sh: Bool = false, _ tag: Int = 0, own: Bool = true
    ) {
        let it = NSMenuItem(title: t, action: Selector(s), keyEquivalent: k)
        (it.keyEquivalentModifierMask, it.target, it.tag) = (sh ? [.command, .shift] : .command, own ? self : nil, tag)
        m.addItem(it)
    }
    func refreshGlobalShortcuts() {
        z(j(&m.unavailableShortcuts, keys.register(flg.rk || flg.sm || m.sr ? [:] : m.s.globalShortcuts)), setupMenu())
    }
    func setShortcutRecording(_ r: Bool) { if r != flg.rk { z(j(&flg.rk, r), refreshGlobalShortcuts()) } }
    func localShortcutKey(for action: ShortcutAction) -> String {
        guard !flg.rk else { return "" }
        let (key, code) = action == .takeBreak ? ("b", UInt32(kVK_ANSI_B)) : ("p", UInt32(kVK_ANSI_P))
        let fb = ShortcutBinding(
            keyCode: code, modifiers: ShortcutBinding.command | ShortcutBinding.shift, keyName: key.uppercased())
        let (b, u) = (m.s.globalShortcuts, m.unavailableShortcuts)
        if b[action.rawValue] != nil && !u.contains(action) { return "" }
        return ShortcutAction.allCases.contains { !u.contains($0) && b[$0.rawValue]?.matches(fb) == true } ? "" : key
    }
    private func runKey(_ a: ShortcutAction) {
        if m.sr { return }
        ([
            .takeBreak: takeBreak, .takeLongBreak: takeLongBreak, .customBreak: takeCustomBreak,
            .pauseResume: togglePause, .snooze: snoozeFiveMinutes, .skipUpcoming: skipUpcoming,
            .restartCycle: { self.m.restartCycle() }, .showActivity: { self.showDashboard(page: "insights") },
        ] as [ShortcutAction: () -> Void])[a]?()
    }
    @objc fileprivate func openSettings() { showDashboard(page: "general") }
    @objc private func openAbout() { showDashboard(page: "about") }
    @objc fileprivate func takeBreak() { m.sb() }
    @objc private func takePlannedBreak() { if m.plannedBreakActionTitle != nil { m.startNextBreak() } }
    @objc private func takeLongBreak() { m.sb(.long) }
    @objc fileprivate func takeCustomBreak() { m.showCustomBreakDialog() }
    @objc fileprivate func skip() { if m.pv || m.act { m.sk() } }
    @objc private func skipUpcoming() { m.skipUpcomingBreak() }
    @objc private func endHeldBreak() { m.endHeldBreak() }
    @objc private func togglePause() { m.togglePause() }
    @objc fileprivate func resume() { m.resume() }
    @objc private func startReminders() { m.en(true) }
    @objc fileprivate func pauseFor(_ s: NSMenuItem) { if let o = PauseOption(rawValue: s.tag) { m.pause(for: o) } }
    @objc fileprivate func snoozeFiveMinutes() { m.snooze(minutes: 5) }
    @objc private func quit() { if !m.sr { z(endDashboardEditing(), NSApp.terminate(nil)) } }
}
private final class DashboardWindow: NSWindow {
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown, let ed = firstResponder as? NSTextView, ed.isFieldEditor {
            if !ed.visibleRect.contains(ed.convert(e.locationInWindow, from: nil)) { makeFirstResponder(nil) }
        }
        super.sendEvent(e)
    }
}
private final class ReminderPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
private final class BreakWindow: NSWindow {
    var onEscape: ((Bool) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with e: NSEvent) { e.keyCode == 53 ? onEscape?(e.isARepeat) : super.keyDown(with: e) }
    override func cancelOperation(_ sender: Any?) {
        onEscape?(NSApp.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false)
    }
}
// MARK: - Smoke Suites
private struct SmokeFail: Error {}
private var noOSA: Bool { Bundle.main.object(forInfoDictionaryKey: "OSAScriptingDefinition") == nil }
private typealias MFn = @MainActor (AppModel) throws -> Void
private func rq(_ c: Bool...) throws { if c.contains(false) { throw SmokeFail() } }
private func rq<T>(_ v: T?) throws -> T { if let v { return v } else { throw SmokeFail() } }
@MainActor private func smoke(_ b: @MainActor () throws -> Void) -> Bool { (try? b()) != nil }
private func rgb(_ r: CGFloat, _ g: CGFloat) -> NSColor { .init(calibratedRed: r, green: g, blue: g, alpha: 1) }
private func mkPNG(_ w: Int, _ h: Int, _ color: (Int, Int) -> NSColor) -> Data? {
    let b = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)
    guard let b else { return nil }
    for x in 0..<w { for y in 0..<h { b.setColor(color(x, y), atX: x, y: y) } }
    return b.representation(using: .png, properties: [:])
}
@MainActor private func withTmp(_ pre: String, _ b: @MainActor (URL) throws -> Bool) -> Bool {
    let dir = fm.temporaryDirectory.sub("\(pre)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    return (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)).flatMap { try? b(dir) } ?? false
}
@MainActor private func waitUntil(_ ms: Int, every: Int = 50, _ ok: () -> Bool) async -> Bool {
    let dl = ContinuousClock.now + .milliseconds(ms)
    while !ok() && ContinuousClock.now < dl { try? await Task.sleep(for: .milliseconds(every)) }
    return ok()
}
extension AppModel {
    fileprivate var e: BreakEngine { engine }
    fileprivate var s: AppSettings { settings }
    fileprivate var ap: AdaptivePausePreferences { s.adaptivePause }
    fileprivate var wp: WellnessPresentationSettings { s.wellnessPresentation }
    fileprivate var fc: Bool { e.phase == .focusing }
    fileprivate var pd: Bool { e.phase == .paused }
    fileprivate var rs: Bool { e.phase == .resting }
    fileprivate var r: Int { e.remainingSeconds }
    fileprivate var dl: Date? { e.countdownDeadline }
    fileprivate var sr: Bool { e.isStrictBreak }
    fileprivate var pr: String? { e.pauseReason }
    fileprivate var pb: PlannedBreakOccurrence? { e.plannedBreak }
    fileprivate var snz: Int? { t.use.daily?.snoozes }
    fileprivate var hp: [UUID: Date] { t.use.handledPlans }
    fileprivate var rc: [Bool] { records.map(\.completed) }
    fileprivate var noR: Bool { records.isEmpty }
    fileprivate var hu: Bool { isShowingHeadsUp }
    fileprivate var hold: Bool { e.isHoldingCompletedBreak }
    fileprivate var act: Bool { e.hasActiveBreak }
    fileprivate var man: Bool { isManuallyPaused }
    fileprivate var bs: Int { s.breakIntervalMinutes * 60 }
    fileprivate var msg: String { displayBreakMessage }
    fileprivate var rt: String? { reminderText }
    fileprivate var pv: Bool { isPreviewing }
    fileprivate var rpv: Bool { isReminderPreview }
    fileprivate var qt: Bool { isQuietForRecording }
    fileprivate var cw: Bool { canShowWellnessDuringAdaptivePause }
    fileprivate var pen: Bool { e.hasPendingAutomaticBreak }
    fileprivate var isPl: Bool { e.currentBreakSource == .planned }
    fileprivate func sw<V>(_ k: WritableKeyPath<AppSettings, V>, _ v: V) { settings[keyPath: k] = v }
    fileprivate func ts(_ d: Date = Date()) -> TimerStatus { timerStatus(at: d) }
    fileprivate func ps(_ m: Int? = nil, _ d: Date = Date()) { pause(minutes: m, now: d) }
    fileprivate func sn(_ s: Int, _ d: Date) { snooze(seconds: s, now: d) }
    fileprivate func sb(_ k: BreakKind = .short, _ d: Date = Date()) { startBreak(kind: k, now: d) }
    fileprivate func sk(_ d: Date = Date()) { skipBreak(now: d) }
    fileprivate func vB(_ k: BreakKind = .short) { previewBreak(kind: k) }
    fileprivate func cV(_ d: Date = Date()) { closePreview(now: d) }
    fileprivate func esc(_ rep: Bool = false, _ d: Date = Date()) { handleEscape(isRepeat: rep, now: d) }
    fileprivate func sl(_ v: Bool, _ d: Date = Date()) { setSleeping(v, now: d) }
    fileprivate func ds(_ v: Bool) { setDisplaySleeping(v) }
    fileprivate func en(_ v: Bool) { setRemindersEnabled(v) }
    fileprivate func mr(_ v: Bool) { setManualRecordingMode(v) }
    fileprivate func dm(_ d: Date = Date()) { dismissReminder(now: d) }
    fileprivate func vR(_ k: ReminderKind) { previewReminder(k) }
    fileprivate func p(_ d: Date, _ dt: Double = 0, _ i: Double = 0, _ ok: @autoclosure () -> Bool = true) throws {
        try z(pulse(now: d + dt, inputIdleSeconds: i), rq(ok()))
    }
    fileprivate func p(_ d: Date, _ ok: @autoclosure () -> Bool) throws { try p(d, 0, 0, ok()) }
    fileprivate func p(_ d: Date, _ dt: Double, _ ok: @autoclosure () -> Bool) throws { try p(d, dt, 0, ok()) }
    fileprivate func ps(_ d: Date, _ pts: [(Double, Double)], _ ok: @autoclosure () -> Bool = true) throws {
        try z(pts.map { pulse(now: d + $0.0, inputIdleSeconds: $0.1) }, rq(ok()))
    }
}
@MainActor private func mm(
    _ t0: Date = Date(), _ idle: Bool = true, _ pls: [PlannedBreak] = [],
    h: (ad: (() -> String?)?, clk: (() -> CCI)?) = (nil, nil), _ set: (inout AppSettings) -> Void = { _ in }
) -> AppModel {
    let m = AppModel(
        persists: false, inputIdleSecondsProvider: { 0 }, adaptivePauseReasonProvider: h.ad,
        continuousNowProvider: h.clk)
    let s = md(AppSettings()) {
        ($0.pauseForMeetings, $0.pauseForVideo, $0.soundEnabled, $0.idlePauseEnabled) = (false, false, false, idle)
        z(j(&$0.plannedBreaks, pls), set(&$0))
    }
    (m.settings, m.engine, m.d.pl, m.d.fp) = (s, BreakEngine(settings: s, now: t0), t0, nil)
    return q(m, j(&m.st.ae, nil), j(&m.id.on, false), j(&m.id.t0, nil), j(&m.id.mx, 0))
}
private func mkPlan(_ m: Int = 720, _ t: String = "") -> PlannedBreak {
    md(.init()) { ($0.days, $0.startMinute, $0.title) = (Set(ScheduleDay.allCases), m, t.isEmpty ? $0.title : t) }
}
@MainActor private func runSmokeSuite() -> [String] {
    @MainActor final class C { var (e, o) = (0, 0) }
    var fail: [String] = []
    let (now, altCal) = (Date(), Calendar(identifier: cal.identifier == .gregorian ? .buddhist : .gregorian))
    func ch(_ n: String, _ ok: Bool) { if !ok { fail.append(n) } }
    func run(_ n: String, _ b: @MainActor () throws -> Void) { ch(n, smoke(b)) }
    func runM(_ n: String, _ d: Date = now, _ i: Bool = true, _ b: MFn) { run(n) { try b(mm(d, i)) } }
    func runD(_ n: String, _ b: @MainActor (URL) throws -> Void) { ch(n, withTmp("Wink-t") { q(true, try b($0)) }) }
    @MainActor func withPubs(_ m: AppModel, _ b: @MainActor (C) throws -> Void) throws {
        let c = C()
        let (s1, s2) = (m.$engine.dropFirst().sink { _ in c.e += 1 }, m.objectWillChange.sink { c.o += 1 })
        defer { z(s1.cancel(), s2.cancel()) }
        try b(c)
    }
    func noon() throws -> Date { try rq(cal.date(bySettingHour: 12, minute: 0, second: 0, of: now)) }
    func addDay(_ v: Int, _ d: Date) throws -> Date { try rq(cal.date(byAdding: .day, value: v, to: d)) }
    func sod(_ d: Date) -> Date { cal.startOfDay(for: d) }
    func mins(_ d: Date) -> Int { cal.component(.hour, from: d) * 60 + cal.component(.minute, from: d) }
    func pRun(_ n: String, _ h: Int, _ mi: Int = 0, _ s: Int = 0, _ b: @MainActor (AppModel, Date, C) throws -> Void) {
        run(n) {
            let dc = DateComponents(timeZone: .current, year: 2026, month: 6, day: 15, hour: h, minute: mi, second: s)
            let (t, m) = us(try rq(Calendar(identifier: .gregorian).date(from: dc))) { ($0, mm($0, false)) }
            try z(j(&m.c.day, sod(t)), m.ps(1, t), withPubs(m) { try b(m, try rq(m.st.un), $0) })
        }
    }
    run("Break history") {
        let (m, t) = (AppModel(persists: false), sod(now))
        let (y, old) = (try addDay(-1, t), try addDay(-3, t))
        let (cc, rs, rb) = (m.completedCount, m.restedSeconds, m.recentBreaks)
        let br = { BreakRecord(date: $0, durationSeconds: $1, kind: .short, completed: $2) }
        let recs = (0..<12).map { br([t, y, old][$0 / 4] + Double(12 - $0), 20, $0 % 4 != 0) }
        let nw = br(t + 60, 30, true)
        try z(j(&m.records, Array(recs.reversed())), rq(cc(t) == 3, rs(t) == 60, cc(y) == 3))
        try rq(m.skippedCount(on: y) == 1, rb(t) == Array(recs.prefix(4)), rb(y) == Array(recs[4..<8]))
        try z(j(&m.c.h, (altCal, [:])), rq(cc(t) == 3), m.records.append(nw), rq(cc(t) == 4, rs(t) == 90))
        try z(rq(rb(t).first == nw), m.clearHistory(), rq(cc(t) == 0, rs(t) == 0, rb(t).isEmpty))
    }
    run("Sleep and wake") {
        for x in 0..<6 {
            let (idleOn, resetOn, dur) = (x < 4, x < 2 || x > 3, x % 2 == 1)
            let m = mm(now - 60, idleOn) { ($0.resetAfterIdle, $0.idleThresholdMinutes) = (resetOn, 60) }
            let r0 = us(z(dur ? m.engine.startBreak(now: now - 5) : nil, m.engine.tick(now: now))) { m.r }
            try z(m.ds(true), m.sl(true), m.setLocked(true), rq(m.pd), m.sl(false), m.ds(false), rq(m.pd))
            try z(m.setLocked(false), m.syncPause(Date(), 0), rq(dur ? m.rs : m.fc, m.noR))
            try rq(m.r == (!dur && idleOn && resetOn ? m.bs : r0))
        }
        for (th, resets) in [(1, true), (5, false)] {
            let m = mm(now - 120) { ($0.idleThresholdMinutes, $0.adaptivePause.idleResetThresholdMinutes) = (1, th) }
            let exp = us(try z(m.syncPause(now, 90), rq(m.pd))) { resets ? m.bs : m.r }
            try z(m.syncPause(now + 5, 0), rq(m.fc, m.r == exp))
        }
    }
    run("Ending a paused break") {
        for hold in [false, true] {
            let m = mm(now, false) { $0.breakPresentation.holdUntilEnded = hold }
            let t0 = hold ? now - Double(m.s.breakDurationSeconds) : now
            try z(m.engine.startBreak(now: t0), m.engine.tick(now: now), m.ps(), rq(m.pd, m.hold == hold))
            try z(hold ? m.endHeldBreak() : m.sk(), rq(m.pd, !m.act, m.rc == [hold]))
        }
    }
    run("Strict break countdown") {
        var (clk, c2) = (ContinuousClock().now, ContinuousClock().now)
        let m = mm(h: (nil, { clk })) {
            ($0.breakPresentation.strictLockoutEnabled, $0.breakPresentation.holdUntilEnded) = (true, true)
        }
        try z(m.vB(), rq(m.pv, !m.sr), m.esc(), rq(!m.pv, m.noR), m.sb())
        let (dl, dur) = (try rq(m.dl), m.r)
        try z(rq(m.sr), m.esc(), m.esc(), m.sk(), m.snooze(minutes: 5), m.ps(), m.en(false), m.sb(.long), m.mr(true))
        z(m.sw(\.breakPresentation.strictLockoutEnabled, false), m.sw(\.breakDurationSeconds, 5), m.sl(true))
        try rq(m.sr, m.rs, m.dl == dl, !m.escapeArmed, !m.canSnooze, !m.isStopped, m.hidesStrictBreakWindows, m.noR)
        j(&clk, clk.advanced(by: .seconds(dur)))
        try z(m.p(dl, !m.sr && m.pd && m.rc == [true] && m.records[0].durationSeconds == dur), m.sl(false), rq(m.pd))
        try z(m.mr(false), m.sb(), rq(m.rs, !m.sr), m.esc(false, now), rq(m.escapeArmed), m.esc(false, now + 1))
        try rq(m.fc, m.rc == [true, false])
        let (o, rb) = us(Date(timeIntervalSince1970: 1_700_000_000)) {
            ($0, mm($0, false, h: (nil, { c2 })) { $0.breakPresentation.strictLockoutEnabled = true })
        }
        @MainActor func adv(_ ms: Int, _ t: Date, _ ok: @autoclosure () -> Bool) throws {
            try z(j(&c2, c2.advanced(by: .milliseconds(ms))), rb.p(t, ok()))
        }
        let (jmp, back, expEnd, wk) = (o + 3_601, o + 10 - 3_600, o + 20 - 3_600, o + 10 - 4_200)
        try z(rb.sb(.short, o), rq(rb.sr, rb.dl == o + 20), adv(505, o + 0.5, rb.dl == o + 20))
        try adv(495, jmp, rb.sr && rb.r == 19 && rb.dl == jmp + 19 && rb.noR)
        try z(adv(9000, back, rb.sr && rb.r == 10 && rb.dl == expEnd && rb.noR), rq(abs(rb.e.progress - 0.5) < 0.001))
        try z(adv(5000, back + 5, rb.sr && rb.r == 5 && rb.dl == expEnd), rb.sl(true, back + 5))
        try z(j(&c2, c2.advanced(by: .seconds(5))), rq(rb.hidesStrictBreakWindows), rb.sl(false, wk), rq(!rb.sr))
        try rq(!rb.hidesStrictBreakWindows, rb.fc, rb.rc == [true], rb.records[0].durationSeconds == 20)
        try rq(rb.records[0].date == wk, rb.dl == wk + 1200)
        try adv(1000, wk + 1, rb.records.count == 1 && rb.fc && rb.r == 1199)
    }
    runM("Break and preview titles", now, false) { m in
        z(m.sw(\.breakMessage, "Rest your eyes."), m.sw(\.breakPresentation.longBreakMessage, "Take a walk."))
        try z(m.vB(.long), rq(m.msg == "Take a walk."))
        try z(m.sw(\.breakPresentation.longBreakMessage, "New long-break title"), rq(m.msg == "Take a walk.", m.noR))
        try z(m.cV(), m.sb(), rq(m.msg == "Rest your eyes."), m.sw(\.breakMessage, "New short-break title"), m.ps())
        try z(m.vB(.long), m.cV(), m.resume(), rq(m.msg == "Rest your eyes."), m.sk())
        try z(m.startCustomBreak(durationSeconds: 25, message: "Drink water."), rq(m.msg == "Drink water."))
    }
    runM("Active timer", now, false) { m in
        let (w, bd) = us(m.sw(\.postureReminderEnabled, false)) { (now + Double(m.bs), m.s.breakDurationSeconds) }
        try withPubs(m) { c in
            try z(j(&m.c.day, sod(now)), m.ps(now, [(0.25, 0), (0.5, 0)], c.e == 0))
            try z(m.p(now, 1, c.e == 1 && m.r == m.bs - 1), m.p(w, m.hu && m.r == 5))
            let cnt = us(try m.p(w, 5, m.hu && m.r == 0 && m.ts().summary == "Waiting for a pause")) { c.e }
            try m.p(w, 5.5, 2.9, c.e == cnt && m.noR)
            for b in 0..<Int.bitWidth {
                let idl = AppModel.inputIdleSeconds(1 << b, 10)
                try z(rq(idl == 0), m.p(w, 5.5, idl, m.hu && m.r == 0 && c.e == cnt && m.noR))
            }
            try z(rq(AppModel.inputIdleSeconds(0, 3) == 3), m.p(w, 6, 3, m.rs && m.r == bd))
            try m.p(w, 6 + Double(bd), 3, m.fc && m.rc == [true])
        }
    }
    pRun("Paused timer", 12) { m, exp, c in
        let r0 = m.r
        try z(m.ps(exp, [(-1, 0), (-0.5, 0)], c.e == 0 && m.r == r0), j(&c.o, 0), j(&m.c.day, .distantPast))
        try z(m.p(exp, -0.25, c.o == 1 && c.e == 0), j(&m.c.cal, altCal), m.p(exp, -0.1, c.o == 2 && c.e == 0))
        try m.p(exp, c.e > 0 && m.fc && m.r == r0)
    }
    pRun("Midnight rollover", 23, 59, 30) { m, exp, c in
        let tm = try us(hm(exp)) { q($0, try rq(m.pd, m.pr == "Paused until tomorrow at \($0)")) }
        try z(m.p(exp - 1, m.pd && m.pr == "Paused until \(tm)" && c.e > 0 && c.o > 0), rq(m.c.day == sod(exp - 1)))
        try m.p(exp, m.fc && m.st.un == nil)
    }
    run("Menu bar and General timer") {
        let m = mm(now) { ($0.longBreakEnabled, $0.longBreakEvery) = (true, 1) }
        try z(rq(m.ts(now).summary == "Eye break in 20:00"), m.pause(for: .untilResumed), rq(m.man, m.st.un == nil))
        try z(m.resume(), m.pause(for: .fifteenMinutes), rq(m.ts().seconds == nil))
        try z(rq(m.ts().title.contains(hm(rq(m.st.un)))), m.en(false), rq(m.ts().title == "Reminders are off", !m.man))
        try z(m.sb(), rq(m.ts().summary == "Break ends in 0:20"), m.p(rq(m.dl), m.isStopped && m.rc == [true]))
        try z(m.en(true), rq(m.fc, m.ts().title == "Long break"), m.vB(), rq(m.ts().title == "Break preview"), m.cV())
        try rq(m.ts().title == "Long break", m.records.count == 1)
    }
    let x = [("1", " 30 ", 90), ("", "5", 5), ("120", "", 7200), ("120", "1", nil), ("0", "4", nil), ("-1", "90", nil)]
    ch("Custom break duration", x.allSatisfy { AppModel.customBreakSeconds(minutes: $0.0, seconds: $0.1) == $0.2 })
    run("Planned break timing") {
        let (n, pl) = (try noon(), mkPlan(720, "Lunch"))
        let (m, v, wt) = (mm(n - 600, true, [pl]), mm(n - 1498, true, [pl]), mm(n - 1200, true, [mkPlan(726, "Lunch")]))
        try z(rq(m.ts(n - 600).summary == "Planned break in 10:00"), m.sn(300, n - 600))
        try z(rq(m.ts(n - 600).summary == "Planned break in 15:00", m.snz == 1), m.p(n, 0, 3, m.fc && m.r == 300))
        try z(m.ps(n, [(295, 0), (300, 3)], m.isPl && m.r == 900 && m.hp[pl.id] == n), m.sn(300, n + 310))
        try m.ps(n, [(605, 0), (610, 3)], m.rs && m.r == 900 && m.msg == "Lunch" && m.rc == [false])
        for dt in [-303.0, -298, -60, -6] { try v.p(n, dt, 3, v.fc && v.ts(n + dt).scheduledDate == n) }
        try z(v.p(n, -5, 3, v.hu && v.r == 5), v.p(n, 0, 2.9, v.hu), v.p(n, 1, 3, v.isPl && v.r == 900))
        try z(wt.ps(n, [(-5, 0), (0, 0), (60, 0)], wt.hu && wt.r == 0 && wt.dl == nil), rq(wt.e.focusDeadline == n))
        try rq(wt.nextPlannedBreak(now: n + 60, calendar: cal) == nil)
        try wt.p(n, 63, 3, wt.rs && wt.e.currentBreakSource == nil)
        @MainActor func runPlan(_ x: AppModel, _ dl: Date) throws {
            try x.ps(dl, [(-5, 0), (0, 3)], x.rs && x.isPl && x.hp[pl.id] == n && x.snz == 1)
            try x.ps(dl, [(900, 3), (905, 3)], x.fc && x.pb == nil && x.rc == [true] && x.snz == 1)
        }
        let (pAt, sAt, dly, pz) = (n - 1800, n - 600, n + 300, n + 600)
        let (ps, pr) = (mm(pAt, true, [pl]), mm(n - 600, true, [pl]))
        try z(ps.ps(nil, pAt), ps.sn(300, sAt), rq(ps.pd, ps.r == 900, ps.pb?.date == n, ps.snz == 1))
        try z(ps.resume(now: sAt), rq(ps.fc, ps.dl == dly), ps.p(n, 0, 3, ps.fc && ps.noR), runPlan(ps, dly))
        try z(pr.p(n, -5), pr.ps(nil, n - 4), pr.sn(300, pz), rq(pr.pd, pr.r == 304, pr.pb?.date == n, pr.snz == 1))
        try z(pr.resume(now: pz), rq(pr.fc, pr.pb?.date == n, pr.dl == pz + 304, pr.hp.isEmpty), runPlan(pr, pz + 304))
    }
    run("Advance skip limits") {
        let (n, pl) = (try noon(), mkPlan())
        let (tmrw, st, dis) = (try addDay(1, n), n - 600, mm(n - 600, true, [pl]) { $0.allowsAdvanceSkips = false })
        let mk1 = { mm(st, true, [pl]) { $0.advanceSkipsPerDay = 1 } }
        let (m, w, dl) = us((mk1(), mk1())) { ($0.0, $0.1, $0.0.dl) }
        try z(dis.skipUpcomingBreak(now: st), rq(dis.t.use.daily == nil))
        try z(rq(dis.nextPlannedBreak(now: st, calendar: cal)?.date == n), m.skipUpcomingBreak(now: st))
        try rq(m.hp[pl.id] == n, m.t.use.daily?.advanceSkips == 1, m.dl == dl, !m.cS(st), m.cS(tmrw))
        try z(m.skipUpcomingBreak(now: st + 1), rq(m.dl == dl, m.noR), w.p(n - 5, w.hu && w.pb?.plan.id == pl.id))
        try z(j(&w.t.use.daily, m.t.use.daily), w.skipUpcomingBreak(now: n - 5), rq(w.hu, w.hp.isEmpty))
        try z(w.sw(\.advanceSkipsPerDay, 0), w.skipUpcomingBreak(now: n - 5), rq(!w.hu, w.pb == nil))
        try rq(w.t.use.daily?.advanceSkips == 2, w.noR)
    }
    run("Missed breaks on wake") {
        let (n, pls) = (try noon(), [mkPlan(), mkPlan(780)])
        for dt in [-1200.0, -5] {
            let (asleep, awake, m) = (n + dt, n + 10_800, mm(n + dt, true, pls))
            try z(m.p(asleep), j(&m.st.sl, true), m.p(asleep), j(&m.st.sl, false), m.p(awake, m.fc && m.r == 1200))
            try m.p(awake, 6, 3, m.fc && m.pb == nil && m.noR)
        }
    }
    run("One-off breaks during a pause") {
        let (m, u) = (mm(now, true, [mkPlan(mins(now + 600))]), now + 3600)
        try z(rq(m.plannedBreakActionTitle != nil), m.pause(until: u), m.sb(), rq(m.r == 20, m.hp.isEmpty))
        try z(m.p(rq(m.dl), m.pd && m.st.un == u && m.man && m.rc == [true]), m.ps(), m.sb(.long), m.sk(), rq(m.pd))
        try z(rq(m.man, m.st.un == nil), m.pause(seconds: 5), m.sb(), m.p(rq(m.dl), m.fc && !m.man), m.startNextBreak())
        try rq(m.isPl, m.r == 900)
    }
    runM("Visible break warning", now - 1195) { m in
        try z(m.vB(), m.ps(now, [(0, 0), (6, 6)], m.pv && !m.hu && m.noR), m.cV(now + 6), rq(m.hu, m.r == 5))
        try z(m.p(now, 10, 4, m.hu && m.r == 1), m.p(now, 11, 5, m.rs && m.r == 20 && m.noR))
    }
    runM("Natural eye breaks", now - 1195) { m in
        try z(m.p(now, 0, 25, m.pd), m.p(now, 10, m.fc && m.r == 1200 && m.noR), m.sw(\.resetAfterIdle, false))
        try z(j(&m.engine, BreakEngine(settings: m.s, now: now - 1195)), m.p(now, 0, 25, m.hu && m.r == 5))
    }
    runM("Returning after interruptions", now - 1195) { m in
        let r = us(mm(now)) { q($0, $0.startCustomBreak(durationSeconds: 90, message: "Stretch"), $0.sn(300, now + 1)) }
        try z(m.p(now), m.mr(true), rq(m.pd), j(&m.recordingAwareness.manualModeEnabled, false))
        try m.p(now, 600, m.fc && m.r == 60 && m.t.use.daily == nil)
        try r.ps(now, [(121, 120), (130, 0)], r.fc && r.r == 180 && r.e.nextBreakDurationSeconds == 90)
        try rq(r.ts().title == "Custom break")
    }
    runM("Recording pauses") { m in
        try z(m.sw(\.adaptivePause.keepWellnessReminders, true), m.vR(.blink), rq(m.rt != nil), m.mr(true), rq(m.pd))
        try z(rq(m.rt == nil, !m.cw), m.vB(), m.vR(.posture), m.sb(), rq(!m.pv, m.rt == nil, !m.act))
        for name in ["first", "first", "second"] { try m.reportRecordingSession(name, active: true) }
        try z(m.mr(false), m.reportRecordingSession("first", active: false), rq(m.qt, m.pd))
        let r0 = us(try z(m.reportRecordingSession("second", active: false), rq(!m.qt, m.fc), m.sb())) { m.r }
        try z(m.updateRecording { $0.isDisplayMirrored = true }, rq(m.pd, m.r == r0, m.act), m.ps())
        try z(m.updateRecording { $0.isDisplayMirrored = false }, rq(m.pd, !m.qt), m.resume(), rq(m.rs, m.r == r0))
        try rq(m.noR)
    }
    runM("Reminder expiry", now, false) { m in
        z(m.sw(\.blinkReminderEnabled, true), m.sw(\.postureReminderEnabled, true))
        (m.w.b, m.w.p) = (Double(m.s.blinkIntervalMinutes * 60), Double(m.s.postureIntervalMinutes * 60))
        try z(m.pulse(), rq(m.reminderKind == .posture, m.rt != nil), m.pulse(), rq(m.reminderKind == .posture), m.dm())
        try z(m.pulse(), rq(m.reminderKind == .blink, m.rt != nil), m.ps())
        let (r0, hist, c) = (m.r, m.records, md(CWR()) { ($0.message, $0.intervalMinutes) = ("Drink water.", 2) })
        for (k, dur) in [(ReminderKind.blink, 1.5), (.posture, 1.5), (.custom(c), 4)] {
            let (t0, exp) = (q(Date(), m.vR(k)), try rq(m.d.re))
            try z(rq(m.rt == k.message, abs(dt(exp, t0) - dur) < 0.1), m.p(exp, -0.01, m.rt != nil && m.rpv))
            try m.p(exp, m.rt == nil && !m.rpv && m.r == r0 && m.records == hist)
        }
        z(j(&m.settings.customWellnessReminders, [c]), j(&m.w.c[c.id], 120))
        try z(m.p(Date(), m.rt == nil && m.w.c[c.id] == 120), m.resume())
        try m.p(Date(), m.reminderKind == .custom(c) && m.rt == c.message && m.w.c[c.id] == 0)
    }
    run("Reset settings") {
        let m = AppModel(persists: false)
        m.settings = md(m.s) {
            ($0.soundEnabled, $0.breakIntervalMinutes, $0.breakTheme) = (false, 45, "blur")
            ($0.breakMessage, $0.excludedBundleIDs) = ("Custom message", ["org.example.Focus"])
        }
        let hist = us(z(m.sb(), m.sk())) { m.records }
        try z(m.resetSettings(), rq(m.s == AppSettings(), m.records == hist, !hist.isEmpty, m.settingsResetCount == 1))
        try rq(m.breakShortcutResult == nil)
    }
    ch("Break image import", AppModel.breakImageSmokeCheck { $0.breakImage != nil })
    z(ch("Browser bridge", BrowserBridge.smokeCheck()), ch("Activity monitor", ActivityMonitor.smokeCheck()))
    ch("Break sound player", BreakSoundPlayer.smokeCheck())
    ch("Break widget publisher", BreakWidgetPublisher.smokeCheck())
    ch("Calendar pause monitor", CalendarPauseMonitor.smokeCheck())
    ch("AppleScript commands", noOSA || WinkScriptCommand.smokeCheck())
    ch("ScheduleUsage corrupt JSON recovery", ScheduleUsage.smokeCheck())
    run("Work hours and grace period") {
        let (n, pl) = (try noon(), mkPlan(720, "Noon"))
        let wd = try rq(ScheduleDay(rawValue: cal.component(.weekday, from: n)))
        let mkW: (Double, Bool, [PlannedBreak], Int, Int) -> AppModel = { dt, idl, pls, a, b in
            mm(n + dt, idl, pls) {
                ($0.workSchedule.isEnabled, $0.workSchedule.days) = (true, [wd])
                $0.workSchedule.sharedHours = .init(startMinute: a, endMinute: b)
            }
        }
        var vid = true
        let (b, g) = (mkW(-0.5, true, [pl], 720, 1020), mkW(-1180, false, [], 0, 660))
        let v = mm(n - 1196, h: ({ vid ? "Video or browser audio" : nil }, nil))
        let li = mm(n - 120) { ($0.idleThresholdMinutes, $0.adaptivePause.idleResetThresholdMinutes) = (1, 5) }
        try b.p(n, -0.5, b.pd && b.pr == "Outside scheduled hours")
        try z(b.p(n, 0.2, b.e.phase == .preparing && b.pb?.plan.id == pl.id), g.p(n, g.pd && g.r == 20))
        let h = WorkHours(startMinute: 0, endMinute: 1380)
        z(j(&g.t.sy, true), j(&g.settings.workSchedule.sharedHours, h), j(&g.t.sy, false))
        try g.p(n, 300, g.fc && g.r == 60 && g.t.use.daily == nil)
        try z(v.p(n, 0, 25, v.pd && v.pr == "Video or browser audio"), j(&vid, false), v.p(n, 10, v.hu && v.r == 5))
        try z(li.p(n, 0, 90, li.pd), j(&li.id.lk, true), li.p(n, 30), j(&li.id.lk, false))
        try li.p(n, 250, li.fc && li.r == 1200)
    }
    run("Snooze limits") {
        let n = try noon()
        let (tmrw, m) = (try addDay(1, n), mm(n, false) { ($0.snoozesPerBreak, $0.snoozesPerDay) = (1, 2) })
        let blk = us(try z(rq(m.cZ(n)), m.sn(60, n), rq(!m.cZ(n), m.snz == 1))) { m.r }
        try z(m.sn(60, n + 1), rq(m.r == blk, m.snz == 1), m.sb(), m.sk(), rq(m.cZ(n)), m.sn(60, n + 5), m.sb(), m.sk())
        try z(rq(m.snz == 2, !m.cZ(n), m.cZ(tmrw)), m.ps(5), m.sb(), m.en(false), rq(!m.cZ(n), !m.cS(n)), m.sk())
        try z(m.pause(until: n + 600), rq(!m.man), m.en(true), rq(m.fc))
    }
    run("Resume delay after automatic pause") {
        var p = false
        let ad = { p ? "Meeting app audio" : nil }
        let m = mm(now - 1195, false, h: (ad, nil)) { $0.adaptivePause.resumeDelaySeconds = 15 }
        try z(m.p(now, m.hu), j(&p, true), m.p(now, 1, m.pd), j(&p, false))
        try z(m.p(now, 2, m.pd && m.pr == "Resuming after automatic pause"), m.p(now, 16, m.pd))
        try m.p(now, 17, m.hu && m.r == 5)
    }
    run("Wellness during adaptive pause") {
        var ex = true
        let m = mm(now, false, h: ({ ex ? "Paused for an excluded app" : nil }, nil)) {
            ($0.blinkReminderEnabled, $0.blinkIntervalMinutes, $0.adaptivePause.keepWellnessReminders) = (true, 1, true)
        }
        try m.p(now, m.pd && m.cw)
        for s in 1...30 { try m.p(now, Double(s) * 2) }
        try z(rq(m.rt == ReminderKind.blink.message, m.reminderKind == .blink), m.dm(now + 60), j(&m.w.b, 59), m.vB())
        try z(m.p(now, 62, m.w.b == 59 && m.rt == nil), m.cV(now + 62))
        try z(m.p(now, 63, m.rt == ReminderKind.blink.message && m.w.b == 0), m.dm(now + 63))
        try z(m.sw(\.adaptivePause.keepWellnessReminders, false), m.p(now, 65), j(&ex, false), rq(!m.cw, m.w.b == 0))
    }
    run("Sound-only custom wellness reminders") {
        let r = md(CWR()) { ($0.message, $0.intervalMinutes, $0.showsOnScreen, $0.tone) = ("Breathe", 1, false, .ping) }
        let r2 = md(CWR()) { ($0.showsOnScreen, $0.tone) = (false, .none) }
        let m = mm(now, false) { $0.customWellnessReminders = [r, r2] }
        try us(m.s.customWellnessReminders) { try rq($0.count == 2, !$0[0].showsOnScreen, $0[1].showsOnScreen) }
        m.sw(\.customWellnessReminders, [r])
        for s in 1...30 { try m.p(now, Double(s) * 2) }
        try rq(m.w.c[r.id] == 0, m.rt == nil)
    }
    runD("ScreenTimeTracker persistence and pruning") { dir in
        typealias ST = ScreenTimeTracker
        let (n, file, bad) = (try noon(), dir.sub("screen-time.json"), Data("{corrupt".utf8))
        let (kept, old) = (try addDay(-89, n), try addDay(-95, n))
        let (st, tot) = ({ ST(directory: dir) }, { (t: ST, d: Date) in t.log.day(containing: d, calendar: cal).total })
        @MainActor func log(_ t: ST, _ d: Date, _ s: Double) {
            t.sample(now: d, elapsed: s, tracking: true, perApp: false, browser: nil, calendar: cal)
        }
        us(st()) { t in z([old, kept, n].map { log(t, $0, 10) }, t.save(now: n)) }
        try us(st()) { try rq(tot($0, n) == 10, tot($0, kept) == 10, tot($0, old) == 0) }
        try wr(md(Data(contentsOf: file)) { $0.append(Data(repeating: 0x20, count: 16 * 1024 * 1024)) }, file)
        try us(st()) { try z(rq(tot($0, n) == 10, tot($0, kept) == 10), log($0, n, 5), $0.save(now: n)) }
        try us(st()) { try z(rq(tot($0, n) == 15, tot($0, kept) == 10), wr(bad, file)) }
        let fl = st()
        try z(rq(fl.log.isEmpty), log(fl, n, 20), fl.save(now: n), rq(Data(contentsOf: file) == bad), fl.clear())
        try z(rq(Data(contentsOf: file) != bad, st().log.isEmpty), log(fl, n, 7), fl.save(now: n))
        try z(rq(tot(st(), n) == 7), fl.clear(), rq(st().log.isEmpty))
    }
    runD("Break widget snapshot state") { dir in
        typealias W = BreakWidgetSnapshot
        let file = dir.sub("widget.json")
        let m = mm(now, false, [mkPlan(mins(now + 300))]) { $0.breakPresentation.holdUntilEnded = true }
        let (sched, focus) = us(try rq(m.ts(now).scheduledDate)) { ($0, W(status: .focusing, deadline: $0)) }
        try z(wr(je.encode(focus), file), rq(jd.decode(W.self, from: Data(contentsOf: file)) == focus))
        try rq(focus.display(at: sched).status == .unavailable)
        let sts: [W.Status] = [.waiting, .completed, .stopped]
        for s in sts { try rq(W(status: s, deadline: nil).display(at: sched).status == s) }
        let (o, lc) = (now - 1225, mm(now - 1225, false) { $0.breakPresentation.holdUntilEnded = true })
        try lc.p(o, 1195, lc.e.phase == .preparing && lc.dl != nil)
        try lc.p(o, 1200, lc.e.phase == .preparing && lc.dl == nil && lc.ts(o + 1200).title == "Waiting for a pause")
        try z(lc.p(o, 1205, 3, lc.rs && lc.dl != nil), lc.p(now, 0, 3, lc.hold && lc.dl == nil))
        try z(lc.endHeldBreak(now: now), lc.en(false), rq(lc.isStopped, lc.pd, lc.dl == nil))
    }
    run("Toggle pause and backward clock guards") {
        var auto = true
        let ad = { auto ? "Meeting app audio" : nil }
        let mk = { mm(now - 1195, false, h: (ad, nil)) { $0.adaptivePause.resumeDelaySeconds = 15 } }
        let (m, b) = (mk(), mk())
        try z(m.p(now, m.pd && !m.man), m.togglePause(), rq(m.man, m.pd), j(&auto, false), m.p(now, 1, m.man && m.pd))
        try z(m.togglePause(), rq(!m.man, !m.pd), m.vB(), rq(!m.canRestartCycle), m.cV(), b.p(now), j(&auto, true))
        try z(b.p(now, 1), j(&auto, false), b.p(now, 2, b.pr == "Resuming after automatic pause"), b.p(now, -30, !b.pd))
        try z(b.showReminder(.blink, now: now, preview: true), b.p(now, -30, b.rt == nil), b.sb(), b.esc(false, now))
        try z(rq(b.escapeArmed), b.p(now, -30, !b.escapeArmed))
    }
    run("Adaptive scheduler and formatting") {
        let tsCases = [
            (-5, "0:00"), (0, "0:00"), (5, "0:05"), (59, "0:59"), (60, "1:00"), (1200, "20:00"), (3665, "1:01:05"),
        ]
        try rq(tsCases.allSatisfy { timeString($0.0) == $0.1 })
        let m = mm(now, false) { $0.showCountdownInMenuBar = false }
        m.begin()
        defer { m.stop() }
        // Countdown hidden & idle off -> deep exact-deadline sleep (~19m55s to heads-up)
        let wFocus = try rq(m.sched.wake)
        try rq(m.sched.mode == .full, dt(wFocus, Date()) > 1000)
        // Reminders stopped -> 0 Hz deep sleep (t.pl == nil)
        m.en(false)
        try rq(m.t.pl == nil, m.sched.wake == nil)
        // Re-enable -> schedules again; indefinite pause without idle -> 0 Hz deep sleep
        m.en(true)
        try rq(m.t.pl != nil)
        m.ps()
        try rq(m.t.pl == nil, m.sched.wake == nil)
        // Preview reminder while paused -> arms exact 1.5s expiry wake
        m.vR(.blink)
        try rq(m.t.pl != nil, m.sched.wake != nil, dt(try rq(m.sched.wake), Date()) < 2.0)
        m.dm()
        try rq(m.t.pl == nil)
        // Resume + enable countdown -> 1.0 Hz aligned fastCountdown mode
        m.resume()
        m.sw(\.showCountdownInMenuBar, true)
        try rq(m.t.pl != nil, m.sched.mode == .fastCountdown, dt(try rq(m.sched.wake), Date()) <= 1.2)
        // Screen lock -> 0 Hz deep sleep
        m.setLocked(true)
        try rq(m.t.pl == nil)
        m.setLocked(false)
        try rq(m.t.pl != nil)
        // Overnight work-hours open catches exact-minute planned break even after long sleep
        let n = try noon()
        let wd = try rq(ScheduleDay(rawValue: cal.component(.weekday, from: n)))
        let ow = mm(n - 36_000, false, [mkPlan(720, "Noon")]) {
            ($0.workSchedule.isEnabled, $0.workSchedule.days) = (true, [wd])
            $0.workSchedule.sharedHours = .init(startMinute: 720, endMinute: 1020)
        }
        try ow.p(n - 36_000, ow.pd && ow.pr == "Outside scheduled hours")
        try ow.p(n + 0.1, ow.e.phase == .preparing && ow.pb?.plan.title == "Noon")
    }
    return fail
}
@MainActor private func runImageSmoke(_ ok: (AppModel) -> Bool) -> Bool {
    withTmp("Wink-picture-test") { dir in
        let suite = "org.wink.picture-test.\(UUID().uuidString)"
        let (defs, data) = (try rq(UserDefaults(suiteName: suite)), try rq(mkPNG(2, 2) { _, _ in rgb(1, 0) }))
        defer { defs.removePersistentDomain(forName: suite) }
        let (src, store, inv) = (dir.sub("Picture.png"), dir.sub("Imported"), dir.sub("Invalid.png"))
        let (mk, m) = us({ AppModel(defaults: defs, persists: true, breakImageDirectory: store) }) { ($0, $0()) }
        try z(data.write(to: src), rq(!m.cf.wid), m.importBreakImage(from: src))
        let path = try rq(m.s.breakImagePath)
        try rq(m.s.breakTheme == "blurImage", m.breakImage != nil, m.s.breakImageName == "Picture.png")
        try z(rq(Data(contentsOf: .init(fileURLWithPath: path)) == data, ok(m)), m.sw(\.breakTheme, "blurImage"))
        try z(m.sw(\.breakImageBlurRadius, 40), m.importBreakImage(from: src), rq(m.s.breakTheme == "blurImage"))
        let saved = us(try rq(m.s.breakImageBlurRadius == 40)) { m.s }
        try z(Data("not an image".utf8).write(to: inv), rq((try? m.importBreakImage(from: inv)) == nil, m.s == saved))
        try z(rq(m.breakImage != nil), fm.removeItem(at: src))
        let (res, miss) = (mk(), AppModel(persists: false, breakImageDirectory: store))
        try rq(res.breakImage != nil, res.s.breakImagePath == path, res.s.breakTheme == "blurImage")
        try z(rq(res.s.breakImageBlurRadius == 40, ok(res)), res.removeBreakImage(), rq(res.s.breakTheme == "blur"))
        try rq(res.breakImage == nil, res.s.breakImagePath == nil, res.s.breakImageName == nil)
        try z(rq(!fm.fileExists(atPath: path)), j(&miss.settings, saved), rq(miss.breakImage == nil))
        return us(miss.resetSettings()) { miss.s == AppSettings() && miss.breakImage == nil }
    }
}
@MainActor private func runCountdownSmoke(_ m: AppModel, _ okView: () -> Bool) -> Bool {
    smoke {
        @MainActor func ok(_ _: Void, _ c: @autoclosure () -> Bool = true) throws { try rq(c(), okView()) }
        let (now, r) = (Date() - 30, Date())
        z(m.stop(), j(&m.engine, BreakEngine(settings: m.s, now: now - Double(m.bs))))
        try z(ok(m.p(now), m.hu && m.r == 5), ok(m.vR(.blink), m.hu && m.rpv && m.r == 5 && m.noR))
        try z(ok(m.dm(now), m.hu), ok(m.p(now, 5), m.hu && m.r == 0), ok(m.p(now, 20, 2.9), m.hu && m.noR))
        try z(ok(m.ps(), !m.hu), ok(z(j(&m.st.man, false), m.syncPause(r, 2.9), m.ui()), m.hu), ok(m.vB(), m.pv))
        try z(ok(m.cV(r), m.hu && m.r == 5), ok(m.p(r, 5, 3), m.rs && m.r == m.s.breakDurationSeconds))
        try ok(z(m.sk(), m.clearHistory()))
    }
}
@MainActor private func runPlatformSmokeTest(_ d: AppDelegate) async {
    typealias D = AppDelegate
    try? await Task.sleep(for: .milliseconds(500))
    let (m, dw, ap) = (d.model!, d.dash, NSApp!)
    var fail = AppModel.smokeTestFailures()
    func c(_ ok: Bool, _ msg: String) { if !ok { fail.append(msg) } }
    func a(_ _: Void, _ ok: @autoclosure () -> Bool, _ msg: String) { c(ok(), msg) }
    func bw(_ _: Void, _ k: @autoclosure () -> Bool, _ s: String) { c(k(), "\(s) break windows") }
    func eq(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) < 1 }
    var wins: [NSWindow] { d.brk.w }
    var rp: NSPanel? { d.rem.p }
    var scs: [NSScreen] { NSScreen.screens }
    var mainSc: NSScreen? { NSScreen.main ?? scs.first }
    var psd: Bool { m.pd && wins.isEmpty }
    var rst: Bool { m.rs && !wins.isEmpty }
    var foc: Bool { m.fc && wins.isEmpty }
    z(c(dw?.isVisible == true, "dashboard visible"), c(m.selectedPage == "general", "dashboard defaults to General"))
    c(dw?.screen != nil, "settings window screen available")
    if let w = dw {
        if let v = w.screen?.visibleFrame {
            c(eq(w.frame.midX, v.midX) && eq(w.frame.midY, v.midY), "first settings window opens centered after layout")
        }
        let (f0, un) = (w.frame, (w.firstResponder as? NSTextView)?.isFieldEditor != true)
        c(un, "opening settings leaves the break message fields unfocused")
        w.setFrameOrigin(.init(x: f0.minX + 8, y: f0.minY + 8))
        let (moved, rel) = (w.frame, { [weak ctrl = w.contentViewController] in ctrl == nil })
        a(w.close(), w.contentView == nil && w.contentViewController == nil, "closed settings detaches its views")
        d.openSettings()
        c(d.dash === w && w.isVisible && w.frame == moved, "reopening settings preserves the user's window position")
        z(w.setFrame(f0, display: false), try? await Task.sleep(for: .milliseconds(100)))
        c(rel(), "closed settings releases its controllers")
    }
    let sb = (dw?.contentViewController as? NSSplitViewController)?.splitViewItems.first
    let tbOk = dw?.titlebarAppearsTransparent == true && dw?.titleVisibility == .hidden && dw?.toolbar == nil
    c(tbOk, "settings uses only the native title bar above its content")
    z(c(dw?.frame.width == 740, "settings opens 740 points wide"), dw?.contentView?.layoutSubtreeIfNeeded())
    c(sb?.behavior == .sidebar && sb?.allowsFullHeightLayout == true, "AppKit owns the full-height native sidebar")
    c(
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].allSatisfy {
            guard let b = dw?.standardWindowButton($0), let v = sb?.viewController.view else { return false }
            return v.bounds.contains(v.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), from: b))
        }, "native window controls remain inside the sidebar")
    c(sb?.viewController.view.frame.width == 200, "compact sidebar is 200 points wide")
    c(m.selectedPage == "general", "dashboard defaults to General")
    for p in ["breaks", "pauses", "insights"] {
        a(d.showDashboard(page: p), m.selectedPage == p && dw?.isVisible == true, "settings opens the \(p) page")
    }
    let eps = ["general", "breaks", "wellness", "pauses", "shortcuts", "insights", "about"]
    let pgOk = us(d.openSettings()) { m.selectedPage == "general" && DashboardView.pages.map(\.id) == eps }
    c(pgOk, "settings opens General, followed by Breaks and Wellness Reminders in the sidebar")
    let (snap, sm) = us((m.ts(), NSMenu())) { q($0, d.menuNeedsUpdate($0.1)) }
    func it(_ s: String) -> NSMenuItem? { sm.items.first { $0.action == Selector(s) } }
    func sub(_ t: String) -> [NSMenuItem] { sm.items.first { $0.title == t }?.submenu?.items ?? [] }
    func hasOpen(_ m: NSMenu) -> Bool { m.items.contains { $0.title == "Open Wink" } }
    let noOpen = ap.mainMenu?.items.compactMap(\.submenu).allSatisfy { !hasOpen($0) } == true
    let noDup = sm.items.filter { $0.action == #selector(D.openSettings) }.count == 1 && !hasOpen(sm)
    let pTags = sub("Pause").filter { $0.action == #selector(D.pauseFor(_:)) }.map(\.tag)
    let hasCB = sub("Break Options").contains { $0.action == #selector(D.takeCustomBreak) && $0.isEnabled }
    let mOk = sm.items.first?.title == snap.summary && snap.title == "Eye break" && hasCB
    let mAll = mOk && it("takeBreak")?.title == "Take an Eye Break" && it("openActivity") == nil
    c(noDup && noOpen, "menus keep Settings without redundant Open Wink commands")
    c(pTags == PauseOption.allCases.map(\.rawValue), "Pause matches the timed and indefinite choices in General")
    c(mAll && it("restartCycle") == nil, "status menu shows the countdown and groups less common break actions")
    z(m.sw(\.showCountdownInMenuBar, false), d.applicationShouldHandleReopen(ap, hasVisibleWindows: true))
    let icOk = d.st.i?.isVisible == true && d.st.i?.button?.title.isEmpty == true && dw?.isVisible == true
    z(c(icOk, "turning off the countdown keeps the menu bar icon available"), m.sw(\.showCountdownInMenuBar, true))
    d.st.i?.button.map { btn in
        @MainActor final class Box { var n = 0 }
        let s0 = us(m.ts()) { q($0, d.updateStatusItem($0)) }
        let (title, tip, tU, tipU) = (btn.title, btn.toolTip, Box(), Box())
        let o1 = btn.observe(\.title) { _, _ in MainActor.assumeIsolated { tU.n += 1 } }
        let o2 = btn.observe(\.toolTip) { _, _ in MainActor.assumeIsolated { tipU.n += 1 } }
        defer { z(o1.invalidate(), o2.invalidate()) }
        a(d.updateStatusItem(s0), tU.n == 0 && tipU.n == 0, "unchanged status text avoids native updates")
        z(j(&btn.title, ""), j(&btn.toolTip, nil), j(&tU.n, 0), j(&tipU.n, 0), d.updateStatusItem(s0))
        c(tU.n == 1 && tipU.n == 1 && btn.title == title && btn.toolTip == tip, "changed status text still updates")
    } ?? fail.append("status button available")
    @MainActor func rBg(_ x: AppModel) -> ImageRenderer<some View> {
        .init(content: BreakBackgroundView(model: x).frame(width: 120, height: 80))
    }
    c(GlobalShortcuts.smokeCheck(), "global hot keys report conflicts and ignore repeated presses")
    c(!noOSA || WinkScriptCommand.smokeCheck(), "AppleScript dictionary routes timed pause and resume to the app model")
    c(
        AppModel.breakImageSmokeCheck { pm in
            let ctx = CGContext(
                data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 480,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let img = rBg(pm).cgImage, let ctx, let data = ctx.data else { return false }
            ctx.draw(img, in: .init(x: 0, y: 0, width: 120, height: 80))
            let (px, i) = (data.bindMemory(to: UInt8.self, capacity: 120 * 80 * 4), (40 * 120 + 60) * 4)
            return Int(px[i]) > 25 && Int(px[i]) > Int(px[i + 1]) + 25 && Int(px[i]) > Int(px[i + 2]) + 25
        }, "picture import persists, renders its pixels, rejects invalid images, and resets safely")
    c(
        withTmp("Wink-image-blur-test") { dir in
            let (src, bm) = (dir.sub("Split.png"), AppModel(persists: false, breakImageDirectory: dir.sub("Imported")))
            try rq(mkPNG(32, 32) { x, _ in x < 16 ? rgb(0, 0) : rgb(1, 1) }).write(to: src)
            try z(bm.sw(\.breakTheme, "blurImage"), bm.importBreakImage(from: src))
            @MainActor func contrast(_ b: Double) throws -> CGFloat {
                let r = us(bm.sw(\.breakImageBlurRadius, b)) { rBg(bm) }
                let px = NSBitmapImageRep(cgImage: try rq(us(j(&r.scale, 1)) { r.cgImage }))
                return abs(try rq(px.colorAt(x: 70, y: 40)).redComponent - rq(px.colorAt(x: 50, y: 40)).redComponent)
            }
            return try us(contrast(0)) { try $0 > 0.3 && contrast(40) < $0 * 0.6 && abs(contrast(0) - $0) < 0.01 }
        }, "image blur reduces pixel contrast and returns to sharp at zero")
    var ptr = mainSc.map { NSPoint(x: $0.visibleFrame.midX, y: $0.visibleFrame.midY) } ?? .zero
    d.rem.loc = { ptr }
    func follows() -> Bool {
        guard let p = rp, let sc = NSScreen.display(containing: ptr), let o = d.remOrigin(p) else { return false }
        let f = p.frame
        let ok = p.isVisible && !p.canBecomeKey && !p.canBecomeMain && p.ignoresMouseEvents && d.rem.pt != nil
        return ok && (160...310).contains(f.width) && (48...115).contains(f.height) && !f.contains(ptr)
            && sc.visibleFrame.insetBy(dx: -1, dy: -1).contains(f) && eq(f.minX, o.x) && eq(f.minY, o.y)
    }
    let (sD, sC, g) = (NSRect(x: -1200, y: -800, width: 1000, height: 700), NSSize(width: 234, height: 76), D.gap)
    let p1 = D.ptrOrigin(.init(x: -600, y: -400), sC, sD) == .init(x: -600 + g.width, y: -400 - sC.height - g.height)
    let p2 = D.ptrOrigin(.init(x: -205, y: -795), sC, sD) == .init(x: -205 - sC.width - g.width, y: -795 + g.height)
    c(p1 && p2, "pointer cards stay beside the pointer and flip near screen edges on offset displays")
    c(
        m.countdownSmokeCheck {
            if m.rpv { return follows() && wins.isEmpty }
            if m.hu {
                guard let p = rp, let sc = mainSc else { return false }
                let ok = p.isVisible && !p.canBecomeKey && !p.ignoresMouseEvents && wins.isEmpty && d.rem.pt == nil
                return ok && eq(p.frame.midX, sc.visibleFrame.midX) && eq(p.frame.maxY, sc.visibleFrame.maxY - g.height)
            }
            return rp?.isVisible != true && (m.pv || m.rs ? wins.count == scs.count : wins.isEmpty)
        }, "five-second warning and three-second idle wait preserve focus and survive pause/preview")
    let before = us(m.sw(\.breakTheme, "blur")) { m.r }
    func hasBlur(_ v: NSView, _ s: NSSize) -> Bool {
        (v as? NSVisualEffectView).map {
            $0.blendingMode == .behindWindow && $0.material == .fullScreenUI && $0.state == .active
                && $0.bounds.width >= s.width && $0.bounds.height >= s.height
        } == true || v.subviews.contains { hasBlur($0, s) }
    }
    a(m.vB(), m.pv && wins.map(\.frame) == scs.map(\.frame), "preview covers every display")
    c(wins.allSatisfy { !$0.isOpaque && $0.backgroundColor == .clear }, "desktop blur uses transparent break windows")
    let blOk = wins.allSatisfy { w in
        w.contentView.map { v in us(v.layoutSubtreeIfNeeded()) { hasBlur(v, w.frame.size) } } ?? false
    }
    z(c(blOk, "active native blur covers every break window"), (wins.first as? BreakWindow)?.cancelOperation(nil))
    c(!m.pv && wins.isEmpty && m.noR, "preview dismisses without history")
    z(c(m.r == before, "preview preserves timer"), m.sw(\.breakPresentation.display, "active"), m.vB(.long))
    let lpOk = wins.count == 1 && m.previewBreakKind == .long && wins.first?.frame == NSScreen.activeBreakDisplay?.frame
    z(c(lpOk, "long-break preview covers the active display"), m.esc())
    c(!m.pv && m.r == before && m.noR, "long-break preview preserves the live timer and history")
    m.sw(\.breakPresentation, .init())
    a(m.sb(), rst && wins.map(\.frame) == scs.map(\.frame), "real break covers every display")
    let (actSt, e0) = (q(m.ts(), d.menuNeedsUpdate(sm)), Date())
    let actM = sm.items.first?.title == actSt.summary && actSt.title == "Break ends" && it("skip") != nil
    let actOnly = actM && it("takeBreak") == nil && sub("Break Options").isEmpty
    c(actOnly, "status menu offers the current break action instead of new break options")
    a(m.esc(false, e0), m.escapeArmed && m.rs, "first Escape arms without skipping")
    a(m.esc(true, e0 + 0.1), m.rs, "held Escape cannot skip")
    a(m.esc(false, e0 + 3), m.escapeArmed && m.rs, "expired Escape requires another press")
    z(a(m.esc(false, e0 + 3.2), foc && !m.escapeArmed, "second distinct Escape skips and clears confirmation"), m.sb())
    z(bw(m.ps(), psd, "pause hides"), d.menuNeedsUpdate(sm))
    c(it("resume")?.title == "Resume", "paused reminders show Resume in the status menu")
    z(bw(m.resume(), rst, "resume restores"), bw(m.sl(true), psd, "sleep hides"), m.ds(true))
    a(m.sl(false), psd, "system wake waits for sleeping display")
    z(bw(m.ds(false), rst, "wake restores"), bw(m.setLocked(true), psd, "lock hides"))
    z(bw(m.setLocked(false), rst, "unlock restores"), bw(m.snooze(minutes: 5), foc, "snooze closes"))
    z(c(m.completedCount(on: Date()) == 0, "snooze never counts a completed break"), m.sb(.long))
    z(bw(m.sk(), foc, "skip closes long"), m.ps())
    let (pRem, bOpt) = (q(m.r, d.menuNeedsUpdate(sm)), sm.items.first { $0.title == "Break Options" }?.submenu)
    let sIdx = bOpt?.items.firstIndex { $0.action == #selector(D.snoozeFiveMinutes) }
    c(sIdx.map { bOpt?.performActionForItem(at: $0) } != nil, "manually paused focus timer offers a menu bar delay")
    a(m.activeApplicationChanged(), m.pd && m.r == pRem + 300, "snooze extends a paused focus timer without resuming")
    let (bRem, bHist, bKey) = us(m.resume()) { (m.r, m.records, ap.keyWindow) }
    func wpv(_ k: ReminderKind, _ n: String) {
        a(m.vR(k), follows(), "\(n) preview follows the pointer without taking focus or clicks")
        c(m.reminderKind == k && m.r == bRem, "\(n) preview preserves focus timer")
    }
    let (defBlink, defW) = us(wpv(.blink, "blink")) { (m.wp.blink, rp?.frame.width ?? 0) }
    m.settings.wellnessPresentation.followsPointer = false
    m.settings.wellnessPresentation.blink = md(defBlink) { ($0.position, $0.size) = (.topRight, .large) }
    let (ff, fv) = (rp?.frame ?? .zero, mainSc?.visibleFrame)
    let fit = rp?.isVisible == true && rp?.canBecomeKey == false && rp?.ignoresMouseEvents == true && d.rem.pt == nil
    let pos = ff.width > defW && fv.map { eq(ff.maxX, $0.maxX - g.width) && eq(ff.maxY, $0.maxY - g.height) } == true
    c(fit && pos, "wellness previews use the selected size and position without taking focus")
    z(m.sw(\.wellnessPresentation.blink, defBlink), m.sw(\.wellnessPresentation.followsPointer, true))
    wpv(.posture, "posture")
    c(m.records == bHist && ap.keyWindow === bKey, "wellness previews preserve history and keyboard focus")
    ws.frontmostApplication?.bundleIdentifier.map { id in
        a(
            m.sw(\.excludedBundleIDs, [id]), m.pd && m.rt == nil && rp?.isVisible == false && d.rem.pt == nil,
            "foreground exclusion pauses and dismisses reminder")
        a(m.sw(\.excludedBundleIDs, []), m.fc, "removing foreground exclusion resumes timer")
    } ?? fail.append("foreground application available for exclusion check")
    let t0 = us(z(m.ps(), m.begin(), j(&d.flg.an, true))) { ContinuousClock.now }
    let origF = us(a(m.vR(.blink), follows(), "blink preview appears while paused")) { rp?.frame }
    let nxPt = scs.first { !$0.frame.contains(ptr) }.map { NSPoint(x: $0.visibleFrame.midX, y: $0.visibleFrame.midY) }
    ptr = nxPt ?? .init(x: ptr.x + 60, y: ptr.y)
    let moved = await waitUntil(750) { follows() && rp?.frame != origF }
    c(moved, "an already-visible wellness preview moves with the pointer")
    let (pT, pHist) = (m.r, m.records)
    func checkExp(_ k: String) {
        let ok = m.rt == nil && !m.rpv && rp?.isVisible != true && d.rem.pt == nil && m.r == pT && m.records == pHist
        c(ok, "live \(k) preview expires after 1.5 seconds without changing timer or history")
    }
    try? await Task.sleep(until: t0 + .milliseconds(2250))
    z(checkExp("blink"), a(m.vR(.posture), follows(), "posture preview appears while paused"))
    try? await Task.sleep(for: .milliseconds(2250))
    let dis = us(z(checkExp("posture"), m.vB())) { q(wins, (wins.first as? BreakWindow)?.cancelOperation(nil)) }
    c(!dis.isEmpty && !m.pv && wins.isEmpty, "Escape closes a preview during its entrance fade")
    let anim = us(m.vB()) { wins }
    let tr = !anim.isEmpty && anim.count == scs.count && anim.allSatisfy { $0.alphaValue == 0 }
    c(tr, "animated preview starts transparent on every display")
    c(await waitUntil(5000) { d.brk.f == nil }, "break entrance fade finishes")
    let fullOp = anim.allSatisfy { w in wins.contains { $0 === w } && w.isVisible && abs(w.alphaValue - 1) < 0.01 }
    c(wins.count == anim.count && fullOp, "current break windows reach full opacity")
    z(c(dis.allSatisfy { !$0.isVisible }, "completed fade leaves dismissed windows closed"), m.esc())
    c(!m.pv && wins.isEmpty && m.r == pT && m.records == pHist, "animated preview preserves timer and history")
    let (frames, orig, pol, origSet) = (scs.map(\.frame), ap.presentationOptions, ap.activationPolicy(), m.s)
    let prev = us(j(&ap.presentationOptions, [.autoHideDock])) { ap.presentationOptions }
    let bp = md(origSet.breakPresentation) { ($0.strictLockoutEnabled, $0.display) = (true, "active") }
    z(m.sw(\.breakDurationSeconds, 5), m.sw(\.breakPresentation, bp))
    func rest() -> Bool { wins.isEmpty && ap.presentationOptions == prev && ap.activationPolicy() == pol }
    func on() -> Bool { ap.presentationOptions == D.strictO && ap.activationPolicy() == .regular }
    z(m.sb(), c(m.sr && !frames.isEmpty && wins.map(\.frame) == frames, "strict breaks cover every display"))
    c(on() && !ap.presentationOptions.contains(.disableForceQuit), "strict native presentation preserves Force Quit")
    z(d.menuNeedsUpdate(sm), d.openSettings())
    let hid = dw?.isVisible == false && sm.items.count == 1 && sm.items.first?.action == nil
    z(c(hid && ap.mainMenu?.items.isEmpty == true, "strict breaks hide settings and timer controls"), m.setLocked(true))
    z(c(rest(), "system lock restores the exact prior presentation"), m.setLocked(false))
    z(c(m.sr && on(), "unlock restores the active strict presentation"), m.sl(true))
    z(c(rest(), "sleep restores prior options and activation policy"), m.sl(false), d.closeBrk(restore: false))
    z(c(rest(), "termination teardown releases strict presentation"), d.synchronizeBreakWindows())
    _ = await waitUntil(8000, every: 100) { !m.sr }
    c(!m.sr && rest(), "strict deadline closes the overlays and restores the exact prior presentation")
    z(ap.setActivationPolicy(pol), j(&ap.presentationOptions, orig), j(&m.settings, origSet), m.stop())
    if fail.isEmpty { return z(print("Wink platform smoke test passed (\(scs.count) display(s))."), ap.terminate(nil)) }
    exit(q(1, fputs("Wink platform smoke test FAILED: \(fail.joined(separator: ", "))\n", stderr)))
}
