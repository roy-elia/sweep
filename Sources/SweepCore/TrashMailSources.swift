import Foundation
import SQLite3

/// Every trash bin Sweep lists: the user's Trash, the Trash of each mounted disk, the iCloud Drive
/// trashes and the trashes cloud-sync apps keep under ~/Library/CloudStorage. One group per bin.
public struct TrashBinScanner: Sendable {
  public let locations: Locations
  public let uid: uid_t
  /// Disks to look on. nil reads the mounted volumes (only when `locations` is the real Mac).
  public let volumes: [URL]?

  public init(locations: Locations, uid: uid_t = getuid(), volumes: [URL]? = nil) {
    self.locations = locations; self.uid = uid; self.volumes = volumes
  }

  static let fileProviderTrashAttribute = "com.apple.fileprovider.trash"

  public func scan(isCancelled: @escaping @Sendable () -> Bool = { false }) -> [ScanGroup] {
    var groups: [ScanGroup] = []
    var seen = Set<String>()
    func add(_ title: String, _ symbol: String, _ detail: String, _ folder: URL) {
      if isCancelled() { return }
      let key = folder.resolvingSymlinksInPath().path
      guard seen.insert(key).inserted else { return }
      let items = Self.entries(of: folder)
      guard !items.isEmpty else { return }
      var name = title, n = 2
      while groups.contains(where: { $0.title == name }) { name = "\(title) \(n)"; n += 1 }
      groups.append(ScanGroup(title: name, symbol: symbol, detail: detail, items: items.sorted { $0.size > $1.size }))
    }

    add("Trash", "trash", "Items in your Trash.", locations.home.appending(path: ".Trash"))

    let lib = locations.home.appending(path: "Library")
    let docs = lib.appending(path: "Mobile Documents")
    let cloud = lib.appending(path: "CloudStorage")
    // The three places iCloud Drive keeps its trash (usually one folder reached by different paths).
    for p in [docs.appending(path: "com~apple~CloudDocs/.Trash"), cloud.appending(path: "iCloudDrive/.Trash"), docs.appending(path: ".Trash")] {
      add("iCloud Drive Trash", "icloud", "Files deleted from iCloud Drive.", p)
    }
    for c in FileSizer.children(of: docs).sorted(by: { $0.path < $1.path }) where c.lastPathComponent != "com~apple~CloudDocs" {
      let app = c.lastPathComponent.split(separator: "~").last.map(String.init) ?? c.lastPathComponent
      add("iCloud \(app) Trash", "icloud", "Files deleted from \(app) in iCloud.", c.appending(path: "Documents/.Trash"))
    }
    for c in FileSizer.children(of: cloud).sorted(by: { $0.path < $1.path }) {
      let trash = c.appending(path: ".Trash")
      guard Self.isFileProviderTrash(trash) else { continue }
      add("\(c.lastPathComponent) Trash", "externaldrive.badge.icloud", "Files deleted from \(c.lastPathComponent).", trash)
    }

    for v in volumes ?? (locations.systemLibrary == nil ? [] : Self.mountedVolumes()) {
      let name = v.lastPathComponent
      add("\(name) Trash", "externaldrive", "Your Trash on \(name).", v.appending(path: ".Trashes/\(uid)"))
    }
    return groups
  }

  /// Top-level entries of a bin: one item each, hidden Finder bookkeeping skipped.
  static func entries(of folder: URL) -> [ScanItem] {
    FileSizer.children(of: folder).compactMap { u in
      let name = u.lastPathComponent
      // The Trash's own .DS_Store counts ("16.4 KB of Trash Folders Found" for an empty Trash).
      if name == ".localized" { return nil }
      let d = FileSizer.dates(u)
      return ScanItem(url: u, size: FileSizer.size(of: u), category: "Trash", modified: d.modified, accessed: d.accessed)
    }
  }

  /// A real folder (not a link) that the file provider marked as its trash.
  static func isFileProviderTrash(_ url: URL) -> Bool {
    var st = stat()
    guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
    return getxattr(url.path, fileProviderTrashAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
  }

  /// What removing ticked Trash items did: bytes and paths gone, and the items that stayed with why.
  public struct Removal: Sendable {
    public var freed: Int64 = 0
    public var removed: [URL] = []
    public var failed: [(URL, String)] = []
  }

  /// True for a top-level entry of a trash bin: the parent is a `.Trash` folder or a `.Trashes/<uid>` folder.
  /// Nothing else is ever deleted by `remove`.
  public static func isBinEntry(_ url: URL) -> Bool {
    let name = url.lastPathComponent, parent = url.deletingLastPathComponent()
    guard !name.isEmpty, name != ".", name != "..", !url.path.contains("/../") else { return false }
    return parent.lastPathComponent == ".Trash" || parent.deletingLastPathComponent().lastPathComponent == ".Trashes"
  }

  /// Deletes the given bin entries for good (the user ticked them and confirmed), and only those: the rest of
  /// every bin stays. A locked item is unlocked and tried again. `sizes` gives each item's size for the total.
  public static func remove(_ urls: [URL], sizes: [URL: Int64]) -> Removal {
    var r = Removal()
    let fm = FileManager.default
    for u in urls {
      guard isBinEntry(u) || MailScanner.isMailTrashEntry(u) else { r.failed.append((u, "Not in a Trash bin.")); continue }
      guard fm.fileExists(atPath: u.path) || LockedItemTrash.isLink(u) else { r.removed.append(u); continue }
      do {
        do { try fm.removeItem(at: u) } catch { unlock(u); try fm.removeItem(at: u) }
        r.removed.append(u); r.freed += sizes[u] ?? 0
      } catch {
        r.failed.append((u, (error as NSError).localizedDescription))
      }
    }
    return r
  }

  /// Clears the user-immutable flag on an item and everything inside it (links are not followed).
  static func unlock(_ url: URL) {
    _ = lchflags(url.path, 0)
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: []) else { return }
    for case let c as URL in e { _ = lchflags(c.path, 0) }
  }

  /// True when nothing but `left` is still listed in any bin: only then may the whole Trash be emptied to
  /// finish items Sweep could not delete itself, since nothing the user left unticked would go with them.
  public func onlyLeft(_ left: Set<URL>) -> Bool {
    let still = Set(scan().flatMap(\.items).map { $0.url.standardizedFileURL })
    return still.isSubset(of: Set(left.map(\.standardizedFileURL)))
  }

  /// Local, browsable, writable volumes mounted under /Volumes.
  static func mountedVolumes() -> [URL] {
    let keys: [URLResourceKey] = [.volumeIsBrowsableKey, .volumeIsLocalKey, .volumeIsReadOnlyKey]
    let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
    return vols.filter { u in
      guard u.path.lowercased().hasPrefix("/volumes/"), let v = try? u.resourceValues(forKeys: Set(keys)) else { return false }
      return v.volumeIsBrowsable == true && v.volumeIsLocal == true && v.volumeIsReadOnly != true
    }
  }
}

/// What Mail keeps on disk that can go: attachment copies of server-backed accounts, the local
/// copy of messages in their Trash mailbox, and files Mail saved to its Downloads folders.
public struct MailScanner: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  static let trashMailboxNames: Set<String> = ["trash", "deleted messages", "deleted items", "bin", "deleted"]

  public struct Result: Sendable { public var groups: [ScanGroup]; public var preselect: Set<URL> }

  /// Mail's own files. The Trash mailboxes' messages are Trash Folders' "Mail Trashes", so they
  /// are left out unless `includeTrash` asks for them.
  public func scan(includeTrash: Bool = false, isCancelled: @escaping @Sendable () -> Bool = { false }) -> Result {
    var groups: [ScanGroup] = []
    var preselect = Set<URL>()
    var attachments: [ScanItem] = [], trash: [ScanItem] = []
    for account in accountFolders() where !isCancelled() {
      let (a, t) = Self.scanAccount(account, isCancelled: isCancelled)
      attachments += a; trash += t
    }
    if !includeTrash { trash = [] }
    preselect.formUnion(attachments.map(\.url)); preselect.formUnion(trash.map(\.url))
    if !attachments.isEmpty {
      groups.append(ScanGroup(title: "Mail Attachments", symbol: "paperclip", detail: "Copies of attachments stored in your mail accounts. Mail downloads them again when needed.",
                              items: attachments.sorted { $0.size > $1.size }))
    }
    if !trash.isEmpty {
      groups.append(ScanGroup(title: "Mail Trash", symbol: "trash", detail: "Messages in each account's Trash mailbox, with their attachments.", items: trash.sorted { $0.size > $1.size }))
    }
    let (downloads, unmodified) = downloads()
    if !downloads.isEmpty {
      groups.append(ScanGroup(title: "Mail Downloads", symbol: "arrow.down.doc", detail: "Attachments Mail saved when you opened them. Files you edited are not ticked.",
                              items: downloads.sorted { $0.size > $1.size }))
      preselect.formUnion(unmodified)
    }
    return Result(groups: groups, preselect: preselect)
  }

  /// The messages in each account's Trash mailbox, with their attachments: Trash Folders' "Mail Trashes" group.
  public func trashGroup(isCancelled: @escaping @Sendable () -> Bool = { false }) -> ScanGroup? {
    var items: [ScanItem] = []
    for account in accountFolders() where !isCancelled() {
      items += Self.scanAccount(account, attachments: false, isCancelled: isCancelled).trash
    }
    guard !items.isEmpty else { return nil }
    return ScanGroup(title: "Mail Trashes", symbol: "envelope", detail: "Messages in each mail account's Trash mailbox, with their attachments.",
                     items: items.sorted { $0.size > $1.size })
  }

  /// True for a message file or a message's attachment folder inside a Trash mailbox under ~/Library/Mail.
  public static func isMailTrashEntry(_ url: URL) -> Bool {
    guard !url.path.contains("/../") else { return false }
    let parts = url.standardizedFileURL.pathComponents
    guard let mail = parts.lastIndex(of: "Mail"), mail > 0, parts[mail - 1] == "Library",
          parts.dropFirst(mail + 1).contains(where: { isTrashMailbox(URL(fileURLWithPath: $0)) }) else { return false }
    return ["emlx", "emlxpart"].contains(url.pathExtension) || url.deletingLastPathComponent().lastPathComponent == "Attachments"
  }

  // MARK: Accounts

  var mailRoot: URL { locations.home.appending(path: "Library/Mail") }

  /// The version folder: the one Mail last used, else the highest V<n>.
  func versionFolder() -> URL? {
    if let data = try? Data(contentsOf: mailRoot.appending(path: "PersistenceInfo.plist")),
       let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
       let name = plist["LastUsedVersionDirectoryName"] as? String, !name.contains("/") {
      let u = mailRoot.appending(path: name)
      if FileManager.default.fileExists(atPath: u.path) { return u }
    }
    let versions = FileSizer.children(of: mailRoot).compactMap { u -> (Int, URL)? in
      let n = u.lastPathComponent
      guard n.hasPrefix("V"), let v = Int(n.dropFirst()) else { return nil }
      return (v, u)
    }
    return versions.max { $0.0 < $1.0 }?.1
  }

  /// Account folders of enabled IMAP and iCloud accounts; every account folder if the account list cannot be read.
  func accountFolders() -> [URL] {
    guard let version = versionFolder() else { return [] }
    let folders = FileSizer.children(of: version).filter {
      (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.lastPathComponent != "MailData" && !$0.lastPathComponent.hasPrefix(".")
    }
    guard let enabled = Self.enabledMailAccounts(database: locations.home.appending(path: "Library/Accounts/Accounts4.sqlite")) else { return folders }
    return folders.filter { enabled.contains($0.lastPathComponent) }
  }

  /// Identifiers of active accounts whose type is IMAP (this covers iCloud mail). nil if the database cannot be read.
  static func enabledMailAccounts(database: URL) -> Set<String>? {
    var db: OpaquePointer?
    guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
    defer { sqlite3_close(db) }
    let sql = "SELECT a.ZIDENTIFIER FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON t.Z_PK = a.ZACCOUNTTYPE WHERE a.ZACTIVE = 1 AND t.ZIDENTIFIER LIKE '%IMAP%'"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }
    var ids = Set<String>()
    while sqlite3_step(stmt) == SQLITE_ROW {
      if let c = sqlite3_column_text(stmt, 0) { ids.insert(String(cString: c)) }
    }
    return ids
  }

  // MARK: Attachments and trash

  static func isTrashMailbox(_ url: URL) -> Bool {
    url.pathExtension == "mbox" && trashMailboxNames.contains(url.deletingPathExtension().lastPathComponent.lowercased())
  }

  static func scanAccount(_ account: URL, attachments wantAttachments: Bool = true, isCancelled: () -> Bool) -> (attachments: [ScanItem], trash: [ScanItem]) {
    var attachments: [ScanItem] = [], trash: [ScanItem] = []
    let fm = FileManager.default
    guard let e = fm.enumerator(at: account, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles]) else { return ([], []) }
    var n = 0
    for case let url as URL in e {
      n += 1
      if n % 512 == 0, isCancelled() { break }
      let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      if !isDir {
        continue
      }
      if isTrashMailbox(url) {
        trash += trashMessages(in: url)
        e.skipDescendants()
      } else if url.lastPathComponent.lowercased() == "attachments" {
        if wantAttachments { attachments += attachmentFiles(in: url) }
        e.skipDescendants()
      }
    }
    return (attachments, trash)
  }

  /// Every file under an Attachments folder; a package counts as one item.
  static func attachmentFiles(in folder: URL) -> [ScanItem] {
    var out: [ScanItem] = []
    guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    for case let u as URL in e {
      let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
      if v?.isDirectory == true && v?.isPackage != true { continue }
      let d = FileSizer.dates(u)
      out.append(ScanItem(url: u, size: FileSizer.size(of: u), category: "Mail Attachments", modified: d.modified, accessed: d.accessed))
    }
    return out
  }

  /// The .emlx and .emlxpart files of a Trash mailbox, plus each message's Attachments/<id> folder.
  static func trashMessages(in mailbox: URL) -> [ScanItem] {
    var out: [ScanItem] = []
    guard let e = FileManager.default.enumerator(at: mailbox, includingPropertiesForKeys: nil, options: []) else { return [] }
    var folders = Set<String>()
    for case let u as URL in e where ["emlx", "emlxpart"].contains(u.pathExtension) {
      let d = FileSizer.dates(u)
      out.append(ScanItem(url: u, size: FileSizer.size(of: u), category: "Mail Trash", modified: d.modified, accessed: d.accessed))
      let id = String(u.lastPathComponent.split(separator: ".").first ?? "")
      let att = u.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Attachments/\(id)")
      if !id.isEmpty, folders.insert(att.path).inserted, FileManager.default.fileExists(atPath: att.path) {
        let size = FileSizer.size(of: att)
        if size > 0 { out.append(ScanItem(url: att, size: size, category: "Mail Trash", modified: FileSizer.dates(att).modified)) }
      }
    }
    return out
  }

  // MARK: Downloads

  /// Items in both Mail Downloads folders, and the ones never edited (created and modified at the same moment).
  func downloads() -> (items: [ScanItem], unmodified: Set<URL>) {
    let lib = locations.home.appending(path: "Library")
    var items: [ScanItem] = [], unmodified = Set<URL>()
    var folders = [lib.appending(path: "Mail Downloads")]
    // Mail's container is guarded by macOS: without Full Disk Access reading it waits on a prompt.
    if ThreatScanner.hasFullDiskAccess(home: locations.home) {
      folders.append(lib.appending(path: "Containers/com.apple.mail/Data/Library/Mail Downloads"))
    }
    for folder in folders {
      for u in FileSizer.children(of: folder) where u.lastPathComponent != ".DS_Store" && u.lastPathComponent != ".localized" {
        let v = try? u.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .contentAccessDateKey])
        items.append(ScanItem(url: u, size: FileSizer.size(of: u), category: "Mail Downloads", modified: v?.contentModificationDate, accessed: v?.contentAccessDate))
        if let c = v?.creationDate, let m = v?.contentModificationDate, abs(c.timeIntervalSince(m)) < 0.001 { unmodified.insert(u) }
      }
    }
    return (items.filter { $0.size > 0 }, unmodified)
  }
}
