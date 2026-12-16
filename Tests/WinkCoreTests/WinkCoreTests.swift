import Foundation
import XCTest

@testable import WinkCore

private typealias I = Int
private typealias D = Double
private typealias B = Bool
private typealias AS = AppSettings
private typealias BE = BreakEngine
private typealias BK = BreakKind
private typealias EE = [EngineEvent]
private typealias PB = PlannedBreak
private typealias PBO = PlannedBreakOccurrence
private typealias STL = ScreenTimeLog
private typealias BWS = BreakWidgetSnapshot
private typealias S = (inout BE) -> Void
private typealias M = (inout AS) -> Void
private let t0 = u(1_700_000_000)
private let (hu, bs, bl): (EE, EE, EE) = ([.headsUp], [.breakStarted(.short)], [.breakStarted(.long)])
private func t(_ s: D) -> Date { t0.addingTimeInterval(s) }
private func u(_ s: D) -> Date { Date(timeIntervalSince1970: s) }
private func ad(_ d: Date, _ s: D) -> Date { d.addingTimeInterval(s) }
private func dec<T: Decodable>(_ j: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(j.utf8)) }
private func ds(_ j: String) throws -> AS { try dec(j) }
private func enc<T: Encodable>(_ v: T) throws -> Data { try JSONEncoder().encode(v) }
private func rtV<T: Codable>(_ v: T) throws -> T { try JSONDecoder().decode(T.self, from: enc(v)) }
private func rt<T: Codable & Equatable>(_ v: T) throws { XCTAssertEqual(try rtV(v), v) }
private func ok(_ xs: B?...) { for case let x? in xs { XCTAssertTrue(x) } }
private func ev(_ a: EE, _ b: EE?) { ok(b.map { a == $0 }) }
private func wh(_ s: I, _ e: I) -> WorkHours { WorkHours(startMinute: s, endMinute: e) }
private func dhm(_ d: Date, _ c: Calendar) -> [I] { [.day, .hour, .minute].map { c.component($0, from: d) } }
private func day(_ l: STL, _ d: Date, _ c: Calendar) -> STL.Day { l.day(containing: d, calendar: c) }
private func pbo(_ ti: String = "", _ d: D, _ dur: I = 15) -> PBO { PBO(plan: plan(ti, 720, dur), date: t(d)) }
private func mod<T>(_ x: T, _ f: (inout T) -> Void) -> T {
    var v = x
    f(&v)
    return v
}
private func cal(_ h: I = 0, _ z: String? = nil) -> Calendar {
    mod(Calendar(identifier: .gregorian)) {
        $0.timeZone = z.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: h * 3600)!
    }
}
private func d26(_ mo: I, _ d: I, _ h: I = 0, _ m: I = 0, _ c: Calendar) -> Date {
    c.date(from: DateComponents(year: 2026, month: mo, day: d, hour: h, minute: m))!
}
private func np(_ ps: [PB], _ s: Date, _ h: D, _ c: Calendar, _ hd: [UUID: Date] = [:]) -> PBO? {
    BreakPlanner.next(in: ps, from: s, through: ad(s, h * 3600), calendar: c, handled: hd)
}
private func plan(_ ti: String = "", _ m: I = 720, _ d: I = 15, _ dy: Set<ScheduleDay> = [.sunday]) -> PB {
    mod(PB()) { ($0.title, $0.startMinute, $0.durationMinutes, $0.days) = (ti, m, d, dy) }
}
private func chkWS(_ ws: WorkSchedule, _ c: Calendar, _ rows: (I, I, I, B)...) {
    for (d, h, m, exp) in rows { ok(ws.allowsBreaks(at: d26(12, d, h, m, c), calendar: c) == exp) }
}
private func mkS(_ n: B = false, _ f: M) -> AS { mod(mod(AS(), f)) { if n { $0.normalize() } } }
private func mk(_ st: B = false, _ h: B = false, _ f: M = { _ in }) -> BE {
    var s = AS()
    (s.breakIntervalMinutes, s.breakDurationSeconds, s.longBreakEnabled) = (1, 20, true)
    (s.longBreakEvery, s.longBreakDurationMinutes) = (2, 1)
    (s.breakPresentation.strictLockoutEnabled, s.breakPresentation.holdUntilEnded) = (st, h)
    f(&s)
    return BE(settings: s, now: t0)
}
private func fin(
    _ e: EE, _ s: I? = nil, _ o: B? = nil, _ k: BK? = nil, _ r: BreakSource? = nil, _ m: String? = nil, _ d: Date? = nil
) {
    guard case .breakFinished(let x) = e.first else { return XCTFail("Expected breakFinished") }
    ok(
        e.count == 1, s.map { x.durationSeconds == $0 }, o.map { x.completed == $0 }, k.map { x.kind == $0 },
        r.map { x.source == $0 }, m.map { x.title == $0 }, d.map { x.date == $0 })
}
private func nw(_ s: B = false, h: B = false, d: B = false) -> S { { $0 = d ? BE(now: t0) : mk(s, h) } }
private func tk(_ x: D, _ e: EE = [], a: B = true, f: B = false, el: D? = nil) -> S {
    { ok($0.tick(now: t(x), allowAutomaticBreak: a, deferRegularBreak: f, strictElapsed: el) == e) }
}
private func st(_ x: D, _ k: BK = .short, _ e: EE? = nil) -> S { { ev($0.startBreak(now: t(x), kind: k), e) } }
private func sn(_ m: I, _ x: D, _ e: EE? = nil) -> S { { ev($0.snooze(minutes: m, now: t(x)), e) } }
private func sk(_ x: D, _ e: EE? = nil) -> S { { ev($0.skipBreak(now: t(x)), e) } }
private func pa(_ x: D, _ r: String = "Paused", u: D? = nil, _ e: EE? = nil) -> S {
    { ev($0.pause(now: t(x), reason: r, until: u.map(t)), e) }
}
private func rs(_ x: D, r: B = false, a: B = true, _ e: EE? = nil) -> S {
    { ev($0.resume(now: t(x), reset: r, allowAutomaticBreak: a), e) }
}
private func ed(_ x: D, _ f: @escaping M) -> S { { $0.updateSettings(mod($0.settings, f), now: t(x)) } }
private func bi(_ x: D, _ n: I) -> S { ed(x) { $0.breakIntervalMinutes = n } }
private func fn(
    _ x: D, _ s: I? = nil, _ o: B? = nil, _ k: BK? = nil, r: BreakSource? = nil, m: String? = nil, at: D? = nil,
    a: B = true, el: D? = nil
) -> S { { fin($0.tick(now: t(x), allowAutomaticBreak: a, strictElapsed: el), s, o, k, r, m, at.map(t)) } }
private func ck(
    _ q: SessionPhase? = nil, r: I? = nil, d: I? = nil, k: BK? = nil, s: B? = nil, h: B? = nil, u: D? = nil,
    p: D? = nil, _ x: ((BE) -> B)? = nil
) -> S {
    { e in
        ok(
            q.map { e.phase == $0 }, r.map { e.remainingSeconds == $0 }, d.map { e.completedBreaks == $0 },
            k.map { e.currentBreakKind == $0 }, s.map { e.isStrictBreak == $0 },
            h.map { e.isHoldingCompletedBreak == $0 }, u.map { e.countdownDeadline == t($0) },
            p.map { abs(e.progress - $0) <= 1e-5 }, x?(e))
    }
}
@discardableResult
private func go(_ st: BE = mk(), _ xs: S...) -> BE { mod(st) { e in for s in xs { s(&e) } } }

final class WinkCoreTests: XCTestCase {
    func testModelsPersistenceScheduleAndScreenTime() throws {
        let (utc, ny, hav) = (cal(), cal(0, "America/New_York"), cal(0, "America/Havana"))
        let (tok, t9, n5) = (cal(0, "Asia/Tokyo"), cal(9), cal(-5))
        func uD(_ m: I, _ d: I, _ h: I = 0) -> Date { d26(m, d, h, 0, utc) }
        func nD(_ m: I, _ d: I, _ h: I = 0, _ mn: I = 0) -> Date { d26(m, d, h, mn, ny) }
        func ud(_ l: STL, _ d: Date) -> STL.Day { day(l, d, utc) }
        func ut(_ l: STL, _ d: Date) -> D { ud(l, d).total }
        func rec(
            _ l: inout STL, _ a: Date, _ b: Date, _ c: Calendar? = nil, _ p: (String, String)? = nil, _ s: String? = nil
        ) {
            l.record(from: a, to: b, application: p, website: s, calendar: c ?? utc)
        }
        func un(_ ps: [PB], _ s: Date, _ h: D, _ c: Calendar, _ hd: [UUID: Date] = [:]) throws -> PBO {
            try XCTUnwrap(np(ps, s, h, c, hd))
        }
        let (mid, r0, pid, rid) = (u(86_400), Date(timeIntervalSinceReferenceDate: 0), UUID(), UUID())
        let sc1 = ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.control, keyName: "A")
        let sc2 = ShortcutBinding(keyCode: 1, modifiers: ShortcutBinding.command | ShortcutBinding.shift, keyName: "S")
        let (bad, s0) = (ShortcutBinding(keyCode: 0, modifiers: 0, keyName: "A"), AS())
        let es2 = String(decoding: try enc(sc2), as: UTF8.self)
        for en in [true, false] { ok(try rtV(mkS { $0.longBreakEnabled = en }).longBreakEnabled == en) }
        let extreme: [(WritableKeyPath<AS, I>, I, I)] = [
            (\.breakIntervalMinutes, .min, 1), (\.breakDurationSeconds, .max, 600), (\.longBreakEvery, 0, 1),
            (\.longBreakDurationMinutes, .max, 60), (\.idleThresholdMinutes, -1, 1), (\.blinkIntervalMinutes, .max, 60),
            (\.postureIntervalMinutes, .min, 1),
        ]
        var b = mkS(true) { s in for (kp, raw, _) in extreme { s[keyPath: kp] = raw } }
        for (kp, _, exp) in extreme { ok(b[keyPath: kp] == exp) }
        (b.appearance, b.breakTheme, b.breakMessage) = ("invalid", "invalid", " \n ")
        b.excludedBundleIDs = [" com.apple.Keynote ", "", "com.apple.Keynote", "com.apple.Terminal"]
        b.normalize()
        for (inp, exp) in [(-1.0, 0.0), (81, 80), (0, 0), (80, 80), (.nan, 0), (.infinity, 0), (-.infinity, 0)] {
            ok(mkS(true) { $0.breakImageBlurRadius = inp }.breakImageBlurRadius == exp)
        }
        var (f, rm, cw) = (AS(), CustomWellnessReminder(), CustomWellnessReminder())
        (f.breakMessage, f.excludedBundleIDs) = ("Let your eyes wander.", ["com.apple.Keynote"])
        (f.pauseForMeetings, f.pauseForVideo, f.postureReminderEnabled) = (false, false, true)
        (f.recordScreenTime, f.breakPresentation.showsClock, f.breakPresentation.showsTitle) = (true, false, false)
        (f.breakPresentation.longBreakMessage, f.breakPresentation.display) = ("Stand and stretch.", UUID().uuidString)
        (f.breakPresentation.holdUntilEnded, f.breakSounds.pair, f.breakSounds.volume) = (true, .soft, 1)
        (f.breakSounds.playsStart, f.breakSounds.customEndName) = (true, "Chime.aiff")
        (f.wellnessPresentation.followsPointer, f.wellnessPresentation.posture.position) = (false, .topLeft)
        (rm.message, rm.icon, rm.intervalMinutes, rm.tone) = ("Drink water.", "drop", 10, .ping)
        (rm.appearance.position, f.customWellnessReminders) = (.topRight, [rm])
        (cw.intervalMinutes, cw.message, cw.icon, cw.showsOnScreen) = (-1, " Drink water.  ", "", false)
        let sCW = mkS(true) { $0.customWellnessReminders = [cw, cw] }
        let r0C = try XCTUnwrap(sCW.customWellnessReminders.first)
        var eng = BE(settings: mkS { $0.breakIntervalMinutes = -20 })
        let rem0 = eng.remainingSeconds
        eng.updateSettings(mkS { $0.breakIntervalMinutes = .max }, now: Date())
        let ks = mkS { $0.globalShortcuts = ["takeBreak": sc1, "snooze": sc1, "skipUpcoming": bad] }
        let lr: BreakRecord = try dec(#"{"date":0,"durationSeconds":-12,"kind":"unexpected","source":"unknown"}"#)
        try rt([BreakRecord(date: u(100), durationSeconds: 20, kind: .short, completed: true)])
        let s = try [
            #"{"breakIntervalMinutes":10,"breakDurationSeconds":-4,"wellnessPresentation":{"blink":{"position":"topRight","size":"large"}}}"#,
            #"{"excludedBundleIDs":["org.example.Game"],"adaptivePause":{"pauseForCalendar":true,"selectedCalendarIDs":[],"resumeDelaySeconds":900,"fullscreenOnlyBundleIDs":["org.example.Game","org.example.Other"]}}"#,
            #"{"breakTheme":"picture","breakImagePath":"/Users/example/Library/Application Support/Wink/BreakImage.jpg","breakImageName":"Mountain.jpg","breakImageBlurRadius":48}"#,
            #"{"breakPresentation":{"style":"unknown","timer":"hidden","display":"unknown","longBreakMessage":"  "},"breakSounds":{"pair":"unknown","volume":2}}"#,
            #"{"breakMessage":"Look up. Breathe out.","breakPresentation":{"longBreakMessage":"Time to stretch.","randomShortTitles":true,"shortTitles":[""," Breathe. ","Look away."],"randomLongTitles":true,"longTitles":[" Stretch. "]}}"#,
            #"{"breakMessage":"Rest your eyes.","breakPresentation":{"longBreakMessage":"Take a walk.","randomShortTitles":true,"shortTitles":["Breathe."],"randomLongTitles":true,"longTitles":["Stretch."]}}"#,
            #"{"breakPresentation":{"randomShortTitles":false,"shortTitles":["Breathe."],"longTitles":["Stretch."]}}"#,
            #"{"breakIntervalMinutes":35,"breakMessage":"Look across the room","workSchedule":"corrupt","plannedBreaks":[{"id":"\#(pid)","title":"Lunch","startMinute":720,"durationMinutes":20,"days":[2]},"bad-plan"],"customWellnessReminders":[{"message":"Hydrate"},123],"globalShortcuts":{"takeBreak":\#(String(decoding: try enc(sc1), as: UTF8.self)),"snooze":{"keyCode":"bad"}},"excludedBundleIDs":["com.apple.Keynote",42]}"#,
            #"{"breakIntervalMinutes":null,"workSchedule":null,"plannedBreaks":[null,{"id":"\#(pid)","title":"Stretch","startMinute":600,"durationMinutes":10,"days":[2,null,4]},"corrupt"],"customWellnessReminders":[null,{"id":"\#(rid)","message":"Posture","intervalMinutes":20},"corrupt"],"adaptivePause":{"requiresFocusToRun":true,"selectedCalendarIDs":null,"fullscreenOnlyBundleIDs":null,"resumeDelaySeconds":"bad"},"globalShortcuts":{"takeBreak":\#(es2),"snooze":null,"skipUpcoming":"corrupt"},"excludedBundleIDs":[null,"  com.example.App  ","",99],"breakImagePath":null,"breakImageBlurRadius":null,"breakPresentation":{"timer":"unknown","showsClock":"not-bool","longBreakMessage":null,"strictLockoutEnabled":true},"breakSounds":{"pair":"soft","playsStart":null,"volume":"loud"},"wellnessPresentation":{"followsPointer":"bad","blink":null,"postureTone":"ping","volume":null}}"#,
            #"{"globalShortcuts":{"takeBreak":\#(es2),"snooze":{"keyCode":"corrupt","modifiers":1,"keyName":"S"}}}"#,
            #"{"excludedBundleIDs":["com.apple.Keynote","com.apple.Pages"],"adaptivePause":{"selectedCalendarIDs":["cal-a",null,123,"cal-b"],"fullscreenOnlyBundleIDs":["com.apple.Keynote",null,42]}}"#,
            #"{"breakTheme":"blur","headsUpSeconds":300}"#,
            #"{"breakTheme":"wallpaper"}"#,
            #"{"browser":{"tracksDomains":"yes","blocksDomains":true,"blockedDomains":["EXAMPLE.org.",null,123,"sub.example.com","invalid"]}}"#,
        ].map(ds)
        let biS = mkS(true) { ($0.breakTheme, $0.breakImageBlurRadius) = ("blurImage", 47.5) }
        let (p0, p3, p8) = (s[0].breakPresentation, s[3].breakPresentation, s[8].breakPresentation)
        let (a1, a8, bs0, bs8) = (s[1].adaptivePause, s[8].adaptivePause, s[0].breakSounds, s[8].breakSounds)
        let (bs3, w0, w8) = (s[3].breakSounds, s[0].wellnessPresentation, s[8].wellnessPresentation)
        ok(
            s0.breakIntervalMinutes == 20, s0.breakDurationSeconds == 20, s0.breakImageBlurRadius == 0,
            s0.breakSounds.volume == 0.5, s0.breakTheme == "blur", s0.breakImagePath == nil, s0.breakImageName == nil,
            s0.breakPresentation == BreakPresentationSettings(), s0.breakSounds == BreakSoundSettings(),
            s0.idlePauseEnabled, s0.pauseForMeetings, s0.pauseForVideo, s0.breakPresentation.showsClock,
            s0.soundEnabled, s0.breakSounds.playsEnd, s0.wellnessPresentation.followsPointer, !s0.longBreakEnabled,
            !s0.launchAtLogin, !s0.postureReminderEnabled, !s0.blinkReminderEnabled, !s0.recordScreenTime,
            !s0.breakSounds.playsStart, b.appearance == "system", b.breakTheme == "blur",
            b.breakMessage == "Look into the distance",
            b.excludedBundleIDs == ["com.apple.Keynote", "com.apple.Terminal"],
            mkS(true) { $0.breakMessage = String(repeating: "🌿", count: 200) }.breakMessage.count == 160,
            sCW.customWellnessReminders.count == 1, r0C.intervalMinutes == 1, r0C.message == "Drink water.",
            r0C.icon == "leaf", r0C.id == cw.id, r0C.showsOnScreen, rem0 == 60,
            eng.settings.breakIntervalMinutes == 180, try rtV(ks).globalShortcuts == ["takeBreak": sc1],
            sc1.label == "⌃A", lr.date == r0, lr.durationSeconds == 0, lr.kind == .short, !lr.completed,
            lr.source == nil, lr.title == nil, s[0].breakIntervalMinutes == 10, s[0].breakDurationSeconds == 5,
            s[0].breakTheme == "blur", s[0].breakImagePath == nil, s[0].breakImageName == nil,
            s[0].breakImageBlurRadius == 0, p0.display == "all", p0.showsClock, !p0.holdUntilEnded, bs0.pair == .glass,
            !bs0.playsStart, bs0.playsEnd, s[0].longBreakEnabled, s[0].pauseForMeetings, s[0].pauseForVideo,
            w0.followsPointer, w0.blink.position == .topRight, w0.blink.size == .large, a1.pauseForCalendar,
            !a1.pauseForGames, !a1.videoFrontmostOnly, !a1.keepWellnessReminders, a1.resumeDelaySeconds == 300,
            a1.selectedCalendarIDs == [], a1.fullscreenOnlyBundleIDs == ["org.example.Game"],
            s[2].breakTheme == "blurImage", s[2].breakImageBlurRadius == 0, s[2].breakImageName == "Mountain.jpg",
            s[2].breakImagePath == "/Users/example/Library/Application Support/Wink/BreakImage.jpg",
            p3.display == "all", p3.showsClock, p3.showsTitle, p3.longBreakMessage == "Stand up and stretch",
            bs3.pair == .glass, bs3.volume == 1, bs3.playsEnd, s[4].breakMessage == "Breathe.",
            s[4].breakPresentation.longBreakMessage == "Stretch.", s[5].breakMessage == "Rest your eyes.",
            s[5].breakPresentation.longBreakMessage == "Take a walk.", s[6].breakMessage == AS().breakMessage,
            s[6].breakPresentation.longBreakMessage == BreakPresentationSettings().longBreakMessage,
            s[7].breakIntervalMinutes == 35, s[7].breakMessage == "Look across the room",
            s[7].plannedBreaks.map(\.id) == [pid], s[7].customWellnessReminders.map(\.message) == ["Hydrate"],
            s[7].globalShortcuts == ["takeBreak": sc1], s[7].excludedBundleIDs == ["com.apple.Keynote"],
            s[8].breakIntervalMinutes == 20, s[8].plannedBreaks.map(\.id) == [pid],
            s[8].plannedBreaks.first?.days == [.monday, .wednesday], s[8].customWellnessReminders.map(\.id) == [rid],
            a8.requiresFocusToRun, a8.selectedCalendarIDs == nil, a8.resumeDelaySeconds == 0,
            s[8].globalShortcuts == ["takeBreak": sc2], s[8].excludedBundleIDs == ["com.example.App"],
            s[8].breakImagePath == nil, s[8].breakImageBlurRadius == 0, p8.showsClock, p8.strictLockoutEnabled,
            bs8.pair == .soft, bs8.volume == 0.5, w8.followsPointer, w8.postureTone == .ping, w8.volume == 1,
            s[9].globalShortcuts == ["takeBreak": sc2], s[10].adaptivePause.selectedCalendarIDs == ["cal-a", "cal-b"],
            s[10].adaptivePause.fullscreenOnlyBundleIDs == ["com.apple.Keynote"], s[11].breakTheme == "blur",
            BE.headsUpSeconds == 5, !String(decoding: try enc(s[11]), as: UTF8.self).contains("headsUpSeconds"),
            biS.breakTheme == "blurImage", biS.breakImageBlurRadius == 47.5, s[12].breakTheme == "blurImage",
            s[12].breakImageBlurRadius == 0)
        for v in [f, s[1], s[2], s[11], biS] { try rt(v) }
        for v in try ["grove", "ocean", "dusk", "unknown"].map({ try ds(#"{"breakTheme":"\#($0)"}"#) }) {
            ok(v.breakTheme == "blur", v.breakImagePath == nil, v.breakImageName == nil)
        }
        for (i, v) in ["cover", "split", "notification", "hidden", "progress", "countdown", "unknown"].enumerated() {
            let sfx =
                i > 2
                ? #","showsClock":false,"showsTitle":false,"holdUntilEnded":true,"strictLockoutEnabled":true"#
                : #","timer":"progress""#
            let bp = try ds(
                #"{"breakPresentation":{"\#(i > 2 ? "timer" : "style")":"\#(v)","display":"active"\#(sfx)}}"#
            ).breakPresentation
            let o = try JSONSerialization.jsonObject(with: enc(bp)) as? [String: Any]
            let bK = { o?[$0] as? B }
            ok(
                bp.display == "active", o?["display"] as? String == "active", o?["timer"] == nil,
                i > 2 ? !bp.showsClock : o?["style"] == nil, i > 2 ? !bp.showsTitle : nil,
                i > 2 ? bp.holdUntilEnded : nil, i > 2 ? bp.strictLockoutEnabled : nil,
                i > 2 ? bK("showsClock") == false : nil, i > 2 ? bK("showsTitle") == false : nil,
                i > 2 ? bK("holdUntilEnded") == true : nil, i > 2 ? bK("strictLockoutEnabled") == true : nil)
        }
        let h: [LossyArray<BreakRecord>] = try [
            #"[{"date":10,"durationSeconds":20,"kind":"short","completed":true},{"bad":true}]"#,
            #"[null,{"date":25,"durationSeconds":30,"kind":"short","completed":true},{"date":"bad"},{"completed":true}]"#,
        ].map(dec)
        let aps: [AdaptivePausePreferences] = try [
            #"{"selectedCalendarIDs":[]}"#, #"{"selectedCalendarIDs":null}"#, #"{"selectedCalendarIDs":"corrupt"}"#,
        ].map(dec)
        XCTAssertThrowsError(try dec(#"{"keyCode":"corrupt","modifiers":1,"keyName":"S"}"#) as ShortcutBinding)
        let (d0, dl, now) = (u(100), u(120), u(500))
        let snap = BWS(status: .resting, deadline: dl)
        try rt(snap)
        for st in [BWS.Status.waiting, .completed, .paused, .stopped, .unavailable] {
            let v = BWS(status: st, deadline: ad(now, 60))
            let dv: BWS = try dec(#"{"status":"\#(st.rawValue)","deadline":1000}"#)
            ok(
                !st.showsCountdown, v.deadline == nil, v.display(at: now).status == st,
                v.display(at: now).deadline == nil, dv.status == st, dv.deadline == nil)
        }
        for st in [BWS.Status.focusing, .preparing, .resting] {
            let (m, a) = (BWS(status: st), BWS(status: st, deadline: ad(now, 0.5)))
            ok(
                st.showsCountdown, m.display(at: now).status == .unavailable, m.display(at: now).deadline == nil,
                a.display(at: now).status == st, a.display(at: ad(now, 0.5)).status == .unavailable,
                a.display(at: ad(now, 0.5)).deadline == nil)
        }
        let b0 = try ds("{}")
        let doms =
            " EXAMPLE.COM. |example.com|sub.example.com|https://example.com|example.com/private|a..b|-a.b|example.com:123|example.com?query|a@b.com|*.example.com"
        let loaded = try rtV(
            mod(b0) {
                ($0.browser.blocksDomains, $0.browser.blockedDomains) = (
                    true, doms.split(separator: "|").map(String.init)
                )
            })
        let maxL = String(repeating: "a", count: 63) + ".example"
        for (inp, exp): (String, String?) in [
            ("localhost", nil), ("intranet", nil), ("münich.example", nil), ("192.168.1.1", "192.168.1.1"),
            ("DOCS.Example.Org.", "docs.example.org"), ("-bad.example", nil), ("bad-.example", nil),
            (maxL, maxL), (String(repeating: "a", count: 64) + ".example", nil),
        ] { ok(BrowserDomain.normalize(inp) == exp) }
        let pB: BrowserPreferences = try dec(#"{"blockedDomains":[" EXAMPLE.org. ","invalid"]}"#)
        var logB = STL()
        rec(&logB, ad(mid, -1), ad(mid, 2), nil, nil, "example.com")
        rec(&logB, ad(mid, 2), ad(mid, 3), nil, nil, "example.com/path")
        let saved = try enc(logB)
        let dL = try JSONDecoder().decode(STL.self, from: saved)
        var (ws, wk, dstWS) = (WorkSchedule(), WorkSchedule(), WorkSchedule())
        (ws.isEnabled, ws.days, ws.sharedHours) = (true, [.monday], wh(1320, 120))
        chkWS(ws, utc, (7, 21, 59, false), (7, 22, 0, true), (8, 1, 59, true), (8, 2, 0, false))
        (ws.usesIndividualHours, ws.dailyHours[.tuesday], ws.days) = (true, wh(540, 1020), [.monday, .tuesday])
        chkWS(ws, utc, (8, 9, 0, true), (8, 17, 0, false), (8, 22, 0, false))
        ws.isEnabled = false
        (wk.isEnabled, wk.days, wk.sharedHours) = (true, [.sunday], wh(1320, 360))
        chkWS(
            wk, utc, (6, 21, 59, false), (6, 22, 0, true), (7, 0, 0, true), (7, 5, 59, true), (7, 6, 0, false),
            (7, 22, 0, false))
        (wk.usesIndividualHours, wk.dailyHours[.sunday], wk.dailyHours[.monday]) = (true, wh(1380, 300), wh(540, 1020))
        chkWS(wk, utc, (6, 22, 30, false), (6, 23, 0, true), (7, 4, 59, true), (7, 5, 0, false), (7, 10, 0, false))
        (wk.days, wk.dailyHours[.saturday]) = ([.saturday], wh(1260, 180))
        chkWS(wk, utc, (6, 2, 59, true), (6, 3, 0, false))
        let lunch = plan("Lunch", 720, 15, [.monday, .tuesday])
        let dis = mod(lunch) { ($0.id, $0.startMinute, $0.isEnabled) = (UUID(), 60, false) }
        let (monL, tueL, pls) = (uD(12, 7, 12), uD(12, 8, 12), [lunch, dis])
        let nxt = np(pls, uD(12, 7), 36, utc, [lunch.id: monL])
        let (fp, pre, gap) = (plan("", 90), plan("Pre-gap", 90), plan("Gap", 150))
        let (post, aftF) = (plan("Post-gap", 180), plan("After fall-back", 135))
        let (o1, f1) = try (un([plan("", 150)], nD(3, 8), 12, ny), un([fp], nD(11, 1), 12, ny))
        let o2 = try un([plan("", 30)], hav.startOfDay(for: d26(3, 8, 12, 0, hav)), 12, hav)
        let (fs, ff) = try (un([post, pre], nD(3, 8, 1), 6, ny), un([aftF, pre], nD(11, 1, 0, 30), 6, ny))
        let ss = try un([post, pre], nD(3, 8, 1), 6, ny, [fs.plan.id: fs.date])
        let nf = try un([aftF, pre], ad(ff.date, 60), 5, ny, [pre.id: ff.date])
        (dstWS.isEnabled, dstWS.days, dstWS.sharedHours) = (true, [.sunday], wh(0, 360))
        let dss: [WorkSchedule] = try [
            #"{"isEnabled":true,"days":[2,99,6],"sharedHours":{"startMinute":-10,"endMinute":2000}}"#,
            #"{"isEnabled":true,"usesIndividualHours":"wrong","days":[1,null,"bad",99,7],"sharedHours":{"startMinute":null,"endMinute":"bad"},"dailyHours":[1,{"startMinute":1320,"endMinute":300},99,{"startMinute":60,"endMinute":120},2,null,3,"corrupt",7,{"startMinute":480,"endMinute":1020}]}"#,
            #"{"isEnabled":true,"dailyHours":"corrupt"}"#,
        ].map(dec)
        let dps: [PB] = try [
            #"{"title":"  Lunch  ","startMinute":2000,"durationMinutes":0,"days":[1,99]}"#,
            #"{"id":"not-uuid","title":null,"startMinute":"bad","durationMinutes":null,"days":[2,null,"bad",6],"isEnabled":"nope"}"#,
        ].map(dec)
        let (nID, d14, d15, d16) = ("org.example.Notes", uD(6, 14), uD(6, 15), uD(6, 16))
        var logs: [STL] = try [
            #"{"days":[0,{"hours":[0,120,3600,180],"applications":{"org.example.Notes":{"id":"org.example.Notes","name":"Notes","seconds":200}},"websiteSeconds":{"example.com":100},"longestStretch":240}]}"#,
            #"{"days":[0,{"total":-50,"applications":{"org.example.Good":{"id":"org.example.Good","name":"Good","seconds":120},"org.example.Negative":{"id":"org.example.Negative","name":"Neg","seconds":-15},"org.example.Bad":"invalid"},"websiteSeconds":{"example.com":45,"negative.example":-5,"bad.example":"oops"}}]}"#,
            #"{"days":[0,{"total":120,"applications":{"org.example.Good":{"id":"org.example.Good","name":"Good","seconds":60},"org.example.Null":null,"org.example.BadSec":{"id":"org.example.BadSec","seconds":"bad"}},"websiteSeconds":{"ok.example":30,"null.example":null,"bad.example":"oops"}},86400,null,"bad-date",{"total":99},172800,"corrupt",259200,{"hours":[0,120,3600,null,"bad-date",60,7200,"bad-val"]}]}"#,
            #"{"days":[\#(I(d14.timeIntervalSinceReferenceDate)),{"total":100,"applications":{}},\#(I(d26(6, 15, 0, 0, t9).timeIntervalSinceReferenceDate)),{"total":200,"websiteSeconds":{"one.example":60},"applications":{"a":{"id":"a","name":"App A","seconds":120},"b":{"id":"b","name":"App B","seconds":80}}},\#(I(d26(6, 15, 0, 0, n5).timeIntervalSinceReferenceDate)),{"total":300,"websiteSeconds":{"one.example":40,"two.example":50},"applications":{"a":{"id":"a","name":"App A New","seconds":180},"c":{"id":"c","name":"App C","seconds":120}}}]}"#,
        ].map(dec)
        var (l1, l2, tzL, dstL) = (STL(), STL(), STL(), STL())
        rec(&l1, ad(mid, -2), ad(mid, 3), nil, (nID, "Notes"))
        rec(&logs[0], r0, ad(r0, 60))
        rec(&l2, ad(d15, -300), ad(d16, 300), nil, ("org.example.Editor", "Editor"), "Example.COM.")
        rec(&l2, ad(d16, 100), d16)
        let zones = [cal(-8), t9, utc, cal(14), cal(-12)]
        let laM = d26(6, 16, 0, 0, zones[0])
        rec(&tzL, ad(laM, -1800), ad(laM, 1800), zones[0], (nID, "Notes"), "example.com")
        rec(&tzL, d26(6, 18, 0, 30, zones[3]), d26(6, 18, 0, 40, zones[3]), zones[3])
        rec(&tzL, d26(6, 20, 0, 30, zones[4]), ad(d26(6, 20, 0, 30, zones[4]), 450), zones[4])
        rec(&dstL, nD(3, 8), ad(nD(3, 9), 120), ny)
        rec(&dstL, nD(11, 1), nD(11, 2), ny)
        let (d1, ld, legEnc) = (try rtV(l1), ud(logs[0], r0), try enc(logs[0]))
        let (neg, cf, tzD, dstD) = (ud(logs[1], r0), ud(logs[2], r0), try rtV(tzL), try rtV(dstL))
        let (na, ca) = (neg.applications, cf.applications)
        ok(
            !b0.browser.tracksDomains, !b0.browser.blocksDomains, h[0].elements.map(\.durationSeconds) == [20],
            h[0].elements.first?.completed == true, h[1].elements.map(\.durationSeconds) == [30],
            aps[0].selectedCalendarIDs == [], aps[1].selectedCalendarIDs == nil, aps[2].selectedCalendarIDs == nil,
            snap.display(at: d0) == snap, snap.display(at: dl).status == .unavailable,
            snap.display(at: dl).deadline == nil, BWS(status: .paused).display(at: dl).status == .paused,
            BrowserDomain.list((1...260).map { "site\($0).example.com" }).count == 250, loaded.browser.blocksDomains,
            loaded.browser.blockedDomains == ["example.com", "sub.example.com"], !pB.tracksDomains, !pB.blocksDomains,
            pB.blockedDomains == ["example.org"], !s[13].browser.tracksDomains, s[13].browser.blocksDomains,
            s[13].browser.blockedDomains == ["example.org", "sub.example.com"],
            ud(dL, ad(mid, -1)).websites == ["example.com": 1], ud(dL, mid).websites == ["example.com": 2],
            ut(dL, mid) == 3, !String(decoding: saved, as: UTF8.self).contains("/path"),
            ws.allowsBreaks(at: uD(12, 8, 22), calendar: utc),
            BreakPlanner.next(in: pls, from: uD(12, 7), through: tueL, calendar: utc)?.date == monL, nxt?.date == tueL,
            nxt?.plan.title == "Lunch", np(pls, uD(12, 9), 119, utc) == nil, dhm(o1.date, ny) == [8, 3, 30],
            dhm(o2.date, hav) == [8, 1, 30], f1.date == nD(11, 1, 1, 30),
            np([fp], ad(f1.date, 60), 10, ny, [fp.id: f1.date]) == nil, fs.plan.id == pre.id, ss.plan.id == post.id,
            abs(ss.date.timeIntervalSince(fs.date) - 1800) <= 0.001, np([gap], nD(3, 8, 3, 31), 6, ny) == nil,
            ff.plan.id == pre.id, nf.plan.id == aftF.id, dhm(nf.date, ny) == [1, 2, 15],
            dstWS.allowsBreaks(at: ff.date, calendar: ny), dstWS.allowsBreaks(at: ad(ff.date, 3600), calendar: ny),
            dss[0].isEnabled, dss[0].days == [.monday, .friday], dss[0].sharedHours == wh(0, 1439), dss[1].isEnabled,
            !dss[1].usesIndividualHours, dss[1].days == [.sunday, .saturday], dss[1].sharedHours == WorkHours(),
            dss[2].dailyHours.isEmpty, dss[1].dailyHours == [.sunday: wh(1320, 300), .saturday: wh(480, 1020)],
            dps[0].isEnabled, dps[0].days == [.sunday], dps[0].title == "Lunch", dps[0].startMinute == 1439,
            dps[0].durationMinutes == 1, dps[1].isEnabled, dps[1].days == [.monday, .friday], dps[1].title == "",
            dps[1].startMinute == 720, dps[1].durationMinutes == 15, ut(d1, ad(mid, -1)) == 2, ut(d1, mid) == 3,
            ud(d1, mid).applications[nID]?.seconds == 3, l1.prune(before: mid, calendar: utc), ut(l1, ad(mid, -1)) == 0,
            ld.total == 360, ld.applications[nID]?.seconds == 200, ld.websites["example.com"] == 100,
            ut(try JSONDecoder().decode(STL.self, from: legEnc), r0) == 360,
            !String(decoding: legEnc, as: UTF8.self).contains("hours"), neg.total == 0,
            na["org.example.Good"]?.seconds == 120, na["org.example.Bad"] == nil,
            na["org.example.Negative"]?.seconds == 0, neg.websites == ["example.com": 45, "negative.example": 0],
            ut(l2, d14) == 300, ut(l2, d15) == 86_400, ut(l2, d16) == 300,
            ud(l2, d15).websites["example.com"] == 86_400, l2.prune(before: d15, calendar: utc),
            !l2.prune(before: d15, calendar: utc), ut(l2, d14) == 0, ut(l2, d15) == 86_400, ut(l2, d16) == 300,
            cf.total == 120, ca["org.example.Good"]?.seconds == 60, ca["org.example.Null"] == nil,
            ca["org.example.BadSec"]?.seconds == 0, cf.websites == ["ok.example": 30], ut(logs[2], ad(r0, 86_400)) == 0,
            ut(logs[2], Date(timeIntervalSinceReferenceDate: 259_200)) == 120,
            day(dstD, d26(3, 8, 12, 0, tok), tok).total == 82_800, day(dstD, d26(3, 9, 12, 0, tok), tok).total == 120,
            ut(dstD, uD(11, 1, 12)) == 90_000)
        for z in zones {
            let d = { day(tzD, d26(6, $0, 12, 0, z), z) }
            ok(
                d(15).total == 1800, d(16).total == 1800, d(17).total == 0, d(18).total == 600, d(20).total == 450,
                d(21).total == 0, d(16).applications[nID]?.seconds == 1800, d(16).websites["example.com"] == 1800)
        }
        for z in [zones[4], ny, utc, tok, zones[3]] {
            let (td, sh) = (d26(6, 15, 12, 0, z), { z.date(byAdding: .day, value: $0, to: $1)! })
            let (ret, exp, cut) = (sh(-89, td), sh(-90, td), sh(-89, z.startOfDay(for: td)))
            var l = mod(STL()) { for (d, s) in [(exp, 100.0), (ret, 200), (td, 300)] { rec(&$0, d, ad(d, s), z) } }
            ok(
                l.prune(before: cut, calendar: z), !l.prune(before: cut, calendar: z), day(l, exp, z).total == 0,
                day(l, ret, z).total == 200, day(l, td, z).total == 300)
        }
        for (l, z) in try [logs[3], rtV(logs[3])].flatMap({ l in [t9, n5, utc].map { (l, $0) } }) {
            let (j14, j15) = (day(l, d26(6, 14, 12, 0, z), z), day(l, d26(6, 15, 12, 0, z), z))
            ok(
                j14.total == 100, j15.total == 500, j15.applications["a"]?.seconds == 300,
                j15.applications["a"]?.name == "App A New", j15.applications["b"]?.seconds == 80,
                j15.applications["c"]?.seconds == 120, j15.websites == ["one.example": 100, "two.example": 50])
        }
    }
    func testBreakEngine() {
        let (oc, lu, l0, pl, pl19) = (pbo("Lunch", 100, 2), pbo("Lunch", 45), pbo("Lunch", 0), pbo("", 70), pbo("", 19))
        let (d3, rd, fr) = (3.0 * 86_400, 15.0 + 3 * 86_400, u(1_765_800_000.3))
        let off5: M = { ($0.breakPresentation.strictLockoutEnabled, $0.breakDurationSeconds) = (false, 5) }
        go(
            mk(), nw(h: true), ck(u: 60), tk(5), ck(u: 60), pa(10), ck { $0.countdownDeadline == nil }, rs(20),
            ck(u: 70), st(30), ck(u: 50), tk(50), ck(h: true) { $0.countdownDeadline == nil }, nw(),
            ck(.focusing, r: 60, k: .short, p: 0), tk(54), tk(55, hu), ck(.preparing), tk(59), tk(60, bs),
            ck(.resting, r: 20, p: 0), nw(), tk(58.5, hu), ck(.preparing, r: 5), tk(63.4), tk(63.5, bs), nw(),
            tk(4000, hu), ck(r: 5), tk(4005, bs), ck(r: 20), fn(9000, 20, true, at: 9000), ck(r: 60, d: 1), tk(9000),
            nw(), tk(1.2), ck(r: 59, p: 0.02), tk(42.8), ck(r: 18, p: 42.8 / 60), tk(-100), ck(r: 60, p: 0), nw(),
            st(0), fn(20), { ok($0.startCustomBreak(durationSeconds: 16, message: " Walk ", now: t(25)) == bs) },
            ck(r: 16) { $0.currentBreakMessage == "Walk" }, ed(26) { $0.breakDurationSeconds = 90 }, ck(r: 15),
            fn(41, 16, true, r: .custom, m: "Walk"), ck(k: .short), { _ = $0.startNextBreak(now: t(42)) }, fn(132),
            ck(k: .long), nw(), tk(60, f: true), ck(.focusing), { ok($0.preparePlannedBreak(oc, now: t(102)) == hu) },
            ck(r: 5), tk(106), tk(107, a: false), tk(111, bs), ck(r: 120), fn(231, 120, r: .planned, m: "Lunch"),
            ck { $0.plannedBreak == nil }, nw(), st(0), fn(20), ck(k: .short), st(21), fn(41), ck(k: .long), tk(96, hu),
            tk(101, bl), ck(r: 60), fn(161, 60, nil, .long), ck(d: 3, k: .short), nw(), st(0),
            { fin($0.skipBreak(now: t(7)), 7, false) }, st(10), { fin($0.snooze(minutes: 5, now: t(18)), 8, false) },
            ck(r: 300, d: 0, k: .short), nw(), ed(0) { $0.longBreakEnabled = false }, st(0), fn(20), st(30), fn(50),
            st(60), fn(80), ck(d: 3, k: .short), nw(), st(0), { $0.restartCycle(now: t(1)) }, ck(.resting), fn(20),
            st(21), fn(41), ck(k: .long), pa(42), { $0.restartCycle(now: t(43)) }, ck(.paused), rs(44),
            { $0.restartCycle(now: t(50)) }, ck(r: 60, k: .short), nw(),
            { ok($0.snooze(seconds: 300, now: t(10), upcomingPlan: lu) == []) }, ck(u: 345) { $0.plannedBreak == lu },
            tk(45), { ok($0.snooze(seconds: 60, now: t(50), upcomingPlan: lu) == []) }, ck(u: 405), tk(400, hu),
            { ok($0.snooze(seconds: 60, now: t(402)) == []) }, tk(460, hu), tk(465, bs),
            ck(r: 900, d: 0) { $0.currentBreakMessage == "Lunch" }, nw(), { _ = $0.startPlannedBreak(l0, now: t0) },
            { fin($0.snooze(minutes: 5, now: t(10)), 10, false, nil, .planned) },
            { ok($0.nextBreakDurationSeconds == 900, $0.plannedBreak == l0) }, tk(305, hu), tk(310, a: false),
            tk(315, bs), ck(r: 900), fn(1215, nil, true, r: .planned, m: "Lunch"),
            { ok($0.nextBreakDurationSeconds == 20, $0.plannedBreak == nil, $0.snoozedDurationSeconds == nil) }, nw(),
            { _ = $0.startCustomBreak(durationSeconds: 75, message: "Stretch", now: t0) }, sn(1, 10),
            ck { $0.nextBreakDurationSeconds == 75 }, { ok($0.startNextBreak(now: t(20)) == bs) },
            ck(r: 75) { $0.currentBreakMessage == "Stretch" }, fn(95, r: .custom), st(100, .long), sn(1, 110),
            ed(115) { $0.longBreakDurationMinutes = 10 }, ck(k: .long) { $0.nextBreakDurationSeconds == 60 },
            tk(165, hu), tk(170, bl), ck(r: 60), sk(171), ck(k: .short) { $0.snoozedDurationSeconds == nil }, nw(),
            sk(35, []), ck(r: 60), sn(5, 40, []), ck(r: 355, d: 0), nw(), sn(.max, 0), ck(r: 10_860), sn(.min, 0),
            ck(r: 10_920), nw(d: true), tk(60), ck(r: 1140), sn(5, 60, []), ck(r: 1440, p: 60.0 / 1500), tk(1495, hu),
            tk(1500, bs), nw(), pa(10, "Meeting"), sn(5, 100, []), ck(.paused, r: 350) { $0.pauseReason == "Meeting" },
            rs(200), ck(r: 350), tk(545, hu), tk(550, bs), nw(), tk(55, hu), sn(5, 55, []), ck(.focusing, r: 305),
            tk(354), tk(355, hu), tk(360, bs), nw(), st(0), pa(7),
            { fin($0.snooze(minutes: 5, now: t(100)), 7, false) },
            ck(.focusing, r: 300, d: 0) { $0.pauseReason == nil }, tk(395, hu), tk(400, bs), nw(h: true), st(0), tk(19),
            ck(r: 1), sn(5, 20, []), ck(d: 0, h: true), { fin($0.endHeldBreak(now: t(80)), 20, true) },
            { ok($0.endHeldBreak(now: t(81)) == []) }, ck(d: 1), nw(), pa(15, "Idle", []), ck(.paused, r: 45), tk(300),
            pa(350, "Meeting"), ck(r: 45) { $0.pauseReason == "Meeting" }, rs(400),
            ck(.focusing) { $0.pauseReason == nil }, tk(410), ck(r: 35), nw(), tk(55, hu), pa(57), rs(100, []),
            ck(.preparing, r: 3), tk(103, bs), nw(), pa(10, u: 100), tk(99), ck(.paused), tk(110), ck(.focusing, r: 40),
            tk(145, hu), tk(150, bs), nw(), pa(10, u: 100), pa(50, "Sleeping"), tk(1000), ck(.paused, r: 50), nw(),
            st(0), pa(5), rs(500), { fin($0.skipBreak(now: t(503)), 8, false) }, ck(d: 0), nw(), st(0), pa(5, u: 100),
            fn(120, 20, true), ck(.focusing, r: 60), nw(), st(0), pa(6),
            { fin($0.resume(now: t(100), reset: true), 6, false) }, ck(.focusing, r: 60, d: 0), nw(), st(0, .short, bs),
            st(5, .short, []), ck(r: 15), pa(8), st(100, .short, []), ck(.resting, r: 12), nw(), tk(15), ck(r: 45),
            pa(15, "Away", u: rd), tk(15 + 86_400), tk(15 + 2 * 86_400), tk(rd - 1), ck(.paused, r: 45),
            tk(rd + 10, a: false), ck(.focusing, r: 35), st(rd + 10), tk(rd + 15), ck(r: 15),
            pa(rd + 15, "Multi-day", u: rd + 15 + d3), tk(rd + 15 + d3 - 5), ck(.paused),
            fn(rd + 15 + d3 + 15, 20, true), nw(), bi(30, 2), ck(r: 90, p: 0.25), bi(65, 1), ck(r: 0), tk(65, hu),
            tk(70, bs), nw(), sn(5, 0), ed(30) { $0.breakTheme = "blurImage" }, ck(r: 330), nw(), tk(55, hu), bi(55, 2),
            ck(.focusing, r: 65), tk(115, hu), tk(120, bs), nw(), tk(55, hu), pa(55), bi(100, 2), ck(.paused, r: 65),
            rs(200, []), ck(.focusing), tk(260, hu), nw(), tk(55, hu), ed(57) { $0.breakTheme = "blur" },
            ck(.preparing, r: 3), tk(60, bs), nw(), st(0), pa(5), ed(100) { $0.breakDurationSeconds = 30 }, ck(r: 25),
            rs(200), tk(210), ck(r: 15), nw(), tk(20), ck(r: 40), sn(1, 20), ck(r: 100), bi(20, 2), ck(r: 160),
            bi(20, 1), ck(r: 100), nw(), tk(55, hu), tk(57, f: true), ck(.focusing), tk(180, f: true), ck(.focusing),
            tk(181, hu), ck(r: 5), nw(), { $0.restartWarning(now: t(10)) }, ck(u: 60), tk(55, hu), tk(63, a: false),
            { $0.restartWarning(now: t(65)) }, ck(r: 5), tk(69.9), tk(70, bs), ck(d: 0), nw(), tk(55, hu, a: false),
            tk(60, a: false), ck(.preparing, r: 0, p: 1), tk(3600, a: false), ck(.preparing, r: 0, d: 0), tk(3605, bs),
            ck(r: 20, p: 0), fn(3625, 20, true, a: false), nw(), tk(55, hu, a: false), tk(57), ck(r: 3), tk(60, bs),
            nw(), tk(55, hu, a: false), tk(60, a: false), st(61, .long, bl), ck(.resting, r: 60), nw(), tk(55, hu),
            tk(60, a: false), pa(61, "Meeting"), rs(100, a: false, []), ck(.preparing, r: 0), tk(105, bs), nw(),
            tk(55, hu), tk(60, a: false), pa(61, u: 100), tk(120, a: false), ck(.preparing, r: 0), tk(125, bs),
            ck(r: 20), nw(), pa(50, u: 100), tk(300, hu, a: false), ck(r: 5), tk(305, a: false), ck(.preparing),
            tk(310, bs), nw(), tk(55, hu), tk(60, a: false), sn(5, 600, []), ck(.focusing, r: 300, d: 0), tk(895, hu),
            tk(900, bs), nw(), tk(55, hu), tk(60, a: false), sk(600, []), ck(.focusing, r: 60, d: 0), tk(655, hu), nw(),
            tk(55, hu), tk(60, a: false), pa(61), rs(600, r: true, a: false, []), ck(.focusing, r: 60, d: 0), nw(),
            tk(55, hu), tk(60, a: false), ed(600) { $0.breakTheme = "blur" }, ck(.preparing, r: 0), tk(600, a: false),
            bi(601, 2), ck(.focusing, r: 60), tk(656, hu), tk(661, a: false), tk(666, bs), nw(true), ck(s: false),
            tk(55, hu), ck(s: false), tk(60, bs), ck(s: true), pa(61, "System sleep", u: 100, []), sk(62, []),
            { ok($0.snooze(seconds: 60, now: t(63)) == []) }, rs(64, r: true, []), st(65, .long, []),
            { ok($0.startNextBreak(now: t(66)) == []) },
            { ok($0.startCustomBreak(durationSeconds: 5, message: nil, now: t(67)) == []) },
            { ok($0.preparePlannedBreak(pl, now: t(68)) == []) }, { ok($0.startPlannedBreak(pl, now: t(69)) == []) },
            { $0.restartCycle(now: t(70)) }, { ok($0.endHeldBreak(now: t(71)) == []) }, ck(.resting, s: true, u: 80),
            { ok($0.pauseReason == nil, $0.plannedBreak == nil) }, tk(79), ck(r: 1), fn(80, 20, true, .short),
            ck(.focusing, d: 1, s: false), tk(81), nw(true), st(0), ed(10, off5),
            ed(10) { $0.breakPresentation.holdUntilEnded = true }, ck(r: 10, s: true, u: 20), fn(20, 20, true),
            ck(s: false, h: false), st(21), ck(r: 5, s: false), tk(26), ck(h: true), nw(true, h: true), st(0, .long),
            pa(15, "System sleep", []), ck(u: 60), fn(3600, 60, true, .long, at: 3600, a: false),
            ck(.focusing, r: 60, s: false), nw(), st(0), ed(5) { $0.breakPresentation.strictLockoutEnabled = true },
            ck(s: false), { fin($0.skipBreak(now: t(5)), nil, false) },
            { ok($0.startCustomBreak(durationSeconds: 12, message: nil, now: t(6)) == bs) }, ck(s: true),
            fn(18, r: .custom), ck(s: false), { ok($0.startPlannedBreak(pl19, now: t(19)) == bs) },
            ck(s: true) { $0.currentBreakSource == .planned }, nw(true), pa(10, "Screen locked"), ck(s: false),
            rs(20, []), ck(.focusing), st(20, .short, bs), ck(s: true, u: 40), pa(25, "System sleep", []),
            pa(26, "Screen locked", []), pa(27, "Recording or sharing screen", []), ed(28, off5), tk(30),
            ck(r: 10, s: true) { $0.pauseReason == nil }, fn(300, 20, true, a: false), ck(s: false),
            pa(300, "Recording or sharing screen", []), ck(.paused) { $0.pauseReason == "Recording or sharing screen" },
            nw(true), st(0), ck(u: 20), tk(1, el: 1.005), ck(r: 19, u: 20), tk(10, el: 10), ck(r: 10, p: 0.5),
            tk(-3590, el: 10), ck(r: 10, s: true, u: -3580, p: 0.5), ed(-3590, off5),
            ck(r: 10, s: true, u: -3580, p: 0.5), tk(-3589), ck(r: 9, u: -3580), fn(-3650, 20, true, at: -3650, el: 20),
            ck(.focusing, r: 60, d: 1, s: false, u: -3590), tk(-3649), ck(r: 59), nw(true), st(0), tk(10), tk(-3590),
            ck(r: 10, u: -3580), fn(-3580, 20, true, at: -3580), nw(), st(0), tk(10), tk(-100), ck(r: 20, u: 20, p: 0),
            nw(true), st(0), tk(3601, el: 1), ck(.resting, r: 19, s: true, u: 3620, p: 0.05),
            { $0.updateSettings(mod($0.settings, off5), now: t(4201), strictElapsed: 1) },
            ck(r: 19, s: true, u: 4220, p: 0.05), tk(4220.125, el: 19.75), ck(r: 1, s: true, u: 4220.375),
            fn(4220.375, 20, true, at: 4220.375, el: 20), ck(.focusing, d: 1, s: false, u: 4280.375), tk(4221.375),
            nw(true), st(0), ed(3601) { $0.breakDurationSeconds = 5 }, tk(3601, el: 1),
            ck(.resting, r: 19, s: true, u: 3620, p: 0.05), fn(3620, 20, true, at: 3620, el: 20))
        let bw = go(mk { $0.breakIntervalMinutes = 2 }, tk(115, hu), ck(.preparing))
        let sa = go(bw, bi(116, 1), ck(.preparing, r: 4))
        go(sa, bi(117, 3), ck(.focusing, r: 63), tk(175, hu), tk(180, bs))
        go(sa, tk(119), ck(r: 1), tk(120, bs))
        go(
            bw, pa(116), bi(130, 1), ck(.paused, r: 4), rs(200, []), ck(.preparing, r: 4), tk(203), ck(r: 1),
            tk(204, bs))
        let bS = mk { $0.longBreakDurationMinutes = 2 }.settings
        for (k, l, og) in [(BK.short, 15, 20), (.long, 90, 120)] {
            let (e, o, d) = (D(l), D(og), og - l)
            let sh = mod(bS) { if k == .short { $0.breakDurationSeconds = 5 } else { $0.longBreakDurationMinutes = 1 } }
            let sB = go(BE(settings: bS, now: t0), st(0, k))
            let a = go(sB, ed(e) { $0 = sh }, ck(r: 0))
            go(a, fn(e, l, true, k))
            go(a, { fin($0.skipBreak(now: t(e)), l, false, k) })
            go(a, ed(e) { $0 = bS }, ck(r: d), fn(o, og, true))
            let p = go(sB, pa(e), ed(e + 5) { $0 = sh }, ck(.paused, r: 0))
            go(p, { fin($0.resume(now: t(e + 15)), l, true, k) })
            go(p, ed(e + 10) { $0 = bS }, ck(r: d), rs(e + 15, []), ck(.resting, r: d), fn(o + 15, og, true, k))
        }
        go(BE(settings: bS, now: fr), { _ = $0.startBreak(now: fr) }, { fin($0.skipBreak(now: ad(fr, 5)), 5) })
    }
    func testWorkScheduleNextTransitionDate() {
        let (utc, ny) = (cal(), cal(0, "America/New_York"))
        func uD(_ mo: I, _ d: I, _ h: I = 0, _ m: I = 0) -> Date { d26(mo, d, h, m, utc) }
        func nD(_ mo: I, _ d: I, _ h: I = 0, _ m: I = 0) -> Date { d26(mo, d, h, m, ny) }
        var ws = WorkSchedule()
        ok(ws.nextTransitionDate(after: uD(12, 7, 10), calendar: utc) == nil)
        ws.isEnabled = true
        ws.days = []
        ok(ws.nextTransitionDate(after: uD(12, 7, 10), calendar: utc) == nil)
        ws.days = [.monday]
        ws.sharedHours = wh(540, 540)
        ok(ws.nextTransitionDate(after: uD(12, 7, 10), calendar: utc) == nil)
        // Mon–Fri 09:00–17:00 (2026-12-07 is Monday, 12-11 is Friday, 12-14 is next Monday)
        ws.days = [.monday, .tuesday, .wednesday, .thursday, .friday]
        ws.sharedHours = wh(540, 1020)
        ok(
            ws.nextTransitionDate(after: uD(12, 7, 8, 59), calendar: utc) == uD(12, 7, 9, 0),
            ws.nextTransitionDate(after: uD(12, 7, 9, 0), calendar: utc) == uD(12, 7, 17, 0),
            ws.nextTransitionDate(after: uD(12, 7, 12, 30), calendar: utc) == uD(12, 7, 17, 0),
            ws.nextTransitionDate(after: uD(12, 11, 17, 0), calendar: utc) == uD(12, 14, 9, 0),
            ws.nextTransitionDate(after: uD(12, 12, 15, 0), calendar: utc) == uD(12, 14, 9, 0))
        // Overnight wrap: Monday 22:00–02:00
        ws.days = [.monday]
        ws.sharedHours = wh(1320, 120)
        ok(
            ws.nextTransitionDate(after: uD(12, 7, 21, 59), calendar: utc) == uD(12, 7, 22, 0),
            ws.nextTransitionDate(after: uD(12, 7, 22, 0), calendar: utc) == uD(12, 8, 2, 0),
            ws.nextTransitionDate(after: uD(12, 8, 1, 59), calendar: utc) == uD(12, 8, 2, 0),
            ws.nextTransitionDate(after: uD(12, 8, 2, 0), calendar: utc) == uD(12, 14, 22, 0))
        // Contiguous individual hours across midnight: Sun 12:00–00:00 + Mon 00:00–12:00 (2026-12-06 is Sunday)
        var cw = WorkSchedule()
        (cw.isEnabled, cw.usesIndividualHours, cw.days) = (true, true, [.sunday, .monday])
        (cw.dailyHours[.sunday], cw.dailyHours[.monday]) = (wh(720, 0), wh(0, 720))
        ok(
            cw.nextTransitionDate(after: uD(12, 6, 11, 59), calendar: utc) == uD(12, 6, 12, 0),
            cw.nextTransitionDate(after: uD(12, 6, 12, 0), calendar: utc) == uD(12, 7, 12, 0),
            cw.nextTransitionDate(after: uD(12, 6, 23, 59), calendar: utc) == uD(12, 7, 12, 0),
            cw.nextTransitionDate(after: uD(12, 7, 0, 0), calendar: utc) == uD(12, 7, 12, 0))
        // DST Spring Forward: 2026-03-08 America/New_York (02:00–02:59 skipped; 01:59 EST -> 03:00 EDT)
        var sp = WorkSchedule()
        (sp.isEnabled, sp.days, sp.sharedHours) = (true, [.sunday, .monday], wh(150, 300))
        ok(
            sp.nextTransitionDate(after: nD(3, 8, 1, 59), calendar: ny) == nD(3, 8, 3, 0),
            sp.nextTransitionDate(after: nD(3, 8, 3, 0), calendar: ny) == nD(3, 8, 5, 0))
        sp.sharedHours = wh(150, 170)  // 02:30–02:50 entirely inside skipped hour -> jumps to Monday 02:30
        ok(sp.nextTransitionDate(after: nD(3, 8, 1, 59), calendar: ny) == nD(3, 9, 2, 30))
        sp.sharedHours = wh(0, 150)  // 00:00–02:30 closes at 03:00 EDT
        ok(sp.nextTransitionDate(after: nD(3, 8, 1, 59), calendar: ny) == nD(3, 8, 3, 0))
        // DST Fall Back: 2026-11-01 America/New_York (01:00–01:59 repeated: EDT then EST)
        var fb = WorkSchedule()
        (fb.isEnabled, fb.days, fb.sharedHours) = (true, [.sunday], wh(90, 300))
        let est1 = ad(nD(11, 1, 0, 0), 7200)  // 01:00 EST (2h after 00:00 EDT)
        let edt130 = ad(nD(11, 1, 0, 0), 5400)  // 01:30 EDT (first pass)
        let est130 = ad(est1, 1800)  // 01:30 EST (second pass)
        ok(
            fb.nextTransitionDate(after: nD(11, 1, 1, 0), calendar: ny) == edt130,
            fb.nextTransitionDate(after: edt130, calendar: ny) == est1,
            fb.nextTransitionDate(after: est1, calendar: ny) == est130,
            fb.nextTransitionDate(after: est130, calendar: ny) == nD(11, 1, 5, 0))
    }
}
