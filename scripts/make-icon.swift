import AppKit
import CoreGraphics
import Foundation

// Original vector icon for Wink ("Calm Eye & Horizon"), rendered locally at each unique macOS icon pixel size.
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.iconset"
let outputDirectory = URL(fileURLWithPath: output)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgbSpace, components: [red, green, blue, alpha])!
}

func drawLinear(in context: CGContext, stops: [(CGFloat, CGColor)], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorsSpace: srgbSpace, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
    context.drawLinearGradient(
        gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawRadial(in context: CGContext, stops: [(CGFloat, CGColor)], center: CGPoint, radius: CGFloat) {
    let gradient = CGGradient(colorsSpace: srgbSpace, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
    context.drawRadialGradient(
        gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawIcon(in context: CGContext) {
    let baseRect = CGRect(x: 64, y: 64, width: 896, height: 896)
    let basePath = CGPath(roundedRect: baseRect, cornerWidth: 204, cornerHeight: 204, transform: nil)

    context.saveGState()
    context.addPath(basePath)
    context.clip()
    drawLinear(
        in: context,
        stops: [
            (0.0, rgba(0.055, 0.245, 0.365)),
            (0.44, rgba(0.075, 0.135, 0.305)),
            (1.0, rgba(0.045, 0.060, 0.175)),
        ],
        from: CGPoint(x: 512, y: 64),
        to: CGPoint(x: 512, y: 960))
    drawRadial(
        in: context,
        stops: [
            (0.0, rgba(0.45, 0.72, 1.0, 0.22)),
            (0.55, rgba(0.28, 0.52, 0.90, 0.08)),
            (1.0, rgba(0.20, 0.40, 0.80, 0.0)),
        ],
        center: CGPoint(x: 270, y: 840),
        radius: 620)
    drawRadial(
        in: context,
        stops: [
            (0.0, rgba(0.24, 0.90, 0.86, 0.44)),
            (0.48, rgba(0.14, 0.68, 0.76, 0.20)),
            (1.0, rgba(0.08, 0.34, 0.50, 0.0)),
        ],
        center: CGPoint(x: 512, y: 420),
        radius: 520)
    context.restoreGState()

    let eye = CGMutablePath()
    eye.move(to: CGPoint(x: 180, y: 512))
    eye.addCurve(
        to: CGPoint(x: 844, y: 512),
        control1: CGPoint(x: 339, y: 768),
        control2: CGPoint(x: 685, y: 768))
    eye.addCurve(
        to: CGPoint(x: 180, y: 512),
        control1: CGPoint(x: 685, y: 256),
        control2: CGPoint(x: 339, y: 256))
    eye.closeSubpath()

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -22), blur: 44, color: rgba(0.01, 0.03, 0.12, 0.58))
    context.addPath(eye)
    context.setFillColor(rgba(0.86, 0.96, 1.0))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(eye)
    context.clip()
    drawLinear(
        in: context,
        stops: [
            (0.0, rgba(0.64, 0.92, 0.96)),
            (0.36, rgba(0.88, 0.98, 1.0)),
            (1.0, rgba(0.98, 0.995, 1.0)),
        ],
        from: CGPoint(x: 512, y: 316),
        to: CGPoint(x: 512, y: 708))

    let irisRect = CGRect(x: 380, y: 380, width: 264, height: 264)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgba(0.04, 0.16, 0.34, 0.38))
    context.addEllipse(in: irisRect)
    context.setFillColor(rgba(0.06, 0.16, 0.36))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addEllipse(in: irisRect)
    context.clip()
    drawLinear(
        in: context,
        stops: [
            (0.0, rgba(0.34, 0.95, 0.90)),
            (0.34, rgba(0.12, 0.62, 0.78)),
            (0.72, rgba(0.07, 0.22, 0.46)),
            (1.0, rgba(0.05, 0.10, 0.26)),
        ],
        from: CGPoint(x: 512, y: 380),
        to: CGPoint(x: 512, y: 644))
    drawRadial(
        in: context,
        stops: [
            (0.0, rgba(0.78, 1.0, 0.96, 0.95)),
            (0.5, rgba(0.24, 0.88, 0.88, 0.48)),
            (1.0, rgba(0.10, 0.48, 0.68, 0.0)),
        ],
        center: CGPoint(x: 512, y: 396),
        radius: 140)
    context.setFillColor(rgba(0.04, 0.08, 0.20, 0.96))
    context.fillEllipse(in: CGRect(x: 452, y: 452, width: 120, height: 120))
    context.setFillColor(rgba(1.0, 1.0, 1.0, 0.95))
    context.fillEllipse(in: CGRect(x: 540, y: 542, width: 38, height: 38))
    context.setFillColor(rgba(0.80, 0.99, 1.0, 0.70))
    context.fillEllipse(in: CGRect(x: 582, y: 518, width: 16, height: 16))
    context.restoreGState()

    context.addPath(eye)
    context.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.70))
    context.setLineWidth(10)
    context.strokePath()
    context.restoreGState()
}

func renderPNG(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = graphicsContext
    let cgContext = graphicsContext.cgContext
    cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon(in: cgContext)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

// Render each unique pixel size once; iconset entries like 16@2x and 32@1x share the same 32px bitmap.
var renderedPNGs: [Int: Data] = [:]
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    renderedPNGs[pixels] = renderPNG(pixels: pixels)
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let url = outputDirectory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try renderedPNGs[points * scale]!.write(to: url)
    }
}

// An ICNS file is a sized container of PNG representations. Writing it directly
// keeps icon regeneration independent of iconutil versions and tool selection.
let representations: [(type: String, pixels: Int)] = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128),
    ("ic08", 256), ("ic09", 512), ("ic10", 1024), ("ic11", 32),
    ("ic12", 64), ("ic13", 256), ("ic14", 512),
]

func lengthData(_ count: Int) -> Data {
    var value = UInt32(count).bigEndian
    return withUnsafeBytes(of: &value) { Data($0) }
}

var entries = Data()
for (type, pixels) in representations {
    let png = renderedPNGs[pixels]!
    entries.append(contentsOf: type.utf8)
    entries.append(lengthData(png.count + 8))
    entries.append(png)
}

var icon = Data("icns".utf8)
icon.append(lengthData(entries.count + 8))
icon.append(entries)
let iconURL = outputDirectory.deletingPathExtension().appendingPathExtension("icns")
try icon.write(to: iconURL)
print("Created \(iconURL.path)")
