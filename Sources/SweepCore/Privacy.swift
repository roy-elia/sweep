import AppKit
import CoreWLAN
import Foundation
import SQLite3

// MARK: What the privacy scan looks at

/// One place that keeps traces of what you did: a browser, the Recent Items lists, saved Wi-Fi networks.
public enum PrivacySource: String, CaseIterable, Sendable {
  case chrome, edge, brave, arc, firefox, safari, recents, wifi

  public var title: String {
    switch self {
    case .chrome: "Google Chrome"
    case .edge: "Microsoft Edge"
    case .brave: "Brave"
    case .arc: "Arc"
    case .firefox: "Firefox"
    case .safari: "Safari"
    case .recents: "Recent Items"
    case .wifi: "Wi-Fi Networks"
    }
  }

  public var symbol: String {
    switch self {
    case .safari: "safari"
    case .recents: "list.bullet.rectangle.portrait"
    case .wifi: "wifi"
    default: "globe"
    }
  }

  /// The app that must be closed before its data is changed.
  public var bundleID: String? {
    switch self {
    case .chrome: "com.google.Chrome"
    case .edge: "com.microsoft.edgemac"
    case .brave: "com.brave.Browser"
    case .arc: "company.thebrowser.Browser"
    case .firefox: "org.mozilla.firefox"
    case .safari: "com.apple.Safari"
    case .recents, .wifi: nil
    }
  }

  public var blurb: String {
    switch self {
    case .recents: "Shortcuts to the apps, documents and servers you opened recently, as listed in the Apple menu."
    case .wifi: "Networks your Mac joins on its own. Open networks are the risky ones: anyone can create one with the same name."
    default: "Data \(title) keeps on this Mac after you browse."
    }
  }

  /// Chromium browsers: their folder under Application Support.
  var chromiumRoot: String? {
    switch self {
    case .chrome: "Google/Chrome"
    case .edge: "Microsoft Edge"
    case .brave: "BraveSoftware/Brave-Browser"
    case .arc: "Arc/User Data"
    default: nil
    }
  }
}

public enum PrivacyCategory: String, CaseIterable, Sendable {
  case autofill, history, cookies, downloads, passwords, searches, tabs, localStorage
  case recentServers, recentApps, recentDocs, openNetworks, secureNetworks

  public var title: String {
    switch self {
    case .autofill: "Autofill Values"
    case .history: "Browsing History"
    case .cookies: "Cookies"
    case .downloads: "Downloads History"
    case .passwords: "Saved Passwords"
    case .searches: "Search Queries"
    case .tabs: "Tabs From Before"
    case .localStorage: "Website Storage"
    case .recentServers: "Recent Servers"
    case .recentApps: "Recent Applications"
    case .recentDocs: "Recent Documents"
    case .openNetworks: "Open Networks"
    case .secureNetworks: "Secure Networks"
    }
  }

  public var symbol: String {
    switch self {
    case .autofill: "character.cursor.ibeam"
    case .history: "clock.arrow.circlepath"
    case .cookies: "birthday.cake"
    case .downloads: "arrow.down.circle"
    case .passwords: "key"
    case .searches: "magnifyingglass"
    case .tabs: "macwindow.on.rectangle"
    case .localStorage: "internaldrive"
    case .recentServers: "server.rack"
    case .recentApps: "app.badge"
    case .recentDocs: "doc"
    case .openNetworks: "wifi.exclamationmark"
    case .secureNetworks: "lock.shield"
    }
  }

  public var detail: String {
    switch self {
    case .autofill: "Text the browser offers to fill in forms: names, addresses, search boxes."
    case .history: "Every page you visited and when."
    case .cookies: "Small files websites use to recognise you. Removing them signs you out."
    case .downloads: "The list of files you downloaded. The files themselves stay."
    case .passwords: "Passwords saved in the browser. Keep a copy elsewhere first."
    case .searches: "What you typed into search engines from the address bar."
    case .tabs: "Tabs the browser reopens from your last session."
    case .localStorage: "Data sites keep on your Mac to work offline or remember settings."
    case .recentServers: "Servers you connected to from Finder."
    case .recentApps: "Apps in the Apple menu's Recent Items."
    case .recentDocs: "Documents in the Apple menu's Recent Items."
    case .openNetworks: "Networks without a password. Your Mac joins any network with the same name."
    case .secureNetworks: "Password-protected networks your Mac remembers."
    }
  }
}

/// Address of one privacy record: sweep-privacy://<source>/<category>[/<key>].
public struct PrivacyRef: Hashable, Sendable {
  public static let scheme = "sweep-privacy"
  public let source: PrivacySource
  public let category: PrivacyCategory
  public let key: String?

  public init(_ source: PrivacySource, _ category: PrivacyCategory, _ key: String? = nil) {
    self.source = source; self.category = category; self.key = key
  }

  public init?(url: URL) {
    guard url.scheme == Self.scheme, let s = url.host().flatMap(PrivacySource.init(rawValue:)) else { return nil }
    let parts = url.path(percentEncoded: false).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
    guard let c = parts.first.flatMap(PrivacyCategory.init(rawValue:)) else { return nil }
    self.init(s, c, parts.count > 1 ? parts[1] : nil)
  }

  public var url: URL {
    var c = URLComponents()
    c.scheme = Self.scheme
    c.host = source.rawValue
    c.path = "/" + category.rawValue + (key.map { "/" + $0 } ?? "")
    return c.url!
  }
}

// MARK: Scanning

/// Reads browsers, Recent Items and saved Wi-Fi networks and counts what each keeps, record by record.
public struct PrivacyData: Sendable {
  public let locations: Locations
  /// Saved Wi-Fi networks (name, is open). Injected by tests; nil skips Wi-Fi.
  let wifi: (@Sendable () -> [(String, Bool)])?

  public init(locations: Locations, wifi: (@Sendable () -> [(String, Bool)])? = nil) {
    self.locations = locations
    // Wi-Fi is machine-wide, so only a real scan (one that also looks at /Library) reads it.
    self.wifi = wifi ?? (locations.systemLibrary == nil ? nil : { PrivacyData.savedNetworks() })
  }

  public struct Report: Sendable {
    public let source: PrivacySource
    public let groups: [ScanGroup]
    /// Why the source could not be read (permissions), if so.
    public let note: String?
    public var records: Int { groups.reduce(0) { $0 + $1.records } }
  }

  public static let nothing = "Nothing to remove."

  public func scan(_ source: PrivacySource) -> Report? {
    switch source {
    case .chrome, .edge, .brave, .arc: chromium(source)
    case .firefox: firefox()
    case .safari: safari()
    case .recents: recents()
    case .wifi: wifiReport()
    }
  }

  // Helpers that build items.
  static func single(_ s: PrivacySource, _ c: PrivacyCategory, _ n: Int, locked: String? = nil) -> ScanGroup {
    let item = ScanItem(url: PrivacyRef(s, c).url, size: 0, category: c.title, note: c.title, count: n,
                        locked: n == 0 ? nothing : locked)
    return ScanGroup(title: c.title, symbol: c.symbol, detail: c.detail, items: [item])
  }

  static func multi(_ s: PrivacySource, _ c: PrivacyCategory, _ entries: [(key: String, name: String, count: Int)], locked: String? = nil) -> ScanGroup {
    guard !entries.isEmpty else { return single(s, c, 0) }
    let items = entries.map { e in
      ScanItem(url: PrivacyRef(s, c, e.key).url, size: 0, category: c.title, note: e.name, count: e.count, locked: locked)
    }
    return ScanGroup(title: c.title, symbol: c.symbol, detail: c.detail, items: items)
  }

  // MARK: Chromium browsers

  public struct ChromiumProfile: Sendable { public let dir: URL; public let name: String; public let signedIn: Bool; public let sync: ChromiumSync }

  /// The profile the browser used last (the one it opens), and whether it is signed in to sync.
  public func chromiumProfile(_ s: PrivacySource) -> ChromiumProfile? {
    guard let root = s.chromiumRoot else { return nil }
    let base = locations.lib("Application Support").appending(path: root)
    var name = "Default", signed = false
    if let d = try? Data(contentsOf: base.appending(path: "Local State")),
       let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let p = j["profile"] as? [String: Any] {
      if let last = p["last_used"] as? String, FileManager.default.fileExists(atPath: base.appending(path: last).path) { name = last }
      if let info = (p["info_cache"] as? [String: Any])?[name] as? [String: Any], let user = info["user_name"] as? String { signed = !user.isEmpty }
    }
    let dir = base.appending(path: name)
    guard ["History", "Cookies"].contains(where: { FileManager.default.fileExists(atPath: dir.appending(path: $0).path) }) else { return nil }
    // Preferences says whether sync is really on; without it, fall back to "signed in" from Local State.
    let sync = ChromiumSync.read(profile: dir) ?? .assumed(signedIn: signed)
    return ChromiumProfile(dir: dir, name: name, signedIn: sync.enabled, sync: sync)
  }

  static func syncLock(_ s: PrivacySource) -> String {
    "\(s.title) is syncing this kind of data to your account, so it would come straight back. Turn off sync in \(s.title) to remove it."
  }

  func chromium(_ s: PrivacySource) -> Report? {
    guard let p = chromiumProfile(s) else { return nil }
    ScanProgress.shared.report(p.dir)
    func lock(_ c: PrivacyCategory) -> String? { p.sync.syncs(c) ? Self.syncLock(s) : nil }
    let history = p.dir.appending(path: "History")
    // Every stored cookie counts, expired ones too (they are removed with their site).
    let cookies = SQLite.query(p.dir.appending(path: "Cookies"),
                               "SELECT host_key, count(*) FROM cookies GROUP BY host_key ORDER BY host_key") ?? []
    let sessions = FileSizer.children(of: p.dir.appending(path: "Sessions")).filter { $0.lastPathComponent.hasPrefix("Session_") }.count
    let groups = [
      Self.single(s, .autofill, SQLite.count(p.dir.appending(path: "Web Data"), "SELECT count(*) FROM autofill"), locked: lock(.autofill)),
      Self.single(s, .history, SQLite.count(history, "SELECT count(*) FROM visits"), locked: lock(.history)),
      Self.multi(s, .cookies, cookies.map { (key: $0[0], name: $0[0], count: Int($0[1]) ?? 0) }),
      Self.single(s, .downloads, SQLite.count(history, "SELECT count(*) FROM downloads"), locked: lock(.downloads)),
      Self.single(s, .passwords, SQLite.count(p.dir.appending(path: "Login Data"), "SELECT count(*) FROM logins"), locked: lock(.passwords)),
      Self.single(s, .searches, SQLite.count(history, "SELECT count(*) FROM keyword_search_terms"), locked: lock(.searches)),
      Self.single(s, .tabs, sessions, locked: lock(.tabs)),
    ]
    return Report(source: s, groups: groups, note: nil)
  }

  // MARK: Safari

  var safariDir: URL { locations.lib("Safari") }
  var safariCookies: URL {
    let container = locations.lib("Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies")
    return FileManager.default.fileExists(atPath: container.path) ? container : locations.lib("Cookies/Cookies.binarycookies")
  }

  public static let needsFullDiskAccess = "Without Full Disk Access Sweep can't read this. Allow it under System Settings > Privacy & Security > Full Disk Access."

  func safari() -> Report? {
    let fm = FileManager.default
    guard fm.fileExists(atPath: safariDir.path) else { return nil }
    ScanProgress.shared.report(safariDir)
    // macOS protects ~/Library/Safari: listing it fails without Full Disk Access.
    guard (try? fm.contentsOfDirectory(atPath: safariDir.path)) != nil else {
      return Report(source: .safari, groups: [], note: Self.needsFullDiskAccess)
    }
    let downloads = (try? Data(contentsOf: safariDir.appending(path: "Downloads.plist")))
      .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["DownloadHistory"] as? [Any]
    let storage = FileSizer.children(of: safariDir.appending(path: "LocalStorage")).filter { !$0.lastPathComponent.hasPrefix(".") }.count
    let cookies = BinaryCookies.read(safariCookies)?.counts() ?? [:]
    let groups = [
      Self.single(.safari, .autofill, fm.fileExists(atPath: safariDir.appending(path: "Form Values").path) ? 1 : 0),
      // Redirects are not visits you made; Safari's own history window leaves them out too.
      Self.single(.safari, .history, SQLite.count(safariDir.appending(path: "History.db"), "SELECT count(*) FROM history_visits WHERE redirect_source IS NULL")),
      Self.multi(.safari, .cookies, cookies.keys.sorted().map { (key: $0, name: $0, count: cookies[$0]!) }),
      Self.single(.safari, .downloads, downloads?.count ?? 0),
      Self.single(.safari, .localStorage, storage),
      Self.single(.safari, .tabs, fm.fileExists(atPath: safariDir.appending(path: "LastSession.plist").path) ? 1 : 0),
    ]
    return Report(source: .safari, groups: groups, note: nil)
  }

  // MARK: Recent Items

  static let recentLists: [(PrivacyCategory, String)] = [(.recentServers, "RecentServers"), (.recentApps, "RecentApplications"), (.recentDocs, "RecentDocuments")]

  /// The newest list file for one kind ("RecentApplications" → …RecentApplications.sfl4).
  public func recentFile(_ kind: String) -> URL? {
    let dir = locations.lib("Application Support/com.apple.sharedfilelist")
    return FileSizer.children(of: dir).filter { $0.lastPathComponent.hasPrefix("com.apple.LSSharedFileList.\(kind).sfl") }
      .max { $0.pathExtension < $1.pathExtension }
  }

  func recents() -> Report? {
    let dir = locations.lib("Application Support/com.apple.sharedfilelist")
    // macOS protects this folder too: without Full Disk Access it cannot even be listed.
    if FileManager.default.fileExists(atPath: dir.path), (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) == nil {
      return Report(source: .recents, groups: [], note: Self.needsFullDiskAccess)
    }
    let groups = Self.recentLists.map { cat, kind in
      let entries = recentFile(kind).map { RecentList.entries($0) } ?? []
      return Self.multi(.recents, cat, entries.map { (key: $0.id, name: $0.name, count: 1) })
    }
    return groups.contains { $0.records > 0 } || recentFile("RecentApplications") != nil ? Report(source: .recents, groups: groups, note: nil) : nil
  }

  // MARK: Wi-Fi

  func wifiReport() -> Report? {
    guard let wifi else { return nil }
    let nets = wifi()
    guard !nets.isEmpty else { return nil }
    let sorted = nets.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    let open = sorted.filter(\.1).map { (key: $0.0, name: $0.0, count: 1) }
    let secure = sorted.filter { !$0.1 }.map { (key: $0.0, name: $0.0, count: 1) }
    return Report(source: .wifi, groups: [Self.multi(.wifi, .openNetworks, open), Self.multi(.wifi, .secureNetworks, secure)], note: nil)
  }

  /// Saved networks from the Wi-Fi interface's configuration. An open network has no security.
  public static func savedNetworks() -> [(String, Bool)] {
    guard let config = CWWiFiClient.shared().interface()?.configuration() else { return [] }
    return config.networkProfiles.array.compactMap { p in
      guard let p = p as? CWNetworkProfile, let ssid = p.ssid, !ssid.isEmpty else { return nil }
      return (ssid, p.security == .none)
    }
  }

  public static var wifiInterface: String { CWWiFiClient.shared().interface()?.interfaceName ?? "en0" }
}

// MARK: Removing

/// Removes privacy records. Every file it changes is copied to the Trash first, so Undo can put it back.
public struct PrivacyCleaner: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  public struct Backup: Hashable, Sendable { public let original: URL; public let copy: URL }

  public struct Outcome: Sendable {
    public var backups: [Backup] = []
    public var moved: [Trasher.Moved] = []
    public var errors: [String] = []
    /// Shell commands that need an administrator (removing saved Wi-Fi networks).
    public var adminCommands: [String] = []
    /// The same steps as `adminCommands`, for the helper.
    public var adminOps: [RootOp] = []
    public var removed = 0
  }

  public func remove(_ refs: [PrivacyRef], stamp: Date = Date()) -> Outcome {
    var out = Outcome()
    let data = PrivacyData(locations: locations, wifi: { [] })
    let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HHmmss"
    let backupDir = locations.home.appending(path: ".Trash/Sweep Privacy Backup \(fmt.string(from: stamp)) \(UUID().uuidString.prefix(4))")
    var backedUp = Set<URL>()

    func backup(_ file: URL) -> Bool {
      guard !backedUp.contains(file) else { return true }
      let fm = FileManager.default
      do {
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm", "-journal"] {
          let f = URL(fileURLWithPath: file.path + suffix)
          guard fm.fileExists(atPath: f.path) else { continue }
          let copy = backupDir.appending(path: "\(out.backups.count) \(f.lastPathComponent)")
          try fm.copyItem(at: f, to: copy)
          out.backups.append(Backup(original: f, copy: copy))
        }
        backedUp.insert(file)
        return true
      } catch {
        out.errors.append("\(file.lastPathComponent): could not make a backup, so nothing was changed (\(error.localizedDescription))")
        return false
      }
    }
    func sql(_ db: URL, _ statements: [String], records: Int) {
      guard FileManager.default.fileExists(atPath: db.path), backup(db) else { return }
      if let e = SQLite.exec(db, statements) { out.errors.append("\(db.lastPathComponent): \(e)") } else { out.removed += records }
    }
    func trash(_ files: [URL]) {
      let r = Trasher(home: locations.home).trash(files)
      out.moved += r.moved
      out.removed += r.moved.count
      out.errors += r.failed.map { "\($0.0.lastPathComponent): \($0.1)" }
    }

    let bySource = Dictionary(grouping: refs, by: \.source)
    for (source, refs) in bySource {
      let byCat = Dictionary(grouping: refs, by: \.category)
      switch source {
      case .chrome, .edge, .brave, .arc:
        guard let p = data.chromiumProfile(source) else { continue }
        for (cat, rs) in byCat {
          if p.sync.syncs(cat) { out.errors.append("\(cat.title): \(PrivacyData.syncLock(source))"); continue }
          let history = p.dir.appending(path: "History")
          switch cat {
          case .history: sql(history, ["DELETE FROM visits", "DELETE FROM visit_source", "DELETE FROM segment_usage", "DELETE FROM segments", "DELETE FROM urls"], records: 1)
          case .searches: sql(history, ["DELETE FROM keyword_search_terms"], records: 1)
          case .downloads: sql(history, ["DELETE FROM downloads_url_chains", "DELETE FROM downloads_slices", "DELETE FROM downloads"], records: 1)
          case .autofill: sql(p.dir.appending(path: "Web Data"), ["DELETE FROM autofill"], records: 1)
          case .passwords: sql(p.dir.appending(path: "Login Data"), ["DELETE FROM logins"], records: 1)
          case .cookies:
            let hosts = rs.compactMap(\.key).map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }
            if !hosts.isEmpty { sql(p.dir.appending(path: "Cookies"), ["DELETE FROM cookies WHERE host_key IN (\(hosts.joined(separator: ",")))"], records: hosts.count) }
          case .tabs:
            trash(FileSizer.children(of: p.dir.appending(path: "Sessions")).filter { ["Session_", "Tabs_"].contains(where: $0.lastPathComponent.hasPrefix) })
          default: break
          }
        }
      case .firefox:
        firefoxRemove(byCat, data: data, sql: sql, trash: trash)
      case .safari:
        let dir = data.safariDir
        for (cat, rs) in byCat {
          switch cat {
          case .history: sql(dir.appending(path: "History.db"), ["DELETE FROM history_visits", "DELETE FROM history_items"], records: 1)
          case .cookies:
            let file = data.safariCookies
            let hosts = Set(rs.compactMap(\.key))
            guard let jar = BinaryCookies.read(file) else { out.errors.append("Safari cookies could not be read."); continue }
            guard backup(file) else { continue }
            do { try jar.removing(hosts: hosts).write(to: file); out.removed += hosts.count }
            catch { out.errors.append("Safari cookies: \(error.localizedDescription)") }
          case .autofill: trash([dir.appending(path: "Form Values")])
          case .downloads:
            let f = dir.appending(path: "Downloads.plist")
            guard backup(f) else { continue }
            if let d = try? PropertyListSerialization.data(fromPropertyList: ["DownloadHistory": [Any]()], format: .binary, options: 0), (try? d.write(to: f)) != nil {
              out.removed += 1
            } else { out.errors.append("Safari downloads list could not be written.") }
          case .localStorage: trash(FileSizer.children(of: dir.appending(path: "LocalStorage")).filter { !$0.lastPathComponent.hasPrefix(".") })
          case .tabs: trash([dir.appending(path: "LastSession.plist")])
          default: break
          }
        }
      case .recents:
        var changed = false
        for (cat, rs) in byCat {
          guard let kind = PrivacyData.recentLists.first(where: { $0.0 == cat })?.1, let file = data.recentFile(kind) else { continue }
          guard backup(file) else { continue }
          do { out.removed += try RecentList.remove(Set(rs.compactMap(\.key)), from: file); changed = true }
          catch { out.errors.append("\(cat.title): \(error.localizedDescription)") }
        }
        // The list service caches the lists in memory; restarting it makes it read the new files.
        if changed && locations.systemLibrary != nil { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/killall"), arguments: ["sharedfilelistd"]) }
      case .wifi:
        let iface = PrivacyData.wifiInterface
        for r in refs {
          guard let ssid = r.key else { continue }
          out.adminCommands.append("/usr/sbin/networksetup -removepreferredwirelessnetwork \(iface) \(Self.shellQuote(ssid))")
          out.adminOps.append(.removeWiFi(interface: iface, ssid: ssid))
        }
      }
    }
    return out
  }

  public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  /// Puts changed files back from their copies in the Trash. When a file was backed up more than once,
  /// the earliest copy wins, so backups are applied newest first.
  public static func restore(_ backups: [Backup]) {
    let fm = FileManager.default
    let originals = Set(backups.map(\.original.path))
    for b in backups.reversed() {
      // A journal the edit created would be replayed over the restored database; drop it.
      for suffix in ["-wal", "-shm", "-journal"] where !originals.contains(b.original.path + suffix) {
        try? fm.removeItem(atPath: b.original.path + suffix)
      }
      try? fm.removeItem(at: b.original)
      try? fm.copyItem(at: b.copy, to: b.original)
    }
  }
}

// MARK: SQLite

enum SQLite {
  /// Runs a query on a copy of the database, so a browser that holds it open is not disturbed.
  static func query(_ db: URL, _ sql: String) -> [[String]]? {
    let fm = FileManager.default
    guard fm.fileExists(atPath: db.path) else { return nil }
    let tmp = fm.temporaryDirectory.appending(path: "sweep-sql-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: tmp) }
    guard (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return nil }
    let copy = tmp.appending(path: db.lastPathComponent)
    for suffix in ["", "-wal", "-shm"] {
      let f = URL(fileURLWithPath: db.path + suffix)
      if fm.fileExists(atPath: f.path) {
        guard (try? fm.copyItem(at: f, to: URL(fileURLWithPath: copy.path + suffix))) != nil else { if suffix.isEmpty { return nil }; continue }
      }
    }
    var h: OpaquePointer?
    guard sqlite3_open_v2(copy.path, &h, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(h); return nil }
    defer { sqlite3_close(h) }
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(h, sql, -1, &st, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(st) }
    var rows: [[String]] = []
    while sqlite3_step(st) == SQLITE_ROW {
      rows.append((0..<sqlite3_column_count(st)).map { i in sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" })
    }
    return rows
  }

  static func count(_ db: URL, _ sql: String) -> Int { query(db, sql)?.first?.first.flatMap { Int($0) } ?? 0 }

  /// Runs statements on the database itself, in one transaction. A missing table is not an error.
  static func exec(_ db: URL, _ statements: [String]) -> String? {
    var h: OpaquePointer?
    guard sqlite3_open_v2(db.path, &h, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      let e = h.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"; sqlite3_close(h); return e
    }
    defer { sqlite3_close(h) }
    sqlite3_busy_timeout(h, 2000)
    guard sqlite3_exec(h, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return "the database is in use; quit the browser and try again" }
    for s in statements {
      if sqlite3_exec(h, s, nil, nil, nil) != SQLITE_OK {
        let e = String(cString: sqlite3_errmsg(h))
        if e.hasPrefix("no such table") { continue }
        sqlite3_exec(h, "ROLLBACK", nil, nil, nil)
        return e
      }
    }
    return sqlite3_exec(h, "COMMIT", nil, nil, nil) == SQLITE_OK ? nil : String(cString: sqlite3_errmsg(h))
  }

  /// Gives the space of deleted rows back to the disk. Best effort: a database in use stays as it is.
  static func vacuum(_ db: URL) {
    var h: OpaquePointer?
    guard sqlite3_open_v2(db.path, &h, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(h); return }
    defer { sqlite3_close(h) }
    sqlite3_busy_timeout(h, 2000)
    sqlite3_exec(h, "VACUUM", nil, nil, nil)
    sqlite3_exec(h, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
  }
}

// MARK: Safari's cookie file

/// Safari's Cookies.binarycookies: pages of cookie records. Read to count cookies per site, rewritten without the sites removed.
public struct BinaryCookies: Sendable {
  public struct Cookie: Sendable { public let host: String; public let expires: Date; let raw: Data }
  public var cookies: [Cookie]
  /// Bytes after the page checksum and footer (a property list Safari keeps), copied unchanged.
  var tail: Data

  static let reference: TimeInterval = 978_307_200  // 2001-01-01

  public static func read(_ url: URL) -> BinaryCookies? { (try? Data(contentsOf: url)).flatMap(parse) }

  public static func parse(_ d: Data) -> BinaryCookies? {
    let b = [UInt8](d)
    guard b.count >= 8, b[0..<4] == [0x63, 0x6F, 0x6F, 0x6B] else { return nil }
    func be(_ o: Int) -> Int { Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
    func le(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
    let pages = be(4)
    guard pages >= 0, b.count >= 8 + 4 * pages else { return nil }
    var off = 8 + 4 * pages
    var out: [Cookie] = []
    for i in 0..<pages {
      let size = be(8 + 4 * i)
      guard off + size <= b.count, size >= 8 else { return nil }
      let n = le(off + 4)
      for j in 0..<n {
        let start = off + le(off + 8 + 4 * j)
        guard start + 56 <= b.count else { return nil }
        let len = le(start)
        guard len >= 56, start + len <= b.count else { return nil }
        let hostOff = le(start + 16)
        var end = start + hostOff
        while end < start + len && b[end] != 0 { end += 1 }
        let host = String(decoding: b[(start + hostOff)..<end], as: UTF8.self)
        let exp = d.subdata(in: (start + 40)..<(start + 48)).withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        out.append(Cookie(host: host, expires: Date(timeIntervalSinceReferenceDate: exp), raw: d.subdata(in: start..<(start + len))))
      }
      off += size
    }
    let tailStart = min(off + 4 + 8, b.count)
    return BinaryCookies(cookies: out, tail: d.subdata(in: tailStart..<b.count))
  }

  /// Stored cookies per site, expired ones included.
  public func counts() -> [String: Int] {
    cookies.reduce(into: [:]) { $0[$1.host, default: 0] += 1 }
  }

  public func removing(hosts: Set<String>) -> BinaryCookies {
    BinaryCookies(cookies: cookies.filter { !hosts.contains($0.host) }, tail: tail)
  }

  /// The file bytes: all cookies in one page.
  public func encoded() -> Data {
    func le(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
    func be(_ v: Int) -> [UInt8] { le(v).reversed() }
    var page: [UInt8] = [0x00, 0x00, 0x01, 0x00] + le(cookies.count)
    var offset = 4 + 4 + 4 * cookies.count + 4
    for c in cookies { page += le(offset); offset += c.raw.count }
    page += [0, 0, 0, 0]
    for c in cookies { page += [UInt8](c.raw) }
    let checksum = stride(from: 0, to: page.count, by: 4).reduce(0) { $0 + Int(page[$1]) }
    var file: [UInt8] = [0x63, 0x6F, 0x6F, 0x6B] + be(cookies.isEmpty ? 0 : 1)
    if !cookies.isEmpty { file += be(page.count) + page }
    file += be(cookies.isEmpty ? 0 : checksum) + [0x07, 0x17, 0x20, 0x05, 0x00, 0x00, 0x00, 0x4B]
    return Data(file) + tail
  }

  public func write(to url: URL) throws { try encoded().write(to: url, options: .atomic) }
}

// MARK: Recent Items lists

/// The Apple menu's Recent Items lists: keyed archives with an "items" array of dictionaries.
public enum RecentList {
  public struct Entry: Sendable { public let id: String; public let name: String }

  static func root(_ url: URL) -> NSDictionary? {
    guard let d = try? Data(contentsOf: url), let u = try? NSKeyedUnarchiver(forReadingFrom: d) else { return nil }
    u.requiresSecureCoding = false
    defer { u.finishDecoding() }
    return u.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSDictionary
  }

  static func id(_ item: NSDictionary, index: Int) -> String {
    if let s = item["uuid"] as? String { return s }
    if let u = item["uuid"] as? NSUUID { return u.uuidString }
    return "item-\(index)"
  }

  public static func entries(_ url: URL) -> [Entry] {
    guard let items = root(url)?["items"] as? [NSDictionary] else { return [] }
    return items.enumerated().map { i, item in
      var name = item["Name"] as? String ?? ""
      if name.isEmpty, let bm = item["Bookmark"] as? Data {
        var stale = false
        name = (try? URL(resolvingBookmarkData: bm, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale))?.deletingPathExtension().lastPathComponent ?? ""
      }
      return Entry(id: id(item, index: i), name: name.isEmpty ? "Item \(i + 1)" : name)
    }
  }

  /// Rewrites the list without the given entries. Returns how many were removed.
  public static func remove(_ ids: Set<String>, from url: URL) throws -> Int {
    guard let r = root(url)?.mutableCopy() as? NSMutableDictionary, let items = r["items"] as? [NSDictionary] else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let kept = items.enumerated().filter { !ids.contains(id($0.element, index: $0.offset)) }.map(\.element)
    r["items"] = kept as NSArray
    let data = try NSKeyedArchiver.archivedData(withRootObject: r, requiringSecureCoding: false)
    try data.write(to: url, options: .atomic)
    return items.count - kept.count
  }
}

// MARK: App permissions

/// Apps the user allowed to use protected resources, from the user's and the system's permission databases.
public struct PermissionScanner: Sendable {
  public let locations: Locations
  /// App name for a bundle id or path, or nil when it is not installed. Injected by tests.
  let resolve: @Sendable (String) -> String?
  let me: String?
  /// System extensions by bundle id (name); injected by tests.
  var extensionNames: @Sendable () -> [String: String] = { PermissionScanner.systemExtensions() }

  /// `me`: a client to leave out. Sweep lists itself, like any other app with access.
  public init(locations: Locations, me: String? = nil, resolve: (@Sendable (String) -> String?)? = nil) {
    self.locations = locations
    self.me = me
    self.resolve = resolve ?? PermissionScanner.installedName
  }

  /// The services listed, in the order shown, with their names and symbols.
  public static let services: [(id: String, title: String, symbol: String)] = [
    ("Accessibility", "Accessibility", "accessibility"),
    ("AppleEvents", "Automation", "gearshape.2"),
    ("Camera", "Camera", "video"),
    ("AddressBook", "Contacts", "person.crop.circle"),
    ("Calendar", "Calendars", "calendar"),
    ("SystemPolicyDesktopFolder", "Desktop Folder", "menubar.dock.rectangle"),
    ("SystemPolicyDocumentsFolder", "Documents Folder", "doc.on.doc"),
    ("SystemPolicyDownloadsFolder", "Downloads Folder", "arrow.down.circle"),
    ("SystemPolicyAllFiles", "Full Disk Access", "internaldrive"),
    ("ListenEvent", "Input Monitoring", "keyboard"),
    ("Microphone", "Microphone", "mic"),
    ("SystemPolicyNetworkVolumes", "Network Volumes", "network"),
    ("Photos", "Photos", "photo.on.rectangle"),
    ("Reminders", "Reminders", "checklist"),
    ("SystemPolicyRemovableVolumes", "Removable Volumes", "externaldrive"),
    ("ScreenCapture", "Screen Recording", "record.circle"),
    ("SpeechRecognition", "Speech Recognition", "waveform"),
  ]

  public var databases: [URL] {
    var d = [locations.lib("Application Support/com.apple.TCC/TCC.db")]
    if let sys = locations.systemLibrary { d.append(sys.appending(path: "Application Support/com.apple.TCC/TCC.db")) }
    return d
  }

  /// nil when the databases cannot be read (no Full Disk Access).
  public func scan() -> [ScanGroup]? {
    var rows: [[String]] = []
    var readAny = false
    for db in databases {
      guard let r = SQLite.query(db, "SELECT service, client FROM access WHERE auth_value IN (2, 3)") else { continue }
      readAny = true
      rows += r
    }
    guard readAny else { return nil }
    var byService: [String: [String: String]] = [:]  // service → client → name
    for r in rows where r.count == 2 {
      let svc = r[0].replacingOccurrences(of: "kTCCService", with: "")
      guard Self.services.contains(where: { $0.id == svc }), r[1] != me, let name = resolve(r[1]) else { continue }
      byService[svc, default: [:]][r[1]] = name
    }
    let extensions = extensionNames()
    return Self.services.compactMap { s in
      guard let clients = byService[s.id], !clients.isEmpty else { return nil }
      let items = clients.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }.map { client, name in
        ScanItem(url: Self.url(service: s.id, client: client), size: 0, category: s.title, note: name,
                 locked: Self.isLocked(client, extensions: extensions) ? Self.lockedReason : nil)
      }
      return ScanGroup(title: s.title, symbol: s.symbol, detail: "Apps allowed to use \(s.title).", items: items)
    }
  }

  /// sweep-tcc://<service>/<client>, with the client as one path component even when it is a path.
  public static func url(service: String, client: String) -> URL {
    URL(string: "sweep-tcc://\(service)/" + client.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: ".-_")))!)!
  }

  /// Clients Sweep cannot revoke: system extensions and programs granted by path (tccutil resets bundle ids only).
  public static let lockedReason = "Change this in System Settings > Privacy & Security"

  static func isLocked(_ client: String, extensions: [String: String]) -> Bool {
    client.hasPrefix("/") || extensions[client] != nil
  }

  /// Installed system extensions by bundle id, with their names, from /Library/SystemExtensions/db.plist.
  @Sendable public static func systemExtensions(db: URL = URL(fileURLWithPath: "/Library/SystemExtensions/db.plist")) -> [String: String] {
    guard let d = try? Data(contentsOf: db),
          let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
          let list = p["extensions"] as? [[String: Any]] else { return [:] }
    var out: [String: String] = [:]
    for e in list {
      guard let id = e["identifier"] as? String else { continue }
      var name: String?
      if let staged = (e["stagedBundleURL"] as? [String: Any])?["relative"] as? String, let u = URL(string: staged),
         let b = Bundle(url: u) {
        name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? b.object(forInfoDictionaryKey: "CFBundleName")) as? String
      }
      if name == nil, let app = (e["container"] as? [String: Any])?["bundlePath"] as? String {
        name = URL(fileURLWithPath: app).deletingPathExtension().lastPathComponent + " (system extension)"
      }
      out[id] = name ?? id
    }
    return out
  }

  /// Apps that can use the camera or the microphone, counted once.
  public static func micAndCameraApps(_ groups: [ScanGroup]) -> Int {
    Set(groups.filter { ["Camera", "Microphone"].contains($0.title) }.flatMap(\.items).map(\.url.lastPathComponent)).count
  }

  /// Name of an installed app; nil for one that was removed, only ran from a temporary copy, or is a
  /// command-line tool known only by its path (those follow the app that runs them, such as Terminal).
  @Sendable public static func installedName(_ client: String) -> String? {
    // A program granted by path (a command-line tool, a helper) is listed while it exists.
    if client.hasPrefix("/") {
      return FileManager.default.fileExists(atPath: client) ? URL(fileURLWithPath: client).lastPathComponent : nil
    }
    if let ext = systemExtensions()[client] { return ext }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: client) else { return nil }
    guard !url.path.contains("/AppTranslocation/"), !url.path.contains("/.Trash/") else { return nil }
    return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
  }
}
