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

enum WellnessSymbols {
    static let blink = "eye.fill"

    static var posture: String {
        if #available(macOS 14, *) { return "figure.seated.side" }
        return "figure.stand"
    }
}

struct WellnessIconBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    let symbol: String
    let accent: Color
    var diameter: CGFloat = 34

    var body: some View {
        let fillOpacity = contrast == .increased ? 0.24 : (colorScheme == .dark ? 0.24 : 0.14)
        let strokeOpacity = contrast == .increased ? 0.5 : (colorScheme == .dark ? 0.36 : 0.22)
        ZStack {
            Circle()
                .fill(accent.opacity(fillOpacity))
                .overlay(Circle().strokeBorder(accent.opacity(strokeOpacity), lineWidth: 0.75))
            Image(systemName: symbol)
                .font(.system(size: diameter * 0.47, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(contrast == .increased ? Color.primary : accent)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

struct ReminderSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat
    var isCapsule = false

    func body(content: Content) -> some View {
        if isCapsule {
            if reduceTransparency {
                content
                    .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
            } else {
                #if compiler(>=6.2)
                    if #available(macOS 26.0, *) {
                        content.glassEffect(.regular, in: .capsule)
                    } else {
                        content
                            .background(.regularMaterial, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(
                                    Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.75))
                    }
                #else
                    content
                        .background(.regularMaterial, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.75))
                #endif
            }
        } else {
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
