import AppKit
import Observation
import SweepCore

@MainActor @Observable
final class AppModel {
  var selection: Module = .quickCheck {
    didSet {
      guard selection != oldValue, !isReturning else { return }
      navigationHistory.removeAll { $0 == selection }
      navigationHistory.append(oldValue)
    }
  }
  /// Shell-level history only. Module screens own their own review/complete exits.
  private(set) var navigationHistory: [Module] = []
  @ObservationIgnored private var isReturning = false
  /// Set once any module has finished a scan. Sweep keeps the icon rail on every
  /// start screen after that, even after Start Over has cleared every module's results.
  /// View › Hide Sidebar: the module sidebar shows symbols only. Remembered between launches.
  /// False when the running app cannot read protected folders (other apps' containers, the Trash, Mail, Safari):
  /// scans then find less than they should. Checked at launch and each time Sweep comes to the front.
  var fullDiskAccess = true
  /// The person put the access notice away for this run.
  var accessNoticeDismissed = false
  func refreshFullDiskAccess() { fullDiskAccess = ThreatScanner.hasFullDiskAccess(home: locations.home) }

  var sidebarHidden = UserDefaults.standard.bool(forKey: "sidebarHidden") {
    didSet { UserDefaults.standard.set(sidebarHidden, forKey: "sidebarHidden") }
  }
  var stats = SystemStats.read()
  var settings = SweepSettings.load()
  let locations: Locations
  let flows: [Module: ModuleFlow]
  let uninstaller: UninstallerModel
  let diskMap: DiskMapModel

  init(locations: Locations = .current, network: Bool = true,
       settingsSource: @escaping @Sendable () -> SweepSettings = { SweepSettings.load() }) {
    self.locations = locations
    flows = Catalog.all(locations, settings: settingsSource, network: network)
    uninstaller = UninstallerModel(locations: locations)
    // Sweep starts on the start-up disk ("Macintosh HD"); a stand-in home (tests, snapshots) keeps itself.
    let startup = locations.home == FileManager.default.homeDirectoryForCurrentUser ? URL(fileURLWithPath: "/") : locations.home
    diskMap = DiskMapModel(root: startup, home: locations.home)
    applySkipped()
    for f in flows.values {
      f.onScanned = { [weak self] m in self?.recordScan(m) }
      f.onIgnoreChanged = { [weak self] in self?.reloadIgnore() }
    }
    reloadIgnore()
  }

  // MARK: External drives

  var drives: [Drive] = ExternalDrives.list()
  @ObservationIgnored private var mountObservers: [NSObjectProtocol] = []

  func watchDrives() {
    guard mountObservers.isEmpty else { return }
    let nc = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
      mountObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in
          guard let self else { return }
          let before = self.drives
          self.drives = ExternalDrives.list()
          BackgroundMonitor.shared.drivesChanged(before: before, after: self.drives, model: self)
        }
      })
    }
  }

  /// Finds junk on a drive and asks before deleting it (it cannot go to the Trash).
  /// Returns bytes freed, or nil if cancelled or there was nothing to clean.
  @discardableResult
  func cleanDrive(_ d: Drive, ask: Bool = true, remove: ((URL) throws -> Void)? = nil) -> Int64? {
    let items = DriveJunk.scan(d.url)
    let bytes = items.reduce(0) { $0 + $1.size }
    guard !items.isEmpty else {
      if ask { info("\(d.name) is already clean", "No Trash items or Mac metadata files were found.") }
      return nil
    }
    if ask {
      let alert = NSAlert()
      alert.messageText = "Delete \(ByteFormat.string(bytes)) of junk from \(d.name)?"
      alert.informativeText = "\(items.count) items: this drive's Trash and \"._\" metadata files macOS leaves on non-Mac disks. They are deleted for good, not moved to the Trash."
      alert.addButton(withTitle: "Delete")
      alert.addButton(withTitle: "Cancel")
      alert.buttons.first?.hasDestructiveAction = true
      NSApp.activate()
      guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    }
    let r = remove.map { DriveJunk.clean(items, root: d.url, remove: $0) } ?? DriveJunk.clean(items, root: d.url)
    flow(.cleanup).log.append(LogEntry(module: "cleanup", tool: "External Drive Junk", bytes: r.freed, items: items.map(\.url.path)))
    drives = ExternalDrives.list()
    return r.freed
  }

  /// Unmounts and ejects a drive; the self-test swaps in a fake.
  @ObservationIgnored var unmount: (URL) throws -> Void = { try NSWorkspace.shared.unmountAndEjectDevice(at: $0) }

  /// Ejects every external drive, one after another (each cleaned first when that setting is on).
  func ejectAll() { for d in drives { eject(d) } }

  func eject(_ d: Drive) {
    if settings.cleanOnEject { cleanDrive(d, ask: false) }
    do { try unmount(d.url) }
    catch { info("Could not eject \(d.name)", "\(error.localizedDescription) Close whatever is using it and retry.") }
    drives = ExternalDrives.list()
  }

  private func info(_ title: String, _ text: String) {
    let a = NSAlert(); a.messageText = title; a.informativeText = text; NSApp.activate(); a.runModal()
  }

  var report: HealthReport { health }

  var ignoreEntries: [IgnoreList.Entry] = []
  /// The shared Ignore List plus what Threat Removal ignores (kept in its own list, by path or developer Team ID).
  func reloadIgnore() {
    ignoreEntries = flow(.cleanup).ignore.entries() + Self.malwareEntries(MalwareIgnoreList())
      + UpdaterRules.ignoredIDs().sorted().map { IgnoreList.Entry(key: Self.updaterKeyPrefix + $0, tool: "Updater") }
  }
  func unignore(_ keys: Set<String>) {
    let malware = MalwareIgnoreList()
    for k in keys {
      if k.hasPrefix(Self.updaterKeyPrefix) { UpdaterRules.unignore(String(k.dropFirst(Self.updaterKeyPrefix.count))) }
      else if k.hasPrefix(Self.teamKeyPrefix) { malware.unignore(teamID: String(k.dropFirst(Self.teamKeyPrefix.count))) }
      else if malware.paths.contains(k) { malware.unignore(path: k) }
    }
    flow(.cleanup).ignore.remove(keys.filter { !$0.hasPrefix(Self.teamKeyPrefix) && !$0.hasPrefix(Self.updaterKeyPrefix) })
    reloadIgnore()
  }

  static let teamKeyPrefix = "team:"
  /// Updates ignored in the Updater (kept by bundle id in `UpdaterRules`), listed under Updater.
  static let updaterKeyPrefix = "updater:"
  static func updaterAppName(_ key: String) -> String {
    let id = String(key.dropFirst(updaterKeyPrefix.count))
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
  }
  static func malwareEntries(_ list: MalwareIgnoreList) -> [IgnoreList.Entry] {
    list.paths.sorted().map { IgnoreList.Entry(key: $0, tool: "Threat Removal") }
      + list.teamIDs.sorted().map { IgnoreList.Entry(key: teamKeyPrefix + $0, tool: "Threat Removal") }
  }
  func ignoreFolder(_ url: URL, tool: String = "Settings") { flow(.cleanup).ignore.add([url], tool: tool); reloadIgnore() }

  /// When each module last finished a scan.
  var lastScans: [String: Date] = (UserDefaults.standard.dictionary(forKey: "lastScans") as? [String: Date]) ?? [:]
  var battery: BatteryInfo?

  /// Sends alerts; the self-test swaps in one that records instead of posting.
  var notifier: Notifier = .shared

  func recordScan(_ m: Module) {
    if !NSApp.isActive || notifier !== Notifier.shared {
      let f = flow(m)
      let threats = f.tiles.filter { $0.id == "threats" || $0.id == "care.protection" }.reduce(0) { $0 + $1.items.count }
      let updates = f.tiles.filter { $0.id == "updates" || $0.id == "care.applications" }.reduce(0) { $0 + $1.items.count }
      notifier.afterScan(threats: threats, updates: updates, settings: settings.alerts)
    }
    ActivityRecords.recordScan(flow(m))
    if m == .quickCheck, notifier === Notifier.shared, !NSApp.isActive {
      notifier.quickCheckFinished(cleaned: nil, found: flow(m).tiles.reduce(0) { $0 + $1.total }, settings: settings.alerts)
    }
    lastScans[m.rawValue] = Date()
    if m == .quickCheck { for k in ["cleanup", "protection", "performance", "applications", "clutter"] { lastScans[k] = Date() } }
    UserDefaults.standard.set(lastScans, forKey: "lastScans")
  }

  func refreshActivity() {
    refreshStats()
    Task.detached { let b = BatteryInfo.read(); await MainActor.run { self.battery = b } }
  }

  func flow(_ m: Module) -> ModuleFlow { flows[m]! }

  var canNavigateBack: Bool { !navigationHistory.isEmpty }

  func navigate(to module: Module) {
    guard module != selection else { return }
    selection = module
  }

  func goBack() {
    guard let previous = navigationHistory.popLast() else { return }
    isReturning = true
    selection = previous
    isReturning = false
  }

  /// Favourite tools in Toolkit, by tile id.
  var favorites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "favorites") ?? []) {
    didSet { UserDefaults.standard.set(Array(favorites), forKey: "favorites") }
  }

  /// Quick Check leaves out the modules unticked for it; every other module the tools unticked for its own scan.
  private func applySkipped() {
    for (m, f) in flows { f.skipped = Set(m == .quickCheck ? settings.careOff : settings.scanOff) }
  }

  func applySettings() {
    settings.save()
    applySkipped()
    if Bundle.main.bundleIdentifier != nil { MalwareWatch.shared.apply(settings, model: self) }
  }
  func refreshStats() { stats = SystemStats.read() }
}

struct SweepSettings: Codable, Equatable {
  var largeFileMB: Int64 = 50
  var oldFileDays: Int = 365
  var duplicateMinKB: Int64 = 100
  /// Folder Duplicates & Clutter scans; nil means the home folder.
  var scopePath: String?
  /// Quick Check areas turned off (tile ids).
  var careOff: [String] = []
  /// Tools left out of their own module's scan (tile ids; Settings → Scanning).
  var scanOff: [String] = []
  var alerts = AlertSettings()
  /// Remove junk from an external drive right before Sweep ejects it.
  var cleanOnEject = false
  /// How much the Threat Removal scan covers.
  var malwareDepth = MalwareScanDepth.balanced
  /// Walk connected external drives in Quick and Balanced scans too (Deep always does).
  var scanExternalDrives = false
  /// Malware scan options: open disk images, open archives and installers, read Mail attachments, skip cloud folders.
  var scanDiskImages = true
  var scanArchives = true
  var scanMailAttachments = true
  var excludeCloudFiles = true
  /// Check new files in startup folders, Applications and Downloads while Sweep runs.
  var malwareMonitor = true
  /// Run a Quick malware scan unattended every `backgroundScanDays`.
  var backgroundScan = true
  var backgroundScanDays = 7

  init(largeFileMB: Int64 = 50) { self.largeFileMB = largeFileMB }

  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    largeFileMB = try c.decodeIfPresent(Int64.self, forKey: .largeFileMB) ?? 50
    oldFileDays = try c.decodeIfPresent(Int.self, forKey: .oldFileDays) ?? 365
    duplicateMinKB = try c.decodeIfPresent(Int64.self, forKey: .duplicateMinKB) ?? 100
    scopePath = try c.decodeIfPresent(String.self, forKey: .scopePath)
    careOff = try c.decodeIfPresent([String].self, forKey: .careOff) ?? []
    scanOff = try c.decodeIfPresent([String].self, forKey: .scanOff) ?? []
    alerts = try c.decodeIfPresent(AlertSettings.self, forKey: .alerts) ?? AlertSettings()
    cleanOnEject = try c.decodeIfPresent(Bool.self, forKey: .cleanOnEject) ?? false
    malwareDepth = (try c.decodeIfPresent(String.self, forKey: .malwareDepth)).flatMap(MalwareScanDepth.init(rawValue:)) ?? .balanced
    scanExternalDrives = try c.decodeIfPresent(Bool.self, forKey: .scanExternalDrives) ?? false
    scanDiskImages = try c.decodeIfPresent(Bool.self, forKey: .scanDiskImages) ?? true
    scanArchives = try c.decodeIfPresent(Bool.self, forKey: .scanArchives) ?? true
    scanMailAttachments = try c.decodeIfPresent(Bool.self, forKey: .scanMailAttachments) ?? true
    excludeCloudFiles = try c.decodeIfPresent(Bool.self, forKey: .excludeCloudFiles) ?? true
    malwareMonitor = try c.decodeIfPresent(Bool.self, forKey: .malwareMonitor) ?? true
    backgroundScan = try c.decodeIfPresent(Bool.self, forKey: .backgroundScan) ?? true
    backgroundScanDays = try c.decodeIfPresent(Int.self, forKey: .backgroundScanDays) ?? 7
  }

  func scope(_ loc: Locations) -> URL {
    guard let p = scopePath, FileManager.default.fileExists(atPath: p) else { return loc.home }
    return URL(fileURLWithPath: p)
  }

  static func load() -> SweepSettings {
    guard let d = UserDefaults.standard.data(forKey: "settings"), let s = try? JSONDecoder().decode(SweepSettings.self, from: d) else { return SweepSettings() }
    return s
  }
  func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "settings") }
}
