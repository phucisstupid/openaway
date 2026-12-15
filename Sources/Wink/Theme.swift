import AppKit
import SwiftUI

// SDK 27 also exports a State macro. A type alias explicitly selects the
// backwards-compatible property wrapper on Command Line Tools without plugins.
typealias ViewState<Value> = SwiftUI.State<Value>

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

    var body: some View {
        let controlLabel = unit.isEmpty ? title : "\(title), \(unit)"
        let formatter = unlimitedAtZero ? Self.limitFormatter : Self.formatter
        LabeledContent {
            HStack {
                TextField(controlLabel, value: $value, formatter: formatter)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(minWidth: unlimitedAtZero ? 74 : 48, maxWidth: unlimitedAtZero ? nil : 48)
                    .focused($isFocused)
                    .onSubmit(clamp)
                    .onChange(of: isFocused) { focused in
                        if !focused { clamp() }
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

    private func clamp() {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        if clamped != value { value = clamped }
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

    var body: some View {
        let percentage = value.formatted(.percent.precision(.fractionLength(0)))
        LabeledContent(title) {
            HStack {
                Slider(value: $value)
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

struct BreakBackgroundView: View {
    @ObservedObject var model: AppModel
    var isSample = false

    var body: some View {
        let radius = CGFloat(model.settings.breakImageBlurRadius)
        Group {
            if model.settings.breakTheme == "blurImage", let image = model.breakImage {
                GeometryReader { geometry in
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width + radius * 3, height: geometry.size.height + radius * 3)
                        .blur(radius: radius, opaque: true)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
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
