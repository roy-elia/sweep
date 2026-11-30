import Darwin
import FileProvider
import Foundation

// Cloud Files: finds the folders cloud services keep in sync on this Mac and lists their files,
// marking which are downloaded and which live only in the cloud. Local only: no accounts, no web APIs.

/// A cloud service Sweep recognizes by its sync folder.
public enum CloudProvider: String, CaseIterable, Sendable {
  case iCloud, googleDrive, oneDrive, dropbox, box, other

  public var title: String {
    switch self {
    case .iCloud: "iCloud Drive"
    case .googleDrive: "Google Drive"
    case .oneDrive: "OneDrive"
    case .dropbox: "Dropbox"
    case .box: "Box"
    case .other: "Cloud Folder"
    }
  }

  /// The name Cloud Files gives the service ("iCloud", "Google Drive").
  public var shortTitle: String { self == .iCloud ? "iCloud" : title }

  public var symbol: String {
    switch self {
    case .iCloud: "icloud"
    case .googleDrive, .oneDrive, .box, .other: "externaldrive.connected.to.line.below"
    case .dropbox: "shippingbox"
    }
  }

  /// The provider a ~/Library/CloudStorage folder belongs to, from its name ("GoogleDrive-me@x.com").
  static func of(domainFolder name: String) -> CloudProvider {
    let n = name.lowercased()
    if n.hasPrefix("googledrive") { return .googleDrive }
    if n.hasPrefix("onedrive") { return .oneDrive }
    if n.hasPrefix("dropbox") { return .dropbox }
    if n.hasPrefix("box") { return .box }
    return .other
  }
}

/// One provider's synced folders on this Mac.
public struct CloudRoot: Hashable, Sendable {
  public enum Kind: String, Sendable {
    /// ~/Library/Mobile Documents.
    case iCloud
    /// A File Provider domain under ~/Library/CloudStorage.
    case fileProvider
    /// An older client that keeps a full copy in an ordinary folder (Dropbox, Google Drive's old mount).
    case legacy
  }

  public let provider: CloudProvider
  public let kind: Kind
  public let title: String
  public let folders: [URL]

  public init(provider: CloudProvider, kind: Kind, title: String, folders: [URL]) {
    self.provider = provider; self.kind = kind; self.title = title; self.folders = folders
  }

  /// Whether the local copy can be removed while the cloud keeps the file.
  public var canEvict: Bool { kind != .legacy }
}

/// Finds the synced folders under a home folder. Reads only.
public struct CloudLocator: Sendable {
  public var home: URL
  /// Where mounted volumes live, for Google Drive's old `GoogleDrive` volume. nil skips it.
  public var volumes: URL?

  public init(home: URL, volumes: URL? = nil) { self.home = home; self.volumes = volumes }

  public func roots() -> [CloudRoot] {
    let fm = FileManager.default
    var out: [CloudRoot] = []
    var seen: Set<String> = []
    func add(_ r: CloudRoot) {
      let folders = r.folders.filter { seen.insert(Self.key($0)).inserted }
      if !folders.isEmpty { out.append(CloudRoot(provider: r.provider, kind: r.kind, title: r.title, folders: folders)) }
    }

    // iCloud Drive: the shared CloudDocs folder plus each app's Documents folder (what Finder shows).
    let mobile = home.appending(path: "Library/Mobile Documents")
    if fm.fileExists(atPath: mobile.path) {
      var folders: [URL] = []
      let docs = mobile.appending(path: "com~apple~CloudDocs")
      if isDir(docs) { folders.append(docs) }
      let containers = ((try? fm.contentsOfDirectory(atPath: mobile.path)) ?? []).filter { $0 != "com~apple~CloudDocs" && !$0.hasPrefix(".") }.sorted()
      for c in containers {
        let d = mobile.appending(path: c).appending(path: "Documents")
        if isDir(d) { folders.append(d) }
      }
      add(CloudRoot(provider: .iCloud, kind: .iCloud, title: CloudProvider.iCloud.title, folders: folders))
    }

    // File Provider domains: GoogleDrive-…, OneDrive-…, Dropbox, Box-….
    let storage = home.appending(path: "Library/CloudStorage")
    for name in ((try? fm.contentsOfDirectory(atPath: storage.path)) ?? []).sorted() where !name.hasPrefix(".") {
      let u = storage.appending(path: name)
      guard isDir(u) else { continue }
      let p = CloudProvider.of(domainFolder: name)
      add(CloudRoot(provider: p, kind: .fileProvider, title: Self.title(p, domainFolder: name), folders: [u]))
    }

    // Dropbox's own client records its folders in ~/.dropbox/info.json ({"personal": {"path": …}, "business": …}).
    for (account, path) in Self.dropboxFolders(home.appending(path: ".dropbox/info.json")) {
      let u = URL(fileURLWithPath: path)
      guard isDir(u) else { continue }
      add(CloudRoot(provider: .dropbox, kind: .legacy, title: "Dropbox (\(account.capitalized))", folders: [u]))
    }
    let oldDropbox = home.appending(path: "Dropbox")
    if isDir(oldDropbox) { add(CloudRoot(provider: .dropbox, kind: .legacy, title: "Dropbox", folders: [oldDropbox])) }

    // Google Drive before File Provider: Backup and Sync's ~/Google Drive, Drive for desktop's GoogleDrive volume.
    var google = [home.appending(path: "Google Drive")]
    if let v = volumes { google.append(v.appending(path: "GoogleDrive")) }
    for u in google where isDir(u) { add(CloudRoot(provider: .googleDrive, kind: .legacy, title: "Google Drive", folders: [u])) }
    return out
  }

  /// "OneDrive-Personal" → "OneDrive (Personal)"; "Dropbox" → "Dropbox".
  static func title(_ p: CloudProvider, domainFolder name: String) -> String {
    guard let dash = name.firstIndex(of: "-") else { return p == .other ? name : p.title }
    let suffix = name[name.index(after: dash)...]
    let base = p == .other ? String(name[..<dash]) : p.title
    return suffix.isEmpty ? base : "\(base) (\(suffix))"
  }

  static func dropboxFolders(_ info: URL) -> [(String, String)] {
    guard let data = try? Data(contentsOf: info),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
    return obj.keys.sorted().compactMap { k in ((obj[k] as? [String: Any])?["path"] as? String).map { (k, $0) } }
  }

  static func key(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path }

  private func isDir(_ u: URL) -> Bool {
    var d: ObjCBool = false
    return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
  }
}

/// The extended attributes that keep an item out of Cloud Files: files the user asked to keep
/// downloaded (pinned) and the special items cloud services must manage themselves.
public enum CloudItemGuard {
  /// `com.apple.fileprovider.pinned`, `…pinned#P`, `…pinned#PX`.
  static let pinnedPrefix = "com.apple.fileprovider.pinned"
  static let refusedPrefixes = ["com.apple.file-provider-domain-id", "com.apple.fileprovider.detached#", "com.apple.icloud.desktop"]

  public static func isProtected(names: [String]) -> Bool {
    names.contains { n in n.hasPrefix(pinnedPrefix) || refusedPrefixes.contains { n.hasPrefix($0) } }
  }

  public static func isProtected(_ url: URL) -> Bool { isProtected(names: attributeNames(url)) }

  /// The item's extended attribute names, without following a symlink.
  public static func attributeNames(_ url: URL) -> [String] {
    url.withUnsafeFileSystemRepresentation { p -> [String] in
      guard let p else { return [] }
      let len = listxattr(p, nil, 0, XATTR_NOFOLLOW)
      guard len > 0 else { return [] }
      var buf = [CChar](repeating: 0, count: len)
      let n = listxattr(p, &buf, len, XATTR_NOFOLLOW)
      guard n > 0 else { return [] }
      return buf[..<n].split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    }
  }
}

/// Whether a file's contents are on this Mac.
public enum CloudStatus {
  /// SF_DATALESS: the file is a placeholder; its contents are in the cloud.
  static let datalessFlag: UInt32 = 0x4000_0000

  public static func isDataless(_ url: URL) -> Bool {
    var st = stat()
    guard lstat(url.path, &st) == 0 else { return false }
    return st.st_flags & datalessFlag != 0
  }

  /// true when only the cloud has the contents, false when downloaded, nil when this cannot tell.
  /// iCloud asks the ubiquity status; File Provider and other folders look at SF_DATALESS.
  public static func isCloudOnly(_ url: URL, kind: CloudRoot.Kind) -> Bool? {
    if kind == .iCloud, let s = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus {
      return s == .notDownloaded
    }
    var d: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &d) else { return nil }
    return d.boolValue ? nil : isDataless(url)
  }

  /// Runs `body` with this thread barred from downloading dataless files, so a scan never pulls
  /// anything from the cloud.
  public static func withoutMaterializing<T>(_ body: () -> T) -> T {
    let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, scope = IOPOL_SCOPE_THREAD
    let old = getiopolicy_np(type, scope)
    _ = setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    defer { if old >= 0 { _ = setiopolicy_np(type, scope, old) } }
    return body()
  }
}

/// One file (or package) in a synced folder.
public struct CloudFile: Hashable, Sendable {
  public let url: URL
  /// The file's full size.
  public let logical: Int64
  /// What it takes on this Mac (0 when only the cloud has it).
  public let onDisk: Int64
  public let isLocal: Bool
  public let modified: Date?
  public let accessed: Date?

  public var isLarge: Bool { logical > CloudScanner.largeThreshold }
}

public struct CloudScan: Sendable {
  public let root: CloudRoot
  public var files: [CloudFile] = []
  /// Items left out because they are pinned or managed by the service.
  public var protectedCount = 0
  public var logical: Int64 { files.reduce(0) { $0 + $1.logical } }
  public var onDisk: Int64 { files.reduce(0) { $0 + $1.onDisk } }
  public var largeCount: Int { files.filter(\.isLarge).count }
  /// Share (0–1) of the account's files, by size, that have a copy on this Mac.
  public var localShare: Double {
    let all = logical
    return all == 0 ? 0 : Double(files.filter(\.isLocal).reduce(0) { $0 + $1.logical }) / Double(all)
  }

  /// Past this local share the Locally Synced card turns into a warning.
  public static let warnShare = 0.5
  /// N for "Over N% of Cloud Files Are Stored on Your Mac" (rounded down to tens), or nil below `warnShare`.
  public static func overSyncedPercent(_ share: Double) -> Int? {
    guard share > warnShare else { return nil }
    return min(90, Int(share * 10) * 10)
  }
}

/// Lists a provider's files. Packages count as one item; hidden files, .DS_Store and aliases are skipped.
public struct CloudScanner: Sendable {
  /// 50 MiB: files above it are flagged as large.
  public static let largeThreshold: Int64 = 50 << 20

  /// Tests replace this to mark files as cloud-only; nil falls back to the size on disk.
  public var cloudOnly: @Sendable (URL, CloudRoot.Kind) -> Bool? = { CloudStatus.isCloudOnly($0, kind: $1) }
  public var isProtected: @Sendable (URL) -> Bool = { CloudItemGuard.isProtected($0) }
  public var isCancelled: @Sendable () -> Bool = { false }

  public init() {}

  static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey,
                                       .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey, .contentAccessDateKey]

  public func scan(_ root: CloudRoot) -> CloudScan {
    CloudStatus.withoutMaterializing {
      var out = CloudScan(root: root)
      for folder in root.folders { walk(folder, root, &out) }
      out.files.sort { $0.logical > $1.logical }
      return out
    }
  }

  private func walk(_ folder: URL, _ root: CloudRoot, _ out: inout CloudScan) {
    guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Self.keys,
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { return }
    var n = 0
    // realpath, not resolvingSymlinksInPath: Foundation strips "/private" again, which would hide the mismatch.
    let base = folder.standardizedFileURL.path
    let resolvedBase = realpath(base, nil).map { p in defer { free(p) }; return String(cString: p) } ?? base
    for case let found as URL in e {
      n += 1
      if n % 1024 == 0, isCancelled() { break }
      let url = Self.underRoot(found, base: base, resolvedBase: resolvedBase)
      guard let v = try? url.resourceValues(forKeys: Set(Self.keys)), v.isSymbolicLink != true, url.lastPathComponent != ".DS_Store" else { continue }
      let isDir = v.isDirectory == true
      let isPackage = isDir && v.isPackage == true
      if v.isAliasFile == true && !isDir { continue }
      if isProtected(url) {
        out.protectedCount += 1
        if isDir { e.skipDescendants() }
        continue
      }
      // A folder whose listing is still in the cloud: opening it would download the listing.
      if isDir && !isPackage {
        if CloudStatus.isDataless(url) { e.skipDescendants() }
        continue
      }
      ScanProgress.shared.report(url)
      let sizes = isPackage ? Self.packageSizes(url) : (Int64(v.fileSize ?? 0), Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0))
      let local = !(cloudOnly(url, root.kind) ?? (sizes.1 == 0 && sizes.0 > 0))
      out.files.append(CloudFile(url: url, logical: sizes.0, onDisk: local ? sizes.1 : 0, isLocal: local,
                                 modified: v.contentModificationDate, accessed: v.contentAccessDate))
    }
  }

  /// The enumerator can return symlink-resolved URLs (`/private/var/…` for a root under `/var/…`); keep every
  /// file under the root as it was given, so selections and lookups built from the root match the results.
  static func underRoot(_ url: URL, base: String, resolvedBase: String) -> URL {
    let p = url.path
    guard base != resolvedBase, !p.hasPrefix(base + "/"), p.hasPrefix(resolvedBase + "/") else { return url }
    return URL(fileURLWithPath: base + p.dropFirst(resolvedBase.count), isDirectory: url.hasDirectoryPath)
  }

  /// (logical, on disk) of everything inside a package.
  static func packageSizes(_ url: URL) -> (Int64, Int64) {
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return (0, 0) }
    var logical: Int64 = 0, disk: Int64 = 0
    for case let c as URL in e {
      guard let v = try? c.resourceValues(forKeys: Set(keys)), v.isDirectory != true, v.isSymbolicLink != true else { continue }
      logical += Int64(v.fileSize ?? 0)
      disk += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
    }
    return (logical, disk)
  }
}

/// Turns scans into review groups: per provider, Large Files then Other.
public enum CloudFiles {
  /// Item categories. Only `downloaded` items can have their local copy removed.
  public static let downloaded = "Downloaded"
  public static let cloudOnly = "In the Cloud Only"
  /// A full copy kept by an older client; it cannot be removed while keeping the cloud copy.
  public static let fullCopy = "Full Local Copy"

  public static func scan(home: URL, volumes: URL? = nil, scanner: CloudScanner = CloudScanner()) -> [CloudScan] {
    CloudLocator(home: home, volumes: volumes).roots().map(scanner.scan)
  }

  public static func groups(_ scans: [CloudScan]) -> [ScanGroup] {
    scans.flatMap { s -> [ScanGroup] in
      let detail = "\(ByteFormat.string(s.onDisk)) on this Mac of \(ByteFormat.string(s.logical))"
      let large = s.files.filter(\.isLarge).map { item($0, s.root) }
      let other = s.files.filter { !$0.isLarge }.map { item($0, s.root) }
      return (large.isEmpty ? [] : [ScanGroup(title: "\(s.root.title): Large Files", symbol: s.root.provider.symbol, detail: detail, items: large)])
        + (other.isEmpty ? [] : [ScanGroup(title: "\(s.root.title): Other", symbol: s.root.provider.symbol, detail: detail, items: other)])
    }
  }

  public static func item(_ f: CloudFile, _ root: CloudRoot) -> ScanItem {
    let category = !f.isLocal ? cloudOnly : root.canEvict ? downloaded : fullCopy
    let note = f.isLocal ? "\(ByteFormat.string(f.onDisk)) on this Mac" : "Not on this Mac"
    return ScanItem(url: f.url, size: f.logical, category: category, modified: f.modified, accessed: f.accessed, note: note)
  }

  /// A one-line summary for the tile.
  public static func note(_ scans: [CloudScan]) -> String {
    if scans.isEmpty { return "No iCloud Drive, Google Drive, OneDrive or Dropbox folders on this Mac." }
    let parts = scans.map { "\($0.root.title): \(ByteFormat.string($0.onDisk)) on this Mac of \(ByteFormat.string($0.logical))" }
    let kept = scans.reduce(0) { $0 + $1.protectedCount }
    return parts.joined(separator: " · ") + (kept > 0 ? " · \(kept) kept-downloaded \(kept == 1 ? "item" : "items") left out" : "")
  }
}

/// Removes local copies while the cloud keeps the files.
public struct CloudEvictor: Sendable {
  /// Returns nil on success or a reason it failed.
  public typealias Method = @Sendable (URL) -> String?

  public struct Result: Sendable {
    public var evicted: [URL] = []
    public var failed: [(URL, String)] = []
    public var freed: Int64 = 0
  }

  /// Tried in order until one succeeds.
  public var methods: [Method]
  /// Bytes the item takes on this Mac (to report what was freed).
  public var onDisk: @Sendable (URL) -> Int64 = { FileSizer.size(of: $0) }

  public init(methods: [Method]) { self.methods = methods }

  /// FileManager's eviction (iCloud and File Provider), then the File Provider manager, then a
  /// command-line tool when this macOS has one that can evict.
  public static let standard = CloudEvictor(methods: [ubiquitous, fileProviderManager, commandLine])

  public func evict(_ urls: [URL]) -> Result {
    var r = Result()
    for url in urls {
      let before = onDisk(url)
      var last = "This item can't be removed from this Mac alone."
      var done = false
      for m in methods {
        if let e = m(url) { last = e } else { done = true; break }
      }
      if done { r.evicted.append(url); r.freed += max(0, before - onDisk(url)) } else { r.failed.append((url, last)) }
    }
    return r
  }

  static let ubiquitous: Method = { url in
    do { try FileManager.default.evictUbiquitousItem(at: url); return nil } catch { return error.localizedDescription }
  }

  /// NSFileProviderManager.evictItem works only for a domain this app may manage; elsewhere it fails and the next method runs.
  static let fileProviderManager: Method = { url in
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var failure: String? = "No File Provider domain for this item."
    NSFileProviderManager.getIdentifierForUserVisibleFile(at: url) { id, domainID, error in
      guard let id, let domainID, error == nil,
            let manager = NSFileProviderManager(for: NSFileProviderDomain(identifier: domainID, displayName: "")) else {
        failure = error?.localizedDescription ?? failure; sem.signal(); return
      }
      manager.evictItem(identifier: id) { e in failure = e?.localizedDescription; sem.signal() }
    }
    return sem.wait(timeout: .now() + 20) == .timedOut ? "Timed out" : failure
  }

  /// `brctl evict` / `fileproviderctl evict`, on systems whose tools still offer it.
  static let commandLine: Method = { url in
    for tool in ["/usr/bin/brctl", "/usr/bin/fileproviderctl"] where CloudEvictor.supportsEvict(tool) {
      if run(tool, ["evict", url.path]) == 0 { return nil }
    }
    return "No tool on this Mac can remove the local copy."
  }

  static func supportsEvict(_ tool: String) -> Bool {
    guard FileManager.default.isExecutableFile(atPath: tool) else { return false }
    var out = ""
    _ = run(tool, ["help"], output: &out)
    return out.range(of: #"(?m)^\s*evict\b"#, options: .regularExpression) != nil
  }

  @discardableResult
  static func run(_ tool: String, _ args: [String]) -> Int32 { var o = ""; return run(tool, args, output: &o) }

  static func run(_ tool: String, _ args: [String], output: inout String) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe; p.standardError = pipe
    guard (try? p.run()) != nil else { return -1 }
    output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return p.terminationStatus
  }
}


// MARK: Accounts

/// One cloud account Sweep can scan: a service's synced folders on this Mac and the account they belong to.
/// Sweep reaches an account only through its folders on this Mac (iCloud through Apple, the others through
/// their desktop apps), never through the web.
public struct CloudAccount: Hashable, Sendable, Identifiable {
  public let root: CloudRoot
  /// The account's email or name ("[EMAIL]", "Personal").
  public let name: String

  public init(root: CloudRoot, name: String) { self.root = root; self.name = name }

  /// "iCloud:/Users/me/Library/Mobile Documents/com~apple~CloudDocs".
  public var id: String { "\(root.provider.rawValue):\(root.folders.first?.path ?? root.title)" }
  public var provider: CloudProvider { root.provider }

  /// The service named in an account id, for the scanning headline before any scan has run.
  public static func provider(ofID id: String) -> CloudProvider? {
    id.split(separator: ":", maxSplits: 1).first.flatMap { CloudProvider(rawValue: String($0)) }
  }
}

extension CloudLocator {
  /// Every account with synced folders on this Mac, iCloud first.
  public func accounts() -> [CloudAccount] {
    roots().map { CloudAccount(root: $0, name: Self.accountName($0, home: home)) }
  }

  static func accountName(_ r: CloudRoot, home: URL) -> String {
    if r.provider == .iCloud { return appleID(home: home) ?? NSUserName() }
    if let a = r.title.firstIndex(of: "("), let b = r.title.lastIndex(of: ")"), a < b {
      return String(r.title[r.title.index(after: a)..<b])
    }
    return r.title
  }

  /// The Apple Account this Mac is signed in with, as System Settings records it.
  public static func appleID(home: URL) -> String? {
    let plist = home.appending(path: "Library/Preferences/MobileMeAccounts.plist")
    guard let d = NSDictionary(contentsOf: plist) as? [String: Any],
          let accounts = d["Accounts"] as? [[String: Any]] else { return nil }
    return accounts.lazy.compactMap { $0["AccountID"] as? String }.first { !$0.isEmpty }
  }
}

// MARK: Map

/// An account's files as a folder tree for Cloud Files' map. Sizes are the files' full sizes; a file only
/// in the cloud, and a folder that holds only such files, are marked as in the cloud.
public enum CloudTree {
  final class Box {
    let url: URL
    var title: String?
    var files: [CloudFile] = []
    var folders: [String: Box] = [:]
    init(_ url: URL, title: String? = nil) { self.url = url; self.title = title }
  }

  public static func build(_ scan: CloudScan) -> SizeNode {
    let folders = scan.root.folders
    let top = Box(folders.first ?? URL(fileURLWithPath: "/"), title: scan.root.provider.shortTitle)
    var bases: [(path: String, box: Box)] = []
    for (i, f) in folders.enumerated() {
      if i == 0 { bases.append((f.standardizedFileURL.path, top)); continue }
      // iCloud keeps each app's files in its own container; Finder shows them as folders named after the app.
      let b = Box(f, title: appFolderName(f))
      top.folders[f.path] = b
      bases.append((f.standardizedFileURL.path, b))
    }
    for file in scan.files {
      let path = file.url.standardizedFileURL.path
      guard let base = bases.filter({ path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else { continue }
      let parts = path.dropFirst(base.path.count + 1).split(separator: "/").map(String.init)
      var box = base.box
      var url = URL(fileURLWithPath: base.path)
      for part in parts.dropLast() {
        url = url.appending(path: part)
        if let next = box.folders[part] { box = next } else { let next = Box(url); box.folders[part] = next; box = next }
      }
      box.files.append(file)
    }
    return node(top)
  }

  static func node(_ b: Box) -> SizeNode {
    let kids = b.folders.values.map(node).filter { !$0.children.isEmpty }
      + b.files.map { SizeNode(url: $0.url, size: $0.logical, isFolder: false, children: [], isCloud: !$0.isLocal) }
    let size = kids.reduce(Int64(0)) { $0 + $1.size }
    return SizeNode(url: b.url, size: size, isFolder: true, children: kids.sorted { $0.size > $1.size },
                    isCloud: !kids.isEmpty && kids.allSatisfy(\.isCloud), title: b.title)
  }

  /// ".../iCloud~com~apple~Pages/Documents" → "Pages".
  static func appFolderName(_ documents: URL) -> String {
    let container = documents.deletingLastPathComponent()
    let raw = container.lastPathComponent
    let shown = FileManager.default.displayName(atPath: container.path)
    if shown != raw, !shown.isEmpty { return shown }
    return raw.split(separator: "~").last.map(String.init) ?? raw
  }

  /// The files under some chosen entries of the map (each entry itself when it is a file).
  public static func files(under nodes: [SizeNode]) -> [SizeNode] {
    nodes.flatMap { $0.isFolder ? files(under: $0.children) : [$0] }
  }
}
