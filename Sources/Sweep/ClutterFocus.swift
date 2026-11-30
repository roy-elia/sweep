import Foundation
import SweepCore

/// Which part of Duplicates & Clutter's results the cards speak of, and the files they preview.
@MainActor enum ClutterFocus {
  struct Focus { var place: String; var sets: [ScanGroup]; var count: Int; var bytes: Int64 }

  /// Space the extra copies of each set take: everything but its largest member.
  static func spare(_ sets: [ScanGroup]) -> Int64 {
    sets.reduce(0) { $0 + $1.items.reduce(0) { $0 + $1.size } - ($1.items.map(\.size).max() ?? 0) }
  }

  static func duplicates(_ t: Tile) -> Focus? {
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    for (folder, place) in [("Desktop", "on Desktop"), ("Documents", "in Documents")] {
      let root = home + "/" + folder + "/"
      let inside = { (i: ScanItem) in i.url.standardizedFileURL.path.hasPrefix(root) }
      let sets = t.groups.filter { $0.items.contains(where: inside) }
      // Checked on the same Mac: 436 files and 161 MB are every copy in the
      // sets that have one on the Desktop, wherever the other copies are.
      if !sets.isEmpty { return Focus(place: place, sets: sets, count: sets.reduce(0) { $0 + $1.items.count }, bytes: sets.reduce(0) { $0 + $1.items.reduce(0) { $0 + $1.size } }) }
    }
    return nil
  }

  static func photosSimilars(_ t: Tile) -> Focus? {
    let sets = t.groups.filter { $0.items.contains { PhotoAsset.identifier($0.url) != nil } }
    return sets.isEmpty ? nil : Focus(place: "Photos", sets: sets, count: sets.reduce(0) { $0 + $1.items.count }, bytes: spare(sets))
  }

  /// Sets with a picture that appeared on this Mac in the past 30 days (`MostRecentSimilarsRule`).
  static func recentSimilars(_ t: Tile, now: Date = Date()) -> Focus? {
    let since = now.addingTimeInterval(-30 * 86_400)
    let fresh = { (i: ScanItem) -> Bool in
      let v = try? i.url.resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey])
      return [v?.addedToDirectoryDate, v?.creationDate, i.modified].compactMap { $0 }.contains { $0 >= since }
    }
    let sets = t.groups.filter { $0.items.contains(where: fresh) }
    return sets.isEmpty ? nil : Focus(place: "", sets: sets, count: sets.reduce(0) { $0 + $1.items.count }, bytes: spare(sets))
  }

  /// The files the card previews in its corner: the three largest duplicate sets with the largest on the
  /// right (for example one audio file, then two bigger images), or the largest set of similars.
  static func previews(_ t: Tile) -> [URL] {
    func largest(_ sets: [ScanGroup], _ k: Int) -> [URL] {
      sets.sorted { $0.items.reduce(0) { $0 + $1.size } > $1.items.reduce(0) { $0 + $1.size } }.prefix(k).compactMap { $0.items.first?.url }
    }
    switch t.id {
    case "duplicates": return largest(duplicates(t)?.sets ?? t.groups, 3).reversed()
    case "similar": return largest(photosSimilars(t)?.sets ?? recentSimilars(t)?.sets ?? t.groups, 1)
    default: return []
    }
  }
}
