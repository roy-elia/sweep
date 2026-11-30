import AppKit
import SweepCore
import SwiftUI

/// The small "Review" key on a result card: 22 pt tall, 6 pt corners, white 18 %.
/// Key states: a ghost key is #D7CAE3 at 16 %, 24 % under the pointer, 48 % pressed; the
/// prominent key is white at 90 %, dimming slightly when pressed.
struct GhostKeyStyle: ButtonStyle {
  let prominent: Bool
  let radius: CGFloat
  func makeBody(configuration: Configuration) -> some View { GhostKeyBody(configuration: configuration, prominent: prominent, radius: radius) }
}

private struct GhostKeyBody: View {
  let configuration: ButtonStyleConfiguration
  let prominent: Bool
  let radius: CGFloat
  @State private var hovered = false
  @Environment(\.isEnabled) private var enabled
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let ghost = configuration.isPressed ? 0.14 : hovered ? 0.12 : 0.07
    configuration.label
      .background(prominent ? AnyShapeStyle(Palette.accent.opacity(configuration.isPressed ? 0.85 : 1))
                            : AnyShapeStyle(Color.primary.opacity(ghost)), in: shape)
      .opacity(enabled ? 1 : 0.45)
      .onHover { hovered = $0 }
      // Glass keys: hover 0.2 s, press 0.1 s, both ease-in-out.
      .animation(.easeInOut(duration: 0.2), value: hovered)
      .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
  }
}

struct ReviewChip: View {
  let title: String
  /// The card's one direct action (Clean, Run): a white key with dark text.
  var prominent = false
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      let shape = RoundedRectangle(cornerRadius: CardMetrics.chipRadius, style: .continuous)
      // The white key's dark label is medium, the glass key's white label semibold.
      Text(title).font(.system(size: CardMetrics.chipFont, weight: prominent ? .medium : .semibold))
        .foregroundStyle(prominent ? Palette.onAccent : Color.primary).lineLimit(1).fixedSize()
        .padding(.horizontal, 12).frame(height: CardMetrics.chipHeight)
        .overlay { if !prominent { shape.strokeBorder(Palette.hairline, lineWidth: 1) } }
        .contentShape(shape)
    }
    .buttonStyle(GhostKeyStyle(prominent: prominent, radius: CardMetrics.chipRadius))
  }
}

/// The checkbox on dark glass: a 22 pt rounded square, white 12 % with a hairline, a bold white tick when on.
struct GlassCheckStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    Button { configuration.isOn.toggle() } label: {
      HStack(spacing: 10) {
        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.primary)
          .opacity(configuration.isOn ? 1 : 0)
          .frame(width: CardMetrics.check, height: CardMetrics.check)
          .background(Color.ink(configuration.isOn ? 0.14 : 0.06), in: shape)
          .overlay(shape.strokeBorder(Color.ink(0.22), lineWidth: 1))
        configuration.label
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
  }
}

/// Dims while pressed.
struct PressDim: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.65 : 1) }
}

extension View {
  /// Result-card surface: `FluxBackground` (see `FluxSurface`), warmed at the top right by the
  /// module the card stands for, 12 pt continuous corners, clipped.
  func careSurface(_ module: Module, completed: Bool = false, emblemGlow: Color? = nil, strength: Double = FluxSurface.layerOpacity) -> some View {
    modifier(FluxSurface(glow: module.theme.glow, completed: completed, emblemGlow: emblemGlow, strength: strength))
  }
}

/// The card surface:
/// - normal: fill white 18 % → 10 %, hovered 24 % → 12 %, rim white 14 % → 6 % (top to bottom).
/// - reviewed / completed: fill black 14 %, rim white 10 % → clear, no hover.
/// The view draws at half opacity, so `layerOpacity` is 0.5. Hover eases in and out (0.3 s).
struct FluxSurface: ViewModifier {
  let glow: Color
  var completed = false
  /// Quick Check cards : the card takes the
  /// colour of its emblem under the art and down the right side, strongest just below the emblem and still
  /// visible at the card's foot, fading out about 60 % of the way across.
  var emblemGlow: Color? = nil
  static let layerOpacity = 0.5
  /// A module's own result cards draw the fill in full (white about 18 % at the
  /// top, 14 % at the foot); Quick Check's draw it at half.
  static let moduleOpacity = 1.0
  var strength = FluxSurface.layerOpacity
  static let emblemGlowOpacity = 0.6
  /// The glow reaches about half the card's width (a narrow card gets a short glow, a wide one a long glow).
  static let emblemGlowReach: CGFloat = 0.68
  @State private var hovered = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous)
    content
      .background {
        shape.fill(completed ? Palette.well : Palette.card)
          .shadow(color: .black.opacity(hovered && !completed ? 0.10 : 0.05), radius: hovered ? 8 : 3, y: 1)
      }
      .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 1))
      .onHover { if !completed { hovered = $0 } }
      .animation(Motion.hover, value: hovered)
  }
}
