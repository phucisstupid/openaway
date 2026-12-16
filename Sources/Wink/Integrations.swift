import AVFoundation
import AppIntents
import AppKit
import Carbon
import CoreAudio
import CoreMediaIO
import Darwin
import EventKit
import WidgetKit
import WinkCore

private var fm: FileManager { .default }
private let dp = Date.distantPast
@MainActor private let mainEnc = JSONEncoder()
@MainActor private let mainDec = JSONDecoder()
private typealias Snap = BreakWidgetSnapshot
private typealias SB = SupportedBrowser
private typealias B = ShortcutBinding
private typealias AudioSel = AudioObjectPropertySelector
private typealias CPM = CalendarPauseMonitor
private struct WE: LocalizedError { let errorDescription: String? }
private func g(_ _: Any?...) {}
@discardableResult private func p<T>(_ a: inout T, _ v: T) -> T {
    a = v
    return v
}
private func r<T>(_ _: Any?, _ v: T) -> T { v }
private func k(_ _: Any?...) -> Bool { true }
private func iOK(_ _: Any?...) -> some IntentResult { .result() }
private func q(_ ok: Bool, _ m: String = "") throws { if !ok { throw WE(errorDescription: m) } }
@MainActor private func smoke(_ b: @MainActor () throws -> Void) -> Bool { (try? b()) != nil }
private func ex(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
private func isEx(_ u: URL) -> Bool { fm.isExecutableFile(atPath: u.path) }
private func rm(_ u: URL) { try? fm.removeItem(at: u) }
private func tmp(_ p: String) -> URL { fm.temporaryDirectory.sub("\(p)-\(UUID())") }
private func dec<T: Decodable>(_ t: T.Type, _ d: Data, _ jd: JSONDecoder? = nil) throws -> T {
    try (jd ?? JSONDecoder()).decode(t, from: d)
}
private func lease(_ exp: Double, _ d: Date) -> Bool { exp > d.ms && exp - d.ms <= 8_000 }
private func amOne(_ id: String, _ p: Substring) -> Bool {
    let (u, pu) = (id.utf8, p.utf8)
    guard u.count >= pu.count, u.starts(with: pu) else { return false }
    return u.count == pu.count || u[u.index(u.startIndex, offsetBy: pu.count)] == 0x2E
}
private func am(_ id: String, _ a: [Substring]) -> Bool { a.contains { amOne(id, $0) } }
private func normD(_ s: String) -> String? { BrowserDomain.normalize(s) }
private func mkDir(_ u: URL, _ a: [FileAttributeKey: Any]? = nil) throws {
    try fm.createDirectory(at: u, withIntermediateDirectories: true, attributes: a)
}
private func rd(_ u: URL, _ n: Int) throws -> Data? {
    let h = try FileHandle(forReadingFrom: u)
    defer { try? h.close() }
    return (try h.read(upToCount: n + 1)).flatMap { $0.count <= n ? $0 : nil }
}
private func wr(
    _ v: some Encodable, _ u: URL, _ dir: Bool = true, _ snake: Bool = false, _ enc: JSONEncoder? = nil
) throws {
    let e: JSONEncoder
    if let enc, !snake {
        e = enc
    } else {
        e = JSONEncoder()
        if snake { e.keyEncodingStrategy = .convertToSnakeCase }
    }
    if dir { try mkDir(u.deletingLastPathComponent()) }
    try e.encode(v).write(to: u, options: .atomic)
}
extension URL { fileprivate func sub(_ s: String) -> URL { appendingPathComponent(s) } }
extension Date {
    fileprivate var ms: Double { timeIntervalSince1970 * 1_000 }
    fileprivate func gap(_ d: Date) -> Double { abs(timeIntervalSince(d)) }
}
private let appLists =
    "com.apple.Safari com.apple.SafariTechnologyPreview com.google.Chrome org.chromium.Chromium org.mozilla.firefox com.microsoft.edgemac com.brave.Browser company.thebrowser.Browser com.operasoftware.Opera net.imput.helium|com.apple.TV com.apple.QuickTimePlayerX org.videolan.vlc com.colliderli.iina|us.zoom.xos com.microsoft.teams com.microsoft.teams2 com.apple.FaceTime com.cisco.webexmeetingsapp com.webex.meetingmanager com.tinyspeck.slackmacgap com.hnc.Discord"
    .split(separator: "|").map { $0.split(separator: " ") }
@MainActor private final class FrontmostAppCache {
    struct Info: Sendable {
        let pid: pid_t
        let id: String?
        let name: String?
        let url: URL?
    }
    static let shared = FrontmostAppCache()
    private var cached: Info?
    private var tokens: [NSObjectProtocol] = []
    var current: Info {
        if let cached { return cached }
        ensureObservers()
        return p(&cached, Self.make(NSWorkspace.shared.frontmostApplication))!
    }
    private func ensureObservers() {
        guard tokens.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        tokens = [
            nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) {
                [weak self] n in
                let info = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map(Self.make)
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.cached = info ?? Self.make(NSWorkspace.shared.frontmostApplication)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.cached = info ?? Self.make(NSWorkspace.shared.frontmostApplication)
                    }
                }
            },
            nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) {
                [weak self] n in
                let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        if let self, pid == nil || pid == self.cached?.pid { self.cached = nil }
                    }
                } else {
                    Task { @MainActor [weak self] in
                        if let self, pid == nil || pid == self.cached?.pid { self.cached = nil }
                    }
                }
            },
        ]
    }
    private nonisolated static func make(_ app: NSRunningApplication?) -> Info {
        Info(pid: app?.processIdentifier ?? 0, id: app?.bundleIdentifier, name: app?.localizedName, url: app?.bundleURL)
    }
}
@MainActor private final class DisplayBoundsCache {
    static let shared = DisplayBoundsCache()
    private var cached: [CGRect]?
    private var token: NSObjectProtocol?
    var bounds: [CGRect] {
        if let cached { return cached }
        if token == nil {
            token = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.cached = nil }
                } else {
                    Task { @MainActor [weak self] in self?.cached = nil }
                }
            }
        }
        let bds = NSScreen.screens.compactMap {
            ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) }
        }
        return p(&cached, bds)!
    }
}
private struct MediaSnap: Equatable, Sendable {
    var mic = false
    var cam = false
    var useProcs = false
    var outIDs: Set<String> = []
    var fallbackOut = false
}
private final class MediaSensor: @unchecked Sendable {
    private let q = DispatchQueue(label: "org.wink.media-monitor", qos: .utility)
    private let lock = NSLock()
    private var snap = MediaSnap()
    private var want = (active: false, meet: false, vid: false)
    private var onChange: (@MainActor @Sendable (MediaSnap) -> Void)?
    // Queue-only state
    private var qState = (active: false, meet: false, vid: false, useProcs: false)
    private var sysBlocks: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var procMap:
        [AudioObjectID: (
            bid: String?, inRun: Bool, outRun: Bool,
            inBlk: AudioObjectPropertyListenerBlock?, outBlk: AudioObjectPropertyListenerBlock?
        )] = [:]
    private var devMap: [AudioObjectID: (isIn: Bool, isOut: Bool, blk: AudioObjectPropertyListenerBlock)] = [:]
    private var cmioListBlk: CMIOObjectPropertyListenerBlock?
    private var camMap: [CMIODeviceID: (run: Bool, blk: CMIOObjectPropertyListenerBlock)] = [:]
    func setHandler(_ f: @escaping @MainActor @Sendable (MediaSnap) -> Void) { lock.withLock { onChange = f } }
    func snapshot() -> MediaSnap { lock.withLock { snap } }
    func configure(active: Bool, meetings: Bool, video: Bool) {
        let next = (active: active && (meetings || video), meet: active && meetings, vid: active && video)
        let changed = lock.withLock {
            guard want != next else { return false }
            want = next
            if !next.active { snap = MediaSnap() }
            return true
        }
        guard changed else { return }
        q.async { [self] in
            let cur = self.lock.withLock { self.want }
            self.apply(cur.active, cur.meet, cur.vid)
        }
    }
    func stop() { configure(active: false, meetings: false, video: false) }
    private func addr(_ s: AudioSel) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private func remA(_ o: AudioObjectID, _ s: AudioSel, _ b: AudioObjectPropertyListenerBlock?) {
        guard let b else { return }
        var a = addr(s)
        _ = AudioObjectRemovePropertyListenerBlock(o, &a, q, b)
    }
    private func addA(_ o: AudioObjectID, _ s: AudioSel, _ b: @escaping AudioObjectPropertyListenerBlock)
        -> AudioObjectPropertyListenerBlock?
    {
        var a = addr(s)
        return AudioObjectAddPropertyListenerBlock(o, &a, q, b) == noErr ? b : nil
    }
    private func remC(_ o: CMIOObjectID, _ s: UInt32, _ b: CMIOObjectPropertyListenerBlock?) {
        guard let b else { return }
        var a = cAddr(s)
        _ = CMIOObjectRemovePropertyListenerBlock(o, &a, q, b)
    }
    private func cAddr(_ s: UInt32, _ sc: UInt32 = UInt32(kCMIOObjectPropertyScopeGlobal)) -> CMIOObjectPropertyAddress
    {
        .init(
            mSelector: CMIOObjectPropertySelector(s), mScope: CMIOObjectPropertyScope(sc),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
    private func u32(_ o: AudioObjectID, _ s: AudioSel) -> UInt32? {
        var (a, v, sz) = (addr(s), UInt32(0), UInt32(MemoryLayout<UInt32>.size))
        return AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &v) == noErr ? v : nil
    }
    @available(macOS 14.2, *) private func procs() -> [AudioObjectID]? {
        var (a, sz) = (addr(kAudioHardwarePropertyProcessObjectList), UInt32(0))
        let (sys, st) = (AudioObjectID(kAudioObjectSystemObject), MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &sz) == noErr else { return nil }
        var pr = [AudioObjectID](repeating: 0, count: Int(sz) / st)
        return sz == 0
            ? []
            : pr.withUnsafeMutableBytes { AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, $0.baseAddress!) } == noErr
                ? Array(pr.prefix(Int(sz) / st)) : nil
    }
    @available(macOS 14.2, *) private func bid(_ o: AudioObjectID) -> String? {
        var (a, v) = (addr(kAudioProcessPropertyBundleID), nil as Unmanaged<CFString>?)
        var sz = UInt32(MemoryLayout.size(ofValue: v))
        return AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &v) == noErr ? v?.takeRetainedValue() as String? : nil
    }
    private func cmioInputDevs() -> [CMIODeviceID] {
        var (a, sz, used) = (cAddr(UInt32(kCMIOHardwarePropertyDevices)), UInt32(0), UInt32(0))
        let (sys, st) = (CMIOObjectID(kCMIOObjectSystemObject), MemoryLayout<CMIODeviceID>.stride)
        guard CMIOObjectGetPropertyDataSize(sys, &a, 0, nil, &sz) == noErr, sz > 0 else { return [] }
        var devs = [CMIODeviceID](repeating: 0, count: Int(sz) / st)
        let ok = devs.withUnsafeMutableBytes {
            CMIOObjectGetPropertyData(sys, &a, 0, nil, sz, &used, $0.baseAddress!) == noErr
        }
        guard ok else { return [] }
        return devs.prefix(Int(used) / st).filter { d in
            var (sa, ssz) = (
                cAddr(UInt32(kCMIODevicePropertyStreams), UInt32(kCMIODevicePropertyScopeInput)), UInt32(0)
            )
            return CMIOObjectGetPropertyDataSize(d, &sa, 0, nil, &ssz) == noErr && ssz > 0
        }
    }
    private func camRunning(_ d: CMIODeviceID) -> Bool {
        var (a, v, used) = (cAddr(UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere)), UInt32(0), UInt32(0))
        let sz = UInt32(MemoryLayout<UInt32>.size)
        return CMIOObjectGetPropertyData(d, &a, 0, nil, sz, &used, &v) == noErr && v != 0
    }
    private func apply(_ active: Bool, _ meet: Bool, _ vid: Bool) {
        guard active else { return qState.active ? tearDownAll() : () }
        guard !(qState.active && qState.meet == meet && qState.vid == vid) else { return }
        let (wasActive, wasMeet) = (qState.active, qState.meet)
        qState = (true, meet, vid, qState.useProcs)
        if !wasActive {
            startAudio()
        } else if qState.useProcs, wasMeet != meet {
            if #available(macOS 14.2, *) { syncProcessInputListeners() }
        } else if !qState.useProcs, wasMeet != meet {
            syncFallbackDevices()
        }
        if meet && cmioListBlk == nil { startCMIO() } else if !meet && cmioListBlk != nil { tearDownCMIO() }
        publish()
    }
    private func tearDownAll() {
        g(tearDownAudio(), tearDownCMIO(), p(&qState, (false, false, false, false)), publish())
    }
    private func startAudio() {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let addSys: (AudioSel, @escaping AudioObjectPropertyListenerBlock) -> Bool = { sel, blk in
            guard let b = self.addA(sys, sel, blk) else { return false }
            self.sysBlocks.append((self.addr(sel), b))
            return true
        }
        _ = addSys(kAudioHardwarePropertyServiceRestarted) { [weak self] _, _ in
            guard let self, self.qState.active else { return }
            g(self.tearDownAudio(), self.startAudio(), self.publish())
        }
        if #available(macOS 14.2, *) {
            let ok = addSys(kAudioHardwarePropertyProcessObjectList) { [weak self] _, _ in
                guard let self, self.qState.active, self.qState.useProcs else { return }
                g(self.syncProcesses(), self.publish())
            }
            if ok, procs() != nil { return g(p(&qState.useProcs, true), syncProcesses()) }
        }
        qState.useProcs = false
        for sel in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            _ = addSys(sel) { [weak self] _, _ in
                guard let self, self.qState.active, !self.qState.useProcs else { return }
                g(self.syncFallbackDevices(), self.publish())
            }
        }
        syncFallbackDevices()
    }
    private func tearDownAudio() {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        for (a, blk) in sysBlocks { remA(sys, a.mSelector, blk) }
        sysBlocks.removeAll()
        if #available(macOS 14.2, *) {
            for (pr, e) in procMap {
                remA(pr, kAudioProcessPropertyIsRunningInput, e.inBlk)
                remA(pr, kAudioProcessPropertyIsRunningOutput, e.outBlk)
            }
        }
        procMap.removeAll()
        for (dev, e) in devMap { remA(dev, kAudioDevicePropertyDeviceIsRunningSomewhere, e.blk) }
        devMap.removeAll()
    }
    @available(macOS 14.2, *) private func makeInBlk(_ pr: AudioObjectID) -> AudioObjectPropertyListenerBlock? {
        addA(pr, kAudioProcessPropertyIsRunningInput) { [weak self] _, _ in
            guard let self, self.qState.active, var e = self.procMap[pr] else { return }
            let v = self.u32(pr, kAudioProcessPropertyIsRunningInput) == 1
            if e.inRun != v { g(p(&e.inRun, v), p(&self.procMap[pr], e), self.publish()) }
        }
    }
    @available(macOS 14.2, *) private func syncProcesses() {
        guard let list = procs() else { return }
        let cur = Set(list)
        for old in procMap.keys where !cur.contains(old) {
            if let e = procMap.removeValue(forKey: old) {
                remA(old, kAudioProcessPropertyIsRunningInput, e.inBlk)
                remA(old, kAudioProcessPropertyIsRunningOutput, e.outBlk)
            }
        }
        for pr in list where procMap[pr] == nil {
            let b = bid(pr)
            let inBlk = qState.meet ? makeInBlk(pr) : nil
            let inRun = qState.meet && u32(pr, kAudioProcessPropertyIsRunningInput) == 1
            let outBlk = addA(pr, kAudioProcessPropertyIsRunningOutput) { [weak self] _, _ in
                guard let self, self.qState.active, var e = self.procMap[pr] else { return }
                let v = self.u32(pr, kAudioProcessPropertyIsRunningOutput) == 1
                if v && e.bid == nil { e.bid = self.bid(pr) }
                if e.outRun != v { g(p(&e.outRun, v), p(&self.procMap[pr], e), self.publish()) }
            }
            procMap[pr] = (b, inRun, u32(pr, kAudioProcessPropertyIsRunningOutput) == 1, inBlk, outBlk)
        }
    }
    @available(macOS 14.2, *) private func syncProcessInputListeners() {
        for (pr, var e) in procMap {
            if qState.meet {
                if e.inBlk == nil { e.inBlk = makeInBlk(pr) }
                e.inRun = u32(pr, kAudioProcessPropertyIsRunningInput) == 1
            } else {
                remA(pr, kAudioProcessPropertyIsRunningInput, e.inBlk)
                (e.inBlk, e.inRun) = (nil, false)
            }
            procMap[pr] = e
        }
    }
    private func syncFallbackDevices() {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let inD =
            qState.meet
            ? u32(sys, kAudioHardwarePropertyDefaultInputDevice).flatMap { $0 != kAudioObjectUnknown ? $0 : nil } : nil
        let outD = u32(sys, kAudioHardwarePropertyDefaultOutputDevice).flatMap { $0 != kAudioObjectUnknown ? $0 : nil }
        let wantDevs = Set([inD, outD].compactMap { $0 })
        for old in devMap.keys where !wantDevs.contains(old) {
            if let e = devMap.removeValue(forKey: old) {
                remA(old, kAudioDevicePropertyDeviceIsRunningSomewhere, e.blk)
            }
        }
        for d in wantDevs {
            let (isIn, isOut) = (d == inD, d == outD)
            if var e = devMap[d] {
                (e.isIn, e.isOut) = (isIn, isOut)
                devMap[d] = e
            } else if let blk = addA(
                d, kAudioDevicePropertyDeviceIsRunningSomewhere,
                { [weak self] _, _ in
                    guard let self, self.qState.active, !self.qState.useProcs else { return }
                    self.publish()
                })
            {
                devMap[d] = (isIn, isOut, blk)
            }
        }
    }
    private func startCMIO() {
        let sys = CMIOObjectID(kCMIOObjectSystemObject)
        let blk: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.qState.active, self.qState.meet else { return }
            g(self.syncCameras(), self.publish())
        }
        var a = cAddr(UInt32(kCMIOHardwarePropertyDevices))
        if CMIOObjectAddPropertyListenerBlock(sys, &a, q, blk) == noErr { cmioListBlk = blk }
        syncCameras()
    }
    private func syncCameras() {
        let cur = Set(cmioInputDevs())
        for old in camMap.keys where !cur.contains(old) {
            if let e = camMap.removeValue(forKey: old) {
                remC(old, UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere), e.blk)
            }
        }
        for d in cur where camMap[d] == nil {
            let blk: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, self.qState.active, self.qState.meet, var e = self.camMap[d] else { return }
                let v = self.camRunning(d)
                if e.run != v { g(p(&e.run, v), p(&self.camMap[d], e), self.publish()) }
            }
            var a = cAddr(UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere))
            if CMIOObjectAddPropertyListenerBlock(d, &a, q, blk) == noErr { camMap[d] = (camRunning(d), blk) }
        }
    }
    private func tearDownCMIO() {
        remC(CMIOObjectID(kCMIOObjectSystemObject), UInt32(kCMIOHardwarePropertyDevices), cmioListBlk)
        cmioListBlk = nil
        for (d, e) in camMap { remC(d, UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere), e.blk) }
        camMap.removeAll()
    }
    private func publish() {
        var next = MediaSnap()
        if qState.active {
            next.useProcs = qState.useProcs
            next.cam = qState.meet && camMap.values.contains { $0.run }
            if qState.useProcs {
                for e in procMap.values {
                    if qState.meet && e.inRun { next.mic = true }
                    if e.outRun, let b = e.bid { next.outIDs.insert(b) }
                }
            } else {
                for (d, e) in devMap {
                    let run = u32(d, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
                    if e.isIn && run { next.mic = true }
                    if e.isOut && run { next.fallbackOut = true }
                }
            }
        }
        let cb: (@MainActor @Sendable (MediaSnap) -> Void)? = lock.withLock {
            guard snap != next else { return nil }
            snap = next
            return onChange
        }
        if let cb { Task { @MainActor in cb(next) } }
    }
}
@MainActor final class ActivityMonitor {
    var onChange: (() -> Void)?
    private var m = (meet: dp, vid: dp, reason: "Microphone in use", fg: nil as String?, meetOn: false, vidOn: false)
    private var cfg = (
        active: true, meet: false, vid: false, vfg: false, calOn: false, calAcc: false, calIDs: nil as Set<String>?
    )
    private var game: (pid: pid_t, id: String, value: Bool)?
    private var gameURLs: [URL: Bool] = [:]
    private var full: (pid: pid_t, id: String, until: Date, value: Bool)?
    private let calendar = CalendarPauseMonitor()
    private let sensor = MediaSensor()
    nonisolated(unsafe) private var spaceToken: NSObjectProtocol?
    init() {
        sensor.setHandler { [weak self] snap in self?.handleSensorUpdate(snap) }
        calendar.onChange = { [weak self] in self?.onChange?() }
    }
    deinit {
        sensor.stop()
        if let spaceToken { NSWorkspace.shared.notificationCenter.removeObserver(spaceToken) }
    }
    func setMonitoring(active: Bool, meetings: Bool, video: Bool) {
        (cfg.active, cfg.meet, cfg.vid) = (active, meetings, video)
        sensor.configure(active: active, meetings: meetings, video: video)
        if !active { g(calendar.stop(), p(&full, nil)) }
        if !active || (!meetings && !video) { m = (dp, dp, m.reason, m.fg, false, false) }
    }
    func stop() {
        setMonitoring(active: false, meetings: false, video: false)
        if let t = spaceToken { g(NSWorkspace.shared.notificationCenter.removeObserver(t), p(&spaceToken, nil)) }
    }
    var nextReevalDate: Date? {
        let now = Date()
        var out: Date?
        func add(_ d: Date?) { if let d, d > now { out = out.map { min($0, d) } ?? d } }
        if !m.meetOn { add(m.meet) }
        if !m.vidOn { add(m.vid) }
        if cfg.calOn { add(calendar.nextBoundaryDate(after: now, acceptedOnly: cfg.calAcc, selectedIDs: cfg.calIDs)) }
        if let f = full, f.until > now { add(f.until) }
        return out
    }
    func pauseReason(settings s: AppSettings, now: Date = Date(), focusIsPaused: Bool = false) -> String? {
        let ap = s.adaptivePause
        (cfg.calOn, cfg.calAcc, cfg.calIDs, cfg.vfg) = (
            ap.pauseForCalendar, ap.acceptedCalendarEventsOnly, ap.selectedCalendarIDs, ap.videoFrontmostOnly
        )
        if !ap.pauseForCalendar { calendar.stop() }
        if !s.pauseForMeetings && !s.pauseForVideo {
            sensor.configure(active: false, meetings: false, video: false)
            m = (dp, dp, m.reason, m.fg, false, false)
        }
        if focusIsPaused { return "Paused for your Focus" }
        let fg = FrontmostAppCache.shared.current
        full = fg.id.flatMap { full?.pid == fg.pid && full?.id == $0 ? full : nil }
        if let id = fg.id {
            if s.excludedBundleIDs.contains(id), !ap.fullscreenOnlyBundleIDs.contains(id) || occupies(fg.pid, id, now) {
                return "Paused for \(fg.name ?? "an excluded app")"
            }
            if ap.pauseForGames, game?.pid != fg.pid || game?.id != id {
                game = (fg.pid, id, isGameBundle(fg.url))
            }
            if ap.pauseForGames, game?.value == true { return "Paused while playing a game" }
        }
        let cal = ap.pauseForCalendar && calendar.isBusy(now, ap.acceptedCalendarEventsOnly, ap.selectedCalendarIDs)
        return cal ? "Paused for a calendar event" : mediaPause(s, fg.id ?? "", now)
    }
    private func isGameBundle(_ url: URL?) -> Bool {
        guard let url else { return false }
        if let cached = gameURLs[url] { return cached }
        let (k, px) = ("LSApplicationCategoryType", "public.app-category.")
        let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any]
        let c = info?[k] as? String ?? ""
        let v = c == "\(px)games" || (c.hasPrefix(px) && c.hasSuffix("-games"))
        if gameURLs.count >= 64 { gameURLs.removeAll(keepingCapacity: true) }
        return p(&gameURLs[url], v)!
    }
    private func evalMedia(
        _ snap: MediaSnap, _ meetOn: Bool, _ vidOn: Bool, _ fg: String, _ vfg: String?
    ) -> (mic: Bool, cam: Bool, meet: Bool, vid: Bool) {
        let mic = meetOn && snap.mic
        let cam = meetOn && !mic && snap.cam
        var (meet, vid) = (false, false)
        if snap.useProcs {
            let vfgSub = vfg.map { Substring($0) }
            for id in snap.outIDs {
                if meetOn && !meet && am(id, appLists[2]) { meet = true }
                if vidOn && !vid {
                    let wk = id.hasPrefix("com.apple.WebKit.") && am(fg, appLists[0])
                    let isVid = am(id, appLists[0]) || am(id, appLists[1])
                    if wk || ((vfgSub.map { amOne(id, $0) } ?? true) && isVid) { vid = true }
                }
                if (!meetOn || meet) && (!vidOn || vid) { break }
            }
        } else if snap.fallbackOut {
            meet = meetOn && am(fg, appLists[2])
            vid = vidOn && (am(fg, appLists[0]) || am(fg, appLists[1]))
        }
        return (mic, cam, meet, vid)
    }
    private func handleSensorUpdate(_ snap: MediaSnap) {
        guard cfg.active && (cfg.meet || cfg.vid) else { return }
        let (now, fg) = (Date(), FrontmostAppCache.shared.current.id ?? "")
        let hit = evalMedia(snap, cfg.meet, cfg.vid, fg, cfg.vfg ? fg : nil)
        let nowMeet = hit.mic || hit.cam || hit.meet
        let nowVid = hit.vid
        if nowMeet {
            (m.reason, m.meet, m.meetOn) = (
                hit.mic ? "Microphone in use" : hit.cam ? "Camera in use" : "Meeting app audio", now + 5, true
            )
        } else if m.meetOn {
            (m.meet, m.meetOn) = (now + 5, false)
        }
        if nowVid {
            (m.vid, m.vidOn) = (now + 5, true)
        } else if m.vidOn {
            (m.vid, m.vidOn) = (now + 5, false)
        }
        onChange?()
    }
    private func mediaPause(_ s: AppSettings, _ fg: String, _ t: Date) -> String? {
        guard s.pauseForMeetings || s.pauseForVideo else {
            sensor.configure(active: false, meetings: false, video: false)
            return r(p(&m, (dp, dp, m.reason, m.fg, false, false)), nil)
        }
        (cfg.meet, cfg.vid) = (s.pauseForMeetings, s.pauseForVideo)
        sensor.configure(active: cfg.active, meetings: s.pauseForMeetings, video: s.pauseForVideo)
        let vfg = s.adaptivePause.videoFrontmostOnly ? fg : nil
        if vfg != m.fg { m = (m.meet, dp, m.reason, vfg, m.meetOn, false) }
        m = (m.meet > t + 5 ? dp : m.meet, m.vid > t + 5 ? dp : m.vid, m.reason, m.fg, m.meetOn, m.vidOn)
        let hit = evalMedia(sensor.snapshot(), s.pauseForMeetings, s.pauseForVideo, fg, vfg)
        if s.pauseForMeetings {
            if hit.mic || hit.cam || hit.meet {
                let rs = hit.mic ? "Microphone in use" : hit.cam ? "Camera in use" : "Meeting app audio"
                (m.reason, m.meet, m.meetOn) = (rs, t + 5, true)
            } else {
                m.meetOn = false
            }
        }
        if s.pauseForVideo {
            if hit.vid { (m.vid, m.vidOn) = (t + 5, true) } else { m.vidOn = false }
        }
        return s.pauseForMeetings && t < m.meet
            ? m.reason : s.pauseForVideo && t < m.vid ? "Video or browser audio" : nil
    }
    private func occupies(_ pid: pid_t, _ id: String, _ t: Date) -> Bool {
        if let f = full, f.pid == pid, f.id == id, t < f.until, f.until <= t + 2 { return f.value }
        if spaceToken == nil {
            spaceToken = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: nil
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        g(p(&self.full, nil), self.onChange?())
                    }
                } else {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        g(p(&self.full, nil), self.onChange?())
                    }
                }
            }
        }
        let bds = DisplayBoundsCache.shared.bounds
        let cov =
            (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []).contains {
                $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
                    && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
                    && (($0[kCGWindowBounds as String] as? NSDictionary).flatMap(CGRect.init(dictionaryRepresentation:))
                        .map { r in bds.contains { Self.covers(r, $0) } } ?? false)
            }
        return p(&full, (pid, id, t + 2, cov))!.value
    }
    private static func covers(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.maxX - b.maxX) <= 2 && abs(a.minY - b.minY) <= 2
            && abs(a.maxY - b.maxY) <= 2
    }
    static func smokeCheck() -> Bool {
        let au = AVCaptureDevice.authorizationStatus(for:)
        let (perms, m, now) = ((au(.video), au(.audio)), ActivityMonitor(), Date())
        defer { m.stop() }
        let rect = CGRect(x: -1920, y: 60, width: 1920, height: 1080)
        var s = AppSettings()
        return k(p(&m.m, (now + 60, now + 60, m.m.reason, nil, false, false)), m.pauseReason(settings: s, now: now))
            && m.m.meet <= now + 5.5 && m.m.vid <= now + 5.5
            && k(p(&s.pauseForMeetings, false), p(&s.pauseForVideo, false)) && m.pauseReason(settings: s) == nil
            && m.nextReevalDate == nil
            && m.pauseReason(settings: s, focusIsPaused: true) == "Paused for your Focus"
            && am("com.google.Chrome.helper", appLists[0]) && !am("com.google.ChromeOther", appLists[0])
            && am("us.zoom.xos", appLists[2]) && covers(rect, rect)
            && !covers(CGRect(x: 0, y: 24, width: 1920, height: 1056), CGRect(x: 0, y: 0, width: 1920, height: 1080))
            && au(.video) == perms.0 && au(.audio) == perms.1
    }
}
struct PauseCalendar: Identifiable, Sendable {
    let id: String
    let name: String
}
private typealias CalBusy = (Date, Date, String, Bool)
private actor CalData {
    static let shared = CalData()
    private static let windowSeconds: TimeInterval = 6 * 3600
    private var store: EKEventStore?
    private var synced = CPM.hasAccess
    private func getStore() -> EKEventStore {
        if let store { return store }
        let s = EKEventStore()
        (store, synced) = (s, CPM.hasAccess)
        return s
    }
    func releaseStore() { (store, synced) = (nil, CPM.hasAccess) }
    func requestAccess() async -> Bool {
        let st = getStore()
        let ok =
            if #available(macOS 14, *) {
                (try? await st.requestFullAccessToEvents()) ?? false
            } else { (try? await st.requestAccess(to: .event)) ?? false }
        return r(ok ? st.reset() : (), p(&synced, ok))
    }
    func calendars() -> [PauseCalendar] {
        let st = getStore()
        sync(st)
        return st.calendars(for: .event).map { PauseCalendar(id: $0.calendarIdentifier, name: $0.title) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func busyWindow(_ now: Date) -> (times: [CalBusy], end: Date) {
        let (st, end) = (getStore(), now + Self.windowSeconds)
        sync(st)
        let list: [CalBusy] = st.events(matching: st.predicateForEvents(withStart: now, end: end, calendars: nil))
            .compactMap {
                guard !$0.isAllDay, $0.availability != .free, $0.status != .canceled, let s = $0.startDate,
                    let e = $0.endDate, e > s
                else { return nil }
                let att = $0.attendees?.first(where: \.isCurrentUser)?.participantStatus
                return att == .declined
                    ? nil : (s, e, $0.calendar.calendarIdentifier, CPM.isAcc($0.organizer?.isCurrentUser, att))
            }
        return (list, end)
    }
    private func sync(_ st: EKEventStore) {
        ({ g(CPM.shouldRst(synced, $0) ? st.reset() : (), p(&synced, $0)) })(CPM.hasAccess)
    }
}
@MainActor final class CalendarPauseMonitor {
    var onChange: (() -> Void)?
    private var c = (times: [CalBusy](), start: nil as Date?, end: nil as Date?, task: nil as Task<Void, Never>?)
    private var active = false
    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
    deinit { for t in tokens { NotificationCenter.default.removeObserver(t) } }
    nonisolated static func isAcc(_ o: Bool?, _ s: EKParticipantStatus?) -> Bool {
        o == true ? true : s.map { $0 == .accepted } ?? (o == nil)
    }
    nonisolated static func shouldRst(_ prev: Bool, _ cur: Bool) -> Bool { cur && !prev }
    private nonisolated static var a: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    nonisolated static var hasAccess: Bool { if #available(macOS 14, *) { a == .fullAccess } else { a == .authorized } }
    nonisolated static var canRequestAccess: Bool {
        if #available(macOS 14, *), a == .writeOnly { true } else { a == .notDetermined }
    }
    static func requestAccess() async -> Bool { await CalData.shared.requestAccess() }
    static func availableCalendars() async -> [PauseCalendar] { hasAccess ? await CalData.shared.calendars() : [] }
    func isBusy(_ now: Date, _ acc: Bool, _ ids: Set<String>?) -> Bool {
        guard Self.hasAccess, ids?.isEmpty != true else { return r(stop(), false) }
        ensureActive()
        if c.task == nil, c.start.map({ now < $0 }) ?? true || c.end.map({ now >= $0 }) ?? true {
            fetch(at: now)
        }
        return c.times.contains { $0.0 <= now && now < $0.1 && (!acc || $0.3) && (ids?.contains($0.2) ?? true) }
    }
    func nextBoundaryDate(after now: Date, acceptedOnly acc: Bool, selectedIDs ids: Set<String>?) -> Date? {
        guard active, Self.hasAccess, ids?.isEmpty != true, let end = c.end else { return nil }
        var out: Date? = end > now ? end : nil
        for e in c.times where (!acc || e.3) && (ids?.contains(e.2) ?? true) {
            if e.0 > now { out = out.map { min($0, e.0) } ?? e.0 }
            if e.1 > now { out = out.map { min($0, e.1) } ?? e.1 }
        }
        return out
    }
    func stop() {
        guard active || c.task != nil || !c.times.isEmpty || c.start != nil || !tokens.isEmpty else { return }
        g(c.task?.cancel(), p(&c, ([], nil, nil, nil)), p(&active, false))
        for t in tokens { NotificationCenter.default.removeObserver(t) }
        tokens.removeAll()
        Task { await CalData.shared.releaseStore() }
    }
    private func ensureActive() {
        guard !active else { return }
        active = true
        let names: [Notification.Name] = [.EKEventStoreChanged, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange]
        tokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.invalidateAndReload() }
            }
        }
    }
    private func invalidateAndReload() {
        guard active else { return }
        g(c.task?.cancel(), p(&c, (c.times, nil, nil, nil)))
        if Self.hasAccess { fetch(at: Date()) } else { g(stop(), onChange?()) }
    }
    private func fetch(at now: Date) {
        c.task = Task { [weak self] in
            let w = await CalData.shared.busyWindow(now)
            if !Task.isCancelled, let self, self.active {
                self.c = (w.times, now, w.end, nil)
                self.onChange?()
            }
        }
    }
    static func smokeCheck() -> Bool {
        let a: [(Bool?, EKParticipantStatus?, Bool)] = [
            (nil, nil, true), (nil, .tentative, false), (nil, .pending, false), (nil, .accepted, true),
            (true, nil, true),
            (true, .tentative, true), (false, nil, false), (false, .tentative, false), (false, .accepted, true),
        ]
        let b = [(false, true, true), (true, true, false), (false, false, false), (true, false, false)]
        let (cm, now) = (CalendarPauseMonitor(), Date())
        cm.active = true
        cm.c = ([(now + 10, now + 40, "c1", true), (now + 5, now + 20, "c2", false)], now, now + 100, nil)
        let bndOk =
            !Self.hasAccess
            || (cm.nextBoundaryDate(after: now, acceptedOnly: true, selectedIDs: nil) == now + 10
                && cm.nextBoundaryDate(after: now, acceptedOnly: false, selectedIDs: nil) == now + 5)
        cm.active = false
        cm.c = ([], nil, nil, nil)
        return a.allSatisfy { isAcc($0, $1) == $2 } && b.allSatisfy { shouldRst($0, $1) == $2 } && bndOk
    }
}
struct RecordingAwareness: Equatable {
    var manualModeEnabled = false
    var isDisplayMirrored = false
    private var ids = Set<String>()
    var reportedSessionNames: [String] { ids.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    var pauseReason: String? {
        manualModeEnabled
            ? "Recording Mode is on"
            : !ids.isEmpty ? "Recording session reported" : isDisplayMirrored ? "Display is mirrored" : nil
    }
    mutating func setReportedSession(_ rawID: String, active: Bool) throws {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        try q(
            !id.isEmpty && id.count <= 80 && id.rangeOfCharacter(from: .controlCharacters) == nil,
            "Use a recording session name of 1 to 80 characters.")
        if active { ids.insert(id) } else { ids.remove(id) }
    }
    mutating func clearReportedSessions() { ids.removeAll() }
    static func displayIsMirrored() -> Bool {
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &n) == .success, n > 0 else { return false }
        for sh in 0..<4 {
            let cap = (Int(n) + 4) << sh
            var (d, ret) = ([CGDirectDisplayID](repeating: 0, count: cap), UInt32(0))
            guard CGGetOnlineDisplayList(UInt32(cap), &d, &ret) == .success else { return false }
            if Int(ret) < cap { return d.prefix(Int(ret)).contains { CGDisplayIsInMirrorSet($0) != 0 } }
        }
        return false
    }
}
@MainActor final class DisplayConfigurationObserver {
    private let handler: @MainActor @Sendable () -> Void
    nonisolated(unsafe) private var id: Int?
    init(active: Bool = true, handler: @escaping @MainActor @Sendable () -> Void) {
        self.handler = handler
        if active { id = DisplayReg.shared.register(handler) }
    }
    func setActive(_ active: Bool) {
        if active, id == nil {
            id = DisplayReg.shared.register(handler)
        } else if !active, let cur = id {
            g(DisplayReg.shared.unregister(cur), p(&id, nil))
        }
    }
    func invalidate() { setActive(false) }
    deinit { if let id { DisplayReg.shared.unregister(id) } }
}
private final class DisplayReg: @unchecked Sendable {
    static let shared = DisplayReg()
    private let lock = NSLock()
    private var s: (next: Int, h: [Int: @MainActor @Sendable () -> Void], reg: Bool) = (1, [:], false)
    private static let cb: CGDisplayReconfigurationCallBack = { _, f, _ in
        guard !f.contains(.beginConfigurationFlag) else { return }
        let list = shared.lock.withLock { Array(shared.s.h.values) }
        if !list.isEmpty { Task { @MainActor in for h in list { h() } } }
    }
    func register(_ h: @escaping @MainActor @Sendable () -> Void) -> Int {
        let (id, need): (Int, Bool) = lock.withLock {
            let id = s.next
            s.next += 1
            s.h[id] = h
            let need = !s.reg
            s.reg = true
            return (id, need)
        }
        if need { CGDisplayRegisterReconfigurationCallback(Self.cb, nil) }
        return id
    }
    func unregister(_ id: Int) {
        let remove: Bool = lock.withLock {
            guard s.h.removeValue(forKey: id) != nil else { return false }
            guard s.h.isEmpty && s.reg else { return false }
            s.reg = false
            return true
        }
        if remove { CGDisplayRemoveReconfigurationCallback(Self.cb, nil) }
    }
}
private final class ScreenTimeIO: @unchecked Sendable {
    let queue = DispatchQueue(label: "org.wink.screen-time.io", qos: .utility)
    private let lock = NSLock()
    private var gen: UInt64 = 0
    private let enc = JSONEncoder()
    func nextGen() -> UInt64 {
        lock.withLock {
            gen &+= 1
            return gen
        }
    }
    func isCurrent(_ g: UInt64) -> Bool { lock.withLock { gen == g } }
    func writeNow(_ log: ScreenTimeLog, to file: URL) throws { try wr(log, file, true, false, enc) }
}
@MainActor final class ScreenTimeTracker {
    private(set) var log = ScreenTimeLog()
    private let file: URL?
    private let io = ScreenTimeIO()
    private var s = (bounds: nil as (cal: Calendar, start: Date, end: Date)?, saved: Date(), dirty: false, pr: false)
    init(directory: URL?) {
        file = directory?.sub("screen-time.json")
        if let file {
            do { log = try dec(ScreenTimeLog.self, Data(contentsOf: file, options: .mappedIfSafe), mainDec) } catch let
                e
                as CocoaError where e.code == .fileReadNoSuchFile
            {} catch { g(p(&s.pr, true), NSLog("Could not load Wink screen time: %@", error.localizedDescription)) }
        }
        let now = Date()
        let c = Calendar.current
        prune(now, c)
        updateBounds(now, c)
    }
    func sample(
        now: Date, elapsed: TimeInterval, tracking t: Bool, perApp pa: Bool, browser b: BrowserBridge?,
        calendar c: Calendar
    ) {
        if !t && !s.dirty && log.isEmpty { return }
        if s.bounds?.cal != c || now < s.bounds!.start || now >= s.bounds!.end {
            prune(now, c)
            updateBounds(now, c)
        }
        if t && elapsed > 0 {
            let fg = pa || b != nil ? FrontmostAppCache.shared.current : nil
            let id = fg?.id
            log.record(
                from: now - elapsed, to: now, application: pa ? id.map { ($0, fg?.name ?? $0) } : nil,
                website: id.flatMap { b?.activeDomain($0, now) }, calendar: c)
            s.dirty = true
        }
        if s.dirty && now.gap(s.saved) >= 60 { flushAsync(now: now) }
    }
    func clear() { g(p(&log, ScreenTimeLog()), p(&s, (s.bounds, s.saved, true, false)), save()) }
    func save(now: Date = Date()) {
        s.saved = now
        guard !s.pr, let file else { return }
        guard s.dirty else {
            io.queue.sync {}
            return
        }
        let snap = log
        _ = io.nextGen()
        do {
            try io.queue.sync { try io.writeNow(snap, to: file) }
            s.dirty = false
        } catch {
            NSLog("Could not save Wink screen time: %@", error.localizedDescription)
        }
    }
    private func flushAsync(now: Date) {
        s.saved = now
        guard s.dirty, !s.pr, let file else { return }
        let (snap, gen) = (log, io.nextGen())
        s.dirty = false
        let io = self.io
        io.queue.async { [weak self] in
            guard io.isCurrent(gen) else { return }
            do {
                try io.writeNow(snap, to: file)
            } catch {
                NSLog("Could not save Wink screen time: %@", error.localizedDescription)
                Task { @MainActor [weak self] in self?.s.dirty = true }
            }
        }
    }
    private func updateBounds(_ t: Date, _ c: Calendar) {
        if let iv = c.dateInterval(of: .day, for: t) { s.bounds = (c, iv.start, iv.end) }
    }
    private func prune(_ t: Date, _ c: Calendar) {
        if let cut = c.date(byAdding: .day, value: -89, to: c.startOfDay(for: t)) {
            s.dirty = log.prune(before: cut, calendar: c) || s.dirty
        }
    }
}
@MainActor final class GlobalShortcuts {
    nonisolated private static let sig: OSType = 0x5749_4E4B
    private var s = (h: nil as EventHandlerRef?, r: [EventHotKeyRef](), a: [UInt32: ShortcutAction](), d: Set<UInt32>())
    private let perform: (ShortcutAction) -> Void
    init(perform: @escaping (ShortcutAction) -> Void) { self.perform = perform }
    private static func reg(_ c: UInt32, _ m: UInt32, _ id: UInt32, _ r: inout EventHotKeyRef?) -> OSStatus {
        RegisterEventHotKey(
            c, m, .init(signature: sig, id: id), GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &r)
    }
    @discardableResult func register(_ bindings: [String: ShortcutBinding]) -> Set<ShortcutAction> {
        for r in s.r { UnregisterEventHotKey(r) }
        (s.r, s.a, s.d) = ([], [:], [])
        guard !bindings.isEmpty else { return [] }
        if s.h == nil {
            let evs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
            }
            let st = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, ev, ctx in
                    var key = EventHotKeyID()
                    guard let ev, let ctx,
                        GetEventParameter(
                            ev, .init(kEventParamDirectObject), .init(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == GlobalShortcuts.sig
                    else { return OSStatus(eventNotHandledErr) }
                    let (o, pr) = (
                        Unmanaged<GlobalShortcuts>.fromOpaque(ctx).takeUnretainedValue(),
                        GetEventKind(ev) == UInt32(kEventHotKeyPressed)
                    )
                    return r(MainActor.assumeIsolated { o.handle(key, pr) }, noErr)
                }, evs.count, evs, Unmanaged.passUnretained(self).toOpaque(), &s.h)
            if st != noErr { return Set(ShortcutAction.allCases.filter { bindings[$0.rawValue] != nil }) }
        }
        var unavail = Set<ShortcutAction>()
        let ms = [(B.command, cmdKey), (B.option, optionKey), (B.control, controlKey), (B.shift, shiftKey)]
        for (i, act) in ShortcutAction.allCases.enumerated() {
            guard let b = bindings[act.rawValue] else { continue }
            let f = ms.reduce(UInt32(0)) { $0 | (b.modifiers & $1.0 != 0 ? UInt32($1.1) : 0) }
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            if Self.reg(b.keyCode, f, id, &ref) == noErr, let ref {
                g(s.r.append(ref), p(&s.a[id], act))
            } else {
                unavail.insert(act)
            }
        }
        return unavail
    }
    func invalidate() { g(register([:]), s.h.map { RemoveEventHandler($0) }, p(&s.h, nil)) }
    private func handle(_ key: EventHotKeyID, _ isPress: Bool) {
        guard key.signature == Self.sig, let act = s.a[key.id] else { return }
        if isPress { if s.d.insert(key.id).inserted { perform(act) } } else { s.d.remove(key.id) }
    }
    static func smokeCheck() -> Bool {
        var (hit, con) = ([ShortcutAction](), nil as EventHotKeyRef?)
        let (own, act) = (GlobalShortcuts { hit.append($0) }, ShortcutAction.takeBreak)
        defer { g(con.map { UnregisterEventHotKey($0) }, own.invalidate()) }
        let b = B(keyCode: UInt32(kVK_F18), modifiers: B.control | B.command | B.shift | B.option, keyName: "F18")
        guard own.register([act.rawValue: b]).isEmpty else { return false }
        let res = reg(b.keyCode, UInt32(cmdKey | optionKey | shiftKey | controlKey), 100, &con)
        let key = EventHotKeyID(signature: Self.sig, id: UInt32((ShortcutAction.allCases.firstIndex(of: act) ?? 0) + 1))
        for pr in [true, true, false, true] { own.handle(key, pr) }
        return res != noErr && hit == [act, act]
    }
}
enum BreakSoundStage: String, CaseIterable, Identifiable {
    case start, end
    var id: Self { self }
    var title: String { self == .start ? "Break start" : "Break end" }
    var enabled: WritableKeyPath<BreakSoundSettings, Bool> { self == .start ? \.playsStart : \.playsEnd }
    var customName: WritableKeyPath<BreakSoundSettings, String?> { self != .end ? \.customStartName : \.customEndName }
}
@MainActor final class BreakSoundPlayer: NSObject, NSSoundDelegate {
    private static let limit = 15 * 1024 * 1024
    private let dir: URL
    private var cur: NSSound?
    init(directory: URL) {
        dir = directory
        super.init()
    }
    func play(_ stage: BreakSoundStage, settings: BreakSoundSettings) {
        guard settings.volume > 0 else { return }
        let c = settings[keyPath: stage.customName] == nil ? nil : loadCustom(stage)
        if let snd = c ?? sys(settings.pair.systemSound(for: stage)) { play(snd, settings.volume) }
    }
    func playWellnessTone(_ tone: CustomWellnessReminder.Tone, volume: Double) {
        if tone != .none, volume > 0, let snd = sys(tone.rawValue.capitalized) { play(snd, volume) }
    }
    func stop() {
        cur?.delegate = nil
        cur?.stop()
        cur = nil
    }
    nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        MainActor.assumeIsolated {
            if cur === sound {
                sound.delegate = nil
                cur = nil
            }
        }
    }
    private func url(_ st: BreakSoundStage) -> URL { dir.sub("break-sound-\(st.rawValue)") }
    private func sys(_ n: String) -> NSSound? {
        NSSound(contentsOfFile: "/System/Library/Sounds/\(n).aiff", byReference: true)
    }
    private func play(_ n: NSSound, _ v: Double) {
        stop()
        n.volume = Float(v)
        n.delegate = self
        cur = n
        if !n.play() {
            n.delegate = nil
            cur = nil
        }
    }
    func importSound(from source: URL, for stage: BreakSoundStage) throws {
        let acc = source.startAccessingSecurityScopedResource()
        defer { if acc { source.stopAccessingSecurityScopedResource() } }
        let msg = "Choose an audio file smaller than 15 MB."
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        try q(info.isRegularFile == true && (1...Self.limit).contains(info.fileSize ?? 0), msg)
        guard let d = try rd(source, Self.limit), !d.isEmpty else { throw WE(errorDescription: msg) }
        try q(NSSound(data: d) != nil, "This audio format could not be opened.")
        try mkDir(dir)
        try d.write(to: url(stage), options: .atomic)
    }
    func removeCustomSound(_ stage: BreakSoundStage) { rm(url(stage)) }
    private func loadCustom(_ st: BreakSoundStage) -> NSSound? {
        let u = url(st)
        guard let info = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            info.isRegularFile == true, (1...Self.limit).contains(info.fileSize ?? 0)
        else { return nil }
        return NSSound(contentsOf: u, byReference: true)
            ?? (try? rd(u, Self.limit)).flatMap { $0.isEmpty ? nil : NSSound(data: $0) }
    }
    static func smokeCheck() -> Bool {
        smoke {
            let d = tmp("WinkSound")
            defer { rm(d) }
            let (sp, bad) = (Self(directory: d), d.sub("invalid.wav"))
            try sp.importSound(from: URL(fileURLWithPath: "/System/Library/Sounds/Glass.aiff"), for: .start)
            try Data("invalid audio".utf8).write(to: bad)
            var (err, si) = (nil as String?, BreakSoundSettings())
            do { try sp.importSound(from: bad, for: .start) } catch { err = error.localizedDescription }
            let loaded = sp.loadCustom(.start)
            if let loaded {
                sp.cur = loaded
                sp.sound(loaded, didFinishPlaying: true)
            }
            try q(
                k(p(&si.volume, 0), sp.play(.start, settings: si)) && err == "This audio format could not be opened."
                    && loaded != nil && sp.loadCustom(.end) == nil && sp.cur == nil
                    && k(sp.removeCustomSound(.start)) && sp.loadCustom(.start) == nil)
        }
    }
}
extension BreakSoundSettings.Pair {
    var title: String { "\(systemSound(for: .start)) and \(systemSound(for: .end))" }
    func systemSound(for stage: BreakSoundStage) -> String {
        stage == .start
            ? (self == .glass ? "Glass" : self == .light ? "Tink" : "Purr")
            : (self == .glass ? "Pop" : self == .light ? "Ping" : "Hero")
    }
}
@MainActor final class BreakWidgetPublisher {
    private let dest: URL?
    private let reload: @MainActor () -> Void
    private var s = (last: nil as Snap?, pend: nil as Snap?, after: dp, task: nil as Task<Void, Never>?, dir: false)
    init(
        _ dest: URL? = Bundle.main.builtInPlugInsURL.flatMap {
            ex($0.sub(Snap.extensionName)) ? fm.homeDirectoryForCurrentUser.sub(Snap.relativePath) : nil
        },
        _ reload: @escaping @MainActor () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: Snap.kind) }
    ) { (self.dest, self.reload) = (dest, reload) }
    func publish(engine e: BreakEngine, stopped: Bool, scheduledDate: Date?) {
        guard dest != nil else { return }
        let st: Snap.Status =
            switch e.phase {
            case .focusing: .focusing
            case .preparing: e.countdownDeadline == nil ? .waiting : .preparing
            case .resting: e.isHoldingCompletedBreak ? .completed : .resting
            case .paused: stopped ? .stopped : .paused
            }
        write(Snap(status: st, deadline: scheduledDate ?? e.countdownDeadline))
    }
    func stop() { g(clear(), write(Snap(status: .unavailable), bypass: true)) }
    private func clear() { g(s.task?.cancel(), p(&s, (s.last, nil, dp, nil, s.dir))) }
    private func write(_ snap: Snap, bypass: Bool = false) {
        guard let dest else { return }
        if snap == s.last {
            if s.pend != nil || s.task != nil || s.after != dp { clear() }
            return
        }
        let now = Date()
        guard bypass || snap.status != (s.pend?.status ?? s.last?.status) || now >= s.after || s.after > now + 2 else {
            return g(p(&s.pend, snap), schedule())
        }
        let wrote: Bool
        if s.dir, (try? wr(snap, dest, false, false, mainEnc)) != nil {
            wrote = true
        } else if (try? wr(snap, dest, true, false, mainEnc)) != nil {
            s.dir = true
            wrote = true
        } else {
            s.dir = false
            wrote = false
        }
        wrote
            ? g(p(&s.last, snap), clear(), reload())
            : g(p(&s, (s.last, snap, now + 2, s.task, false)), bypass ? () : schedule())
    }
    private func schedule() {
        guard s.task == nil, dest != nil else { return }
        let d = min(2, max(0.25, s.after.timeIntervalSinceNow))
        s.task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
            if !Task.isCancelled, let self { g(p(&self.s.task, nil), self.s.pend.map { self.write($0, bypass: true) }) }
        }
    }
    static func smokeCheck() -> Bool {
        smoke {
            let (d, now) = (tmp("Wink-widget"), Date())
            defer { rm(d) }
            let (file, blk) = (d.sub("break-widget.v1.json"), d.sub("blocker"))
            let read: () -> Snap? = { (try? Data(contentsOf: file)).flatMap { try? dec(Snap.self, $0) } }
            var (r1, r2, eng) = (0, 0, BreakEngine(settings: AppSettings(), now: now))
            let (pub, foc) = (Self(file) { r1 += 1 }, BreakEngine(settings: AppSettings(), now: now))
            @MainActor func pb(_ w: Self, _ e: BreakEngine, _ sd: Date? = nil) -> Bool {
                k(w.publish(engine: e, stopped: false, scheduledDate: sd))
            }
            try q(
                pb(pub, eng) && r1 == 1 && read()?.status == .focusing && read()?.deadline != nil
                    && k(eng.pause(now: now + 1)) && pb(pub, eng, now + 300) && r1 == 2 && read()?.status == .paused
                    && read()?.deadline == nil && k(p(&pub.s.after, Date() + 30), pub.stop()) && r1 == 3
                    && read()?.status == .unavailable && read()?.deadline == nil && k(try Data("x".utf8).write(to: blk))
            )
            let (fail, pin) = (Self(blk.sub("break-widget.v1.json")) { r2 += 1 }, Date() + 1.5)
            defer { fail.stop() }
            try q(
                pb(fail, foc) && r2 == 0 && fail.s.pend?.status == .focusing && k(p(&fail.s.after, pin))
                    && pb(fail, foc) && r2 == 0 && fail.s.after == pin && k(rm(blk)) && pb(fail, eng) && r2 == 1
                    && fail.s.pend == nil && pb(fail, foc) && r2 == 2 && k(p(&fail.s.after, Date() + 30))
                    && pb(fail, foc, now + 600) && r2 == 3)
        }
    }
}
private struct BS: Codable {
    var type = "state"
    var connected: Bool? = true
    var tracking = false
    var blocking = false
    var blockAll: Bool? = false
    var domains: [String] = []
    var expiresAt: Double = 0
    var cn: Bool { connected ?? true }
    var al: Bool { blockAll ?? false }
    func ok(_ d: Date) -> Bool { type == "state" && cn && lease(expiresAt, d) }
    func same(_ o: Self?) -> Bool {
        o.map { ($0.cn, $0.tracking, $0.blocking, $0.al, $0.domains) == (cn, tracking, blocking, al, domains) } ?? false
    }
}
private struct HB: Codable { let expiresAt: Double }
private struct DR: Codable {
    let date: Date
    let hostname: String
    let changedAt: Date?
}
private struct BF {
    static let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let dir: URL
    var state: URL { dir.sub("state.json") }
    var host: URL { dir.sub("host.json") }
    init(_ sup: URL = Self.appSupport, dir d: URL? = nil) { dir = (d ?? sup.sub("org.wink.Wink")).sub("browser") }
    func prep() throws { try mkDir(dir, [.posixPermissions: 0o700]) }
    func save(_ v: some Encodable, _ u: URL, _ prepDir: Bool = true, _ enc: JSONEncoder? = nil) throws {
        if prepDir { try prep() }
        try wr(v, u, false, false, enc)
    }
    func wrap(_ b: SB) -> URL { dir.sub("wink-\(b.rawValue)") }
    var hasReg: Bool { ex(dir) && SB.allCases.contains { isEx(wrap($0)) } }
    func rep(_ b: SB, _ id: UUID = UUID()) -> URL { dir.sub("\(b.rawValue)-\(id.uuidString).json") }
    func reps(_ b: SB) -> [URL] {
        let (pre, k) = ("\(b.rawValue)-", URLResourceKey.isRegularFileKey)
        let a =
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [k], options: .skipsHiddenFiles)) ?? []
        return a.filter {
            let n = $0.deletingPathExtension().lastPathComponent
            return $0.pathExtension == "json" && n.hasPrefix(pre)
                && UUID(uuidString: String(n.dropFirst(pre.count))) != nil
                && (try? $0.resourceValues(forKeys: [k]).isRegularFile) == true
        }
    }
    func dirMTime() -> (Int, Int)? {
        var st = stat()
        return stat(dir.path, &st) == 0 ? (st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec) : nil
    }
    static func read<T: Decodable>(_ t: T.Type, _ u: URL, _ jd: JSONDecoder? = nil) -> T? {
        (try? rd(u, 65_536)).flatMap { try? dec(t, $0, jd) }
    }
}
private final class BrowserRegTracker: @unchecked Sendable {
    static let shared = BrowserRegTracker()
    private let lock = NSLock()
    private var gen: UInt64 = 0
    var current: UInt64 { lock.withLock { gen } }
    func bump() { lock.withLock { gen &+= 1 } }
}
private final class BrowserDirWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let q = DispatchQueue(label: "org.wink.browser.dir", qos: .utility)
    private var src: DispatchSourceFileSystemObject?
    private var dirtyFlag = true
    var isDirty: Bool { lock.withLock { dirtyFlag } }
    func clearDirty() { lock.withLock { dirtyFlag = false } }
    func start(_ path: String, onEvent: @escaping @Sendable () -> Void) {
        let shouldStart = lock.withLock { src == nil }
        guard shouldStart else { return }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: q)
        w.setEventHandler { [weak self] in
            self?.lock.withLock { self?.dirtyFlag = true }
            onEvent()
        }
        w.setCancelHandler { close(fd) }
        let started = lock.withLock { () -> Bool in
            guard src == nil else { return false }
            src = w
            return true
        }
        if started { w.resume() } else { w.cancel() }
    }
    func stop() {
        let old = lock.withLock { () -> DispatchSourceFileSystemObject? in
            let o = src
            src = nil
            dirtyFlag = true
            return o
        }
        old?.cancel()
    }
    deinit { stop() }
}
@MainActor final class BrowserBridge {
    private static let heartbeatInterval: TimeInterval = 3.5
    private let files: BF?
    private let watch = BrowserDirWatch()
    private var s = (last: nil as BS?, write: dp, host: dp, cl: dp, off: false, dirReady: false)
    private var reg: (has: Bool, gen: UInt64)?
    private var domCache: (mtime: (Int, Int)?, map: [SB: [DR]]) = (nil, [:])
    init(dataDirectory: URL?) { files = dataDirectory.map { BF(dir: $0) } }
    var hasRegisteredBrowser: Bool { checkHasReg() }
    func invalidateRegistrationCache() { reg = nil }
    private func checkHasReg() -> Bool {
        guard let f = files else { return false }
        let gen = BrowserRegTracker.shared.current
        if let r = reg, r.gen == gen { return r.has }
        let has = f.hasReg
        reg = (has, gen)
        if has {
            watch.start(f.dir.path) { [weak self] in
                Task { @MainActor [weak self] in self?.reg = nil }
            }
        } else {
            watch.stop()
            s.dirReady = false
        }
        return has
    }
    private func writeFile(_ v: some Encodable, _ u: URL, _ f: BF) -> Bool {
        if s.dirReady, (try? f.save(v, u, false, mainEnc)) != nil { return true }
        if (try? f.save(v, u, true, mainEnc)) != nil {
            s.dirReady = true
            return true
        }
        s.dirReady = false
        return false
    }
    func publish(
        preferences pr: BrowserPreferences, tracksScreenTime ts: Bool, resting rs: Bool,
        strict st: Bool = false, strictDeadline sd: Date? = nil, now t: Date = Date()
    ) {
        guard let f = files else { return }
        guard checkHasReg() else { return (s.last != nil || s.host != dp || !s.off) ? rst(true) : () }
        let (tr, bl) = (pr.tracksDomains && ts, rs && pr.blocksDomains && !pr.blockedDomains.isEmpty)
        let (doms, all) = (bl ? pr.blockedDomains : [], rs && st && (sd.map { $0 > t } ?? true))
        guard tr || bl || all else {
            if !s.off || t.gap(s.host) >= Self.heartbeatInterval {
                s.host = writeFile(HB(expiresAt: (t + 6).ms), f.host, f) ? t : dp
            }
            if !s.off { g(rm(f.state), clr(), p(&s.last, nil), p(&s.off, true)) }
            return
        }
        let exp = (all ? min(t + 6, sd ?? t + 6) : t + 6).ms
        let state = BS(tracking: tr, blocking: bl, blockAll: all, domains: doms, expiresAt: exp)
        let chg = !state.same(s.last) || (all && exp < (s.last?.expiresAt ?? exp))
        guard chg || t.gap(s.write) >= Self.heartbeatInterval else { return }
        let clear = !tr && s.last?.tracking != false
        writeFile(state, f.state, f)
            ? g(
                s.host != dp || ex(f.host) ? rm(f.host) : (),
                p(&s, (state, t, dp, s.cl, false, s.dirReady)), clear ? clr() : ())
            : g(chg ? g(rm(f.state), p(&s.last, nil), clr()) : (), p(&s.write, t))
    }
    func activeDomain(_ id: String, _ t: Date) -> String? {
        guard let f = files, let b = SB.allCases.first(where: { $0.bid == id }) else { return nil }
        if t.gap(s.cl) >= 60 {
            s.cl = t
            var removed = false
            for u in SB.allCases.flatMap(f.reps) {
                let m = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                if let m, t > m + 60 {
                    rm(u)
                    removed = true
                }
            }
            if removed { domCache = (nil, [:]) }
        }
        let mtime = f.dirMTime()
        let sameMTime = mtime != nil && domCache.mtime != nil && mtime! == domCache.mtime!
        if !sameMTime || watch.isDirty {
            watch.clearDirty()
            var next: [SB: [DR]] = [:]
            for br in SB.allCases {
                let list = f.reps(br).compactMap { BF.read(DR.self, $0, mainDec) }
                if !list.isEmpty { next[br] = list }
            }
            domCache = (mtime, next)
        }
        return (domCache.map[b] ?? []).filter { t.gap($0.date) <= 3 }
            .max { ($0.changedAt ?? $0.date) < ($1.changedAt ?? $1.date) }.map(\.hostname).flatMap(normD)
    }
    private func clr() {
        domCache = (nil, [:])
        if let f = files { for u in SB.allCases.flatMap(f.reps) { rm(u) } }
    }
    func stop() { g(watch.stop(), rst(false)) }
    private func rst(_ o: Bool) {
        g(files.map { g(rm($0.state), rm($0.host)) }, p(&s, (nil, dp, dp, s.cl, o, false)), clr())
    }
    static func smokeCheck() -> Bool {
        smoke {
            typealias C = BrowserConnection
            let (sup, now) = (tmp("Wink-browser"), Date())
            defer { rm(sup) }
            let f = BF(sup)
            let br = BrowserBridge(dataDirectory: f.dir.deletingLastPathComponent())
            var pr = BrowserPreferences()
            pr.tracksDomains = true
            @MainActor func pub(_ t: Bool, _ rs: Bool, _ st: Bool = false, _ e: Date? = nil, _ at: Date = now) -> Bool {
                k(br.publish(preferences: pr, tracksScreenTime: t, resting: rs, strict: st, strictDeadline: e, now: at))
            }
            let st: () -> BS? = { BF.read(BS.self, f.state) }
            let rg = { C.registrationStatus($0, sup) }
            try q(pub(false, false) && pub(true, true, true) && !f.hasReg && !ex(f.dir) && !ex(f.host) && !ex(f.state))
            for b in [SB.chrome, .firefox] { try q(k(try C.register(b, sup)) && rg(b) == .connected) }
            try q(
                C.registrationStatus(.chrome, sup, sup.sub("MovedWink")) == .needsReconnect
                    && k(try C.unregister(.firefox, sup)) && rg(.firefox) == .notConnected && rg(.chrome) == .connected
                    && k(p(&pr.blocksDomains, true), p(&pr.blockedDomains, ["example.com"])) && pub(true, false)
                    && st()?.tracking == true && st()?.blocking == false && st()?.domains.isEmpty == true
                    && pub(true, true))
            guard let rest = st() else { throw WE(errorDescription: "") }
            let (pipe, oldP, actP) = (Pipe(), f.rep(.chrome), f.rep(.chrome))
            let w = pipe.fileHandleForWriting
            g(try w.write(contentsOf: nmFrame(rest)), try w.close())
            try wr(DR(date: now, hostname: "stale.example", changedAt: now - 10), oldP, false)
            try wr(DR(date: now - 0.5, hostname: "example.com", changedAt: now - 1), actP, false)
            let leg = try dec(
                BS.self, Data(#"{"type":"state","tracking":false,"blocking":true,"domains":[],"expiresAt":4000}"#.utf8))
            guard let msg = try nmRead(pipe.fileHandleForReading) else { throw WE(errorDescription: "") }
            let end = now + 1
            try q(
                rest.cn && rest.tracking && rest.blocking && rest.domains == ["example.com"] && rest.ok(now)
                    && !rest.ok(now + 7) && (try dec(BS.self, msg).blocking)
                    && br.activeDomain(SB.chrome.bid, now) == "example.com"
                    && br.activeDomain(SB.firefox.bid, now) == nil
                    && pub(false, false) && !ex(f.state)
                    && BF.read(HB.self, f.host).map { lease($0.expiresAt, now) } == true
                    && !ex(oldP) && !ex(actP) && leg.cn && !leg.al && k(p(&pr, BrowserPreferences()))
                    && pub(false, true, true) && pub(false, true, true, end))
            guard let st2 = st() else { throw WE(errorDescription: "") }
            try q(
                st2.al && !st2.blocking && !st2.tracking && st2.domains.isEmpty && st2.ok(now) && !st2.ok(end)
                    && pub(false, true, true, end, end) && !ex(f.state) && pub(false, false, true) && !ex(f.state)
                    && ex(f.host) && pub(false, true, true) && ex(f.state) && !ex(f.host)
                    && k(try C.unregister(.chrome, sup)) && pub(false, false) && !f.hasReg && !ex(f.state)
                    && !ex(f.host) && k(br.stop()) && !ex(f.state) && !ex(f.host))
        }
    }
}
private func nmRead(_ h: FileHandle) throws -> Data? {
    func t(_ n: Int) throws -> Data? {
        var d = Data()
        while d.count < n {
            guard let c = try h.read(upToCount: n - d.count), !c.isEmpty else { return nil }
            d.append(c)
        }
        return d
    }
    guard let n = (try t(4))?.reversed().reduce(0, { ($0 << 8) | Int($1) }), (1...4_096).contains(n) else { return nil }
    return try t(n)
}
private func nmFrame(_ v: some Encodable, _ enc: JSONEncoder? = nil) throws -> Data {
    let d = try (enc ?? JSONEncoder()).encode(v)
    guard d.count <= 1_048_576 else { throw CocoaError(.coderInvalidValue) }
    return withUnsafeBytes(of: UInt32(d.count).littleEndian) { Data($0) } + d
}
enum BrowserNativeHost {
    private struct Input: Decodable {
        let type: String
        let domain: String?
    }
    private final class Inbox: @unchecked Sendable {
        typealias S = (t: Bool, d: String?, at: Date?, end: Bool, f: Bool, w: Bool)
        let lock = NSLock()
        let sem = DispatchSemaphore(value: 0)
        var s: S = (false, nil, nil, false, true, false)
        func wake(_ u: (inout S) -> Bool = { _ in true }) {
            if lock.withLock({ u(&s) && !s.w ? p(&s.w, true) : false }) { sem.signal() }
        }
        func set(_ kp: WritableKeyPath<S, Bool>) { wake { r(p(&$0[keyPath: kp], true), true) } }
    }
    static func run(for browser: SupportedBrowser) {
        let (f, ib, wq) = (BF(), Inbox(), DispatchQueue(label: "org.wink.browser.watch"))
        let (wrap, rep) = (f.wrap(browser), f.rep(browser))
        let (enc, jd) = (JSONEncoder(), JSONDecoder())
        guard isEx(wrap) else { return }
        signal(SIGPIPE, SIG_IGN)
        var watch: DispatchSourceFileSystemObject?
        var sent = (st: nil as BS?, at: dp, dom: nil as String?, rAt: dp)
        defer { g(watch?.cancel(), rm(rep)) }
        DispatchQueue(label: "org.wink.browser.input").async {
            let inDec = JSONDecoder()
            defer { ib.set(\.end) }
            while let pay = try? nmRead(.standardInput) {
                guard let i = try? dec(Input.self, pay, inDec) else { continue }
                if i.type == "hello" { ib.set(\.f) }
                if i.type == "activeDomain" {
                    let d = i.domain.flatMap(normD)
                    ib.wake { $0.t && d != $0.d ? r(g(p(&$0.d, d), p(&$0.at, d == nil ? nil : Date())), true) : false }
                }
            }
        }
        while ib.lock.withLock({ r(p(&ib.s.w, false), !ib.s.end) }) && isEx(wrap) {
            if watch == nil, case let fd = open(f.dir.path, O_EVTONLY), fd >= 0 {
                let w = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: wq)
                g(w.setEventHandler { ib.wake() }, w.setCancelHandler { close(fd) }, w.resume(), p(&watch, w))
            }
            let now = Date()
            let st =
                BF.read(BS.self, f.state, jd).flatMap { $0.ok(now) ? $0 : nil }
                ?? BF.read(HB.self, f.host, jd).flatMap { lease($0.expiresAt, now) ? BS(expiresAt: $0.expiresAt) : nil }
                ?? BS(connected: false)
            let (dom, chg, force) = ib.lock.withLock {
                g(p(&ib.s.t, st.tracking), !st.tracking ? g(p(&ib.s.d, nil), p(&ib.s.at, nil)) : ())
                return ({ r(p(&ib.s.f, false), (ib.s.d, ib.s.at, $0)) })(ib.s.f)
            }
            let changed = !st.same(sent.st) || (st.cn && st.expiresAt < (sent.st?.expiresAt ?? st.expiresAt))
            if force || changed || (st.cn && now.gap(sent.at) >= 1.5) {
                guard (try? FileHandle.standardOutput.write(contentsOf: nmFrame(st, enc))) != nil else { return }
                (sent.st, sent.at) = (st, now)
            }
            if let dom {
                if dom != sent.dom || now.gap(sent.rAt) >= 1.5 {
                    try? wr(DR(date: now, hostname: dom, changedAt: chg ?? now), rep, false, false, enc)
                    (sent.dom, sent.rAt) = (dom, now)
                }
            } else if sent.dom != nil || ex(rep) {
                g(rm(rep), p(&sent.dom, nil), p(&sent.rAt, dp))
            }
            let waitSec: Double
            if st.cn {
                let exp = Date(timeIntervalSince1970: st.expiresAt / 1_000)
                let nextHB = sent.at + 1.5
                let nextDom = dom != nil ? sent.rAt + 1.5 : Date.distantFuture
                let target = min(exp, min(nextHB, nextDom))
                waitSec = min(5, max(0.05, target.timeIntervalSince(now)))
            } else {
                waitSec = watch != nil ? 5 : 2
            }
            _ = ib.sem.wait(timeout: .now() + .milliseconds(Int(waitSec * 1_000)))
        }
    }
}
enum SupportedBrowser: String, CaseIterable, Identifiable {
    case chrome, chromium, brave, edge, firefox
    private static let map: [Self: (String, String, String)] = [
        .chrome: ("Google Chrome", "com.google.Chrome", "Google/Chrome"),
        .chromium: ("Chromium", "org.chromium.Chromium", "Chromium"),
        .brave: ("Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser"),
        .edge: ("Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge"),
        .firefox: ("Firefox", "org.mozilla.firefox", "Mozilla"),
    ]
    var id: String { rawValue }
    var name: String { Self.map[self]!.0 }
    var bid: String { Self.map[self]!.1 }
    func mURL(_ sup: URL) -> URL { sup.sub("\(Self.map[self]!.2)/NativeMessagingHosts/org.wink.browser.json") }
}
enum BrowserRegistrationStatus: Equatable { case notConnected, connected, needsReconnect }
enum BrowserConnection {
    private struct M: Encodable {
        let name = "org.wink.browser"
        let description = "Connect Wink with your browser"
        let type = "stdio"
        let path: String
        let allowedOrigins: [String]?
        let allowedExtensions: [String]?
    }
    private struct I: Decodable { let path: String }
    private static let conflict = "This browser already has a different registration named org.wink.browser."
    static func registrationStatus(
        _ b: SupportedBrowser, _ sup: URL = BF.appSupport, _ exe: URL? = Bundle.main.executableURL
    ) -> BrowserRegistrationStatus {
        let (m, w) = (b.mURL(sup), BF(sup).wrap(b))
        guard BF.read(I.self, m)?.path == w.path else { return .notConnected }
        guard isEx(w), let t = wrapperExec(w, b), fm.isExecutableFile(atPath: t) else { return .needsReconnect }
        let norm: (URL) -> String = { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        return exe.map { norm(URL(fileURLWithPath: t)) != norm($0) } == true ? .needsReconnect : .connected
    }
    private static func wrapperExec(_ w: URL, _ b: SB) -> String? {
        guard let d = try? rd(w, 4_096), let text = String(data: d, encoding: .utf8) else { return nil }
        let (sfx, lines) = (" --browser-bridge \(b.rawValue)", text.split(whereSeparator: \.isNewline))
        guard lines.count == 2, lines[0] == "#!/bin/sh", lines[1].hasPrefix("exec '"), lines[1].hasSuffix("'\(sfx)")
        else { return nil }
        return String(lines[1].dropFirst(6).dropLast(sfx.count + 1)).replacingOccurrences(of: "'\\''", with: "'")
    }
    static func register(
        _ b: SupportedBrowser, _ sup: URL = BF.appSupport, _ exe: URL? = Bundle.main.executableURL
    ) throws {
        guard let exe else { throw WE(errorDescription: "Open the packaged Wink app to connect a browser.") }
        let (f, d) = (BF(sup), b.mURL(sup))
        let (w, qs) = (f.wrap(b), "'" + exe.path.replacingOccurrences(of: "'", with: "'\\''") + "'")
        if ex(d) { try q(BF.read(I.self, d)?.path == w.path, conflict) }
        try f.prep()
        try Data("#!/bin/sh\nexec \(qs) --browser-bridge \(b.rawValue)\n".utf8).write(to: w, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: w.path)
        let (org, ext) = (
            b == .firefox ? nil : ["chrome-extension://ondlkkgoojehpidcppniiegplknkaioa/"],
            b == .firefox ? ["browser@wink.org"] : nil
        )
        try wr(M(path: w.path, allowedOrigins: org, allowedExtensions: ext), d, true, true)
        BrowserRegTracker.shared.bump()
    }
    static func unregister(_ b: SupportedBrowser, _ sup: URL = BF.appSupport) throws {
        let (d, w) = (b.mURL(sup), BF(sup).wrap(b))
        try q(BF.read(I.self, d)?.path == w.path, conflict)
        g(ex(w) ? try fm.removeItem(at: w) : (), try fm.removeItem(at: d))
        BrowserRegTracker.shared.bump()
    }
}
@MainActor private func goTmr(_ m: AppModel, _ action: WinkTimerAction, _ d: Int?, sc: Bool = false) throws {
    try q(!m.engine.isStrictBreak, "A strict break is in progress.")
    switch action {
    case .start: m.setRemindersEnabled(true)
    case .stop: m.setRemindersEnabled(false)
    case .resume: m.resume()
    case .pause:
        if sc { try q(!m.isStopped || m.engine.hasActiveBreak, "Reminders are turned off.") }
        try q(d.map { (1...86_400).contains($0) } ?? true, "Use a pause duration of 1 to 86400 seconds.")
        g(try q(!m.isStopped || m.engine.hasActiveBreak, "Reminders are turned off."), m.pause(seconds: d))
    case .snooze:
        try q((!sc || d != nil) && (d.map { (1...10_800).contains($0) } ?? true), "Use a delay of 1 to 10800 seconds.")
        let msg = sc ? "No snooze is available for this break." : "No break can be delayed right now."
        g(try q(!m.isPreviewing && m.canSnooze, msg), m.snooze(seconds: d ?? 300))
    case .skip: g(try q(m.canSkipUpcomingBreak, "No upcoming break can be skipped."), m.skipUpcomingBreak())
    case .restart: g(try q(m.canRestartCycle, "The timer can’t be restarted right now."), m.restartCycle())
    }
}
@MainActor private func goBrk(
    _ m: AppModel, _ kind: WinkBreakSelection, _ secs: Int?, _ msg: String?, sc: Bool = false
) throws {
    let badDur = "Use a break duration of 5 to 7200 seconds."
    try q(!m.engine.isStrictBreak, "A strict break is in progress.")
    try q(!m.isQuietForRecording, "Breaks are paused for recording or display mirroring.")
    if sc && kind == .custom { try q(secs.map { (5...7200).contains($0) } ?? false, badDur) }
    try q(m.canStartCustomBreak, "A break is already in progress.")
    switch kind {
    case .next: m.startNextBreak()
    case .short: m.startBreak(kind: .short)
    case .long: m.startBreak(kind: .long)
    case .custom:
        guard let secs else { throw WE(errorDescription: "Choose a duration for the custom break.") }
        g(try q((5...7200).contains(secs), badDur), m.startCustomBreak(durationSeconds: secs, message: msg))
    }
}
@objc(WinkScriptCommand) final class WinkScriptCommand: NSScriptCommand {
    @MainActor static weak var model: AppModel?
    override func performDefaultImplementation() -> Any? {
        let c = withUnsafeBytes(of: commandDescription.appleEventCode.bigEndian) { String(decoding: $0, as: UTF8.self) }
        let a = evaluatedArguments
        let pr = (a?["duration"] as? Int, a?["duration"] != nil, a?["message"] as? String, a?["sessionName"] as? String)
        let e = MainActor.assumeIsolated { Self.run(c, pr.0, pr.1, pr.2, pr.3) }
        return r(g(p(&scriptErrorNumber, e == nil ? 0 : -2700), p(&scriptErrorString, e)), nil)
    }
    @MainActor private static func run(_ ev: String, _ d: Int?, _ hd: Bool, _ msg: String?, _ n: String?) -> String? {
        let tm: [String: WinkTimerAction] = [
            "On__": .start, "Off_": .stop, "Rset": .restart, "Paus": .pause, "Rsme": .resume, "Dlay": .snooze,
            "Skip": .skip,
        ]
        let br: [String: WinkBreakSelection] = ["Next": .next, "Long": .long, "Cust": .custom]
        do {
            guard let model else { throw WE(errorDescription: "Wink is still starting.") }
            if let a = tm[ev] {
                try goTmr(model, a, ev == "Paus" ? (hd ? (d ?? 0) : nil) : ev == "Dlay" ? d : nil, sc: true)
            } else if let b = br[ev] {
                try goBrk(model, b, ev == "Cust" ? d : nil, ev == "Cust" ? msg : nil, sc: true)
            } else if ev == "RecS" || ev == "RecE" {
                guard let n else { throw WE(errorDescription: "Specify a recording session name.") }
                try model.reportRecordingSession(n, active: ev == "RecS")
            } else {
                try q(!model.engine.isStrictBreak, "A strict break is in progress.")
                try q(ev == "Sets", "Wink doesn’t recognize this command.")
                model.coordinator?.showDashboard(page: "general")
            }
            return nil
        } catch { return error.localizedDescription }
    }
    @MainActor static func smokeCheck() -> Bool {
        let (prev, m, reg) = (
            Self.model, AppModel(persists: false, inputIdleSecondsProvider: { 0 }), NSScriptSuiteRegistry.shared()
        )
        for kp in [\AppSettings.pauseForMeetings, \.pauseForVideo, \.soundEnabled, \.idlePauseEnabled] {
            m.settings[keyPath: kp] = false
        }
        Self.model = m
        defer { Self.model = prev }
        func run(_ c: String, _ a: [String: Any] = [:]) -> Int? {
            let fcc = c.utf8.reduce(OSType(0)) { ($0 << 8) | OSType($1) }
            guard
                let cmd = reg.commandDescription(withAppleEventClass: 0x5769_6E6B, andAppleEventCode: fcc)?
                    .createCommandInstance() as? WinkScriptCommand
            else { return nil }
            return r(g(p(&cmd.arguments, a), cmd.execute()), cmd.scriptErrorNumber)
        }
        func yes(_ c: String, _ a: [String: Any] = [:]) -> Bool { run(c, a) == 0 }
        func no(_ c: String, _ a: [String: Any] = [:]) -> Bool { run(c, a).map { $0 != 0 } ?? false }
        let (d60, d120, rec) = (["duration": 60], ["duration": 120], ["sessionName": "Smoke test"])
        return yes("Paus", d60) && m.engine.phase == .paused && no("Rset") && yes("Rsme") && m.engine.phase != .paused
            && no("RecS", ["sessionName": "   "]) && no("RecS") && yes("RecS", rec) && m.isQuietForRecording
            && m.engine.phase == .paused && no("Next") && no("Dlay", d120) && yes("RecE", rec) && !m.isQuietForRecording
            && m.engine.phase != .paused && no("Cust", ["duration": 4]) && no("Dlay", ["duration": 0]) && yes("Off_")
            && m.isStopped && no("Paus", d60) && !m.isManuallyPaused && no("Dlay", d120) && no("Skip") && yes("On__")
            && !m.isStopped && k(m.previewBreak()) && no("Rset") && no("Dlay", d120) && no("Skip") && m.isPreviewing
            && k(m.closePreview()) && yes("Dlay", d120) && yes("Skip")
            && yes("Cust", ["duration": 45, "message": "Stretch"]) && m.engine.hasActiveBreak
            && m.displayBreakMessage == "Stretch" && no("Long") && k(m.skipBreak()) && yes("Rset")
            && k(p(&m.settings.breakPresentation.strictLockoutEnabled, true)) && yes("Next") && m.engine.isStrictBreak
            && no("Paus", d60) && no("Skip") && no("Dlay", d120) && no("Off_") && no("Rset") && yes("RecS", rec)
            && m.isQuietForRecording && yes("RecE", rec) && !m.isQuietForRecording
    }
}
@MainActor func registerShortcutDependencies(_ model: AppModel) { AppDependencyManager.shared.add(dependency: model) }
public enum WinkTimerAction: String, AppEnum {
    case start, stop, pause, resume, snooze, skip, restart
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Timer Action"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .start: "Start reminders", .stop: "Stop reminders", .pause: "Pause", .resume: "Resume",
        .snooze: "Delay next break", .skip: "Skip upcoming break", .restart: "Restart timer",
    ]
}
public struct ControlWinkIntent: AppIntent {
    public static let title: LocalizedStringResource = "Control Wink Timer"
    @Parameter(title: "Action") public var action: WinkTimerAction
    @Parameter(title: "Duration in seconds") public var seconds: Int?
    @Dependency private var model: AppModel
    public init() {}
    public static var parameterSummary: some ParameterSummary { Summary("\(\.$action) in Wink") { \.$seconds } }
    @MainActor public func perform() async throws -> some IntentResult { iOK(try goTmr(model, action, seconds)) }
}
public enum WinkBreakSelection: String, AppEnum {
    case next, short, long, custom
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Break Type"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .next: "Next scheduled type", .short: "Eye break", .long: "Long break", .custom: "Custom break",
    ]
}
public struct TakeWinkBreakIntent: AppIntent {
    public static let title: LocalizedStringResource = "Take a Wink Break"
    @Parameter(title: "Break type", default: .short) public var kind: WinkBreakSelection
    @Parameter(title: "Custom duration in seconds") public var seconds: Int?
    @Parameter(title: "Custom message") public var message: String?
    @Dependency private var model: AppModel
    public init() {}
    public static var parameterSummary: some ParameterSummary {
        Summary("Take \(\.$kind) with Wink") {
            \.$seconds
            \.$message
        }
    }
    @MainActor public func perform() async throws -> some IntentResult { iOK(try goBrk(model, kind, seconds, message)) }
}
public struct SetWinkBreaksIntent: AppIntent {
    public static let title: LocalizedStringResource = "Set Wink Break Preferences"
    @Parameter(title: "Focus interval in minutes") public var focusMinutes: Int?
    @Parameter(title: "Eye break duration in seconds") public var breakSeconds: Int?
    @Parameter(title: "Long break duration in minutes") public var longMinutes: Int?
    @Parameter(title: "Eye breaks before a long break") public var cadence: Int?
    @Parameter(title: "Long breaks enabled") public var longBreaks: Bool?
    @Dependency private var model: AppModel
    public init() {}
    @MainActor public func perform() async throws -> some IntentResult {
        var s = model.settings
        for (v, rg, m, kp) in [
            (focusMinutes, 1...180, "Use a focus interval of 1 to 180 minutes.", \AppSettings.breakIntervalMinutes),
            (breakSeconds, 5...600, "Use an eye break duration of 5 to 600 seconds.", \.breakDurationSeconds),
            (longMinutes, 1...60, "Use a long break duration of 1 to 60 minutes.", \.longBreakDurationMinutes),
            (cadence, 1...12, "Use a long-break cadence of 1 to 12 eye breaks.", \.longBreakEvery),
        ] { if let v { g(try q(rg.contains(v), m), p(&s[keyPath: kp], v)) } }
        return iOK(longBreaks.map { p(&s.longBreakEnabled, $0) }, p(&model.settings, s))
    }
}
public struct GetWinkStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Wink Status"
    @Dependency private var model: AppModel
    public init() {}
    @MainActor public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: model.timerStatus().spokenSummary)
    }
}
public struct GetWinkActivityIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Wink Activity"
    @Parameter(title: "Date") public var date: Date?
    @Dependency private var model: AppModel
    public init() {}
    @MainActor public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let d = date ?? Date()
        let t = timeString(Int(model.screenTime.log.day(containing: d, calendar: .current).total))
        return .result(
            value:
                "Focused screen time: \(t) · Breaks taken: \(model.completedCount(on: d)) · Ended early: \(model.skippedCount(on: d))"
        )
    }
}
public struct WinkAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TakeWinkBreakIntent(),
            phrases: ["Take an eye break with \(.applicationName)", "Take a break with \(.applicationName)"],
            shortTitle: "Take an Eye Break", systemImageName: "leaf")
        AppShortcut(
            intent: GetWinkStatusIntent(), phrases: ["Get \(.applicationName) timer status"],
            shortTitle: "Timer Status", systemImageName: "timer")
        AppShortcut(
            intent: GetWinkActivityIntent(), phrases: ["Get activity from \(.applicationName)"],
            shortTitle: "Activity", systemImageName: "chart.bar")
    }
}
public struct FocusPauseIntent: SetFocusFilterIntent {
    public static let title: LocalizedStringResource = "Wink Breaks"
    public static let description = IntentDescription("Set whether Wink runs during this Focus.")
    @Parameter(title: "Pause breaks", default: false) public var pauseBreaks: Bool
    @Parameter(title: "Enable breaks", default: false) public var enableBreaks: Bool
    public var displayRepresentation: DisplayRepresentation {
        let sub: LocalizedStringResource =
            pauseBreaks
            ? "Pause breaks during this Focus"
            : enableBreaks ? "Allow breaks during this Focus" : "Use default break behavior"
        return .init(title: "Wink Breaks", subtitle: sub)
    }
    @MainActor static var onChange: (() -> Void)?
    @MainActor private(set) static var pausesCurrentFocus = false
    @MainActor private(set) static var enablesCurrentFocus = false
    @MainActor private static var revision = 0
    public init() {}
    @MainActor public func perform() async throws -> some IntentResult {
        Self.revision += 1
        let changed = Self.pausesCurrentFocus != pauseBreaks || Self.enablesCurrentFocus != enableBreaks
        (Self.pausesCurrentFocus, Self.enablesCurrentFocus) = (pauseBreaks, enableBreaks)
        return iOK(changed ? Self.onChange?() : ())
    }
    @discardableResult
    @MainActor static func reloadCurrent() async -> Bool {
        let (prev, cur) = (revision, try? await current)
        guard revision == prev else { return false }
        let (p, e) = (cur?.pauseBreaks ?? false, cur?.enableBreaks ?? false)
        let changed = pausesCurrentFocus != p || enablesCurrentFocus != e
        if changed { (pausesCurrentFocus, enablesCurrentFocus) = (p, e) }
        return changed
    }
    static let isPackaged: Bool =
        Bundle.main.resourceURL.map { ex($0.sub("Metadata.appintents/extract.actionsdata")) } ?? false
}
public struct ReportWinkRecordingIntent: AppIntent {
    public static let title: LocalizedStringResource = "Report a Recording Session to Wink"
    public static let description = IntentDescription(
        "Keep Wink quiet during a recording. Use the same session name when you finish.")
    @Parameter(title: "Recording Is Active") public var active: Bool
    @Parameter(title: "Session Name") public var sessionName: String
    @Dependency private var model: AppModel
    public init() {}
    public static var parameterSummary: some ParameterSummary {
        Summary("Set Wink recording session \(\.$sessionName) active to \(\.$active)")
    }
    @MainActor public func perform() async throws -> some IntentResult {
        iOK(try model.reportRecordingSession(sessionName, active: active))
    }
}
enum BreakShortcutEvent: Hashable { case started, finished }
@MainActor final class BreakShortcutRunner {
    private var cur: [BreakShortcutEvent: (id: UUID, p: Process, t: Task<Void, Never>)] = [:]
    private func end(_ e: BreakShortcutEvent, _ id: UUID, _ m: String, _ d: (String) -> Void, kill: Bool = false) {
        guard cur[e]?.id == id, let a = cur.removeValue(forKey: e) else { return }
        g(kill ? (a.p.isRunning ? a.p.terminate() : ()) : a.t.cancel(), d(m))
    }
    func run(
        _ name: String, event e: BreakShortcutEvent, completion cb: @escaping @MainActor @Sendable (String) -> Void
    ) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        guard cur[e] == nil else { return cb("Waiting for \(t) to finish in Shortcuts.") }
        let (id, x, z) = (UUID(), Process(), FileHandle.nullDevice)
        (x.executableURL, x.arguments, x.standardInput, x.standardOutput, x.standardError) = (
            URL(fileURLWithPath: "/usr/bin/shortcuts"), ["run", "--", t], z, z, z
        )
        x.terminationHandler = { [weak self] proc in
            let ok = proc.terminationReason == .exit && proc.terminationStatus == 0
            let msg = ok ? "Ran \(t)." : "Couldn’t run \(t). Check its name and permissions in Shortcuts."
            Task { @MainActor [weak self] in self?.end(e, id, msg, cb) }
        }
        let tk = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
            if !Task.isCancelled { self?.end(e, id, "Timed out waiting for \(t) in Shortcuts.", cb, kill: true) }
        }
        cur[e] = (id, x, tk)
        do { try x.run() } catch { end(e, id, "Couldn’t start the Shortcuts app. \(error.localizedDescription)", cb) }
    }
    func cancelAll() {
        for (_, a) in cur { g(a.t.cancel(), a.p.isRunning ? a.p.terminate() : ()) }
        cur.removeAll()
    }
}
