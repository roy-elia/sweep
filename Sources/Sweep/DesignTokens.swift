import AppKit
import SwiftUI

/// The one Sweep accent (a fresh teal-green) and its roles. The accent means three things only: the primary
/// action per view, the current selection, and success. Windows are neutral; per-module tints
/// (`Module.theme`) appear only on icons and small highlights.
enum Palette {
  /// Primary button fill and selection: #0FA58C light / #2CC5AB dark.
  static let accent = dynamic(light: 0x0FA58C, dark: 0x2CC5AB)
  /// Label on the accent fill: white on the light teal (large text), deep green-black on the dark one.
  static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x04251F)
  /// The accent as text or an icon on window backgrounds, darkened for contrast on light: #08705F / #5EDCC4.
  static let accentInk = dynamic(light: 0x08705F, dark: 0x5EDCC4)
  /// Soft tint behind a selected row or icon badge.
  static let accentWash = dynamic(light: 0xDDF3EE, dark: 0x16413A)
  /// Secondary and tertiary text opacities (applied to the primary label colour).
  static let secondaryText = 0.72
  static let tertiaryText = 0.62
  /// Card, well and hairline colours, light and dark.
  static let card = dynamic(light: 0xFFFFFF, dark: 0x2A2A2D)
  static let well = dynamic(light: 0xF2F3F4, dark: 0x1E1E20)
  static let hairline = dynamic(light: 0xDADCDF, dark: 0x3A3A3E)
  /// Success, warning and danger.
  static let good = dynamic(light: 0x1F9D55, dark: 0x4CC97D)
  static let warn = dynamic(light: 0xC77A12, dark: 0xF0AA4A)
  static let danger = dynamic(light: 0xCC3B3B, dark: 0xF07070)

  static func dynamic(light: UInt32, dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { a in
      NSColor(hex: a.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil ? dark : light)
    })
  }
}

extension NSColor {
  convenience init(hex: UInt32) {
    self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
  }
}

extension Color {
  init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

/// Accent fill, keeps its colour in inactive windows; Return triggers it.
struct PrimaryActionStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(Palette.onAccent)
      .padding(.horizontal, 14)
      .frame(height: 28)
      .background(Palette.accent.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .opacity(enabled ? 1 : 0.45)
  }
}

extension View {
  func primaryAction() -> some View { buttonStyle(PrimaryActionStyle()).keyboardShortcut(.defaultAction) }
}

extension Color {
  /// A neutral overlay that reads on either appearance: white at `o` on dark, black at about 0.4 × `o` on light.
  static func ink(_ o: Double) -> Color {
    Color(nsColor: NSColor(name: nil) { a in
      a.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
        ? NSColor.labelColor.withAlphaComponent(o) : NSColor.black.withAlphaComponent(min(1, o * 0.4))
    })
  }
}

/// Sweep's type scale: size, weight, line height and letter spacing per token. Each token's name is one
/// weight step heavier than what it draws (`regular` = Light, `semibold` = Medium, `bold` = Semibold);
/// the `weight` here is what actually draws.
struct TypeStyle {
  let size: CGFloat
  let weight: Font.Weight
  let lineHeight: CGFloat
  let letterSpacing: CGFloat

  static let regular44 = TypeStyle(size: 28, weight: .semibold, lineHeight: 34, letterSpacing: 0)
  static let regular44Spaced = TypeStyle(size: 28, weight: .semibold, lineHeight: 34, letterSpacing: 0)
  static let semibold40 = TypeStyle(size: 28, weight: .semibold, lineHeight: 34, letterSpacing: 0)
  static let regular36 = TypeStyle(size: 26, weight: .semibold, lineHeight: 32, letterSpacing: 0)
  static let medium32 = TypeStyle(size: 22, weight: .medium, lineHeight: 28, letterSpacing: 0)
  static let regular32 = TypeStyle(size: 24, weight: .semibold, lineHeight: 30, letterSpacing: 0)
  static let semibold32 = TypeStyle(size: 24, weight: .semibold, lineHeight: 30, letterSpacing: 0)
  static let semibold24 = TypeStyle(size: 20, weight: .semibold, lineHeight: 26, letterSpacing: 0)
  static let regular24 = TypeStyle(size: 24, weight: .light, lineHeight: 32, letterSpacing: 0)
  static let semibold20 = TypeStyle(size: 15, weight: .semibold, lineHeight: 20, letterSpacing: 0)
  static let regular18 = TypeStyle(size: 15, weight: .regular, lineHeight: 20, letterSpacing: 0)
  static let semibold18 = TypeStyle(size: 15, weight: .semibold, lineHeight: 20, letterSpacing: 0)
  static let bold16 = TypeStyle(size: 16, weight: .semibold, lineHeight: 20, letterSpacing: 0)
  static let semibold16 = TypeStyle(size: 16, weight: .medium, lineHeight: 20, letterSpacing: 0)
  static let medium16 = TypeStyle(size: 13, weight: .regular, lineHeight: 18, letterSpacing: 0)
  static let regular16 = TypeStyle(size: 16, weight: .light, lineHeight: 20, letterSpacing: 0.3)
  static let bold14 = TypeStyle(size: 14, weight: .semibold, lineHeight: 20, letterSpacing: 0)
  static let semibold14 = TypeStyle(size: 14, weight: .medium, lineHeight: 20, letterSpacing: 0)
  static let medium14 = TypeStyle(size: 13, weight: .regular, lineHeight: 18, letterSpacing: 0)
  static let regular14 = TypeStyle(size: 14, weight: .light, lineHeight: 20, letterSpacing: 0)
  static let semibold12 = TypeStyle(size: 12, weight: .medium, lineHeight: 16, letterSpacing: 0.3)
  static let regular12 = TypeStyle(size: 12, weight: .light, lineHeight: 16, letterSpacing: 0)
  static let semibold11 = TypeStyle(size: 11, weight: .medium, lineHeight: 14, letterSpacing: 0)
  static let regular11 = TypeStyle(size: 11, weight: .light, lineHeight: 16, letterSpacing: 0)
  static let semibold10 = TypeStyle(size: 10, weight: .medium, lineHeight: 14, letterSpacing: 0)
  static let regular10 = TypeStyle(size: 10, weight: .light, lineHeight: 14, letterSpacing: 0)

  var font: Font { .system(size: size, weight: weight) }
  /// Extra space between lines so wrapped text sits on the token's line height.
  var lineSpacing: CGFloat { max(0, lineHeight - NSFont.systemFont(ofSize: size, weight: weight.nsWeight).boundingRectForFont.height) }
  /// The tracking to give SwiftUI so letters sit right. Each style sets its letter
  /// spacing as an explicit kern, which turns off the system font's own size-dependent tracking (tighter as
  /// text grows: about -0.2 pt a letter at 32 pt). SwiftUI always applies that tracking, so it is added back.
  @MainActor var tracking: CGFloat { letterSpacing + Self.systemTracking(size: size, weight: weight.nsWeight) }

  @MainActor private static var trackingCache: [String: CGFloat] = [:]
  /// What the system font's automatic tracking takes from each letter at this size and weight, measured once.
  @MainActor static func systemTracking(size: CGFloat, weight: NSFont.Weight) -> CGFloat {
    let key = "\(size)-\(weight.rawValue)"
    if let t = trackingCache[key] { return t }
    let sample = "Here is what Quick Check found:" as NSString
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let t = (sample.size(withAttributes: [.font: font, .kern: 0]).width - sample.size(withAttributes: [.font: font]).width) / CGFloat(sample.length)
    trackingCache[key] = t
    return t
  }
}

extension Font.Weight {
  var nsWeight: NSFont.Weight {
    switch self {
    case .ultraLight: .ultraLight
    case .thin: .thin
    case .light: .light
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    case .heavy: .heavy
    case .black: .black
    default: .regular
    }
  }
}

extension View {
  /// Applies a type-scale token: font, letter spacing and line height.
  @MainActor func typeStyle(_ s: TypeStyle) -> some View {
    font(s.font).tracking(s.tracking).lineSpacing(s.lineSpacing)
  }
}

enum Motion {
  static let spring = Animation.spring(response: 0.4, dampingFraction: 0.7)
  /// The spring, or a short plain fade-speed curve with no bounce when Reduce Motion is on.
  static func spring(reduced: Bool) -> Animation { reduced ? .easeInOut(duration: 0.2) : spring }
  /// Round button press and hover: a fast start that settles softly (0.35 s).
  static let press = Animation.timingCurve(0.25, 0, -0.1, 1, duration: 0.35)
  /// Moving between modules: a quick start and a long gentle landing (0.32 s).
  static let navigate = Animation.timingCurve(0.4, 0.8, 0.3, 1.0, duration: 0.32)
  /// Round button scale while pressed and while the pointer is over it.
  static let pressedScale: CGFloat = 0.94
  static let hoveredScale: CGFloat = 1.06
  /// Switching modules from the rail: 0.3 s, the new screen slides 160 pt with a fade and a blur up to 8.
  static let moduleSwitch = Animation.timingCurve(0.4, 0.8, 0.3, 1.0, duration: 0.3)
  /// A module switch has two phases of equal length, the old screen leaving and the new one arriving.
  static let moduleSwitchPhase: Double = 0.22
  static let moduleDisappear = Animation.timingCurve(0.9, 0, 0.7, 1, duration: 0.22)
  static let moduleAppear = Animation.timingCurve(0.3, 0.05, 0.05, 1, duration: 0.22)
  /// How far the screen travels while it fades in or out.
  static let moduleSlide: CGFloat = 160
  /// How far a start screen's art and copy travel during a module switch.
  static let iconFarOffset: CGFloat = 260
  static let iconNearOffset: CGFloat = 200
  static let moduleBlur: CGFloat = 8
  /// Screens inside a module (intro, scanning, results): the copy fades out over 0.14 s and the next
  /// screen fades in over the following 0.14 s, on the same curves as the module switch.
  static let copyOut = Animation.timingCurve(0.9, 0, 0.7, 1, duration: 0.14)
  static let copyIn = Animation.timingCurve(0.3, 0.05, 0.05, 1, duration: 0.14).delay(0.14)
  static let screenChange = AnyTransition.asymmetric(
    insertion: .opacity.animation(copyIn),
    removal: .opacity.animation(copyOut))
  /// The scan screen making way for results: it leaves upwards into the blur while fading; arriving, the
  /// results are an ordinary screen change.
  static let scanLeave = AnyTransition.asymmetric(
    insertion: .opacity.animation(copyIn),
    removal: .modifier(active: BlurSlide(offset: -moduleSlide), identity: BlurSlide(offset: 0)).animation(moduleDisappear))
  /// Scanning → results: the whole results screen rises out of a blur as one piece, once the scan screen
  /// has faded.
  static let resultsRise = AnyTransition.asymmetric(
    insertion: .modifier(active: BlurSlide(offset: moduleSlide), identity: BlurSlide(offset: 0)).animation(moduleAppear.delay(moduleSwitchPhase)),
    removal: .opacity.animation(copyOut))
  /// Phase changes inside a module: 0.28 s ease-in-out.
  static let phase = Animation.easeInOut(duration: 0.28)
  /// Review panels and the completion panel: a quick spring with a little give.
  static let panel = Animation.spring(response: 0.3, dampingFraction: 0.85)
  /// Card and button hover: SwiftUI's default ease-in-out.
  static let hover = Animation.easeInOut
  static func panel(reduced: Bool) -> Animation { reduced ? .easeInOut(duration: 0.2) : panel }
  /// The sidebar narrowing to symbols when a scan starts, and widening back on the start screen.
  /// The rail's width change: 0.28 s.
  static let railResize = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.28)
  /// One full breath of the emblem while scanning (glow and scale up, then back): 1.9 s.
  static let scanBreath: Double = 1.9
  /// Round button ring while idle: a quarter arc that turns once every 2.4 s after a 0.8 s pause.
  static let ringIdleTurn = Animation.easeInOut(duration: 2.4).repeatForever(autoreverses: false).delay(0.8)
}

// MARK: - Layout values
//
// Sizes below are in points and describe Sweep's default 1200 × 720 window.

/// The window: a standard titled window with a unified toolbar strip above the content.
enum Shell {
  /// The toolbar strip's height: the module title, Start Over and the primary action sit in it.
  static let titleHeight: CGFloat = 52
  /// Content column margins.
  static let margin: CGFloat = 28
  /// The sidebar's width.
  static let sidebarWidth: CGFloat = 244
  /// Corner radius of cards.
  static let cardRadius: CGFloat = 12
}

/// Result cards on the module background.
enum CardMetrics {
  static let radius: CGFloat = 14
  /// Quick Check result rows are this tall (cards do not stretch).
  static let tileRow: CGFloat = 204
  /// Two rows of this height, `gap` apart, fill the body.
  static let careRow: CGFloat = 236
  static let gap: CGFloat = 14
  static let padding: CGFloat = 22
  /// Glass that sits darker than the background: black 24 % under a white 5 % sheen fading to 0 %, a 1 pt
  /// white 14 % hairline, warmed at the top right by the glow of the module the card stands for.
  static let shade = 0.24
  static let sheen = 0.05
  static let stroke = 0.14
  static let glow = 0.32
  /// Result value ("1.9 GB of junk"): 30 pt regular. Caption ("to clean"): 16 pt at 60 %.
  static let value: CGFloat = 22
  static let caption: CGFloat = 13
  /// Category label beside the checkbox: 16 pt regular at 75 %.
  static let label: CGFloat = 16
  /// The card's checkbox: 22 pt, in from the card's top-left corner.
  static let check: CGFloat = 22
  /// Emblem art bleeds off the top-right corner: 80 % of the card height, at most 160 pt.
  static let artScale: CGFloat = 0.80
  static let artMax: CGFloat = 160
  /// "Review" key: 30 pt tall, 8 pt corners, 14 pt semibold.
  static let chipHeight: CGFloat = 30
  static let chipRadius: CGFloat = 8
  static let chipFont: CGFloat = 14
}

/// The light manager sheet: nearly full-bleed beside the rail.
enum ManagerMetrics {
  static let radius: CGFloat = 14
  // The white sheet sits a few points in from the window's top, right and bottom edges.
  static let insetTop: CGFloat = 10
  static let insetTrailing: CGFloat = 10
  static let insetBottom: CGFloat = 10
  /// How far the module screens' frame reaches below the visible window.
  static let screenBelowWindow: CGFloat = 20
  static let header: CGFloat = 56
  static let footer: CGFloat = 64
  // The title, the Back button and the footer summary are all 14 pt.
  static let title: CGFloat = 14
  static let backSize: CGFloat = 14
  static let summary: CGFloat = 14
  /// Primary button: 38 pt tall, 10 pt corners, semibold, magenta gradient.
  static let primaryHeight: CGFloat = 38
  static let primaryRadius: CGFloat = 10
  static let primaryTop = Palette.accent
  static let primaryBottom = Palette.accent
  /// Size pill: 20 pt tall, 6 pt corners, 12 pt bold.
  static let badgeHeight: CGFloat = 20
  static let categoryRow: CGFloat = 62
  static let itemRow: CGFloat = 58
  static let sectionTitle: CGFloat = 16
  static let sectionText: CGFloat = 13.5
  static let leftColumn: CGFloat = 300
}

/// Timings for the larger transitions.
enum MotionMetrics {
  /// Intro → scanning: the emblem glides from the left half to centre while the copy fades out, then the
  /// scanning headline fades in. Ease-out, no overshoot.
  static let heroGlide = Animation.timingCurve(0.1, 0, 0.5, 1, duration: 0.32)
  /// Quick Check: the next tile takes the stage. One critically damped move, no bounce.
  static let careSwap = Animation.spring(response: 0.42, dampingFraction: 1)
  /// Review: the white sheet grows out of the tapped card, its white fading up as it grows.
  static let managerZoom = Animation.timingCurve(0.4, 0.8, 0.3, 1, duration: 0.28)
  /// Dialog scrim fades over 0.22 s.
  static let scrim = Animation.easeOut(duration: 0.22)
}

/// Card copy laid out by AppKit, the way its labels are. SwiftUI `Text` refuses to leave a short last
/// word alone on its line ("…to free / up space."), which would move the line breaks.
struct AppKitText: NSViewRepresentable {
  let text: String
  let style: TypeStyle
  var opacity: Double = 1
  var lineLimit = 0
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var scheme

  func makeNSView(context: Context) -> NSTextField {
    let f = NSTextField(wrappingLabelWithString: "")
    f.isSelectable = false
    f.drawsBackground = false
    f.lineBreakStrategy = []
    f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    f.cell?.truncatesLastVisibleLine = true
    return f
  }

  func updateNSView(_ f: NSTextField, context: Context) {
    f.attributedStringValue = attributed
    f.maximumNumberOfLines = lineLimit
    f.setAccessibilityLabel(text)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView f: NSTextField, context: Context) -> CGSize? {
    let width = proposal.width ?? 10_000
    f.preferredMaxLayoutWidth = width
    let size = f.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)) ?? .zero
    return CGSize(width: width, height: ceil(size.height))
  }

  var attributed: NSAttributedString {
    let p = NSMutableParagraphStyle()
    p.lineSpacing = style.lineSpacing
    p.lineBreakStrategy = []
    p.lineBreakMode = .byWordWrapping
    let color = NSColor(white: scheme == .dark ? 1 : 0.08, alpha: contrast == .increased ? 1 : opacity)
    return NSAttributedString(string: text, attributes: [
      .font: NSFont.systemFont(ofSize: style.size, weight: style.weight.nsWeight), .kern: style.letterSpacing,
      .paragraphStyle: p, .foregroundColor: color,
    ])
  }
}
