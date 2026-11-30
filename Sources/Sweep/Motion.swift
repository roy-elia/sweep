import AppKit
import SwiftUI

// Sweep's motion and emblem design. Everything here is filled shapes and gradients (no strokes on
// glass), and every animation stops or simplifies when Reduce Motion is on.

/// The module's emblem: a glossy pebble in the module's colours with the module's symbol pressed into it.
/// While idle it floats gently; `active` adds a slow glow pulse (scanning).
struct Emblem: View {
  let module: Module
  var size: CGFloat = 200
  var active = false
  @ReducedMotion private var reduceMotion
  @State private var float = false
  @State private var tilt = CGSize.zero
  @State private var hovering = false

  @ViewBuilder private var pebble: some View {
    GlassPebble(symbol: module.symbol, theme: module.theme, size: size, energy: active ? (float && !reduceMotion ? 1 : 0.5) : 0)
  }

  /// The asset pack's art for this module, if it supplies any: the scan loop while scanning, else the
  /// intro sequence, else a still emblem image.
  private var packArt: AnyView? {
    let a = Pack.assets(module)
    // Sequences move themselves on Core Animation (see `layerDriven`).
    if active, let seq = Pack.sequence(a?.scanLoop) {
      return AnyView(SequenceView(url: seq.url, fps: seq.fps, rest: seq.rest, mode: .loop,
                                  drift: .orbit(radius: 10, period: 2, scale: 1.04, breath: Motion.scanBreath / 2)))
    }
    if !active, let seq = Pack.sequence(a?.intro) {
      return AnyView(SequenceView(url: seq.url, fps: seq.fps, rest: seq.rest, mode: .intro,
                                  scrub: hovering ? (tilt.width + 1) / 2 : nil,
                                  drift: .float(amplitude: size * 0.03, period: 2.6)))
    }
    if let img = Pack.image(a?.emblem) {
      return AnyView(Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: size * 1.3, height: size * 1.3))
    }
    return nil
  }

  /// True when the art is a pack sequence, which floats, circles and breathes on its own layer; SwiftUI's
  /// repeating animations would otherwise re-render the view every frame for as long as it is shown.
  private var layerDriven: Bool {
    let a = Pack.assets(module)
    return Pack.sequence(active ? a?.scanLoop : a?.intro) != nil
  }

  var body: some View {
    Group { if let art = packArt { art.frame(width: size * 1.3, height: size * 1.3) } else { pebble } }
      .accessibilityHidden(true)
  }
}

/// The idle emblem's slow float: up and down by `amplitude`, 2.6 s each way. Drawn 30 times a second, which is
/// plenty for a few points of travel and costs half of a full-rate animation, and paused where it is once the
/// person has been away for a while (`IdleMotion`). Still under Reduce Motion and in snapshots.
struct IdleFloat: ViewModifier {
  let on: Bool
  let amplitude: CGFloat
  @ReducedMotion private var reduceMotion

  func body(content: Content) -> some View {
    let moving = on && !reduceMotion && !Entrance.settled
    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving || !IdleMotion.shared.awake)) { ctx in
      let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 5.2) / 5.2
      content.offset(y: !on ? 0 : moving ? cos(t * 2 * .pi) * amplitude : amplitude)
    }
  }
}

/// Moves content around a small circle, one turn per `period` seconds. Still under Reduce Motion and in snapshots.
struct OrbitDrift: ViewModifier {
  let on: Bool
  let radius: CGFloat
  let period: Double
  @ReducedMotion private var reduceMotion

  func body(content: Content) -> some View {
    let moving = on && !reduceMotion && !Entrance.settled
    TimelineView(.animation(paused: !moving)) { ctx in
      let a = moving ? ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period * 2 * .pi : 0
      content.offset(x: moving ? cos(a) * radius : 0, y: moving ? sin(a) * radius : 0)
    }
  }
}

/// Result cards arrive with their screen (the whole results screen moves as one, see
/// `Motion.resultsRise`), so this no longer staggers them; the modifier stays as the one place to change that.
struct Entrance: ViewModifier {
  let index: Int
  var enabled = true
  /// Set by the snapshot harness: cards appear in place with no entrance.
  @MainActor static var settled = false

  func body(content: Content) -> some View { content }
}

extension View {
  func entrance(_ index: Int, enabled: Bool = true) -> some View { modifier(Entrance(index: index, enabled: enabled)) }
}

/// A short burst of sparks from the main action button when a clean or run finishes.
struct FinishBurst: View {
  let color: Color
  @ReducedMotion private var reduceMotion
  @State private var go = false
  private let sparks: [(angle: Double, distance: CGFloat, size: CGFloat)] = (0..<18).map { i in
    let a = Double(i) / 18 * 2 * .pi + Double(i % 3) * 0.12
    return (a, CGFloat(90 + (i * 37) % 70), CGFloat(5 + (i * 13) % 6))
  }

  var body: some View {
    ZStack {
      if !reduceMotion {
        ForEach(sparks.indices, id: \.self) { i in
          let s = sparks[i]
          Image(systemName: i % 3 == 0 ? "sparkle" : "circle.fill")
            .font(.system(size: s.size * (i % 3 == 0 ? 2.2 : 1)))
            .foregroundStyle(i % 2 == 0 ? .white : color)
            .offset(x: go ? cos(s.angle) * s.distance : 0, y: go ? sin(s.angle) * s.distance - (go ? 20 : 0) : 0)
            .opacity(go ? 0 : 1)
            .scaleEffect(go ? 0.4 : 1)
        }
      }
    }
    .onAppear { withAnimation(.easeOut(duration: 0.9)) { go = true } }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// A content card's surface: one flat neutral fill with a hairline; Increase Contrast strengthens the rim.
struct CardSurface: ViewModifier {
  let strength: Double
  let radius: CGFloat
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content
      .background(Palette.card, in: shape)
      .overlay(shape.strokeBorder(contrast == .increased ? Color.primary.opacity(0.5) : Palette.hairline, lineWidth: 1))
  }
}

/// Label text at a softer opacity; full strength under Increase Contrast.
struct SoftWhite: ViewModifier {
  let opacity: Double
  @Environment(\.colorSchemeContrast) private var contrast
  func body(content: Content) -> some View { content.foregroundStyle(.primary.opacity(contrast == .increased ? 1 : opacity)) }
}

extension View {
  func cardSurface(_ strength: Double = 0.24, radius: CGFloat = 22) -> some View { modifier(CardSurface(strength: strength, radius: radius)) }
  func softWhite(_ opacity: Double) -> some View { modifier(SoftWhite(opacity: opacity)) }
}

extension View {
  /// Secondary caption text in the review lists, dark enough for 4.5:1 on their white rows (6.6:1).
  func listCaption() -> some View { font(.caption).foregroundStyle(.primary.opacity(0.75)) }
}

/// Idle decoration (the emblem's float, the Scan ring's turn, the glint) runs while the person is around and
/// comes to rest after `rest` seconds without a move, click, scroll or key, so an open but untouched window
/// stops redrawing. Scanning and progress motion do not depend on this.
@MainActor @Observable
final class IdleMotion {
  static let shared = IdleMotion()
  static let rest: TimeInterval = 20

  private(set) var awake = true
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var lastWake = Date.distantPast

  private init() {
    NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseEntered, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] e in
      self?.wake(); return e
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.wake() }
    }
    // The aurora stops the moment the app is no longer active (resign-active handler), not 20 s later.
    NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.rest() }
    }
    wake()
  }

  private func rest() {
    timer?.invalidate()
    lastWake = .distantPast
    if awake { awake = false }
  }

  func wake() {
    let now = Date()
    // Pointer moves arrive in bursts; one timer reset a second is enough.
    guard !awake || now.timeIntervalSince(lastWake) > 1 else { return }
    lastWake = now
    if !awake { awake = true }
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: Self.rest, repeats: false) { [weak self] _ in
      Task { @MainActor in self?.awake = false }
    }
  }
}

/// The small busy mark on a card (`CircularProgressIndicator`, indeterminate): an open white ring that turns once
/// every 0.5 s. With motion reduced it stands still.
struct TileSpinner: View {
  var size: CGFloat = 16
  @ReducedMotion private var reduceMotion
  @State private var turning = false
  var body: some View {
    Circle().trim(from: 0.08, to: 0.8)
      .stroke(.white, style: StrokeStyle(lineWidth: max(1.5, size / 8), lineCap: .round))
      .frame(width: size, height: size)
      .rotationEffect(.degrees(turning ? 360 : 0))
      .onAppear {
        guard !reduceMotion else { return }
        withAnimation(.linear(duration: 0.5).repeatForever(autoreverses: false)) { turning = true }
      }
      .accessibilityLabel("Working")
  }
}
