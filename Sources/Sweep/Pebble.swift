import SwiftUI

/// A module's flat icon badge: the SF Symbol in the module's tint on a soft tinted rounded square.
/// The same drawing makes the small card badge and the larger module icon (capped, so it never becomes hero art).
/// The extra parameters are kept for call sites that animate it; they only nudge the tint's strength.
struct GlassPebble: View {
  let symbol: String
  let theme: ModuleTheme
  let size: CGFloat
  var light: CGSize = .zero
  /// 0...1: how strongly the tint shows (scanning raises it).
  var energy: Double = 0
  var lean: Double = 0
  var glint = false

  var body: some View {
    let side = min(size, 72)
    let face = RoundedRectangle(cornerRadius: side * 0.26, style: .continuous)
    ZStack {
      face.fill(theme.accent.opacity(0.13 + energy * 0.08))
      Image(systemName: symbol)
        .font(.system(size: side * 0.46, weight: .semibold))
        .symbolRenderingMode(.monochrome)
        .foregroundStyle(theme.accent)
    }
    .frame(width: side, height: side)
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
