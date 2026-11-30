import Foundation

// MARK: Firefox

/// Where Firefox keeps the profile it opens, found through profiles.ini.
extension PrivacyData {
  var firefoxRoot: URL { locations.lib("Application Support/Firefox") }

  /// Reads profiles.ini into sections of key/value pairs.
  static func parseINI(_ text: String) -> [(name: String, values: [String: String])] {
    var out: [(name: String, values: [String: String])] = []
    for raw in text.split(whereSeparator: \.isNewline) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("[") && line.hasSuffix("]") {
        out.append((String(line.dropFirst().dropLast()), [:]))
      } else if let eq = line.firstIndex(of: "="), !out.isEmpty {
        out[out.count - 1].values[String(line[..<eq])] = String(line[line.index(after: eq)...])
      }
    }
    return out
  }

  /// The profile Firefox opens: the install's `Default=`, otherwise the profile marked `Default=1`.
  public func firefoxProfile() -> URL? {
    let root = firefoxRoot
    guard let text = try? String(contentsOf: root.appending(path: "profiles.ini"), encoding: .utf8) else { return nil }
    let sections = Self.parseINI(text)
    func resolve(_ path: String, relative: Bool) -> URL {
      relative ? root.appending(path: path) : URL(fileURLWithPath: path)
    }
    var candidates: [URL] = []
    for s in sections where s.name.hasPrefix("Install") {
      if let d = s.values["Default"], !d.isEmpty { candidates.append(resolve(d, relative: !d.hasPrefix("/"))) }
    }
    for s in sections where s.name.hasPrefix("Profile") && s.values["Default"] == "1" {
      if let p = s.values["Path"] { candidates.append(resolve(p, relative: s.values["IsRelative"] != "0")) }
    }
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Session files: the live one, its backup, and everything in sessionstore-backups.
  func firefoxSessionFiles(_ dir: URL) -> [URL] {
    let fm = FileManager.default
    var files = ["sessionstore.jsonlz4", "sessionstore.bak"].map { dir.appending(path: $0) }.filter { fm.fileExists(atPath: $0.path) }
    files += FileSizer.children(of: dir.appending(path: "sessionstore-backups")).filter { !$0.lastPathComponent.hasPrefix(".") }
    return files
  }

  static func firefoxLoginCount(_ dir: URL) -> Int {
    guard let d = try? Data(contentsOf: dir.appending(path: "logins.json")),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return 0 }
    return (j["logins"] as? [Any])?.count ?? 0
  }

  static let firefoxDownloadAnnos = "SELECT id FROM moz_anno_attributes WHERE name LIKE 'downloads/%'"

  func firefox() -> Report? {
    guard let dir = firefoxProfile() else { return nil }
    ScanProgress.shared.report(dir)
    let places = dir.appending(path: "places.sqlite")
    // Every stored cookie counts, expired ones too.
    let cookies = SQLite.query(dir.appending(path: "cookies.sqlite"), "SELECT host, count(*) FROM moz_cookies GROUP BY host ORDER BY host") ?? []
    // A download is a visit of type 7; older profiles also mark the place with an annotation.
    let downloads = SQLite.count(places, "SELECT count(*) FROM moz_historyvisits WHERE visit_type = 7")
      + SQLite.count(places, """
        SELECT count(*) FROM moz_annos WHERE anno_attribute_id IN (\(Self.firefoxDownloadAnnos))
        AND place_id NOT IN (SELECT place_id FROM moz_historyvisits WHERE visit_type = 7)
        """)
    let groups = [
      Self.single(.firefox, .autofill, SQLite.count(dir.appending(path: "formhistory.sqlite"), "SELECT count(*) FROM moz_formhistory")),
      Self.single(.firefox, .history, SQLite.count(places, "SELECT count(*) FROM moz_historyvisits WHERE visit_type < 7")),
      Self.multi(.firefox, .cookies, cookies.map { (key: $0[0], name: $0[0], count: Int($0[1]) ?? 0) }),
      Self.single(.firefox, .downloads, downloads),
      Self.single(.firefox, .passwords, Self.firefoxLoginCount(dir)),
      Self.single(.firefox, .tabs, firefoxSessionFiles(dir).count),
    ]
    return Report(source: .firefox, groups: groups, note: nil)
  }
}

extension PrivacyCleaner {
  /// Removes Firefox records. `sql` backs the database up first and edits it in one transaction.
  func firefoxRemove(_ byCat: [PrivacyCategory: [PrivacyRef]], data: PrivacyData,
                     sql: (URL, [String], Int) -> Void, trash: ([URL]) -> Void) {
    guard let dir = data.firefoxProfile() else { return }
    let places = dir.appending(path: "places.sqlite")
    // Places nobody refers to any more. Best effort: Firefox's own triggers may need functions only it has.
    func dropOrphans() {
      _ = SQLite.exec(places, ["""
        DELETE FROM moz_places WHERE id NOT IN (SELECT place_id FROM moz_historyvisits)
        AND id NOT IN (SELECT fk FROM moz_bookmarks WHERE fk IS NOT NULL)
        AND id NOT IN (SELECT place_id FROM moz_annos)
        """])
    }
    for (cat, rs) in byCat {
      switch cat {
      case .history:
        sql(places, ["DELETE FROM moz_historyvisits WHERE visit_type < 7"], 1)
        dropOrphans()
      case .downloads:
        sql(places, ["DELETE FROM moz_historyvisits WHERE visit_type = 7",
                     "DELETE FROM moz_annos WHERE anno_attribute_id IN (\(PrivacyData.firefoxDownloadAnnos))"], 1)
        dropOrphans()
      case .autofill: sql(dir.appending(path: "formhistory.sqlite"), ["DELETE FROM moz_formhistory"], 1)
      case .cookies:
        let hosts = rs.compactMap(\.key).map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }
        if !hosts.isEmpty { sql(dir.appending(path: "cookies.sqlite"), ["DELETE FROM moz_cookies WHERE host IN (\(hosts.joined(separator: ",")))"], hosts.count) }
      case .passwords: trash([dir.appending(path: "logins.json")])
      case .tabs: trash(data.firefoxSessionFiles(dir))
      default: break
      }
    }
  }
}
