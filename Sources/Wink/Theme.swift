import AppKit
import Combine
import ImageIO
import SwiftUI
import WinkCore

// SDK 27 also exports a State macro. A type alias explicitly selects the
// backwards-compatible property wrapper on Command Line Tools without plugins.
typealias ViewState<Value> = SwiftUI.State<Value>

/// Shares one `objectWillChange` subscription and one `.common`-mode run-loop
/// flush per `AppModel`, avoiding N separate `RunLoop.main.perform` wakes when
/// multiple `ModelSliceObserver` views are mounted.
@MainActor
private final class ModelUpdateHub {
    private static var hubs: [ObjectIdentifier: ModelUpdateHub] = [:]

    private let modelID: ObjectIdentifier
    private weak var model: AppModel?
    private var subscription: AnyCancellable?
    private var nextToken: UInt64 = 1
    private var listeners: [UInt64: @MainActor () -> Void] = [:]
    private var isScheduled = false

    private init(model: AppModel) {
        self.modelID = ObjectIdentifier(model)
        self.model = model
        self.subscription = model.objectWillChange.sink { [weak self] _ in
            let schedule: @MainActor () -> Void = {
                self?.scheduleFlush()
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(schedule)
            } else {
                Task { @MainActor in schedule() }
            }
        }
    }

    static func register(
        model: AppModel,
        onUpdate: @escaping @MainActor () -> Void
    ) -> AnyCancellable {
        let id = ObjectIdentifier(model)
        let hub: ModelUpdateHub
        if let existing = hubs[id], existing.model === model {
            hub = existing
        } else {
            hubs[id]?.cleanup()
            let created = ModelUpdateHub(model: model)
            hubs[id] = created
            hub = created
        }
        let token = hub.nextToken
        hub.nextToken &+= 1
        hub.listeners[token] = onUpdate
        return AnyCancellable { [weak hub] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    hub?.unregister(token)
                }
            } else {
                Task { @MainActor in
                    hub?.unregister(token)
                }
            }
        }
    }

    private func scheduleFlush() {
        guard !isScheduled, !listeners.isEmpty else { return }
        isScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                self?.flush()
            }
        }
    }

    private func flush() {
        isScheduled = false
        guard model != nil else {
            cleanup()
            return
        }
        let tokens = Array(listeners.keys)
        for token in tokens {
            listeners[token]?()
        }
    }

    private func unregister(_ token: UInt64) {
        listeners.removeValue(forKey: token)
        if listeners.isEmpty {
            cleanup()
        }
    }

    private func cleanup() {
        subscription?.cancel()
        subscription = nil
        listeners.removeAll()
        if Self.hubs[modelID] === self {
            Self.hubs.removeValue(forKey: modelID)
        }
    }
}

/// Subscribes to `model.objectWillChange` and coalesces updates onto the next
/// `.common` run-loop turn on the main actor via a shared per-model hub.
@MainActor
func observeAppModel(_ model: AppModel, onUpdate: @escaping @MainActor () -> Void) -> AnyCancellable {
    ModelUpdateHub.register(model: model, onUpdate: onUpdate)
}

/// Publishes updates to a view only when an `Equatable` slice derived from `AppModel` changes.
@MainActor
final class ModelSliceObserver<State: Equatable>: ObservableObject {
    private(set) var state: State
    private var subscription: AnyCancellable?

    init(_ model: AppModel, select: @escaping @MainActor (AppModel) -> State) {
        self.state = select(model)
        self.subscription = observeAppModel(model) { [weak self, weak model] in
            guard let self, let model else { return }
            let next = select(model)
            guard next != self.state else { return }
            self.objectWillChange.send()
            self.state = next
        }
    }
}

extension AppModel {
    func settingsBinding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value> & Sendable) -> Binding<Value> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { self.settings[keyPath: keyPath] = $0 }
        )
    }

    func settingsBinding<Value: Equatable>(
        _ keyPath: WritableKeyPath<AppSettings, Value> & Sendable
    ) -> Binding<Value> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { newValue in
                guard self.settings[keyPath: keyPath] != newValue else { return }
                self.settings[keyPath: keyPath] = newValue
            }
        )
    }

    func settingsBinding(_ keyPath: WritableKeyPath<AppSettings, Double> & Sendable) -> Binding<Double> {
        let isSlider =
            keyPath == \.breakImageBlurRadius
            || keyPath == \.breakSounds.volume
            || keyPath == \.wellnessPresentation.volume
        return Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { newValue in
                if isSlider {
                    self.updateSlider(keyPath, to: newValue)
                } else {
                    guard self.settings[keyPath: keyPath] != newValue else { return }
                    self.settings[keyPath: keyPath] = newValue
                }
            }
        )
    }
}

extension ViewSpacing {
    static func standardDistance(along axis: Axis) -> CGFloat {
        let spacing = ViewSpacing()
        return spacing.distance(to: spacing, along: axis)
    }
}

extension NSWindow {
    func endFieldEditing() {
        if !makeFirstResponder(nil) {
            endEditing(for: nil)
        }
    }
}

enum AppIconImage {
    @MainActor static let current: NSImage = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSApp.applicationIconImage
    }()
}

enum BuiltInWellnessIcon {
    case blink
    case posture
}

struct WellnessIcon: View {
    let kind: BuiltInWellnessIcon
    let size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 24
            context.translateBy(
                x: (canvasSize.width - 24 * scale) / 2,
                y: (canvasSize.height - 24 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            switch kind {
            case .blink: Self.drawBlink(in: &context)
            case .posture: Self.drawPosture(in: &context)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func drawBlink(in context: inout GraphicsContext) {
        var dome = Path()
        dome.move(to: CGPoint(x: 2.4, y: 10.6))
        dome.addCurve(
            to: CGPoint(x: 21.6, y: 10.6),
            control1: CGPoint(x: 6.4, y: 4.8),
            control2: CGPoint(x: 17.6, y: 4.8))
        dome.addQuadCurve(to: CGPoint(x: 2.4, y: 10.6), control: CGPoint(x: 12.0, y: 16.8))
        dome.closeSubpath()
        context.drawLayer { layer in
            layer.opacity = 0.22
            layer.fill(dome, with: .foreground)
        }

        var lid = Path()
        lid.move(to: CGPoint(x: 2.4, y: 10.5))
        lid.addQuadCurve(to: CGPoint(x: 21.6, y: 10.5), control: CGPoint(x: 12.0, y: 17.0))
        context.stroke(lid, with: .foreground, style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))

        var lashes = Path()
        lashes.move(to: CGPoint(x: 12.0, y: 14.3))
        lashes.addLine(to: CGPoint(x: 12.0, y: 17.5))
        lashes.move(to: CGPoint(x: 7.4, y: 13.3))
        lashes.addLine(to: CGPoint(x: 5.9, y: 16.1))
        lashes.move(to: CGPoint(x: 16.6, y: 13.3))
        lashes.addLine(to: CGPoint(x: 18.1, y: 16.1))
        context.stroke(lashes, with: .foreground, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
    }

    private static func drawPosture(in context: inout GraphicsContext) {
        var chair = Path()
        chair.move(to: CGPoint(x: 6.4, y: 8.4))
        chair.addLine(to: CGPoint(x: 6.4, y: 16.4))
        chair.addQuadCurve(to: CGPoint(x: 7.8, y: 17.8), control: CGPoint(x: 6.4, y: 17.8))
        chair.addLine(to: CGPoint(x: 14.0, y: 17.8))
        context.drawLayer { layer in
            layer.opacity = 0.36
            layer.stroke(
                chair, with: .foreground, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
        }

        let head = Path(ellipseIn: CGRect(x: 9.0, y: 2.3, width: 4.4, height: 4.4))
        context.fill(head, with: .foreground)

        let torso = Path(roundedRect: CGRect(x: 9.1, y: 8.0, width: 4.1, height: 7.7), cornerRadius: 2.05)
        context.fill(torso, with: .foreground)

        var leg = Path()
        leg.move(to: CGPoint(x: 11.3, y: 14.5))
        leg.addLine(to: CGPoint(x: 17.0, y: 14.5))
        leg.addLine(to: CGPoint(x: 17.0, y: 20.5))
        context.stroke(leg, with: .foreground, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

        var arm = Path()
        arm.move(to: CGPoint(x: 11.8, y: 9.7))
        arm.addLine(to: CGPoint(x: 13.8, y: 12.0))
        arm.addLine(to: CGPoint(x: 17.4, y: 12.0))
        context.stroke(arm, with: .foreground, style: StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round))
    }
}

struct ReminderSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        } else {
            #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    content.glassEffect(.regular, in: .rect(corners: .concentric))
                        .containerShape(shape)
                } else {
                    content.background(.regularMaterial, in: shape)
                }
            #else
                content.background(.regularMaterial, in: shape)
            #endif
        }
    }
}

struct BreakButtonStyle: PrimitiveButtonStyle {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var prominent = false

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *), !reduceTransparency {
                if prominent {
                    Button(configuration).buttonStyle(.glassProminent)
                } else {
                    Button(configuration).buttonStyle(.glass)
                }
            } else {
                standardButton(configuration)
            }
        #else
            standardButton(configuration)
        #endif
    }

    @ViewBuilder private func standardButton(_ configuration: Configuration) -> some View {
        if prominent {
            Button(configuration).buttonStyle(.borderedProminent)
        } else {
            Button(configuration).buttonStyle(.bordered)
        }
    }
}

struct NumberPreference: View {
    let title: String
    var detail: String = ""
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit: String = "min"
    var step: Int = 1
    var unlimitedAtZero = false
    @FocusState private var isFocused: Bool
    @ViewState private var syncGeneration = 0
    @ViewState private var needsResync = false

    var body: some View {
        let controlLabel = unit.isEmpty ? title : "\(title), \(unit)"
        let formatter = unlimitedAtZero ? Self.limitFormatter : Self.formatter
        let fieldBinding = Binding<Int>(
            get: { value },
            set: { incoming in
                let clamped = min(range.upperBound, max(range.lowerBound, incoming))
                value = clamped
                // Defer field re-sync while focused so typing valid prefixes (e.g. "3" before "30")
                // never recreates the TextField or drops keyboard focus mid-edit.
                if incoming != clamped || value != incoming {
                    if isFocused {
                        needsResync = true
                    } else {
                        needsResync = false
                        syncGeneration &+= 1
                    }
                } else {
                    needsResync = false
                }
            }
        )
        LabeledContent {
            HStack {
                TextField(controlLabel, value: fieldBinding, formatter: formatter)
                    .id(syncGeneration)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(minWidth: unlimitedAtZero ? 74 : 48, maxWidth: unlimitedAtZero ? nil : 48)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onChange(of: isFocused) { focused in
                        if !focused { commit() }
                    }
                    .onChange(of: value) { _ in clamp() }
                if !unit.isEmpty {
                    Text(unit).font(.callout).foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                Stepper(controlLabel, value: $value, in: range, step: step)
                    .labelsHidden()
                    .accessibilityValue(formatter.string(for: value) ?? String(value))
            }
            .fixedSize(horizontal: true, vertical: false)
        } label: {
            VStack(alignment: .leading) {
                Text(title)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func commit() {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        var shouldResync = needsResync
        needsResync = false
        if clamped != value {
            value = clamped
            shouldResync = true
        }
        if shouldResync {
            syncGeneration &+= 1
        }
    }

    private func clamp() {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        if clamped != value {
            value = clamped
            if isFocused {
                needsResync = true
            } else {
                needsResync = false
                syncGeneration &+= 1
            }
        }
    }

    private static let formatter = makeFormatter()
    private static let limitFormatter = makeFormatter(zeroSymbol: "Unlimited")

    private static func makeFormatter(zeroSymbol: String? = nil) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.allowsFloats = false
        formatter.zeroSymbol = zeroSymbol
        return formatter
    }
}

struct VolumePreference: View {
    let title: String
    let accessibilityLabel: String
    @Binding var value: Double
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        let percentage = value.formatted(.percent.precision(.fractionLength(0)))
        LabeledContent(title) {
            HStack {
                Slider(value: $value, onEditingChanged: onEditingChanged)
                    .accessibilityLabel(accessibilityLabel)
                    .accessibilityValue(percentage)
                Text(percentage)
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    .frame(minWidth: 36, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: 220)
        }
        .accessibilityElement(children: .contain)
    }
}

@MainActor
private final class BreakBackgroundState: ObservableObject {
    private static let sampleThumbnailMaxPixels = 600

    private let isSample: Bool
    private(set) var theme: String
    private(set) var blurRadius: Double
    private(set) var imageRevision: UInt64 = 0
    private(set) var displayImage: NSImage?
    private var lastModelImageRevision: UInt64?
    private var lastPath: String?
    private var subscription: AnyCancellable?

    init(model: AppModel, isSample: Bool) {
        self.isSample = isSample
        self.theme = model.settings.breakTheme
        self.blurRadius = model.settings.breakImageBlurRadius
        self.syncImage(from: model)
        self.subscription = observeAppModel(model) { [weak self, weak model] in
            guard let self, let model else { return }
            self.refresh(from: model)
        }
    }

    private func refresh(from model: AppModel) {
        let nextTheme = model.settings.breakTheme
        let nextBlur = model.settings.breakImageBlurRadius
        let usesImage = nextTheme == "blurImage" && model.breakImage != nil
        let nextModelRevision: UInt64? = usesImage ? model.breakImageRevision : nil
        let nextPath = usesImage ? model.settings.breakImagePath : nil
        let sourceChanged = (lastModelImageRevision != nextModelRevision) || (lastPath != nextPath)
        guard nextTheme != theme || nextBlur != blurRadius || sourceChanged else { return }
        objectWillChange.send()
        theme = nextTheme
        blurRadius = nextBlur
        if sourceChanged {
            syncImage(from: model)
        }
    }

    private func syncImage(from model: AppModel) {
        let usesImage = model.settings.breakTheme == "blurImage" && model.breakImage != nil
        let source = usesImage ? model.breakImage : nil
        let path = usesImage ? model.settings.breakImagePath : nil
        lastModelImageRevision = usesImage ? model.breakImageRevision : nil
        lastPath = path
        imageRevision &+= 1
        guard let source else {
            displayImage = nil
            return
        }
        displayImage =
            isSample ? Self.thumbnail(for: source, path: path, maxPixels: Self.sampleThumbnailMaxPixels) : source
    }

    private static func thumbnail(for image: NSImage, path: String?, maxPixels: Int) -> NSImage {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            max(cgImage.width, cgImage.height) <= maxPixels
        {
            return image
        }
        if let path, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if pixelWidth > 0, pixelHeight > 0, max(pixelWidth, pixelHeight) <= maxPixels {
                return image
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let width = cgImage.width
        let height = cgImage.height
        guard max(width, height) > maxPixels else { return image }
        let scale = CGFloat(maxPixels) / CGFloat(max(width, height))
        let targetWidth = max(1, Int((CGFloat(width) * scale).rounded()))
        let targetHeight = max(1, Int((CGFloat(height) * scale).rounded()))
        guard
            let context = CGContext(
                data: nil, width: targetWidth, height: targetHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage().map {
            NSImage(cgImage: $0, size: NSSize(width: targetWidth, height: targetHeight))
        } ?? image
    }
}

private struct BreakBackgroundContent: View, Equatable {
    let theme: String
    let image: NSImage?
    let imageRevision: UInt64
    let blurRadius: CGFloat
    let isSample: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.theme == rhs.theme && lhs.imageRevision == rhs.imageRevision && lhs.blurRadius == rhs.blurRadius
            && lhs.isSample == rhs.isSample
    }

    var body: some View {
        Group {
            if theme == "blurImage", let image {
                GeometryReader { geometry in
                    let size = geometry.size
                    let imageView = Image(nsImage: image).resizable().scaledToFill()
                    if blurRadius > 0 {
                        imageView
                            .frame(width: size.width + blurRadius * 3, height: size.height + blurRadius * 3)
                            .blur(radius: blurRadius, opaque: true)
                            .position(x: size.width / 2, y: size.height / 2)
                    } else {
                        imageView
                            .frame(width: size.width, height: size.height)
                            .position(x: size.width / 2, y: size.height / 2)
                    }
                }.clipped()
            } else if isSample {
                // A neutral stand-in for the desktop without reading the user's screen.
                LinearGradient(
                    colors: [Color(.sRGB, red: 0.58, green: 0.76, blue: 0.84), .gray, .indigo],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                DesktopBlurView()
            }
        }
        .overlay(.black.opacity(0.58))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BreakBackgroundView: View, Equatable {
    let model: AppModel
    let isSample: Bool
    @StateObject private var state: BreakBackgroundState

    init(model: AppModel, isSample: Bool = false) {
        self.model = model
        self.isSample = isSample
        _state = StateObject(wrappedValue: BreakBackgroundState(model: model, isSample: isSample))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.isSample == rhs.isSample
    }

    var body: some View {
        BreakBackgroundContent(
            theme: state.theme,
            image: state.displayImage,
            imageRevision: state.imageRevision,
            blurRadius: CGFloat(state.blurRadius),
            isSample: isSample
        )
        .equatable()
    }
}

struct DesktopBlurView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
