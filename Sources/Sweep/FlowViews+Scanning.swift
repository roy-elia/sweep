import AppKit
import SweepCore
import SwiftUI

// MARK: Scanning

/// Kept for a flow that is scanning outside the landing page: the same page, with Stop in the toolbar.
struct ScanningStage: View {
  let flow: ModuleFlow
  var body: some View { ModuleLanding(flow: flow) }
}

/// A short centred status page: the module's small badge, a headline and one line under it (the live path while
/// a scan runs), and the screen's action in the toolbar.
struct CenteredScan<Action: View>: View {
  let module: Module
  /// A stopped scan's headline and line in place of the scanning verb and live path.
  var title: String? = nil
  var subtitle: String? = nil
  @ViewBuilder var action: () -> Action

  var body: some View {
    VStack(spacing: 10) {
      Spacer(minLength: 0)
      GlassPebble(symbol: module.symbol, theme: module.theme, size: 64, energy: title == nil ? 0.6 : 0)
      Text(title ?? module.scanningTitle).font(.system(size: 22, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.6).padding(.top, 6).accessibilityAddTraits(.isHeader)
      if let subtitle {
        Text(subtitle).font(.system(size: 14)).foregroundStyle(.secondary)
      } else {
        LivePath(prefix: module.scanningSubtitle, style: .regular14).padding(.horizontal, 40)
      }
      Spacer(minLength: 0)
      action()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct LivePath: View {
  var prefix = ""
  var alignment: Alignment = .center
  /// Text colour; nil keeps the secondary white.
  var color: Color? = nil
  /// Scanning screens: `regular18` (18 pt Light, 0.5 tracking) — "Looking for duplicates and
  /// potentially unneeded files." measures 447 pt there. Quick Check's cards keep a smaller line.
  var style: TypeStyle = .regular18
  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.15)) { _ in
      // The full path (no `~`), cut in the middle at about 660 pt across.
      let text = Text(ScanProgress.shared.path.isEmpty ? prefix : ScanProgress.shared.path)
        .font(style.font).tracking(style.letterSpacing)
      Group { if let color { text.foregroundStyle(color) } else { text.softWhite(Palette.secondaryText) } }
        .lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: 660, alignment: alignment)
    }
    .accessibilityHidden(true)
  }
}
