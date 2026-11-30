import AppKit
import SweepCore
import SwiftUI

struct TileCard: View {
  let tile: Tile
  let flow: ModuleFlow
  var tall = false
  /// Shorter minimum for three-column grids (modules with more than five tiles).
  var short = false
  var showsCheckbox = false
  /// While Quick Check scans, finished tiles show only their result.
  var compact = false
  /// Characters of description to keep, when the card is narrower than its kind usually is.
  var descriptionLimit: Int? = nil
  /// Headline and keys only (Protection's privacy cards under the wide one).
  var hidesText = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top) {
        if showsCheckbox && tile.hasQuickAction {
          Toggle(isOn: Binding(get: { tile.included }, set: { tile.included = $0 })) { Text(tile.title).font(.subheadline.weight(.semibold)) }
            .toggleStyle(.checkbox).foregroundStyle(.primary)
        } else if showsCaption {
          Text(tile.title).font(.system(size: 13, weight: .medium)).softWhite(Palette.secondaryText).lineLimit(1)
        } else {
          // With no caption the title shares the icon's line, 20 pt from the card's top.
          titleText
        }
        Spacer()
        // Card art: 40 pt in the top-right corner (the tall Updates card shows the app instead).
        if !previews.isEmpty {
          // Duplicates & Clutter: the files themselves, 50 pt tall, 22 pt apart, in the corner.
          // They hang below the title's line rather than pushing the description down.
          HStack(spacing: 22) { ForEach(previews, id: \.self) { CardPreview(url: $0) } }.padding(.top, -4)
            .frame(height: 24, alignment: .top)
        } else if !appIcons.isEmpty {
          // Live Performance: the apps' own icons, 52 pt on a 59 pt pitch, centred 22 pt below the title's top.
          HStack(spacing: 7) {
            ForEach(appIcons, id: \.self) { u in
              Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().interpolation(.high).frame(width: 52, height: 52)
            }
          }
          .padding(.top, -4).padding(.trailing, -4).frame(height: 24, alignment: .top).accessibilityHidden(true)
        } else if !middleArt.isEmpty {
          EmptyView()
        } else if let icon = cornerAppIcon {
          // AI App Leftovers: the icon of the tool with the most to clean (Terminal's for command-line tools).
          Image(nsImage: icon).resizable().interpolation(.high).frame(width: 52, height: 52)
            .padding(.top, -5).padding(.trailing, -4).frame(height: 24, alignment: .top).accessibilityHidden(true)
        } else if ["trash", "permissions"].contains(tile.id), tile.state == .ready, !tile.isEmpty, Pack.current != nil,
                  tile.id == "trash" || PermissionScanner.micAndCameraApps(tile.groups) > 0 {
          // Trash Folders shows the bin itself (the Trash group's art), "7 Apps Access Your Mic and
          // Camera" the Camera group's grey camera, not the round badge.
          PackArt(key: tile.id == "trash" ? "group.Trash" : "group.Camera", size: 52) { Image(systemName: tile.symbol).font(.system(size: 28)).foregroundStyle(.primary) }
            .frame(width: 52, height: 52).padding(.top, -5).padding(.trailing, -4).frame(height: 24, alignment: .top).accessibilityHidden(true)
        } else if !showsUpdateApp && hangsIcon {
          // Performance and Applications: the art is larger and hangs beside the description.
          TileIcon(tile: tile, size: 52) {
            Image(systemName: tile.symbol).font(.system(size: 28)).foregroundStyle(.primary).accessibilityHidden(true)
          }
          .padding(.top, -5).padding(.trailing, -4).frame(height: 24, alignment: .top)
        } else if !showsUpdateApp {
          TileIcon(tile: tile, size: 40) {
            Image(systemName: tile.symbol).font(.system(size: tall ? 30 : 22)).foregroundStyle(.primary).accessibilityHidden(true)
          }
        }
      }
      // Card title `semibold20` (20 pt Medium, 0.5 tracking) and description `medium16`.
      if showsCaption { titleText }
      if !compact && !subText.isEmpty && !(hidesText && tile.state == .ready && !tile.isEmpty) {
        // Four-across cards (Duplicates & Clutter) are narrow: about 30 characters a line, so three lines.
        AppKitText(text: Self.sentences(subText, fitting: descriptionLimit ?? (tall ? 190 : short ? 80 : 110)),
                   style: short ? .medium14 : .medium16, opacity: Palette.secondaryText, lineLimit: tall ? 4 : short ? 3 : 2)
          .help(subText)
          // Clear of the previews or icons that hang down from the corner.
          .padding(.trailing, !previews.isEmpty ? CGFloat(previews.count) * 72 - 6 : !appIcons.isEmpty ? CGFloat(appIcons.count) * 59 - 10
                   : cornerAppIcon != nil ? 58
                   : hangsIcon && !tall && middleArt.isEmpty && !showsUpdateApp ? 36
                   // "…these devices. Review / the whole list." breaks short of the camera.
                   : tile.id == "permissions" && tile.state == .ready && !tile.isEmpty ? 36 : 0)
          // Performance and Applications: 3 pt more air under the headline.
          .padding(.top, widerText ? 3 : 0)
      }
      Spacer(minLength: 4)
      if !middleArt.isEmpty {
        // Live Performance: the first three tasks' art across the card, the first (100 pt) in the middle between
        // the next two (52 pt), 32 pt apart. Live Cleanup's System Junk card does the same with its groups.
        HStack(spacing: 32) {
          ForEach(Array(middleArt.enumerated()), id: \.offset) { n, art in
            let side: CGFloat = n == 1 ? 100 : 52
            PackArt(key: art.key, size: side) {
              Image(systemName: art.symbol).font(.system(size: side * 0.5)).foregroundStyle(.primary)
            }
            .frame(width: side, height: side)
          }
        }
        .frame(maxWidth: .infinity).accessibilityHidden(true)
        Spacer().frame(height: 43)
      }
      if showsUpdateApp, let app = tile.items.first {
        // The first app to update, its icon 80 pt and centred, 68 pt above the keys.
        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().interpolation(.high)
          .frame(width: 80, height: 80).frame(maxWidth: .infinity).accessibilityHidden(true)
        Spacer().frame(height: 60)
      }
      HStack(spacing: 8) {
        statusBadge
        Spacer()
        if !compact && (tile.state == .ready || isDone) {
          if tile.canUndo { ReviewChip(title: "Undo") { flow.undo(tile) } }
          if tile.note == PrivacyData.needsFullDiskAccess {
            ReviewChip(title: "Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
              .accessibilityIdentifier("tile.\(tile.id).grant")
          }
          if tile.id == "macosUpdate" && !tile.isEmpty {
            ReviewChip(title: "Open System Settings", prominent: true) { NSWorkspace.shared.open(SystemUpdates.settingsURL) }
              .accessibilityIdentifier("tile.\(tile.id).act")
          }
          if !tile.isEmpty && tile.id != "macosUpdate" { ReviewChip(title: "Review") { flow.managerShowsSections = false; flow.managerTile = tile }.accessibilityIdentifier("tile.\(tile.id).review") }
          if tile.hasQuickAction && !isDone { ReviewChip(title: tile.cardActionTitle, prominent: true) { tile.runRecommendedIfNoneTicked(); flow.perform([tile]) }.accessibilityIdentifier("tile.\(tile.id).act") }
          // A browser card keeps Remove when whose synced history it will not tick ("28K Google
          // Chrome Temporary Files Found"); with nothing ticked Sweep's opens the review instead of removing anything.
          else if tile.action == .privacy && !tile.isEmpty && tile.selected.isEmpty && !isDone {
            ReviewChip(title: tile.cardActionTitle, prominent: true) { flow.managerShowsSections = false; flow.managerTile = tile }
              .accessibilityIdentifier("tile.\(tile.id).act")
          }
        }
      }
    }
    // Protection, Performance and Applications: text 22 pt in, keys 20 pt from the corner.
    .padding(.vertical, 20).padding(.leading, flow.module == .protection || widerText ? 22 : 20).padding(.trailing, 20)
    .frame(maxWidth: .infinity, minHeight: tall ? 300 : (short ? 170 : 120), maxHeight: .infinity, alignment: .topLeading)
    .careSurface(flow.module, strength: FluxSurface.moduleOpacity)
    .managerZoomSource(tile.id)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tile.\(tile.id)")
  }

  var isDone: Bool { tile.isDoneState }
  /// Cleanup, Performance, Applications, Duplicates & Clutter: text 22 pt in, 3 pt more air under the headline.
  var widerText: Bool { flow.module != .protection && flow.module != .quickCheck }
  /// Corner art that hangs beside the description instead of pushing it down.
  var hangsIcon: Bool { widerText && tile.state == .ready && !tile.isEmpty }
  /// Login Items: the first three of its apps by name, drawn last first (Raycast,
  /// OneDrive, Clipper for Clipper, OneDrive, Raycast, …). Background Items keeps its category art.
  var appIcons: [URL] {
    guard flow.module == .performance, tile.state == .ready, !tile.isEmpty, tile.id == "login" else { return [] }
    var seen = Set<String>(), apps: [URL] = []
    for i in tile.items { if let u = ModuleReviewView.appURL(i), seen.insert(u.path).inserted { apps.append(u) } }
    let name = { (u: URL) in FileManager.default.displayName(atPath: u.path) }
    return Array(apps.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }.prefix(3).reversed())
  }

  /// Maintenance: its first three tasks, ordered second, first, third so the first stands in the middle.
  var taskArt: [MaintenanceTask] {
    guard tall, tile.id == "maintenance", tile.state == .ready, !tile.isEmpty else { return [] }
    // The first three by name (Release Purgeable Space, Reset DNS Cache, Rebuild Spotlight Index).
    let t = tile.items.compactMap(ModuleReviewView.task)
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.prefix(3)
    return t.count == 3 ? [t[t.startIndex + 1], t[t.startIndex], t[t.startIndex + 2]] : []
  }

  /// Art across the middle of a tall card: Maintenance's tasks, or (Cleanup) System
  /// Junk's three largest groups, the largest in the middle (User Caches between System Caches and System Logs).
  var middleArt: [(key: String, symbol: String)] {
    if !taskArt.isEmpty { return taskArt.map { ("task.\($0.rawValue)", $0.symbol) } }
    guard tall, tile.id == "systemJunk", tile.state == .ready, !tile.isEmpty, Pack.current != nil else { return [] }
    let g = tile.groups.filter { !$0.items.isEmpty }
      .sorted { $0.items.reduce(0) { $0 + $1.size } > $1.items.reduce(0) { $0 + $1.size } }.prefix(3)
    guard g.count == 3 else { return [] }
    let a = Array(g)
    return [a[1], a[0], a[2]].map { ("group.\($0.title)", $0.symbol) }
  }

  /// AI App Leftovers's corner: the icon of the tool with the most to clean; a tool with no app of its own (Claude Code,
  /// Codex) shows Terminal's.
  var cornerAppIcon: NSImage? {
    guard tile.id == "aiClutter", tile.state == .ready, !tile.isEmpty else { return nil }
    var byTool: [String: Int64] = [:]
    for g in tile.groups { for i in g.items { byTool[i.note ?? "", default: 0] += i.size } }
    guard let tool = byTool.max(by: { $0.value < $1.value })?.key, !tool.isEmpty else { return nil }
    let app = ["/Applications/\(tool).app", NSHomeDirectory() + "/Applications/\(tool).app"].first { FileManager.default.fileExists(atPath: $0) }
    return NSWorkspace.shared.icon(forFile: app ?? "/System/Applications/Utilities/Terminal.app")
  }

  var previews: [URL] {
    flow.module == .clutter && tile.state == .ready && !tile.isEmpty ? ClutterFocus.previews(tile) : []
  }
  var showsUpdateApp: Bool { tall && tile.id == "updates" && tile.state == .ready && !tile.isEmpty }

  var showsCaption: Bool {
    (showsCheckbox && tile.hasQuickAction) || !headlineText.localizedCaseInsensitiveContains(tile.title)
  }

  var titleText: some View {
    Text(headlineText.wrapsLikeAppKit).typeStyle(.semibold20).foregroundStyle(.primary).lineLimit(2)
      .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
      .contentTransition(.numericText())
  }

  var headlineText: String {
    // A tool the scan was stopped before.
    if tile.stopped { return "No result" }
    switch tile.state {
    case .idle: return tile.title
    case .scanning: return "Checking…"
    case .working: return "Working…"
    case .failed: return "Some items were skipped"
    default:
      if tile.id == "permissions" && !tile.isEmpty {
        let n = PermissionScanner.micAndCameraApps(tile.groups)
        // "7 Apps Access Your Mic and Camera".
        if n == 0 { return "No apps use your mic or camera" }
      }
      if tile.note == PrivacyData.needsFullDiskAccess { return "Requires Full Disk Access" }
      return tile.headline
    }
  }

  /// Whole sentences of `text` that fit in about `limit` characters (always at least the first), so a card
  /// never stops mid-word. The full text is in the card's tooltip and in the review.
  static func sentences(_ text: String, fitting limit: Int) -> String {
    guard text.count > limit else { return text }
    // Notes that list places ("iCloud Drive: … · Google Drive: …") break at the dots, not at sentences.
    let parts = text.components(separatedBy: " · ")
    if parts.count > 1 {
      var kept = [parts[0]]
      for p in parts.dropFirst() where (kept + [p]).joined(separator: " · ").count <= limit { kept.append(p) }
      return kept.joined(separator: " · ")
    }
    var out = ""
    text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sub, _, _, stop in
      guard let t = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return }
      if out.isEmpty || out.count + 1 + t.count <= limit { out += (out.isEmpty ? "" : " ") + t } else { stop = true }
    }
    return out
  }

  var subText: String {
    if case .failed(let e) = tile.state { return e }
    if tile.stopped { return "\(tile.title) was stopped before it finished." }
    if let n = tile.note { return n }
    if tile.id == "permissions" && !tile.isEmpty && PermissionScanner.micAndCameraApps(tile.groups) == 0 {
      return "Check which apps can turn on your camera and microphone, and turn off the ones that should not."
    }
    if isDone {
      switch tile.action {
      case .runTasks: return PerformanceCopy.doneDescription(.runTasks)
      case .removeLoginItems: return PerformanceCopy.doneDescription(.loginItems)
      case .removeBackgroundItems: return PerformanceCopy.doneDescription(.backgroundItems)
      default: return "Removed files are in the Trash."
      }
    }
    return tile.blurb
  }

  @ViewBuilder var statusBadge: some View {
    if isDone { Label("Done", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(.primary) }
    else if tile.state == .scanning || tile.state == .working { TileSpinner() }
  }
}

extension Tile {
  var isDoneState: Bool { if case .done = state { return true }; return false }
}

/// One file on a Duplicates & Clutter card: its picture in a 2 pt white frame, or its faded type icon when it has none.
struct CardPreview: View {
  let url: URL
  @State private var image: NSImage?
  @Environment(\.displayScale) private var scale

  var body: some View {
    Group {
      if let image {
        // The 2 pt white frame hugs the picture (a portrait shot is 37 × 50 pt).
        let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
        Image(nsImage: image).resizable().interpolation(.high)
          .frame(width: aspect >= 1 ? 46 : 46 * aspect, height: aspect >= 1 ? 46 / aspect : 46)
          .padding(2).background(Color.white)
      } else {
        // The type icon is drawn 36 pt, so its page is about 25 × 36.
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit().frame(width: 36, height: 36).opacity(0.5)
      }
    }
    .frame(height: 50)
    .accessibilityHidden(true)
    .task(id: url) {
      guard FileKind.of(url) == .image || PhotoAsset.identifier(url) != nil else { return }
      image = await ClutterThumbLoader.shared.load(url, size: 100, scale: scale)
    }
  }
}

extension String {
  /// SwiftUI text avoids leaving one word alone on the last line, pushing a second word down with it; the
  /// AppKit labels don't ("2 Application Updates / Available"). An invisible last word turns that off.
  var wrapsLikeAppKit: String { isEmpty ? self : self + " \u{200B}" }
}
