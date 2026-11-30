import Foundation

/// The Select menu for sets of copies (Duplicates, Similar Images). Every rule but Select All keeps one copy
/// per set and ticks the rest, so a rule never empties a set; Select All ticks every copy and is asked about
/// first. Locked copies are never ticked.
public enum SetSelectionRule: String, CaseIterable, Sendable {
  /// Duplicates: the keeper chain (`DuplicateKeeper`). Similar images: the best-quality picture.
  case smartly = "Smartly"
  case all = "Select All"
  case none = "Deselect All"
  case newest = "Newest"
  case oldest = "Oldest"
  case largest = "Largest"
  case smallest = "Smallest"
  /// Keeps the picture with the best quality score (`ImageQuality`).
  case bestQuality = "Best Quality"

  /// The rules that keep one copy, in menu order.
  public static let keepOne: [SetSelectionRule] = [.newest, .oldest, .largest, .smallest]
}

public struct SetSelector: Sendable {
  public let keeper: DuplicateKeeper
  /// Quality score per picture (higher is better), for Best Quality and for Smartly on similar images.
  public let quality: @Sendable (URL) -> Double?
  /// Similar images (Smartly keeps the best picture) or duplicates (Smartly follows the keeper chain).
  public let similar: Bool

  public init(home: URL, similar: Bool, quality: @escaping @Sendable (URL) -> Double? = { _ in nil }) {
    keeper = DuplicateKeeper(home: home)
    self.similar = similar
    self.quality = quality
  }

  /// The copy a rule keeps in one set (nil for Select All and Deselect All).
  public func keep(_ rule: SetSelectionRule, in items: [ScanItem]) -> URL? {
    let open = items.filter { $0.locked == nil }
    guard !open.isEmpty else { return nil }
    func date(_ i: ScanItem) -> Date { i.modified ?? .distantPast }
    // Ties fall back to the path so the answer never depends on the scan's order.
    func pick(_ better: (ScanItem, ScanItem) -> Bool) -> URL? {
      open.min { a, b in better(a, b) || (!better(b, a) && a.url.path < b.url.path) }?.url
    }
    switch rule {
    case .all, .none: return nil
    case .newest: return pick { date($0) > date($1) }
    case .oldest: return pick { date($0) < date($1) }
    case .largest: return pick { $0.size > $1.size }
    case .smallest: return pick { $0.size < $1.size }
    case .bestQuality: return best(open)
    case .smartly: return similar ? best(open) : keeper.order(open).first?.url
    }
  }

  /// The best picture by quality score; the largest file when no score is known.
  public func best(_ items: [ScanItem]) -> URL? {
    let scored = items.compactMap { i in quality(i.url).map { (i, $0) } }
    if scored.count == items.count, let top = scored.max(by: { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.size < $1.0.size }) { return top.0.url }
    return items.max { $0.size != $1.size ? $0.size < $1.size : $0.url.path > $1.url.path }?.url
  }

  /// What a rule ticks in one set.
  public func ticks(_ rule: SetSelectionRule, in items: [ScanItem]) -> Set<URL> {
    let open = items.filter { $0.locked == nil }.map(\.url)
    switch rule {
    case .all: return Set(open)
    case .none: return []
    default:
      let k = keep(rule, in: items)
      return Set(open.filter { $0 != k })
    }
  }

  /// Applies a rule to `sets`, replacing what was ticked in them.
  public func apply(_ rule: SetSelectionRule, to sets: [[ScanItem]], selected: inout Set<URL>) {
    for s in sets {
      selected.subtract(s.map(\.url))
      selected.formUnion(ticks(rule, in: s))
    }
  }

  /// The Select menu's state word: None, All, the rule that gives exactly this selection, or Manually.
  public func state(of sets: [[ScanItem]], selected: Set<URL>, rules: [SetSelectionRule]) -> String {
    let urls = Set(sets.flatMap { $0.filter { $0.locked == nil }.map(\.url) })
    let on = urls.intersection(selected)
    if on.isEmpty { return "None" }
    if on == urls { return "All" }
    for r in rules where r != .all && r != .none {
      if sets.allSatisfy({ ticks(r, in: $0) == Set($0.map(\.url)).intersection(selected) }) { return r.rawValue }
    }
    return "Manually"
  }

  /// True when ticking `adding` would leave no copy of its set unticked.
  public static func wouldSelectWholeSet(_ items: [ScanItem], selected: Set<URL>, adding: [URL]) -> Bool {
    let open = Set(items.filter { $0.locked == nil }.map(\.url))
    guard open.count > 0 else { return false }
    return open.isSubset(of: selected.union(adding)) && !open.isSubset(of: selected)
  }
}
