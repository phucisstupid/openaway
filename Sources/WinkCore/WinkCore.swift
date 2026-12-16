import Foundation

public typealias Val = Codable & Equatable & Sendable
public protocol DR: Sendable { init() }
public protocol LNorm: Sendable {
    associatedtype V: Val
    static func fix(_ v: V) -> V
}
private protocol OptNil { var isNil: Bool { get } }
extension Optional: OptNil { var isNil: Bool { self == nil } }
private struct AnyKey: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringLiteral s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
private struct LB<E: Decodable>: Decodable {
    let value: E?
    init(from d: Decoder) { value = try? E(from: d) }
}
public struct LossyArray<Element: Decodable>: Decodable {
    public let elements: [Element]
    public init(from d: Decoder) throws { elements = try [LB<Element>](from: d).compactMap(\.value) }
}
public struct LossyDictionary<Value: Decodable>: Decodable {
    public let values: [String: Value]
    public init(from d: Decoder) throws { values = try [String: LB<Value>](from: d).compactMapValues(\.value) }
}
public struct LossyPairDictionary<Key: Hashable & Decodable, Value: Decodable>: Decodable {
    public let values: [Key: Value]
    public init(from d: Decoder) throws {
        var (c, out) = (try d.unkeyedContainer(), [Key: Value]())
        while !c.isAtEnd {
            let k = (try? c.decode(LB<Key>.self))?.value
            if let v = c.isAtEnd ? nil : (try? c.decode(LB<Value>.self))?.value, let k { out[k] = v }
        }
        values = out
    }
}
private func dp<R: DR, W>(_ r: R.Type, _ k: CodingKey) -> W {
    Mirror(reflecting: r.init()).children.first { $0.label == "_\(k.stringValue)" }!.value as! W
}
@propertyWrapper
public struct L<R: DR, T: Val>: Val {
    public var wrappedValue: T
    public init(wrappedValue: T) { self.wrappedValue = wrappedValue }
    fileprivate static func w(_ v: T) -> Self { Self(wrappedValue: v) }
}
@propertyWrapper
public struct LN<R: DR, N: LNorm>: Val {
    public var wrappedValue: N.V
    public init(wrappedValue: N.V) { self.wrappedValue = wrappedValue }
    fileprivate static func f(_ v: N.V) -> Self { Self(wrappedValue: N.fix(v)) }
    public func encode(to e: Encoder) throws { try wrappedValue.encode(to: e) }
}
public enum LUnit: LNorm { public static func fix(_ v: Double) -> Double { cl1(v) } }
public enum LC300: LNorm { public static func fix(_ v: Int) -> Int { cl(v, 0, 300) } }
public enum LC180: LNorm { public static func fix(_ v: Int) -> Int { cl(v, 0, 180) } }
public enum LC1439: LNorm { public static func fix(_ v: Int) -> Int { cD(v) } }
public enum LC120: LNorm { public static func fix(_ v: Int) -> Int { cl(v, 1, 120) } }
public enum LTrim: LNorm { public static func fix(_ v: String) -> String { tr(v) } }
public enum LDoms: LNorm { public static func fix(_ v: [String]) -> [String] { BrowserDomain.list(v) } }
private typealias SD = ScheduleDay
extension Date {
    fileprivate func ad(_ s: Double) -> Date { addingTimeInterval(s) }
    fileprivate func gap(_ o: Date) -> Double { timeIntervalSince(o) }
}
extension KeyedDecodingContainer {
    func g<T: Decodable>(_ k: Key) -> T? { try? decodeIfPresent(T.self, forKey: k) }
    func v<T: Decodable>(_ k: Key, _ d: T) -> T { g(k) ?? d }
    func ld<V: Decodable>(_ k: Key) -> [String: V]? { (g(k) as LossyDictionary<V>?)?.values }
    func lp<J: Decodable, V: Decodable>(_ k: Key) -> [J: V]? { (g(k) as LossyPairDictionary<J, V>?)?.values }
    func leg(_ s: inout String, _ a: String, _ b: String, _ f: Key, _ k: Key) {
        if s == a || s == b, g(f) == true { s = (g(k) as [String]?)?.map { tr($0) }.first { !$0.isEmpty } ?? s }
    }
    private func la<E: Decodable>(_ k: Key) -> [E]? { (g(k) as LossyArray<E>?)?.elements }
    private func w<R, T>(_ v: T?, _ k: Key) -> L<R, T> { v.map(L.w) ?? dp(R.self, k) }
    func decode<R, T>(_: L<R, T>.Type, forKey k: Key) throws -> L<R, T> { w(g(k), k) }
    func decode<R, E>(_: L<R, [E]>.Type, forKey k: Key) throws -> L<R, [E]> { w(la(k), k) }
    func decode<R, E>(_: L<R, Set<E>>.Type, forKey k: Key) throws -> L<R, Set<E>> { w(la(k).map(Set.init), k) }
    func decode<R>(_: L<R, Set<String>?>.Type, forKey k: Key) throws -> L<R, Set<String>?> { L.w(la(k).map(Set.init)) }
    func decode<R, V>(_: L<R, [String: V]>.Type, forKey k: Key) throws -> L<R, [String: V]> { w(ld(k), k) }
    func decode<R, DK, V>(_: L<R, [DK: V]>.Type, forKey k: Key) throws -> L<R, [DK: V]> { w(lp(k), k) }
    func decode<R, N>(_: LN<R, N>.Type, forKey k: Key) throws -> LN<R, N> { g(k).map(LN.f) ?? dp(R.self, k) }
    func decode<R>(_: LN<R, LDoms>.Type, forKey k: Key) throws -> LN<R, LDoms> { la(k).map(LN.f) ?? dp(R.self, k) }
}
extension KeyedEncodingContainer {
    mutating func encode<R, T>(_ v: L<R, T>, forKey k: Key) throws {
        if (v.wrappedValue as? OptNil)?.isNil != true { try encode(v.wrappedValue, forKey: k) }
    }
}
private func go(_ _: ()...) {}
private func out<T>(_ v: T, _ _: ()...) -> T { v }
private func put<T>(_ a: inout T, _ b: T) { a = b }
private func map<T>(_ a: inout T, _ f: (T) -> T) { a = f(a) }
private func mod<T>(_ x: T, _ f: (inout T) -> Void) -> T {
    var v = x
    f(&v)
    return v
}
private func box(_ d: Decoder) throws -> KeyedDecodingContainer<AnyKey> { try d.container(keyedBy: AnyKey.self) }
private func cl<T: Comparable>(_ x: T, _ lo: T, _ hi: T) -> T { min(max(x, lo), hi) }
private func cD(_ x: Int) -> Int { cl(x, 0, 1439) }
private func pos(_ x: Double) -> Double? { x.isFinite ? max(0, x) : nil }
private func tr(_ s: String, _ n: Int = 160) -> String {
    String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(n))
}
private func ne(_ s: String, _ fb: String, _ n: Int = 160) -> String { { $0.isEmpty ? fb : $0 }(tr(s, n)) }
private func clFin(_ x: Double, _ hi: Double, _ fb: Double) -> Double { x.isFinite ? cl(x, 0, hi) : fb }
private func cl1(_ x: Double) -> Double { clFin(x, 1, 1) }
private func dedup<T, K: Hashable>(_ xs: [T], by id: (T) -> K, _ f: (inout T) -> Void = { _ in }) -> [T] {
    var s = Set<K>()
    return xs.map { mod($0, f) }.filter { s.insert(id($0)).inserted }
}
public struct AdaptivePausePreferences: Val, DR {
    @L<Self, Bool> public var videoFrontmostOnly = false
    @L<Self, Bool> public var pauseForGames = false
    @L<Self, Bool> public var pauseForDisplayMirroring = false
    @L<Self, Bool> public var pauseForCalendar = false
    @L<Self, Bool> public var requiresFocusToRun = false
    @L<Self, Bool> public var acceptedCalendarEventsOnly = false
    @L<Self, Set<String>?> public var selectedCalendarIDs: Set<String>?
    @L<Self, Bool> public var keepWellnessReminders = false
    @LN<Self, LC300> public var resumeDelaySeconds = 0
    @LN<Self, LC180> public var idleResetThresholdMinutes = 0
    @L<Self, Set<String>> public var fullscreenOnlyBundleIDs: Set<String> = []
    public init() {}
}
public struct BreakPresentationSettings: Val {
    private static let dL = "Stand up and stretch"
    public var showsClock = true
    public var showsTitle = true
    public var longBreakMessage = BreakPresentationSettings.dL
    public var display = "all"
    public var holdUntilEnded = false
    public var strictLockoutEnabled = false
    public init() {}
    mutating func normalize() {
        longBreakMessage = ne(longBreakMessage, Self.dL)
        if display != "all" && display != "active" { display = UUID(uuidString: display)?.uuidString ?? "all" }
    }
    public init(from d: Decoder) throws {
        let c = try box(d)
        (showsClock, showsTitle, display) = (c.v("showsClock", true), c.v("showsTitle", true), c.v("display", "all"))
        (holdUntilEnded, strictLockoutEnabled) = (c.v("holdUntilEnded", false), c.v("strictLockoutEnabled", false))
        go(put(&longBreakMessage, c.v("longBreakMessage", Self.dL)), normalize())
        c.leg(&longBreakMessage, Self.dL, "Time to stretch.", "randomLongTitles", "longTitles")
    }
}
public struct BreakSoundSettings: Val, DR {
    public enum Pair: String, Codable, CaseIterable, Sendable { case glass, light, soft }
    @L<Self, Pair> public var pair: Pair = .glass
    @L<Self, Bool> public var playsStart = false
    @L<Self, Bool> public var playsEnd = true
    @LN<Self, LUnit> public var volume = 0.5
    @L<Self, String?> public var customStartName: String?
    @L<Self, String?> public var customEndName: String?
    public init() {}
}
public struct BrowserPreferences: Val, DR {
    @L<Self, Bool> public var tracksDomains = false
    @L<Self, Bool> public var blocksDomains = false
    @LN<Self, LDoms> public var blockedDomains: [String] = []
    public init() {}
}
public enum BrowserDomain {
    public static func normalize(_ v: String) -> String? {
        let n = (v.hasSuffix(".") ? String(v.dropLast()) : v).lowercased()
        let ls = n.split(separator: ".", omittingEmptySubsequences: false)
        return v.utf8.allSatisfy { $0 < 128 } && n.utf8.count <= 253 && ls.count >= 2
            && ls.allSatisfy {
                (1...63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-"
                    && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            } ? n : nil
    }
    public static func list(_ values: [String]) -> [String] {
        Array(dedup(values.compactMap { normalize(tr($0, .max)) }, by: \.self).prefix(250))
    }
}
public struct CustomWellnessReminder: Val, Identifiable {
    public enum Tone: String, Codable, CaseIterable, Sendable { case none, glass, ping, tink }
    public static let limit = 20
    public let id: UUID
    public var message = ""
    public var icon = "leaf"
    public var intervalMinutes = 30
    public var isEnabled = true
    public var showsOnScreen = true
    public var tone: Tone = .none
    public var appearance = WellnessReminderAppearance()
    public init(id: UUID = UUID()) { self.id = id }
    public mutating func normalize() {
        (message, icon) = (ne(message, "Take a breath."), ne(icon, "leaf", 64))
        (intervalMinutes, showsOnScreen) = (cl(intervalMinutes, 1, 180), tone == .none || showsOnScreen)
    }
    public init(from d: Decoder) throws {
        let c = try box(d)
        (id, message, icon) = (c.v("id", UUID()), c.v("message", ""), c.v("icon", "leaf"))
        (intervalMinutes, isEnabled, tone) = (c.v("intervalMinutes", 30), c.v("isEnabled", true), c.v("tone", .none))
        go(put(&showsOnScreen, c.v("showsOnScreen", true)), put(&appearance, c.v("appearance", .init())), normalize())
    }
}
public struct WellnessReminderAppearance: Val, DR {
    public enum Position: String, Codable, CaseIterable, Sendable { case center, topLeft, topCenter, topRight }
    public enum Size: String, Codable, CaseIterable, Sendable { case small, standard, large }
    @L<Self, Position> public var position: Position = .center
    @L<Self, Size> public var size: Size = .standard
    public init() {}
}
public struct WellnessPresentationSettings: Val, DR {
    @L<Self, Bool> public var followsPointer = true
    @L<Self, WellnessReminderAppearance> public var blink = WellnessReminderAppearance()
    @L<Self, WellnessReminderAppearance> public var posture = WellnessReminderAppearance()
    @L<Self, CustomWellnessReminder.Tone> public var blinkTone: CustomWellnessReminder.Tone = .none
    @L<Self, CustomWellnessReminder.Tone> public var postureTone: CustomWellnessReminder.Tone = .none
    @LN<Self, LUnit> public var volume = 1.0
    public init() {}
}
public enum ShortcutAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case takeBreak, takeLongBreak, customBreak, pauseResume, snooze, skipUpcoming, restartCycle, showActivity
    public var id: String { rawValue }
}
public struct ShortcutBinding: Val {
    public static let (control, option, shift, command): (UInt32, UInt32, UInt32, UInt32) = (1, 2, 4, 8)
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let keyName: String
    public init(keyCode k: UInt32, modifiers m: UInt32, keyName n: String) { (keyCode, modifiers, keyName) = (k, m, n) }
    public var isValid: Bool {
        keyCode < 128 && modifiers <= 15 && !keyName.isEmpty && keyName.count <= 12
            && (modifiers & 12 == 12 || modifiers & 3 != 0)
    }
    public func matches(_ o: Self) -> Bool { keyCode == o.keyCode && modifiers == o.modifiers }
    public var label: String {
        [(1 as UInt32, "⌃"), (2, "⌥"), (4, "⇧"), (8, "⌘")].filter { modifiers & $0.0 != 0 }.map(\.1).joined() + keyName
    }
}
public enum ScheduleDay: Int, CaseIterable, Codable, Sendable, Identifiable {
    case sunday = 1
    case monday, tuesday, wednesday, thursday, friday, saturday
    public var id: Int { rawValue }
}
public struct WorkHours: Val, DR {
    @LN<Self, LC1439> public var startMinute = 540
    @LN<Self, LC1439> public var endMinute = 1020
    public init() {}
    public init(startMinute s: Int = 540, endMinute e: Int = 1020) { (startMinute, endMinute) = (cD(s), cD(e)) }
    fileprivate var fx: Self { Self(startMinute: startMinute, endMinute: endMinute) }
}
public struct WorkSchedule: Val, DR {
    @L<Self, Bool> public var isEnabled = false
    @L<Self, Bool> public var usesIndividualHours = false
    @L<Self, Set<ScheduleDay>> public var days: Set<ScheduleDay> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    @L<Self, WorkHours> public var sharedHours = WorkHours()
    @L<Self, [ScheduleDay: WorkHours]> public var dailyHours: [ScheduleDay: WorkHours] = [:]
    public init() {}
    public func allowsBreaks(at date: Date, calendar cal: Calendar) -> Bool {
        guard isEnabled else { return true }
        let p = cal.dateComponents([.weekday, .hour, .minute], from: date)
        guard let w = p.weekday, let d = SD(rawValue: w), let h = p.hour, let m = p.minute else { return false }
        let (t, c, pv) = (h * 60 + m, hr(d), SD(rawValue: w == 1 ? 7 : w - 1)!)
        let (s, e, ph) = (c.startMinute, c.endMinute, hr(pv))
        return (days.contains(d) && (s < e ? t >= s && t < e : s > e && t >= s))
            || (days.contains(pv) && ph.startMinute > ph.endMinute && t < ph.endMinute)
    }
    public func nextTransitionDate(after date: Date, calendar cal: Calendar = .current) -> Date? {
        guard isEnabled, !days.isEmpty else { return nil }
        let cur = allowsBreaks(at: date, calendar: cal)
        var day = cal.startOfDay(for: date)
        for _ in 0..<9 {
            guard let nextDay = cal.date(byAdding: .day, value: 1, to: day), nextDay > day else { break }
            let w = cal.component(.weekday, from: day)
            guard let d = SD(rawValue: w), let pv = SD(rawValue: w == 1 ? 7 : w - 1) else { break }
            let (c, ph) = (hr(d), hr(pv))
            var mins: [Int] = []
            if days.contains(d) && c.startMinute != c.endMinute {
                mins.append(c.startMinute)
                if c.startMinute < c.endMinute { mins.append(c.endMinute) }
            }
            if days.contains(pv) && ph.startMinute > ph.endMinute && ph.endMinute > 0 { mins.append(ph.endMinute) }
            var cands: [Date] = day > date ? [day] : []
            let probe = day.ad(-1)
            let dst = cal.timeZone.nextDaylightSavingTimeTransition(after: probe)
            if let dst, dst >= day && dst < nextDay {
                if dst > date { cands.append(dst) }
                for m in mins {
                    let dc = DateComponents(hour: m / 60, minute: m % 60, second: 0)
                    for rep in [Calendar.RepeatedTimePolicy.first, .last] {
                        if let t = cal.nextDate(
                            after: probe, matching: dc, matchingPolicy: .nextTime, repeatedTimePolicy: rep),
                            t >= day && t < nextDay && t > date && !cands.contains(t)
                        {
                            cands.append(t)
                        }
                    }
                }
            } else if !mins.isEmpty {
                let base = cal.dateComponents([.era, .year, .month, .day], from: day)
                for m in mins {
                    var dc = base
                    (dc.hour, dc.minute, dc.second) = (m / 60, m % 60, 0)
                    if let t = cal.date(from: dc), t >= day && t < nextDay && t > date { cands.append(t) }
                }
            }
            cands.sort()
            for t in cands where allowsBreaks(at: t, calendar: cal) != cur { return t }
            day = nextDay
        }
        return nil
    }
    private func hr(_ d: SD) -> WorkHours { usesIndividualHours ? dailyHours[d] ?? sharedHours : sharedHours }
}
public struct PlannedBreak: Val, Identifiable, DR {
    @L<Self, UUID> public var id = UUID()
    @LN<Self, LTrim> public var title = ""
    @LN<Self, LC1439> public var startMinute = 720
    @LN<Self, LC120> public var durationMinutes = 15
    @L<Self, Set<ScheduleDay>> public var days: Set<ScheduleDay> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    @L<Self, Bool> public var isEnabled = true
    public init() {}
    public mutating func normalize() {
        (title, startMinute, durationMinutes) = (tr(title), cD(startMinute), cl(durationMinutes, 1, 120))
    }
}
public struct PlannedBreakOccurrence: Equatable, Sendable {
    public let plan: PlannedBreak
    public let date: Date
}
public enum BreakPlanner {
    public static func next(
        in plans: [PlannedBreak], from start: Date, through end: Date, calendar cal: Calendar,
        handled: [UUID: Date] = [:]
    ) -> PlannedBreakOccurrence? {
        guard !plans.isEmpty, start <= end else { return nil }
        var day: Date? = cal.startOfDay(for: start)
        while let cur = day, cur <= end {
            if let wd = SD(rawValue: cal.component(.weekday, from: cur)) {
                let base = cal.dateComponents([.era, .year, .month, .day], from: cur)
                var best: PlannedBreakOccurrence?
                for p in plans where p.isEnabled && p.days.contains(wd) {
                    var dc = base
                    (dc.hour, dc.minute, dc.second) = (p.startMinute / 60, p.startMinute % 60, 0)
                    guard let d = cal.date(from: dc), cal.isDate(d, inSameDayAs: cur), d >= start, d <= end,
                        handled[p.id].map({ !cal.isDate($0, inSameDayAs: d) }) ?? true
                    else { continue }
                    if best.map({ d < $0.date }) ?? true { best = PlannedBreakOccurrence(plan: p, date: d) }
                }
                if let best { return best }
            }
            day = cal.date(byAdding: .day, value: 1, to: cur).flatMap { $0 > cur ? $0 : nil }
        }
        return nil
    }
}
@dynamicMemberLookup
public struct AppSettings: Val {
    public struct Fields: Val, DR {
        @L<Self, Int> public var breakIntervalMinutes = 20
        @L<Self, Int> public var breakDurationSeconds = 20
        @L<Self, Bool> public var longBreakEnabled = true
        @L<Self, Int> public var longBreakEvery = 4
        @L<Self, Int> public var longBreakDurationMinutes = 5
        @L<Self, WorkSchedule> public var workSchedule = WorkSchedule()
        @L<Self, [PlannedBreak]> public var plannedBreaks: [PlannedBreak] = []
        @L<Self, Int> public var snoozesPerBreak = 0
        @L<Self, Int> public var snoozesPerDay = 0
        @L<Self, Bool> public var allowsAdvanceSkips = true
        @L<Self, Int> public var advanceSkipsPerDay = 0
        @L<Self, Bool> public var idlePauseEnabled = true
        @L<Self, Bool> public var pauseForMeetings = true
        @L<Self, Bool> public var pauseForVideo = true
        @L<Self, AdaptivePausePreferences> public var adaptivePause = AdaptivePausePreferences()
        @L<Self, Int> public var idleThresholdMinutes = 2
        @L<Self, Bool> public var resetAfterIdle = true
        @L<Self, Bool> public var soundEnabled = true
        @L<Self, BreakSoundSettings> public var breakSounds = BreakSoundSettings()
        @L<Self, Bool> public var blinkReminderEnabled = false
        @L<Self, Int> public var blinkIntervalMinutes = 5
        @L<Self, Bool> public var postureReminderEnabled = false
        @L<Self, Int> public var postureIntervalMinutes = 30
        @L<Self, WellnessPresentationSettings> public var wellnessPresentation = WellnessPresentationSettings()
        @L<Self, [CustomWellnessReminder]> public var customWellnessReminders: [CustomWellnessReminder] = []
        @L<Self, Bool> public var showCountdownInMenuBar = true
        @L<Self, Bool> public var recordScreenTime = false
        @L<Self, Bool> public var recordAppUsage = false
        @L<Self, BrowserPreferences> public var browser = BrowserPreferences()
        @L<Self, [String: ShortcutBinding]> public var globalShortcuts: [String: ShortcutBinding] = [:]
        @L<Self, String> public var breakStartShortcut = ""
        @L<Self, String> public var breakEndShortcut = ""
        @L<Self, Bool> public var launchAtLogin = false
        @L<Self, String> public var appearance = "system"
        @L<Self, String> public var breakTheme = "blur"
        @L<Self, String?> public var breakImagePath: String?
        @L<Self, String?> public var breakImageName: String?
        @L<Self, Double> public var breakImageBlurRadius = 0.0
        @L<Self, String> public var breakMessage = AppSettings.dM
        @L<Self, BreakPresentationSettings> public var breakPresentation = BreakPresentationSettings()
        @L<Self, [String]> public var excludedBundleIDs: [String] = []
        public init() {}
        mutating func normalize() {
            let (gs, pic) = (globalShortcuts, breakTheme == "picture")
            globalShortcuts = ShortcutAction.allCases.reduce(into: [:]) { a, k in
                if let b = gs[k.rawValue], b.isValid, !a.values.contains(where: b.matches) { a[k.rawValue] = b }
            }
            for (kp, lo, hi) in [
                (\.breakIntervalMinutes, 1, 180), (\.breakDurationSeconds, 5, 600), (\.longBreakEvery, 1, 12),
                (\.longBreakDurationMinutes, 1, 60), (\.snoozesPerBreak, 0, 99), (\.snoozesPerDay, 0, 99),
                (\.advanceSkipsPerDay, 0, 99), (\.idleThresholdMinutes, 1, 60), (\.blinkIntervalMinutes, 1, 60),
                (\.postureIntervalMinutes, 1, 180), (\.adaptivePause.resumeDelaySeconds, 0, 300),
                (\.adaptivePause.idleResetThresholdMinutes, 0, 180), (\.workSchedule.sharedHours.startMinute, 0, 1439),
                (\.workSchedule.sharedHours.endMinute, 0, 1439),
            ] as [(WritableKeyPath<Self, Int>, Int, Int)] { self[keyPath: kp] = cl(self[keyPath: kp], lo, hi) }
            (breakStartShortcut, breakEndShortcut) = (tr(breakStartShortcut), tr(breakEndShortcut))
            appearance = ["system", "light", "dark"].contains(appearance) ? appearance : "system"
            breakTheme = pic || breakTheme == "wallpaper" || breakTheme == "blurImage" ? "blurImage" : "blur"
            breakImageBlurRadius = pic ? 0 : clFin(breakImageBlurRadius, 80, 0)
            go(breakPresentation.normalize(), map(&breakMessage) { ne($0, AppSettings.dM) })
            go(map(&breakSounds.volume, cl1), map(&wellnessPresentation.volume, cl1))
            go(map(&browser.blockedDomains, BrowserDomain.list), map(&workSchedule.dailyHours) { $0.mapValues(\.fx) })
            plannedBreaks = dedup(plannedBreaks, by: \.id) { $0.normalize() }
            customWellnessReminders = Array(dedup(customWellnessReminders, by: \.id) { $0.normalize() }.prefix(20))
            excludedBundleIDs = dedup(excludedBundleIDs.map { tr($0, .max) }.filter { !$0.isEmpty }, by: \.self)
            adaptivePause.fullscreenOnlyBundleIDs.formIntersection(excludedBundleIDs)
        }
    }
    private static let dM = "Look into the distance"
    private var f = Fields()
    public subscript<T>(dynamicMember k: WritableKeyPath<Fields, T>) -> T {
        get { f[keyPath: k] }
        set { f[keyPath: k] = newValue }
    }
    public init() { f.longBreakEnabled = false }
    public func encode(to e: Encoder) throws { try f.encode(to: e) }
    public mutating func normalize() { f.normalize() }
    public init(from d: Decoder) throws {
        f = mod(try Fields(from: d)) { $0.normalize() }
        (try? box(d).nestedContainer(keyedBy: AnyKey.self, forKey: "breakPresentation"))?.leg(
            &f.breakMessage, Self.dM, "Look up. Breathe out.", "randomShortTitles", "shortTitles")
    }
}
public enum BreakKind: String, Val { case short, long }
public enum BreakSource: String, Val { case custom, planned }
public enum SessionPhase: Equatable, Sendable { case focusing, preparing, resting, paused }
public enum EngineEvent: Equatable, Sendable {
    case headsUp
    case breakStarted(BreakKind)
    case breakFinished(BreakRecord)
}
public struct BreakRecord: Val, Identifiable {
    public var id: UUID
    public var date: Date
    public var durationSeconds: Int
    public var kind: BreakKind
    public var completed: Bool
    public var source: BreakSource?
    public var title: String?
    public init(
        id i: UUID = UUID(), date d: Date, durationSeconds s: Int, kind k: BreakKind, completed c: Bool,
        source r: BreakSource? = nil, title t: String? = nil
    ) {
        (id, date, durationSeconds, kind, completed, source, title) = (i, d, max(0, s), k, c, r, t)
    }
    public init(from d: Decoder) throws {
        let c = try box(d)
        self.init(
            id: c.v("id", UUID()), date: try c.decode(Date.self, forKey: "date"),
            durationSeconds: c.v("durationSeconds", 0), kind: c.v("kind", .short), completed: c.v("completed", false),
            source: c.g("source"), title: c.g("title"))
    }
}
public struct BreakEngine: Sendable {
    public static let headsUpSeconds = 5
    public private(set) var settings: AppSettings
    public private(set) var phase: SessionPhase = .focusing
    public private(set) var currentBreakKind: BreakKind = .short
    public private(set) var currentBreakSource: BreakSource?
    public private(set) var currentBreakMessage: String?
    public private(set) var plannedBreak: PlannedBreakOccurrence?
    public private(set) var snoozedDurationSeconds: Int?
    public private(set) var completedBreaks = 0
    public private(set) var pauseReason: String?
    public private(set) var isStrictBreak = false
    private var t: (due: Date, obs: Date, dur: Double, strictEl: Double, snoozeEl: Double, shorts: Int)
    private var p: (phase: SessionPhase?, rem: Double?, resumeAt: Date?) = (nil, nil, nil)
    public var remainingSeconds: Int { Int(ceil(rem)) }
    public var countdownDeadline: Date? { phase != .paused && rem > 0 ? t.due : nil }
    public var focusDeadline: Date? { phase == .focusing || phase == .preparing ? t.due : nil }
    public var hasPendingAutomaticBreak: Bool { eff == .preparing }
    public var hasActiveBreak: Bool { eff == .resting }
    public var nextBreakDurationSeconds: Int {
        snoozedDurationSeconds ?? plannedBreak.map { $0.plan.durationMinutes * 60 } ?? bd(settings)
    }
    public var isHoldingCompletedBreak: Bool {
        hasActiveBreak && !isStrictBreak && rem == 0 && settings.breakPresentation.holdUntilEnded
    }
    public var progress: Double { t.dur > 0 ? cl(1 - rem / t.dur, 0, 1) : 1 }
    private var hd: Bool { isHoldingCompletedBreak }
    private var reg: Bool { plannedBreak == nil && snoozedDurationSeconds == nil }
    private var rem: Double { isStrictBreak ? max(0, t.dur - t.strictEl) : cl(p.rem ?? t.due.gap(t.obs), 0, t.dur) }
    private var eff: SessionPhase { p.phase ?? phase }
    private var nk: BreakKind { settings.longBreakEnabled && t.shorts >= settings.longBreakEvery ? .long : .short }
    public init(settings: AppSettings = AppSettings(), now: Date = Date()) {
        (self.settings, t) = (mod(settings) { $0.normalize() }, (now, now, 0, 0, 0, 0))
        bf(now)
    }
    public mutating func tick(
        now: Date, allowAutomaticBreak a: Bool = true, deferRegularBreak f: Bool = false, strictElapsed e: Double? = nil
    ) -> [EngineEvent] {
        observe(now, e)
        if phase == .paused, let ra = p.resumeAt, now >= ra { unpause(ra, now) }
        if focusDeadline != nil {
            if f, reg { return out([], put(&phase, .focusing)) }
            if rem <= 5, phase == .focusing {
                return out([.headsUp], put(&phase, .preparing), map(&t.dur) { max($0, 5) }, put(&t.due, now.ad(5)))
            }
            return rem <= 0 && a ? startNextBreak(now: now) : []
        }
        return phase == .resting && rem <= 0 && !hd ? fb(now) : []
    }
    public mutating func restartWarning(now: Date) { if hasPendingAutomaticBreak { go(put(&t.obs, now), sr(5, now)) } }
    public mutating func updateSettings(_ settings: AppSettings, now: Date, strictElapsed e: Double? = nil) {
        observe(now, e)
        let (old, el, pr, s) = (self.settings, t.dur - rem, eff == .preparing, mod(settings) { $0.normalize() })
        self.settings = s
        guard !isStrictBreak else { return }
        if eff != .resting, reg { currentBreakKind = nk }
        let nd: Double? =
            eff == .resting && currentBreakSource == nil && bd(old) != bd(s)
            ? Double(bd(s))
            : eff != .resting && reg && old.breakIntervalMinutes != s.breakIntervalMinutes
                ? Double(s.breakIntervalMinutes * 60) + t.snoozeEl : nil
        if let nd { go(map(&t.dur) { max(nd, pr ? $0 : el) }, sr(max(0, t.dur - el), now)) }
        if pr, rem > 5 { sfp() }
    }
    public mutating func startBreak(now n: Date, kind k: BreakKind = .short) -> [EngineEvent] {
        lv(n) { $0.eff != .resting ? $0.bb(n, k) : $0.phase == .paused ? $0.resume(now: n) : $0.tick(now: n) }
    }
    public mutating func startNextBreak(now: Date) -> [EngineEvent] {
        snoozedDurationSeconds.map {
            bb(now, currentBreakKind, Double($0), currentBreakSource, currentBreakMessage, plannedBreak)
        } ?? (!hasActiveBreak ? plannedBreak.map { startPlannedBreak($0, now: now) } : nil)
            ?? startBreak(now: now, kind: nk)
    }
    public mutating func startCustomBreak(durationSeconds s: Int, message m: String?, now: Date) -> [EngineEvent] {
        hasActiveBreak ? [] : bb(now, .short, Double(cl(s, 5, 7200)), .custom, m)
    }
    public mutating func startPlannedBreak(_ o: PlannedBreakOccurrence, now: Date) -> [EngineEvent] {
        hasActiveBreak ? [] : bb(now, .short, Double(o.plan.durationMinutes * 60), .planned, o.plan.title, o)
    }
    public mutating func preparePlannedBreak(_ o: PlannedBreakOccurrence, now: Date) -> [EngineEvent] {
        guard focusDeadline != nil, reg else { return [] }
        return out([.headsUp], set(.preparing, now, 5, .short, nil, nil, o), map(&t.due) { max(o.date, $0) })
    }
    public mutating func restartCycle(now: Date) { if focusDeadline != nil { go(put(&t.shorts, 0), bf(now)) } }
    public mutating func endHeldBreak(now n: Date) -> [EngineEvent] { lv(n) { $0.hd ? $0.fb(n) : [] } }
    public mutating func snooze(minutes m: Int, now: Date) -> [EngineEvent] {
        snooze(seconds: cl(m, 1, 180) * 60, now: now)
    }
    public mutating func snooze(
        seconds s: Int, now n: Date, upcomingPlan up: PlannedBreakOccurrence? = nil
    ) -> [EngineEvent] {
        lv(n) { e in
            let d = Double(cl(s, 1, 10_800))
            if e.eff == .resting {
                if e.hd { return [] }
                let rec = e.mr(n, false)
                (e.snoozedDurationSeconds, e.t.snoozeEl, e.phase) = (Int(e.t.dur), 0, .focusing)
                (e.p, e.pauseReason, e.t.obs, e.t.dur, e.t.due) = ((nil, nil, nil), nil, n, d, n.ad(d))
                return [.breakFinished(rec)]
            }
            let r = e.reg ? up.map { max(0, $0.date.gap(n)) } ?? e.rem : e.rem
            if let up, e.reg { (e.plannedBreak, e.currentBreakKind, e.t.snoozeEl, e.t.dur) = (up, .short, 0, r) }
            return out(
                [], map(&e.t.dur) { $0 + d }, e.reg ? map(&e.t.snoozeEl) { $0 + d } : (), e.sr(r + d, n), e.sfp())
        }
    }
    public mutating func skipBreak(now n: Date) -> [EngineEvent] { lv(n) { $0.hd ? $0.fb(n) : $0.rf(n) } }
    public mutating func pause(now: Date, reason: String = "Paused", until: Date? = nil) -> [EngineEvent] {
        lv(now) { e in
            if e.phase != .paused { (e.p.rem, e.p.phase, e.phase) = (e.rem, e.phase, .paused) }
            return out([], put(&e.pauseReason, reason), put(&e.p.resumeAt, until.map { max(now, $0) }))
        }
    }
    public mutating func resume(
        now: Date, reset r: Bool = false, allowAutomaticBreak a: Bool = true, deferRegularBreak f: Bool = false
    ) -> [EngineEvent] {
        lv(now) { e in
            guard e.phase == .paused else { return [] }
            if !r { e.unpause(now, now) }
            return r ? e.rf(now) : e.tick(now: now, allowAutomaticBreak: a, deferRegularBreak: f)
        }
    }
    private func bd(_ s: AppSettings, _ k: BreakKind? = nil) -> Int {
        (k ?? currentBreakKind) == .short ? s.breakDurationSeconds : s.longBreakDurationMinutes * 60
    }
    private mutating func unpause(_ at: Date, _ obs: Date) {
        (phase, t.due, t.obs, p, pauseReason) = (p.phase ?? .focusing, at.ad(p.rem ?? t.dur), obs, (nil, nil, nil), nil)
    }
    private mutating func lv(_ now: Date, _ f: (inout Self) -> [EngineEvent]) -> [EngineEvent] {
        if isStrictBreak { return [] }
        t.obs = now
        return f(&self)
    }
    private mutating func sr(_ r: Double, _ n: Date) { if phase == .paused { p.rem = r } else { t.due = n.ad(r) } }
    private mutating func sfp() { if phase == .paused { p.phase = .focusing } else { phase = .focusing } }
    private mutating func rf(_ n: Date) -> [EngineEvent] {
        out(eff == .resting ? [.breakFinished(mr(n, false))] : [], bf(n))
    }
    private mutating func bb(
        _ n: Date, _ k: BreakKind, _ d: Double? = nil, _ s: BreakSource? = nil, _ m: String? = nil,
        _ pl: PlannedBreakOccurrence? = nil
    ) -> [EngineEvent] {
        out([.breakStarted(k)], set(.resting, n, d ?? Double(bd(settings, k)), k, s, m.map { tr($0) }, pl))
    }
    private mutating func bf(_ n: Date) { set(.focusing, n, Double(settings.breakIntervalMinutes * 60), nk) }
    private mutating func set(
        _ ph: SessionPhase, _ now: Date, _ d: Double, _ k: BreakKind, _ src: BreakSource? = nil,
        _ msg: String? = nil, _ pl: PlannedBreakOccurrence? = nil
    ) {
        let strict = ph == .resting && settings.breakPresentation.strictLockoutEnabled
        (p, pauseReason, phase, isStrictBreak, t.strictEl) = ((nil, nil, nil), nil, ph, strict, 0)
        (currentBreakKind, currentBreakSource, currentBreakMessage) = (k, src, msg)
        (plannedBreak, snoozedDurationSeconds, t.snoozeEl, t.obs, t.dur, t.due) = (pl, nil, 0, now, d, now.ad(d))
    }
    private mutating func fb(_ n: Date) -> [EngineEvent] {
        out(
            [.breakFinished(mr(n, true))], map(&completedBreaks) { $0 + 1 },
            currentBreakSource == nil ? map(&t.shorts) { currentBreakKind == .short ? $0 + 1 : 0 } : (), bf(n))
    }
    private mutating func observe(_ now: Date, _ e: Double? = nil) {
        t.obs = now
        guard isStrictBreak else { return }
        let wall = t.due.gap(now)
        t.strictEl = (e.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }) ?? max(t.strictEl, t.dur - wall)
        let r = max(0, t.dur - t.strictEl)
        if abs(wall - r) >= 1 || (r > 0 && wall <= 0) { t.due = now.ad(r) }
    }
    private func mr(_ now: Date, _ done: Bool) -> BreakRecord {
        BreakRecord(
            date: now, durationSeconds: Int(done ? t.dur : floor(max(0, t.dur - rem) + 1e-6)), kind: currentBreakKind,
            completed: done, source: currentBreakSource, title: currentBreakMessage.flatMap { $0.isEmpty ? nil : $0 })
    }
}
public struct ScreenTimeLog: Codable, Sendable {
    public struct Application: Codable, Identifiable, Sendable {
        public let id: String
        public var name: String
        public var seconds: Double
        public init(id i: String, name n: String, seconds s: Double) { (id, name, seconds) = (i, n, pos(s) ?? 0) }
        public init(from d: Decoder) throws {
            let c = try box(d)
            let id = try c.decode(String.self, forKey: "id")
            self.init(id: id, name: c.v("name", id), seconds: c.v("seconds", 0))
        }
    }
    public struct Day: Codable, Sendable {
        public fileprivate(set) var total: Double = 0
        public fileprivate(set) var applications: [String: Application] = [:]
        fileprivate var websiteSeconds: [String: Double]?
        public var websites: [String: Double] { websiteSeconds ?? [:] }
        fileprivate init() {}
        public init(from d: Decoder) throws {
            let c = try box(d)
            let hrs = (c.lp("hours") as [Date: Double]?)?.values
            total = pos((c.g("total") as Double?) ?? hrs?.filter { $0.isFinite && $0 > 0 }.reduce(0, +) ?? 0) ?? 0
            applications = c.ld("applications") ?? [:]
            websiteSeconds = (c.ld("websiteSeconds") as [String: Double]?)?.compactMapValues(pos)
        }
        fileprivate mutating func add(
            seconds s: Double, application a: (id: String, name: String)?, website site: String?
        ) {
            total += s
            if let (i, n) = a {
                if applications[i] != nil {
                    applications[i]!.name = n
                    applications[i]!.seconds += s
                } else {
                    applications[i] = .init(id: i, name: n, seconds: s)
                }
            }
            if let site {
                if websiteSeconds == nil {
                    websiteSeconds = [site: s]
                } else {
                    websiteSeconds![site, default: 0] += s
                }
            }
        }
        fileprivate mutating func merge(_ o: Day) {
            total += o.total
            applications.merge(o.applications) {
                .init(id: $0.id, name: $1.name.isEmpty ? $0.name : $1.name, seconds: $0.seconds + $1.seconds)
            }
            if !o.websites.isEmpty { websiteSeconds = (websiteSeconds ?? [:]).merging(o.websites, uniquingKeysWith: +) }
        }
    }
    private var dayKeyFormat = "utcCalendarDay"
    private var days: [Date: Day] = [:]
    public init() {}
    public init(from d: Decoder) throws {
        let c = try box(d)
        let dec: [Date: Day] = c.lp("days") ?? [:]
        days = (c.g("dayKeyFormat") as String?) == dayKeyFormat ? dec : [:]
        if days.isEmpty {
            for (k, v) in dec.sorted(by: { $0.key < $1.key }) where k.timeIntervalSinceReferenceDate.isFinite {
                days[Self.uDay(k.timeIntervalSinceReferenceDate + 43_200), default: Day()].merge(v)
            }
        }
    }
    public var isEmpty: Bool { days.isEmpty }
    public func day(containing d: Date, calendar c: Calendar) -> Day { days[Self.dk(d, c)] ?? Day() }
    public mutating func record(
        from start: Date, to end: Date, application a: (id: String, name: String)?, website: String? = nil,
        calendar c: Calendar
    ) {
        var (cur, site) = (start, website.flatMap(BrowserDomain.normalize))
        while cur < end, let day = c.dateInterval(of: .day, for: cur) {
            let (stop, k, s) = (min(end, day.end), Self.dk(day.start, c), min(end, day.end).gap(cur))
            guard s > 0 else { break }
            days[k, default: Day()].add(seconds: s, application: a, website: site)
            cur = stop
        }
    }
    @discardableResult
    public mutating func prune(before cutoff: Date, calendar c: Calendar) -> Bool {
        let (cut, prev) = (Self.dk(cutoff, c), days.count)
        days = days.filter { $0.key >= cut }
        return days.count < prev
    }
    private static func uDay(_ s: Double) -> Date { Date(timeIntervalSinceReferenceDate: floor(s / 86_400) * 86_400) }
    private static func dk(_ d: Date, _ c: Calendar) -> Date {
        uDay(d.timeIntervalSinceReferenceDate + Double(c.timeZone.secondsFromGMT(for: d)))
    }
}
