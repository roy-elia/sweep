import Foundation
import SweepCore

// Cloud Files in Duplicates & Clutter: the tile, and the two things it can do with the chosen files.

extension Catalog {
  static func cloudFiles() -> Tile {
    let t = Tile("cloud", "Cloud Files", symbol: "icloud.fill",
         blurb: "Files in iCloud Drive, Google Drive, OneDrive and Dropbox. Remove local copies and keep them in the cloud.",
         action: .cloud, empty: "No cloud files") { loc in
      let real = loc.home == FileManager.default.homeDirectoryForCurrentUser
      let scans = CloudFiles.scan(home: loc.home, volumes: real ? URL(fileURLWithPath: "/Volumes") : nil)
      // Nothing is ticked: both actions are the user's call.
      return (CloudFiles.groups(scans), [], CloudFiles.note(scans))
    }
    t.noun = "cloud files"
    return t
  }
}

extension ModuleFlow {
  /// Chosen items each action applies to. Removing the local copy needs a downloaded file the service can evict.
  static func cloudItems(_ t: Tile, trash: Bool) -> [ScanItem] {
    t.selectedItems.filter { $0.locked == nil && (trash || $0.category == CloudFiles.downloaded) }
  }

  /// `trash: false` removes local copies (files stay in the cloud); `true` moves files to the Trash,
  /// which deletes them from the cloud and the user's other devices too.
  func runCloud(_ t: Tile, trash: Bool) async {
    let chosen = Set(Self.cloudItems(t, trash: trash).map(\.url))
    guard !chosen.isEmpty else { return }
    phase = .working
    workingTitle = trash ? "Moving Cloud Files to the Trash…" : "Removing Local Copies…"
    let work = t.groups.compactMap { g -> (ScanGroup, [ScanItem])? in
      let i = g.items.filter { chosen.contains($0.url) }
      return i.isEmpty ? nil : (g, i)
    }
    steps = work.map { WorkStep(title: $0.0.title, detail: "\($0.1.count) \($0.1.count == 1 ? "file" : "files")") }
    t.state = .working
    var freed: Int64 = 0, failures: [String] = [], done: [URL] = []
    let home = locations.home
    for (n, (_, items)) in work.enumerated() {
      steps[n].state = .running
      let urls = items.map(\.url)
      let errs: [String]
      if trash {
        let r = await Task.detached { Trasher(home: home).trash(urls) }.value
        t.lastMoved += r.moved
        done += r.moved.map(\.original)
        freed += r.freed
        errs = r.failed.map { "\($0.0.lastPathComponent): \($0.1)" }
      } else {
        let r = await Task.detached { CloudEvictor.standard.evict(urls) }.value
        done += r.evicted
        freed += r.freed
        errs = r.failed.map { "\($0.0.lastPathComponent): \($0.1)" }
      }
      failures += errs
      steps[n].state = errs.isEmpty ? .done : .failed
    }
    if !done.isEmpty {
      log.append(LogEntry(module: module.rawValue, tool: t.title, bytes: freed, items: done.map(\.path)))
    }
    // Rescan so sizes and download states are current.
    let s = t.scanner, loc = locations
    deliver(t, await Task.detached { s(loc) }.value)
    let what = trash ? "\(done.count) \(done.count == 1 ? "File" : "Files") Moved to the Trash" : "\(ByteFormat.string(freed)) Freed, Kept in the Cloud"
    t.state = failures.isEmpty ? .done(what) : .failed(failures.prefix(2).joined(separator: "\n"))
    t.included = false
    try? await Task.sleep(for: .milliseconds(500))
    phase = .results
    let failed = steps.filter { if case .failed = $0.state { return true }; return false }.count
    completion = CompletionSummary(outcome: failed == 0 ? .success : .partial,
                                   taskCount: 1,
                                   completedSteps: steps.count - failed,
                                   failedSteps: failed)
  }
}

// MARK: Accounts

/// The cloud accounts Cloud Files lists and the one it scans. Sweep lists each
/// account with a radio button and scans one at a time; "…" disconnects one and Add a Cloud Service brings it
/// back. Sweep keeps the choice and the hidden accounts in its defaults.
enum CloudAccounts {
  static let selectedKey = "CloudAccount"
  static let hiddenKey = "CloudHiddenAccounts"

  static var hidden: Set<String> { Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }

  static func setHidden(_ id: String, _ on: Bool) {
    var h = hidden
    if on { h.insert(id) } else { h.remove(id) }
    UserDefaults.standard.set(Array(h).sorted(), forKey: hiddenKey)
  }

  static func select(_ id: String) { UserDefaults.standard.set(id, forKey: selectedKey) }

  /// The accounts on this Mac that are not disconnected.
  static func visible(home: URL) -> [CloudAccount] {
    let h = hidden
    return CloudLocator(home: home).accounts().filter { !h.contains($0.id) }
  }

  /// The chosen account, else the first one listed.
  static func selected(in accounts: [CloudAccount]) -> CloudAccount? {
    let id = UserDefaults.standard.string(forKey: selectedKey)
    return accounts.first { $0.id == id } ?? accounts.first
  }

  /// "iCloud", for "Scanning iCloud storage…".
  static var selectedServiceName: String {
    UserDefaults.standard.string(forKey: selectedKey).flatMap(CloudAccount.provider(ofID:))?.shortTitle ?? "cloud"
  }
}

/// The chosen account's files, read once per scan: the first card reads them and the other cards reuse them.
final class CloudAccountScan: @unchecked Sendable {
  static let shared = CloudAccountScan()
  struct Result: Sendable {
    let account: CloudAccount
    let scan: CloudScan
    /// iCloud space left on the account, when macOS reports it.
    let quotaFree: Int64?
  }
  private let lock = NSLock()
  private var cached: Result?

  var last: Result? { lock.withLock { cached } }

  func read(home: URL, fresh: Bool) -> Result? {
    let accounts = CloudAccounts.visible(home: home)
    guard let account = CloudAccounts.selected(in: accounts) else { lock.withLock { cached = nil }; return nil }
    if !fresh, let c = last, c.account.id == account.id { return c }
    let scan = CloudScanner().scan(account.root)
    let real = home == FileManager.default.homeDirectoryForCurrentUser
    let r = Result(account: account, scan: scan, quotaFree: account.provider == .iCloud && real ? Self.iCloudFree() : nil)
    lock.withLock { cached = r }
    return r
  }

  /// "102434759090 bytes of quota remaining in personal account" from `brctl quota`.
  static func iCloudFree() -> Int64? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/brctl")
    p.arguments = ["quota"]
    let out = Pipe()
    p.standardOutput = out; p.standardError = Pipe()
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    return text.split(separator: " ").first.flatMap { Int64($0) }
  }
}

extension Catalog {
  /// Cloud Files' cards: the files this Mac keeps in sync, the large ones among them,
  /// and the large files that are only in the cloud. The first card reads the account; the others reuse it.
  static func cloudModuleTiles() -> [Tile] {
    func card(_ id: String, _ title: String, blurb: String, fresh: Bool,
              when: @escaping @Sendable (CloudScan) -> Bool = { _ in true }, _ keep: @escaping @Sendable (CloudFile) -> Bool) -> Tile {
      let t = Tile(id, title, symbol: "icloud.fill", blurb: blurb, action: .cloud, empty: "No cloud files", icon: "cloud") { loc in
        guard let r = CloudAccountScan.shared.read(home: loc.home, fresh: fresh) else {
          return ([], [], "No cloud accounts set up.")
        }
        guard when(r.scan) else { return ([], [], nil) }
        let items = r.scan.files.filter(keep).map { CloudFiles.item($0, r.scan.root) }
        let group = ScanGroup(title: r.account.provider.shortTitle, symbol: r.account.provider.symbol,
                              detail: r.account.name, items: items)
        return (items.isEmpty ? [] : [group], [], nil)
      }
      t.noun = "cloud files"
      return t
    }
    return [
      card("cloud.synced", "Synced Files on This Mac", blurb: "Cloud files synced here. Unsync them to reclaim space.",
           fresh: true) { $0.isLocal },
      card("cloud.largeSynced", "Big Files Synced Here",
           blurb: "Big cloud files stored here and rarely opened. Unsync them to free space.",
           fresh: false) { $0.isLocal && $0.isLarge },
      card("cloud.largeCloud", "Big Cloud Files", blurb: "Cloud files that are using space on this Mac.",
           fresh: false) { !$0.isLocal && $0.isLarge },
      // Every file in the account, shown when the cards above have nothing (nothing
      // on this Mac, nothing large), so a tidy account still shows what it holds rather than an empty screen.
      card("cloud.all", "All Cloud Files", blurb: "Every file in this cloud account, for review.", fresh: false,
           when: { s in !s.files.contains { $0.isLocal || $0.isLarge } }) { _ in true },
    ]
  }
}

extension Tile {
  /// What a Cloud Files card's files can have done to them: unsync (keep in the cloud) or remove.
  var cloudUnsyncs: Bool { id == "cloud.synced" || id == "cloud.largeSynced" }
  var isCloudModuleCard: Bool { id.hasPrefix("cloud.") }
}

extension ModuleFlow {
  /// Unsyncs (`trash: false`) or removes files chosen on Cloud Files' map, then reads the account again.
  func runCloudFiles(_ urls: [URL], trash: Bool) async {
    guard !urls.isEmpty else { return }
    cloudTrashed = trash
    phase = .working
    workingTitle = trash ? "Clearing cloud files…" : "Unsyncing files from the cloud…"
    steps = [WorkStep(title: trash ? "Remove" : "Unsync", detail: "\(urls.count) \(urls.count == 1 ? "file" : "files")")]
    steps[0].state = .running
    let home = locations.home
    var freed: Int64 = 0, errs: [String] = [], done: [URL] = []
    if trash {
      let r = await Task.detached { Trasher(home: home).trash(urls) }.value
      tiles.first?.lastMoved += r.moved
      done = r.moved.map(\.original); freed = r.freed
      errs = r.failed.map { "\($0.0.lastPathComponent): \($0.1)" }
    } else {
      let r = await Task.detached { CloudEvictor.standard.evict(urls) }.value
      done = r.evicted; freed = r.freed
      errs = r.failed.map { "\($0.0.lastPathComponent): \($0.1)" }
    }
    steps[0].state = errs.isEmpty ? .done : .failed
    if !done.isEmpty {
      log.append(LogEntry(module: module.rawValue, tool: trash ? "Remove" : "Unsync", bytes: freed, items: done.map(\.path)))
    }
    // What went wrong, for View Log.
    if !errs.isEmpty {
      log.append(LogEntry(module: module.rawValue, tool: trash ? "Remove failed" : "Unsync failed", bytes: 0, items: errs))
      errs.forEach { NSLog("Sweep Cloud Files: %@", $0) }
    }
    await rescanCloud()
    try? await Task.sleep(for: .milliseconds(500))
    phase = .results
    completion = CompletionSummary(outcome: errs.isEmpty ? .success : .partial,
                                   taskCount: 1, completedSteps: errs.isEmpty ? 1 : 0, failedSteps: errs.isEmpty ? 0 : 1,
                                   bytesCleaned: freed, itemsCleaned: done.count)
  }

  /// Reads the account again so the cards show what is left.
  func rescanCloud() async {
    let loc = locations
    for t in tiles {
      let s = t.scanner
      deliver(t, await Task.detached { s(loc) }.value)
    }
  }
}
