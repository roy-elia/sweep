import Foundation

public struct LaunchItem: Identifiable, Hashable, Sendable {
  public var id: URL { plist }
  public let label: String
  public let plist: URL
  public let program: String
  public let programExists: Bool
  public let runAtLoad: Bool
  public let isUserItem: Bool
  public let isDaemon: Bool
}

/// Reads launch agents and daemons: the background items that start with your Mac.
public struct LaunchItemScanner: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  public func scan(includeSystem: Bool = true) -> [LaunchItem] {
    var folders = [(locations.lib("LaunchAgents"), true)]
    if includeSystem { folders += locations.systemLaunchFolders.map { ($0, false) } }
    return folders.flatMap { folder, user in
      FileSizer.children(of: folder).compactMap { url -> LaunchItem? in
        guard url.pathExtension == "plist" else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        // Root-only plists (mode 600) and links to removed files cannot be read; list them by name.
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
          let dangling = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)).map { !FileManager.default.fileExists(atPath: $0) } ?? false
          return LaunchItem(label: stem, plist: url, program: dangling ? "Link target missing" : "", programExists: !dangling,
                            runAtLoad: false, isUserItem: user, isDaemon: folder.lastPathComponent == "LaunchDaemons")
        }
        let label = dict["Label"] as? String ?? stem
        let program = (dict["Program"] as? String) ?? ((dict["ProgramArguments"] as? [String])?.first) ?? ""
        // A program in a folder this user cannot search (a daemon's root-only folder) is not called missing.
        let exists = program.isEmpty || !program.hasPrefix("/") || FileManager.default.fileExists(atPath: program)
          || !Self.canSearchNearestFolder(of: program)
        return LaunchItem(label: label, plist: url, program: program, programExists: exists,
                          runAtLoad: dict["RunAtLoad"] as? Bool ?? false, isUserItem: user,
                          isDaemon: folder.lastPathComponent == "LaunchDaemons")
      }
    }
  }

  static func canSearchNearestFolder(of path: String) -> Bool {
    var dir = URL(fileURLWithPath: path).deletingLastPathComponent()
    while !FileManager.default.fileExists(atPath: dir.path), dir.pathComponents.count > 1 { dir = dir.deletingLastPathComponent() }
    return access(dir.path, X_OK) == 0
  }
}

/// Browser history, cookies and caches for the browsers people use most.
public struct PrivacyScanner: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  public struct Browser: Sendable {
    public let name: String
    public let bundleID: String
    let profile: String     // under Application Support
    let cache: String       // under Caches
  }

  public static let browsers: [Browser] = [
    Browser(name: "Google Chrome", bundleID: "com.google.Chrome", profile: "Google/Chrome/Default", cache: "Google/Chrome"),
    Browser(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", profile: "Microsoft Edge/Default", cache: "Microsoft Edge"),
    Browser(name: "Brave", bundleID: "com.brave.Browser", profile: "BraveSoftware/Brave-Browser/Default", cache: "BraveSoftware/Brave-Browser"),
    Browser(name: "Arc", bundleID: "company.thebrowser.Browser", profile: "Arc/User Data/Default", cache: "Arc"),
  ]

  /// Chromium-style browsers keep one folder per profile: "Default", "Profile 1", "Profile 2", …
  static func profiles(_ root: URL) -> [URL] {
    FileSizer.children(of: root).filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  public func scan() -> [ScanGroup] {
    Self.browsers.compactMap { b in
      let base = locations.lib("Application Support").appending(path: b.profile).deletingLastPathComponent()
      var items: [ScanItem] = []
      func add(_ url: URL, _ category: String, _ profile: String) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        ScanProgress.shared.report(url)
        let note = profile == "Default" ? b.bundleID : b.bundleID
        items.append(ScanItem(url: url, size: FileSizer.size(of: url), category: category, note: note))
      }
      for profile in Self.profiles(base) {
        let name = profile.lastPathComponent
        add(profile.appending(path: "History"), "Browsing History", name)
        add(profile.appending(path: "Top Sites"), "Browsing History", name)
        add(profile.appending(path: "Visited Links"), "Browsing History", name)
        add(profile.appending(path: "Cookies"), "Cookies", name)
        add(profile.appending(path: "Local Storage"), "Local Storage", name)
        add(profile.appending(path: "Session Storage"), "Local Storage", name)
        add(profile.appending(path: "IndexedDB"), "Local Storage", name)
        // Caches a browser rebuilds on its own.
        for c in ["Service Worker/CacheStorage", "Service Worker/ScriptCache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "Cache"] {
          add(profile.appending(path: c), "Cache", name)
        }
      }
      for c in ["GrShaderCache", "GraphiteDawnCache", "GPUPersistentCache", "ShaderCache"] { add(base.appending(path: c), "Cache", "Shared") }
      add(locations.lib("Caches").appending(path: b.cache), "Cache", "Shared")
      let profiles = Self.profiles(base).count
      return items.isEmpty ? nil : ScanGroup(title: b.name, symbol: "globe",
                                              detail: "\(profiles) profile\(profiles == 1 ? "" : "s"). Quit \(b.name) before removing its data.", items: items)
    }
  }
}

public enum MaintenanceTask: String, CaseIterable, Identifiable, Sendable {
  case flushDNS, freeRAM, speedUpMail, freePurgeable, reindexSpotlight, thinSnapshots, rebuildLaunchServices, repairPermissions, clearFontCaches, periodicScripts

  public var id: String { rawValue }

  public var title: String {
    // Task names where it has the same task.
    switch self {
    case .flushDNS: "Reset DNS Cache"
    case .freeRAM: "Release Memory"
    case .speedUpMail: "Rebuild Mail Index"
    case .freePurgeable: "Release Purgeable Space"
    case .reindexSpotlight: "Rebuild Spotlight Index"
    case .thinSnapshots: "Trim Local Snapshotss"
    case .rebuildLaunchServices: "Refresh Open With Menu"
    case .repairPermissions: "Reset Home Permissions"
    case .clearFontCaches: "Clear Font Caches"
    case .periodicScripts: "Run Housekeeping Scripts"
    }
  }

  public var detail: String {
    switch self {
    case .flushDNS: "Fixes sites that will not load after a network change."
    case .freeRAM: "Briefly fills spare memory so macOS drops cached and inactive pages, then gives it all back."
    case .speedUpMail: "Compacts Mail's message index so searches and mailbox switching are faster. Mail is quit while it runs and opened again afterwards."
    case .freePurgeable: "Asks macOS to give back space it holds for caches and other data it can download again."
    case .reindexSpotlight: "Fixes missing or stale search results. Indexing runs for a while afterwards."
    case .thinSnapshots: "Removes old Time Machine backups kept on this Mac's disk."
    case .rebuildLaunchServices: "Removes duplicate and stale apps from Open With."
    case .repairPermissions: "Puts back standard ownership and access on your home folder."
    case .clearFontCaches: "Fixes garbled or missing fonts. Restart afterwards."
    case .periodicScripts: "Runs the built-in periodic jobs that rotate old logs and sweep out temporary files."
    }
  }

  public var symbol: String {
    switch self {
    case .flushDNS: "network"
    case .freeRAM: "memorychip"
    case .speedUpMail: "envelope"
    case .freePurgeable: "externaldrive"
    case .reindexSpotlight: "magnifyingglass"
    case .thinSnapshots: "clock.arrow.circlepath"
    case .rebuildLaunchServices: "square.grid.2x2"
    case .repairPermissions: "lock.shield"
    case .clearFontCaches: "textformat"
    case .periodicScripts: "calendar.badge.clock"
    }
  }

  public var needsAdmin: Bool { ![.rebuildLaunchServices, .speedUpMail].contains(self) && !runsInProcess }

  public var shellCommand: String {
    switch self {
    case .flushDNS: "dscacheutil -flushcache; killall -HUP mDNSResponder"
    case .freeRAM: "purge"
    case .speedUpMail: "for f in ~/Library/Mail/V*/MailData/Envelope\\ Index; do /usr/bin/sqlite3 \"$f\" 'vacuum;'; done"
    case .freePurgeable: "tmutil thinlocalsnapshots / 999999999999 4; purge"
    case .reindexSpotlight: "mdutil -E /"
    case .thinSnapshots: LocalSnapshotGate.thinCommand
    case .rebuildLaunchServices: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain user"
    case .repairPermissions: "diskutil resetUserPermissions / $(id -u $SUDO_USER 2>/dev/null || id -u)"
    case .clearFontCaches: "atsutil databases -remove"
    case .periodicScripts: "periodic daily weekly monthly"
    }
  }
}

/// A folder-size tree for Disk Map.
public struct SizeNode: Identifiable, Hashable, Sendable {
  public var id: URL { url }
  public let url: URL
  public let size: Int64
  public let isFolder: Bool
  public var children: [SizeNode]
  /// Guarded by System Integrity Protection (or inside /System): macOS will not let it go.
  public var isProtected = false
  /// In iCloud, or a placeholder whose contents were moved off this Mac.
  public var isCloud = false
  /// The volume's purgeable space, not a file.
  public var isPurgeable = false
  /// A name to show instead of the file's own (an iCloud app folder shows as "Pages", as in Finder).
  public var title: String? = nil
  public var name: String {
    if isPurgeable { return "Purgeable Space" }
    if isOtherItems { return "Other items" }
    if let title { return title }
    return url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
  }

  /// The "Other items" group that holds a folder's 0 KB entries (not a file).
  public var isOtherItems: Bool { url.scheme == "sweep-other" }

  /// Disk Map folds a folder's entries that measure 0 KB into one
  /// "Other items" row and bubble. Below this many bytes an entry shows as 0 KB.
  public static let otherItemsLimit: Int64 = 1000
  /// Cloud Files' map also folds in everything under 1% of the largest
  /// entry: a 3 GB folder kept one 30.1 MB file in view and put two others of 30.1 MB under Other items.
  public static let cloudOtherShare = 0.01

  /// The "Other items" group for `parent`'s small entries.
  public static func otherItems(_ nodes: [SizeNode], in parent: URL) -> SizeNode {
    SizeNode(url: URL(string: "sweep-other:\(parent.path)")!, size: nodes.reduce(0) { $0 + $1.size },
             isFolder: false, children: nodes)
  }
}

public enum DiskMap {
  public static func build(_ url: URL, depth: Int, progress: DiskMapProgress? = nil,
                           isCancelled: @escaping () -> Bool = { false }) -> SizeNode {
    DiskMapWalker.build(url, depth: depth, progress: progress, isCancelled: isCancelled)
  }
}

/// Everything Quick Check looks at in one pass.
public struct SmartScanSummary: Sendable {
  public var junk: [ScanGroup]
  public var brokenLaunchItems: [LaunchItem]
  public var maintenance: [MaintenanceTask]
  public var junkBytes: Int64 { junk.reduce(0) { $0 + $1.size } }
}

public struct SmartScan: Sendable {
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  public func run(isCancelled: @escaping @Sendable () -> Bool = { false }) -> SmartScanSummary {
    let junk = JunkScanner(locations: locations).scan(isCancelled: isCancelled)
    let launch = LaunchItemScanner(locations: locations).scan().filter { !$0.programExists }
    return SmartScanSummary(junk: junk, brokenLaunchItems: launch, maintenance: [.flushDNS, .freeRAM])
  }
}
