import Foundation
import SweepCore

/// The action each group of a combined card runs, filled in when the card scans.
final class GroupActions: @unchecked Sendable {
  private let lock = NSLock()
  private var map: [String: TileAction] = [:]
  subscript(title: String) -> TileAction? { lock.withLock { map[title] } }
  func set(_ m: [String: TileAction]) { lock.withLock { map = m } }
}

extension Tile {
  /// What a group's button does: its own tool's action on a combined card, else the card's.
  func action(for g: ScanGroup) -> TileAction { groupActions?[g.title] ?? action }

  /// True when a ticked item sits in a group that runs `a`.
  func selectsAction(_ a: TileAction) -> Bool {
    groups.contains { action(for: $0) == a && $0.items.contains { selected.contains($0.url) } }
  }
}

/// Quick Check cards made from the module tools, so every group a tool gains shows up here too.
@MainActor
enum QuickCheckCards {
  /// One card that runs several tools' scanners and keeps each group's own action and ticks.
  /// `untick` lists actions whose groups start unticked here.
  static func combined(_ id: String, _ title: String, symbol: String, blurb: String, action: TileAction, metric: Metric = .bytes,
                       empty: String, sources: [Tile], untick: Set<TileAction> = []) -> Tile {
    let parts = sources.map { ($0.scanner, $0.action) }
    let actions = GroupActions()
    let t = Tile(id, title, symbol: symbol, blurb: blurb, action: action, metric: metric, empty: empty) { loc in
      var groups: [ScanGroup] = [], pre: Set<URL> = [], notes: [String] = [], map: [String: TileAction] = [:]
      for (scan, a) in parts {
        let r = scan(loc)
        groups += r.groups
        r.groups.forEach { map[$0.title] = a }
        if !untick.contains(a) { pre.formUnion(r.preselect) }
        if let n = r.note { notes.append(n) }
      }
      actions.set(map)
      return (groups, pre, notes.isEmpty ? nil : notes.joined(separator: " "))
    }
    t.groupActions = actions
    t.iconID = sources.first?.iconID ?? id
    return t
  }

  /// Junk: every System Junk group (the AI groups live in their own tool), Mail attachments and the Trash.
  /// Emptying the Trash is permanent, so its groups are never ticked for you.
  static func junk(_ sources: [Tile]) -> Tile {
    let t = combined("care.cleanup", "Cleanup", symbol: sources[0].symbol, blurb: sources[0].blurb, action: .trash,
                     empty: "No junk", sources: sources, untick: [.emptyTrash])
    t.noun = "junk"
    return t
  }

  /// Maintenance: the Quick Check tasks plus login items and background items.
  static func maintenance(_ sources: [Tile]) -> Tile {
    combined("care.performance", "Performance", symbol: sources[0].symbol, blurb: "Quick fixes, login items and background items.",
             action: .runTasks, metric: .count("item", "items"), empty: "No tasks", sources: sources)
  }

  /// Large files: anything over 50 MB in the scan folder, whatever its age. Nothing is ticked.
  nonisolated static let largeFileMinimum: Int64 = 50 << 20

  static func largeFiles(_ settings: @escaping @Sendable () -> SweepSettings) -> Tile {
    Tile("care.largeFiles", "Large Files", symbol: "doc.on.doc.fill", blurb: "Files above 50 MB that may be old.",
         action: .trash, empty: "Nothing large", icon: "largeOld") { loc in
      let items = LargeOldFinder(minSize: largeFileMinimum).scan(root: settings().scope(loc))
      return (Catalog.group("Large Files", "doc.on.doc", "Over 50 MB. Review before you remove anything.", items), [], nil)
    }
  }
}
