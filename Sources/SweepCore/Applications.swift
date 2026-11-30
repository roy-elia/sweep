import CoreServices
import Foundation
import Security

public struct AppRecord: Identifiable, Hashable, Sendable {
  public var id: URL { url }
  public let url: URL
  public let name: String
  public let bundleID: String
  public let version: String
  /// Size of the .app bundle alone.
  public let size: Int64
  /// Spotlight's last-used date, or the bundle's access date when Spotlight has none.
  public let lastUsed: Date?
  /// Menu-bar agents, background-only apps and helpers (LSUIElement / LSBackgroundOnly).
  public var isBackground: Bool = false
  /// Bytes the app keeps in ~/Library (filled in by `LeftoverFinder.withSupport`).
  public var supportSize: Int64 = 0
  /// An app that ships with macOS, listed only when "Ignore system applications" is off. Its bundle
  /// cannot be removed (`SafetyPolicy.canTrash` refuses it); its files can, which resets it.
  public var isProtected = false
  /// Setapp, Steam, Battle.net or JetBrains Toolbox when one of them installed the app (`AppStores`).
  public var store: String?
  /// Bundle plus support files, the figure shown in the app list.
  public var totalSize: Int64 { size + supportSize }
  /// A bundle already in a Trash folder (dragged there in Finder): only its files are left to remove.
  public var isInTrash: Bool { Self.isTrashPath(url) }
  public static func isTrashPath(_ url: URL) -> Bool { url.pathComponents.contains(".Trash") || url.pathComponents.contains(".Trashes") }

  public init(url: URL, name: String, bundleID: String, version: String, size: Int64, lastUsed: Date?, isBackground: Bool = false, supportSize: Int64 = 0) {
    self.url = url; self.name = name; self.bundleID = bundleID; self.version = version
    self.size = size; self.lastUsed = lastUsed; self.isBackground = isBackground; self.supportSize = supportSize
  }
}

public enum AppInventory {
  /// Apps that ship with macOS in /Applications; never offered for removal.
  static let appleAppNames: Set<String> = ["Safari", "Mail", "Messages", "FaceTime", "Photos", "Music", "TV", "Podcasts", "News", "Stocks",
                                            "Calendar", "Contacts", "Reminders", "Notes", "Maps", "Books", "App Store", "System Settings",
                                            "Preview", "TextEdit", "QuickTime Player", "Finder", "Freeform", "Weather", "Clock", "Passwords",
                                            "Home", "Shortcuts", "Image Playground", "Phone", "Journal", "Games", "Chess", "Stickies",
                                            "Photo Booth", "Font Book", "Siri", "Time Machine", "Mission Control", "Launchpad", "Dictionary",
                                            "Calculator", "Automator", "Image Capture", "Utilities", "Apps", "iPhone Mirroring", "Tips"]

  /// Application folders are walked at any depth (stopping at each .app), so suites such as
  /// /Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app are found. `extra` adds
  /// bundles found elsewhere (Spotlight); the first bundle seen for an id wins.
  /// `systemApps`: keep Apple's own apps, marked `isProtected` (Settings > Ignore List > Uninstaller).
  public static func scan(folders: [URL], extra: [URL] = [], systemApps: Bool = false) -> [AppRecord] {
    var seen = Set<String>()
    var out: [AppRecord] = []
    for url in folders.flatMap({ AppDiscovery.walk($0).sorted { $0.path < $1.path } }) + extra {
      guard !AppDiscovery.isIgnored(url.path), AppDiscovery.isValidApp(url), let b = Bundle(url: url),
            let id = b.bundleIdentifier?.trimmingCharacters(in: .whitespaces), systemApps || !id.hasPrefix("com.apple."), seen.insert(id).inserted else { continue }
      // Browser web-app shims (Chrome/Edge "Install as app") belong to the browser, which removes them.
      if b.object(forInfoDictionaryKey: "CrAppModeShortcutID") != nil || id.hasPrefix("com.google.Chrome.app.") { continue }
      let name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
      let system = id.hasPrefix("com.apple.") || appleAppNames.contains(name)
      if system && !systemApps { continue }
      let version = (b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
      let background = flag(b.object(forInfoDictionaryKey: "LSUIElement")) || flag(b.object(forInfoDictionaryKey: "LSBackgroundOnly"))
      var r = AppRecord(url: url, name: name, bundleID: id, version: version, size: 0, lastUsed: nil, isBackground: background)
      r.isProtected = system
      r.store = AppStores.store(of: url, bundleID: id)
      out.append(r)
    }
    // Bundles are sized side by side: walked one after another, a first scan spent most of its time here.
    var sized = [(Int64, Date?)](repeating: (0, nil), count: out.count)
    let lock = NSLock()
    let list = out
    DispatchQueue.concurrentPerform(iterations: list.count) { i in
      let v = (FileSizer.size(of: list[i].url), lastUsed(list[i].url))
      lock.withLock { sized[i] = v }
    }
    out = list.indices.map { i in
      let a = list[i]
      var r = AppRecord(url: a.url, name: a.name, bundleID: a.bundleID, version: a.version, size: sized[i].0, lastUsed: sized[i].1, isBackground: a.isBackground)
      r.isProtected = a.isProtected
      r.store = a.store
      return r
    }
    return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  /// Apps not opened for `days`. Menu-bar agents, background helpers and running apps are left out:
  /// they work without ever being "opened", so a missing launch date says nothing about them.
  public static func unused(_ apps: [AppRecord], days: Double = 182, now: Date = Date(), running: Set<String> = []) -> [AppRecord] {
    let cutoff = now.addingTimeInterval(-days * 86400)
    return apps.filter { !$0.isBackground && !running.contains($0.bundleID) && ($0.lastUsed ?? .distantPast) < cutoff }
  }

  static func flag(_ v: Any?) -> Bool {
    if let b = v as? Bool { return b }
    if let n = v as? NSNumber { return n.boolValue }
    if let s = v as? String { return ["1", "yes", "true"].contains(s.lowercased()) }
    return false
  }

  /// When the app was last opened. Spotlight records launches (kMDItemLastUsedDate); the file
  /// access date is only a fallback because Finder, backups and indexing also touch it.
  public static func lastUsed(_ url: URL) -> Date? {
    if let item = MDItemCreateWithURL(nil, url as CFURL) {
      // kMDItemUsedDates is read (every day the app was used) first; its latest day can be newer
      // than kMDItemLastUsedDate, which some launches (Dock, Launchpad of a helper) do not update.
      let used = (MDItemCopyAttribute(item, "kMDItemUsedDates" as CFString) as? [Date])?.max()
      let last = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
      if let d = [used, last].compactMap({ $0 }).max() { return d }
    }
    return (try? url.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
  }

  /// An app whose executable is 32-bit only (i386, PowerPC): it cannot run on macOS 10.15 and later.
  /// iPhone apps and bundles with no executable are not counted.
  public static func is32BitOnly(_ url: URL) -> Bool {
    guard let archs = Bundle(url: url)?.executableArchitectures, !archs.isEmpty else { return false }
    return archs.allSatisfy { $0.intValue & 0x0100_0000 == 0 }
  }

  /// Bundle ids of everything shipped inside an app: extensions, XPC services, login items, helper apps.
  public static func nestedBundleIDs(in app: URL) -> Set<String> {
    var ids = Set<String>()
    let kinds: Set<String> = ["app", "appex", "xpc", "systemextension", "bundle", "plugin"]
    guard let e = FileManager.default.enumerator(at: app.appending(path: "Contents"), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return ids }
    for case let url as URL in e {
      let name = url.lastPathComponent
      if name == "Resources" || name == "_CodeSignature" || name == "Headers" { e.skipDescendants(); continue }
      if kinds.contains(url.pathExtension), let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id) }
    }
    return ids
  }

  /// The developer team that signed the app, if any.
  public static func teamID(of app: URL) -> String? {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let dict = info as? [String: Any] else { return nil }
    return dict[kSecCodeInfoTeamIdentifier as String] as? String
  }
}

/// Support files an app leaves in ~/Library, matched by bundle id or app name.
public struct LeftoverFinder: Sendable {
  public let locations: Locations
  public init(locations: Locations) {
    self.locations = locations
    // One listing of the Library folders per scan, shared by every tool that searches them.
    listing = ScanSession.shared.value("listing|\(locations.home.path)") { FolderListing() }
  }

  /// The app's files everywhere it may keep them (see `files(bundleID:name:bundle:)`).
  /// A macOS app (`isProtected`) is searched by its bundle id alone: names such as Notes, Music or Home are
  /// too common to match by, and Apple's plug-ins and helpers are not its to reset.
  public func leftovers(for app: AppRecord) -> [ScanItem] {
    if app.isProtected { return files(bundleID: app.bundleID, name: nil) }
    return files(bundleID: app.bundleID, name: app.name, bundle: app.url)
  }

  /// An app just moved to the Trash and the files it left in the Libraries, or nil when it left none worth
  /// offering (documents and downloaded installers alone do not count).
  public func trashedApp(_ url: URL) -> (app: AppRecord, files: [ScanItem])? {
    guard let app = AppInventory.scan(folders: [], extra: [url]).first else { return nil }
    let left = leftovers(for: app).filter { !Self.optInCategories.contains($0.category) && $0.size > 0 }
    return left.isEmpty ? nil : (app, left)
  }

  /// The apps with `supportSize` filled in from their ~/Library files.
  /// Apps are sized side by side: on a first scan, with nothing remembered, walking every app's containers
  /// and caches one after another took about 22 s for 37 apps. The listing, sizes and progress are shared under locks.
  public func withSupport(_ apps: [AppRecord], timed: ((String, TimeInterval) -> Void)? = nil) -> [AppRecord] {
    var sizes = [Int64](repeating: 0, count: apps.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: apps.count) { i in
      let t = Date()
      let n = leftovers(for: apps[i]).filter { !Self.optInCategories.contains($0.category) }.reduce(0) { $0 + $1.size }
      timed?(apps[i].name, Date().timeIntervalSince(t))
      lock.withLock { sizes[i] = n }
    }
    return apps.indices.map { var a = apps[$0]; a.supportSize = sizes[$0]; return a }
  }

  static func stem(_ name: String) -> String {
    name.replacingOccurrences(of: ".savedState", with: "").replacingOccurrences(of: ".binarycookies", with: "").replacingOccurrences(of: ".plist", with: "")
  }

  /// Splits "UBF8T346G9.group.com.example.app" into team id "UBF8T346G9" and id "com.example.app".
  static func normalize(_ stem: String) -> (team: String?, id: String) {
    var s = Substring(stem)
    var team: String?
    func stripTeam() {
      let head = s.prefix(11)
      if head.count == 11, head.last == "." || head.last == "-",
         head.dropLast().allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) { team = String(head.dropLast()); s = s.dropFirst(11) }
    }
    stripTeam()
    for p in ["systemgroup.", "groups.", "group."] where s.hasPrefix(p) { s = s.dropFirst(p.count); break }
    stripTeam()
    return (team, String(s))
  }

  /// Ids that belong to macOS itself or to libraries many apps embed; no single app owns them.
  static let systemOrSharedPrefixes = ["com.apple.", "is.workflow.", "org.cups.", "com.firebase.", "com.google.gmp.", "com.segment.",
                                       "com.crashlytics", "io.sentry", "org.sparkle-project.", "com.onevcat.", "org.swift.", "local.sweep"]

  /// Items changed more recently than this are still in use by something, installed or not.
  public var minAge: TimeInterval = 30 * 86400
  public var now = Date()
  /// Folders whose command-line tools may own a support file (HTTPStorages/com.openai.codex belongs to `codex`).
  public var toolFolders: [URL] = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0) }

  /// Where vendors install helpers, updaters and extensions outside the application folders.
  public var helperFolders: [URL] {
    [URL(fileURLWithPath: "/Library/Application Support"), URL(fileURLWithPath: "/Library/Google"),
     URL(fileURLWithPath: "/Library/Java/JavaVirtualMachines"), URL(fileURLWithPath: "/Library/Internet Plug-Ins"),
     URL(fileURLWithPath: "/Library/PreferencePanes"), locations.lib("PreferencePanes"),
     locations.lib("Application Support"), locations.lib("Google")]
  }

  /// Ids of bundles (apps, extensions, XPC services) found up to `depth` folders below `root`.
  public static func bundleIDs(under root: URL, depth: Int = 7) -> Set<String> {
    var ids = Set<String>()
    let kinds: Set<String> = ["app", "appex", "xpc", "systemextension", "jdk", "plugin", "prefPane"]
    guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { return ids }
    for case let url as URL in e {
      if kinds.contains(url.pathExtension) {
        if let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id) }
        ids.formUnion(AppInventory.nestedBundleIDs(in: url))
      } else if e.level >= depth { e.skipDescendants() }
    }
    return ids
  }

  /// Owners come from the installed apps (their ids, everything bundled inside them, their signing teams)
  /// and from helper bundles vendors keep in Application Support.
  public func orphans(installed apps: [AppRecord]) -> [ScanItem] {
    var ids = Set(apps.map(\.bundleID))
    var teams = Set<String>()
    for a in apps {
      ids.formUnion(AppInventory.nestedBundleIDs(in: a.url))
      if let t = AppInventory.teamID(of: a.url) { teams.insert(t) }
    }
    for f in helperFolders { ids.formUnion(Self.bundleIDs(under: f)) }
    return orphans(installedIDs: ids, teamIDs: teams)
  }

  /// True when `id` and an owned id are the same, parent and child, or siblings inside a
  /// product namespace (com.adobe.acc.X and com.adobe.acc.Y share "com.adobe.acc").
  static func isOwned(_ id: String, by owner: String) -> Bool {
    if id == owner || id.hasPrefix(owner + ".") || id.hasPrefix(owner + "-") || owner.hasPrefix(id + ".") { return true }
    let a = id.split(separator: "."), b = owner.split(separator: ".")
    return min(a.count, b.count) >= 4 && a.prefix(3) == b.prefix(3)
  }

  /// Reverse-DNS named items that no installed app, extension, helper, registered bundle or tool owns,
  /// that hold data, and that nothing has changed for `minAge`.
  public func orphans(installedIDs: Set<String>, teamIDs: Set<String> = [],
                      places: [String] = ["Containers", "Preferences", "Saved Application State", "Application Scripts", "Caches"]) -> [ScanItem] {
    let owned = installedIDs.map { $0.lowercased() }
    let tools = Set((toolFolders + [locations.home.appending(path: ".local/bin")]).flatMap { FileSizer.children(of: $0).map { $0.lastPathComponent.lowercased() } })
    var out: [ScanItem] = []
    let vendors = Set(owned.map(Self.vendor))
    // HTTPStorages are small network caches any helper or updater leaves; they are not counted as leftovers.
    for place in places {
      for url in FileSizer.children(of: locations.lib(place)) {
        let stem = Self.stem(url.lastPathComponent)
        guard !stem.hasPrefix("."), stem.split(separator: ".").count >= 3 else { continue }
        let (team, id) = Self.normalize(stem)
        let lid = id.lowercased()
        if Self.systemOrSharedPrefixes.contains(where: { lid.hasPrefix($0.lowercased()) }) { continue }
        // A group or script folder named after a team that signed an installed app is shared by that team's apps.
        if let team, teamIDs.contains(team) { continue }
        if owned.contains(where: { Self.isOwned(lid, by: $0) }) { continue }
        // A vendor that still has an app installed keeps its helpers' data: those are shared or reinstalled.
        if vendors.contains(Self.vendor(lid)) { continue }
        if isRunningOrRegistered(id) || (stem != id && isRunningOrRegistered(stem)) { continue }
        if let last = lid.split(separator: ".").last, tools.contains(String(last)) { continue }
        let modified = FileSizer.dates(url).modified ?? now
        if now.timeIntervalSince(modified) < minAge { continue }
        let size = FileSizer.size(of: url)
        if size == 0 { continue }
        out.append(ScanItem(url: url, size: size, category: place, modified: modified))
      }
    }
    return out.sorted { $0.size > $1.size }
  }

  /// Hosting domains many unrelated developers share; for them the vendor is the first three parts.
  static let sharedDomains: Set<String> = ["com.github", "io.github", "com.electron", "org.python", "net.sourceforge", "com.googlecode", "org.gnu", "com.gitlab", "io.gitlab"]

  /// The developer part of a bundle id: "com.adobe.photoshop" → "com.adobe"; "io.github.me.app" → "io.github.me".
  static func vendor(_ id: String) -> String {
    let parts = id.lowercased().split(separator: ".")
    let two = parts.prefix(2).joined(separator: ".")
    return sharedDomains.contains(two) ? parts.prefix(3).joined(separator: ".") : two
  }

  /// Folder listings shared by the searches this finder runs.
  public var listing = FolderListing()
  /// Package ids with installer receipts; tests replace it.
  public var receipts: @Sendable () -> [String] = { LeftoverFinder.installedPackages }

  /// Hook for the app to also exclude helpers and apps installed elsewhere.
  public var isRunningOrRegistered: @Sendable (String) -> Bool = { _ in false }
}
