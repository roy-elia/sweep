import Foundation

/// Finds files that are safe to move to the Trash: caches, logs, developer leftovers,
/// Mail downloads, the Trash itself, unreadable preference files and login items whose
/// program no longer exists. Apple's own caches are listed but never preselected.
public struct JunkScanner: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  /// The groups the System Junk tile shows.
  public static let systemJunkTitles: Set<String> = ["User Caches", "System Caches", "User Logs", "System Logs", "iOS Device Backups",
                                                     "Deleted Users", "Xcode Junk", "Broken Preferences", "Orphaned Login Items",
                                                     "Language Files", "Document Versions"]

  /// Groups listed even when nothing was found, so the review shows every place that was checked.
  public static let alwaysListed: Set<String> = systemJunkTitles

  /// Logs this small are not worth listing.
  static let minimumLogSize: Int64 = 10 * 1024

  /// Caches some apps keep outside ~/Library/Caches. Paths are relative to the home folder;
  /// a component ending in `*` matches any folder whose name starts with what comes before it.
  /// `media`: the folder may hold the only copy of received pictures and videos, so it starts unticked.
  struct AppCache: Sendable {
    let app: String; let pattern: String; var media = true
  }
  static let appCaches: [AppCache] = [
    AppCache(app: "Telegram", pattern: "Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/*/account-*/postbox/media"),
    AppCache(app: "Telegram Desktop", pattern: "Library/Application Support/Telegram Desktop/tdata/user_data/cache"),
    AppCache(app: "Telegram Desktop", pattern: "Library/Application Support/Telegram Desktop/tdata/user_data/media_cache"),
    AppCache(app: "Telegram Desktop", pattern: "Library/Containers/org.telegram.desktop/Data/Library/Application Support/Telegram Desktop/tdata/user_data/cache"),
    AppCache(app: "Telegram Desktop", pattern: "Library/Containers/org.telegram.desktop/Data/Library/Application Support/Telegram Desktop/tdata/user_data/media_cache"),
    AppCache(app: "WeChat", pattern: "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/*/*/Message/MessageTemp"),
    AppCache(app: "Tencent Video", pattern: "Library/Containers/com.tencent.tenvideo/Data/Library/Application Support/Download/video"),
    AppCache(app: "QQ Music", pattern: "Library/Containers/com.tencent.QQMusicMac/Data/Library/Application Support/QQMusicMac/iMusic"),
    AppCache(app: "Youku", pattern: "Library/Containers/com.youku.mac/Data/Documents/YTCORE_PLAYER_CACHE"),
    AppCache(app: "Adobe Premiere Pro", pattern: "Library/Application Support/Adobe/Common/Media Cache Files"),
    AppCache(app: "Spotify", pattern: "Library/Application Support/Spotify/PersistentCache/Storage"),
    // Discord keeps its web cache in Application Support; only plain cache, so it is ticked.
    AppCache(app: "Discord", pattern: "Library/Application Support/discord/Cache", media: false),
    // Photos' desktop cache folder; what it holds is not documented, so it starts unticked.
    AppCache(app: "Photos", pattern: "Library/Containers/com.apple.Photos/Data/Library/Application Support/Photos Desktop/0"),
  ]

  /// Caches macOS keeps using (maps, iCloud sync, Dock icons). They come straight back, so they are not listed.
  static let notListedCaches: Set<String> = ["CloudKit", "GeoServices", "com.apple.dock.iconcache"]

  /// Folder names in ~/Library/Caches that belong to macOS itself.
  static let appleCacheNames: Set<String> = ["CloudKit", "GeoServices", "GameKit", "FamilyCircle", "PassKit", "familycircled"]
  /// Sweep's own caches are never offered.
  static func isSweep(_ name: String) -> Bool { name == "Sweep" || name.hasPrefix("local.sweep") }

  public func scan(only: Set<String>? = nil, isCancelled: @escaping @Sendable () -> Bool = { false }) -> [ScanGroup] {
    var groups: [ScanGroup] = []
    func add(_ title: String, _ symbol: String, _ detail: String, _ items: @autoclosure () -> [ScanItem]) {
      if let only, !only.contains(title) { return }
      let items = items()
      // An empty iOS backup folder is still listed (and ticked) at 0 KB.
      // So is an empty language folder beside one that holds something ("Wispr Flow.app", 0 KB).
      let nonEmpty = items.filter { $0.size > 0 || $0.url.scheme == BrokenLoginItems.scheme || $0.category == "iOS Device Backups"
        || $0.category == "Language Files" }
      if !nonEmpty.isEmpty || Self.alwaysListed.contains(title) {
        groups.append(ScanGroup(title: title, symbol: symbol, detail: detail, items: nonEmpty.sorted { $0.size > $1.size }))
      }
    }
    add("User Caches", "archivebox", "Temporary data apps and macOS rebuild when needed.", userCaches(isCancelled))
    add("System Caches", "archivebox.fill", FileManager.default.fileExists(atPath: SweepHelper.launchdPlist) || locations.systemLibrary?.path != "/Library"
        ? "Caches shared by all users."
        : "Caches shared by all users. Install the System Helper in Settings to measure the ones only macOS can read.", systemCaches(isCancelled))
    add("User Logs", "doc.text", "Diagnostic logs apps write over time.", userLogs(isCancelled))
    add("System Logs", "doc.text.fill", "Logs macOS keeps for all users.", systemLogs(isCancelled))
    add("Language Files", "globe", "Languages in apps that you never use.",
        LanguageFiles(apps: LanguageFiles.apps(in: locations.applicationFolders), keep: LanguageFiles.preferredCodes).scan(isCancelled: isCancelled))
    add("iOS Device Backups", "iphone", "Backups of iPhones and iPads made by Finder. The newest backup of each device is kept.",
        iosBackups(isCancelled))
    add("Document Versions", "doc.on.doc", "Older saved versions of Pages, Keynote, Numbers and Sketch documents.",
        DocumentVersions.scan(DocumentVersions.documents(in: locations.home), isCancelled: isCancelled))
    add("Deleted Users", "person.crop.circle.badge.xmark", "Disk images of home folders macOS kept when user accounts were deleted. Worth a look before removing.",
        deletedUsers(isCancelled))
    add("Xcode Junk", "hammer", "Build products, old device support and simulator caches.", xcodeJunk(isCancelled))
    add("Mail Downloads", "paperclip", "Attachments Mail saved when you opened them.",
        canReadAppData ? children(locations.lib("Containers/com.apple.mail/Data/Library/Mail Downloads"), category: "Mail Downloads", isCancelled) : [])
    add("Trash", "trash", "Items already in your Trash.",
        children(locations.home.appending(path: ".Trash"), category: "Trash", isCancelled))
    add("Broken Preferences", "exclamationmark.triangle", "Preference files that can no longer be read.", brokenPreferences())
    add("Orphaned Login Items", "bolt.slash", "Login items and launch agents pointing at programs that are gone.",
        BrokenLoginItems(locations: locations).scan())
    return groups
  }

  // MARK: Caches

  /// ~/Library/Caches, each sandboxed app's own Caches folder, the per-user cache folder
  /// macOS keeps under /var/folders, and the caches a few apps keep elsewhere.
  /// Other apps' containers are guarded by macOS (App Data): without Full Disk Access, listing inside one
  /// stops the scan on a "would like to access data from other apps" prompt. Like the adware scan, Sweep
  /// only looks inside them with access.
  var canReadAppData: Bool { ThreatScanner.hasFullDiskAccess(home: locations.home) }
  var otherAppContainers: [URL] { canReadAppData ? FileSizer.children(of: locations.lib("Containers")) : [] }

  func userCaches(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    let c = "User Caches"
    var items = children(locations.lib("Caches"), category: c, isCancelled)
    let access = canReadAppData
    for container in otherAppContainers {
      items += children(container.appending(path: "Data/Library/Caches"), category: c, isCancelled)
    }
    if let darwin = locations.userCacheDir { items += children(darwin, category: c, isCancelled).filter { !Self.isModuleCacheFolder($0.name) } }
    for entry in Self.appCaches where access || !entry.pattern.contains("Containers/") {
      for url in Self.expand(entry.pattern, from: locations.home) where !isCancelled() {
        let d = FileSizer.dates(url)
        items.append(ScanItem(url: url, size: FileSizer.size(of: url, isCancelled: isCancelled), category: c,
                              modified: d.modified, accessed: d.accessed, note: entry.media ? "\(entry.app) cache" : entry.app))
      }
    }
    items += electronCaches(isCancelled) + toolCaches(isCancelled) + movedSpotifyCache(isCancelled)
    // An AI tool's caches belong to AI App Leftovers (they are taken out of User Caches), not to both lists.
    let aiCaches = aiClutterPaths(under: "Library/Caches/")
    return items.filter { !Self.notListedCaches.contains($0.name) && !aiCaches.contains($0.url.standardizedFileURL.path) }
  }

  /// /Library/Caches. Most of it belongs to root, so only what this user can read is measured.
  /// With Sweep's helper installed, root-only folders are measured too.
  func systemCaches(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    guard let lib = locations.systemLibrary else { return [] }
    // Only com.apple.iconservices.store and the symbolication
    // cache; it leaves out ColorSync's device list (the displays' colour profiles).
    var items = children(lib.appending(path: "Caches"), category: "System Caches", isCancelled).filter { $0.name != "ColorSync" }
    // The symbolication cache is the one cache in /System/Library/Caches macOS rebuilds on its own.
    if lib.path == "/Library" {
      let sym = URL(fileURLWithPath: "/System/Library/Caches/com.apple.coresymbolicationd")
      if FileManager.default.fileExists(atPath: sym.path) {
        let d = FileSizer.dates(sym)
        items.append(ScanItem(url: sym, size: FileSizer.size(of: sym), category: "System Caches", modified: d.modified, accessed: d.accessed))
      }
    }
    items += migrationCaches(isCancelled)
    return Self.measureRootOnly(items)
  }

  /// Asks the helper for the size of folders this user cannot read. Without the helper they keep the
  /// partial size Sweep could see.
  static func measureRootOnly(_ items: [ScanItem], helper: ([String]) -> [String: Int64]? = { SweepHelperClient.measure($0) }) -> [ScanItem] {
    let hidden = items.filter { i in
      var isDir: ObjCBool = false
      return FileManager.default.fileExists(atPath: i.url.path, isDirectory: &isDir) && isDir.boolValue && access(i.url.path, R_OK | X_OK) != 0
    }.map(\.url.path)
    guard !hidden.isEmpty, let sizes = helper(hidden) else { return items }
    return items.map { i in
      guard let s = sizes[i.url.path] else { return i }
      return ScanItem(url: i.url, size: s, category: i.category, modified: i.modified, accessed: i.accessed, note: i.note,
                      count: i.count, locked: i.locked, info: i.info)
    }
  }

  // MARK: Logs

  /// ~/Library/Logs and each sandboxed app's Logs folder; items of 10 KB or less and crash reports are skipped.
  func userLogs(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    var items = children(locations.lib("Logs"), category: "User Logs", isCancelled)
    for container in otherAppContainers {
      items += children(container.appending(path: "Data/Library/Logs"), category: "User Logs", isCancelled)
    }
    // An AI tool's logs (~/Library/Logs/Claude) belong to AI App Leftovers, not to both lists.
    let aiLogs = aiClutterPaths(under: "Library/Logs/")
    return items.filter { $0.size > Self.minimumLogSize && !Self.keptLogNames.contains($0.name)
      && !aiLogs.contains($0.url.standardizedFileURL.path) } + [QuarantineLog.item(locations: locations)].compactMap { $0 }
  }

  /// Paths AI App Leftovers lists under a home-relative folder ("Library/Caches/"), so the same folder is not
  /// counted in two tools.
  func aiClutterPaths(under folder: String) -> Set<String> {
    Set(AIClutterCatalog.sources.compactMap { src -> String? in
      guard src.path.hasPrefix(folder), !src.path.hasSuffix("*") else { return nil }
      return locations.lib(String(src.path.dropFirst("Library/".count))).standardizedFileURL.path
    })
  }

  /// Logs never listed. Lists and ticks ~/Library/Logs/DiagnosticReports (crash and hang
  /// reports) with the user logs, so Sweep does too.
  static let keptLogNames: Set<String> = []

  /// /Library/Logs plus the rotating system logs, the Apple System Log store and diagnostic
  /// messages in /private/var/log. Items of 10 KB or less and crash reports are skipped.
  func systemLogs(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    var items: [ScanItem] = []
    if let lib = locations.systemLibrary {
      // Lists and ticks /Library/Logs/CrashReporter (41.6 MB of Wi-Fi CoreCapture
      // records) with the system logs; an earlier pass saw it left out. Sweep lists it too.
      items += children(lib.appending(path: "Logs"), category: "System Logs", isCancelled)
    }
    if let log = locations.systemLogs {
      items += children(log, category: "System Logs", isCancelled).filter { Self.isRotatingSystemLog($0.name) }
      // Printing's logs: what is inside /private/var/log/cups, not the folder cupsd writes to.
      items += children(log.appending(path: "cups"), category: "System Logs", isCancelled)
    }
    return Self.measureRootOnly(items).filter { $0.size > Self.minimumLogSize && !Self.keptLogNames.contains($0.name) }
  }

  /// The parts of /private/var/log that are plain logs macOS recreates.
  static func isRotatingSystemLog(_ name: String) -> Bool {
    if ["asl", "DiagnosticMessages", "system.log", "install.log", "wifi.log", "fsck_hfs.log", "fsck_apfs.log", "fsck_apfs_error.log",
        "daily.out", "weekly.out", "monthly.out"].contains(name) { return true }
    return name.range(of: #"^(system|wifi|install)\.log\.\d+(\.gz|\.bz2)?$"#, options: .regularExpression) != nil
  }

  // MARK: Helpers

  /// Expands a home-relative pattern whose components may end in `*`.
  static func expand(_ pattern: String, from base: URL) -> [URL] {
    var current = [base]
    for part in pattern.split(separator: "/").map(String.init) {
      if part.hasSuffix("*") {
        let prefix = String(part.dropLast())
        current = current.flatMap { dir in
          FileSizer.children(of: dir).filter {
            $0.lastPathComponent.hasPrefix(prefix) && !$0.lastPathComponent.hasPrefix(".")
              && (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map { $0.isDirectory == true && $0.isSymbolicLink != true } == true
          }
        }
      } else {
        current = current.map { $0.appending(path: part) }.filter { FileManager.default.fileExists(atPath: $0.path) }
      }
      if current.isEmpty { return [] }
    }
    return current
  }

  func children(_ folder: URL, category: String, _ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    FileSizer.children(of: folder).compactMap { url in
      if isCancelled() { return nil }
      let name = url.lastPathComponent
      if name == ".DS_Store" || name == ".localized" || Self.isSweep(name) { return nil }
      let d = FileSizer.dates(url)
      return ScanItem(url: url, size: FileSizer.size(of: url, isCancelled: isCancelled), category: category, modified: d.modified, accessed: d.accessed)
    }
  }

  /// True for caches and logs that belong to macOS rather than to an app.
  public static func isAppleOwned(_ url: URL) -> Bool {
    if appleCacheNames.contains(url.lastPathComponent) { return true }
    return url.pathComponents.contains { $0.hasPrefix("com.apple.") || $0.hasPrefix("group.com.apple.") }
  }

  /// What the System Junk tile selects for the user: caches and logs (user and system), Xcode junk
  /// and broken items. App caches that may hold the only copy of received media are left for the user.
  public static func preselect(_ groups: [ScanGroup]) -> Set<URL> {
    var out = Set<URL>()
    // Apple's caches and the system-wide caches and logs are ticked too (system ones ask
    // for your password when cleaned); app caches that may hold the only copy of received media are not.
    for g in groups where g.title != "Trash" {
      if let ticks = smartTicks(g) { out.formUnion(ticks); continue }
      for item in g.items where item.note?.hasSuffix(" cache") != true {
        out.insert(item.url)
      }
    }
    return out
  }

  func brokenPreferences() -> [ScanItem] {
    FileSizer.children(of: locations.lib("Preferences")).compactMap { url in
      guard url.pathExtension == "plist", !url.lastPathComponent.hasPrefix("com.apple.") else { return nil }
      guard let data = try? Data(contentsOf: url) else { return nil }
      if (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) != nil { return nil }
      return ScanItem(url: url, size: Int64(data.count), category: "Broken Preferences")
    }
  }
}
