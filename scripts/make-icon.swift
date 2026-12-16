import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let opt: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
func go(_ _: Any?...) {}
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func rc(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: w) }
func c(_ a: [CGFloat]) -> CGColor { CGColor(colorSpace: srgb, components: a.count == 3 ? a + [1] : a)! }
let base = CGPath(roundedRect: rc(64, 64, 896), cornerWidth: 204, cornerHeight: 204, transform: nil)
let iris = CGPath(ellipseIn: rc(380, 380, 264), transform: nil)
let eye = CGMutablePath()
go(
    eye.move(to: pt(180, 512)), eye.addCurve(to: pt(844, 512), control1: pt(339, 768), control2: pt(685, 768)),
    eye.addCurve(to: pt(180, 512), control1: pt(685, 256), control2: pt(339, 256)), eye.closeSubpath())
let irisS: [[CGFloat]] = [
    [0, 0.34, 0.95, 0.9], [0.34, 0.12, 0.62, 0.78], [0.72, 0.07, 0.22, 0.46], [1, 0.05, 0.1, 0.26],
]
let dots: [[CGFloat]] = [
    [0.04, 0.08, 0.2, 0.96, 452, 452, 120], [1, 1, 1, 0.95, 540, 542, 38], [0.8, 0.99, 1, 0.7, 582, 518, 16],
]
var pngs: [Int: Data] = [:]
for px in [16, 32, 64, 128, 256, 512, 1024] {
    let bmp = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(bitmapImageRep: bmp)!
    NSGraphicsContext.current = gc
    let x = gc.cgContext
    x.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func g(_ s: [[CGFloat]], _ v: CGFloat...) {
        let gr = CGGradient(
            colorsSpace: srgb, colors: s.map { c(Array($0.dropFirst())) } as CFArray, locations: s.map { $0[0] })!
        let q = pt(v[0], v[1])
        v.count == 2
            ? x.drawLinearGradient(gr, start: pt(512, v[0]), end: pt(512, v[1]), options: opt)
            : x.drawRadialGradient(gr, startCenter: q, startRadius: 0, endCenter: q, endRadius: v[2], options: opt)
    }
    func cl(_ p: CGPath, _ b: () -> Void) { go(x.saveGState(), x.addPath(p), x.clip(), b(), x.restoreGState()) }
    func sh(_ p: CGPath, _ d: CGFloat, _ bl: CGFloat, _ s: [CGFloat], _ f: [CGFloat]) {
        go(
            x.saveGState(), x.setShadow(offset: CGSize(width: 0, height: d), blur: bl, color: c(s)), x.addPath(p),
            x.setFillColor(c(f)), x.fillPath(), x.restoreGState())
    }
    cl(base) {
        g([[0, 0.055, 0.245, 0.365], [0.44, 0.075, 0.135, 0.305], [1, 0.045, 0.06, 0.175]], 64, 960)
        g([[0, 0.45, 0.72, 1, 0.22], [0.55, 0.28, 0.52, 0.9, 0.08], [1, 0.2, 0.4, 0.8, 0]], 270, 840, 620)
        g([[0, 0.24, 0.9, 0.86, 0.44], [0.48, 0.14, 0.68, 0.76, 0.2], [1, 0.08, 0.34, 0.5, 0]], 512, 420, 520)
    }
    sh(eye, -22, 44, [0.01, 0.03, 0.12, 0.58], [0.86, 0.96, 1])
    cl(eye) {
        g([[0, 0.64, 0.92, 0.96], [0.36, 0.88, 0.98, 1], [1, 0.98, 0.995, 1]], 316, 708)
        sh(iris, -8, 18, [0.04, 0.16, 0.34, 0.38], [0.06, 0.16, 0.36])
        cl(iris) {
            g(irisS, 380, 644)
            g([[0, 0.78, 1, 0.96, 0.95], [0.5, 0.24, 0.88, 0.88, 0.48], [1, 0.1, 0.48, 0.68, 0]], 512, 396, 140)
            for d in dots { go(x.setFillColor(c(Array(d[0...3]))), x.fillEllipse(in: rc(d[4], d[5], d[6]))) }
        }
        go(x.addPath(eye), x.setStrokeColor(c([1, 1, 1, 0.7])), x.setLineWidth(10), x.strokePath())
    }
    NSGraphicsContext.restoreGraphicsState()
    pngs[px] = bmp.representation(using: .png, properties: [:])!
}
for (p, s) in [16, 32, 128, 256, 512].flatMap({ p in [(p, 1), (p, 2)] }) {
    try pngs[p * s]!.write(to: out.appendingPathComponent("icon_\(p)x\(p)\(s == 2 ? "@2x" : "").png"))
}
func be32(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
let ks = "icp4,icp5,icp6,ic07,ic08,ic09,ic10,ic11,ic12,ic13,ic14".split(separator: ",")
let ns = [16, 32, 64, 128, 256, 512, 1024, 32, 64, 256, 512]
let entries = Data(zip(ks, ns).flatMap { Data($0.0.utf8) + be32(pngs[$0.1]!.count + 8) + pngs[$0.1]! })
let icon = out.deletingPathExtension().appendingPathExtension("icns")
go(try (Data("icns".utf8) + be32(entries.count + 8) + entries).write(to: icon), print("Created \(icon.path)"))
