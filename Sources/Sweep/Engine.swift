import AppKit
import Observation
import SweepCore
import os

let actionLog = Logger(subsystem: "local.sweep", category: "actions")

enum Module: String, CaseIterable, Identifiable {
  case quickCheck, cleanup, protection, performance, applications, clutter, diskMap, cloudFiles, emailCleanup, toolkit, myActivity
  var id: String { rawValue }

  var title: String {
    switch self {
    case .quickCheck: "Quick Check"
    case .cleanup: "Cleanup"
    case .protection: "Protection"
    case .performance: "Performance"
    case .applications: "Applications"
    case .clutter: "Duplicates & Clutter"
    case .cloudFiles: "Cloud Files"
    case .emailCleanup: "Mail Files"
    case .diskMap: "Disk Map"
    case .toolkit: "Toolkit"
    case .myActivity: "Activity"
    }
  }

  var symbol: String {
    switch self {
    case .quickCheck: "sparkles"
    case .cleanup: "bubbles.and.sparkles"
    case .protection: "checkmark.shield.fill"
    case .performance: "bolt.fill"
    case .applications: "square.grid.2x2.fill"
    case .clutter: "folder.fill"
    case .cloudFiles: "icloud.and.arrow.down.fill"
    case .emailCleanup: "envelope.badge.fill"
    case .diskMap: "circle.hexagongrid.fill"
    case .toolkit: "square.stack.3d.up.fill"
    case .myActivity: "waveform.path.ecg.rectangle.fill"
    }
  }

  var tagline: String {
    switch self {
    case .quickCheck: "A fast check across the main cleanup areas."
    case .cleanup: "Find system junk, caches and leftovers to free up disk space."
    case .protection: "Look for malware, risky settings and privacy traces on this Mac."
    case .performance: "Run maintenance tasks that keep the system running smoothly."
    case .applications: "Uninstall apps, install updates and clear out leftover files."
    case .clutter: "Find duplicate, similar and forgotten files."
    case .cloudFiles: "Check how much room cloud files use here."
    case .emailCleanup: "Review attachments and downloaded mail files stored locally on this Mac."
    case .diskMap: "See which folders use the most space on your disk."
    case .toolkit: "Single-purpose tools for cleaning, protecting and maintaining your Mac."
    case .myActivity: "Your Mac's condition and Sweep's cleanup history."
    }
  }

  var scanningTitle: String {
    switch self {
    case .quickCheck: "Checking for junk..."
    case .cleanup: "Checking for junk..."
    case .protection: "Checking for threats..."
    case .performance: "Checking your system..."
    case .applications: "Reading application files…"
    case .clutter: "Reading files…"
    case .cloudFiles: "Scanning \(CloudAccounts.selectedServiceName) storage…"
    case .emailCleanup: "Checking local Mail files..."
    case .diskMap: "Measuring your folders…"
    case .toolkit, .myActivity: "Scanning..."
    }
  }

  /// The line under the scanning title before the first path arrives.
  var scanningSubtitle: String {
    switch self {
    case .quickCheck, .cleanup: "Checking caches, logs and other junk."
    case .protection: "Checking for malware and privacy traces."
    case .performance: "Choosing which tasks to suggest."
    case .applications: "Collecting apps, updates and leftover files."
    case .clutter: "Comparing files to find duplicates and clutter."
    case .cloudFiles: "Sizing the cloud files stored locally."
    case .emailCleanup: "Looking for local Mail attachments and downloads."
    case .diskMap: "Measuring folders on your disk."
    case .toolkit, .myActivity: ""
    }
  }

  var resultsHeadline: String {
    switch self {
    case .quickCheck: "Here is what Quick Check found:"
    case .cleanup: "Junk Sweep found."
    case .protection: "Here is your protection check."
    case .performance: "Run the suggested tasks,\nor pick tasks yourself."
    case .applications: "Here are your applications."
    case .clutter: "Take the suggestions or choose files yourself."
    case .cloudFiles: "Here are the cloud files stored locally."
    case .emailCleanup: "Mail files kept locally."
    case .diskMap, .toolkit, .myActivity: ""
    }
  }
}

enum TileAction: Equatable { case trash, emptyTrash, runTasks, revoke, removeLoginItems, openApps, reveal, uninstaller, deleteSnapshots, privacy, removeBackgroundItems, cloud }

/// bytes: sizes; count: one per item; records: the records each item stands for (cookies, history rows).
enum Metric { case bytes, count(String, String), records(String, String) }

@MainActor @Observable
final class Tile: Identifiable {
  enum State: Equatable { case idle, scanning, ready, working, done(String), failed(String) }

  let id: String
  let title: String
  let symbol: String
  /// The asset pack icon this tool uses. Its own id, or for Quick Check cards the tool they come from.
  var iconID: String
  let blurb: String
  let action: TileAction
  let metric: Metric
  let emptyText: String
  /// Word used in the headline instead of the title ("12 MB of junk").
  var noun: String?
  @ObservationIgnored let scanner: @Sendable (Locations) -> (groups: [ScanGroup], preselect: Set<URL>, note: String?)

  var groups: [ScanGroup] = []
  var selected: Set<URL> = []
  /// What the scanner recommends (its preselection): these rows carry the recommended sparkle.
  var recommended: Set<URL> = []
  var state: State = .idle
  /// Its scan was stopped before it ran or finished ("No result" or "stopped").
  var stopped = false
  /// Files the malware walk looked at (the Protection card's "224.0K files scanned").
  var filesScanned: Int?
  var included = true
  var note: String?
  var lastMoved: [Trasher.Moved] = []
  /// Copies of files a privacy clean changed, for Undo.
  var privacyBackups: [PrivacyCleaner.Backup] = []
  /// Combined Quick Check cards: the action of each group's own tool.
  @ObservationIgnored var groupActions: GroupActions?

  init(_ id: String, _ title: String, symbol: String, blurb: String, action: TileAction, metric: Metric = .bytes, empty: String,
       icon: String? = nil, scanner: @escaping @Sendable (Locations) -> (groups: [ScanGroup], preselect: Set<URL>, note: String?)) {
    self.id = id; self.title = title; self.symbol = symbol; self.iconID = icon ?? id; self.blurb = blurb
    self.action = action; self.metric = metric; self.emptyText = empty; self.scanner = scanner
  }

  var items: [ScanItem] { groups.flatMap(\.items) }
  var total: Int64 { groups.reduce(0) { $0 + $1.size } }
  var selectedItems: [ScanItem] { items.filter { selected.contains($0.url) } }
  var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
  /// Records the person can act on. Rows Sweep cannot remove (history and searches while the browser syncs them)
  /// are listed in the review but not counted: Sweep shows "393 Google Chrome Temporary Files" (cookies
  /// and tabs) where counting the 27K synced history rows gave "28K".
  /// Sweep still counts the last session's tabs ("3 items") beside the 390 cookies, so those stay counted.
  var records: Int { items.reduce(0) { $0 + ($1.locked == nil || $1.category == "Tabs From Before" ? $1.count : 0) } }
  var selectedRecords: Int { selectedItems.reduce(0) { $0 + $1.count } }
  var isEmpty: Bool { if case .records = metric { return records == 0 }; return items.isEmpty }
  var canUndo: Bool { !lastMoved.isEmpty || !privacyBackups.isEmpty }

  func apply(_ r: (groups: [ScanGroup], preselect: Set<URL>, note: String?)) {
    groups = r.groups; note = r.note; state = .ready; stopped = false
    let locked = Set(r.groups.flatMap(\.items).filter { $0.locked != nil }.map(\.url))
    selected = r.preselect.subtracting(locked)
    recommended = selected
    included = !selected.isEmpty
  }

  var amount: String {
    switch metric {
    case .bytes: ByteFormat.string(total)
    case .count(let one, let many): "\(countedItems) \(countedItems == 1 ? one : many)"
    case .records(let one, let many): "\(RecordFormat.short(records)) \(records == 1 ? one : many)"
    }
  }

  /// What a count headline counts. Sweep counts duplicate downloads as the extra copies (8 sets
  /// of 2 read "8 duplicate downloads"), the copies its review selects, not every file in each set.
  var countedItems: Int {
    ["dupDownloads", "care.clutter"].contains(id) ? items.count - groups.filter { !$0.items.isEmpty }.count : items.count
  }

  /// Items Apple's XProtect rules matched (the Known Malware group).
  var knownThreats: Int { groups.first { $0.title == "Known Malware" }?.items.count ?? 0 }

  var headline: String {
    if case .done(let t) = state { return t }
    if stopped { return "No result" }
    if isEmpty { return emptyText }
    // Malware: only rule matches are threats; extensions and startup items are listed for review.
    if groups.contains(where: { ["Known Malware", "Blocked by Apple", "Needs Review", "Startup and Browser Items"].contains($0.title) }) {
      let known = knownThreats
      if known > 0 { return "\(known) \(known == 1 ? "threat" : "threats")" }
      return items.count == 1 ? "No threats · 1 item to review" : "No threats · \(items.count) items to review"
    }
    switch metric {
    // Quick Check states what Run will clean: the ticked amount.
    case .bytes where id.hasPrefix("care.") && selectedBytes > 0: return "\(ByteFormat.string(selectedBytes)) of \(noun ?? title)"
    case .bytes: return "\(amount) of \(noun ?? title)"
    case .count, .records: return amount
    }
  }

  /// The card's key ("Clean"); its review footer keeps "Clean Up".
  var cardActionTitle: String { [.trash, .emptyTrash].contains(action) && id != "leftovers" ? "Clean" : actionTitle }

  var actionTitle: String {
    // "4.1 KB of App Leftovers Found" offers Remove, not Clean Up.
    if id == "leftovers" { return "Remove" }
    return switch action {
    case .trash: "Clean Up"
    case .emptyTrash: "Empty"
    case .runTasks: "Run Tasks"
    case .revoke: "Revoke"
    case .removeLoginItems: "Remove"
    case .openApps: "Update"
    case .reveal: "Show"
    case .uninstaller: "Uninstall"
    case .deleteSnapshots: "Remove"
    case .privacy: "Remove"
    case .removeBackgroundItems: "Remove"
    case .cloud: "Review"
    }
  }

  /// Tiles whose main button acts directly; others only offer Review.
  // Updates (.openApps) carry Update on their card.
  var hasQuickAction: Bool {
    if action == .runTasks { return !items.isEmpty }
    return ![.reveal, .uninstaller, .revoke, .cloud].contains(action) && !selected.isEmpty
  }

  /// A card's Run Tasks with nothing ticked runs the recommended tasks (the first group).
  func runRecommendedIfNoneTicked() {
    if action == .runTasks && selected.isEmpty { selected = Set((groups.first?.items ?? []).filter { $0.locked == nil }.map(\.url)) }
  }
}

struct WorkStep: Identifiable, Equatable {
  enum State: Equatable { case waiting, running, done, failed }
  let id = UUID()
  let title: String
  let detail: String
  var state: State = .waiting
}

/// The explicit end of a module run. Keeping this separate from a tile's state
/// makes the run lifecycle readable to the shell as well as to the result cards.
struct CompletionSummary: Identifiable {
  enum Outcome { case success, partial }

  let id = UUID()
  let outcome: Outcome
  let taskCount: Int
  let completedSteps: Int
  let failedSteps: Int
  /// Steps never started because Stop was pressed.
  var skippedSteps = 0
  /// Bytes moved to the Trash or emptied by the run ("1.9 GB of Junk").
  var bytesCleaned: Int64 = 0
  /// Items the run finished without errors, and the first tool it ran (the finished
  /// screen per category: "Tasks finished", "1 login item", "successfully revoked").
  var itemsCleaned = 0
  var toolID: String? = nil
  /// Files Ignore left because their app kept running. The run still ends as "Cleanup finished" ("0 KB of Junk successfully cleaned"), with the warning glyph on View Log.
  var leftBehind = 0

  var title: String {
    skippedSteps > 0 ? "Stopped" : outcome == .success ? "Run complete" : "Run finished with notes"
  }

  var detail: String {
    if skippedSteps > 0 {
      return "\(completedSteps) \(completedSteps == 1 ? "step" : "steps") completed before you stopped. \(skippedSteps) \(skippedSteps == 1 ? "step was" : "steps were") left as they are."
    }
    if failedSteps == 0 {
      return "Sweep finished \(taskCount) \(taskCount == 1 ? "task" : "tasks"). You can review what remains or return to the module start."
    }
    return "\(completedSteps) \(completedSteps == 1 ? "step" : "steps") completed. \(failedSteps) \(failedSteps == 1 ? "step needs" : "steps need") your attention."
  }
}

struct QuitPrompt: Identifiable {
  let id = UUID()
  var apps: [NSRunningApplication]
  let tiles: [Tile]
  /// When each app was asked to quit, by process id. `AppTerminator.grace` later its row offers Force Quit.
  var asked: [pid_t: Date] = [:]
  /// Force Quit was tried and failed: the row reads "Won't quit" and offers nothing more.
  var stuck: Set<pid_t> = []
  /// The apps that quit for this run, reopened once a Cleanup run ends.
  var quit: [URL] = []
}

@MainActor @Observable
final class ModuleFlow {
  enum Phase: Equatable { case intro, scanning, results, working }

  let module: Module
  let tiles: [Tile]
  var phase: Phase = .intro { didSet { if phase == .results && oldValue != .results { resultsShownAt = Date() } } }
  /// When the results screen appeared; the big Run button stays inert briefly after that.
  var resultsShownAt: Date?
  /// When the last clean or run finished (drives the finish burst and sound).
  var finishedAt: Date?
  var runArmed: Bool { resultsShownAt.map { Date().timeIntervalSince($0) > 1.5 } ?? true }
  var scanningIndex = 0
  /// Shortest time a card stays the one being scanned: 4 s in Quick Check (its five cards are the whole
  /// story of the scan), none elsewhere and none in tests or the harness.
  @ObservationIgnored lazy var minCardTime: TimeInterval =
    module == .quickCheck && Bundle.main.bundleIdentifier == "local.sweep" ? 4 : 0
  var managerTile: Tile?
  /// Shared clean-results state, modelled separately from the results grid so every
  /// module follows the same Intro → Scan → Results → Review → Clean → Complete flow.
  var completion: CompletionSummary?
  /// The scan log sheet on the results screen (also opened from the Scan menu).
  var showLog = false

  /// Tools whose button runs from the main action button or Scan › Run.
  var runnable: [Tile] { tiles.filter { $0.included && $0.hasQuickAction } }
  /// The main action button's title: the one tool's action, or Run for several.
  var runTitle: String { module == .quickCheck || runnable.count != 1 ? "Run" : runnable[0].actionTitle }
  /// The first tool Review All opens.
  var reviewTarget: Tile? {
    if module == .protection {
      return tiles.first { $0.action == .privacy && !$0.isEmpty } ?? tiles.first { !$0.isEmpty } ?? tiles.first
    }
    return module == .quickCheck ? nil : tiles.first { !$0.isEmpty }
  }
  /// The tool whose last clean can be undone, if any.
  var undoTarget: Tile? { tiles.first { $0.canUndo } }
  var steps: [WorkStep] = []
  var quitPrompt: QuitPrompt?
  /// Files the next run leaves alone because their app was left running (Ignore), with that app's name.
  var skipReasons: [URL: String] = [:]
  /// Apps that quit for the next run; a Cleanup run reopens them when it ends.
  var reopenAfterRun: [URL] = []
  var confirmEmpty: Tile?
  /// Sweep asks  before a scan or a clean is stopped.
  enum StopQuestion: Equatable { case scan, work }
  var confirmStop: StopQuestion?
  /// A scan stopped before any tool found anything: the "Scan stopped" screen.
  var interrupted = false
  var workingTitle = ""
  /// Cloud Files' map of the scanned account, while it is open (See All Files).
  var cloudMap: DiskMapModel?
  /// Cloud Files' last action removed files (true) or unsynced them (false), for its completion copy.
  var cloudTrashed = true

  /// The working titles: "Working through maintenance tasks…",
  /// "Uninstalling applications...", "Clearing privacy items…", and for cleaning the group in progress
  /// ("Cleaning Language Files...").
  static func workingTitle(for t: Tile, step: String?) -> String {
    switch t.action {
    case .runTasks: return "Working through maintenance tasks…"
    case .uninstaller: return "Uninstalling applications..."
    case .privacy: return "Clearing privacy items…"
    case .removeLoginItems: return "Clearing login items…"
    case .removeBackgroundItems: return "Clearing background items…"
    case .revoke: return "Revoking permissions..."
    case .openApps: return "Updating applications..."
    default: return "Cleaning \(step ?? t.title)..."
    }
  }
  /// The manager opened from "Review All…" lists every tool of the module in a column of its own; opened
  /// from one card it shows just that tool.
  var managerShowsSections = true
  /// The cards' own ticks, set aside while Review All is open. Sweep opens "Review All
  /// Junk" and "Open Privacy Items" with nothing ticked ("Select: None") and a card's Review afterwards still
  /// shows the card's recommended ticks: the two keep separate selections.
  @ObservationIgnored private var cardTicks: [String: Set<URL>]?

  /// Opens the manager on every tool of the module ("Review All…") with nothing ticked.
  func openReviewAll(_ first: Tile) {
    if cardTicks == nil { cardTicks = Dictionary(tiles.map { ($0.id, $0.selected) }, uniquingKeysWith: { a, _ in a }) }
    tiles.forEach { $0.selected = [] }
    managerShowsSections = true
    managerTile = first
  }

  /// Leaves the manager without acting: a card's ticks come back as they were before Review All.
  func closeManager() {
    managerTile = nil
    guard let saved = cardTicks else { return }
    cardTicks = nil
    for t in tiles { t.selected = saved[t.id] ?? t.selected }
  }
  /// Tiles turned off in Settings (Quick Check); they are not scanned.
  var skipped: Set<String> = []
  @ObservationIgnored let locations: Locations
  @ObservationIgnored private var stopFlag = CancelFlag()
  /// Stop while cleaning: checked between groups, so the group in progress finishes (and stays undoable).
  @ObservationIgnored private var workFlag = CancelFlag()
  /// True from Stop until the current group finishes.
  var stopping = false
  @ObservationIgnored var log = CleanupLog.standard
  @ObservationIgnored var ignore = IgnoreList.standard
  /// Called after something is added to the Ignore List (refreshes Settings).
  @ObservationIgnored var onIgnoreChanged: () -> Void = {}
  /// Called when a full module scan finishes (feeds Activity's "last checked").
  @ObservationIgnored var onScanned: (Module) -> Void = { _ in }
  /// After a clean finishes: the module and the bytes it freed.
  @ObservationIgnored var onCleaned: (Module, Int64) -> Void = { _, _ in }


  init(_ module: Module, tiles: [Tile], locations: Locations) {
    self.module = module; self.tiles = tiles; self.locations = locations
    Self.live.append(WeakFlow(flow: self))
  }

  /// Every module's flow, so a new scan can see one already running elsewhere.
  private struct WeakFlow { weak var flow: ModuleFlow? }
  private static var live: [WeakFlow] = []
  /// The flow in another module that is scanning, or whose malware check goes on in the background.
  var otherScan: ModuleFlow? {
    Self.live.lazy.compactMap(\.flow).first { $0 !== self && ($0.phase == .scanning || $0.backgroundTile != nil) }
  }

  /// The main action button's ring while scanning. It grows with
  /// the scan instead of spinning: each tool gets a share as long as it took last time, and the ring moves
  /// through the share of the tool in progress as it runs, never reaching its end before the tool does.
  var scanFraction: Double {
    let order = scanOrder.filter { !skipped.contains($0.id) }
    guard !order.isEmpty else { return 0 }
    let current = scanOrder.indices.contains(scanningIndex) ? scanOrder[scanningIndex].id : nil
    let weights = order.map { ScanDurations.expected(module, $0.id, floor: minCardTime) }
    let total = weights.reduce(0, +)
    var done = 0.0
    for (t, w) in zip(order, weights) {
      if t.id == current {
        let running = phase == .scanning || backgroundTile != nil
        let elapsed = running ? max(0, scanClock.timeIntervalSince(toolStartedAt)) : 0
        // Linear through the expected time, then easing towards (never onto) the end of the share.
        let x = elapsed / w
        let inner = x < 0.85 ? x : 0.85 + 0.14 * (1 - exp(-(x - 0.85) * 3))
        done += w * inner
        break
      }
      done += w
    }
    return min(1, done / total)
  }
  /// When the tool in progress started, and a clock the scan advances a few times a second for the ring.
  var toolStartedAt = Date()
  var scanClock = Date()

  /// When Protection's malware check is still going a minute into the scan, the
  /// results come up and the check goes on in its card ("Scanning your Mac in the background.").
  static var backgroundAfter: TimeInterval = {
    // `defaults write local.sweep MalwareBackgroundAfter <seconds>` shortens it for checking the hand-over.
    let v = UserDefaults.standard.double(forKey: "MalwareBackgroundAfter")
    return v > 0 ? v : 60
  }()

  /// The malware check still running behind Protection's results, if any.
  var backgroundTile: Tile? {
    guard module == .protection, phase == .results else { return nil }
    return tiles.first { $0.id == "threats" && $0.state == .scanning }
  }

  /// The malware card's Stop: ends the background check; the card reads "No result".
  func stopBackground() {
    guard let t = backgroundTile else { return }
    stopFlag.cancel()
    MalwareRun.shared.cancelAll()
    t.state = .idle; t.stopped = true; t.included = false
  }

  /// Sweep runs one scan at a time: starting another module's scan while one runs (its background
  /// malware check included) asks "Another section is already scanning." first.
  func scan() {
    guard let other = otherScan else { beginScan(); return }
    ScanBusySheet.present(starting: module, running: other.module) { [weak self] in
      other.stop()
      self?.beginScan()
    } otherwise: { [weak self] in
      // No window to ask in (the harness): scan alongside, as before.
      self?.beginScan()
    }
  }

  private func beginScan() {
    stopFlag = CancelFlag()
    let flag = stopFlag, loc = locations
    completion = nil
    interrupted = false
    confirmStop = nil
    scanningIndex = 0
    phase = .scanning
    // No sound of its own: the only scan-start sound is the main action button's click.
    tiles.forEach { $0.state = .idle; $0.stopped = false; $0.groups = []; $0.selected = []; $0.filesScanned = nil }
    let scanStart = Date()
    toolStartedAt = scanStart; scanClock = scanStart
    Task { @MainActor [weak self] in
      while let self, !flag.value, self.phase == .scanning || self.backgroundTile != nil {
        self.scanClock = Date()
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
    // Tools that measure the same folders measure them once per scan.
    ScanSession.shared.begin()
    Task {
      defer { ScanSession.shared.end() }
      for (i, t) in scanOrder.enumerated() where !skipped.contains(t.id) {
        if flag.value { break }
        scanningIndex = i
        // Each tool starts on its caption ("Checking caches, logs and other junk."),
        // instead of the last path the previous tool or scan reported.
        ScanProgress.shared.set("")
        t.state = .scanning
        let s = t.scanner, began = Date()
        toolStartedAt = began
        if module == .protection && t.id == "threats" {
          // Hand the malware check to its card once the scan has run a minute.
          Task { @MainActor in
            while !flag.value, t.state == .scanning, Date().timeIntervalSince(scanStart) < Self.backgroundAfter {
              try? await Task.sleep(for: .milliseconds(250))
            }
            if !flag.value, t.state == .scanning, phase == .scanning { phase = .results }
          }
        }
        let r = await Task.detached(priority: .userInitiated) { s(loc) }.value
        ScanTimings.note(module, t.id, Date().timeIntervalSince(began))
        if !flag.value { ScanDurations.remember(module, t.id, Date().timeIntervalSince(began)) }
        // Give each card time to be read before the next one takes the stage (Stop still ends it at once).
        while !flag.value, Date().timeIntervalSince(began) < minCardTime { try? await Task.sleep(for: .milliseconds(100)) }
        // Stopped while this tool was scanning: its result arrives too late and is dropped
        // shows the tool as stopped.
        if flag.value { break }
        deliver(t, r)
      }
      if !flag.value { phase = .results; onScanned(module); Sounds.play(.scanDone) }
    }
  }

  /// The order tools are scanned in. Protection checks privacy and permissions before the long malware
  /// scan, so a scan stopped early already has those (they show after Stop).
  var scanOrder: [Tile] {
    guard module == .protection else { return tiles }
    return tiles.filter { $0.id != "threats" } + tiles.filter { $0.id == "threats" }
  }

  /// Applies scan results minus anything on the Ignore List.
  func deliver(_ t: Tile, _ r: (groups: [ScanGroup], preselect: Set<URL>, note: String?)) {
    let f = ignore.filter(r.groups, preselect: r.preselect)
    t.apply((f.groups, f.preselect, r.note))
    if t.id == "threats" { t.filesScanned = MalwareRun.shared.lastFiles }
  }

  /// Hides items from this and future scans.
  func ignoreItems(_ t: Tile, _ urls: [URL]) {
    ignore.add(urls, tool: t.title)
    let keys = Set(ignore.entries().map(\.key))
    t.groups = t.groups.map { var g = $0; g.items.removeAll { ignore.isIgnored($0.url, keys: keys) }; return g }.filter { !$0.items.isEmpty }
    t.selected = t.selected.filter { !ignore.isIgnored($0, keys: keys) }
    onIgnoreChanged()
  }

  /// Scans one tile, then opens its review panel (Toolkit).
  func scanOne(_ t: Tile) {
    let s = t.scanner, loc = locations
    t.state = .scanning
    Task {
      let r = await Task.detached(priority: .userInitiated) { s(loc) }.value
      deliver(t, r)
      if !t.isEmpty { managerShowsSections = false; managerTile = t }
    }
  }

  /// Synchronous scan for the harness.
  func scanNow() {
    completion = nil
    for t in tiles { deliver(t, t.scanner(locations)) }
    phase = .results
  }

  /// Stop pressed while scanning or cleaning: Sweep asks first, and the work goes on meanwhile.
  func requestStop() {
    switch phase {
    case .scanning: confirmStop = .scan
    case .working: if !stopping { confirmStop = .work }
    // The malware card's Stop asks the same question.
    case .results: if backgroundTile != nil { confirmStop = .scan }
    default: break
    }
  }

  /// Something the stop question can still stop: a scan, a clean, or the malware check behind the results.
  var canStop: Bool { phase == .scanning || (phase == .working && !stopping) || backgroundTile != nil }

  /// Ends the scan now. Tools that finished keep their results; the rest are marked stopped ("No result").
  /// Quick Check always shows its cards; another module with nothing found shows "Scan stopped".
  func stop() {
    confirmStop = nil
    if backgroundTile != nil { stopBackground(); return }
    guard phase == .scanning else { return }
    stopFlag.cancel()
    MalwareRun.shared.cancelAll()
    for t in tiles where t.state != .ready && !skipped.contains(t.id) {
      // Sweep keeps what the tool under way had found ("21 Fresh Similar Images Found").
      if t.state == .scanning, let r = PartialResults.shared.take(t.id), !r.groups.isEmpty { deliver(t, r); continue }
      t.state = .idle; t.stopped = true; t.included = false
    }
    interrupted = module != .quickCheck && !tiles.contains { $0.state == .ready && !$0.isEmpty }
    phase = .results
    // A scan stopped halfway still plays ScanFinished as
    // the stopped screen comes up; Stop itself plays only the button's click.
    Sounds.play(.scanDone)
  }

  func startOver() {
    // A malware check still running in the background ends with the results it belonged to.
    if backgroundTile != nil { stopFlag.cancel(); MalwareRun.shared.cancelAll() }
    completion = nil
    managerTile = nil
    cloudMap = nil
    interrupted = false
    phase = .intro
    tiles.forEach { $0.state = .idle; $0.stopped = false; $0.groups = [] }
  }

  /// The two clean-result exits mirror the shared module flow: go back to the
  /// remaining findings, or end this run at the module's start screen.
  func reviewRemaining() { completion = nil; phase = .results }
  /// Findings still waiting after a clean (other tools, or items left unticked). The completion screen then
  /// offers to go back to them, so cleaning one part never throws away the rest of the scan.
  var hasRemaining: Bool { tiles.contains { !$0.isEmpty && !$0.stopped } }
  func completeRun() { completion = nil; managerTile = nil; phase = .intro }

  // MARK: Actions

  /// Entry point for every Clean / Run / Remove. Asks to quit apps that own selected files first.
  func perform(_ chosen: [Tile]) {
    cardTicks = nil  // what was ticked in Review All is what runs
    actionLog.notice("perform \(self.module.rawValue, privacy: .public): \(chosen.map(\.id).joined(separator: ","), privacy: .public)")
    let work = chosen.filter { !$0.selected.isEmpty && [.trash, .runTasks, .removeLoginItems, .revoke, .emptyTrash, .deleteSnapshots, .privacy, .removeBackgroundItems].contains($0.action) }
    guard !work.isEmpty else { return }
    ScanSession.shared.invalidate()
    if let t = work.first(where: { $0.action == .emptyTrash || $0.selectsAction(.emptyTrash) }), confirmEmpty == nil { confirmEmpty = t; return }
    guard MalwareSettingsConfirm.ask(work.flatMap(\.selectedItems), locations: locations) else { return }
    let running = Self.runningOwners(of: work.filter { $0.action == .trash || $0.action == .privacy }.flatMap(\.selectedItems))
    if !running.isEmpty { quitPrompt = QuitPrompt(apps: running, tiles: work); return }
    Task { await run(work, skipping: []) }
  }

  func confirmedEmpty() {
    guard let t = confirmEmpty else { return }
    let others = tiles.filter { $0 !== t && $0.included && $0.hasQuickAction }
    confirmEmpty = nil
    Task { await run([t] + (phase == .results && module == .quickCheck ? others : []), skipping: []) }
  }

  /// Quit All: every listed app is asked politely. The prompt stays open with
  /// no time limit, and the clean starts by itself once they are all gone (`dropQuitApps`).
  func quitAndContinue() {
    guard let p = quitPrompt else { return }
    p.apps.forEach(quitOne)
  }

  /// Quit on one app's row: a polite quit. If the app is still there after `AppTerminator.grace`, its row offers
  /// Force Quit; once every listed app has quit (here or elsewhere) the clean carries on by itself.
  func quitOne(_ app: NSRunningApplication) {
    guard quitPrompt?.asked[app.processIdentifier] == nil else { return }
    quitPrompt?.asked[app.processIdentifier] = Date()
    app.terminate()
  }

  /// Force Quit, only ever from the person's click. An app that survives it is marked "Won't quit".
  func forceQuit(_ app: NSRunningApplication) {
    if !app.forceTerminate() { quitPrompt?.stuck.insert(app.processIdentifier) }
  }

  /// Drops apps that have quit from the prompt; when none is left, the clean goes on with nothing skipped.
  func dropQuitApps() {
    guard var p = quitPrompt else { return }
    p.quit += p.apps.filter(\.isTerminated).compactMap(\.bundleURL)
    p.apps.removeAll(where: \.isTerminated)
    if p.apps.isEmpty { quitPrompt = nil; reopenAfterRun = p.quit; Task { await run(p.tiles, skipping: []) } }
    else if p.apps.count != quitPrompt?.apps.count { quitPrompt = p }
  }

  /// Ignore (also what Esc does): the clean goes on without the
  /// files of the apps left running, chosen by the same test that listed those apps. Those files are recorded
  /// as failed with the reason; the run still finishes as a success unless nothing else was cleaned.
  func ignoreAndContinue() {
    guard let p = quitPrompt else { return }
    quitPrompt = nil
    let items = p.tiles.flatMap(\.selectedItems)
    var reasons: [URL: String] = [:]
    for app in p.apps where !app.isTerminated {
      for i in items where Self.isOwned(i, by: app) { reasons[i.url] = reasons[i.url] ?? app.localizedName ?? app.bundleIdentifier ?? "Its application" }
    }
    skipReasons = reasons
    reopenAfterRun = p.quit + p.apps.filter(\.isTerminated).compactMap(\.bundleURL)
    Task { await run(p.tiles, skipping: Set(reasons.keys)) }
  }

  /// The sentence the log keeps for a file Ignore left behind.
  nonisolated static func skippedLine(_ path: String, app: String?) -> String {
    "\((path as NSString).lastPathComponent) was left in place. \(app ?? "Its application") is still running. (\(path))"
  }

  nonisolated static func owners(_ item: ScanItem) -> [String] {
    [item.note ?? "", item.url.lastPathComponent].filter { !$0.isEmpty }
  }

  static func runningOwners(of items: [ScanItem]) -> [NSRunningApplication] {
    let me = Bundle.main.bundleIdentifier
    return NSWorkspace.shared.runningApplications.filter { app in
      // A program that is itself a selected threat is asked about even when it runs in the background.
      if app.processIdentifier != getpid(), MalwareRemoval.isInside(app.executableURL ?? app.bundleURL, items) { return true }
      guard let id = app.bundleIdentifier, id != me, app.activationPolicy == .regular else { return false }
      return items.contains { owns(id: id, name: app.localizedName, item: $0) }
    }
  }

  /// Whether `item` belongs to the running `app`: the test behind both the quit prompt and its Ignore.
  static func isOwned(_ item: ScanItem, by app: NSRunningApplication) -> Bool {
    if app.processIdentifier != getpid(), MalwareRemoval.isInside(app.executableURL ?? app.bundleURL, [item]) { return true }
    guard let id = app.bundleIdentifier else { return false }
    return owns(id: id, name: app.localizedName, item: item)
  }

  nonisolated static func owns(id: String, name: String?, item i: ScanItem) -> Bool {
    if let ref = PrivacyRef(url: i.url) { return ref.source.bundleID == id }
    if id == "com.apple.mail", i.url.path.contains("/Library/Mail/") || i.url.path.contains("/Library/Mail Downloads/") { return true }
    return i.url.path.localizedCaseInsensitiveContains(id) || i.note == id || (name.map { i.url.lastPathComponent == $0 } ?? false)
  }

  /// Stops a clean or run after the group in progress; the rest stay selected for review.
  func stopWork() {
    confirmStop = nil
    guard phase == .working else { return }
    workFlag.cancel(); stopping = true
  }

  /// `skipping`: selected files left alone this time (their app was left running); they stay listed and selected.
  func run(_ work: [Tile], skipping: Set<URL>) async {
    workFlag = CancelFlag(); stopping = false
    let halt = workFlag
    let reasons = skipReasons, reopen = module == .cleanup ? reopenAfterRun : []
    skipReasons = [:]; reopenAfterRun = []
    phase = .working
    workingTitle = Self.workingTitle(for: work[0], step: nil)
    steps = work.flatMap { t in
      t.groups.filter { g in g.items.contains { t.selected.contains($0.url) } }.map { g in
        WorkStep(title: g.title, detail: t.metricLine(g))
      }
    }
    var stepIndex = 0
    var bytesCleaned: Int64 = 0
    var itemsCleaned = 0
    var firstToolID: String?
    var errorSteps = 0, leftBehind = 0
    for t in work {
      if halt.value { break }
      t.state = .working
      var freed: Int64 = 0, failures: [String] = [], movedNow: [Trasher.Moved] = [], acted = 0
      for g in t.groups {
        let items = g.items.filter { i in
          t.selected.contains(i.url) && i.locked == nil
            && !skipping.contains(i.url)
        }
        guard g.items.contains(where: { t.selected.contains($0.url) }) else { continue }
        if halt.value { break }
        if stepIndex < steps.count {
          steps[stepIndex].state = .running
          workingTitle = Self.workingTitle(for: t, step: steps[stepIndex].title)
        }
        // Files of an app left running (Ignore): this step shows Failed, and the run goes on.
        let held = g.items.filter { t.selected.contains($0.url) && skipping.contains($0.url) }.count
        leftBehind += held
        let (f, errs, backups) = await Self.execute(t.action(for: g), items: items, locations: locations)
        acted += items.count
        if errs.isEmpty { itemsCleaned += items.count; firstToolID = firstToolID ?? t.id }
        freed += f.freed
        t.lastMoved += f.moved
        movedNow += f.moved
        t.privacyBackups += backups
        failures += errs
        if !errs.isEmpty { errorSteps += 1 }
        if stepIndex < steps.count { steps[stepIndex].state = errs.isEmpty && held == 0 ? .done : .failed }
        stepIndex += 1
      }
      let gone = Set(movedNow.map(\.original))
      t.groups = t.groups.map { var g = $0; g.items.removeAll { gone.contains($0.url) }; return g }.filter { !$0.items.isEmpty }
      t.selected.subtract(gone)
      if t.action == .privacy {
        let s = t.scanner, loc = locations
        let removed = t.selectedRecords
        deliver(t, await Task.detached { s(loc) }.value)
        freed = Int64(removed)
      }
      if !movedNow.isEmpty || t.action != .trash {
        log.append(LogEntry(module: module.rawValue, tool: t.title, bytes: freed,
                                            items: t.action == .trash ? movedNow.map(\.original.path) : t.items.filter { t.selected.contains($0.url) }.map { $0.note ?? $0.name }))
      }
      // Files whose app was left running (Ignore): kept, and listed as failed in the log with the reason.
      let left = t.items.filter { t.selected.contains($0.url) && skipping.contains($0.url) }
      if !left.isEmpty {
        log.append(LogEntry(module: module.rawValue, tool: "\(t.title): Failed", bytes: 0,
                            items: left.map { Self.skippedLine($0.url.path, app: reasons[$0.url]) }))
        if movedNow.isEmpty && t.action == .trash && failures.isEmpty {
          failures.append("Some items remain. Quit the apps using them and retry.")
        }
      }
      if t.action == .trash || t.action == .emptyTrash { bytesCleaned += freed }
      t.state = failures.isEmpty ? .done(t.doneText(freed, count: acted)) : .failed(t.failureText(failures))
      t.included = false
    }
    try? await Task.sleep(for: .milliseconds(500))
    phase = .results
    // Threats the menu bar still shows are forgotten once their files are gone.
    if module == .protection { MalwareWatch.shared.prune() }
    // Steps Ignore left files in show Failed but do not make the run a failure: only real errors do.
    let failed = errorSteps
    let skipped = steps.filter { $0.state == .waiting }.count
    stopping = false
    completion = CompletionSummary(outcome: failed == 0 && skipped == 0 ? .success : .partial,
                                   taskCount: work.count,
                                   completedSteps: steps.count - failed - skipped,
                                   failedSteps: failed,
                                   skippedSteps: skipped,
                                   bytesCleaned: bytesCleaned,
                                   itemsCleaned: itemsCleaned,
                                   toolID: firstToolID ?? work.first?.id,
                                   leftBehind: leftBehind)
    onCleaned(module, bytesCleaned)
    finishedAt = Date()
    Sounds.play(failed > 0 ? .cleanFailed : .cleanDone)
    // The apps that were quit for the run come back, without taking the front.
    let quiet = NSWorkspace.OpenConfiguration(); quiet.activates = false; quiet.addsToRecentItems = false
    for app in Set(reopen) { NSWorkspace.shared.openApplication(at: app, configuration: quiet, completionHandler: nil) }
  }

  func undo(_ t: Tile) {
    Trasher(home: locations.home).restore(t.lastMoved)
    PrivacyCleaner.restore(t.privacyBackups)
    t.lastMoved = []
    t.privacyBackups = []
    let s = t.scanner, loc = locations
    t.state = .scanning
    Task { let r = await Task.detached { s(loc) }.value; deliver(t, r) }
  }

  /// Runs one action on a batch of items off the main thread.
  nonisolated static func execute(_ action: TileAction, items: [ScanItem], locations: Locations) async -> (Trasher.Result, [String], [PrivacyCleaner.Backup]) {
    let home = locations.home
    if action == .privacy {
      return await Task.detached {
        var o = PrivacyCleaner(locations: locations).remove(items.compactMap { PrivacyRef(url: $0.url) })
        if !o.adminCommands.isEmpty, let e = MaintenanceRunner.root(o.adminOps, fallback: o.adminCommands.joined(separator: "; ")) { o.errors.append(e) }
        var r = Trasher.Result(freed: 0)
        r.moved = o.moved
        return (r, o.errors, o.backups)
      }.value
    }
    let (r, e) = await Task.detached { () -> (Trasher.Result, [String]) in
      switch action {
      case .trash:
        // Malware results: stop their launch jobs and detach their disk images before they move to the Trash.
        if let p = MalwareRemoval.prepare(items, locations: locations) { _ = MaintenanceRunner.root(p.ops, fallback: p.command) }
        // Then end programs still running from inside a threat (apps were offered the quit prompt already).
        if let k = MalwareRemoval.stopProcesses(items) { _ = MaintenanceRunner.admin(k) }
        UninstallRunner.bootoutAgents(items.map(\.url), home: home)
        // Malware rows that are settings, not files: cron lines, profiles, hijacked browser settings.
        var settings = MalwareRemoval.removeSettings(items, locations: locations)
        if let a = settings.adminCommand, let e = MaintenanceRunner.admin(a) { settings.errors.append(e) }
        let photos = settings.rest.filter { PhotoAsset.identifier($0.url) != nil }, files = settings.rest.filter { PhotoAsset.identifier($0.url) == nil }
        let special = SpecialJunkItems.remove(files, home: home)
        var r = Trasher(home: home).trash(LocalModels.removalURLs(special.rest.map(\.url)))
        r.freed += special.freed
        MaintenanceRunner.moveSystemItemsToTrash(&r, items: files, home: home)
        PhotoLibraryRemover.remove(photos, into: &r)  // to Photos' Recently Deleted, after the system asks
        return (r, settings.errors + special.errors + r.failed.map { "\($0.0.lastPathComponent): \($0.1)" })
      case .emptyTrash:
        return await TrashBin.remove(items, locations: locations)
      case .runTasks:
        let tasks = items.compactMap { MaintenanceTask(rawValue: $0.url.lastPathComponent) }
        let e = MaintenanceRunner.run(tasks)
        return (Trasher.Result(), e.map { [$0] } ?? [])
      case .revoke:
        let errs = items.compactMap { i -> String? in
          let svc = i.url.host() ?? "", client = i.url.lastPathComponent
          return MaintenanceRunner.tool("/usr/bin/tccutil", ["reset", svc, client])
        }
        return (Trasher.Result(), errs)
      case .removeLoginItems:
        return (Trasher.Result(), PerformanceActions.removeLoginItems(items))
      case .removeBackgroundItems:
        return PerformanceActions.removeBackgroundItems(items, home: home)
      case .deleteSnapshots:
        let cmd = items.map { "tmutil deletelocalsnapshots \($0.url.lastPathComponent)" }.joined(separator: "; ")
        let ops = items.map { RootOp.deleteSnapshot($0.url.lastPathComponent) }
        return (Trasher.Result(), MaintenanceRunner.root(ops, fallback: cmd).map { [$0] } ?? [])
      case .openApps, .reveal, .uninstaller, .privacy, .cloud:
        return (Trasher.Result(), [])
      }
    }.value
    return (r, e, [])
  }
}

extension Tile {
  func metricLine(_ g: ScanGroup) -> String {
    switch metric {
    case .bytes: ByteFormat.string(g.items.filter { selected.contains($0.url) }.reduce(0) { $0 + $1.size })
    case .count: "\(g.items.filter { selected.contains($0.url) }.count)"
    case .records: RecordFormat.short(g.items.filter { selected.contains($0.url) }.reduce(0) { $0 + $1.count })
    }
  }

  /// The finished tile's title. Worded "%d Maintenance Tasks Completed".
  func doneText(_ freed: Int64, count: Int = 0) -> String {
    switch action {
    case .trash: "\(ByteFormat.string(freed)) of \(title) Removed"
    case .emptyTrash: "Trash Emptied"
    case .runTasks: id == "snapshots" ? "Time Machine snapshots trimmed" : PerformanceCopy.done(.runTasks, count: count)
    case .revoke: "Access Revoked"
    case .removeLoginItems: PerformanceCopy.done(.loginItems, count: count)
    case .removeBackgroundItems: PerformanceCopy.done(.backgroundItems, count: count)
    case .deleteSnapshots: "Snapshots Removed"
    case .privacy: "\(RecordFormat.short(Int(freed))) \(freed == 1 ? "Item" : "Items") Removed"
    default: "Done"
    }
  }

  /// A failed tile's line: the sentence for the Performance tools, else the first errors.
  func failureText(_ failures: [String]) -> String {
    let kind: PerformanceCopy.Tool? = switch action {
    case .runTasks: .runTasks
    case .removeLoginItems: .loginItems
    case .removeBackgroundItems: .backgroundItems
    default: nil
    }
    guard let kind else { return failures.prefix(2).joined(separator: "\n") }
    return ([PerformanceCopy.failure(kind)] + failures.prefix(1)).joined(separator: "\n")
  }
}

enum MaintenanceRunner {
  /// Runs tasks, asking for the administrator password once for those that need it.
  /// Errors are per-task sentences ("\"Reset DNS Cache\" failed to run, and macOS gave no reason.").
  static func run(_ tasks: [MaintenanceTask]) -> String? {
    var errors = PerformanceActions.runInProcess(tasks)
    let tasks = tasks.filter { !$0.runsInProcess }
    // The user's tasks one by one, so a failure names its task.
    for t in tasks where !t.needsAdmin {
      if let e = tool("/bin/zsh", ["-c", t.shellCommand]) { errors.append(PerformanceCopy.taskError(t, PerformanceCopy.failure(fromToolError: e))) }
    }
    let adminTasks = tasks.filter(\.needsAdmin)
    let admin = adminTasks.map(\.shellCommand).joined(separator: "; ")
    if !admin.isEmpty, let e = root(adminTasks.map { .maintenance($0.rawValue) }, fallback: admin) {
      let reason = PerformanceCopy.failure(fromToolError: e)
      errors += adminTasks.map { PerformanceCopy.taskError($0, reason) }
    }
    return errors.isEmpty ? nil : errors.joined(separator: "\n")
  }

  /// Items the Trasher could not move: locked ones are unlocked and retried; what still fails and
  /// belongs to root goes to the user's Trash with one administrator prompt (LockedItemTrash).
  static func moveSystemItemsToTrash(_ r: inout Trasher.Result, items: [ScanItem], home: URL) {
    let sizes = Dictionary(items.map { ($0.url, $0.size) }, uniquingKeysWith: { a, _ in a })
    LockedItemTrash.retryUnlocked(&r, sizes: sizes)
    let plan = LockedItemTrash.plan(LockedItemTrash.adminCandidates(r.failed.map(\.0), home: home), trash: home.appending(path: ".Trash"))
    guard !plan.moves.isEmpty, root(plan.ops, fallback: plan.command) == nil else { return }
    LockedItemTrash.settle(&r, plan: plan, sizes: sizes)
  }

  /// Runs root operations through Sweep's helper, with no password. If the helper is missing or older than this
  /// Sweep, it is installed or updated first (the one administrator prompt).
  /// Only if that is not possible does `fallback` run with the administrator prompt.
  static func root(_ ops: [RootOp], fallback: String) -> String? {
    guard !ops.isEmpty else { return fallback.isEmpty ? nil : admin(fallback) }
    if let answer = SweepHelperClient.perform(ops) { return answer }
    switch HelperInstaller.ensure() {
    case .ready: if let answer = SweepHelperClient.perform(ops) { return answer }
    case .cancelled: return "Cancelled."
    case .failed(let e): if fallback.isEmpty { return e }
    case .unavailable: break
    }
    return fallback.isEmpty ? "Sweep's helper is not available." : admin(fallback)
  }

  /// Runs a shell command with one administrator prompt.
  static func admin(_ command: String) -> String? {
    let quoted = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return tool("/usr/bin/osascript", ["-e", "do shell script \"\(quoted)\" with administrator privileges"])
  }

  /// Runs a tool; nil on success, else its error text.
  static func tool(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let err = Pipe()
    p.standardError = err
    p.standardOutput = FileHandle.nullDevice
    do { try p.run() } catch { return error.localizedDescription }
    let data = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if p.terminationStatus == 0 { return nil }
    let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return text.contains("User canceled") ? "Cancelled at the password prompt." : (text.isEmpty ? "Exit code \(p.terminationStatus)" : text)
  }

  /// Runs a tool and returns stdout.
  static func output(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
  }
}

enum TrashBin {
  /// Empties the Trash through Finder (permanent). Callers confirm first.
  static func empty() -> String? {
    var err: NSDictionary?
    NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&err)
    return err.map { ($0[NSAppleScript.errorMessage] as? String) ?? "Finder could not empty the Trash." }
  }

  /// Deletes the ticked Trash items only (callers confirm first). Items Sweep cannot delete itself (owned by
  /// root) are finished by Finder's Empty Trash, but only when nothing unticked is left in any bin.
  static func remove(_ items: [ScanItem], locations: Locations) async -> (Trasher.Result, [String]) {
    let sizes = Dictionary(items.map { ($0.url, $0.size) }, uniquingKeysWith: { a, _ in a })
    let r = TrashBinScanner.remove(items.map(\.url), sizes: sizes)
    var result = Trasher.Result(freed: r.freed)
    var failed = r.failed
    if !failed.isEmpty, TrashBinScanner(locations: locations).onlyLeft(Set(failed.map(\.0))) {
      if let e = await MainActor.run(body: { empty() }) { return (result, [e]) }
      let fm = FileManager.default
      let done = failed.filter { !fm.fileExists(atPath: $0.0.path) }
      result.freed += done.reduce(0) { $0 + (sizes[$1.0] ?? 0) }
      failed.removeAll { f in done.contains { $0.0 == f.0 } }
    }
    return (result, failed.map { "\($0.0.lastPathComponent): \($0.1)" })
  }
}

final class CancelFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var _value = false
  var value: Bool { lock.withLock { _value } }
  func cancel() { lock.withLock { _value = true } }
}

/// What a tool had found so far, for a scan stopped part-way. The scanner registers a builder while it runs.
final class PartialResults: @unchecked Sendable {
  typealias Result = (groups: [ScanGroup], preselect: Set<URL>, note: String?)
  static let shared = PartialResults()
  private let lock = NSLock()
  private var builders: [String: (token: UUID, build: @Sendable () -> Result)] = [:]
  /// Registers a builder; pass the token back to `clear`, so a scan still finishing after a Stop leaves a newer one alone.
  @discardableResult func set(_ id: String, _ build: @escaping @Sendable () -> Result) -> UUID {
    let token = UUID(); lock.withLock { builders[id] = (token, build) }; return token
  }
  func clear(_ id: String, _ token: UUID) { lock.withLock { if builders[id]?.token == token { builders[id] = nil } } }
  func take(_ id: String) -> Result? { lock.withLock { builders.removeValue(forKey: id) }?.build() }
}

/// Fingerprinted pictures, collected from the scanning thread.
final class CandidateBox: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [SimilarImageFinder.Candidate] = []
  func append(_ c: SimilarImageFinder.Candidate) { lock.withLock { items.append(c) } }
  var all: [SimilarImageFinder.Candidate] { lock.withLock { items } }
}

/// `defaults write local.sweep ScanTimings -bool YES` appends how long each tool took to
/// ~/Library/Caches/local.sweep/scan-timings.txt.
/// How long each tool took on its last full run, so the scan ring can share itself out by time.
enum ScanDurations {
  static let key = "ScanDurations"
  /// A tool never run before counts as this many seconds.
  static let unknown: TimeInterval = 3

  static func expected(_ module: Module, _ tool: String, floor: TimeInterval = 0) -> TimeInterval {
    let d = (UserDefaults.standard.dictionary(forKey: key)?["\(module.rawValue).\(tool)"] as? Double) ?? unknown
    return max(0.5, floor, d)
  }

  static func remember(_ module: Module, _ tool: String, _ seconds: TimeInterval) {
    var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
    all["\(module.rawValue).\(tool)"] = seconds
    UserDefaults.standard.set(all, forKey: key)
  }
}

enum ScanTimings {
  static func note(_ module: Module, _ tool: String, _ seconds: TimeInterval) {
    guard UserDefaults.standard.bool(forKey: "ScanTimings"),
          let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appending(path: "local.sweep") else { return }
    let url = dir.appending(path: "scan-timings.txt")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(module.rawValue) \(tool) \(String(format: "%.1f", seconds))s\n"
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? Data(line.utf8).write(to: url) }
  }
}
