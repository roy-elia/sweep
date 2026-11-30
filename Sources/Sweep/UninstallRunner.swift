import AppKit
import SweepCore

/// Runs an uninstall: unloads launchd jobs and login helpers, moves the files to the Trash
/// (root-owned ones through one administrator prompt that also moves them to the Trash), then
/// clears cached preferences, forgets package receipts and takes the app off the Dock.
enum UninstallRunner {
  struct Job: Sendable {
    let app: AppRecord
    let removeApp: Bool
    let files: [URL]
  }

  static func run(_ jobs: [Job], home: URL) -> Trasher.Result {
    var steps = UninstallSteps()
    var urls: [URL] = []
    var bundleIDs: [URL: String] = [:]
    for j in jobs {
      let s = UninstallSteps.plan(files: j.files, app: j.removeApp ? j.app.url : nil, home: home)
      steps.userBefore += s.userBefore; steps.adminBefore += s.adminBefore
      steps.userAfter += s.userAfter; steps.adminAfter += s.adminAfter
      steps.notTrashed += s.notTrashed; steps.dockApps += s.dockApps
      bundleIDs[j.app.url] = j.app.bundleID
      urls += (j.removeApp ? [j.app.url] : []) + j.files.filter { !s.notTrashed.contains($0) }
    }
    // A test home (self-test, fixtures) only moves files: launchd, preferences and the Dock are this Mac's.
    if home.standardizedFileURL != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL { steps = UninstallSteps() }
    for argv in steps.userBefore { _ = MaintenanceRunner.tool(argv[0], Array(argv.dropFirst())) }
    var r = Trasher(home: home).trash(urls)

    // Root-owned items the Trasher could not move, outside the home folder and allowed by SafetyPolicy.
    let homePath = home.standardizedFileURL.path
    let system = r.failed.map(\.0).filter {
      !$0.standardizedFileURL.path.hasPrefix(homePath + "/") && SafetyPolicy.canTrash($0, home: home) && FileManager.default.fileExists(atPath: $0.path)
    }
    let moves = system.map { ($0, UninstallSteps.trashDestination($0, trash: home.appending(path: ".Trash"))) }
    if let script = steps.adminScript(moving: moves) {
      let sizes = Dictionary(system.map { ($0, FileSizer.size(of: $0)) }, uniquingKeysWith: { a, _ in a })
      _ = MaintenanceRunner.root(steps.adminOps(moving: moves), fallback: script)
      let moved = moves.filter { !FileManager.default.fileExists(atPath: $0.0.path) && FileManager.default.fileExists(atPath: $0.1.path) }
      let done = Set(moved.map(\.0))
      r.failed.removeAll { done.contains($0.0) }
      r.moved += moved.map { Trasher.Moved(from: $0.0, to: $0.1) }
      r.freed += moved.reduce(0) { $0 + (sizes[$1.0] ?? 0) }
    }
    for argv in steps.userAfter { _ = MaintenanceRunner.tool(argv[0], Array(argv.dropFirst())) }

    let gone = Set(r.moved.map(\.original))
    removeDockTiles(steps.dockApps.filter(gone.contains).map { ($0, bundleIDs[$0]) })
    return r
  }

  /// Edits com.apple.dock through `defaults export/import` and restarts the Dock, only when
  /// one of the apps has a tile there.
  static func removeDockTiles(_ apps: [(URL, String?)]) {
    guard !apps.isEmpty else { return }
    let tmp = FileManager.default.temporaryDirectory.appending(path: "sweep-dock-\(UUID().uuidString).plist")
    defer { try? FileManager.default.removeItem(at: tmp) }
    guard MaintenanceRunner.tool("/usr/bin/defaults", ["export", "com.apple.dock", tmp.path]) == nil,
          let d = FileManager.default.contents(atPath: tmp.path),
          var dock = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] else { return }
    var changed = false
    for (url, id) in apps {
      if let edited = UninstallSteps.dockRemoving(url, bundleID: id, from: dock) { dock = edited; changed = true }
    }
    guard changed, let out = try? PropertyListSerialization.data(fromPropertyList: dock, format: .binary, options: 0),
          (try? out.write(to: tmp)) != nil,
          MaintenanceRunner.tool("/usr/bin/defaults", ["import", "com.apple.dock", tmp.path]) == nil else { return }
    _ = MaintenanceRunner.tool("/usr/bin/killall", ["Dock"])
  }

  /// Unloads the user launch agents among `urls` before they move to the Trash.
  static func bootoutAgents(_ urls: [URL], home: URL) {
    guard home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL else { return }
    for argv in UninstallSteps.plan(files: urls, app: nil, home: home).userBefore {
      _ = MaintenanceRunner.tool(argv[0], Array(argv.dropFirst()))
    }
  }
}
