import AppKit
import SweepCore
import SwiftUI

// MARK: Landing

/// A module's start and scanning screen as one content-first page: the module's title and a one-line
/// description, then a grid of the checks it runs as cards (icon, name, what it looks at, status), and a
/// summary row. Scanning keeps the same page: the cards report their own progress and the summary row shows
/// the file being read. The one prominent action (Scan / Stop) lives in the toolbar strip.
struct ModuleLanding: View {
  let flow: ModuleFlow
  var model: AppModel? = nil
  @Environment(\.openSettings) private var openSettings

  private var scanning: Bool { flow.phase == .scanning }
  private var module: Module { flow.module }

  struct Check: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let tile: Tile?
  }

  /// The module's checks: Quick Check lists its five areas; the others list their named features.
  var checks: [Check] {
    if module == .quickCheck {
      return flow.tiles.map { Check(id: $0.id, title: $0.title, detail: $0.blurb, symbol: $0.symbol, tile: $0) }
    }
    return module.introFeatures.map { f in
      let t = flow.tiles.first { $0.id == f.tool }
      return Check(id: f.title, title: f.title, detail: t?.blurb ?? Self.fallbackDetail[f.title] ?? "", symbol: t?.symbol ?? f.symbol, tile: t)
    }
  }

  static let fallbackDetail: [String: String] = [
    "Folder Map": "See which folders take the space, as a map you can open.",
    "Files You Could Not See": "Include hidden files and folders Finder leaves out.",
    "Biggest Folders": "Jump straight to the folders worth reviewing first.",
  ]

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        header
        if module == .cloudFiles {
          CloudAccountList(home: flow.locations.home)
          CloudSecureNote()
        } else {
          LandingGrid(checks: checks, module: module, scanning: scanning)
        }
        if module == .clutter, let model {
          HStack(spacing: 10) {
            Text("Folder to scan").font(.system(size: 13)).foregroundStyle(.secondary)
            ClutterTargetMenu(flow: flow, model: model)
            Spacer(minLength: 0)
          }
        }
        if module == .protection { ConfigureScanKey() }
        summary
      }
      .padding(.horizontal, Shell.margin).padding(.top, 8).padding(.bottom, Shell.margin)
      .frame(maxWidth: 1000, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background {
      PrimaryAction(title: scanning ? "Stop" : "Scan", progress: scanning ? flow.scanFraction : nil, spinning: scanning,
                    // Return while scanning asks to stop (the confirmation sheet).
                    returnKey: true, module: module, identifier: scanning ? "flow.stop" : "flow.scan") { scanning ? flow.requestStop() : flow.scan() }
    }
  }

  private var header: some View {
    HStack(alignment: .center, spacing: 14) {
      GlassPebble(symbol: module.symbol, theme: module.theme, size: 48)
      VStack(alignment: .leading, spacing: 3) {
        Text(scanning ? module.scanningTitle : module.introTitle).font(.system(size: 26, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Text(module.tagline).font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  @ViewBuilder private var summary: some View {
    HStack(spacing: 14) {
      if scanning {
        VStack(alignment: .leading, spacing: 6) {
          ProgressView(value: min(max(flow.scanFraction, 0), 1)).progressViewStyle(.linear).tint(module.theme.accent)
          LivePath(prefix: module.scanningSubtitle, alignment: .leading, style: .regular12)
        }
      } else {
        Image(systemName: "clock").foregroundStyle(.secondary).accessibilityHidden(true)
        Text(summaryText).font(.system(size: 13)).foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .background(Palette.well, in: RoundedRectangle(cornerRadius: Shell.cardRadius, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Shell.cardRadius, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
  }

  private var summaryText: String {
    let n = checks.count
    if n == 0 {
      let last = model?.lastScans[module.rawValue]
      return last.map { "Last scan \($0.formatted(.relative(presentation: .named)))" } ?? "Not scanned yet"
    }
    let last = model?.lastScans[module.rawValue]
    let when = last.map { "Last scan \($0.formatted(.relative(presentation: .named)))" } ?? "Not scanned yet"
    return "\(n) \(n == 1 ? "check" : "checks") · \(when)"
  }
}

/// The checks as cards in an adaptive grid.
private struct LandingGrid: View {
  let checks: [ModuleLanding.Check]
  let module: Module
  let scanning: Bool

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 460), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
      ForEach(checks) { c in LandingCard(check: c, module: module, scanning: scanning) }
    }
  }
}

private struct LandingCard: View {
  let check: ModuleLanding.Check
  let module: Module
  let scanning: Bool

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Group {
        if let tile = check.tile { TileIcon(tile: tile, size: 36) { SymbolBadge(symbol: check.symbol, theme: module.theme, size: 36) } }
        else { SymbolBadge(symbol: check.symbol, theme: module.theme, size: 36) }
      }
      .frame(width: 36, height: 36)
      VStack(alignment: .leading, spacing: 4) {
        Text(check.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
        Text(check.detail).font(.system(size: 12)).foregroundStyle(.secondary)
          .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        status.padding(.top, 4)
      }
      Spacer(minLength: 0)
    }
    .padding(14)
    .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
    .careSurface(module)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var status: some View {
    let state = check.tile?.state ?? .idle
    HStack(spacing: 6) {
      switch (scanning, state) {
      case (true, .scanning):
        ProgressView().controlSize(.mini)
        Text("Scanning").foregroundStyle(module.theme.accent)
      case (true, .idle):
        Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
        Text("Waiting").foregroundStyle(.tertiary)
      case (true, .ready), (true, .done):
        Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.good)
        Text("Checked").foregroundStyle(.secondary)
      default:
        Circle().fill(module.theme.accent).frame(width: 6, height: 6)
        Text("Ready").foregroundStyle(.secondary)
      }
    }
    .font(.system(size: 11, weight: .medium))
  }
}

extension Module {
  /// The start screen's title: Cleanup is called "Junk Cleanup" there.
  var introTitle: String { self == .cleanup ? "Junk Cleanup" : title }

  /// The named checks on a module's landing page (title, the Sweep tool whose icon it borrows, fallback symbol).
  var introFeatures: [(art: String, title: String, tool: String, symbol: String)] {
    switch self {
    case .quickCheck: [("quick-scan", "Quick Scan", "care.cleanup", "magnifyingglass"), ("system-tuneup", "System Tune-up", "care.performance", "gearshape.fill"),
                      ("security-check", "Threat Scan", "care.protection", "checkmark.shield.fill")]
    case .cleanup: [("system-junk", "System Junk", "systemJunk", "archivebox.fill"), ("ai-clutter", "AI App Leftovers", "aiClutter", "sparkles"),
                    ("mail-attachments", "Mail Attachments", "mail", "paperclip"), ("trash-bins", "Trash Folders", "trash", "trash.fill")]
    case .protection: [("malware-removal", "Threat Removal", "threats", "shield.lefthalf.filled"), ("privacy-check", "Privacy Scan", "privacy.recents", "hand.raised.fill"),
                       ("apps-permissions", "Application Permissions", "permissions", "video.fill")]
    case .performance: [("maintenance-tasks", "Maintenance Tasks", "maintenance", "wrench.and.screwdriver.fill"), ("login-items", "Login Items", "login", "power"),
                        ("launch-agents", "Background Items", "background", "gearshape.2.fill")]
    case .applications: [("uninstaller", "App Uninstaller", "uninstaller", "xmark.app.fill"), ("updater", "App Updater", "updates", "arrow.down.app.fill"),
                         ("app-leftovers", "File Leftovers", "leftovers", "puzzlepiece.fill")]
    case .clutter: [("large-old-files", "Large Files", "largeOld", "doc.on.doc.fill"), ("duplicates", "Duplicates", "duplicates", "square.on.square.fill"),
                      ("similar-files", "Similar Images", "similar", "photo.on.rectangle.angled"), ("downloads", "Downloads", "downloads", "arrow.down.circle.fill")]
    case .diskMap: [("explore-storage", "Folder Map", "", "circle.hexagongrid.fill"), ("reveal-hidden-files", "Files You Could Not See", "", "eye.fill"),
                      ("review-large-folders", "Biggest Folders", "", "folder.fill")]
    default: []
    }
  }
}

/// Protection's "Configure Scan" key: opens Settings on the Protection tab (scan mode, monitor, sources).
struct ConfigureScanKey: View {
  @Environment(\.openSettings) private var openSettings
  var body: some View {
    ReviewChip(title: "Configure Scan") {
      UserDefaults.standard.set(SettingsTab.protection.rawValue, forKey: SettingsTab.selectionKey)
      openSettings()
      NSApp.activate(ignoringOtherApps: true)
    }
    .accessibilityIdentifier("protection.configure")
  }
}

/// Lays children out left to right, wrapping onto new lines, with each line centred (or flush left).
struct CenteredWrap: Layout {
  var spacing: CGFloat = 8
  var lineSpacing: CGFloat = 8
  var leading = false

  private func lines(_ sizes: [CGSize], width: CGFloat) -> [[Int]] {
    var out: [[Int]] = [[]], used: CGFloat = 0
    for (i, s) in sizes.enumerated() {
      if !out[out.count - 1].isEmpty && used + spacing + s.width > width { out.append([]); used = 0 }
      used += (out[out.count - 1].isEmpty ? 0 : spacing) + s.width
      out[out.count - 1].append(i)
    }
    return out
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let width = proposal.width ?? .infinity
    let rows = lines(sizes, width: width)
    let rowWidths = rows.map { r in r.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(r.count - 1, 0)) }
    let height = rows.map { r in r.map { sizes[$0].height }.max() ?? 0 }.reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
    return CGSize(width: min(rowWidths.max() ?? 0, width), height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    var y = bounds.minY
    for r in lines(sizes, width: bounds.width) {
      let rowWidth = r.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(r.count - 1, 0))
      let rowHeight = r.map { sizes[$0].height }.max() ?? 0
      var x = leading ? bounds.minX : bounds.midX - rowWidth / 2
      for i in r {
        subviews[i].place(at: CGPoint(x: x, y: y + rowHeight / 2), anchor: .leading, proposal: .unspecified)
        x += sizes[i].width + spacing
      }
      y += rowHeight + lineSpacing
    }
  }
}
