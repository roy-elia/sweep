// Draws Sweep's app icon and writes Assets/Sweep.icns (and Assets/SweepIcon.png, the 1024 px master).
// An original mark: a violet-to-magenta tile on Apple's icon grid, a bright sweeping arc, and sparkles.
// Run: swift scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appending(path: "Assets")

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// A four-pointed sparkle centred on `c`, `r` from centre to tip.
func sparkle(_ c: CGPoint, _ r: CGFloat, pinch: CGFloat = 0.22) -> CGPath {
  let p = CGMutablePath(), k = r * pinch
  p.move(to: CGPoint(x: c.x, y: c.y + r))
  p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + k, y: c.y + k))
  p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + k, y: c.y - k))
  p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - k, y: c.y - k))
  p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - k, y: c.y + k))
  p.closeSubpath()
  return p
}

func draw(size px: Int) -> CGImage {
  let s = CGFloat(px) / 1024
  let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.scaleBy(x: s, y: s)
  ctx.interpolationQuality = .high

  // Apple's macOS grid: an 824 pt rounded tile centred in 1024, with a soft drop shadow.
  let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
  let shape = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
  ctx.saveGState()
  ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
  ctx.addPath(shape); ctx.setFillColor(color(0x5B21D6)); ctx.fillPath()
  ctx.restoreGState()

  ctx.saveGState()
  ctx.addPath(shape); ctx.clip()
  // Background: deep violet at the top to magenta at the bottom.
  let bg = CGGradient(colorsSpace: nil, colors: [color(0x4C1FD1), color(0x8A2BE2), color(0xE0338F)] as CFArray, locations: [0, 0.5, 1])!
  ctx.drawLinearGradient(bg, start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  // A glow behind the mark.
  let glow = CGGradient(colorsSpace: nil, colors: [color(0xFFB8F0, 0.55), color(0xFFB8F0, 0)] as CFArray, locations: [0, 1])!
  ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 480), startRadius: 0, endCenter: CGPoint(x: 512, y: 480), endRadius: 430, options: [])
  // Top sheen.
  let sheen = CGGradient(colorsSpace: nil, colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
  ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])

  // The sweep: three nested arcs, thick to thin, swinging up to the right like a broom stroke.
  let centre = CGPoint(x: 500, y: 350)
  for (i, (radius, width, alpha)) in [(215.0, 72.0, 1.0), (288.0, 36.0, 0.7), (348.0, 16.0, 0.45)].enumerated() {
    let arc = CGMutablePath()
    arc.addArc(center: centre, radius: radius, startAngle: .pi * (1.12 - Double(i) * 0.03), endAngle: .pi * 0.26, clockwise: true)
    ctx.saveGState()
    ctx.addPath(arc.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10))
    ctx.clip()
    let ink = CGGradient(colorsSpace: nil, colors: [color(0xFFFFFF, 0.15 * alpha), color(0xFFFFFF, alpha), color(0xFFF2FB, alpha)] as CFArray,
                         locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(ink, start: CGPoint(x: 180, y: 300), end: CGPoint(x: 760, y: 700), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
  }

  // Sparkles where the stroke ends.
  ctx.setShadow(offset: .zero, blur: 24, color: color(0xFFFFFF, 0.9))
  ctx.setFillColor(color(0xFFFFFF))
  ctx.addPath(sparkle(CGPoint(x: 690, y: 560), 108)); ctx.fillPath()
  ctx.addPath(sparkle(CGPoint(x: 790, y: 410), 44)); ctx.fillPath()
  ctx.addPath(sparkle(CGPoint(x: 600, y: 715), 32)); ctx.fillPath()
  ctx.restoreGState()

  // A hairline edge, as on Apple's own icons.
  ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1, dy: 1), cornerWidth: 185, cornerHeight: 185, transform: nil))
  ctx.setStrokeColor(color(0xFFFFFF, 0.18)); ctx.setLineWidth(2); ctx.strokePath()
  return ctx.makeImage()!
}

func png(_ img: CGImage, to url: URL) {
  let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, img, nil)
  CGImageDestinationFinalize(dest)
}

let set = FileManager.default.temporaryDirectory.appending(path: "Sweep-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
  png(draw(size: pt), to: set.appending(path: "icon_\(pt)x\(pt).png"))
  png(draw(size: pt * 2), to: set.appending(path: "icon_\(pt)x\(pt)@2x.png"))
}
png(draw(size: 1024), to: assets.appending(path: "SweepIcon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", assets.appending(path: "Sweep.icns").path]
try p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: set)
print(p.terminationStatus == 0 ? "wrote Assets/Sweep.icns" : "iconutil failed")
