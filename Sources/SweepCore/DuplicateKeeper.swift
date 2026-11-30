import Foundation

/// Picks which copy of a duplicate set stays. The copies are ranked by a chain of rules; each rule
/// only matters when every rule before it sees the two copies as equal. A copy that ranks earlier
/// is a better candidate to remove:
///   1. it sits in the Downloads folder,
///   2. its name carries a higher copy number (" 2", "(1)", " copy"),
///   3. it is not in the Photos library,
///   4. it was modified earlier,
///   5. its path is deeper,
///   6. its file name is shorter,
///   7. its path sorts first.
/// The copy that ranks last is kept.
public struct DuplicateKeeper: Sendable {
  public let downloads: String

  public init(home: URL) { downloads = home.appending(path: "Downloads").standardizedFileURL.path }

  /// The set reordered with the copy to keep first; the others follow, most removable first.
  public func order(_ items: [ScanItem]) -> [ScanItem] {
    let ranked = items.sorted { removeBefore($0, $1) }
    guard let keep = ranked.last else { return items }
    return [keep] + ranked.dropLast()
  }

  /// True when `a` should be removed before `b`.
  public func removeBefore(_ a: ScanItem, _ b: ScanItem) -> Bool {
    let da = inDownloads(a), db = inDownloads(b)
    if da != db { return da }
    let ca = Self.copyNumber(a.name), cb = Self.copyNumber(b.name)
    if ca != cb { return ca > cb }
    let pa = Self.inPhotos(a), pb = Self.inPhotos(b)
    if pa != pb { return !pa }
    let ma = a.modified ?? .distantPast, mb = b.modified ?? .distantPast
    if ma != mb { return ma < mb }
    let ka = a.url.standardizedFileURL.pathComponents.count, kb = b.url.standardizedFileURL.pathComponents.count
    if ka != kb { return ka > kb }
    if a.name.count != b.name.count { return a.name.count < b.name.count }
    return a.url.path < b.url.path
  }

  func inDownloads(_ i: ScanItem) -> Bool {
    let p = i.url.standardizedFileURL.path
    return i.url.isFileURL && (p == downloads || p.hasPrefix(downloads + "/"))
  }

  static func inPhotos(_ i: ScanItem) -> Bool {
    i.url.scheme == "sweep-photo" || i.url.path.lowercased().contains(".photoslibrary/")
  }

  // " copy", " copy 3", "-copy", " (2)", "(2)", " 2" at the end of the name (before the extension).
  static let copyMark = try! NSRegularExpression(pattern: #"(?:[ _-]copy(?: (\d{1,4}))?|\s?\((\d{1,4})\)| (\d{1,3}))$"#, options: [.caseInsensitive])

  /// The copy number a name carries: 0 for none, 1 for a plain " copy".
  public static func copyNumber(_ fileName: String) -> Int {
    let stem = (fileName as NSString).deletingPathExtension
    guard let m = copyMark.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)) else { return 0 }
    for k in 1...3 {
      if let r = Range(m.range(at: k), in: stem) { return Int(stem[r]) ?? 1 }
    }
    return 1
  }
}
