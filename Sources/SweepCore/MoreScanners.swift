import Foundation
import Vision

/// The file a scan is looking at right now, for the live path line. One scan at a time.
public final class ScanProgress: @unchecked Sendable {
  public static let shared = ScanProgress()
  private let lock = NSLock()
  private var _path = ""
  private var counter = 0
  public var path: String { lock.withLock { _path } }
  public func report(_ url: URL) {
    lock.withLock {
      counter += 1
      if counter % 64 == 1 { _path = url.path }
    }
  }
  public func set(_ text: String) { lock.withLock { _path = text } }
}

// MARK: AI clutter

/// Caches, logs and temporary files left by AI apps and tools, plus local models.
/// Conversation history (Claude Code projects, Codex sessions) is never listed.
public struct AIClutterScanner: Sendable {
  public static let temporaryKind = "Temp Files"
  public static let modelKind = "Model"
  public static let junkGroup = "AI App Leftovers"
  public static let modelsGroup = "Local Models"
  /// Temp files of a running session are counted, like any other, but can never be selected.
  public static let runningLock = "In use by a Claude Code session that is still running."
  /// Temporary files changed more recently than this may belong to a session that is still working.
  public static let recentWindow: TimeInterval = 3600

  public let locations: Locations
  /// Claude Code's per-user scratch folder (`/private/tmp/claude-<uid>`); nil skips it.
  public let claudeTempRoot: URL?
  /// Claude Code sessions that are running now; their scratch folders are never listed.
  public let liveSessionIDs: Set<String>
  public let now: Date

  public init(locations: Locations, claudeTempRoot: URL?? = nil, liveSessionIDs: Set<String>? = nil, now: Date = Date()) {
    self.locations = locations
    let isRealHome = locations.home.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    self.claudeTempRoot = claudeTempRoot ?? (isRealHome ? URL(fileURLWithPath: "/private/tmp/claude-\(getuid())") : nil)
    self.liveSessionIDs = liveSessionIDs ?? Self.runningClaudeSessions(home: locations.home)
    self.now = now
  }

  /// Two groups: the junk of every AI tool (each item notes its tool) and downloaded local models.
  /// Both are always listed.
  public func scan() -> [ScanGroup] {
    var junk: [ScanItem] = []
    let tmp = claudeTempRoot?.deletingLastPathComponent()
    for s in AIClutterCatalog.sources {
      for url in AIClutterCatalog.resolve(s, home: locations.home, tmp: tmp) {
        ScanProgress.shared.report(url)
        junk.append(item(url, kind: s.kind, tool: s.tool))
      }
    }
    for url in AIClutterCatalog.staleClaudeVersions(home: locations.home) { junk.append(item(url, kind: AIClutterCatalog.stale, tool: "Claude Code")) }
    let models = LocalModels.scan(home: locations.home)
    junk += claudeTempItems()
    func keep(_ items: [ScanItem]) -> [ScanItem] { items.filter { $0.size > 0 }.sorted { $0.size > $1.size } }
    return [
      ScanGroup(title: Self.junkGroup, symbol: "sparkles", detail: "Cache, log and temporary files left by AI tools.", items: keep(junk)),
      ScanGroup(title: Self.modelsGroup, symbol: "cpu", detail: "Local AI models. Delete the ones you've stopped using.", items: keep(models)),
    ]
  }

  func item(_ url: URL, kind: String, tool: String, locked: String? = nil) -> ScanItem {
    let modified = kind == Self.temporaryKind ? Self.newestModification(in: url) : FileSizer.dates(url).modified
    return ScanItem(url: url, size: FileSizer.size(of: url), category: kind, modified: modified, note: tool, locked: locked)
  }

  /// Claude Code's scratch folder holds one folder per project with one folder per session inside,
  /// plus a few loose files. Each session is its own item; a running session's items are locked.
  func claudeTempItems() -> [ScanItem] {
    guard let root = claudeTempRoot else { return [] }
    var out: [ScanItem] = []
    for child in FileSizer.children(of: root) {
      let name = child.lastPathComponent
      if name == ".DS_Store" { continue }
      let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
      if isDir && name.hasPrefix("-") {
        for session in FileSizer.children(of: child) {
          ScanProgress.shared.report(session)
          out.append(item(session, kind: Self.temporaryKind, tool: "Claude Code",
                          locked: belongsToLiveSession(session.lastPathComponent) ? Self.runningLock : nil))
        }
      } else {
        ScanProgress.shared.report(child)
        out.append(item(child, kind: Self.temporaryKind, tool: "Claude Code", locked: belongsToLiveSession(name) ? Self.runningLock : nil))
      }
    }
    return out
  }

  func belongsToLiveSession(_ name: String) -> Bool {
    liveSessionIDs.contains { name.contains($0) }
  }

  /// Newest change anywhere inside `url` (a folder's own date misses changes deep inside it).
  static func newestModification(in url: URL) -> Date? {
    var newest = FileSizer.dates(url).modified
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [], errorHandler: { _, _ in true }) else { return newest }
    for case let child as URL in e {
      if let d = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d > (newest ?? .distantPast) { newest = d }
    }
    return newest
  }

  /// Session IDs of Claude Code processes that are alive, from the `sessions/<pid>.json` registry
  /// in every Claude Code config folder under home (`~/.claude`, `~/.claude-*`, `CLAUDE_CONFIG_DIR`).
  public static func runningClaudeSessions(home: URL) -> Set<String> {
    var configDirs = FileSizer.children(of: home).filter { $0.lastPathComponent.hasPrefix(".claude") }
    if let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] { configDirs.append(URL(fileURLWithPath: env)) }
    var ids: Set<String> = []
    for dir in configDirs {
      for file in FileSizer.children(of: dir.appending(path: "sessions")) where file.pathExtension == "json" {
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["sessionId"] as? String, !id.isEmpty else { continue }
        let pid = (obj["pid"] as? NSNumber)?.int32Value ?? 0
        if pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) { ids.insert(id) }
      }
    }
    return ids
  }

  /// Caches and logs are selected by default. Models are never preselected, and neither are
  /// temporary files changed in the last hour.
  public static func preselect(_ groups: [ScanGroup], now: Date = Date()) -> Set<URL> {
    Set(groups.flatMap(\.items).filter { item in
      if item.category == modelKind || item.category == AIClutterCatalog.stale || item.locked != nil { return false }
      if item.category == temporaryKind, let m = item.modified, now.timeIntervalSince(m) < recentWindow { return false }
      return true
    }.map(\.url))
  }
}

// MARK: Universal binaries

/// Apps that carry code for more than one processor. Reports the bytes the other
/// architecture takes; thinning would break the developer's signature, so Sweep only reports.
public enum UniversalBinary {
  public static let nativeCPU: Int32 = {
    #if arch(arm64)
    return 0x0100000C
    #else
    return 0x01000007
    #endif
  }()

  /// Bytes of non-native slices in a fat Mach-O, or 0.
  public static func extraBytes(_ url: URL) -> Int64 {
    guard let h = try? FileHandle(forReadingFrom: url) else { return 0 }
    defer { try? h.close() }
    guard let head = try? h.read(upToCount: 8), head.count == 8 else { return 0 }
    let magic = head.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    guard magic == 0xCAFEBABE || magic == 0xCAFEBABF else { return 0 }
    let is64 = magic == 0xCAFEBABF
    let n = head.suffix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    guard n > 1, n < 16 else { return 0 }
    let entry = is64 ? 32 : 20
    guard let table = try? h.read(upToCount: Int(n) * entry), table.count == Int(n) * entry else { return 0 }
    func u32(_ o: Int) -> UInt32 { table[o..<o + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
    func u64(_ o: Int) -> UInt64 { table[o..<o + 8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
    var extra: Int64 = 0
    for i in 0..<Int(n) {
      let o = i * entry
      let cpu = Int32(bitPattern: u32(o))
      let size = is64 ? Int64(u64(o + 16)) : Int64(u32(o + 12))
      if cpu != nativeCPU { extra += size }
    }
    return extra
  }

  /// Apps whose bundles carry code for the other processor. The rules that pick apps and
  /// files live in UniversalBinaryRules.swift.
  public static func scan(apps: [AppRecord], isRestricted: (URL) -> Bool = UniversalBinary.hasRestrictedSignature) -> [ScanItem] {
    apps.compactMap { app in
      guard shouldScan(app, isRestricted: isRestricted) else { return nil }
      let files = thinnableFiles(in: app.url)
      let extra = files.reduce(Int64(0)) { $0 + $1.extra }
      let note = files.count == 1 ? "Code for the other processor type" : "Code for the other processor type in \(files.count) files"
      return extra > 0 ? ScanItem(url: app.url, size: extra, category: "Unused Architectures", note: note) : nil
    }.sorted { $0.size > $1.size }
  }
}

// MARK: Protection

/// Behaviour-based checks for programs that start in the background. Not an antivirus:
/// it flags what deserves a look (unsigned, hidden, in temporary folders, known adware names).
public struct ThreatScanner: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  public static let adwareMarkers = ["genieo", "vsearch", "mackeeper", "searchme", "spigot", "crossrider", "installmac", "pcvark", "mughthesec",
                              "shlayer", "bundlore", "adload", "pirrit", "advancedmaccleaner", "macupdater.search", "searchbaron", "conduit"]

  public struct Finding: Sendable, Hashable { public let item: LaunchItem; public let reason: String }

  /// Folders adware installs into: launch folders, support folders, shared and temporary folders, Downloads.
  public var fileRoots: [URL] {
    var r = [locations.lib("LaunchAgents")]
    // Downloads and other apps' support folders are protected: reading them without Full Disk Access makes
    // macOS ask the user, and the scan would wait on that prompt. Only look there when Sweep has access.
    if Self.hasFullDiskAccess(home: locations.home) {
      r += [locations.lib("Application Support"), locations.home.appending(path: "Downloads")]
    }
    r += locations.systemLaunchFolders
    if let sys = locations.systemLibrary {
      r += [sys.appending(path: "Application Support"), URL(fileURLWithPath: "/Users/Shared"), URL(fileURLWithPath: "/private/tmp")]
    }
    return r
  }

  /// True when this process can read the user's permission database, which only Full Disk Access allows.
  /// Opening it never shows a prompt: it fails at once without access.
  public static func hasFullDiskAccess(home: URL) -> Bool {
    let fd = open(home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db").path, O_RDONLY)
    if fd >= 0 { close(fd); return true }
    // A test home has no database; treat it as readable so fixtures are walked.
    return !FileManager.default.fileExists(atPath: home.appending(path: "Library/Application Support/com.apple.TCC").path)
      && !home.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path)
  }

  /// Walks the folders adware uses (four levels deep) and returns how many files it looked at and
  /// the files or folders whose names match known adware.
  public func checkFiles(isCancelled: () -> Bool = { false }) -> (checked: Int, hits: [URL]) {
    var checked = 0
    var hits: [URL] = []
    let fm = FileManager.default
    for root in fileRoots {
      guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants],
                                  errorHandler: { _, _ in true }) else { continue }
      for case let u as URL in e {
        if isCancelled() { return (checked, hits) }
        if e.level >= 4 { e.skipDescendants() }
        checked += 1
        if checked % 500 == 0 { ScanProgress.shared.report(u) }
        let name = u.lastPathComponent.lowercased()
        // MacKeeper is a cleaner people install on purpose; it is not removed behind their back.
        if Self.adwareMarkers.contains(where: { $0 != "mackeeper" && name.contains($0) }) {
          hits.append(u)
          e.skipDescendants()
        }
      }
    }
    return (checked, hits)
  }

  public func scan(signature: (String) -> SignatureStatus = SignatureStatus.of) -> [Finding] {
    LaunchItemScanner(locations: locations).scan().compactMap { item in
      ScanProgress.shared.report(item.plist)
      let lower = (item.label + " " + item.program).lowercased()
      if Self.adwareMarkers.contains(where: { lower.contains($0) }) { return Finding(item: item, reason: "Matches a known adware name") }
      let p = item.program
      if ["/tmp/", "/private/tmp/", "/private/var/tmp/", "/Users/Shared/"].contains(where: { p.hasPrefix($0) }) {
        return Finding(item: item, reason: "Runs from a temporary or shared folder")
      }
      if p.split(separator: "/").dropLast().contains(where: { $0.hasPrefix(".") }) { return Finding(item: item, reason: "Runs from a hidden folder") }
      guard item.programExists, p.hasPrefix("/") else { return nil }
      switch signature(p) {
      case .unsigned: return Finding(item: item, reason: "Program is not signed")
      case .invalid: return Finding(item: item, reason: "Program's signature is damaged")
      // Signed only by itself (no developer behind it) and starting from the home folder: how dropped
      // payloads usually run. Developer tools installed elsewhere (Homebrew) are left alone.
      case .adHoc where p.hasPrefix(locations.home.path + "/") && !p.hasPrefix(locations.home.appending(path: "Applications").path + "/"):
        return Finding(item: item, reason: "Unsigned executable stored in Home")
      default: return nil
      }
    }
  }
}

/// Apps allowed to use the camera, microphone and other protected resources (TCC).
public struct PermissionEntry: Hashable, Sendable {
  public let service: String
  public let client: String
  public let allowed: Bool
  public var friendlyService: String { PermissionEntry.names[service] ?? service.replacingOccurrences(of: "kTCCService", with: "") }
  /// The name `tccutil reset` takes.
  public var resetName: String { service.replacingOccurrences(of: "kTCCService", with: "") }

  static let names: [String: String] = [
    "kTCCServiceCamera": "Camera", "kTCCServiceMicrophone": "Microphone", "kTCCServiceScreenCapture": "Screen Recording",
    "kTCCServiceAccessibility": "Accessibility", "kTCCServiceListenEvent": "Input Monitoring", "kTCCServiceSystemPolicyAllFiles": "Full Disk Access",
    "kTCCServiceAddressBook": "Contacts", "kTCCServiceCalendar": "Calendar", "kTCCServiceReminders": "Reminders", "kTCCServicePhotos": "Photos",
    "kTCCServiceAppleEvents": "Automation", "kTCCServiceSystemPolicyDesktopFolder": "Desktop Folder", "kTCCServiceSystemPolicyDocumentsFolder": "Documents Folder",
    "kTCCServiceSystemPolicyDownloadsFolder": "Downloads Folder", "kTCCServiceSpeechRecognition": "Speech Recognition", "kTCCServiceLocation": "Location",
  ]

  /// Parses `sqlite3 -separator '|' TCC.db "select service, client, auth_value from access"`.
  public static func parse(_ text: String) -> [PermissionEntry] {
    text.split(whereSeparator: \.isNewline).compactMap { line in
      let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard f.count >= 3, let v = Int(f[2]) else { return nil }
      return PermissionEntry(service: f[0], client: f[1], allowed: v == 2 || v == 3)
    }
  }
}

/// macOS's recent items lists (apps, documents, servers in the Apple menu).
public struct RecentItemsScanner: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }
  public func scan() -> [ScanItem] {
    let dir = locations.lib("Application Support/com.apple.sharedfilelist")
    let names = [("RecentApplications", "Recent Applications"), ("RecentDocuments", "Recent Documents"), ("RecentServers", "Recent Servers")]
    return names.compactMap { key, title in
      let u = FileSizer.children(of: dir).first { $0.lastPathComponent.contains("LSSharedFileList.\(key)") }
      return u.map { ScanItem(url: $0, size: FileSizer.size(of: $0), category: "Recent Items", note: title) }
    }
  }
}

// MARK: Updates

public enum Version {
  /// Compares dotted versions numerically ("1.10" > "1.9").
  public static func isNewer(_ a: String, than b: String) -> Bool {
    let x = a.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    let y = b.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    for i in 0..<max(x.count, y.count) {
      let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
      if l != r { return l > r }
    }
    return false
  }
}

/// Reads a Sparkle appcast and returns the newest version it offers.
public final class AppcastParser: NSObject, XMLParserDelegate {
  public struct Entry: Sendable {
    public let version: String; public let link: String?; public var critical = false
    /// The item's `pubDate`, its enclosure's `length` and its release notes as plain text, for the Updater's
    /// detail pane ("Release Date: Nov 9, 2026", "Update Size: 298 MB", "What's New:").
    public var date: Date?; public var size: Int64 = 0; public var notes: String?
    /// The item's build number (`sparkle:version`), which Sparkle itself compares. Telegram ships new builds
    /// under an unchanged version ("13.2.0", build 283467 then 283494), and those are offered.
    public var build: String?
    public init(version: String, link: String?, critical: Bool = false, date: Date? = nil, size: Int64 = 0, notes: String? = nil,
                build: String? = nil) {
      self.version = version; self.link = link; self.critical = critical; self.date = date; self.size = size; self.notes = notes
      self.build = build
    }

    /// True when this item is newer than the installed app: a higher version, or the same version with a higher build.
    public func isNewer(thanVersion version: String, build installed: String?) -> Bool {
      if Version.isNewer(self.version, than: version) { return true }
      guard !Version.isNewer(version, than: self.version), let mine = build, let installed, !installed.isEmpty,
            mine != self.version else { return false }
      return Version.isNewer(mine, than: installed)
    }
  }
  private var entries: [Entry] = []
  private var inItem = false, text = "", short: String?, build: String?, link: String?
  private var minOS: String?, channel: String?, infoOnly = false, critical = false
  private var pubDate: Date?, length: Int64 = 0, descriptions: [(lang: String?, text: String)] = [], descLang: String?
  /// Base language codes to pick release notes by, most preferred first.
  var languages: [String] = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }

  static let rfc822: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"; return f
  }()

  /// Telegram's feed writes dates as "2026-12-11 21:12:34".
  static let plainDate: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
  }()

  /// HTML release notes as plain lines ("Mac app changelog", "v. 10.15.1", ...), one blank line apart.
  static func plainText(_ html: String) -> String {
    var t = html.replacingOccurrences(of: "<!DOCTYPE[^>]*>", with: "", options: .regularExpression)
    t = t.replacingOccurrences(of: "<(br|/p|/h[1-6]|/li|/title|/div|/ul)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
    t = t.replacingOccurrences(of: "<li[^>]*>", with: "\u{2014} ", options: [.regularExpression, .caseInsensitive])
    t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    for (e, c) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")] { t = t.replacingOccurrences(of: e, with: c) }
    return t.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
  }
  private var os = ProcessInfo.processInfo.operatingSystemVersion

  /// The newest item this Mac can run on the default channel. Items for a newer macOS, items on a
  /// named channel (beta) and information-only items are left out.
  public static func latest(_ data: Data, os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Entry? {
    let p = AppcastParser()
    p.os = os
    let x = XMLParser(data: data)
    x.delegate = p
    x.shouldProcessNamespaces = false
    x.parse()
    return p.entries.max { $1.isNewer(thanVersion: $0.version, build: $0.build) }
  }

  public func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
    text = ""
    if name == "item" {
      inItem = true; short = nil; build = nil; link = nil; minOS = nil; channel = nil; infoOnly = false; critical = false
      pubDate = nil; length = 0; descriptions = []
    }
    if inItem, name == "description" { descLang = a["xml:lang"] }
    if inItem, name == "sparkle:informationalUpdate" { infoOnly = true }
    if inItem, name == "sparkle:criticalUpdate" { critical = true }
    if inItem, name == "enclosure" {
      short = short ?? a["sparkle:shortVersionString"]
      build = build ?? a["sparkle:version"]
      link = link ?? a["url"]
      length = length > 0 ? length : Int64(a["length"] ?? "") ?? 0
    }
  }
  public func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
  public func parser(_ parser: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }
  public func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if inItem {
      if name == "sparkle:shortVersionString", !t.isEmpty { short = t }
      if name == "sparkle:version", !t.isEmpty { build = t }
      if name == "sparkle:minimumSystemVersion", !t.isEmpty { minOS = t }
      if name == "sparkle:channel", !t.isEmpty { channel = t }
      if name == "pubDate", !t.isEmpty { pubDate = Self.rfc822.date(from: t) ?? Self.plainDate.date(from: t) }
      if name == "description", !t.isEmpty { descriptions.append((descLang, t)) }
      if name == "item" {
        inItem = false
        if infoOnly || channel != nil || minOS.map({ UpdaterRules.exceeds($0, os: os) }) == true { return }
        // Notes in the user's first language, else the untagged (default) ones, else the first.
        let base = { (l: String?) in l.map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 } }
        let pick = languages.first.flatMap { code in self.descriptions.first { base($0.lang) == code } }
          ?? descriptions.first { $0.lang == nil } ?? descriptions.first
        if let v = short ?? build {
          entries.append(Entry(version: v, link: link, critical: critical, date: pubDate, size: length,
                               notes: pick.map { Self.plainText($0.text) }, build: build))
        }
      }
    }
  }
}

public enum AppMeta {
  public static func feedURL(_ app: AppRecord) -> URL? {
    (Bundle(url: app.url)?.object(forInfoDictionaryKey: "SUFeedURL") as? String).flatMap(URL.init(string:))
  }
  /// Mac App Store apps carry a receipt; iPhone and iPad apps installed from the store come wrapped.
  public static func isFromAppStore(_ app: AppRecord) -> Bool {
    let fm = FileManager.default
    return fm.fileExists(atPath: app.url.appending(path: "Contents/_MASReceipt").path)
      || fm.fileExists(atPath: app.url.appending(path: "Wrapper").path) || fm.fileExists(atPath: app.url.appending(path: "WrappedBundle").path)
  }
}

// MARK: Similar images

/// Near-identical pictures by perceptual hash. It skips images under 100 KB and
/// layered Photoshop files, and leaves out byte-identical copies (those belong to Duplicates).
public struct SimilarImageFinder: Sendable {
  public let maxDistance: Int
  public let minSize: Int64
  public init(maxDistance: Int = ImageHash.similarBits, minSize: Int64 = 100 << 10) { self.maxDistance = maxDistance; self.minSize = minSize }
  static let exts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp"]

  /// One picture ready to compare: a file, or a Photos library picture that already has its item.
  public struct Candidate: Sendable {
    public let url: URL
    public let size: Int64
    public let hash: ImageHash.Print
    public let item: ScanItem?
    /// What the library says about a Photos picture (size in pixels, kind, date), for `explain`.
    public var info: String? = nil
    /// A Photos picture's original file, when Sweep could read the library's originals folder.
    public var file: URL? = nil
    public init(url: URL, size: Int64, hash: ImageHash.Print, item: ScanItem? = nil, info: String? = nil) {
      self.url = url; self.size = size; self.hash = hash; self.item = item; self.info = info
    }
  }

  public func scan(roots: [URL], limit: Int = 20_000, isCancelled: @escaping () -> Bool = { false }) -> [[ScanItem]] {
    sets(candidates(roots: roots, limit: limit, isCancelled: isCancelled))
  }

  /// The pictures under `roots` that can be compared, each with its hash.
  /// `found` hears of each picture as it is fingerprinted, so a stopped scan can still show what it had.
  public func candidates(roots: [URL], limit: Int = 20_000, isCancelled: @escaping () -> Bool = { false },
                         cache: ImageHashCache? = nil, found: (Candidate) -> Void = { _ in }) -> [Candidate] {
    var files: [(url: URL, size: Int64)] = []
    for r in roots where files.count < limit {
      ClutterRules.walk(root: r, keys: [.fileSizeKey], isCancelled: isCancelled) { u, v in
        guard files.count < limit, v.isPackage != true, Self.exts.contains(u.pathExtension.lowercased()), Int64(v.fileSize ?? 0) >= minSize else { return }
        files.append((u, Int64(v.fileSize ?? 0)))
      }
    }
    var out: [Candidate] = []
    var seen = Set<URL>()
    let unique = files.filter { seen.insert($0.url.standardizedFileURL).inserted }
    // Pictures are decoded several at a time, 64 per batch; each batch is reported in order, so a Stop keeps
    // what was fingerprinted. Unchanged pictures come from the cache.
    var start = 0
    while start < unique.count {
      if isCancelled() { return [] }
      let batch = Array(unique[start..<min(start + 64, unique.count)])
      var prints = [ImageHash.Print?](repeating: nil, count: batch.count)
      prints.withUnsafeMutableBufferPointer { buf in
        let base = buf.baseAddress!
        DispatchQueue.concurrentPerform(iterations: batch.count) { i in
          base[i] = cache?.print(batch[i].url, size: batch[i].size) ?? ImageHash.of(batch[i].url)
        }
      }
      ScanProgress.shared.report(batch[batch.count - 1].url)
      for (f, h) in zip(batch, prints) {
        if let h { let c = Candidate(url: f.url, size: f.size, hash: h); out.append(c); found(c) }
      }
      start += batch.count
    }
    return out
  }

  /// Sets of look-alikes, largest first. Each picture joins the first earlier one it is close to; byte-identical
  /// files keep one copy (those belong to Duplicates). With `anchored`, only sets holding such a picture count:
  /// Only sets with a Photos library picture in them ("Similars Found Within Photos").
  /// `explain` hears, for each set, its members' names and their distance from the set's first picture.
  public func sets(_ all: [Candidate], anchored: ((Candidate) -> Bool)? = nil, explain: ((String) -> Void)? = nil) -> [[ScanItem]] {
    let exact = DuplicateFinder(minSize: 0)
    let prints = Self.withoutLibraryCopies(all, exact: exact)
    var used = Set<Int>()
    var groups: [[ScanItem]] = []
    for i in prints.indices where !used.contains(i) {
      var g = [i]
      for j in prints.indices where j > i && !used.contains(j) && ImageHash.distance(prints[i].hash, prints[j].hash) <= maxDistance { g.append(j) }
      guard g.count > 1 else { continue }
      g.forEach { used.insert($0) }
      // Byte-identical files keep one copy (the rest belong to Duplicates).
      var contents = Set<String>()
      g = g.filter { k in
        if prints[k].item != nil { return true }
        return contents.insert("\(prints[k].size)-\(exact.hash(prints[k].url, limit: nil))").inserted
      }
      guard g.count > 1, anchored.map({ a in g.contains { a(prints[$0]) } }) ?? true else { continue }
      if let explain, g.contains(where: { prints[$0].item != nil }) {
        explain(g.map { k in
          let p = prints[k]
          var info = p.info ?? ""
          if p.item == nil, let src = CGImageSourceCreateWithURL(p.url as CFURL, nil),
             let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            info = "\(props[kCGImagePropertyPixelWidth] ?? "?")x\(props[kCGImagePropertyPixelHeight] ?? "?") \(p.url.deletingLastPathComponent().lastPathComponent)"
          }
          return "\(p.item?.name ?? p.url.lastPathComponent)[\(p.size >> 10)K d\(ImageHash.distance(prints[g[0]].hash, p.hash)) \(info)]"
        }.joined(separator: " "))
      }
      groups.append(g.map { k in
        if let item = prints[k].item { return item }
        let u = prints[k].url
        let v = try? u.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .contentAccessDateKey])
        // Byte size (2541.jpeg + 2555.jpeg + the library picture = "779 KB").
        return ScanItem(url: u, size: prints[k].size, category: "Similar Images", modified: v?.creationDate ?? v?.contentModificationDate, accessed: v?.contentAccessDate)
      }.sorted { $0.size > $1.size })
    }
    return groups.sorted { $0.reduce(0) { $0 + $1.size } > $1.reduce(0) { $0 + $1.size } }
  }
}

extension SimilarImageFinder {
  /// A library picture whose original is byte for byte a file on disk is a
  /// duplicate (its Duplicates scan reads the library too), so it is left out of Similar Images and the file is
  /// compared in its place. Here 48 July Live Photos exported to ~/UnderOneSky/three-months/image dropped out of
  /// "Similars Found Within Photos" that way, leaving its seven sets.
  static func withoutLibraryCopies(_ prints: [Candidate], exact: DuplicateFinder) -> [Candidate] {
    let fileSizes = Set(prints.filter { $0.item == nil }.map(\.size))
    func bytes(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1) }
    let originals = prints.compactMap { c -> (URL, Int64)? in
      guard c.item != nil, let f = c.file else { return nil }
      let n = bytes(f)
      return fileSizes.contains(n) ? (f, n) : nil
    }
    guard !originals.isEmpty else { return prints }
    let sizes = Set(originals.map(\.1))
    let fileHashes = Set(prints.filter { $0.item == nil && sizes.contains($0.size) }.map { "\($0.size)-\(exact.hash($0.url, limit: nil))" })
    let copied = Set(originals.filter { fileHashes.contains("\($0.1)-\(exact.hash($0.0, limit: nil))") }.map(\.0))
    return prints.filter { c in c.file.map { !copied.contains($0) } ?? true }
  }
}

// MARK: App Store updates

/// Newer versions of App Store apps, from Apple's public lookup service.
public enum AppStoreLookup {
  public struct Release: Sendable, Equatable {
    public let name: String
    public let version: String
    public let date: Date?
    public let size: Int64
    public let notes: String
  }

  /// Parses one lookup answer (`results[0]`).
  public static func parse(_ data: Data) -> Release? {
    guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let r = (j["results"] as? [[String: Any]])?.first, let v = r["version"] as? String else { return nil }
    let f = ISO8601DateFormatter()
    let size = (r["fileSizeBytes"] as? String).flatMap { Int64($0) } ?? (r["fileSizeBytes"] as? Int64) ?? 0
    return Release(name: r["trackName"] as? String ?? "", version: v, date: (r["currentVersionReleaseDate"] as? String).flatMap(f.date(from:)),
                   size: size, notes: r["releaseNotes"] as? String ?? "")
  }

  public static func url(bundleID: String, country: String = Locale.current.region?.identifier ?? "US") -> URL? {
    var c = URLComponents(string: "https://itunes.apple.com/lookup")
    c?.queryItems = [URLQueryItem(name: "bundleId", value: bundleID), URLQueryItem(name: "country", value: country.lowercased()),
                     URLQueryItem(name: "entity", value: "macSoftware")]
    return c?.url
  }
}
