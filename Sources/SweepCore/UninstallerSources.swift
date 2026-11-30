import Foundation

// Where an app keeps its files, how to tell which ones are its own, and what else an
// uninstall has to undo (launchd jobs, login helpers, the Dock tile, preferences, receipts).

// MARK: Matching

/// Decides whether a file or folder name belongs to an app.
///
/// - Bundle id: the name contains the whole id, case-insensitively, with no letter or digit
///   touching either end. That covers team prefixes (`ABCDE12345.com.foo.app`), `group.` ids,
///   `.savedState`, `.plist` and helper suffixes (`com.foo.app.helper`), but not `com.foo.application`.
/// - App name: every word of the name appears among the words of the item's name (extension
///   removed for files). "Google Chrome" matches "Google Chrome Helper" but not "Google".
///   Names made of the app name plus a version number ("Python 3") belong to another version.
public struct AppMatcher: Sendable {
  public let id: String
  public let name: String
  let words: Set<String>

  public init(bundleID: String, name: String?) {
    id = bundleID.lowercased()
    self.name = (name ?? "").lowercased().trimmingCharacters(in: .whitespaces)
    words = Set(self.name.split(whereSeparator: \.isWhitespace).map(String.init))
  }

  /// Names shorter than this are too vague to match by name.
  static let minNameLength = 3

  var usesName: Bool { name.count >= Self.minNameLength && !words.isEmpty }

  public func matches(_ itemName: String, isFile: Bool, byID: Bool = true, byName: Bool = true) -> Bool {
    let lower = itemName.lowercased()
    let stem = isFile ? Self.dropExtension(lower) : lower
    if usesName, isOtherVersion(stem) { return false }
    if byID, !id.isEmpty, id != name, matchesID(lower) { return true }
    if byName, usesName, Set(stem.split(whereSeparator: \.isWhitespace).map(String.init)).isSuperset(of: words) { return true }
    return false
  }

  /// "Python 3.11" next to an app called "Python".
  func isOtherVersion(_ stem: String) -> Bool {
    guard stem.hasPrefix(name), stem != name else { return false }
    return stem.dropFirst(name.count).drop(while: \.isWhitespace).first?.isNumber == true
  }

  func matchesID(_ lower: String) -> Bool {
    let parts = id.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count > 1, !parts.contains(where: \.isEmpty) else { return lower == id || Self.dropExtension(lower) == id }
    var from = lower.startIndex
    while let r = lower.range(of: id, range: from..<lower.endIndex) {
      let before = r.lowerBound == lower.startIndex ? nil : lower[lower.index(before: r.lowerBound)]
      let after = r.upperBound == lower.endIndex ? nil : lower[r.upperBound]
      if !Self.isWordChar(before), !Self.isWordChar(after) { return true }
      from = lower.index(after: r.lowerBound)
    }
    return false
  }

  static func isWordChar(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber } ?? false }

  static func dropExtension(_ s: String) -> String {
    guard let dot = s.lastIndex(of: "."), dot != s.startIndex else { return s }
    let ext = s[s.index(after: dot)...]
    return ext.isEmpty || ext.contains(" ") ? s : String(s[..<dot])
  }
}

// MARK: App discovery

public enum AppDiscovery {
  /// Paths that are virtual machines or backups, never apps of this Mac.
  static let ignoredPathParts = [".pvm", ".vmwarevm", ".backupdb"]

  public static func isIgnored(_ path: String) -> Bool {
    ignoredPathParts.contains { path.contains($0 + "/") || path.hasSuffix($0) }
  }

  /// A runnable Mac app has `Contents/MacOS` and an Info.plist that parses. iPhone and iPad apps
  /// installed on Apple silicon are wrappers (`Wrapper/` with `WrappedBundle`) and count too.
  public static func isValidApp(_ url: URL) -> Bool {
    let fm = FileManager.default
    var dir: ObjCBool = false
    let plist = url.appending(path: "Contents/Info.plist")
    if fm.fileExists(atPath: url.appending(path: "Contents/MacOS").path, isDirectory: &dir), dir.boolValue,
       let d = fm.contents(atPath: plist.path), (try? PropertyListSerialization.propertyList(from: d, format: nil)) is [String: Any] { return true }
    return fm.fileExists(atPath: url.appending(path: "Wrapper").path) && fm.fileExists(atPath: url.appending(path: "WrappedBundle").path)
  }

  /// Every .app below `folder`, at any depth. A found app is not entered, and neither are other
  /// bundles, hidden folders or symbolic links.
  public static func walk(_ folder: URL, maxDepth: Int = 12) -> [URL] {
    var out: [URL] = []
    func visit(_ dir: URL, _ depth: Int) {
      for url in FileSizer.children(of: dir) {
        let name = url.lastPathComponent
        if name.hasPrefix(".") || isIgnored(url.path) { continue }
        if url.pathExtension == "app" { out.append(url); continue }
        guard depth < maxDepth, url.pathExtension.isEmpty || url.pathExtension == "localized",
              let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), v.isDirectory == true, v.isSymbolicLink != true else { continue }
        visit(url, depth + 1)
      }
    }
    visit(folder, 0)
    return out
  }

  /// Application bundles Spotlight knows inside `scopes`, read-only through `mdfind`.
  public static func spotlightApps(scopes: [URL]) -> [URL] {
    let existing = scopes.filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !existing.isEmpty else { return [] }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
    p.arguments = existing.flatMap { ["-onlyin", $0.path] } + ["kMDItemContentType == 'com.apple.application-bundle'"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
  }

  /// Spotlight results that are apps a person installed: not inside another app, a hidden folder,
  /// the Library folder, another volume, a virtual machine or a backup.
  public static func userApps(_ urls: [URL], home: URL) -> [URL] {
    let lib = home.appending(path: "Library").path + "/"
    return urls.filter { u in
      let p = u.path
      return u.pathExtension == "app" && !p.dropLast(4).contains(".app/") && !p.hasPrefix(lib) && !p.hasPrefix("/Volumes/")
        && !p.hasPrefix("/Library/") && !p.hasPrefix("/System/") && !isIgnored(p)
        && !u.pathComponents.contains { $0.hasPrefix(".") }
    }
  }
}

extension AppInventory {
  /// The application folders walked at any depth, plus what Spotlight finds in them and in the home folder.
  /// `systemApps` also lists Apple's apps, from /System/Applications too on the real Mac (see `systemAppsShown`).
  public static func scan(locations loc: Locations, spotlight: Bool = true, systemApps: Bool = false) -> [AppRecord] {
    ScanSession.shared.value("apps|\(loc.home.path)|\(spotlight)|\(systemApps)") { scanUncached(locations: loc, spotlight: spotlight, systemApps: systemApps) }
  }

  static func scanUncached(locations loc: Locations, spotlight: Bool, systemApps: Bool) -> [AppRecord] {
    let extra = (spotlight ? AppDiscovery.userApps(AppDiscovery.spotlightApps(scopes: loc.applicationFolders + [loc.home]), home: loc.home) : [])
      + AppStores.extraApps(home: loc.home)
    let system = systemApps && loc.systemLibrary != nil ? [URL(fileURLWithPath: "/System/Applications")] : []
    return scan(folders: loc.applicationFolders + system, extra: extra, systemApps: systemApps)
  }

  /// Settings > Ignore List > Uninstaller: "Ignore system applications" is on unless this key is set.
  public static let systemAppsKey = "uninstallerShowsSystemApps"
  public static var systemAppsShown: Bool { UserDefaults.standard.bool(forKey: systemAppsKey) }
}

// MARK: Where apps keep files

extension LeftoverFinder {
  /// One folder searched one level deep, and which rules apply in it.
  struct Place {
    let folder: URL
    let category: String
    var byID = true
    var byName = true
    /// Also look one level into a vendor folder named after the app's first word ("Google/Chrome").
    var vendorFolders = false
  }

  /// Standard Library folders; the top-level search of a Library never returns them.
  static let standardFolders: Set<String> = ["application support", "caches", "preferences", "logs", "containers", "group containers",
                                             "saved application state", "httpstorages", "webkit", "application scripts", "cookies",
                                             "launchagents", "launchdaemons", "pdf services", "documentation", "frameworks", "extensions",
                                             "keychains", "mail", "messages", "mobile documents", "cloudstorage", "developer", "fonts",
                                             "audio", "internet plug-ins", "privilegedhelpertools", "receipts", "safari", "accounts",
                                             "preferencepanes", "services", "staged extensions", "systemextensions", "apple", "updates",
                                             "quicklook", "spotlight", "screen savers", "colorpickers", "scriptingadditions",
                                             "address book plug-ins", "contextual menu items", "input methods"]

  /// Library folders (in ~/Library and /Library) where apps install plug-ins outside their bundle.
  static let pluginFolders = ["PreferencePanes", "QuickLook", "Spotlight", "Screen Savers", "Services", "ColorPickers", "ScriptingAdditions",
                              "Internet Plug-Ins", "Mail/Bundles", "Address Book Plug-Ins", "Contextual Menu Items", "Input Methods",
                              "Audio/Plug-Ins/Components", "Audio/Plug-Ins/VST", "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/CLAP",
                              "Audio/Plug-Ins/HAL", "Audio/Presets"]
  /// Only in /Library: kernel extensions and the Pro Tools plug-in folders (AAX, and RTAS in the older Digidesign one).
  static let systemPluginFolders = ["Extensions", "Application Support/Avid/Audio/Plug-Ins", "Application Support/Digidesign/Plug-Ins"]

  /// Kinds of files found for an app that are listed but never ticked or counted for it on their own:
  /// documents the person made with it, and the installers they downloaded.
  public static let optInCategories: Set<String> = ["User Data", "Installers"]

  /// Words a plug-in's file name may add to the app's name ("Fancy Editor QuickLook.qlgenerator").
  static let pluginWords: Set<String> = ["plugin", "plugins", "plug", "in", "ins", "helper", "quicklook", "ql", "spotlight", "importer",
                                         "extension", "pane", "prefpane", "preferences", "saver", "screensaver", "service", "services",
                                         "bundle", "component", "components", "vst", "vst3", "au", "aax", "clap", "mail", "presets",
                                         "driver", "kext", "picker", "colorpicker", "osax", "menu"]
  /// Words an installer's file name may add to the app's name ("FancyEditor-2.4-arm64-setup.dmg").
  static let installerWords: Set<String> = ["mac", "macos", "osx", "os", "x", "universal", "intel", "arm", "arm64", "x64", "x86",
                                            "apple", "silicon", "applesilicon", "setup", "installer", "install", "latest", "release",
                                            "full", "beta", "stable", "darwin", "aarch64", "amd64", "dmg", "pkg", "tar"]
  static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "zip", "xip", "tgz", "gz", "bz2", "xz"]

  /// Lower-cased words of a file name split at spaces, dashes, underscores, dots and brackets, version
  /// numbers ("2", "v3", "131") left out.
  static func nameWords(_ s: String) -> [String] {
    s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init).filter { w in
      !(w.first?.isNumber == true || (w.first == "v" && w.dropFirst().first?.isNumber == true))
    }
  }

  /// True when `words`, less the allowed extras, spell the app's name: as the same words in any
  /// order, or run together ("googlechrome" for "Google Chrome").
  static func spellsName(_ words: [String], _ m: AppMatcher, extras: Set<String>) -> Bool {
    guard m.usesName else { return false }
    let target = nameWords(m.name)
    let rest = words.filter { !extras.contains($0) || target.contains($0) }
    guard !rest.isEmpty, !target.isEmpty else { return false }
    return Set(rest) == Set(target) || rest.joined() == target.joined()
  }

  /// A downloaded installer of the app: a disk image, package or archive whose name is the app's
  /// name plus versions, platforms and words such as "setup".
  public static func isInstaller(_ fileName: String, of m: AppMatcher) -> Bool {
    let lower = fileName.lowercased()
    guard let dot = lower.lastIndex(of: "."), installerExtensions.contains(String(lower[lower.index(after: dot)...])) else { return false }
    return spellsName(nameWords(String(lower[..<dot])), m, extras: installerWords)
  }

  /// The bundle id an item's own Info.plist declares, read without loading it as a bundle.
  static func declaredID(_ url: URL) -> String? {
    for p in ["Contents/Info.plist", "Info.plist"] {
      guard let d = FileManager.default.contents(atPath: url.appending(path: p).path),
            let dict = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] else { continue }
      return (dict["CFBundleIdentifier"] as? String)?.lowercased()
    }
    return nil
  }

  /// Ids of the plug-in bundles an app carries inside itself (the copies it installs into the Library).
  static func shippedPluginIDs(_ app: URL) -> Set<String> {
    let kinds: Set<String> = ["prefpane", "qlgenerator", "appex", "mdimporter", "saver", "service", "colorpicker", "osax", "plugin",
                              "bundle", "mailbundle", "kext", "component", "vst", "vst3", "clap", "aaxplugin", "driver"]
    var ids = Set<String>()
    guard let e = FileManager.default.enumerator(at: app.appending(path: "Contents"), includingPropertiesForKeys: nil,
                                                  options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return ids }
    for case let url as URL in e {
      let name = url.lastPathComponent
      if name == "Resources" || name == "_CodeSignature" || name == "Headers" || name == "Frameworks" { e.skipDescendants(); continue }
      if kinds.contains(url.pathExtension.lowercased()), let id = declaredID(url) { ids.insert(id); e.skipDescendants() }
    }
    return ids
  }

  /// Whether a plug-in in a Library plug-in folder is this app's. One that declares a bundle id is the
  /// app's only by id: the app ships it, or its id contains the app's whole id. Its name alone never
  /// decides, so another developer's plug-in with a similar name stays. One without an id is the app's
  /// when its name is the app's name plus plug-in words ("Fancy Editor Saver.saver").
  static func ownsPlugin(_ url: URL, _ m: AppMatcher, shipped: () -> Set<String>) -> Bool {
    let n = url.lastPathComponent
    if let pid = declaredID(url) {
      if !m.id.isEmpty, m.matchesID(pid) { return true }
      return shipped().contains(pid)
    }
    if !m.id.isEmpty, m.matchesID(n.lowercased()) { return true }
    return spellsName(nameWords(AppMatcher.dropExtension(n)), m, extras: pluginWords)
  }

  var places: [Place] {
    let l = locations.library
    var out: [Place] = [
      Place(folder: l.appending(path: "Application Support"), category: "Application Support", vendorFolders: true),
      Place(folder: l.appending(path: "Caches"), category: "Caches", vendorFolders: true),
      Place(folder: l.appending(path: "Preferences"), category: "Preferences"),
      Place(folder: l.appending(path: "Logs"), category: "Logs"),
      Place(folder: l.appending(path: "PDF Services"), category: "PDF Services", byID: false),
      Place(folder: l, category: "Library"),
    ]
    for p in ["Containers", "Group Containers", "Saved Application State", "HTTPStorages", "WebKit", "Application Scripts", "Cookies"] {
      out.append(Place(folder: l.appending(path: p), category: p, byName: false))
    }
    if let s = locations.systemLibrary {
      out += [
        Place(folder: s.appending(path: "Application Support"), category: "Application Support", vendorFolders: true),
        Place(folder: s.appending(path: "Caches"), category: "Caches", vendorFolders: true),
        Place(folder: s.appending(path: "Preferences"), category: "Preferences"),
        Place(folder: s.appending(path: "Logs"), category: "Logs"),
        Place(folder: s.appending(path: "PDF Services"), category: "PDF Services", byID: false),
        Place(folder: s.appending(path: "Documentation/Applications"), category: "Help"),
        Place(folder: s, category: "Library"),
      ]
    }
    if let c = locations.userCacheDir {
      out.append(Place(folder: c, category: "Caches"))
      out.append(Place(folder: c.deletingLastPathComponent().appending(path: "T"), category: "Temporary Files"))
    }
    return out
  }

  var launchFolders: [URL] {
    [locations.lib("LaunchAgents"), locations.lib("LaunchDaemons")] + locations.systemLaunchFolders
  }

  var crashFolders: [URL] {
    [locations.lib("Logs/DiagnosticReports")] + (locations.systemLibrary.map { [$0.appending(path: "Logs/DiagnosticReports")] } ?? [])
  }

  static let crashExtensions: Set<String> = ["crash", "diag", "hang", "spin", "ips"]

  /// The children of a searched folder with whether each is a file, listed once per finder.
  func entries(_ folder: URL) -> [(url: URL, isFile: Bool)] {
    listing.get(folder) {
      FileSizer.children(of: folder).map { ($0, (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true) }
    }
  }

  /// Every file and folder that belongs to the app with this id and name: the full search the
  /// Uninstaller runs for an installed app, and the Leftovers tile for an id with no app left.
  public func files(bundleID: String, name: String?, bundle: URL? = nil) -> [ScanItem] {
    let m = AppMatcher(bundleID: bundleID, name: name)
    var seen = Set<String>()
    var out: [ScanItem] = []
    func add(_ url: URL, _ category: String) {
      guard seen.insert(url.standardizedFileURL.path).inserted, SafetyPolicy.canTrash(url, home: locations.home) else { return }
      out.append(ScanItem(url: url, size: FileSizer.size(of: url), category: category, modified: FileSizer.dates(url).modified))
    }

    for p in places {
      let top = p.folder == locations.library || p.folder == locations.systemLibrary
      for (url, file) in entries(p.folder) {
        let n = url.lastPathComponent
        if top, Self.standardFolders.contains(n.lowercased()) { continue }
        if n.hasPrefix(".") || n == "DiagnosticReports" { continue }
        if m.matches(n, isFile: file, byID: p.byID, byName: p.byName) { add(url, p.category); continue }
        // Vendor/Product folders: Application Support/Google/Chrome for "Google Chrome".
        if p.vendorFolders, m.usesName, m.words.count > 1, let first = m.name.split(separator: " ").first, n.lowercased() == first {
          let rest = AppMatcher(bundleID: "", name: m.name.split(separator: " ").dropFirst().joined(separator: " "))
          for (child, _) in entries(url) where Set(child.lastPathComponent.lowercased().split(separator: " ").map(String.init)) == rest.words {
            add(child, p.category)
          }
        }
      }
    }

    // launchd jobs: by file name, by AssociatedBundleIdentifiers, and by the labels of the app's own helpers.
    let labels = bundle.map(Self.helperLabels) ?? []
    for folder in launchFolders {
      let category = folder.lastPathComponent == "LaunchDaemons" ? "LaunchDaemons" : "LaunchAgents"
      for (url, _) in entries(folder) where url.pathExtension == "plist" {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        if m.matches(url.lastPathComponent, isFile: true, byName: false) || labels.contains(stem) { add(url, category); continue }
        let job = listing.job(url) { Self.launchJob(url) }
        if let label = job.label, labels.contains(label.lowercased()) { add(url, category); continue }
        if !m.id.isEmpty, job.associated.contains(where: { $0.lowercased() == m.id }) { add(url, category) }
      }
    }

    // Crash, hang and diagnostic reports start with the app's (or its executable's) name.
    let exec = bundle.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String }
    let prefixes = Set([name, exec].compactMap { $0?.lowercased() }.filter { $0.count >= AppMatcher.minNameLength })
    if !prefixes.isEmpty {
      for folder in crashFolders {
        for (url, _) in entries(folder) where Self.crashExtensions.contains(url.pathExtension.lowercased()) {
          let n = url.lastPathComponent.lowercased()
          if prefixes.contains(where: { n.hasPrefix($0 + "_") || n.hasPrefix($0 + "-") }) { add(url, "Crash Reports") }
        }
      }
    }

    // Older crash and hang logs: Logs/CrashReporter/<name>.crash.log, Logs/HangReporter/<name>/,
    // Application Support/CrashReporter/<name>_<id>.plist, in both Libraries.
    if !prefixes.isEmpty {
      for lib in [locations.library] + (locations.systemLibrary.map { [$0] } ?? []) {
        for (url, _) in entries(lib.appending(path: "Logs/CrashReporter")) {
          let n = url.lastPathComponent.lowercased()
          if prefixes.contains(where: { n.hasPrefix($0 + ".") || n.hasPrefix($0 + "_") }) { add(url, "Crash Reports") }
        }
        for (url, file) in entries(lib.appending(path: "Logs/HangReporter")) where !file && prefixes.contains(url.lastPathComponent.lowercased()) {
          add(url, "Crash Reports")
        }
        for (url, _) in entries(lib.appending(path: "Application Support/CrashReporter")) {
          let n = url.lastPathComponent.lowercased()
          if prefixes.contains(where: { n.hasPrefix($0 + "_") }) { add(url, "Crash Reports") }
        }
      }
    }

    // Plug-ins the app installed into the Libraries (preference panes, Quick Look, Spotlight, screen savers,
    // kernel extensions, audio plug-ins and the rest of `pluginFolders`).
    var shippedIDs: Set<String>?
    let shipped = { () -> Set<String> in
      if let s = shippedIDs { return s }
      let s = bundle.map(Self.shippedPluginIDs) ?? []
      shippedIDs = s
      return s
    }
    var pluginDirs = Self.pluginFolders.map { locations.lib($0) }
    if let s = locations.systemLibrary { pluginDirs += (Self.pluginFolders + Self.systemPluginFolders).map { s.appending(path: $0) } }
    for folder in pluginDirs {
      for (url, _) in entries(folder) where !url.lastPathComponent.hasPrefix(".") && Self.ownsPlugin(url, m, shipped: shipped) {
        add(url, "Plugins")
      }
    }

    // Privileged helper tools (SMPrivilegedExecutables) in /Library/PrivilegedHelperTools: named by their label.
    if let s = locations.systemLibrary {
      for (url, _) in entries(s.appending(path: "PrivilegedHelperTools")) {
        let n = url.lastPathComponent.lowercased()
        if labels.contains(n) || (!m.id.isEmpty && m.matchesID(n)) { add(url, "Privileged Helpers") }
      }
    }

    // For an installed app only, never for an id alone: its folder in Documents (exactly its name) and the
    // installers of it in Downloads. Both are listed but not ticked (`optInCategories`).
    if bundle != nil, m.usesName {
      for (url, file) in entries(locations.home.appending(path: "Documents")) where !file && url.lastPathComponent.lowercased() == m.name {
        add(url, "User Data")
      }
      for (url, _) in entries(locations.home.appending(path: "Downloads")) where Self.isInstaller(url.lastPathComponent, of: m) {
        add(url, "Installers")
      }
    }

    // Installer receipts whose package id contains the app's id.
    if locations.systemLibrary != nil, !m.id.isEmpty {
      for pkg in receipts() where m.matches(pkg, isFile: false, byName: false) {
        let base = URL(fileURLWithPath: "/private/var/db/receipts")
        let files = ["plist", "bom"].map { base.appending(path: "\(pkg).\($0)") }
        let size = files.reduce(Int64(0)) { $0 + FileSizer.size(of: $1) }
        if seen.insert(files[0].path).inserted { out.append(ScanItem(url: files[0], size: size, category: "Receipts", note: pkg)) }
      }
    }
    return out.sorted { $0.size > $1.size }
  }

  /// Package ids macOS has receipts for (`pkgutil --pkgs`), read once.
  public static let installedPackages: [String] = {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
    p.arguments = ["--pkgs"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { !$0.lowercased().hasPrefix("com.apple.") }
  }()

  /// Labels of the launchd jobs and privileged tools an app installs from inside its bundle.
  public static func helperLabels(_ app: URL) -> Set<String> {
    var out = Set<String>()
    let lib = app.appending(path: "Contents/Library")
    for url in FileSizer.children(of: lib.appending(path: "LaunchServices")) { out.insert(url.lastPathComponent.lowercased()) }
    for sub in ["LaunchAgents", "LaunchDaemons"] {
      for url in FileSizer.children(of: lib.appending(path: sub)) where url.pathExtension == "plist" {
        out.insert(url.deletingPathExtension().lastPathComponent.lowercased())
        if let l = launchJob(url).label { out.insert(l.lowercased()) }
      }
    }
    if let tools = Bundle(url: app)?.object(forInfoDictionaryKey: "SMPrivilegedExecutables") as? [String: Any] {
      out.formUnion(tools.keys.map { $0.lowercased() })
    }
    return out
  }

  /// A launchd plist's Label and AssociatedBundleIdentifiers (a string or an array).
  public static func launchJob(_ url: URL) -> (label: String?, associated: [String]) {
    guard let d = FileManager.default.contents(atPath: url.path),
          let p = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] else { return (nil, []) }
    let a = p["AssociatedBundleIdentifiers"]
    return (p["Label"] as? String, (a as? [String]) ?? (a as? String).map { [$0] } ?? [])
  }

  /// Bundle ids of the login-item helpers an app ships in Contents/Library/LoginItems, with their names.
  public static func loginHelpers(_ app: URL) -> [(id: String, name: String)] {
    FileSizer.children(of: app.appending(path: "Contents/Library/LoginItems")).compactMap { url in
      guard url.pathExtension == "app", let id = Bundle(url: url)?.bundleIdentifier else { return nil }
      return (id, url.deletingPathExtension().lastPathComponent)
    }
  }

  // MARK: Leftovers of removed apps

  /// Apps that are gone but left data. Candidate ids come from the names in ~/Library/Preferences
  /// and ~/Library/Containers, minus everything installed, registered or kept by an installed
  /// vendor (the `orphans` rules). Each candidate then gets the same full search as an installed
  /// app, so its Application Support, logs, launch agents and caches show up together under it.
  public func leftoverApps(installedIDs: Set<String>, teamIDs: Set<String> = []) -> [(id: String, items: [ScanItem])] {
    let sources = orphans(installedIDs: installedIDs, teamIDs: teamIDs, places: ["Preferences", "Containers"])
    var original: [String: String] = [:]
    for src in sources { let id = Self.normalize(Self.stem(src.url.lastPathComponent)).id; original[id.lowercased()] = original[id.lowercased()] ?? id }
    var ids = Set(original.keys)
    // A helper of a removed app goes with the app: com.foo.app.helper joins com.foo.app.
    ids = ids.filter { id in !ids.contains { id.hasPrefix($0 + ".") } }
    var claimed = Set<URL>()
    var out: [(String, [ScanItem])] = []
    // Longest ids first, so an item is listed under the most specific id that names it.
    for id in ids.sorted(by: { $0.count > $1.count }) {
      let items = files(bundleID: id, name: nil).filter { item in
        guard item.category != "Receipts", item.size > 0, !claimed.contains(item.url) else { return false }
        return now.timeIntervalSince(item.modified ?? now) >= minAge
      }
      guard !items.isEmpty else { continue }
      claimed.formUnion(items.map(\.url))
      out.append((original[id] ?? id, items))
    }
    return out.sorted { $0.1.reduce(0) { $0 + $1.size } > $1.1.reduce(0) { $0 + $1.size } }
  }

  /// `leftoverApps` with owners read from the installed apps, as `orphans(installed:)` does.
  public func leftoverApps(installed apps: [AppRecord]) -> [(id: String, items: [ScanItem])] {
    var ids = Set(apps.map(\.bundleID))
    var teams = Set<String>()
    for a in apps {
      ids.formUnion(AppInventory.nestedBundleIDs(in: a.url))
      if let t = AppInventory.teamID(of: a.url) { teams.insert(t) }
    }
    for f in helperFolders { ids.formUnion(Self.bundleIDs(under: f)) }
    return leftoverApps(installedIDs: ids, teamIDs: teams)
  }
}

/// Folder listings and parsed launchd plists shared by every search one finder runs, so
/// scanning many apps lists each Library folder once.
public final class FolderListing: @unchecked Sendable {
  private let lock = NSLock()
  private var folders: [URL: [(url: URL, isFile: Bool)]] = [:]
  private var jobs: [URL: (label: String?, associated: [String])] = [:]
  public init() {}

  func get(_ folder: URL, _ make: () -> [(url: URL, isFile: Bool)]) -> [(url: URL, isFile: Bool)] {
    if let v = lock.withLock({ folders[folder] }) { return v }
    let v = make()
    lock.withLock { folders[folder] = v }
    return v
  }

  func job(_ url: URL, _ make: () -> (label: String?, associated: [String])) -> (label: String?, associated: [String]) {
    if let v = lock.withLock({ jobs[url] }) { return v }
    let v = make()
    lock.withLock { jobs[url] = v }
    return v
  }
}

// MARK: What an uninstall runs besides moving files

/// Commands an uninstall runs around the move to the Trash. Built here so the rules can be
/// tested; the app runs them.
public struct UninstallSteps: Sendable, Equatable {
  /// Run as the user before files move (launchctl bootout, login-item removal).
  public var userBefore: [[String]] = []
  /// Shell commands for the one administrator prompt, before the fallback moves.
  public var adminBefore: [String] = []
  /// Run as the user after files moved (defaults delete).
  public var userAfter: [[String]] = []
  /// Shell commands for the administrator prompt, after the fallback moves (pkgutil --forget).
  public var adminAfter: [String] = []
  /// `adminBefore` and `adminAfter` as helper operations.
  public var adminBeforeOps: [RootOp] = []
  public var adminAfterOps: [RootOp] = []
  /// Items that are not files to move (package receipts).
  public var notTrashed: [URL] = []
  /// Remove the app's tile from the Dock.
  public var dockApps: [URL] = []

  public init() {}

  public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  /// `files` are the chosen items; `app` is set when the bundle itself is removed (not a reset).
  public static func plan(files: [URL], app: URL?, home: URL, uid: UInt32 = getuid()) -> UninstallSteps {
    var s = UninstallSteps()
    let prefs = home.appending(path: "Library/Preferences").standardizedFileURL.path
    let receipts = "/private/var/db/receipts"
    for f in files {
      let path = f.standardizedFileURL.path
      let folder = f.deletingLastPathComponent().lastPathComponent
      if path.hasPrefix(receipts + "/") {
        s.notTrashed.append(f)
        let pkg = f.deletingPathExtension().lastPathComponent
        s.adminAfter.append("/usr/sbin/pkgutil --forget \(quote(pkg))")
        s.adminAfterOps.append(.pkgForget(pkg))
      } else if f.pathExtension == "plist", folder == "LaunchDaemons" {
        s.adminBefore.append("/bin/launchctl bootout system \(quote(path))")
        s.adminBeforeOps.append(.bootout(path))
      } else if f.pathExtension == "plist", folder == "LaunchAgents" {
        s.userBefore.append(["/bin/launchctl", "bootout", "gui/\(uid)", path])
      } else if f.pathExtension == "plist", f.deletingLastPathComponent().standardizedFileURL.path == prefs {
        s.userAfter.append(["/usr/bin/defaults", "delete", f.deletingPathExtension().lastPathComponent])
      }
    }
    if let app {
      for h in LeftoverFinder.loginHelpers(app) {
        s.userBefore.append(["/bin/launchctl", "bootout", "gui/\(uid)/\(h.id)"])
        let n = h.name.replacingOccurrences(of: "\"", with: "")
        s.userBefore.append(["/usr/bin/osascript", "-e", "tell application \"System Events\" to if exists login item \"\(n)\" then delete login item \"\(n)\""])
      }
      s.dockApps.append(app)
    }
    return s
  }

  /// The Dock's preferences with the tiles of `app` removed, or nil when the Dock has none.
  public static func dockRemoving(_ app: URL, bundleID: String?, from dock: [String: Any]) -> [String: Any]? {
    let target = app.standardizedFileURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    func isApp(_ tile: Any) -> Bool {
      guard let t = (tile as? [String: Any])?["tile-data"] as? [String: Any] else { return false }
      if let id = bundleID, let b = t["bundle-identifier"] as? String, b.caseInsensitiveCompare(id) == .orderedSame { return true }
      guard let s = (t["file-data"] as? [String: Any])?["_CFURLString"] as? String else { return false }
      let p = (URL(string: s)?.path ?? s).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      return p == target
    }
    var out = dock
    var changed = false
    for key in ["persistent-apps", "persistent-others", "recent-apps"] {
      guard let tiles = dock[key] as? [Any] else { continue }
      let kept = tiles.filter { !isApp($0) }
      if kept.count != tiles.count { out[key] = kept; changed = true }
    }
    return changed ? out : nil
  }

  /// Where an item goes in the user's Trash; a short suffix keeps names unique.
  public static func trashDestination(_ url: URL, trash: URL) -> URL {
    trash.appending(path: "\(url.lastPathComponent) \(UUID().uuidString.prefix(8))")
  }

  /// One administrator script: unload system daemons, move root-owned items to the user's
  /// Trash (never delete), then forget package receipts. Each step runs even if one fails.
  /// `adminScript` as helper operations.
  public func adminOps(moving items: [(from: URL, to: URL)]) -> [RootOp] {
    adminBeforeOps + items.map { RootOp.trash(from: $0.from.path, to: $0.to.path) } + adminAfterOps
  }

  public func adminScript(moving items: [(from: URL, to: URL)]) -> String? {
    var lines = adminBefore.map { $0 + " 2>/dev/null" }
    for (from, to) in items {
      lines.append("/bin/mv -n \(Self.quote(from.path)) \(Self.quote(to.path))")
    }
    lines += adminAfter.map { $0 + " >/dev/null 2>&1" }
    return lines.isEmpty ? nil : lines.joined(separator: "; ")
  }
}

extension Trasher.Moved {
  /// An item moved to the Trash by the administrator fallback.
  public init(from original: URL, to trashed: URL) { self.init(original: original, trashed: trashed) }
}
