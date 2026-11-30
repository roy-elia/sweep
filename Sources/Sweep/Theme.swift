import AppKit
import SwiftUI

/// Sweep's per-module colour. The window itself is neutral; a module's tint shows only on its icons,
/// small highlights and progress. `glow` is the tint itself, `top` a deeper step for shading and
/// `bottom` the middle step.
struct ModuleTheme {
  let top: Color
  let bottom: Color
  let glow: Color

  /// The tint used on icons, badges and thin highlights.
  var accent: Color { glow }

  /// The window background: the system's own, light or dark.
  var background: some View { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }

  init(top: Color, bottom: Color, glow: Color) { self.top = top; self.bottom = bottom; self.glow = glow }

  /// One tint as light/dark pair: the deeper and lighter steps come from the same hue.
  init(light: UInt32, dark: UInt32) {
    let base = Palette.dynamic(light: light, dark: dark)
    self.init(top: base, bottom: base, glow: base)
  }
}

extension Module {
  /// Restrained per-module tints: used on icons and small highlights only, never as a window wash.
  var theme: ModuleTheme {
    switch self {
    case .quickCheck: ModuleTheme(light: 0x0B8F78, dark: 0x3CCFB4)
    case .cleanup: ModuleTheme(light: 0x2F9E57, dark: 0x5CCB82)
    case .protection: ModuleTheme(light: 0x2E7DD1, dark: 0x6AAAF0)
    case .performance: ModuleTheme(light: 0xC77A12, dark: 0xF0AA4A)
    case .applications: ModuleTheme(light: 0x4A6FD6, dark: 0x8CA5F5)
    case .clutter: ModuleTheme(light: 0x1590A6, dark: 0x4CC6DB)
    case .cloudFiles: ModuleTheme(light: 0x3A86C8, dark: 0x7DB8EA)
    case .emailCleanup: ModuleTheme(light: 0xBF5B3A, dark: 0xEE9372)
    case .diskMap: ModuleTheme(light: 0x6C8A1F, dark: 0xA6C85A)
    case .myActivity: ModuleTheme(light: 0x5F7388, dark: 0x9DB0C4)
    case .toolkit: ModuleTheme(light: 0x8A6A3D, dark: 0xCDA971)
    }
  }

  /// Progress and highlight colour for a module.
  var progressColor: Color { theme.accent }
}

/// Small pill used for Review / Clean on tiles and for header controls.
/// Liquid Glass belongs to the floating layer only, so a pill gets glass when it floats over the module's
/// background (`floating`), and a plain translucent fill when it sits on a card or row in the content layer.
/// The prominent pill is the view's primary action: a solid white fill, never tinted glass.
struct PillButton: View {
  let title: String
  var prominent = false
  var floating = false
  let action: () -> Void
  var body: some View {
    if floating {
      Button(action: action) {
        Text(title).typeStyle(.semibold12).lineLimit(1).fixedSize().foregroundStyle(.primary)
          .padding(.horizontal, 12).frame(height: 24).contentShape(Capsule())
      }
      .buttonStyle(PillPress())
      .glassEffect(.regular.interactive(), in: .capsule)
    } else {
      // On cards and panels: the small key (24 pt, 8 pt corners) with its ghost or white states.
      let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
      Button(action: action) {
        Text(title).typeStyle(.semibold12).lineLimit(1).fixedSize()
          .foregroundStyle(prominent ? Palette.onAccent : Color.primary)
          .padding(.horizontal, 12).frame(height: 24).contentShape(shape)
      }
      .buttonStyle(GhostKeyStyle(prominent: prominent, radius: 8))
    }
  }

  private var fill: AnyShapeStyle {
    if prominent { return AnyShapeStyle(Palette.accent) }
    return floating ? AnyShapeStyle(.clear) : AnyShapeStyle(Color.ink(PillPress.contentFill))
  }
}

/// Press feedback for pills: dims while pressed (glass pills also get the system's interactive response).
private struct PillPress: ButtonStyle {
  /// Fill of a content-layer pill on a card: enough to read as a control without becoming a second surface.
  static let contentFill = 0.16
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
  }
}

/// Freezes a layer's animations (and its sublayers') while Sweep is in the background
/// does with its window background and emblems, and resumes them from the same point when Sweep comes back.
@MainActor
final class InactivePause {
  private weak var layer: CALayer?
  private var observers: [NSObjectProtocol] = []

  func watch(_ layer: CALayer) {
    self.layer = layer
    if observers.isEmpty {
      let nc = NotificationCenter.default
      observers = [
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.pause() }
        },
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.resume() }
        },
      ]
    }
    if !NSApp.isActive { pause() }
  }

  func stop() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
  }

  private func pause() {
    guard let layer, layer.speed != 0 else { return }
    let t = layer.convertTime(CACurrentMediaTime(), from: nil)
    layer.speed = 0
    layer.timeOffset = t
  }

  private func resume() {
    guard let layer, layer.speed == 0 else { return }
    let paused = layer.timeOffset
    layer.speed = 1
    layer.timeOffset = 0
    layer.beginTime = 0
    layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - paused
  }
}
