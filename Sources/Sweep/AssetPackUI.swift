import AppKit
import ImageIO
import SweepCore
import SwiftUI

/// The asset pack Sweep is running with, if any: `Contents/Resources/Licensed/manifest.json` in the app,
/// or the folder in the `SWEEP_ASSET_PACK` environment variable (for trying a pack without rebuilding).
/// Every slot the pack leaves out keeps Sweep's own asset. Problems are logged and the bad slots ignored.
@MainActor
enum Pack {
  private static var loaded = false
  private static var stored: AssetPack?
  private static var images: [URL: NSImage] = [:]

  static var current: AssetPack? {
    get {
      if !loaded { stored = loadDefault(); loaded = true }
      return stored
    }
    set {
      stored = newValue
      loaded = true
      images.removeAll()
      Sounds.resetCache()
    }
  }

  static var soundSlots: Set<String> { Set(Sounds.Effect.allCases.map(\.slot)) }
  /// The licensed pack predates Sweep's local-only Cloud and Mail Files modules. Those modules use
  /// the native symbol fallback until dedicated art is supplied, so a valid older pack stays valid.
  static let moduleIDs: Set<String> = ["quickCheck", "cleanup", "protection", "performance", "applications", "clutter", "diskMap", "toolkit", "myActivity", "cloudFiles", "emailCleanup"]
  /// Every tool that can take a pack icon (`icon.<id>.png`). Quick Check cards use their source tool's icon.
  static let iconIDs: Set<String> = [
    "systemJunk", "aiClutter", "mail", "trash", "binaries",
    "threats", "permissions", "privacy.chrome", "privacy.edge", "privacy.brave", "privacy.arc", "privacy.firefox",
    "privacy.safari", "privacy.recents", "privacy.wifi",
    "maintenance", "login", "background",
    "uninstaller", "updates", "unused", "leftovers",
    "duplicates", "similar", "largeOld", "downloads", "dupDownloads", "diskImages", "cloud", "snapshots",
  ]

  private static func loadDefault() -> AssetPack? {
    let env = ProcessInfo.processInfo.environment["SWEEP_ASSET_PACK"]
    guard let root = env.map({ URL(fileURLWithPath: $0) }) ?? Bundle.main.resourceURL?.appending(path: "Licensed"),
          let pack = try? AssetPack.load(from: root) else { return nil }
    for problem in pack.validate(soundSlots: soundSlots, moduleIDs: moduleIDs, iconIDs: iconIDs) { NSLog("Asset pack: %@", problem) }
    return pack
  }

  static func assets(_ module: Module) -> AssetPack.ModuleAssets? { current?.module(module.rawValue) }

  /// A still image from the pack, cached.
  static func image(_ relative: String?) -> NSImage? {
    guard let url = current?.url(relative) else { return nil }
    if let img = images[url] { return img }
    let img = NSImage(contentsOf: url)
    images[url] = img
    return img
  }

  /// The pack's icon for a tool, if it has one.
  static func icon(_ tile: Tile) -> NSImage? { image(current?.manifest.icons?[tile.iconID]) }
  /// The pack's art for a place (`group.User Caches`, `ui.smartTip`, ...), if it has some.
  static func art(_ key: String) -> NSImage? { image(current?.manifest.art?[key]) }
  /// Whether the pack replaces any tool icons. When it does, tools it leaves out get a badge in the same
  /// size and shape, so full-colour icons and plain symbols never sit side by side.
  static var hasIcons: Bool { !(current?.manifest.icons ?? [:]).isEmpty }
  /// The module each tool belongs to, for the colour of its badge. Filled by Catalog.
  static var iconModules: [String: Module] = [:]

  /// A sequence slot that resolves to a readable file with at least one frame.
  static func sequence(_ seq: AssetPack.Sequence?) -> (url: URL, fps: Double, rest: Int?)? {
    guard let seq, let url = current?.url(seq.file), AssetPack.frameCount(url) > 0 else { return nil }
    return (url, seq.fps ?? 30, seq.restFrame)
  }
}

extension Sounds.Effect {
  /// The manifest key for this effect: scanStart, scanDone, cleanDone, cleanFailed, pressDown, pressUp.
  var slot: String { String(describing: self) }
}

/// Plays an image sequence (multi-image HEIF, APNG or GIF) frame by frame into a layer.
/// `.intro`: plays from the first frame to `rest` once, then holds it; while `scrub` is set, the frame
/// follows it instead (0 = first frame, 1 = last). `.loop`: repeats every frame.
/// Under Reduce Motion and in snapshots it shows the rest frame (intro) or the first frame (loop).
struct SequenceView: NSViewRepresentable {
  enum Mode { case intro, loop }
  /// Movement of the whole picture, run by Core Animation so it costs the app nothing per frame:
  /// `float` bobs up and down by `amplitude` each half `period`; `orbit` circles once per `period` while
  /// the picture breathes to `scale` every `breath` seconds.
  enum Drift: Equatable {
    case float(amplitude: CGFloat, period: Double)
    case orbit(radius: CGFloat, period: Double, scale: CGFloat, breath: Double)
  }
  let url: URL
  let fps: Double
  var rest: Int?
  let mode: Mode
  var scrub: CGFloat?
  var drift: Drift?
  @ReducedMotion private var reduceMotion

  func makeNSView(context: Context) -> SequenceLayerView { SequenceLayerView() }
  func updateNSView(_ view: SequenceLayerView, context: Context) {
    let still = reduceMotion || Entrance.settled
    view.configure(url: url, fps: fps, rest: rest, mode: mode, scrub: scrub, still: still)
    view.setDrift(still ? nil : drift)
  }
}

@MainActor
final class SequenceLayerView: NSView {
  private var source: CGImageSource?
  private var url: URL?
  private var count = 0
  private var fps = 30.0
  private var rest: Int?
  private var mode = SequenceView.Mode.intro
  private var scrub: CGFloat?
  private var still = false
  private var shown = -1
  private var start = Date()
  private var timer: Timer?
  /// Frames decoded off the main thread, kept while the view is on screen. Handing Core Animation an
  /// undecoded HEIF frame makes it decode during the main-thread commit on every tick.
  private var frames: [CGImage?] = []
  private var decoding = false
  private var generation = 0
  /// The picture lives in a sublayer so its drift animations are not reset by AppKit's layer updates.
  let picture = CALayer()
  private var drift: SequenceView.Drift?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    picture.contentsGravity = .resizeAspect
    layer?.addSublayer(picture)
  }

  override func layout() {
    super.layout()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    picture.bounds = bounds
    picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
  }

  func setDrift(_ d: SequenceView.Drift?) {
    guard d != drift else { return }
    drift = d
    applyDrift()
  }

  private func applyDrift() {
    picture.removeAnimation(forKey: "drift")
    picture.removeAnimation(forKey: "breath")
    guard window != nil, let drift else { return }
    let ease = CAMediaTimingFunction(name: .easeInEaseOut)
    switch drift {
    case .float(let amplitude, let period):
      // Layer y points up: start low, rise, and come back.
      let a = CABasicAnimation(keyPath: "transform.translation.y")
      a.fromValue = -amplitude
      a.toValue = amplitude
      a.duration = period
      a.autoreverses = true
      a.repeatCount = .infinity
      a.timingFunction = ease
      a.isAdditive = true
      picture.add(a, forKey: "drift")
    case .orbit(let radius, let period, let scale, let breath):
      let path = CGMutablePath()
      path.addEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
      let a = CAKeyframeAnimation(keyPath: "transform.translation")
      a.path = path
      a.duration = period
      a.repeatCount = .infinity
      a.calculationMode = .paced
      a.isAdditive = true
      picture.add(a, forKey: "drift")
      let b = CABasicAnimation(keyPath: "transform.scale")
      b.fromValue = 1
      b.toValue = scale
      b.duration = breath
      b.autoreverses = true
      b.repeatCount = .infinity
      b.timingFunction = ease
      picture.add(b, forKey: "breath")
    }
  }

  required init?(coder: NSCoder) { nil }

  private var restFrame: Int { min(max(rest ?? count - 1, 0), max(count - 1, 0)) }

  func configure(url: URL, fps: Double, rest: Int?, mode: SequenceView.Mode, scrub: CGFloat?, still: Bool) {
    if url != self.url {
      self.url = url
      source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
      count = source.map(CGImageSourceGetCount) ?? 0
      shown = -1
      start = Date()
      dropFrames()
    }
    self.fps = max(fps, 1)
    self.rest = rest
    self.mode = mode
    self.scrub = scrub
    self.still = still
    if !still, mode == .loop || scrub != nil { decodeAll() }
    tick()
    updateTimer()
  }

  /// The float and orbit hold still while Sweep is in the background.
  private let stillWhenInactive = InactivePause()

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    start = Date()
    if window == nil { dropFrames() }
    applyDrift()
    updateTimer()
    if window != nil { stillWhenInactive.watch(picture) } else { stillWhenInactive.stop() }
  }

  private func dropFrames() {
    generation += 1
    frames = []
    decoding = false
  }

  /// Decodes every frame once on a background queue; ticks use them as they arrive.
  private func decodeAll() {
    guard !decoding, frames.isEmpty, let url, count > 1 else { return }
    decoding = true
    frames = Array(repeating: nil, count: count)
    let gen = generation, n = count
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return }
      let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
      for i in 0..<n {
        guard let img = CGImageSourceCreateImageAtIndex(src, i, opts) else { continue }
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            guard let self, self.generation == gen, i < self.frames.count else { return }
            self.frames[i] = img
            if i == n - 1 { self.decoding = false }
          }
        }
      }
    }
  }

  private func image(at i: Int) -> CGImage? {
    if i < frames.count, let f = frames[i] { return f }
    // Before the cache is ready a loop keeps its current frame rather than decode on the main thread.
    if decoding, shown >= 0 { return nil }
    return source.flatMap { CGImageSourceCreateImageAtIndex($0, i, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
  }

  private func updateTimer() {
    // `IntroViewController`: an intro is never played; it rests on its frame and only follows
    // the pointer. Loops run.
    let needs = window != nil && !still && count > 1 && scrub == nil && mode == .loop
    if needs, timer == nil {
      let t = Timer(timeInterval: 1 / fps, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
      RunLoop.main.add(t, forMode: .common)
      timer = t
    } else if !needs {
      timer?.invalidate()
      timer = nil
    }
  }

  private func tick() {
    guard count > 0 else { return }
    let elapsed = Int(Date().timeIntervalSince(start) * fps)
    let target: Int
    if let scrub {
      target = Int((min(max(scrub, 0), 1) * CGFloat(count - 1)).rounded())
    } else if still {
      target = mode == .loop ? 0 : restFrame
    } else {
      target = mode == .loop ? elapsed % count : restFrame
    }
    if target != shown, let img = image(at: target) {
      shown = target
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      picture.contents = img
      CATransaction.commit()
    }
    if mode == .intro, scrub == nil, shown == restFrame { updateTimer() }
  }
}

/// `--make-sample-pack <dir>`: writes a small pack made only from generated gradients and sound,
/// to try the loader and as a template: an animated intro and scan loop for Cleanup, a still emblem and
/// a button fill for Protection, and a replacement "scan done" tone.
@MainActor
enum SamplePack {
  /// A soft radial gradient in `tint`, its light spot circling with `phase` (0...1).
  static func gradientImage(pixels: Int, phase: Double, tint: Color) -> CGImage? {
    let n = CGFloat(pixels)
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let c = NSColor(tint).usingColorSpace(.deviceRGB) ?? .systemTeal
    let colors = [c.withAlphaComponent(0.9).cgColor, c.withAlphaComponent(0).cgColor] as CFArray
    guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return nil }
    let a = phase * 2 * .pi
    let centre = CGPoint(x: n / 2 + cos(a) * n * 0.12, y: n / 2 + sin(a) * n * 0.12)
    ctx.drawRadialGradient(g, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: n * 0.48, options: [])
    return ctx.makeImage()
  }

  static func write(to dir: URL) throws {
    let fm = FileManager.default
    for sub in ["motion", "images", "sounds"] { try fm.createDirectory(at: dir.appending(path: sub), withIntermediateDirectories: true) }
    // 12-frame APNG built from the cleanup gradient at successive times.
    let seqURL = dir.appending(path: "motion/cleanup.png")
    guard let seq = CGImageDestinationCreateWithURL(seqURL as CFURL, "public.png" as CFString, 12, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationSetProperties(seq, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
    for i in 0..<12 {
      guard let img = gradientImage(pixels: 240, phase: Double(i) / 12, tint: Module.cleanup.theme.accent) else { throw CocoaError(.fileWriteUnknown) }
      CGImageDestinationAddImage(seq, img, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 1.0 / 12]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(seq) else { throw CocoaError(.fileWriteUnknown) }
    for (name, px) in [("images/protection-emblem.png", 240), ("images/protection-fill.png", 152)] {
      guard let img = gradientImage(pixels: px, phase: 0.5, tint: Module.protection.theme.accent),
            let d = CGImageDestinationCreateWithURL(dir.appending(path: name) as CFURL, "public.png" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
      CGImageDestinationAddImage(d, img, nil)
      guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
    }
    try tone(hz: 880, seconds: 0.25).write(to: dir.appending(path: "sounds/done.wav"))
    let manifest = """
    {
      "version": 1,
      "sounds": { "scanDone": "sounds/done.wav" },
      "modules": {
        "cleanup": {
          "intro": { "file": "motion/cleanup.png", "fps": 12, "restFrame": 6 },
          "scanLoop": { "file": "motion/cleanup.png", "fps": 12 }
        },
        "protection": {
          "emblem": "images/protection-emblem.png",
          "buttonFill": "images/protection-fill.png"
        }
      }
    }

    """
    try manifest.data(using: .utf8)!.write(to: dir.appending(path: AssetPack.manifestName))
  }

  /// A short sine tone with a soft fade, as a 16-bit mono WAV.
  static func tone(hz: Double, seconds: Double) -> Data {
    let rate = 44100, n = Int(Double(rate) * seconds)
    var pcm = Data(capacity: n * 2)
    for k in 0..<n {
      let t = Double(k) / Double(rate)
      let v = sin(2 * .pi * hz * t) * exp(-t * 9) * 0.5
      withUnsafeBytes(of: Int16(v * 32767).littleEndian) { pcm.append(contentsOf: $0) }
    }
    func le32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
    func le16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
    var d = Data("RIFF".utf8) + le32(36 + pcm.count) + Data("WAVE".utf8)
    d += Data("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(rate) + le32(rate * 2) + le16(2) + le16(16)
    d += Data("data".utf8) + le32(pcm.count) + pcm
    return d
  }

  /// Checks for `--selftest`: the sample pack loads cleanly and every slot it fills is used.
  static func selfTestChecks(dir: URL) -> [(String, Bool)] {
    let root = dir.appending(path: "sample-pack")
    var checks: [(String, Bool)] = []
    do { try write(to: root) } catch { return [("asset pack: sample pack written", false)] }
    guard let pack = try? AssetPack.load(from: root) else { return [("asset pack: sample pack loads", false)] }
    let problems = pack.validate(soundSlots: Pack.soundSlots, moduleIDs: Pack.moduleIDs, iconIDs: Pack.iconIDs)
    checks.append(("asset pack: sample manifest valid\(problems.isEmpty ? "" : " (\(problems.joined(separator: "; ")))")", problems.isEmpty))
    let previous = Pack.current
    Pack.current = pack
    defer { Pack.current = previous }
    checks.append(("asset pack: pack sound replaces scan done", Sounds.url(for: .scanDone)?.lastPathComponent == "done.wav"))
    checks.append(("asset pack: unfilled sound keeps Sweep's own", Sounds.url(for: .scanStart)?.path.contains("sample-pack") != true))
    let intro = Pack.sequence(Pack.assets(.cleanup)?.intro)
    checks.append(("asset pack: intro sequence has 12 frames at 12 fps, rest 6",
                   intro.map { AssetPack.frameCount($0.url) == 12 && $0.fps == 12 && $0.rest == 6 } ?? false))
    checks.append(("asset pack: protection emblem and button fill load",
                   Pack.image(Pack.assets(.protection)?.emblem) != nil && Pack.image(Pack.assets(.protection)?.buttonFill) != nil))
    checks.append(("asset pack: modules without pack art keep the pebble", Pack.assets(.performance) == nil))
    if let intro {
      let v = SequenceLayerView(frame: NSRect(x: 0, y: 0, width: 120, height: 120))
      v.configure(url: intro.url, fps: intro.fps, rest: intro.rest, mode: .intro, scrub: nil, still: true)
      checks.append(("asset pack: sequence player shows its rest frame", v.picture.contents != nil))
      v.setDrift(.float(amplitude: 4, period: 2.6))
      checks.append(("asset pack: emblem float needs no SwiftUI animation (layer drift waits for a window)",
                     v.picture.animation(forKey: "drift") == nil))
    }
    return checks
  }
}

/// A tool's icon: the pack's image when there is one, otherwise `fallback` (the tool's SF Symbol, styled by the caller).
struct TileIcon<Fallback: View>: View {
  let tile: Tile
  let size: CGFloat
  @ViewBuilder let fallback: () -> Fallback

  private var browserBundleID: String? {
    guard tile.id.hasPrefix("privacy.") else { return nil }
    return PrivacySource(rawValue: String(tile.id.dropFirst("privacy.".count)))?.bundleID
  }

  var body: some View {
    if tile.isCloudModuleCard, let provider = UserDefaults.standard.string(forKey: CloudAccounts.selectedKey).flatMap(CloudAccount.provider(ofID:)) {
      // A Cloud Files card carries its service's icon on a white tile.
      CloudServiceIcon(provider: provider, size: size * 0.74)
        .frame(width: size, height: size)
        .background(.white, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    } else if let img = Pack.icon(tile) {
      Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        .frame(width: size, height: size).accessibilityHidden(true)
    } else if let id = browserBundleID, NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil {
      // A browser's privacy card carries the browser's own app icon.
      // The app icon's artwork is 42 pt across on a 40 pt slot (an app icon has a tenth of
      // margin each side), its centre 2 pt further into the card.
      AppIcon(bundleID: id).frame(width: size * 1.3, height: size * 1.3).frame(width: size, height: size)
        .offset(x: -2, y: 2).accessibilityHidden(true)
    } else if Pack.hasIcons, let module = Pack.iconModules[tile.iconID] {
      SymbolBadge(symbol: tile.symbol, theme: module.theme, size: size)
    } else {
      fallback()
    }
  }
}

/// A piece of pack art at a fixed size, or `fallback` when the pack has none for `key`.
struct PackArt<Fallback: View>: View {
  let key: String
  var size: CGFloat
  var height: CGFloat? = nil
  @ViewBuilder let fallback: () -> Fallback
  var body: some View {
    if let img = Pack.art(key) {
      Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        .frame(width: size, height: height ?? size).accessibilityHidden(true)
    } else {
      fallback()
    }
  }
}

/// A tool's or module's symbol on a small glass pebble in its module's colours.
struct SymbolBadge: View {
  let symbol: String
  let theme: ModuleTheme
  let size: CGFloat

  var body: some View {
    // A small upright glass pebble, the same drawing as the module emblems.
    GlassPebble(symbol: symbol, theme: theme, size: size, lean: 0)
  }
}

/// The manager disclosure chevron (`chevron`, `chevron-expanded`, and their hover states).
struct ChevronMark: View {
  let expanded: Bool
  @State private var hovered = false
  var body: some View {
    let key = expanded ? (hovered ? "ui.chevronExpandedHovered" : "ui.chevronExpanded") : (hovered ? "ui.chevronHovered" : "ui.chevron")
    PackArt(key: key, size: 24) {
      Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).rotationEffect(.degrees(expanded ? 90 : 0))
    }
    .onHover { hovered = $0 }
  }
}

/// The small square "i" key (info about a row that cannot be selected, Disk Map info).
struct InfoKey: View {
  var body: some View {
    // Live Performance Manager: a dark serif "i" in a white key with a light grey edge.
    Text("i").font(.system(size: 11, weight: .bold, design: .serif)).foregroundStyle(Color(hex: 0x3A3A3C))
      .frame(width: 16, height: 18)
      .background(Color.white, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color(hex: 0xD1D1D6), lineWidth: 1))
  }
}
