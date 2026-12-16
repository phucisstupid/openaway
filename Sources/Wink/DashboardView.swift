import AppKit
import Carbon
import Charts
import Combine
import EventKit
import ImageIO
import SwiftUI
import WinkCore

typealias ViewState<Value> = SwiftUI.State<Value>
extension ViewSpacing {
    static func standardDistance(along axis: Axis) -> CGFloat { Self().distance(to: Self(), along: axis) }
}
extension NSWindow { func endFieldEditing() { if !makeFirstResponder(nil) { endEditing(for: nil) } } }
private typealias Fn = () -> Void
private typealias BB = Binding<Bool>
private typealias BI = Binding<Int>
private typealias MG<V> = @MainActor @Sendable () -> V
private typealias MS<V> = @MainActor @Sendable (V) -> Void
private typealias WA = WellnessReminderAppearance
private func go(_ a: @autoclosure () throws -> Void, _ b: @autoclosure () throws -> Void) rethrows {
    try a()
    try b()
}
private func ret<T>(_ a: @autoclosure () -> Void, _ r: @autoclosure () -> T) -> T {
    a()
    return r()
}
private func put<T>(_ x: inout T, _ v: T) { x = v }
private func tap<T>(_ x: T, _ f: (T) -> Void) -> T { ret(f(x), x) }
@MainActor private let appIconImg: NSImage =
    Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
    ?? NSApp.applicationIconImage
private let isPackagedApp = FocusPauseIntent.isPackaged
@MainActor private var validSymbolCache: [String: Bool] = [:]
@MainActor private final class PendingGate { var active = false }
@MainActor private func watchModel(_ m: AppModel, _ onTick: @escaping @MainActor () -> Void) -> AnyCancellable {
    let gate = PendingGate()
    return m.objectWillChange.sink { _ in
        let fire: @MainActor () -> Void = {
            guard !gate.active else { return }
            gate.active = true
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    gate.active = false
                    onTick()
                }
            }
        }
        if Thread.isMainThread { MainActor.assumeIsolated(fire) } else { Task { @MainActor in fire() } }
    }
}
@MainActor private final class Watch<S: Equatable>: ObservableObject {
    private var last: S
    private var sub: AnyCancellable?
    init(_ m: AppModel, _ read: @escaping (AppModel) -> S) {
        last = read(m)
        sub = watchModel(m) { [weak self, weak m] in
            guard let self, let m else { return }
            let next = read(m)
            if next != self.last { go(self.objectWillChange.send(), put(&self.last, next)) }
        }
    }
}
extension String { fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
extension Set { fileprivate mutating func set(_ e: Element, _ on: Bool) { if on { insert(e) } else { remove(e) } } }
extension Array where Element: Identifiable {
    fileprivate mutating func upsert(_ x: Element) {
        if let i = firstIndex(where: { $0.id == x.id }) { self[i] = x } else { append(x) }
    }
}
extension AppModel {
    fileprivate var noRemPrev: Bool { isQuietForRecording || isPreviewing || engine.phase == .resting }
    fileprivate var bp: BreakPresentationSettings { settings.breakPresentation }
    fileprivate var ap: AdaptivePausePreferences { settings.adaptivePause }
    fileprivate var wp: WellnessPresentationSettings { settings.wellnessPresentation }
}
extension View {
    fileprivate func wraps() -> some View { fixedSize(horizontal: false, vertical: true) }
    fileprivate func fz() -> some View { fixedSize() }
    fileprivate func mInf() -> some View { frame(maxWidth: .infinity, maxHeight: .infinity) }
    fileprivate func mH(_ a: Alignment = .center) -> some View { frame(maxHeight: .infinity, alignment: a) }
    fileprivate func lblH() -> some View { labelsHidden() }
    fileprivate func mono() -> some View { monospacedDigit() }
    fileprivate func dis(_ b: Bool) -> some View { disabled(b) }
    fileprivate func muted() -> some View { foregroundStyle(.secondary) }
    fileprivate func cap() -> some View { font(.caption).foregroundStyle(.secondary) }
    fileprivate func a0() -> some View { accessibilityHidden(true) }
    fileprivate func aT() -> some View { accessibilityAddTraits(.isHeader) }
    fileprivate func aC() -> some View { accessibilityElement(children: .contain) }
    fileprivate func aX() -> some View { accessibilityElement(children: .combine) }
    fileprivate func aL(_ s: String) -> some View { accessibilityLabel(s) }
    fileprivate func aV(_ s: String) -> some View { accessibilityValue(s) }
    fileprivate func aH(_ s: String) -> some View { accessibilityHint(s) }
    fileprivate func aI(_ l: String, _ v: String) -> some View { accessibilityElement(children: .ignore).aL(l).aV(v) }
    fileprivate func pBtn() -> some View { buttonStyle(BreakButtonStyle(prominent: true)) }
    fileprivate func tHelp(_ s: String) -> some View { lineLimit(1).truncationMode(.middle).help(s) }
    fileprivate func onNotif(_ n: Notification.Name, _ f: @escaping Fn) -> some View {
        onReceive(NotificationCenter.default.publisher(for: n)) { _ in f() }
    }
    @ViewBuilder fileprivate func numAnim(_ v: Int, _ on: Bool) -> some View {
        if #available(macOS 14.0, *), on {
            contentTransition(.numericText(countsDown: true)).animation(.default, value: v)
        } else {
            self
        }
    }
    fileprivate func cAlert(_ t: String, _ p: BB, _ a: String, _ d: Bool, _ m: String, _ f: @escaping Fn) -> some View {
        let act = g(Button("Cancel", role: .cancel) {}, bt(a, r: d ? .destructive : nil, f))
        return alert(t, isPresented: p, actions: { act }, message: { Text(m) })
    }
}
private func t(_ s: String) -> Text { Text(s) }
private func img(_ s: String) -> Image { Image(systemName: s) }
private func g<A: View, B: View>(_ a: A, _ b: B) -> TupleView<(A, B)> { TupleView((a, b)) }
private func g<A: View, B: View, C: View>(_ a: A, _ b: B, _ c: C) -> TupleView<(A, B, C)> { TupleView((a, b, c)) }
private func h<A: View, B: View>(_ a: A, _ b: B) -> some View { HStack { g(a, b) } }
private func h<A: View, B: View, C: View>(_ a: A, _ b: B, _ c: C) -> some View { HStack { g(a, b, c) } }
private func v<A: View, B: View>(_ a: A, _ b: B) -> some View { VStack { g(a, b) } }
private func vl<A: View, B: View>(_ a: A, _ b: B) -> some View { VStack(alignment: .leading) { g(a, b) } }
@ViewBuilder private func when<V: View>(_ c: Bool, _ v: @autoclosure () -> V) -> some View { if c { v() } }
@ViewBuilder private func either<A: View, B: View>(_ c: Bool, _ a: @autoclosure () -> A, _ b: @autoclosure () -> B)
    -> some View
{ if c { a() } else { b() } }
@ViewBuilder private func opt<T, V: View>(_ x: T?, @ViewBuilder _ f: (T) -> V) -> some View { if let x { f(x) } }
private func lc<C: View>(_ s: String, _ c: C) -> some View { LabeledContent(s) { c } }
private func lc<C: View, L: View>(_ c: C, _ l: L) -> some View { LabeledContent(content: { c }, label: { l }) }
private func lcv(_ k: String, _ v: String) -> some View { LabeledContent(k, value: v) }
private func tg(_ s: String, _ b: Binding<Bool>) -> some View { Toggle(s, isOn: b) }
private func bt(_ s: String, r: ButtonRole? = nil, _ f: @escaping Fn) -> some View { Button(s, role: r, action: f) }
private func btn<L: View>(_ f: @escaping Fn, _ l: L) -> some View { Button(action: f) { l } }
private func menu<C: View, L: View>(_ l: L, @ViewBuilder _ c: () -> C) -> some View { Menu(content: c, label: { l }) }
private func fsec<C: View>(_ h: String, _ f: String, _ c: C) -> some View {
    Section(content: { c }, header: { t(h) }, footer: { t(f) })
}
private func hsec<C: View, F: View>(_ h: String, _ f: F, _ c: C) -> some View {
    Section(content: { c }, header: { t(h) }, footer: { f })
}
private func addB(_ s: String, _ f: @escaping Fn) -> some View { btn(f, Label(s, systemImage: "plus")) }
@MainActor private func iBtn(_ s: String, _ h: String, _ a: String? = nil, fl: Bool = false, _ f: @escaping Fn)
    -> some View
{
    let b = btn(f, img(s)).help(h).aL(a ?? h)
    return either(fl, b.buttonStyle(.borderless), b)
}
@MainActor private func capText(_ s: String, _ w: Bool = false) -> some View {
    t(s).font(.caption).foregroundStyle(w ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary)).wraps()
}
@MainActor private func warn(_ s: String?) -> some View { opt(s) { capText($0, true) } }
@MainActor private func appIcon(_ sz: CGFloat) -> some View {
    Image(nsImage: appIconImg).resizable().interpolation(.high).scaledToFit().frame(width: sz, height: sz).a0()
}
private func bind<V>(_ g: @escaping MG<V>, _ s: @escaping MS<V>) -> Binding<V> { Binding(get: g, set: s) }
@MainActor private func setBind<E: Hashable>(_ s: Binding<Set<E>>, _ e: E) -> Binding<Bool> {
    bind({ s.wrappedValue.contains(e) }, { s.wrappedValue.set(e, $0) })
}
private func pick<T: Hashable>(_ s: String, _ b: Binding<T>, _ xs: [T], _ f: @escaping (T) -> String) -> some View {
    Picker(s, selection: b) { ForEach(xs, id: \.self) { t(f($0)).tag($0) } }
}
@MainActor private func segRow<V: Hashable>(_ s: String, _ b: Binding<V>, _ xs: [(String, V)]) -> some View {
    let p = Picker(s, selection: b) { ForEach(xs, id: \.1) { t($0.0).tag($0.1) } }
    return lc(s, p.lblH().pickerStyle(.segmented).frame(maxWidth: 220))
}
@MainActor private func np(
    _ s: String, _ v: BI, _ r: ClosedRange<Int>, _ u: String = "min", _ st: Int = 1, _ d: String = "",
    _ ul: Bool = false
) -> some View { NP(cfg: (s, d, r, u, st, ul), v: v) }
@MainActor private func lim(_ s: String, _ v: BI) -> some View { np(s, v, 0...99, "", 1, "", true) }
@MainActor private func volRow(_ s: String, _ a: String, _ v: Binding<Double>) -> some View {
    let pct = v.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
    let lbl = t(pct).font(.callout).muted().mono().frame(minWidth: 36, alignment: .trailing).a0()
    return lc(s, h(Slider(value: v).aL(a).aV(pct), lbl).frame(maxWidth: 220)).aC()
}
@MainActor private func daysPicker(_ d: Binding<Set<ScheduleDay>>) -> some View {
    let bs = ForEach(ScheduleDay.allCases) {
        tg($0.shortName, setBind(d, $0)).toggleStyle(.button).controlSize(.small).aL($0.name)
    }
    return lc("Days", HStack { bs })
}
private func timePicker(_ s: String, _ m: Binding<Int>) -> some View {
    let set: MS<Date> = {
        let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
        m.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
    return DatePicker(s, selection: bind({ Page.minuteDate(m.wrappedValue) }, set), displayedComponents: .hourAndMinute)
}
@MainActor @ViewBuilder private func wellAp(_ a: Binding<WA>, _ f: Bool) -> some View {
    let pos = ForEach(WA.Position.allCases, id: \.self) { t($0.title).tag($0) }
    Picker("Position", selection: a.position) { either(f, t("Near pointer").tag(a.wrappedValue.position), pos) }.dis(f)
    pick("Size", a.size, WA.Size.allCases) { $0.rawValue.capitalized }
}
@MainActor private func wIcon(_ posture: Bool, _ size: CGFloat) -> some View {
    Canvas { c, s in
        let (sc, p): (CGFloat, (Double, Double) -> CGPoint) = (min(s.width, s.height) / 24, CGPoint.init)
        func st(_ d: Path, _ w: CGFloat, _ on: inout GraphicsContext) {
            on.stroke(d, with: .foreground, style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
        }
        go(c.translateBy(x: (s.width - 24 * sc) / 2, y: (s.height - 24 * sc) / 2), c.scaleBy(x: sc, y: sc))
        if !posture {
            let dome = Path { d in
                d.move(to: p(2.4, 10.6))
                d.addCurve(to: p(21.6, 10.6), control1: p(6.4, 4.8), control2: p(17.6, 4.8))
                go(d.addQuadCurve(to: p(2.4, 10.6), control: p(12, 16.8)), d.closeSubpath())
            }
            c.drawLayer { l in go(put(&l.opacity, 0.22), l.fill(dome, with: .foreground)) }
            let lid = Path { go($0.move(to: p(2.4, 10.5)), $0.addQuadCurve(to: p(21.6, 10.5), control: p(12, 17))) }
            st(lid, 2, &c)
            let ls = [[(12.0, 14.3), (12.0, 17.5)], [(7.4, 13.3), (5.9, 16.1)], [(16.6, 13.3), (18.1, 16.1)]]
            for seg in ls { st(Path { $0.addLines(seg.map(p)) }, 1.7, &c) }
        } else {
            let chair = Path { d in
                d.addLines([p(6.4, 8.4), p(6.4, 16.4)])
                go(d.addQuadCurve(to: p(7.8, 17.8), control: p(6.4, 17.8)), d.addLine(to: p(14, 17.8)))
            }
            c.drawLayer { l in go(put(&l.opacity, 0.36), st(chair, 1.75, &l)) }
            let head = Path(ellipseIn: CGRect(x: 9, y: 2.3, width: 4.4, height: 4.4))
            let torso = Path(roundedRect: CGRect(x: 9.1, y: 8, width: 4.1, height: 7.7), cornerRadius: 2.05)
            go(c.fill(head, with: .foreground), c.fill(torso, with: .foreground))
            let limbs = [
                ([(11.3, 14.5), (17.0, 14.5), (17.0, 20.5)], 2.5), ([(11.8, 9.7), (13.8, 12.0), (17.4, 12.0)], 1.85),
            ]
            for (pts, w) in limbs { st(Path { $0.addLines(pts.map(p)) }, w, &c) }
        }
    }.frame(width: size, height: size).a0()
}
struct ReminderSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var rt
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        let sh = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let solid = content.background(Color(nsColor: .windowBackgroundColor), in: sh)
            .overlay(sh.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        let std = either(rt, solid, content.background(.regularMaterial, in: sh))
        #if compiler(>=6.2)
            if #available(macOS 26.0, *), !rt {
                content.glassEffect(.regular, in: .rect(corners: .concentric)).containerShape(sh)
            } else {
                std
            }
        #else
            std
        #endif
    }
}
struct BreakButtonStyle: PrimitiveButtonStyle {
    @Environment(\.accessibilityReduceTransparency) private var rt
    var prominent = false
    @ViewBuilder func makeBody(configuration c: Configuration) -> some View {
        let std = either(prominent, Button(c).buttonStyle(.borderedProminent), Button(c).buttonStyle(.bordered))
        #if compiler(>=6.2)
            if #available(macOS 26.0, *), !rt {
                either(prominent, Button(c).buttonStyle(.glassProminent), Button(c).buttonStyle(.glass))
            } else {
                std
            }
        #else
            std
        #endif
    }
}
private struct DF: View {
    let m: AppModel
    let resetCount: Int
    let cfg: (t: String, p: String, sync: Bool)
    @Binding var v: String
    @Binding var d: String
    var onFocus: Fn?
    @ViewState private var rc = 0
    @FocusState private var ed: Bool
    var body: some View {
        TextField(cfg.t, text: $d, prompt: t(cfg.p)).textFieldStyle(.roundedBorder).focused($ed).onSubmit(commit)
            .onAppear { (rc, d) = (m.settingsResetCount, v) }.onChange(of: v) { if cfg.sync || !ed { d = $0 } }
            .onChange(of: ed) { if $0 { onFocus?() } else if m.settingsResetCount == rc { commit() } }
            .onChange(of: resetCount) { (rc, ed, d) = ($0, false, v) }
            .onDisappear { if ed, m.settingsResetCount == rc { commit() } }
    }
    private func commit() { if d != v { go(put(&v, d), put(&d, v)) } }
}
private struct Sheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let cfg: (title: String, h: CGFloat, edit: Bool, ok: Bool, hint: String?)
    let acts: (rm: Fn, save: Fn, prev: Fn?, noPrev: Bool)
    @ViewBuilder let content: () -> Content
    var body: some View {
        let rm = bt("Remove", r: .destructive) { go(acts.rm(), dismiss()) }
        let pr = opt(acts.prev) { p in btn({ run(p) }, Label("Preview", systemImage: "play.fill")).dis(acts.noPrev) }
        let ca = bt("Cancel", r: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        let sv = bt("Save") { go(run(acts.save), dismiss()) }.dis(!cfg.ok).keyboardShortcut(.defaultAction)
        let ttl = t(cfg.title).font(.headline).aT().scenePadding(.horizontal)
        let frm = Form(content: content).formStyle(.grouped).frame(minHeight: cfg.h)
        let btns = h(g(when(cfg.edit, rm), Spacer(), pr), ca, sv).scenePadding(.horizontal)
        let bot = g(opt(cfg.hint) { t($0).cap().scenePadding(.horizontal) }, btns)
        vl(g(ttl, frm), bot).scenePadding(.vertical).frame(minWidth: 468)
    }
    private func run(_ f: Fn) { go(NSApp?.keyWindow?.endFieldEditing() ?? (), f()) }
}
private struct NP: View {
    let cfg: (t: String, d: String, r: ClosedRange<Int>, u: String, st: Int, ul: Bool)
    @Binding var v: Int
    @FocusState private var foc: Bool
    var body: some View {
        let (title, d, r, u, st, ul) = cfg
        let (lbl, fmt) = (u.isEmpty ? title : "\(title), \(u)", ul ? Self.limitFmt : Self.fmt)
        let tf = TextField(lbl, value: $v, formatter: fmt).textFieldStyle(.roundedBorder).lblH()
            .multilineTextAlignment(.trailing).mono().frame(minWidth: ul ? 74 : 48, maxWidth: ul ? nil : 48)
            .focused($foc).onSubmit(clamp).onChange(of: foc) { if !$0 { clamp() } }.onChange(of: v) { _ in clamp() }
        let stp = Stepper(lbl, value: $v, in: r, step: st).lblH().aV(fmt.string(for: v) ?? "\(v)")
        let row = h(tf, when(!u.isEmpty, t(u).font(.callout).muted().fz().a0()), stp)
        lc(row.fixedSize(horizontal: true, vertical: false), vl(t(title), when(!d.isEmpty, capText(d))).wraps()).aC()
    }
    private func clamp() { if !cfg.r.contains(v) { v = min(cfg.r.upperBound, max(cfg.r.lowerBound, v)) } }
    private static let (fmt, limitFmt) = (makeFmt(), makeFmt("Unlimited"))
    private static func makeFmt(_ zero: String? = nil) -> NumberFormatter {
        tap(NumberFormatter()) { ($0.numberStyle, $0.allowsFloats, $0.zeroSymbol) = (.none, false, zero) }
    }
}
@MainActor private final class BgState: ObservableObject {
    struct Key: Equatable {
        let theme: String
        let blur: Double
        let imageID: ObjectIdentifier?
        let path: String?
    }
    private let isSample: Bool
    private var last: Key
    private var thumb: (id: ObjectIdentifier, path: String?, img: NSImage)?
    private var sub: AnyCancellable?
    init(_ m: AppModel, isSample: Bool) {
        (self.isSample, last) = (isSample, Self.key(m))
        sub = watchModel(m) { [weak self, weak m] in
            guard let self, let m else { return }
            let next = Self.key(m)
            if next != self.last { go(self.objectWillChange.send(), put(&self.last, next)) }
        }
    }
    private static func key(_ m: AppModel) -> Key {
        let th = m.settings.breakTheme
        let id = th == "blurImage" ? m.breakImage.map(ObjectIdentifier.init) : nil
        return Key(theme: th, blur: m.settings.breakImageBlurRadius, imageID: id, path: m.settings.breakImagePath)
    }
    func displayImage(for m: AppModel) -> NSImage? {
        guard m.settings.breakTheme == "blurImage", let img = m.breakImage else { return ret(put(&thumb, nil), nil) }
        guard isSample else { return img }
        let (id, path) = (ObjectIdentifier(img), m.settings.breakImagePath)
        if let t = thumb, t.id == id, t.path == path { return t.img }
        let out = Self.thumbnail(for: img, path: path, maxPixels: 600)
        return ret(put(&thumb, (id, path, out)), out)
    }
    private static func thumbnail(for img: NSImage, path: String?, maxPixels: Int) -> NSImage {
        if let path, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let pw = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let ph = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if pw > 0, ph > 0, max(pw, ph) <= maxPixels { return img }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return img }
        let (w, h) = (cg.width, cg.height)
        guard max(w, h) > maxPixels else { return img }
        let sc = CGFloat(maxPixels) / CGFloat(max(w, h))
        let (tw, th) = (max(1, Int((CGFloat(w) * sc).rounded())), max(1, Int((CGFloat(h) * sc).rounded())))
        guard
            let ctx = CGContext(
                data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: tw, height: th)) } ?? img
    }
}
private struct BreakBgContent: View, Equatable {
    let theme: String
    let image: NSImage?
    let imageID: ObjectIdentifier?
    let blurRadius: CGFloat
    let isSample: Bool
    let reduceTransparency: Bool
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.theme == rhs.theme && lhs.imageID == rhs.imageID && lhs.blurRadius == rhs.blurRadius
            && lhs.isSample == rhs.isSample && lhs.reduceTransparency == rhs.reduceTransparency
    }
    var body: some View {
        let r = blurRadius
        let cols: [Color] = [Color(.sRGB, red: 0.58, green: 0.76, blue: 0.84), .gray, .indigo]
        let grad = LinearGradient(colors: cols, startPoint: .topLeading, endPoint: .bottomTrailing)
        Group {
            if theme == "blurImage", let img = image {
                GeometryReader { g in
                    let (w, h) = (g.size.width, g.size.height)
                    let base = Image(nsImage: img).resizable().scaledToFill()
                    if r > 0 {
                        base.frame(width: w + r * 3, height: h + r * 3)
                            .blur(radius: r, opaque: true).position(x: w / 2, y: h / 2)
                    } else {
                        base.frame(width: w, height: h).position(x: w / 2, y: h / 2)
                    }
                }.clipped()
            } else {
                either(isSample, grad, DeskBlur())
            }
        }.overlay(.black.opacity(0.58)).allowsHitTesting(false).a0()
    }
}
struct BreakBackgroundView: View, Equatable {
    let model: AppModel
    let isSample: Bool
    @StateObject private var state: BgState
    @Environment(\.accessibilityReduceTransparency) private var rt
    init(model: AppModel, isSample: Bool = false) {
        (self.model, self.isSample) = (model, isSample)
        _state = StateObject(wrappedValue: BgState(model, isSample: isSample))
    }
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.isSample == rhs.isSample
    }
    var body: some View {
        let img = state.displayImage(for: model)
        BreakBgContent(
            theme: model.settings.breakTheme, image: img, imageID: img.map(ObjectIdentifier.init),
            blurRadius: CGFloat(model.settings.breakImageBlurRadius), isSample: isSample, reduceTransparency: rt
        ).equatable()
    }
}
private struct DeskBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        tap(NSVisualEffectView()) {
            ($0.material, $0.blendingMode, $0.state) = (.fullScreenUI, .behindWindow, .active)
            $0.appearance = NSAppearance(named: .darkAqua)
        }
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
@MainActor private func breakCountdownText(_ secs: Int, _ sm: Bool, _ anim: Bool) -> some View {
    t(timeString(secs)).font(.system(size: sm ? 54 : 88, weight: .light, design: .rounded)).mono()
        .lineLimit(1).minimumScaleFactor(0.5).layoutPriority(1).aL("Time remaining")
        .aV(spokenDuration(secs)).numAnim(secs, anim)
}
private struct BreakCountdownLeaf: View {
    let model: AppModel
    let small, animate: Bool
    @StateObject private var watch: Watch<Int>
    init(model: AppModel, small: Bool, animate: Bool) {
        (self.model, self.small, self.animate) = (model, small, animate)
        _watch = StateObject(wrappedValue: Watch(model) { $0.engine.remainingSeconds })
    }
    var body: some View { breakCountdownText(model.engine.remainingSeconds, small, animate) }
}
private struct BreakEscapeHintLeaf: View {
    let model: AppModel
    let hold: Bool
    let isPreviewing: Bool
    let reduceMotion: Bool
    let contrast: ColorSchemeContrast
    @StateObject private var watch: Watch<Bool>
    init(model: AppModel, hold: Bool, isPreviewing: Bool, reduceMotion: Bool, contrast: ColorSchemeContrast) {
        (self.model, self.hold, self.isPreviewing, self.reduceMotion, self.contrast) = (
            model, hold, isPreviewing, reduceMotion, contrast
        )
        _watch = StateObject(wrappedValue: Watch(model) { $0.escapeArmed })
    }
    var body: some View {
        let armed = model.escapeArmed
        let esc = "Press Esc \(armed ? "again" : "twice") to \(hold ? "end" : "skip")"
        let hint = isPreviewing ? "Esc to close preview" : esc
        t(hint).font(.callout.weight(armed ? .semibold : .regular)).foregroundStyle(.white)
            .opacity(armed || contrast == .increased ? 1 : 0.8)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: armed)
    }
}
struct BreakOverlayView: View {
    private enum OverlayKey: Equatable {
        case sample(Bool, Bool, String, String, Int, Int)
        case live(Bool, BreakKind, BreakKind, Bool, Bool, Bool, Bool, String, Bool, Int)
    }
    let model: AppModel
    var sampleKind: BreakKind?
    @StateObject private var watch: Watch<OverlayKey>
    @Environment(\.accessibilityReduceMotion) private var rm
    @Environment(\.colorSchemeContrast) private var contrast
    init(model: AppModel, sampleKind: BreakKind? = nil) {
        (self.model, self.sampleKind) = (model, sampleKind)
        let isSample = sampleKind != nil
        _watch = StateObject(wrappedValue: Watch(model) { Self.key($0, isSample: isSample) })
    }
    private static func key(_ m: AppModel, isSample: Bool) -> OverlayKey {
        let s = m.settings
        if isSample {
            return .sample(
                m.bp.showsClock, m.bp.showsTitle, s.breakMessage, m.bp.longBreakMessage,
                s.breakDurationSeconds, s.longBreakDurationMinutes)
        }
        let kind = m.isPreviewing ? m.previewBreakKind : m.engine.currentBreakKind
        let defS = kind == .long ? s.longBreakDurationMinutes * 60 : s.breakDurationSeconds
        return .live(
            m.isPreviewing, m.previewBreakKind, m.engine.currentBreakKind, m.engine.isHoldingCompletedBreak,
            m.engine.isStrictBreak, m.bp.showsClock, m.bp.showsTitle, m.displayBreakMessage, m.canSnooze, defS)
    }
    var body: some View {
        let (m, live, s) = (model, sampleKind == nil && !model.isPreviewing, model.settings)
        let kind = sampleKind ?? (m.isPreviewing ? m.previewBreakKind : m.engine.currentBreakKind)
        let (hold, strict) = (live && m.engine.isHoldingCompletedBreak, live && m.engine.isStrictBreak)
        let defS = kind == .long ? s.longBreakDurationMinutes * 60 : s.breakDurationSeconds
        let sMsg = kind == .long ? m.bp.longBreakMessage : s.breakMessage
        let msg = hold ? "Break complete" : (sampleKind == nil ? m.displayBreakMessage : sMsg)
        GeometryReader { geo in
            let (sm, w) = (geo.size.height < 500, min(960, geo.size.width))
            let clock = TimelineView(.everyMinute) { ctx in
                let time = Text(ctx.date, format: .dateTime.hour().minute())
                Label(title: { time.mono() }, icon: { img("clock") }).font(sm ? .title2 : .title).fontWeight(.medium)
                    .foregroundStyle(.white).accessibilityElement(children: .ignore).aL("Current time")
                    .accessibilityValue(time)
            }.padding(.top).mH(.top)
            let mid = VStack {
                when(strict, Label("Strict break", systemImage: "lock.fill").font(sm ? .headline : .title3))
                if hold || m.bp.showsTitle {
                    t(msg).font(.system(size: min(sm ? 38 : 56, w * 0.075), weight: .medium))
                        .multilineTextAlignment(.center).lineLimit(sm ? 4 : 6).minimumScaleFactor(0.35).aT()
                }
                if !hold {
                    if live {
                        BreakCountdownLeaf(model: m, small: sm, animate: !rm)
                    } else {
                        breakCountdownText(defS, sm, false)
                    }
                }
            }.frame(width: w).foregroundStyle(.white)
            let hintV = BreakEscapeHintLeaf(
                model: m, hold: hold, isPreviewing: m.isPreviewing, reduceMotion: rm, contrast: contrast)
            let bot = either(
                !strict && sampleKind == nil, v(actions(sm, hold), hintV).wraps().mH(.bottom), Spacer().mH())
            v(either(m.bp.showsClock, clock, Spacer().mH()), g(mid, bot)).mInf()
        }.scenePadding().background {
            BreakBackgroundView(model: m, isSample: sampleKind != nil).equatable().ignoresSafeArea()
        }
    }
    @ViewBuilder private func actions(_ sm: Bool, _ hold: Bool) -> some View {
        let snz = bt("Snooze 5 min") { model.snooze(minutes: 5) }.aL("Snooze for 5 minutes").dis(!model.canSnooze)
        let endB = bt("End Break") { model.endHeldBreak() }
        let live = either(hold, endB, g(snz, bt("Skip Break") { model.skipBreak() }))
        let row = HStack { either(model.isPreviewing, bt("Close Preview") { model.closePreview() }, live) }
            .buttonStyle(BreakButtonStyle()).environment(\.colorScheme, .dark)
        #if compiler(>=6.2)
            if #available(macOS 26, *) {
                GlassEffectContainer { row.controlSize(sm ? .regular : .extraLarge) }
            } else {
                row.controlSize(sm ? .regular : .large)
            }
        #else
            row.controlSize(sm ? .regular : .large)
        #endif
    }
}
private struct HeadsUpLeaf: View {
    private struct Key: Equatable {
        let title, symbol, spoken: String
        let secs: Int
        let canSnooze: Bool
    }
    let model: AppModel
    let onCorner: (CGFloat) -> Void
    @StateObject private var watch: Watch<Key>
    init(model: AppModel, onCorner: @escaping (CGFloat) -> Void) {
        (self.model, self.onCorner) = (model, onCorner)
        _watch = StateObject(wrappedValue: Watch(model) { Self.key($0) })
    }
    private static func key(_ m: AppModel) -> Key {
        let st = m.timerStatus()
        return Key(
            title: st.title, symbol: st.symbol, spoken: st.spokenSummary, secs: m.engine.remainingSeconds,
            canSnooze: m.canSnooze)
    }
    var body: some View {
        let (st, secs) = (model.timerStatus(), model.engine.remainingSeconds)
        let ttl = t(secs > 0 ? "\(st.title) in \(secs)s" : st.title).font(.title3.weight(.semibold)).mono()
        let snz = ControlGroup {
            ForEach([1, 5, 15], id: \.self) { m in
                bt("+\(m) min") { model.snooze(minutes: m) }.aL("Snooze for \(spokenDuration(m * 60))")
            }
        }.dis(!model.canSnooze)
        let bot = h(snz, bt("Start Now") { model.startNextBreak() }.pBtn()).controlSize(.large)
            .onGeometryChange(for: CGFloat.self, of: WellnessReminderView.corner, action: onCorner)
        let txt = vl(ttl.aL(st.spokenSummary).aT(), t("Starts after 3 seconds without input.").font(.subheadline))
        vl(h(img(st.symbol).font(.title).a0(), txt), bot).fz()
    }
}
struct WellnessReminderView: View {
    private struct RemKey: Equatable {
        let headsUp: Bool
        let kind: ReminderKind
        let app: WA
    }
    let model: AppModel
    @StateObject private var watch: Watch<RemKey>
    @ViewState private var r = ViewSpacing.standardDistance(along: .horizontal)
    init(model: AppModel) {
        self.model = model
        _watch = StateObject(
            wrappedValue: Watch(model) {
                RemKey(
                    headsUp: $0.isShowingHeadsUp && !$0.isReminderPreview, kind: $0.reminderKind,
                    app: $0.wellnessAppearance(for: $0.reminderKind))
            })
    }
    var body: some View {
        let body = either(model.isShowingHeadsUp && !model.isReminderPreview, headsUp, card).padding()
        body.coordinateSpace(name: "reminder").modifier(ReminderSurface(cornerRadius: r)).padding()
            .environment(\.controlActiveState, .key)
    }
    private var headsUp: some View { HeadsUpLeaf(model: model) { r = $0 } }
    @Sendable nonisolated static func corner(_ p: GeometryProxy) -> CGFloat {
        let f = p.frame(in: .named("reminder"))
        return f.minX + f.height / 2
    }
    private var card: some View {
        let kind = model.reminderKind
        let sc = model.wellnessAppearance(for: kind).size.scale
        let custom: Bool = if case .custom = kind { true } else { false }
        let icon = Group {
            switch kind {
            case .custom(let c): img(c.resolvedIcon).font(.system(size: 20 * sc)).a0()
            case .posture: wIcon(true, 22 * sc)
            case .blink, .headsUp: wIcon(false, 22 * sc)
            }
        }.onGeometryChange(for: CGFloat.self, of: Self.corner) { r = $0 }
        let msg = t(kind.message).font(.system(size: 14 * sc, weight: .medium)).wraps()
        return h(icon, msg).frame(maxWidth: custom ? 320 * sc : nil).fixedSize(horizontal: !custom, vertical: true).aX()
    }
}
struct DashboardView: View {
    let model: AppModel
    @StateObject private var watch: Watch<String>
    init(model: AppModel) {
        self.model = model
        _watch = StateObject(wrappedValue: Watch(model) { $0.selectedPage })
    }
    static let pages: [(id: String, title: String, symbol: String)] = [
        ("general", "General", "gearshape"), ("breaks", "Breaks", "cup.and.saucer"),
        ("wellness", "Wellness Reminders", "leaf"), ("pauses", "Automation", "bolt"),
        ("shortcuts", "Keyboard Shortcuts", "command"), ("insights", "Activity", "chart.xyaxis.line"),
        ("about", "About", "info.circle"),
    ]
    var body: some View { Page(m: model).id(model.selectedPage).formStyle(.grouped).toggleStyle(.switch).mInf() }
}
struct DashboardSidebarView: View {
    let model: AppModel
    @StateObject private var watch: Watch<String>
    @FocusState private var foc: Bool
    init(model: AppModel) {
        self.model = model
        _watch = StateObject(wrappedValue: Watch(model) { $0.selectedPage })
    }
    var body: some View {
        let hdr = h(appIcon(28), t("Wink").font(.title3.weight(.semibold)).aT()).padding([.horizontal, .top])
        let sel = bind({ model.selectedPage }, { model.selectedPage = $0 })
        let list = List(selection: sel) {
            ForEach(DashboardView.pages, id: \.id) { Label($0.title, systemImage: $0.symbol).lineLimit(1).tag($0.id) }
        }.listStyle(.sidebar).scrollContentBackground(.hidden).focused($foc).task { foc = true }
        vl(hdr, list)
    }
}
private struct FocusOverviewView: View {
    private struct Key: Equatable {
        let title, symbol, spoken: String
        let seconds: Int?
        let detail: String?
        let phase: SessionPhase
        let hasActive, isHolding, isStrict, isManual, canCustom, canRestart, isStopped, isPreviewing: Bool
        let plannedTitle: String?
    }
    let m: AppModel
    @StateObject private var watch: Watch<Key>
    @Environment(\.accessibilityReduceMotion) private var rm
    init(m: AppModel) {
        self.m = m
        _watch = StateObject(wrappedValue: Watch(m, Self.key))
    }
    private static func key(_ m: AppModel) -> Key {
        let st = m.timerStatus()
        return Key(
            title: st.title, symbol: st.symbol, spoken: st.spokenSummary, seconds: st.seconds, detail: st.detail,
            phase: m.engine.phase, hasActive: m.engine.hasActiveBreak, isHolding: m.engine.isHoldingCompletedBreak,
            isStrict: m.engine.isStrictBreak, isManual: m.isManuallyPaused, canCustom: m.canStartCustomBreak,
            canRestart: m.canRestartCycle, isStopped: m.isStopped, isPreviewing: m.isPreviewing,
            plannedTitle: m.canStartCustomBreak ? m.plannedBreakActionTitle : nil)
    }
    var body: some View {
        let st = m.timerStatus()
        let ttl = m.engine.phase == .focusing && st.seconds != nil ? "Next \(st.title.lowercased())" : st.title
        let head = vl(t(ttl).font(.headline), opt(st.detail) { t($0).muted().wraps() })
        let cd = opt(st.seconds) {
            t(timeString($0)).font(.system(.largeTitle, design: .rounded).weight(.medium)).mono().fz().numAnim($0, !rm)
        }
        let pM = Menu("Pause") {
            ForEach(PauseOption.allCases, id: \.self) { o in
                g(when(o == .untilResumed, Divider()), bt(o.title) { m.pause(for: o) })
            }
        }.fz()
        let mM = menu(img("ellipsis.circle")) {
            when(m.isManuallyPaused && m.canStartCustomBreak, bt("Take an Eye Break") { m.startBreak() })
            opt(m.canStartCustomBreak ? m.plannedBreakActionTitle : nil) { bt($0) { m.startNextBreak() } }
            bt("Restart Timer") { m.restartCycle() }.dis(!m.canRestartCycle)
            bt("Turn Off Reminders") { m.setRemindersEnabled(false) }
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fz().help("More timer actions").aL("More timer actions")
        let eyeB = when(m.canStartCustomBreak, bt("Take an Eye Break") { m.startBreak() }.pBtn())
        let skB = either(m.engine.hasActiveBreak, bt("Skip Break") { m.skipBreak() }, eyeB)
        let prim = either(m.isManuallyPaused, bt("Resume") { m.resume() }.pBtn(), skB)
        let norm = g(prim, when(!m.isManuallyPaused, pM), g(Spacer(), mM))
        let startB = bt("Start Reminders") { m.setRemindersEnabled(true) }.pBtn()
        let off = either(m.isStopped && !m.engine.hasActiveBreak, startB, norm)
        let hold = either(m.engine.isHoldingCompletedBreak, bt("End Break") { m.endHeldBreak() }.pBtn(), off)
        let acts = HStack { either(m.isPreviewing, bt("Close Preview") { m.closePreview() }, hold) }.controlSize(.large)
        let top = h(img(st.symbol).font(.title).foregroundStyle(.tint).a0(), head, g(Spacer(), cd))
            .aI(st.spokenSummary, st.detail ?? "").aT()
        vl(top, when(!m.engine.isStrictBreak, acts))
    }
}
@MainActor private final class InsightsStore: ObservableObject {
    typealias Usage = (id: String, name: String, seconds: TimeInterval)
    typealias DayN = (date: Date, completed: Int)
    struct Key: Equatable {
        let selected: Date?
        let today: Date
        let calID: Calendar.Identifier
        let tzSec: Int
        let recCount: Int
        let recFirst, recLast: UUID?
        let recordST, recordApp, stEmpty: Bool
        let dayTotalSec, dayAppCount, daySiteCount: Int
    }
    struct Snap {
        let cal: Calendar
        let today, date: Date
        let total: TimeInterval
        let completed, rested, skipped, wkTot: Int
        let week: [DayN]
        let recent: [BreakRecord]
        let apps, sites: [Usage]
        let isEmpty: Bool
    }
    private weak var model: AppModel?
    private var selected: Date?
    private var dayEnd: Date?
    private var lastKey: Key
    private(set) var snap: Snap
    private var sub: AnyCancellable?
    init(_ m: AppModel) {
        model = m
        (lastKey, snap, dayEnd) = Self.build(m, selected: nil)
        sub = watchModel(m) { [weak self] in self?.refreshNow() }
    }
    func selectDay(_ d: Date?) { go(put(&selected, d), refreshNow()) }
    func refreshNow() {
        guard let m = model else { return }
        let k = Self.key(m, selected: selected, cachedToday: lastKey.today, dayEnd: dayEnd, last: lastKey)
        if k != lastKey {
            objectWillChange.send()
            (lastKey, snap, dayEnd) = Self.build(m, selected: selected)
        }
    }
    private static func key(
        _ m: AppModel, selected: Date?, cachedToday: Date?, dayEnd: Date?, last: Key?
    ) -> Key {
        let (cal, now) = (Calendar.current, Date())
        let tzSec = cal.timeZone.secondsFromGMT(for: now)
        let today: Date =
            if let ct = cachedToday, let de = dayEnd, let last, now >= ct, now < de,
                cal.identifier == last.calID, tzSec == last.tzSec
            { ct } else { cal.startOfDay(for: now) }
        let date = min(selected ?? today, today)
        let log = m.screenTime.log.day(containing: date, calendar: cal)
        return Key(
            selected: selected, today: today, calID: cal.identifier, tzSec: tzSec,
            recCount: m.records.count, recFirst: m.records.first?.id, recLast: m.records.last?.id,
            recordST: m.settings.recordScreenTime, recordApp: m.settings.recordAppUsage,
            stEmpty: m.screenTime.log.isEmpty, dayTotalSec: Int(log.total), dayAppCount: log.applications.count,
            daySiteCount: log.websites.count)
    }
    private static func rank(_ entries: [Usage]) -> [Usage] {
        entries.sorted {
            $0.seconds == $1.seconds
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.seconds > $1.seconds
        }
    }
    private static func build(_ m: AppModel, selected: Date?) -> (Key, Snap, Date?) {
        let cal = Calendar.current
        let k = key(m, selected: selected, cachedToday: nil, dayEnd: nil, last: nil)
        let (today, date) = (k.today, min(selected ?? k.today, k.today))
        let log = m.screenTime.log.day(containing: date, calendar: cal)
        let week: [DayN] = (0..<7).reversed().compactMap { o in
            cal.date(byAdding: .day, value: -o, to: today).map { ($0, m.completedCount(on: $0)) }
        }
        let s = Snap(
            cal: cal, today: today, date: date, total: log.total, completed: m.completedCount(on: date),
            rested: m.restedSeconds(on: date), skipped: m.skippedCount(on: date),
            wkTot: week.reduce(0) { $0 + $1.completed }, week: week, recent: m.recentBreaks(on: date),
            apps: rank(log.applications.values.map { ($0.id, $0.name, $0.seconds) }),
            sites: rank(log.websites.map { ($0.key, $0.key, $0.value) }),
            isEmpty: m.records.isEmpty && m.screenTime.log.isEmpty)
        return (k, s, cal.dateInterval(of: .day, for: today)?.end)
    }
}
private struct InsightsView: View {
    private typealias Usage = InsightsStore.Usage
    private typealias DayN = InsightsStore.DayN
    let m: AppModel
    @StateObject private var store: InsightsStore
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var cf = false
    init(m: AppModel) {
        self.m = m
        _store = StateObject(wrappedValue: InsightsStore(m))
    }
    var body: some View {
        let sn = store.snap
        let (cal, today, date, total) = (sn.cal, sn.today, sn.date, sn.total)
        let (completed, skipped) = (sn.completed, sn.skipped)
        let step = { (d: Int) in if let x = cal.date(byAdding: .day, value: d, to: date) { selectDay(x, today, cal) } }
        let dB = bind({ date }, { selectDay($0, today, cal) })
        let pkr = DatePicker("Activity date", selection: dB, in: ...today, displayedComponents: .date).lblH().fz()
        let prevB = dayBtn("Previous day", "chevron.left") { step(-1) }
        let nextB = dayBtn("Next day", "chevron.right") { step(1) }.dis(date == today)
        let hd = dateHeading(date, today, cal).font(.title2.weight(.semibold)).aT()
        let nav = h(g(hd, Spacer()), prevB, g(pkr, nextB))
        let fOk = total > 0 || m.settings.recordScreenTime
        let stats = HStack(alignment: .top) {
            g(metric("Completed", "\(completed)"), metric("Rest time", dur(TimeInterval(sn.rested))))
            g(metric("Ended early", "\(skipped)"), when(fOk, metric("Focused time", dur(total))))
        }
        let noAct = t(date == today ? "No breaks yet today." : "No breaks recorded on this day.").muted()
        Section { vl(nav, either(completed + skipped == 0 && total == 0, noAct, stats)) }
        when(sn.wkTot > 0, weeklyBreaks(sn.week, sn.wkTot, date, today, cal))
        if !sn.recent.isEmpty {
            Section("Recent breaks") {
                ForEach(sn.recent) { r in
                    let def = r.kind == .long ? ("Long break", "figure.walk") : ("Eye break", "eye")
                    let (pT, cT) = (("Planned break", "calendar"), ("Custom break", "timer"))
                    let (ttl, sym) = r.source == .planned ? pT : r.source == .custom ? cT : def
                    let icon = img(sym).foregroundStyle(r.completed ? Color.accentColor : .secondary).frame(width: 21)
                        .a0()
                    let left = vl(t(r.title ?? ttl), Text(r.date, format: .dateTime.hour().minute()).cap())
                    let dStr = dur(TimeInterval(r.durationSeconds))
                    let durT = t(dStr).font(.subheadline.weight(.medium).monospacedDigit())
                    let rLbl = r.completed ? "Completed" : "Ended early"
                    let right = VStack(alignment: .trailing) { g(durT, t(rLbl).cap()) }
                    h(h(icon, left), Spacer(), right.fixedSize(horizontal: true, vertical: false)).aX()
                }
            }
        }
        if !sn.apps.isEmpty { Section("Foreground apps") { usageRanking(sn.apps, total, "More apps") } }
        if !sn.sites.isEmpty { Section("Websites") { usageRanking(sn.sites, total, "More websites") } }
        let clrMsg =
            "This permanently deletes your break history and saved screen time, including app and website activity."
        let clrB = bt("Clear History…", r: .destructive) { cf = true }.dis(sn.isEmpty)
        let recST = bind({ m.settings.recordScreenTime }, { m.settings.recordScreenTime = $0 })
        let recApp = bind({ m.settings.recordAppUsage }, { m.settings.recordAppUsage = $0 })
        let actR = g(
            tg("Record focused screen time", recST),
            tg("Include foreground app names", recApp).dis(!m.settings.recordScreenTime), clrB)
        fsec("Activity data", "Activity stays on this Mac. Screen time is saved for 90 days.", actR)
            .cAlert("Clear all activity history?", $cf, "Clear History", true, clrMsg) {
                go(m.clearHistory(), store.selectDay(nil))
            }
            .onNotif(.NSCalendarDayChanged) { store.refreshNow() }
    }
    private func selectDay(_ d: Date, _ today: Date, _ cal: Calendar) {
        let day = min(cal.startOfDay(for: d), today)
        store.selectDay(day == today ? nil : day)
    }
    private func dateHeading(_ d: Date, _ today: Date, _ cal: Calendar) -> Text {
        if d == today { return t("Today") }
        if cal.isDateInYesterday(d) { return t("Yesterday") }
        let dt = Date.FormatStyle.dateTime
        if let w = cal.date(byAdding: .day, value: -6, to: today), d >= w { return Text(d, format: dt.weekday(.wide)) }
        let fmt = dt.weekday(.abbreviated).month(.abbreviated).day()
        return cal.isDate(d, equalTo: today, toGranularity: .year) ? Text(d, format: fmt) : Text(d, format: fmt.year())
    }
    private func dayBtn(_ l: String, _ sym: String, _ f: @escaping Fn) -> some View {
        btn(f, img(sym).frame(width: 12)).controlSize(.small).help(l).aL(l)
    }
    private func metric(_ l: String, _ val: String) -> some View {
        let num = t(val).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        return vl(num, t(l).cap()).frame(maxWidth: .infinity, alignment: .leading).aI(l, val)
    }
    private func weeklyBreaks(_ week: [DayN], _ total: Int, _ sel: Date, _ today: Date, _ cal: Calendar) -> some View {
        let step = max(1, ((week.map(\.completed).max() ?? 0) + 3) / 4)
        let (limit, days, xFmt) = (step * 4, week.map(\.date), Date.FormatStyle.dateTime.weekday(.abbreviated))
        let cLbl = "Completed breaks over the last seven days"
        let chart = Chart(week, id: \.date) { d in
            let op = d.date == sel ? 1 : (contrast == .increased ? 0.65 : 0.45)
            let cnt = d.completed == 1 ? "1 completed break" : "\(d.completed) completed breaks"
            BarMark(x: .value("Day", d.date, unit: .day), y: .value("Completed breaks", d.completed))
                .foregroundStyle(Color.accentColor.opacity(op))
                .accessibilityLabel(Text(d.date, format: .dateTime.weekday(.wide).month().day()))
                .accessibilityValue(cnt + (d.date == sel ? ", selected" : ""))
        }.chartYScale(domain: 0...limit)
            .chartXAxis { AxisMarks(values: days) { AxisValueLabel(format: xFmt, centered: true) } }
            .chartYAxis {
                AxisMarks(position: .leading, values: Array(stride(from: 0, through: limit, by: step))) {
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartOverlay { pr in
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle()).onTapGesture { chartTap(pr, geo, $0, week, today, cal) }
                }.a0()
            }.frame(height: 126).aC().aL(cLbl).help("Select a day to see its activity.")
        return Section("Last 7 days") { vl(lcv("Completed breaks", "\(total)"), chart) }
    }
    private func chartTap(_ pr: ChartProxy, _ g: GeometryProxy, _ loc: CGPoint, _ wk: [DayN], _ td: Date, _ c: Calendar)
    {
        let p: CGRect?
        if #available(macOS 14, *) { p = pr.plotFrame.map { g[$0] } } else { p = g[pr.plotAreaFrame] }
        guard let p, p.contains(loc), let d: Date = pr.value(atX: loc.x - p.minX),
            wk.contains(where: { c.isDate($0.date, inSameDayAs: d) })
        else { return }
        selectDay(d, td, c)
    }
    @ViewBuilder private func usageRanking(_ ranked: [Usage], _ total: TimeInterval, _ more: String) -> some View {
        ForEach(ranked.prefix(4), id: \.id) { usageRow($0, total) }
        if ranked.count > 4 {
            let rest = ranked.dropFirst(4)
            DisclosureGroup("\(more) (\(ranked.count - 4))") { ForEach(rest, id: \.id) { usageRow($0, total) } }
        }
    }
    private func usageRow(_ e: Usage, _ total: TimeInterval) -> some View {
        let bar = ProgressView(value: min(max(e.seconds / max(total, 1), 0), 1)).frame(width: 70).a0()
        let txt = t(dur(e.seconds)).font(.callout.monospacedDigit()).muted().frame(minWidth: 92, alignment: .trailing)
        return lc(h(bar, txt), t(e.name).tHelp(e.name)).aX()
    }
    private func dur(_ s: TimeInterval) -> String {
        Swift.Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2))
    }
}
private struct Page: View {
    private typealias CM = CalendarPauseMonitor
    private typealias BC = BrowserConnection
    private typealias CW = CustomWellnessReminder
    private typealias BS = BreakSoundSettings
    private typealias PB = PlannedBreak
    private typealias SA = ShortcutAction
    private enum PageKey: Equatable {
        case none
        case general(AppSettings, String?, Bool, Bool, Bool, Bool, String?, Int)
        case breaks(AppSettings)
        case wellness(AppSettings, Bool)
        case pauses(AppSettings, RecordingAwareness, String?, Int)
        case shortcuts([String: ShortcutBinding], Set<ShortcutAction>)
    }
    let m: AppModel
    @StateObject private var watch: Watch<PageKey>
    @ViewState private var ui:
        (
            cf: Bool, err: String?, k: BreakKind, displays: [(id: String, name: String)], d0: String, d1: String,
            p: PB?, w: CW?, sm: (a: SA, t: String)?
        )
    @ViewState private var cal: (ok: Bool, ask: Bool, req: Bool, tok: Int, c: [PauseCalendar])
    @ViewState private var appNames: [String: String]
    @ViewState private var br = (b: SupportedBrowser.chrome, st: BrowserRegistrationStatus.notConnected, dom: false)
    init(m: AppModel) {
        let pg = m.selectedPage
        let isGen = !["breaks", "wellness", "pauses", "shortcuts", "insights", "about"].contains(pg)
        self.m = m
        _watch = StateObject(wrappedValue: Watch(m) { Self.key($0, pg: pg, isGen: isGen) })
        _ui = ViewState(
            initialValue: (
                false, nil, .short, isGen ? Self.displayChoices() : [], "", "", nil, nil, nil
            ))
        _cal = ViewState(
            initialValue: (
                pg == "pauses" ? CM.hasAccess : false, pg == "pauses" ? CM.canRequestAccess : false, false, 0, []
            ))
        _appNames = ViewState(initialValue: pg == "pauses" ? Self.resolveAppNames(m.settings.excludedBundleIDs) : [:])
    }
    private static func key(_ m: AppModel, pg: String, isGen: Bool) -> PageKey {
        switch pg {
        case "about", "insights": .none
        case "breaks": .breaks(m.settings)
        case "wellness": .wellness(m.settings, m.noRemPrev)
        case "pauses": .pauses(m.settings, m.recordingAwareness, m.breakShortcutResult, m.settingsResetCount)
        case "shortcuts": .shortcuts(m.settings.globalShortcuts, m.unavailableShortcuts)
        default:
            .general(
                m.settings, m.launchAtLoginError, m.isPreviewing, m.isQuietForRecording, m.engine.phase == .resting,
                m.settings.breakImagePath != nil && m.breakImage != nil, m.breakImageError, m.settingsResetCount)
        }
    }
    private var s: Binding<AppSettings> { bind({ m.settings }, { m.settings = $0 }) }
    private var ms: AppSettings { m.settings }
    private var pg: String { m.selectedPage }
    private var isGen: Bool { !["breaks", "wellness", "pauses", "shortcuts", "insights", "about"].contains(pg) }
    @ViewBuilder var body: some View {
        if pg == "about" {
            let ver = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map {
                "Version \($0)"
            }
            let sub = t(ver ?? "Development build").font(.subheadline.monospacedDigit()).muted()
            let lnk = Link("Wink on GitHub", destination: URL(string: "https://github.com/phucisstupid/wink")!)
            let desc = g(t("An independent eye break reminder for macOS.").muted(), lnk)
            v(g(appIcon(78), v(t("Wink").font(.title.bold()).aT(), sub)), desc).multilineTextAlignment(.center)
                .scenePadding().mInf()
        } else {
            Form {
                switch pg {
                case "wellness": wellnessSections
                case "breaks": scheduleSections
                case "pauses": autoPauseSections
                case "shortcuts": shortcutsSections
                case "insights": InsightsView(m: m)
                default: generalSections
                }
            }
            .onAppear { if isGen { m.refreshLaunchAtLoginStatus() } else if pg == "pauses" { loadBrowser() } }
            .onDisappear { if pg == "shortcuts" { m.coordinator?.setShortcutRecording(false) } }
            .task(id: "\(cal.ok):\(cal.tok)") {
                let loaded = pg == "pauses" && cal.ok ? await CM.availableCalendars() : []
                if !Task.isCancelled { cal.c = loaded }
            }
            .onNotif(NSApplication.didBecomeActiveNotification) {
                if isGen { m.refreshLaunchAtLoginStatus() }
                if pg == "pauses" {
                    reloadCal()
                    br.st = BC.registrationStatus(br.b)
                    appNames = Self.resolveAppNames(ms.excludedBundleIDs)
                }
            }
            .onNotif(NSApplication.didChangeScreenParametersNotification) {
                if isGen { ui.displays = Self.displayChoices() }
            }
            .onNotif(.EKEventStoreChanged) { if pg == "pauses" { reloadCal() } }
            .onChange(of: ms.soundEnabled) { if isGen, !$0 { ui.err = nil } }
            .onChange(of: ms.excludedBundleIDs) { if pg == "pauses" { syncAppNames($0) } }
            .onChange(of: br.b) { _ in if pg == "pauses" { loadBrowser() } }
            .onChange(of: m.settingsResetCount) { _ in if pg == "pauses" { loadBrowser() } else { ui.err = nil } }
        }
    }
    @ViewBuilder private var generalSections: some View {
        let (sched, chev) = (m.eyeBreakSchedule, img("chevron.forward").font(.caption.weight(.semibold)).a0())
        let row = lc("Eye break schedule", h(t(sched).multilineTextAlignment(.trailing), chev).muted())
        let sRow = btn({ m.selectedPage = "breaks" }, row.contentShape(Rectangle())).buttonStyle(.plain)
            .aL("Eye break schedule").aV(sched).aH("Opens Breaks settings").help("Open Breaks settings")
        let cs = segRow("Color scheme", s.appearance, [("System", "system"), ("Light", "light"), ("Dark", "dark")])
        Section { g(FocusOverviewView(m: m), sRow) }
        Section { g(tg("Launch at login", s.launchAtLogin), warn(m.launchAtLoginError)) }
        Section("Appearance") { g(cs, tg("Show countdown in menu bar", s.showCountdownInMenuBar)) }
        g(breakScreen, breakSounds)
        let endEd: Fn = { _ = m.coordinator?.endDashboardEditing() }
        let rst = "This resets all preferences and removes imported images and sounds. Your activity history is kept."
        Section { bt("Reset to Defaults…") { go(endEd(), put(&ui.cf, true)) } }
            .cAlert("Reset settings to defaults?", $ui.cf, "Reset to Defaults", true, rst) {
                go(endEd(), m.resetSettings())
            }
    }
    private var breakScreen: some View {
        let (bp, usesPic) = (s.breakPresentation, ms.breakTheme == "blurImage")
        let hasImg = ms.breakImagePath != nil && m.breakImage != nil
        let pPick = Picker("Preview break type", selection: $ui.k) {
            g(t("Eye break").tag(BreakKind.short), t("Long break").tag(BreakKind.long))
        }.lblH().pickerStyle(.segmented).fz()
        let pSym = m.isPreviewing ? "xmark" : "arrow.up.left.and.arrow.down.right"
        let pAct: Fn = {
            if m.isPreviewing {
                m.closePreview()
            } else {
                sync(&ui.d0, &m.settings.breakMessage)
                sync(&ui.d1, &m.settings.breakPresentation.longBreakMessage)
                m.previewBreak(kind: ui.k)
            }
        }
        let pA11y = m.isPreviewing ? "Close preview" : ui.k == .short ? "Preview eye break" : "Preview long break"
        let pBtn = btn(pAct, Label(m.isPreviewing ? "Close Preview" : "Preview", systemImage: pSym))
            .aL(pA11y).dis(!m.isPreviewing && (m.isQuietForRecording || m.engine.phase == .resting))
        let rmImg = when(ms.breakImagePath != nil, iBtn("minus.circle", "Remove image", fl: true, m.removeBreakImage))
        let imgBtns = h(bt(!hasImg ? "Choose Image…" : "Change Image…", m.chooseBreakImage), rmImg)
        let noImg =
            ms.breakImagePath == nil
            ? "Using desktop blur until you choose an image." : "Image unavailable. Using desktop blur."
        let imgSub = Group {
            if hasImg, let n = ms.breakImageName { t(n).cap().tHelp(n) } else if usesPic { capText(noImg) }
        }
        let blurVal = "\(ms.breakImageBlurRadius.formatted(.number.precision(.fractionLength(0)))) points"
        let sld = Slider(value: s.breakImageBlurRadius, in: 0...80).aL("Image blur").aV(blurVal)
        let blurRow = lc("Image blur", h(t("None").cap().a0(), sld, t("Strong").cap().a0()).frame(maxWidth: 220))
            .aC().dis(!hasImg)
        let f1 = DF(
            m: m, resetCount: m.settingsResetCount, cfg: ("Eye break", "Look into the distance", true),
            v: s.breakMessage, d: $ui.d0
        ) {
            ui.k = .short
        }
        let f2 = DF(
            m: m, resetCount: m.settingsResetCount, cfg: ("Long break", "Stand up and stretch", true),
            v: bp.longBreakMessage, d: $ui.d1
        ) {
            ui.k = .long
        }
        return Section("Break screen") {
            g(v(previewImage, h(pPick, Spacer(), pBtn)), displayPicker)
            g(tg("Show time of day", bp.showsClock), tg("Show message", bp.showsTitle))
            g(f1, f2).dis(!m.bp.showsTitle)
            segRow("Background", s.breakTheme, [("Blur Desktop", "blur"), ("Image", "blurImage")])
            g(lc(imgBtns, vl(t("Image"), imgSub)).aC(), warn(usesPic ? m.breakImageError : nil), blurRow).dis(!usesPic)
        }
    }
    @ViewBuilder private var previewImage: some View {
        let secs = ui.k == .long ? ms.longBreakDurationMinutes * 60 : ms.breakDurationSeconds
        let tPart = m.bp.showsTitle ? [ui.k == .long ? m.bp.longBreakMessage : ms.breakMessage] : []
        let parts = tPart + ["Countdown, \(spokenDuration(secs))"] + (m.bp.showsClock ? ["Time of day shown"] : [])
        let mini = GeometryReader { geo in
            let (sc, sz) = (max(0.001, geo.size.height / 352), geo.size)
            BreakOverlayView(model: m, sampleKind: ui.k).frame(width: sz.width / sc, height: 352)
                .scaleEffect(sc, anchor: .topLeading).frame(width: sz.width, height: sz.height, alignment: .topLeading)
        }.clipped().allowsHitTesting(false)
            .aI(ui.k == .long ? "Long break appearance" : "Eye break appearance", parts.joined(separator: ", "))
            .accessibilityAddTraits(.isImage).frame(maxWidth: .infinity).frame(height: 146)
        let box = RoundedRectangle(cornerRadius: ViewSpacing.standardDistance(along: .horizontal), style: .continuous)
        #if compiler(>=6.2)
            if #available(macOS 26, *) {
                mini.clipShape(.rect(corners: .concentric)).containerShape(box)
            } else {
                mini.clipShape(box)
            }
        #else
            mini.clipShape(box)
        #endif
    }
    private static func displayChoices() -> [(id: String, name: String)] {
        let valid = NSScreen.screens.compactMap { s in s.preferenceID.map { (id: $0, name: s.localizedName) } }
        let counts = Dictionary(valid.map { ($0.name, 1) }, uniquingKeysWith: +)
        var seen: [String: Int] = [:]
        return valid.map { e in
            guard (counts[e.name] ?? 0) > 1 else { return e }
            seen[e.name, default: 0] += 1
            return (e.id, "\(e.name) (\(seen[e.name]!))")
        }
    }
    private static func resolveAppName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent ?? id
    }
    private static func resolveAppNames(_ ids: [String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, resolveAppName($0)) })
    }
    private func syncAppNames(_ ids: [String]) {
        var next: [String: String] = [:]
        for id in ids { next[id] = appNames[id] ?? Self.resolveAppName(id) }
        appNames = next
    }
    private var displayPicker: some View {
        let choices = ui.displays
        let sel = m.bp.display
        let miss = sel != "all" && sel != "active" && !choices.contains { $0.id == sel }
        return Picker("Display", selection: s.breakPresentation.display) {
            g(t("All displays").tag("all"), t("Active display").tag("active"))
            g(ForEach(choices, id: \.id) { t($0.name).tag($0.id) }, when(miss, t("Disconnected display").tag(sel)))
        }
    }
    private var breakSounds: some View {
        let bs = s.breakSounds
        let stages = ForEach(BreakSoundStage.allCases) { st in
            let name = ms.breakSounds[keyPath: st.customName]
            let (sound, low) = (name ?? ms.breakSounds.pair.systemSound(for: st), st.title.lowercased())
            let mnu = menu(t(sound).lineLimit(1).truncationMode(.middle)) {
                bt("Choose audio file…") {
                    do { try go(try m.chooseBreakSound(st), put(&ui.err, nil)) } catch {
                        ui.err = error.localizedDescription
                    }
                }
                if name != nil {
                    bt("Use sound pair") { (m.settings.breakSounds[keyPath: st.customName], ui.err) = (nil, nil) }
                }
            }.aL("Change \(low) sound").aV(sound).help("Change \(low) sound")
                .menuStyle(.borderlessButton).frame(maxWidth: 140, alignment: .trailing)
            let play = iBtn("play.fill", "Play \(sound)", "Preview \(low) sound") { m.previewBreakSound(st) }
            let sw = tg("Play at \(low)", bs[dynamicMember: st.enabled]).lblH().toggleStyle(.switch)
            h(t(st.title), Spacer(), h(g(mnu, play).dis(!ms.breakSounds[keyPath: st.enabled]), sw)).aC()
        }
        let pB = pick("Sound pair", bs.pair, BS.Pair.allCases, \.title)
        let grp = g(pB, volRow("Volume", "Break sounds volume", bs.volume), stages).dis(!ms.soundEnabled)
        return Section("Break sounds") { g(tg("Play break sounds", s.soundEnabled), grp, warn(ui.err)) }
    }
    private func sync(_ d: inout String, _ dst: inout String) { if d != dst { go(put(&dst, d), put(&d, dst)) } }
    @ViewBuilder private var scheduleSections: some View {
        let (bp, ws, wsb) = (s.breakPresentation, ms.workSchedule, s.workSchedule)
        let eyeR = g(
            np("Remind me every", s.breakIntervalMinutes, 1...180),
            np("Eye break duration", s.breakDurationSeconds, 5...600, "sec", 5))
        fsec("Eye breaks", "You get 5 seconds’ notice. Breaks start once you’ve been idle for 3 seconds.", eyeR)
        let lbU = ms.longBreakEvery == 1 ? "eye break" : "eye breaks"
        let lbG = g(
            np("Long break after", s.longBreakEvery, 1...12, lbU),
            np("Long break duration", s.longBreakDurationMinutes, 1...60))
        Section("Long breaks") { g(tg("Include long breaks", s.longBreakEnabled), lbG.dis(!ms.longBreakEnabled)) }
        let dayRows = ForEach(ws.days.sorted { $0.rawValue < $1.rawValue }) { d in
            let b = bind({ ws.dailyHours[d] ?? ws.sharedHours }, { m.settings.workSchedule.dailyHours[d] = $0 })
            lc(d.name, hoursRow(b))
        }
        let wh1 = g(daysPicker(wsb.days), tg("Different hours for each day", wsb.usesIndividualHours))
        let wh2 = either(ws.usesIndividualHours, dayRows, lc("Hours", hoursRow(wsb.sharedHours)))
        let whG = g(wh1, wh2, when(ws.days.isEmpty, t("Select at least one day to receive reminders.").muted()))
        Section("Work hours") { g(tg("Only remind me during work hours", wsb.isEnabled), whG.dis(!ws.isEnabled)) }
        Section("Planned breaks") {
            ForEach(ms.plannedBreaks) { p in
                let days = p.days.sorted { $0.rawValue < $1.rawValue }.map(\.shortName).joined(separator: ", ")
                let tm = Self.minuteDate(p.startMinute).formatted(date: .omitted, time: .shortened)
                let (name, tStr) = (p.title.isEmpty ? "Planned Break" : p.title, "\(tm) · \(p.durationMinutes) min")
                let sub = p.isEnabled ? "\(tStr) · \(days)" : "Disabled · \(tStr) · \(days)"
                let ed = bt("Edit…") { ui.p = p }.aL("Edit \(p.title.isEmpty ? "planned break" : p.title)")
                lc(ed, vl(t(name), t(sub).cap()))
            }
            addB("Add Planned Break…") { ui.p = PB() }
        }.sheet(item: $ui.p) { PlanEd(p: $0, plans: s.plannedBreaks) }
        let sBind = bind(
            { m.bp.strictLockoutEnabled },
            { if $0 { ui.cf = true } else { m.settings.breakPresentation.strictLockoutEnabled = false } })
        let sMsg =
            "During a break, Wink covers all displays and disables Command-Tab and its skip controls. The break ends when the countdown finishes. Connected browsers block new website visits."
        let holdT = tg("Keep breaks open until I end them", bp.holdUntilEnded).dis(m.bp.strictLockoutEnabled)
        let strT = tg("Strict Lockout", sBind).cAlert(
            "Enable Strict Lockout?", $ui.cf, "Enable Strict Lockout", false, sMsg
        ) {
            m.settings.breakPresentation.strictLockoutEnabled = true
        }
        Section("Break behavior") { g(holdT, strT) }
        let limFoot = "Skip limits apply to upcoming breaks, including planned breaks. Enter 0 to remove a limit."
        let lim1 = g(lim("Snoozes per break", s.snoozesPerBreak), lim("Snoozes per day", s.snoozesPerDay))
        let lim2 = g(
            tg("Allow skipping the next break", s.allowsAdvanceSkips),
            lim("Skips per day", s.advanceSkipsPerDay).dis(!ms.allowsAdvanceSkips))
        fsec("Snooze and skip limits", limFoot, g(lim1, lim2))
    }
    private func hoursRow(_ hours: Binding<WorkHours>) -> some View {
        let h = hours.wrappedValue
        let note = t(h.endMinute < h.startMinute ? "next day" : "No hours").muted().fz()
        return HStack {
            g(timePicker("Start", hours.startMinute).lblH(), t("to").muted().fz().a0())
            g(timePicker("End", hours.endMinute).lblH(), when(h.endMinute <= h.startMinute, note))
        }
    }
    static func minuteDate(_ minute: Int) -> Date {
        let (m, d0) = (min(max(0, minute), 1439), Date(timeIntervalSinceReferenceDate: 0))
        return Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 15, hour: m / 60, minute: m % 60))
            ?? d0
    }
    @ViewBuilder private var wellnessSections: some View {
        let (wp, customs) = (s.wellnessPresentation, ms.customWellnessReminders)
        let hasSound = m.wp.blinkTone != .none || m.wp.postureTone != .none || customs.contains { $0.tone != .none }
        let pFoot = when(m.wp.followsPointer, t("Turn this off to choose where each reminder appears."))
        Section(content: { tg("Follow pointer", wp.followsPointer) }, footer: { pFoot })
        g(builtIn(false), builtIn(true))
        Section("Custom reminders") {
            ForEach(customs) { r in
                let mode = r.showsOnScreen ? (r.tone == .none ? "On screen" : "On screen and sound") : "Sound only"
                let msg = r.message
                let p = iBtn("play.fill", "Preview reminder", "Preview \(msg)") { m.previewReminder(.custom(r)) }
                let sub = t(r.isEnabled ? "Every \(r.intervalMinutes) min · \(mode)" : "Disabled").cap()
                let ctrls = h(p.dis(m.noRemPrev), bt("Edit…") { ui.w = r }.aL("Edit \(msg)"))
                lc(ctrls, vl(Label(msg, systemImage: r.resolvedIcon).lineLimit(2), sub))
            }
            addB("Add Reminder…") { ui.w = CW() }.dis(customs.count >= CW.limit)
        }.sheet(item: $ui.w) { WellEd(m: m, r: $0) }
        let keepW = tg("Keep reminders on during automatic pauses", s.adaptivePause.keepWellnessReminders)
        let wVol = volRow("Sound volume", "Wellness reminder volume", wp.volume).dis(!hasSound)
        Section("All reminders") { g(keepW, wVol) }
    }
    private func builtIn(_ post: Bool) -> some View {
        let (title, wp) = (post ? "Posture reminder" : "Blink reminder", s.wellnessPresentation)
        let on = post ? s.postureReminderEnabled : s.blinkReminderEnabled
        let (iv, ap) = (post ? s.postureIntervalMinutes : s.blinkIntervalMinutes, post ? wp.posture : wp.blink)
        let tn = post ? wp.postureTone : wp.blinkTone
        let pBtn = bt("Preview") { m.previewReminder(post ? .posture : .blink) }.aL("Preview \(title.lowercased())")
        let ic = wIcon(post, 18).foregroundStyle(.tint)
        let hdr = h(g(ic, t(title).font(.headline).aT(), Spacer()), g(pBtn.dis(m.noRemPrev), tg(title, on).lblH()))
        let snd = pick("Sound", tn, CW.Tone.allCases) { $0.rawValue.capitalized }
        let opts = g(np("Repeat every", iv, post ? 1...180 : 1...60), wellAp(ap, m.wp.followsPointer), snd)
        return Section { g(hdr.aC(), opts.dis(!on.wrappedValue)) }
    }
    @ViewBuilder private var autoPauseSections: some View {
        let (ap, minNote) = (s.adaptivePause, "At 0, time away can count as a due eye break.")
        let aw1 = np("Pause after", s.idleThresholdMinutes, 1...60)
        let aw2 = tg("Restart timer when I return", s.resetAfterIdle)
        let aw3 = np("Minimum time away", ap.idleResetThresholdMinutes, 0...180, "min", 1, minNote)
        let awG = g(aw1, aw2, aw3.dis(!ms.resetAfterIdle)).dis(!ms.idlePauseEnabled)
        Section("While you’re away") { g(tg("Pause when idle", s.idlePauseEnabled), awG) }
        let mFoot =
            "Wink detects microphone, camera, and audio activity without recording it. Muted video may be missed."
        let m1 = g(tg("Meetings", s.pauseForMeetings), tg("Video playback", s.pauseForVideo))
        let vf = tg("Only when the video app is in front", ap.videoFrontmostOnly).dis(!ms.pauseForVideo)
        let del = np("Delay pending breaks after a pause", ap.resumeDelaySeconds, 0...300, "sec", 5)
        fsec("Pause reminders during", mFoot, g(m1, g(vf, tg("Games", ap.pauseForGames)), del))
        Section("Pause in these apps") {
            ForEach(ms.excludedBundleIDs, id: \.self) { id in
                let name = appNames[id] ?? id
                let pk = Picker("When to pause for \(name)", selection: setBind(ap.fullscreenOnlyBundleIDs, id)) {
                    g(t("In front").tag(false), t("In front and full screen").tag(true))
                }.lblH().fz()
                let rmB = iBtn("minus.circle", "Remove \(name)", fl: true) { m.removeExcludedApp(id) }
                h(g(t(name).wraps(), Spacer()), pk, rmB)
            }
            addB("Add App…", m.addExcludedApp)
        }
        let sessions = m.recordingAwareness.reportedSessionNames
        let rFoot = "Turn on Recording Mode to silence reminders while you record or share your screen."
        let recTop = g(
            tg("Recording Mode", bind({ m.recordingAwareness.manualModeEnabled }, { m.setManualRecordingMode($0) })),
            tg("Pause while a display is mirrored", ap.pauseForDisplayMirroring))
        let recEx = opt(sessions.isEmpty ? nil : sessions) { ss in
            let joined = ss.joined(separator: ", ")
            let sum = ss.count == 1 ? ss[0] : "\(ss.count) active (\(joined))"
            let aVal = ss.count == 1 ? ss[0] : "\(ss.count) active: \(joined)"
            let val = t(sum).muted().lineLimit(2).truncationMode(.tail).multilineTextAlignment(.trailing)
            let clr = bt("Clear Reported Sessions", m.clearReportedRecordingSessions)
            g(
                lc("Reported recording sessions", val.help(joined)).aI("Reported recording sessions", aVal),
                clr.aH("Resumes reminders if no other pause applies."))
        }
        fsec("Recording and mirroring", rFoot, g(recTop, recEx))
        let (usesAll, selC) = (m.ap.selectedCalendarIDs == nil, m.ap.selectedCalendarIDs)
        let setCals: MS<Set<String>?> = { m.settings.adaptivePause.selectedCalendarIDs = $0 }
        let setCal: @MainActor @Sendable (String, Bool) -> Void = {
            m.settings.adaptivePause.selectedCalendarIDs?.set($0, $1)
        }
        let allBind = bind({ usesAll }, { setCals($0 ? nil : Set(cal.c.map(\.id))) })
        let reqCal = bt("Allow Calendar Access…") {
            cal.req = true
            Task {
                _ = await CM.requestAccess()
                (cal.ok, cal.ask, cal.req) = (CM.hasAccess, CM.canRequestAccess, false)
            }
        }.dis(cal.req)
        let noCal = capText("Allow calendar access in System Settings → Privacy & Security → Calendars.")
        Section("Calendar") {
            tg("Pause during calendar events", ap.pauseForCalendar)
            when(m.ap.pauseForCalendar && !cal.ok, either(cal.ask, reqCal, noCal))
            Group {
                tg("Only accepted calendar events", ap.acceptedCalendarEventsOnly)
                tg("All calendars", allBind).dis(cal.c.isEmpty && usesAll)
                ForEach(cal.c) { c in
                    tg(c.name, bind({ selC?.contains(c.id) ?? true }, { setCal(c.id, $0) })).dis(usesAll)
                }
                when(cal.ok && cal.c.isEmpty && !usesAll, t("No calendars available").muted())
            }.dis(!m.ap.pauseForCalendar || !cal.ok)
        }
        if isPackagedApp {
            let fHelp = "Add Wink under Focus Filters in System Settings."
            Section("Focus") { tg("Run only during an enabled Focus", ap.requiresFocusToRun).help(fHelp) }
        }
        let sc1 = ShortcutRow(
            m: m, resetCount: m.settingsResetCount, cfg: ("When a break starts", .started), name: s.breakStartShortcut)
        let sc2 = ShortcutRow(
            m: m, resetCount: m.settingsResetCount, cfg: ("When a break ends", .finished), name: s.breakEndShortcut)
        let scR = opt(m.breakShortcutResult) { capText($0, !$0.hasPrefix("Ran ")) }
        fsec("Apple Shortcuts", "Enter the name of a shortcut from the Shortcuts app.", g(sc1, sc2, scR))
        browserSections
    }
    @ViewBuilder private var browserSections: some View {
        let (brB, b) = (s.browser, ms.browser)
        let disc = bt("Disconnect", r: .destructive) { performBrowser { try BC.unregister(br.b) } }
        let reg: Fn = { performBrowser(reveal: true) { try BC.register(br.b) } }
        let ffFoot = "In Firefox’s about:debugging page, load manifest.json as a temporary add-on."
        let crFoot = "On your browser’s Extensions page, turn on Developer mode and choose Load unpacked."
        let hR = "Updates the \(br.b.name) bridge registration for this app location."
        let hC = "Registers Wink with \(br.b.name) and reveals the extension folder."
        let warnM = "Wink moved or its browser bridge is outdated. Reconnect to update \(br.b.name)."
        let extRow = LabeledContent("Extension") {
            switch br.st {
            case .connected: h(bt("Show in Finder") { performBrowser(reveal: true, refresh: false) {} }, disc)
            case .needsReconnect: h(bt("Reconnect…", reg).aH(hR), disc)
            case .notConnected: bt("Connect…", reg).aH(hC)
            }
        }
        let brP = pick("Browser", $br.b, SupportedBrowser.allCases, \.name)
        let brW = g(when(br.st == .needsReconnect, capText(warnM, true)), warn(ui.err))
        hsec(
            "Browser connection", when(br.st == .connected, t(br.b == .firefox ? ffFoot : crFoot)), g(brP, extRow, brW))
        let n = b.blockedDomains.count
        let editDom = bt("Edit…") { br.dom = true }.aL("Edit blocked websites").aV(n == 1 ? "1 domain" : "\(n) domains")
        let noTrk = t("Turn on screen time in Activity to track websites.")
        let trackF = t("Grant access from the extension’s toolbar button. Domain totals stay on this Mac.")
        let domF = either(!ms.recordScreenTime, noTrk, when(b.tracksDomains, trackF))
        let lockF = when(m.bp.strictLockoutEnabled, t("Strict Lockout blocks all new website visits."))
        let blkRow = lc("Blocked websites", h(t("\(n)").muted().mono().a0(), editDom)).aC().dis(!b.blocksDomains)
        let tDom = tg("Track website domains in Activity", brB.tracksDomains).dis(!ms.recordScreenTime)
        let bDom = tg("Block selected websites during breaks", brB.blocksDomains)
        hsec("Websites", g(domF, lockF), g(tDom, bDom, blkRow)).sheet(isPresented: $br.dom) {
            SitesEd(domains: brB.blockedDomains)
        }
    }
    private func reloadCal() {
        (cal.ok, cal.ask) = (CM.hasAccess, CM.canRequestAccess)
        if cal.ok { cal.tok &+= 1 }
    }
    private func loadBrowser() { (br.st, ui.err) = (BC.registrationStatus(br.b), nil) }
    private func performBrowser(reveal: Bool = false, refresh: Bool = true, _ work: () throws -> Void) {
        let (fm, res) = (FileManager.default, Bundle.main.resourceURL)
        let folder = reveal ? res?.appendingPathComponent("BrowserExtension", isDirectory: true) : nil
        let hasMan = folder.map { fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
        if reveal, hasMan != true { return put(&ui.err, "Open the packaged Wink app to find the extension.") }
        do {
            try work()
            if refresh { go(loadBrowser(), m.refreshBrowserBridge()) } else { ui.err = nil }
            if let folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        } catch { (br.st, ui.err) = (BC.registrationStatus(br.b), error.localizedDescription) }
    }
    @ViewBuilder private var shortcutsSections: some View {
        let brkR = g(lcv("Close a preview", "Escape"), lcv("Skip a break", "Escape twice"))
        fsec("During a break", "Press Escape twice within 2 seconds. Strict breaks always run to the end.", brkR)
        let rows = ForEach(SA.allCases) { act in
            let b = ms.globalShortcuts[act.rawValue]
            let onR = { (r: Bool) in _ = m.coordinator?.setShortcutRecording(r) }
            let rec = KeyRec(cfg: (b?.label ?? "Record…", act.title, onR, { saveShortcut($0, for: act) })).fz()
            let rmB = iBtn("xmark.circle", "Remove shortcut", "Remove shortcut for \(act.title)", fl: true) {
                m.settings.globalShortcuts.removeValue(forKey: act.rawValue)
                if ui.sm?.a == act { ui.sm = nil }
            }
            h(g(t(act.title).wraps(), Spacer()), rec, either(b != nil, rmB, img("xmark.circle").hidden()))
            let badMsg = "This shortcut is unavailable. Try a different combination."
            warn(ui.sm?.a == act ? ui.sm?.t : (m.unavailableShortcuts.contains(act) ? badMsg : nil))
        }
        fsec(
            "Global shortcuts", "Use Control, Option, or Command–Shift with another key. Press Escape to cancel.", rows)
    }
    private func saveShortcut(_ key: ShortcutBinding, for act: SA) {
        guard key.isValid else { return put(&ui.sm, (act, "Use Control, Option, or Command and Shift with a key.")) }
        if let o = SA.allCases.first(where: { $0 != act && ms.globalShortcuts[$0.rawValue]?.matches(key) == true }) {
            return put(&ui.sm, (act, "\(key.label) is already assigned to \(o.title.lowercased())."))
        }
        (m.settings.globalShortcuts[act.rawValue], ui.sm) = (key, nil)
    }
}
private struct PlanEd: View {
    @ViewState var p: PlannedBreak
    @Binding var plans: [PlannedBreak]
    var body: some View {
        let (ed, ok) = (plans.contains { $0.id == p.id }, !p.days.isEmpty)
        let (ttl, hint) = (ed ? "Edit Planned Break" : "Add Planned Break", ok ? nil : "Select at least one day.")
        let (rm, sv): (Fn, Fn) = ({ plans.removeAll { $0.id == p.id } }, { go(p.normalize(), plans.upsert(p)) })
        Sheet(cfg: (ttl, 230, ed, ok, hint), acts: (rm, sv, nil, false)) {
            g(TextField("Name", text: $p.title, prompt: t("Optional")), tg("Enabled", $p.isEnabled))
            g(daysPicker($p.days), timePicker("Start time", $p.startMinute))
            np("Duration", $p.durationMinutes, 1...120)
        }
    }
}
private struct WellEd: View {
    private struct Key: Equatable {
        let exists, followsPointer, noRemPrev: Bool
    }
    private static let symbols = [
        ("leaf", "Leaf"), ("drop", "Water"), ("eye", "Eyes"), ("figure.walk", "Walk"),
        ("figure.stand", "Stand"), ("cup.and.saucer", "Coffee"), ("bell", "Bell"),
    ]
    let m: AppModel
    @StateObject private var watch: Watch<Key>
    @ViewState var r: CustomWellnessReminder
    init(m: AppModel, r: CustomWellnessReminder) {
        self.m = m
        let id = r.id
        _watch = StateObject(
            wrappedValue: Watch(m) {
                Key(
                    exists: $0.settings.customWellnessReminders.contains { $0.id == id },
                    followsPointer: $0.wp.followsPointer, noRemPrev: $0.noRemPrev)
            })
        _r = ViewState(initialValue: r)
    }
    var body: some View {
        let (ed, blank) = (m.settings.customWellnessReminders.contains { $0.id == r.id }, r.message.trimmed.isEmpty)
        let ok = !blank && (r.showsOnScreen || r.tone != .none)
        let hint = ok ? nil : (blank ? "Enter a reminder message." : "Turn on Show on screen or choose a sound.")
        let norm: () -> CustomWellnessReminder = {
            var x = r
            return ret(x.normalize(), x)
        }
        let customSym = !Self.symbols.contains { $0.0 == r.icon }
        let symPick = Picker("Symbol", selection: $r.icon) {
            when(customSym, Label("Custom", systemImage: r.resolvedIcon).tag(r.icon))
            ForEach(Self.symbols, id: \.0) { Label($1, systemImage: $0).tag($0) }
        }
        let rm: Fn = { m.settings.customWellnessReminders.removeAll { $0.id == r.id } }
        let sv: Fn = { m.settings.customWellnessReminders.upsert(norm()) }
        let pr: Fn? = { m.previewReminder(.custom(norm())) }
        Sheet(cfg: (ed ? "Edit Reminder" : "Add Reminder", 310, ed, ok, hint), acts: (rm, sv, pr, !ok || m.noRemPrev)) {
            g(TextField("Message", text: $r.message, prompt: t("Time for some water")), tg("Enabled", $r.isEnabled))
            g(np("Repeat every", $r.intervalMinutes, 1...180).dis(!r.isEnabled), tg("Show on screen", $r.showsOnScreen))
            g(symPick, wellAp($r.appearance, m.wp.followsPointer)).dis(!r.showsOnScreen)
            pick("Sound", $r.tone, CustomWellnessReminder.Tone.allCases) { $0.rawValue.capitalized }
        }
    }
}
private struct ShortcutRow: View {
    let m: AppModel
    let resetCount: Int
    let cfg: (title: String, event: BreakShortcutEvent)
    @Binding var name: String
    @ViewState private var draft = ""
    var body: some View {
        let tf = DF(m: m, resetCount: resetCount, cfg: (cfg.title, "Shortcut name", false), v: $name, d: $draft)
            .lblH().frame(minWidth: 140, maxWidth: 220)
        let run = bt("Run") {
            if draft != name { go(put(&name, draft), put(&draft, name)) }
            m.runBreakShortcut(cfg.event)
        }.fz().dis(draft.trimmed.isEmpty).aL("Test the shortcut for \(cfg.title.lowercased())")
        lc(cfg.title, h(tf, run)).aC()
    }
}
private struct SitesEd: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var domains: [String]
    @ViewState private var draft = ""
    @ViewState private var error: String?
    var body: some View {
        let (sh, bg) = (RoundedRectangle(cornerRadius: 6, style: .continuous), Color(nsColor: .textBackgroundColor))
        let ed = TextEditor(text: $draft).font(.system(.body, design: .monospaced)).scrollContentBackground(.hidden)
            .autocorrectionDisabled().aL("Blocked website domains").aH("Enter one domain per line.").padding(4)
            .background(bg, in: sh).overlay(sh.stroke(.separator)).frame(minHeight: 180)
        let ca = bt("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        let sv = bt("Save", save).keyboardShortcut(.defaultAction)
        let sub = t("Enter one domain per line, such as example.com. Subdomains are included.").cap()
        let body = vl(g(t("Websites to block").font(.headline).aT(), sub), g(ed, warn(error), h(Spacer(), ca, sv)))
        body.scenePadding().frame(width: 430).onAppear { draft = domains.joined(separator: "\n") }
            .onChange(of: draft) { _ in if error != nil { error = nil } }
    }
    private func save() {
        let ls = draft.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }
        if let bad = ls.first(where: { BrowserDomain.normalize($0) == nil }) {
            return put(&error, "Enter a domain such as example.com in place of \(bad.prefix(50)).")
        }
        if Set(ls.compactMap(BrowserDomain.normalize)).count > 250 { return put(&error, "Enter up to 250 domains.") }
        go(put(&domains, BrowserDomain.list(ls)), dismiss())
    }
}
extension ScheduleDay {
    fileprivate var name: String { Calendar.current.weekdaySymbols[rawValue - 1] }
    fileprivate var shortName: String { Calendar.current.shortWeekdaySymbols[rawValue - 1] }
}
extension WA.Size { fileprivate var scale: CGFloat { self == .small ? 0.75 : self == .large ? 1.25 : 1 } }
extension WA.Position {
    fileprivate var title: String {
        [.center: "Center", .topLeft: "Top left", .topCenter: "Top center", .topRight: "Top right"][self]!
    }
}
extension CustomWellnessReminder {
    @MainActor fileprivate var resolvedIcon: String {
        if let ok = validSymbolCache[icon] { return ok ? icon : "leaf" }
        if validSymbolCache.count >= 128 { validSymbolCache.removeAll() }
        let ok = NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil
        validSymbolCache[icon] = ok
        return ok ? icon : "leaf"
    }
}
extension ShortcutAction {
    fileprivate var title: String {
        [
            .takeBreak: "Take an eye break", .takeLongBreak: "Take a long break", .customBreak: "Take a custom break",
            .pauseResume: "Pause or resume", .snooze: "Snooze for 5 minutes", .skipUpcoming: "Skip next break",
            .restartCycle: "Restart timer", .showActivity: "Show activity",
        ][self]!
    }
}
extension AppModel {
    func showCustomBreakDialog() {
        guard canStartCustomBreak else { return }
        let lbl: (String) -> NSTextField = NSTextField.init(labelWithString:)
        func field(_ s: String, _ a: String, _ ph: String? = nil) -> NSTextField {
            tap(NSTextField(string: s)) { go(put(&$0.placeholderString, ph), $0.setAccessibilityLabel(a)) }
        }
        let minF = field("\(settings.breakDurationSeconds / 60)", "Minutes")
        let secF = field("\(settings.breakDurationSeconds % 60)", "Seconds")
        let dur = NSStackView(views: [minF, lbl("min"), secF, lbl("sec")])
        (dur.alignment, minF.widthAnchor.constraint(equalTo: secF.widthAnchor).isActive) = (.firstBaseline, true)
        let msgF = field("", "Optional break message", "Message (optional)")
        let fields = tap(NSStackView(views: [dur, msgF])) { f in
            (f.orientation, f.alignment) = (.vertical, .leading)
            for v in f.arrangedSubviews { v.widthAnchor.constraint(equalTo: f.widthAnchor).isActive = true }
            f.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
            f.setFrameSize(f.fittingSize)
        }
        let prompt = tap(NSAlert()) { p in
            (p.messageText, p.accessoryView, p.window.initialFirstResponder) = ("Take a Custom Break", fields, minF)
            for t in ["Start Break", "Cancel"] { p.addButton(withTitle: t) }
        }
        NSApp.activate(ignoringOtherApps: true)
        while prompt.runModal() == .alertFirstButtonReturn {
            if let total = Self.customBreakSeconds(minutes: minF.stringValue, seconds: secF.stringValue) {
                return startCustomBreak(durationSeconds: total, message: msgF.stringValue)
            }
            prompt.informativeText = "Use whole numbers for a break between 5 seconds and 2 hours."
        }
    }
    static func customBreakSeconds(minutes: String, seconds: String) -> Int? {
        func num(_ t: String) -> Int? { t.trimmed.isEmpty ? 0 : Int(t.trimmed) }
        guard let m = num(minutes), m >= 0, m <= 120, let s = num(seconds), s >= 0, s <= 7200 else { return nil }
        return (5...7200).contains(m * 60 + s) ? m * 60 + s : nil
    }
}
struct ScheduleUsage: Codable {
    struct Daily: Codable {
        var date: Date
        var snoozes = 0
        var advanceSkips = 0
        init(date: Date) { self.date = date }
        init(from decoder: Decoder) throws {
            let v = try decoder.container(keyedBy: CodingKeys.self)
            func i(_ k: CodingKeys) -> Int { max(0, (try? v.decode(Int.self, forKey: k)) ?? 0) }
            (date, snoozes, advanceSkips) = (try v.decode(Date.self, forKey: .date), i(.snoozes), i(.advanceSkips))
        }
    }
    var daily: Daily?
    var handledPlans: [UUID: Date] = [:]
    init() {}
    init(from decoder: Decoder) {
        guard let v = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        daily = try? v.decodeIfPresent(Daily.self, forKey: .daily)
        if let p = try? v.decodeIfPresent(LossyPairDictionary<UUID, Date>.self, forKey: .handledPlans) {
            handledPlans = p.values
        } else if let k = try? v.decodeIfPresent(LossyDictionary<Date>.self, forKey: .handledPlans) {
            let pairs = k.values.compactMap { id, d in UUID(uuidString: id).map { ($0, d) } }
            handledPlans = Dictionary(uniqueKeysWithValues: pairs)
        }
    }
    func today(at date: Date, calendar: Calendar) -> Daily {
        if let d = daily, calendar.isDate(d.date, inSameDayAs: date) { return d }
        return Daily(date: calendar.startOfDay(for: date))
    }
    static func smokeCheck() -> Bool {
        let k = UUID()
        let j =
            #"{"daily":{"date":1000,"snoozes":2,"advanceSkips":"bad"},"#
            + #""handledPlans":["\#(k)",1000,"not-a-uuid",1000,"\#(UUID())","bad-date"]}"#
        guard let a = try? JSONDecoder().decode(Self.self, from: Data(j.utf8)), let d = a.daily, d.snoozes == 2,
            d.advanceSkips == 0, a.handledPlans.count == 1, a.handledPlans[k] != nil,
            let raw = try? JSONEncoder().encode(a), let b = try? JSONDecoder().decode(Self.self, from: raw)
        else { return false }
        return b.daily?.snoozes == 2 && b.handledPlans[k] == a.handledPlans[k]
    }
}
private struct KeyRec: NSViewRepresentable {
    let cfg: (title: String, action: String, onRec: (Bool) -> Void, onKey: (ShortcutBinding) -> Void)
    func makeNSView(context: Context) -> KeyBtn { KeyBtn() }
    func updateNSView(_ v: KeyBtn, context: Context) {
        (v.idleTitle, v.cb) = (cfg.title, (cfg.onRec, cfg.onKey))
        v.setAccessibilityLabel("Record shortcut for \(cfg.action)")
        if !v.recording { v.setAccessibilityValue(cfg.title) }
    }
}
private final class KeyBtn: NSButton {
    private static let keyNames = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_ANSI_KeypadClear: "Clear", kVK_Home: "Home", kVK_End: "End",
        kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_Help: "Help", kVK_LeftArrow: "←",
        kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3",
        kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12",
    ]
    var cb: (rec: (Bool) -> Void, key: (ShortcutBinding) -> Void)?
    var idleTitle = "" { didSet { if !recording { title = idleTitle } } }
    private(set) var recording = false
    init() {
        super.init(frame: .zero)
        (bezelStyle, target, action) = (.rounded, self, #selector(begin))
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    @objc private func begin() {
        guard !recording else { return finish() }
        guard window?.makeFirstResponder(self) == true else { return }
        let p = "Press shortcut, or Escape to cancel"
        (recording, title) = (true, "Press shortcut…")
        go(setAccessibilityValue(p), go(say(p), cb?.rec(true) ?? ()))
    }
    override func resignFirstResponder() -> Bool { ret(finish(), super.resignFirstResponder()) }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        recording && window?.firstResponder === self ? ret(capture(e), true) : super.performKeyEquivalent(with: e)
    }
    override func keyDown(with e: NSEvent) { if recording { capture(e) } else { super.keyDown(with: e) } }
    private func capture(_ e: NSEvent) {
        guard !e.isARepeat else { return }
        if Int(e.keyCode) == kVK_Escape { return go(finish(), say("Shortcut recording cancelled")) }
        typealias SB = ShortcutBinding
        let f = e.modifierFlags
        let m1 = (f.contains(.command) ? SB.command : 0) | (f.contains(.shift) ? SB.shift : 0)
        let mods = m1 | (f.contains(.option) ? SB.option : 0) | (f.contains(.control) ? SB.control : 0)
        let raw = (e.charactersIgnoringModifiers?.uppercased() ?? "").trimmingCharacters(in: .controlCharacters)
        cb?.key(SB(keyCode: UInt32(e.keyCode), modifiers: mods, keyName: Self.keyNames[Int(e.keyCode)] ?? raw))
        finish()
    }
    private func say(_ s: String) {
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: s])
        }
    }
    private func finish() {
        guard recording else { return }
        (recording, title) = (false, idleTitle)
        go(setAccessibilityValue(idleTitle), cb?.rec(false) ?? ())
    }
}
