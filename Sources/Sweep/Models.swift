import AppKit
import Observation
import SweepCore

@MainActor @Observable
final class UninstallerModel {
  var apps: [AppRecord] = []
  var loading = false
  var current: AppRecord?
  var leftovers: [ScanItem] = []
  var selectedLeftovers: Set<URL> = []
  var search = ""
  var message: String?
  var lastMoved: [Trasher.Moved] = []
  /// Apps outside the application folders opened on directly: dragged to the Trash (the "Uninstall…" alert) or
  /// chosen in Finder ("Remove with Sweep"). Listed while they exist and until their files are gone.
  var trashed: [AppRecord] = []
  /// An app the Uninstaller should show expanded with its files ticked when it opens (the trashed-app alert).
  var focusApp: URL?
  let locations: Locations

  init(locations: Locations) { self.locations = locations }

  var filtered: [AppRecord] {
    search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.bundleID.localizedCaseInsensitiveContains(search) }
  }

  func load() {
    loading = true
    let loc = locations
    Task.detached {
      let a = AppInventory.scan(locations: loc, systemApps: AppInventory.systemAppsShown)
      await MainActor.run { self.apps = self.withTrashed(a); self.loading = false; if let c = self.current { self.select(a.first { $0.id == c.id }) } }
    }
  }

  func loadNow() { apps = withTrashed(AppInventory.scan(locations: locations, systemApps: AppInventory.systemAppsShown)) }

  /// The installed apps plus the trashed ones still in the Trash, by name.
  func withTrashed(_ installed: [AppRecord]) -> [AppRecord] {
    trashed.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) }
    let ids = Set(installed.map(\.bundleID))
    return (installed + trashed.filter { !ids.contains($0.bundleID) }).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  /// Lists an app (from the Trash, or anywhere Finder sent it from) and asks the Uninstaller to open on it.
  func addTrashed(_ app: AppRecord) {
    let needsLoad = apps.isEmpty && !loading
    defer { if needsLoad { load() } }
    trashed.removeAll { $0.url == app.url }
    trashed.append(app)
    apps = withTrashed(apps.filter { !$0.isInTrash })
    focusApp = app.url
  }

  func select(_ app: AppRecord?) {
    current = app
    guard let app else { leftovers = []; return }
    leftovers = LeftoverFinder(locations: locations).leftovers(for: app)
    selectedLeftovers = Set(leftovers.filter { !LeftoverFinder.optInCategories.contains($0.category) }.map(\.url))
  }

  var removalBytes: Int64 { (current?.size ?? 0) + leftovers.filter { selectedLeftovers.contains($0.url) }.reduce(0) { $0 + $1.size } }

  /// Quits the app, then moves it and the chosen leftovers to the Trash.
  /// `keepApp` resets the app instead (only its support files go).
  func remove(keepApp: Bool) {
    guard let app = current else { return }
    for r in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) { r.terminate() }
    var urls = leftovers.filter { selectedLeftovers.contains($0.url) }.map(\.url)
    if !keepApp { urls.insert(app.url, at: 0) }
    let r = UninstallRunner.run([.init(app: app, removeApp: !keepApp, files: urls.filter { $0 != app.url })], home: locations.home)
    lastMoved = r.moved
    message = r.failed.isEmpty
      ? "\(keepApp ? "Reset" : "Removed") \(app.name), freed \(ByteFormat.string(r.freed))."
      : "\(r.failed.count) item(s) could not be moved: \(r.failed[0].1). Apps in /Applications may need Finder."
    if !keepApp, r.moved.contains(where: { $0.original == app.url }) { apps.removeAll { $0.id == app.id }; current = nil; leftovers = [] }
    else { select(app) }
  }

  func undo() {
    Trasher(home: locations.home).restore(lastMoved)
    lastMoved = []
    message = nil
    load()
  }
}

@MainActor @Observable
final class DiskMapModel {
  var root: URL
  var path: [SizeNode] = []
  var loading = false
  /// Stop was pressed and is waiting for "Stop the scan before it completes?".
  var confirmStop = false
  /// The last scan was stopped before it finished ("Not enough to chart").
  var stopped = false
  /// How much of the scan is done (0–1), for the ring around Stop.
  var progress: Double = 0
  var lastMoved: [Trasher.Moved] = []
  /// What is ticked on the map; it outlives folder changes and is cleared by a new scan.
  var selection = DiskMapSelection()
  let home: URL
  @ObservationIgnored private var flag = CancelFlag()

  init(root: URL, home: URL) { self.root = root; self.home = home }

  var current: SizeNode? { path.last }

  func scan(_ url: URL? = nil) {
    if let url { root = url }
    flag.cancel(); flag = CancelFlag()
    let flag = flag, root = root
    loading = true
    stopped = false
    progress = 0
    path = []
    selection.removeAll()
    let meter = DiskMapProgress(expected: DiskMapProgress.expectedBytes(for: root))
    Task { @MainActor [weak self] in
      while let self, self.loading, !flag.value {
        self.progress = max(self.progress, meter.fraction)
        try? await Task.sleep(for: .milliseconds(150))
      }
    }
    Task.detached(priority: .userInitiated) {
      let n = DiskMap.build(root, depth: 3, progress: meter) { flag.value }
      await MainActor.run {
        guard !flag.value else { return }
        self.progress = 1
        self.path = [n]; self.loading = false
        // Disk Map is a scanning module like the rest: it plays ScanFinished when the map is ready.
        Sounds.play(.scanDone)
      }
    }
  }

  func scanNow() { path = [DiskMap.build(root, depth: 3)] }

  /// A stopped Disk Map scan shows "Not enough to chart" with
  /// Start over, and plays ScanFinished as that screen comes up.
  func stop() {
    confirmStop = false
    guard loading else { return }
    flag.cancel(); loading = false; stopped = true
    Sounds.play(.scanDone)
  }

  /// Back to the start screen.
  func startOver() { flag.cancel(); loading = false; stopped = false; path = []; selection.removeAll() }

  func open(_ node: SizeNode) {
    guard node.isFolder else { return }
    if node.children.isEmpty, let i = path.indices.last {
      let deeper = DiskMap.build(node.url, depth: 2)
      _ = i
      path.append(deeper)
    } else {
      path.append(node)
    }
  }

  func up(to index: Int) { path = Array(path.prefix(index + 1)) }

  /// The removal in progress or just finished (DiskMapRemoval.swift); nil when none is on screen.
  var removal: DiskMapRemovalRun?
  @ObservationIgnored var removalJob = DiskMapRemovalJob()

  func trash(_ node: SizeNode) { remove([node]) }
}

