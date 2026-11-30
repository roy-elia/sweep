import Foundation
import SQLite3

// MARK: Downloads

/// One-time-use downloads: only files a browser or Slack recorded in its own download
/// history that still exist. Grouped by app. Unfinished Safari downloads (their `.download` folder) are
/// selected when Safari is closed, finished ones never; Slack downloads after 30 days; Chrome never.
public struct DownloadsScanner: Sendable {
  public enum Source: String, CaseIterable, Sendable {
    case chrome = "Google Chrome", safari = "Safari", slack = "Slack"
    var symbol: String { self == .safari ? "safari" : self == .slack ? "bubble.left.and.bubble.right" : "globe" }
  }
  public struct Record: Sendable { public let url: URL; public let source: Source; public let date: Date?; public let complete: Bool }

  public let home: URL
  public init(home: URL) { self.home = home }

  public func scan(now: Date = Date(), safariRunning: Bool = false) -> (groups: [ScanGroup], preselect: Set<URL>) {
    var seen = Set<String>()
    var pre = Set<URL>()
    var bySource: [Source: [ScanItem]] = [:]
    for r in records() where seen.insert(r.url.standardizedFileURL.path).inserted {
      guard FileManager.default.fileExists(atPath: r.url.path) else { continue }
      ScanProgress.shared.report(r.url)
      let size = FileSizer.size(of: r.url)
      guard size > 0 else { continue }
      let d = FileSizer.dates(r.url)
      bySource[r.source, default: []].append(ScanItem(url: r.url, size: size, category: FileKind.of(r.url).rawValue, modified: r.date ?? d.modified, accessed: d.accessed))
      switch r.source {
      case .chrome: break
      case .safari: if !r.complete && !safariRunning { pre.insert(r.url) }
      case .slack: if let date = r.date, now.timeIntervalSince(date) > 30 * 86400 { pre.insert(r.url) }
      }
    }
    let groups = Source.allCases.compactMap { src -> ScanGroup? in
      guard let items = bySource[src], !items.isEmpty else { return nil }
      return ScanGroup(title: "\(src.rawValue) Downloads", symbol: src.symbol, detail: "Downloaded with \(src.rawValue).", items: items.sorted { $0.size > $1.size })
    }
    return (groups, pre)
  }

  public func records() -> [Record] { chrome() + safari() + slack() }

  // Chrome: the downloads table of each profile's History database (copied first: Chrome keeps it locked).
  func chrome() -> [Record] {
    let base = home.appending(path: "Library/Application Support/Google/Chrome")
    var profiles = ["Default"]
    if let d = try? Data(contentsOf: base.appending(path: "Local State")),
       let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let cache = (j["profile"] as? [String: Any])?["info_cache"] as? [String: Any] { profiles += cache.keys.sorted() }
    var out: [Record] = []
    for p in Array(Set(profiles)).sorted() {
      let db = base.appending(path: p).appending(path: "History")
      guard FileManager.default.fileExists(atPath: db.path) else { continue }
      let tmp = FileManager.default.temporaryDirectory.appending(path: "sweep-history-\(UUID().uuidString)")
      guard (try? FileManager.default.copyItem(at: db, to: tmp)) != nil else { continue }
      defer { try? FileManager.default.removeItem(at: tmp) }
      var h: OpaquePointer?
      guard sqlite3_open_v2(tmp.path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(h); continue }
      defer { sqlite3_close(h) }
      var st: OpaquePointer?
      guard sqlite3_prepare_v2(h, "SELECT target_path, end_time, state FROM downloads", -1, &st, nil) == SQLITE_OK else { continue }
      defer { sqlite3_finalize(st) }
      while sqlite3_step(st) == SQLITE_ROW {
        guard let c = sqlite3_column_text(st, 0) else { continue }
        let path = String(cString: c)
        guard !path.isEmpty else { continue }
        let micros = sqlite3_column_int64(st, 1)  // since 1601-01-01
        let date = micros > 0 ? Date(timeIntervalSince1970: Double(micros) / 1_000_000 - 11_644_473_600) : nil
        out.append(Record(url: URL(fileURLWithPath: path), source: .chrome, date: date, complete: sqlite3_column_int(st, 2) == 1))
      }
    }
    return out
  }

  // Safari: Downloads.plist.
  func safari() -> [Record] {
    guard let d = try? Data(contentsOf: home.appending(path: "Library/Safari/Downloads.plist")),
          let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
          let list = p["DownloadHistory"] as? [[String: Any]] else { return [] }
    return list.compactMap { e in
      guard let path = e["DownloadEntryPath"] as? String, !path.isEmpty else { return nil }
      let finished = e["DownloadEntryDateFinishedKey"] as? Date
      let got = (e["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value, total = (e["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value
      let complete = got.flatMap { g in total.map { g == $0 } } ?? (finished != nil)
      var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
      // An unfinished download lives in a "<name>.download" folder: that folder is the item.
      if !complete, url.pathExtension != "download", url.deletingLastPathComponent().pathExtension == "download" { url = url.deletingLastPathComponent() }
      return Record(url: url, source: .safari, date: finished ?? e["DownloadEntryDateAddedKey"] as? Date, complete: complete)
    }
  }

  // Slack: the "downloads" part of root-state.json (App Store or direct build).
  func slack() -> [Record] {
    let files = ["Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack/storage/root-state.json",
                 "Library/Application Support/Slack/storage/root-state.json"].map { home.appending(path: $0) }
    var out: [Record] = []
    func walk(_ o: Any) {
      if let d = o as? [String: Any] {
        if let path = d["path"] as? String, path.hasPrefix("/") {
          let ms = (d["endTime"] as? Double) ?? (d["startTime"] as? Double)
          out.append(Record(url: URL(fileURLWithPath: path), source: .slack, date: ms.map { Date(timeIntervalSince1970: $0 / 1000) },
                            complete: (d["downloadState"] as? String).map { $0 == "completed" } ?? true))
        } else { d.values.forEach(walk) }
      } else if let a = o as? [Any] { a.forEach(walk) }
    }
    for f in files {
      guard let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let dl = j["downloads"] else { continue }
      walk(dl)
    }
    return out
  }
}

// MARK: Time Machine local snapshots

public enum LocalSnapshots {
  /// Parses `tmutil listlocalsnapshots /` output into snapshot dates ("2026-11-03-101500").
  public static func parse(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).compactMap { line in
      let s = String(line)
      guard let r = s.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression), s.contains("com.apple.TimeMachine") else { return nil }
      return String(s[r])
    }
  }

  /// Human date for a snapshot id.
  public static func date(_ id: String) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd-HHmmss"
    return f.date(from: id)
  }
}

// MARK: Cleanup log

/// What Sweep removed, one JSON line per action, for View Log and the activity page.
public struct LogEntry: Codable, Hashable, Sendable {
  public let date: Date
  public let module: String
  public let tool: String
  public let bytes: Int64
  public let items: [String]
  public init(date: Date = Date(), module: String, tool: String, bytes: Int64, items: [String]) {
    self.date = date; self.module = module; self.tool = tool; self.bytes = bytes; self.items = items
  }
}

public struct CleanupLog: Sendable {
  public let file: URL
  public init(file: URL) { self.file = file }

  public static var standard: CleanupLog {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Sweep")
    return CleanupLog(file: dir.appending(path: "cleanup-log.jsonl"))
  }

  public func append(_ e: LogEntry) {
    let enc = JSONEncoder()
    enc.dateEncodingStrategy = .iso8601
    guard var line = try? enc.encode(e) else { return }
    line.append(0x0A)
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let h = try? FileHandle(forWritingTo: file) {
      defer { try? h.close() }
      _ = try? h.seekToEnd()
      try? h.write(contentsOf: line)
    } else {
      try? line.write(to: file)
    }
  }

  public func entries(module: String? = nil) -> [LogEntry] {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .iso8601
    return text.split(whereSeparator: \.isNewline).compactMap { try? dec.decode(LogEntry.self, from: Data($0.utf8)) }
      .filter { module == nil || $0.module == module }
      .sorted { $0.date > $1.date }
  }

  /// Bytes freed per tool, for the activity page.
  public func totals() -> [(tool: String, bytes: Int64)] {
    Dictionary(grouping: entries(), by: \.tool).map { ($0.key, $0.value.reduce(0) { $0 + $1.bytes }) }.sorted { $0.1 > $1.1 }
  }
}

// MARK: Volumes

public enum Volumes {
  /// Mounted, browsable volumes (the startup disk first).
  public static func mounted() -> [URL] {
    let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey]
    return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
      .filter { (try? $0.resourceValues(forKeys: [.volumeIsBrowsableKey]))?.volumeIsBrowsable ?? true }
  }
}
