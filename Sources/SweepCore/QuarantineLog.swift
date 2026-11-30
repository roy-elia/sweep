import Foundation

/// The record macOS keeps of every file downloaded from the internet (the "downloads log"):
/// rows of LSQuarantineEvent in ~/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2.
/// It is listed with the user logs as "com.apple.LaunchServices" and clears the rows; the
/// database file itself stays, as Launch Services keeps writing to it.
public enum QuarantineLog {
  public static let scheme = "sweep-quarantine"
  static let file = "Preferences/com.apple.LaunchServices.QuarantineEventsV2"

  /// One row for the log when it holds any events; its size is the database file's.
  static func item(locations: Locations) -> ScanItem? {
    let db = locations.lib(file)
    guard FileManager.default.fileExists(atPath: db.path) else { return nil }
    let rows = SQLite.count(db, "SELECT COUNT(*) FROM LSQuarantineEvent")
    guard rows > 0 else { return nil }
    let size = ["", "-wal"].reduce(Int64(0)) { $0 + FileSizer.size(of: URL(fileURLWithPath: db.path + $1)) }
    var c = URLComponents()
    c.scheme = scheme
    c.path = db.path
    let d = FileSizer.dates(db)
    return ScanItem(url: c.url!, size: max(size, 1), category: "User Logs", modified: d.modified, accessed: d.accessed,
                    note: "com.apple.LaunchServices", count: rows)
  }

  /// Clears the events of each ticked log row. Returns the bytes freed and error lines.
  static func clear(_ items: [ScanItem]) -> (freed: Int64, errors: [String]) {
    var freed: Int64 = 0, errors: [String] = []
    for i in items where i.url.scheme == scheme {
      let db = URL(fileURLWithPath: i.url.path)
      let before = FileSizer.size(of: db)
      if let e = SQLite.exec(db, ["DELETE FROM LSQuarantineEvent"]) {
        errors.append("Downloads log: \(e)")
        continue
      }
      SQLite.vacuum(db)
      // A fresh URL: the first one keeps the size it read before.
      freed += max(0, before - FileSizer.size(of: URL(fileURLWithPath: db.path)))
    }
    return (freed, errors)
  }
}
