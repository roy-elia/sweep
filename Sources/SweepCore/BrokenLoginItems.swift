import Foundation

/// Login items and launch agents or daemons whose program is gone.
/// Launch plists come from ~/Library/LaunchAgents and the system launch folders. A plist is broken
/// when its Program (or ProgramArguments[0], joined to WorkingDirectory when relative) is missing,
/// or when it names no program at all. Plists that cannot be read, programs in folders this user
/// cannot look into, and privileged helpers an installed app declares are never called broken.
public struct BrokenLoginItems: Sendable {
  public static let scheme = "sweep-loginitem"
  public let locations: Locations
  public init(locations: Locations) { self.locations = locations }

  public func scan() -> [ScanItem] {
    launchPlists() + (locations.home == FileManager.default.homeDirectoryForCurrentUser ? Self.loginItems(Self.readLoginItems()) : [])
  }

  // MARK: Launch agents and daemons

  func launchPlists() -> [ScanItem] {
    let helpers = Self.declaredHelpers(LanguageFiles.apps(in: locations.applicationFolders))
    let folders = [locations.lib("LaunchAgents")] + locations.systemLaunchFolders
    return folders.flatMap { folder in
      FileSizer.children(of: folder).compactMap { url -> ScanItem? in
        guard url.pathExtension == "plist", !helpers.contains(url.deletingPathExtension().lastPathComponent),
              let dict = JunkScanner.plist(url), let missing = Self.missingProgram(dict, home: locations.home),
              !helpers.contains(dict["Label"] as? String ?? "") else { return nil }
        return ScanItem(url: url, size: FileSizer.size(of: url), category: "Orphaned Login Items",
                        note: missing.isEmpty ? "No program set" : missing)
      }
    }
  }

  /// The program path that is missing ("" when none is set), or nil when the plist is fine or cannot be judged.
  static func missingProgram(_ dict: [String: Any], home: URL) -> String? {
    let raw = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first
    guard let raw, !raw.isEmpty else {
      // Agents run from an app bundle (SMAppService) name a BundleProgram instead.
      return dict["BundleProgram"] == nil ? "" : nil
    }
    var path = raw
    if path == "~" || path.hasPrefix("~/") { path = home.path + path.dropFirst() }
    if !path.hasPrefix("/"), let wd = dict["WorkingDirectory"] as? String, !wd.isEmpty {
      let base = wd == "~" || wd.hasPrefix("~/") ? home.path + wd.dropFirst() : wd
      path = URL(fileURLWithPath: base).appending(path: path).standardizedFileURL.path
    }
    // A bare name is looked up on PATH by launchd: not something to judge from here.
    guard path.hasPrefix("/") else { return nil }
    if FileManager.default.fileExists(atPath: path) { return nil }
    // Only call it missing when the nearest existing folder can be searched by this user.
    var dir = URL(fileURLWithPath: path).deletingLastPathComponent()
    while !FileManager.default.fileExists(atPath: dir.path), dir.pathComponents.count > 1 { dir = dir.deletingLastPathComponent() }
    return access(dir.path, X_OK) == 0 ? path : nil
  }

  /// Labels of privileged helpers apps declare (SMPrivilegedExecutables); their plists are left alone.
  static func declaredHelpers(_ apps: [URL]) -> Set<String> {
    Set(apps.flatMap { app in
      (JunkScanner.plist(app.appending(path: "Contents/Info.plist"))?["SMPrivilegedExecutables"] as? [String: Any])?.keys.map { $0 } ?? []
    })
  }

  // MARK: Login Items list

  /// (name, path) of each login item, read through System Events. [] when it is not allowed or times out.
  static func readLoginItems() -> [(name: String, path: String)] {
    let script = """
    set out to ""
    tell application "System Events"
      repeat with i in every login item
        set p to path of i
        if p is missing value then set p to ""
        set out to out & (name of i) & tab & p & linefeed
      end repeat
    end tell
    return out
    """
    guard let text = JunkTools.output("/usr/bin/osascript", ["-e", script], timeout: 10) else { return [] }
    return text.split(separator: "\n").compactMap { line in
      let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      guard let name = parts.first, !name.isEmpty else { return nil }
      return (name, parts.count > 1 ? parts[1] : "")
    }
  }

  /// Login items whose target is missing (or that have none).
  static func loginItems(_ entries: [(name: String, path: String)]) -> [ScanItem] {
    entries.filter { $0.path.isEmpty || !FileManager.default.fileExists(atPath: $0.path) }.map { e in
      var c = URLComponents()
      c.scheme = scheme
      c.path = "/" + e.name.replacingOccurrences(of: "/", with: ":")
      return ScanItem(url: c.url!, size: 0, category: "Orphaned Login Items", note: e.path.isEmpty ? "Login item with no target" : e.path)
    }
  }

  /// Removes login items by name through System Events. Returns error lines.
  public static func removeLoginItems(_ items: [ScanItem]) -> [String] {
    items.compactMap { i in
      guard i.url.scheme == scheme else { return nil }
      let name = i.url.lastPathComponent.replacingOccurrences(of: ":", with: "/")
        .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
      return JunkTools.output("/usr/bin/osascript", ["-e", "tell application \"System Events\" to delete login item \"\(name)\""], timeout: 20) == nil
        ? "\(i.url.lastPathComponent): could not remove the login item" : nil
    }
  }
}

/// Items in System Junk that are not files to move: document versions and login items.
public enum SpecialJunkItems {
  /// Removes the special items and returns the rest for the Trasher.
  public static func remove(_ items: [ScanItem], home: URL) -> (rest: [ScanItem], freed: Int64, errors: [String]) {
    let versions = items.filter { $0.url.scheme == DocumentVersions.scheme }
    let logins = items.filter { $0.url.scheme == BrokenLoginItems.scheme }
    let quarantine = items.filter { $0.url.scheme == QuarantineLog.scheme }
    let hasSimulators = items.contains { SimulatorRemoval.isSimulator($0) || SimulatorRemoval.isRuntime($0) }
    guard !versions.isEmpty || !logins.isEmpty || !quarantine.isEmpty || hasSimulators else { return (items, 0, []) }
    let v = DocumentVersions.remove(versions, trash: home.appending(path: ".Trash"))
    let e = BrokenLoginItems.removeLoginItems(logins)
    let q = QuarantineLog.clear(quarantine)
    let special: Set<String> = [DocumentVersions.scheme, BrokenLoginItems.scheme, QuarantineLog.scheme]
    let files = items.filter { !special.contains($0.url.scheme ?? "") }
    let sim: (rest: [ScanItem], freed: Int64) = hasSimulators ? SimulatorRemoval.remove(files) : (files, 0)
    return (sim.rest, v.freed + q.freed + sim.freed, v.errors + e + q.errors)
  }
}
