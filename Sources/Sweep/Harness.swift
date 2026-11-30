import AppKit
import SweepCore
import SwiftUI

/// `--selftest <dir>`: builds a fake home, runs every module end to end, and checks files
/// really move to the Trash and come back on Undo. `--snapshot <dir>`: renders every
/// screen in light and dark at the window's real size.
@MainActor
enum Harness {
  static func fixtureHome(_ dir: URL) throws -> Locations {
    let fm = FileManager.default
    try? fm.removeItem(at: dir)
    let home = dir.appending(path: "home")
    func put(_ p: String, _ n: Int = 40_000, data: Data? = nil, base: URL? = nil) throws {
      let u = (base ?? home).appending(path: p)
      try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
      try (data ?? Data(repeating: UInt8(p.count % 250), count: n)).write(to: u)
    }
    try put("Library/Caches/com.example.editor/blob", 3_000_000)
    try put("Library/Caches/com.example.music/blob", 900_000)
    try put("Library/Logs/ExampleSync/sync.log", 200_000)
    try put("Library/Developer/Xcode/DerivedData/Demo-abc/Build/x.o", 5_000_000)
    try put("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/A1/invoice.pdf", 400_000)
    try put("Library/Preferences/com.example.broken.plist", data: Data("garbage".utf8))
    let agent = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.updater", "ProgramArguments": ["/nonexistent/Updater"], "RunAtLoad": true], format: .xml, options: 0)
    try put("Library/LaunchAgents/com.example.updater.plist", data: agent)
    let ok = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.ok", "Program": "/bin/ls"], format: .xml, options: 0)
    try put("Library/LaunchAgents/com.example.ok.plist", data: ok)
    // A real Chrome history database: 2 visits and 1 search.
    let history = home.appending(path: "Library/Application Support/Google/Chrome/Default/History")
    try fm.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
    let sql = Process()
    sql.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    sql.arguments = [history.path, "CREATE TABLE urls(id INTEGER PRIMARY KEY); CREATE TABLE visits(id INTEGER PRIMARY KEY); CREATE TABLE keyword_search_terms(term TEXT); INSERT INTO visits VALUES (1),(2); INSERT INTO keyword_search_terms VALUES ('x');"]
    try sql.run(); sql.waitUntilExit()
    try put("Library/Caches/Google/Chrome/Default/Cache/data", 2_000_000)
    try put("Library/Containers/com.gone.removedapp/Data/x", 700_000)
    try put("Library/Preferences/com.gone.removedapp.plist", 2000)
    // Leftovers must be untouched for a while before they count; age the removed app's files.
    for p in ["Library/Containers/com.gone.removedapp", "Library/Preferences/com.gone.removedapp.plist"] {
      try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-90 * 86400)], ofItemAtPath: home.appending(path: p).path)
    }
    try put("Movies/Holiday 2019.mov", 12_000_000)
    // Cloud Files: iCloud Drive with a large (sparse) video, plus a Google Drive File Provider folder.
    try put("Library/Mobile Documents/com~apple~CloudDocs/Notes/Ideas.txt", 120_000)
    try put("Library/Mobile Documents/com~apple~CloudDocs/Talk Recording.mov", 0)
    let talk = try FileHandle(forWritingTo: home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Talk Recording.mov"))
    try talk.truncate(atOffset: 70 << 20); try talk.close()
    try put("Library/CloudStorage/GoogleDrive-test@example.com/My Drive/Budget.xlsx", 230_000)
    let same = Data(repeating: 42, count: 2_500_000)
    try put("Documents/Report.pdf", data: same)
    try put("Downloads/Report (1).pdf", data: same)
    try put("Downloads/Report copy.pdf", data: same)
    let old = home.appending(path: "Documents/Taxes 2021.numbers")
    try put("Documents/Taxes 2021.numbers", 90_000)
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-900 * 86400)], ofItemAtPath: old.path)
    let apps = dir.appending(path: "Applications")
    let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.editor", "CFBundleName": "Editor", "CFBundleShortVersionString": "3.2", "CFBundleExecutable": "Editor"], format: .xml, options: 0)
    try put("Editor.app/Contents/Info.plist", data: plist, base: apps)
    var fat = Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2])
    func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    fat += be(0x0100000C) + be(0) + be(4096) + be(3_000_000) + be(12) + be(0x01000007) + be(0) + be(3_004_096) + be(3_000_000) + be(12)
    fat += Data(count: 6_100_000)
    try put("Editor.app/Contents/MacOS/Editor", data: fat, base: apps)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apps.appending(path: "Editor.app/Contents/MacOS/Editor").path)
    try put("Library/Application Support/Editor/library.db", 1_200_000)
    try put("Library/Caches/com.anthropic.claudefordesktop/Cache_Data/f", 1_500_000)
    try put("Downloads/Old Setup.pkg", 700_000)
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60 * 86400)], ofItemAtPath: home.appending(path: "Downloads/Old Setup.pkg").path)
    try put(".ollama/models/blobs/sha256-demo", 4_000_000)
    try put(".Trash/Old Installer.dmg", 2_200_000)
    let recents = try NSKeyedArchiver.archivedData(withRootObject: ["items": [["Name": "Report.pages", "uuid": "R1"]]] as NSDictionary, requiringSecureCoding: false)
    try put("Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.RecentDocuments.sfl4", data: recents)
    let bad = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.vsearch.agent", "Program": "/bin/ls"], format: .xml, options: 0)
    try put("Library/LaunchAgents/com.vsearch.agent.plist", data: bad)
    for (name, w) in [("Beach.png", 600), ("Beach small.png", 420)] {
      let ctx = CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      ctx.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: w))
      ctx.setFillColor(CGColor(red: 0.95, green: 0.85, blue: 0.5, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: w / 3))
      ctx.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.1, alpha: 1)); ctx.fillEllipse(in: CGRect(x: w * 6 / 10, y: w * 6 / 10, width: w / 5, height: w / 5))
      // Faint grain keeps each file over Similar Images' 100 KB minimum, like a real photo.
      var seed: UInt64 = 0x9E3779B97F4A7C15
      func next() -> Int { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Int(seed % 1_000_003) }
      for _ in 0..<(w * w / 3) { ctx.setFillColor(CGColor(gray: CGFloat(next() % 101) / 100, alpha: 0.1)); ctx.fill(CGRect(x: next() % w, y: next() % w, width: 1, height: 1)) }
      try put("Pictures/\(name)", data: NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!)
    }
    try put("Library/Preferences/com.example.editor.plist", 3000)
    return Locations(home: home, applicationFolders: [apps], systemLaunchFolders: [dir.appending(path: "SystemLaunch")])
  }

  static func selfTest(dir: String) {
    _ = NSApplication.shared
    Task { @MainActor in
      let ok = await runSelfTest(dir: dir)
      exit(ok ? 0 : 1)
    }
    RunLoop.main.run()
  }

  static func runSelfTest(dir: String) async -> Bool {
    var pass = 0, fail = 0
    func check(_ name: String, _ ok: Bool) {
      if ok { pass += 1 } else { fail += 1 }
      print("\(ok ? "PASS" : "FAIL") \(name)")
    }
    for (name, ok) in SamplePack.selfTestChecks(dir: URL(fileURLWithPath: dir)) { check(name, ok) }
    do {
      let loc = try fixtureHome(URL(fileURLWithPath: dir))
      let m = AppModel(locations: loc, network: false, settingsSource: { SweepSettings(largeFileMB: 10) })
      let exists = { (p: String) in FileManager.default.fileExists(atPath: loc.home.appending(path: p).path) }
      func tile(_ mod: Module, _ id: String) -> Tile { m.flow(mod).tiles.first { $0.id == id }! }
      let log = CleanupLog(file: URL(fileURLWithPath: dir).appending(path: "log.jsonl"))
      let ignore = IgnoreList(file: URL(fileURLWithPath: dir).appending(path: "ignore.json"))
      var posted: [SweepCore.Alert] = []
      UserDefaults.standard.removeObject(forKey: "selftestAlerts")
      m.notifier = Notifier(defaultsKey: "selftestAlerts") { posted.append($0) }
      ActivityRecords.key = "selftestMalwareTally"; UserDefaults.standard.removeObject(forKey: ActivityRecords.key)
      m.flows.values.forEach { f in f.log = log; f.ignore = ignore; f.onScanned = { m.lastScans[$0.rawValue] = Date() } }
      m.diskMap.removalJob.log = log
      // Sidebar: every row shows its module's status as a small trailing badge.
      m.selection = .cleanup
      check("sidebar shows no status on a start screen", RailStatus.of(m.flow(.cleanup)) == .none)
      m.flow(.cleanup).phase = .scanning
      if case .working = RailStatus.of(m.flow(.cleanup)) { check("sidebar shows progress while scanning", true) } else { check("sidebar shows progress while scanning", false) }
      m.flow(.cleanup).phase = .intro
      for mod in Module.allCases where m.flows[mod] != nil && mod != .toolkit { m.flow(mod).scanNow() }
      check("sidebar shows results ready after a scan", RailStatus.of(m.flow(.cleanup)) == .ready)
      check("sidebar groups list every module once", Sidebar.order.count == Set(Sidebar.order).count && Set(Sidebar.order) == Set(Module.allCases.filter { $0 != .emailCleanup }))
      m.selection = .cleanup
      m.selection = .toolkit
      m.selection = .toolkit

      // Quit step before uninstalling.
      do {
        let me = Bundle.main.bundleIdentifier ?? "local.sweep"
        let listed = AppTerminator.running(["", "no.such.app", me, me], lookup: { $0 == me ? [NSRunningApplication.current] : [] })
        check("quit step lists each running app once and skips ones not running", listed.map(\.bundleID) == [me] && listed[0].instances.count == 1)
        let t = AppTerminator()
        var ran = 0
        t.gate(["no.such.app"]) { ran += 1 }
        check("uninstall goes straight on when none of the apps is running", ran == 1 && !t.isPresented)
        t.entries = listed
        t.gate([]) { ran += 1 }
        check("uninstall goes straight on with nothing to quit", ran == 2)
      }
      // Stopping a scan.
      do {
        let care = m.flow(.quickCheck)
        care.phase = .scanning
        care.tiles.dropFirst(2).forEach { $0.state = .idle; $0.groups = [] }
        care.requestStop()
        check("stop asks first and the scan goes on", care.confirmStop == .scan && care.phase == .scanning)
        care.stop()
        let late = care.tiles[2]
        check("stopped Quick Check keeps its cards: finished tools keep results, the rest say No result",
              care.phase == .results && !care.interrupted && care.confirmStop == nil && !care.tiles[0].stopped
                && late.stopped && late.headline == "No result" && !late.included)
        let junk = m.flow(.cleanup)
        junk.phase = .scanning
        junk.tiles.forEach { $0.state = .idle; $0.groups = [] }
        junk.stop()
        check("a module stopped before finding anything shows Scan stopped", junk.phase == .results && junk.interrupted)
        junk.startOver()
        check("Start Over clears a stopped scan", !junk.interrupted && junk.phase == .intro && !junk.tiles.contains { $0.stopped })
        junk.phase = .working
        junk.requestStop()
        check("stopping a clean asks first", junk.confirmStop == .work)
        junk.confirmStop = nil
        // Quick Check's rows line up with the stage card (r01: 1054 pt wide, 16 pt gaps).
        let W: CGFloat = 1054, gp: CGFloat = 16
        let st = CareGrid.width(row: 0, index: 0, rows: [3, 2], activeRow: 0, activeIndex: 0, total: W, gap: gp)
        let under = CareGrid.width(row: 1, index: 0, rows: [3, 2], activeRow: 0, activeIndex: 0, total: W, gap: gp)
        let mid = CareGrid.width(row: 1, index: 0, rows: [3, 2], activeRow: 0, activeIndex: 1, total: W, gap: gp)
        let bottom = CareGrid.width(row: 1, index: 1, rows: [3, 2], activeRow: 1, activeIndex: 1, total: W, gap: gp)
        let third = CareGrid.width(row: 0, index: 2, rows: [3, 2], activeRow: 1, activeIndex: 1, total: W, gap: gp)
        check("Quick Check rows follow the stage card", st == under && mid == nil && third.map { abs($0 - (W - 2 * gp) / 3) < 0.01 } == true
              && bottom.map { abs($0 - (third! * 2 + gp)) < 0.01 } == true)
        care.scanNow(); junk.scanNow()
        check("a new scan clears stopped tools", !care.tiles.contains { $0.stopped })
        // Protection's malware check in the background (live r03 66 s): results show, the card scans on.
        let prot = m.flow(.protection)
        let threats = prot.tiles.first { $0.id == "threats" }!
        prot.phase = .results; threats.state = .scanning
        let run = MalwareRun.shared.begin()
        check("a malware check left running shows behind Protection's results",
              prot.backgroundTile === threats && { if case .working = RailStatus.of(prot) { true } else { false } }())
        prot.requestStop()
        check("the malware card's Stop asks for confirmation first", prot.confirmStop == .scan && prot.backgroundTile === threats)
        prot.stop()
        check("the malware card's Stop ends the check and reads No result",
              prot.backgroundTile == nil && threats.stopped && threats.headline == "No result" && MalwareRun.shared.isCancelled(run)
                && !MalwareRun.shared.isCancelled(MalwareRun.shared.begin()))
        check("files scanned count uses compact K notation", MalwareCard.count(224_012) == "224.0K" && MalwareCard.count(950) == "950")
        // A real scan with the hand-over at once: results come up while the malware check runs, then it lands.
        ModuleFlow.backgroundAfter = 0
        prot.scan()
        var handedOver = false
        for _ in 0..<600 {
          if prot.backgroundTile != nil { handedOver = true }
          if threats.state == .ready { break }
          try? await Task.sleep(for: .milliseconds(20))
        }
        check("a slow malware check hands over to its card and finishes there",
              handedOver && prot.phase == .results && threats.state == .ready && threats.filesScanned != nil && prot.backgroundTile == nil)
        ModuleFlow.backgroundAfter = 60
        prot.scanNow()
      }
      // The Scan menu is rebuilt whenever the selection changes; modules without a scan flow (Disk Map,
      // Activity) must not trap there.
      for mod in [Module.diskMap, .myActivity] {
        m.selection = mod
        _ = ScanCommands(model: m).body
        check("scan menu builds for \(mod.title)", true)
      }

      // Cleanup
      let junk = tile(.cleanup, "systemJunk")
      for t in ["User Caches", "User Logs", "Xcode Junk", "Broken Preferences", "Orphaned Login Items"] { check("junk group \(t)", junk.groups.contains { $0.title == t }) }
      check("junk preselected", junk.selected.count == junk.items.count && !junk.items.isEmpty)
      let ai = tile(.cleanup, "aiClutter")
      check("AI clutter finds Claude cache and a local model", ai.groups.map(\.title) == ["AI App Leftovers", "Local Models"] && ai.items.contains { $0.note == "Claude" })
      check("AI clutter starts with nothing ticked and no card action", ai.selected.isEmpty && !ai.hasQuickAction)
      let busySC = ScanBusySheet.text(starting: .quickCheck, running: .cleanup), busyUnder = ScanBusySheet.text(starting: .cleanup, running: .quickCheck)
      let busyOther = ScanBusySheet.text(starting: .cleanup, running: .clutter)
      check("scan conflicts name who is scanning",
            busySC.info == "Stop it and run Quick Check instead?" && busySC.confirm == "Stop That Scan"
            && busyUnder.message == "A scan is running in Quick Check." && busyUnder.confirm == "Abort Quick Check Scan"
            && busyUnder.info == "Stop the Quick Check scan and switch to Cleanup?"
            && busyOther.info == "Stop it?" && busyOther.message == "Another section is already scanning.")
      check("cards say Clean, the review footer Clean Up", junk.cardActionTitle == "Clean" && junk.actionTitle == "Clean Up" && tile(.cleanup, "trash").cardActionTitle == "Clean")
      check("mail attachments found", tile(.cleanup, "mail").items.count == 1)
      check("trash bins found", tile(.cleanup, "trash").total >= 2_000_000)
      check("extra binaries found", tile(.cleanup, "binaries").total >= 3_000_000)
      let cleanup = m.flow(.cleanup)
      await cleanup.run([junk], skipping: [])
      check("junk moved to Trash", !exists("Library/Caches/com.example.editor") && !exists("Library/Developer/Xcode/DerivedData/Demo-abc"))
      check("junk tile done", { if case .done = junk.state { return true }; return false }())
      check("cleaning steps all done", !cleanup.steps.isEmpty && cleanup.steps.allSatisfy { $0.state == .done })
      check("cleanup log recorded the junk run", log.entries(module: "cleanup").first?.tool == "System Junk" && (log.entries().first?.items.count ?? 0) > 0)
      Trasher(home: loc.home).restore(junk.lastMoved)
      check("junk undo restores", exists("Library/Caches/com.example.editor/blob") && exists("Library/Developer/Xcode/DerivedData/Demo-abc/Build/x.o"))
      // Ignore on the quit prompt: the clean goes on without the
      // running app's files, finishes as a success, and leaves those files selected for later.
      cleanup.deliver(junk, junk.scanner(loc))
      cleanup.completion = nil
      await cleanup.run([junk], skipping: Set(junk.selectedItems.filter { $0.url.path.contains("com.example.editor") }.map(\.url)))
      check("ignore keeps the running app's files", exists("Library/Caches/com.example.editor/blob"))
      check("ignore still cleans the rest", !exists("Library/Developer/Xcode/DerivedData/Demo-abc"))
      check("ignore finishes as a success, with the held step marked Failed", cleanup.completion?.outcome == .success
              && (cleanup.completion?.leftBehind ?? 0) > 0 && cleanup.completion?.failedSteps == 0
              && cleanup.steps.contains { $0.state == .failed } && cleanup.steps.contains { $0.state == .done }
              && { if case .done = junk.state { return true }; return false }())
      check("ignored files stay listed and selected", junk.items.contains { $0.url.path.contains("com.example.editor") }
              && junk.selected.contains { $0.path.contains("com.example.editor") })
      check("ignored files are logged as failed with the reason", log.entries(module: "cleanup").contains {
        $0.tool == "System Junk: Failed" && $0.items.contains { $0.contains("was left in place") && $0.contains("is still running") } })
      // Ignore with nothing else to clean: the failure screen, not a success.
      Trasher(home: loc.home).restore(junk.lastMoved)
      cleanup.deliver(junk, junk.scanner(loc)); cleanup.completion = nil
      let all = Set(junk.selectedItems.map(\.url))
      cleanup.skipReasons = Dictionary(uniqueKeysWithValues: all.map { ($0, "Editor") })
      await cleanup.run([junk], skipping: all)
      // Every step Failed, yet "Cleanup finished 0 KB of Junk" with a warning on View Log.
      check("ignore with nothing else cleaned still completes, every step Failed", cleanup.completion?.outcome == .success
              && cleanup.completion?.bytesCleaned == 0 && (cleanup.completion?.leftBehind ?? 0) > 0
              && cleanup.steps.allSatisfy { $0.state == .failed } && exists("Library/Developer/Xcode/DerivedData/Demo-abc"))
      check("the failed log line names the app", log.entries(module: "cleanup").contains { $0.items.contains { $0.contains("Editor is still running") } })
      Trasher(home: loc.home).restore(junk.lastMoved)
      cleanup.completion = nil
      do {
        let item = { (p: String) in ScanItem(url: URL(fileURLWithPath: p), size: 0, category: "") }
        check("quit prompt and Ignore match an app's files by id, name and Mail's folder",
              ModuleFlow.owns(id: "org.mozilla.firefox", name: "Firefox", item: item("/u/Library/Caches/Firefox"))
                && ModuleFlow.owns(id: "com.apple.mail", name: "Mail", item: item("/u/Library/Mail/V10/x/Attachments/a.pdf"))
                && ModuleFlow.owns(id: "com.google.Chrome", name: "Google Chrome", item: item("/u/Library/Caches/com.google.chrome"))
                && !ModuleFlow.owns(id: "com.apple.Safari", name: "Safari", item: item("/u/Library/Caches/com.example.editor")))
      }
      // Stop while cleaning: the group in progress finishes, later groups are left alone and reported.
      cleanup.deliver(junk, junk.scanner(loc))
      let stopRun = Task { await cleanup.run([junk], skipping: []) }
      var spins = 0
      while !cleanup.steps.contains(where: { $0.state == .running }) && spins < 100_000 { await Task.yield(); spins += 1 }
      cleanup.stopWork()
      await stopRun.value
      check("stop while cleaning leaves later steps untouched", cleanup.steps.first?.state == .done && cleanup.steps.dropFirst().allSatisfy { $0.state == .waiting })
      check("stop while cleaning is reported", (cleanup.completion?.skippedSteps ?? 0) == cleanup.steps.count - 1 && cleanup.completion?.title == "Stopped" && !cleanup.stopping)
      Trasher(home: loc.home).restore(junk.lastMoved)
      cleanup.completion = nil

      // Safety: Run is inert just after results appear; a crashing purgeable call cannot take Sweep down.
      let guardFlow = m.flow(.performance)
      guardFlow.phase = .intro; guardFlow.phase = .results
      check("run button inert right after results", !guardFlow.runArmed)
      guardFlow.resultsShownAt = Date().addingTimeInterval(-2)
      check("run button armed after a moment", guardFlow.runArmed)
      let crash = PerformanceActions.recoverPurgeableInHelper(arguments: ["--crash-for-test"])
      check("purgeable helper crash is contained", crash?.contains("crashed") == true)

      // Protection
      // Extensions and cron jobs come from the real Mac; only the fixture home is checked here.
      check("threat found", tile(.protection, "threats").items.filter { $0.url.resolvingSymlinksInPath().path.hasPrefix(loc.home.resolvingSymlinksInPath().path) }.map(\.note) == ["com.vsearch.agent"])
      let chrome = tile(.protection, "privacy.chrome")
      check("privacy counts Chrome records", chrome.records == 3 && chrome.groups.first { $0.title == "Browsing History" }?.records == 2)
      check("privacy preselects history, not cookies", chrome.selectedRecords == 3)
      check("privacy reads recent items", tile(.protection, "privacy.recents").items.contains { $0.note == "Report.pages" })
      check("privacy skips browsers that are not there", tile(.protection, "privacy.safari").isEmpty && tile(.protection, "privacy.wifi").isEmpty)
      let protection = m.flow(.protection)
      await protection.run([chrome], skipping: [])
      check("privacy clean removes history", chrome.records == 0 && !chrome.privacyBackups.isEmpty)
      protection.undo(chrome)
      try? await Task.sleep(for: .milliseconds(300))
      check("privacy undo restores history", PrivacyData(locations: loc).scan(.chrome)?.records == 3)
      check("permissions explain missing access", tile(.protection, "permissions").note != nil)

      // Performance
      let tasks = tile(.performance, "maintenance")
      let offered = MaintenanceTask.allCases.filter { $0.isAvailable(in: .module, .current()) }
      check("maintenance lists the tasks that apply", tasks.items.count == offered.count)
      check("maintenance starts with nothing ticked", tasks.selected.isEmpty && tasks.hasQuickAction)
      tasks.runRecommendedIfNoneTicked()
      check("Run Tasks on the card takes the recommended tasks", tasks.selected.count == offered.count)
      tasks.selected = []
      // Review All opens with nothing ticked; Back gives the cards their own ticks again.
      let perf = m.flow(.performance)
      let bg = tile(.performance, "background"), bgTicks = bg.selected
      perf.openReviewAll(bg)
      let clearedAll = perf.tiles.allSatisfy { $0.selected.isEmpty }
      perf.closeManager()
      check("Review All starts with nothing ticked and Back restores the cards' ticks", clearedAll && bg.selected == bgTicks && perf.managerTile == nil)
      check("background items select broken agent", tile(.performance, "background").selectedItems.map(\.name) == ["com.example.updater.plist"])

      // Applications
      check("uninstaller lists Editor", tile(.applications, "uninstaller").items.map(\.name) == ["Editor.app"])
      check("leftovers find removed app", Set(tile(.applications, "leftovers").items.map(\.name)).isSuperset(of: ["com.gone.removedapp", "com.gone.removedapp.plist"]))
      m.uninstaller.loadNow()
      m.uninstaller.select(m.uninstaller.apps.first)
      check("uninstaller support files", Set(m.uninstaller.leftovers.map(\.name)) == ["Editor", "com.example.editor", "com.example.editor.plist"])
      m.uninstaller.remove(keepApp: false)
      check("uninstall moved app", !FileManager.default.fileExists(atPath: loc.applicationFolders[0].appending(path: "Editor.app").path))
      m.uninstaller.undo()
      check("uninstall undo", FileManager.default.fileExists(atPath: loc.applicationFolders[0].appending(path: "Editor.app").path))

      // Duplicates & Clutter
      check("duplicates: one set of 3, nothing ticked", tile(.clutter, "duplicates").groups.first?.items.count == 3 && tile(.clutter, "duplicates").selected.isEmpty)
      check("duplicate downloads: one extra copy, unticked in Duplicates & Clutter", tile(.clutter, "dupDownloads").items.count == 2 && tile(.clutter, "dupDownloads").selected.isEmpty)
      // Duplicate downloads count the extra copies: one set of two reads "1 duplicate download".
      check("duplicate downloads count the extra copies", tile(.clutter, "dupDownloads").headline == "1 duplicate download")
      check("similar images grouped", tile(.clutter, "similar").groups.first?.items.count == 2)
      do {
        // Stopped part-way through similar images still showed what it had ("21 Fresh Similar Images Found").
        let sim = tile(.clutter, "similar"), clutter = m.flow(.clutter), saved = sim.groups
        sim.state = .scanning; clutter.phase = .scanning
        PartialResults.shared.set("similar") { ([ScanGroup(title: "So far", symbol: "photo", detail: "", items: saved.first?.items ?? [])], [], nil) }
        clutter.stop()
        check("a tool stopped part-way keeps what it had found", sim.state == .ready && !sim.stopped && sim.groups.first?.title == "So far" && clutter.phase == .results)
        sim.apply((saved, [], nil))
      }
      let dl = tile(.clutter, "downloads")
      check("downloads lists only files in a browser's download history", dl.items.isEmpty && dl.selected.isEmpty)

      // Toolkit: one tool scans on its own and opens its review panel
      let tools = m.flow(.toolkit)
      check("toolkit lists every tool", tools.tiles.count == 22 + PrivacySource.allCases.count)
      let tj = tools.tiles.first { $0.id == "systemJunk" }!
      tools.scanOne(tj)
      for _ in 0..<100 where tools.managerTile == nil { try? await Task.sleep(for: .milliseconds(50)) }
      check("toolkit scan opens review", tools.managerTile === tj && !tj.isEmpty)
      check("modules untouched by a tool scan", m.flow(.cleanup).tiles[0] !== tj)
      tools.managerTile = nil

      // Quick Check skips areas turned off in Settings
      let care0 = m.flow(.quickCheck)
      care0.skipped = ["care.applications"]
      care0.scan()
      for _ in 0..<200 where care0.phase != .results { try? await Task.sleep(for: .milliseconds(50)) }
      check("quick check scan recorded for Activity", m.lastScans["quickCheck"] != nil)
      check("quick check skips turned-off area", care0.tiles.first { $0.id == "care.applications" }?.state == .idle)
      care0.skipped = []
      care0.scanNow()

      let lo = Set(tile(.clutter, "largeOld").items.map(\.name))
      check("large and old files: size alone qualifies", lo.contains("Holiday 2019.mov") && !lo.contains("Taxes 2021.numbers"))

      // Quick Check runs everything that is ticked
      let care = m.flow(.quickCheck)
      check("quick check has 5 cards ready", care.tiles.count == 5 && care.tiles.allSatisfy { $0.state == .ready })
      let careJunk = care.tiles.first { $0.id == "care.cleanup" }!
      let junkTitles = Set([Catalog.systemJunk(), Catalog.extraBinaries(), Catalog.mail(), Catalog.trashBins()].flatMap { $0.scanner(loc).groups.map(\.title) })
      check("quick check junk reuses System Junk, binaries, Mail and Trash groups", !junkTitles.isEmpty && Set(careJunk.groups.map(\.title)) == junkTitles)
      check("quick check never ticks the Trash", !careJunk.selectsAction(.emptyTrash))
      let careTasks = care.tiles.first { $0.id == "care.performance" }!.items.compactMap { $0.url.scheme == "sweep-task" ? $0.url.absoluteString : nil }
      check("quick check maintenance is DNS and purgeable, never RAM", Set(careTasks).isSubset(of: ["sweep-task:periodicScripts", "sweep-task:flushDNS", "sweep-task:freePurgeable"]) && careTasks.contains("sweep-task:flushDNS"))
      check("quick check performance lists tasks only", care.tiles.first { $0.id == "care.performance" }!.items.allSatisfy { $0.url.scheme == "sweep-task" })
      let runnable = care.tiles.filter { $0.included && $0.hasQuickAction && $0.action == .trash }
      await care.run(runnable, skipping: [])
      check("quick check cleaned junk and duplicate downloads", !exists("Library/Caches/com.example.editor") && ["Downloads/Report (1).pdf", "Downloads/Report copy.pdf"].filter(exists).count == 1)
      for t in runnable { Trasher(home: loc.home).restore(t.lastMoved) }
      check("quick check undo", exists("Library/Caches/com.example.editor/blob"))

      // Ignore List: hide one cache and a whole folder, then rescan
      let cleanupFlow = m.flow(.cleanup)
      cleanupFlow.scanNow()
      let sj = tile(.cleanup, "systemJunk")
      let editorCache = sj.items.first { $0.name == "com.example.editor" }!.url
      cleanupFlow.ignoreItems(sj, [editorCache])
      check("ignore removes item right away", !sj.items.contains { $0.url == editorCache } && !sj.selected.contains(editorCache))
      cleanupFlow.ignore.add([loc.home.appending(path: "Library/Developer")], tool: "System Junk")
      cleanupFlow.scanNow()
      check("ignored item and folder stay hidden after rescan", !sj.items.contains { $0.name == "com.example.editor" } && !sj.groups.contains { $0.title == "Xcode Junk" })
      check("ignore list shows both entries", ignore.entries().count == 2)
      ignore.remove(Set(ignore.entries().map(\.key)))
      cleanupFlow.scanNow()
      check("removing from ignore list brings items back", sj.items.contains { $0.name == "com.example.editor" } && sj.groups.contains { $0.title == "Xcode Junk" })

      // Notifications: a Quick Check scan with a threat in it alerts once, then stays quiet
      m.flow(.quickCheck).scanNow()
      m.flow(.protection).scanNow()
      m.recordScan(.quickCheck)
      check("threat alert after scan", posted.map(\.kind) == [.threats] && posted.first?.module == "protection")
      m.recordScan(.protection)
      check("Activity counts the files a malware scan went through", ActivityRecords.malware.scans >= 1 && ActivityRecords.malware.files > 0)
      check("threat alert repeats for each new scan", posted.filter { $0.kind == .threats }.count == 2)
      var fake = SystemStats(); fake.diskTotal = 500_000_000_000; fake.diskFree = 5_000_000_000; fake.memoryTotal = 1; fake.memoryUsed = 0
      let lowDisk = AlertRules.evaluate(stats: fake, battery: nil, lastScans: m.lastScans, lastSent: m.notifier.lastSent, settings: AlertSettings())
      m.notifier.send(lowDisk)
      check("low disk alert sent and opens Cleanup", posted.last?.kind == .lowDisk && posted.last?.module == "cleanup")
      let again = AlertRules.evaluate(stats: fake, battery: nil, lastScans: m.lastScans, lastSent: m.notifier.lastSent, settings: AlertSettings())
      check("low disk alert stays quiet right after", again.isEmpty)
      // Alert buttons, through fakes: nothing is emptied, freed or force quit here.
      var pressed: [String] = []
      m.notifier.handlers.emptyTrash = { pressed.append("empty") }
      m.notifier.handlers.freeUp = { pressed.append("free") }
      m.notifier.handlers.forceQuit = { pressed.append("quit \($0.map(String.init).joined(separator: ","))") }
      m.notifier.turnOff = { pressed.append("off \($0.rawValue)") }
      m.notifier.handle(.action(.emptyTrash), kind: .trash, module: "cleanup", detail: [])
      m.notifier.handle(.action(.freeUp), kind: .memory, module: "performance", detail: [])
      m.notifier.handle(.action(.forceQuitAll), kind: .trash, module: "performance", detail: ["11", "12"])
      m.notifier.handle(.ignore(.forever), kind: .memory, module: "performance", detail: [])
      check("alert buttons reach Empty Trash, Free Up, Force Quit Them All and Ignore Forever",
            pressed == ["empty", "free", "quit 11,12", "off memory"])
      m.notifier.handle(.ignore(.week), kind: .lowDisk, module: "cleanup", detail: [])
      check("Ignore for a week keeps the low disk alert quiet",
            AlertRules.evaluate(stats: fake, battery: nil, lastScans: m.lastScans, lastSent: [:], settings: AlertSettings(), ignored: m.notifier.ignored).isEmpty
              && Notifier.categories().first { $0.identifier == "trash" }?.actions.first?.title == "Empty Trash")
      m.notifier.clearIgnore(.lowDisk)
      m.notifier.quickCheckFinished(cleaned: 1_000_000, settings: AlertSettings())
      check("Quick Check finished in the background says what it cleaned and offers Show",
            posted.last?.title == "Quick Check cleanup finished" && posted.last?.kind.actions == [.show])
      // Background alerts, from a fake probe: an app hung past the grace period is reported once, with its pid for Force Quit.
      BackgroundMonitor.shared.probe = { [HungAppTracker.App(pid: 999_999, name: "Frozen")] }
      let t0 = Date()
      let firstLook = BackgroundMonitor.shared.checkHungApps(m, now: t0)
      let pastGrace = BackgroundMonitor.shared.checkHungApps(m, now: t0.addingTimeInterval(61))
      check("hung app alert waits a minute, then offers Force Quit for that app",
            firstLook.isEmpty && pastGrace.first?.title == "Frozen is not responding" && pastGrace.first?.detail == ["999999"] && posted.last?.kind == .hungApps)
      BackgroundMonitor.shared.probe = { [] }
      let fakeUSB = Drive(url: URL(fileURLWithPath: dir).appending(path: "FakeVolume"), name: "FakeVolume", total: 64_000_000_000, free: 1_000_000_000, format: "ExFAT")
      BackgroundMonitor.shared.drivesChanged(before: [], after: [fakeUSB], model: m)
      check("a new drive is announced and, nearly full, offered a clean up",
            posted.suffix(2).map(\.kind) == [.driveConnected, .driveFull] && posted.last?.detail == [fakeUSB.url.path])
      var ejected: [String] = []
      let keptDrives = m.drives
      m.unmount = { ejected.append($0.lastPathComponent) }
      m.drives = [fakeUSB, Drive(url: URL(fileURLWithPath: dir).appending(path: "FakeCard"), name: "FakeCard", total: 1, free: 1, format: "FAT32")]
      m.ejectAll()
      check("Eject All ejects every drive", ejected == ["FakeVolume", "FakeCard"])
      m.drives = keptDrives
      UserDefaults.standard.removeObject(forKey: "selftestAlerts")
      UserDefaults.standard.removeObject(forKey: "selftestAlerts.ignored")

      // Malware monitor: a harmless marker file dropped into a watched folder is flagged through the real file-event stream.
      let watchedDir = URL(fileURLWithPath: dir).appending(path: "Watched")
      try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
      MalwareWatch.rulesForTesting = try YaraRules(source: "rule SweepSelfTestMarker { strings: $a = \"SWEEP-SELFTEST-MARKER-55d0\" condition: $a }")
      let monitorBox = MonitorBox()
      let beforeMonitor = posted.count
      MalwareWatch.onHitsForTesting = { monitorBox.set($0) }
      MalwareWatch.shared.start(model: m, folders: [watchedDir])
      check("malware monitor starts watching", MalwareWatch.shared.isWatching)
      try await Task.sleep(for: .milliseconds(500))
      try Data("#!/bin/sh\necho hi\n".utf8).write(to: watchedDir.appending(path: "fine.sh"))
      try Data("#!/bin/sh\n# SWEEP-SELFTEST-MARKER-55d0\n".utf8).write(to: watchedDir.appending(path: "dropped.sh"))
      for _ in 0..<150 where monitorBox.get() == nil { try await Task.sleep(for: .milliseconds(100)) }
      let monitorFound = monitorBox.get() ?? []
      check("malware monitor flags only the new file that matches a rule", monitorFound.map(\.lastPathComponent) == ["dropped.sh"])
      // The watcher reports on the main actor by itself; give that a moment, then check it alerted exactly once.
      for _ in 0..<50 where posted.count == beforeMonitor { try await Task.sleep(for: .milliseconds(100)) }
      check("malware monitor sends a threat alert that opens Protection", posted.count == beforeMonitor + 1 && posted.last?.kind == .threats && posted.last?.module == "protection")
      MalwareWatch.shared.report(monitorFound, model: m)
      check("malware monitor does not repeat an alert for the same file", posted.count == beforeMonitor + 1)
      MalwareWatch.shared.stop()
      check("malware monitor stops", !MalwareWatch.shared.isWatching)
      MalwareWatch.onHitsForTesting = nil; MalwareWatch.rulesForTesting = nil
      let savedOld = try JSONDecoder().decode(SweepSettings.self, from: Data(#"{"largeFileMB":80,"alerts":{"enabled":true,"off":[],"lowDiskGB":25}}"#.utf8))
      check("settings saved by an older build load with the new defaults",
            savedOld.largeFileMB == 80 && savedOld.alerts.lowDiskGB == 25 && savedOld.malwareDepth == .balanced && savedOld.malwareMonitor && savedOld.alerts.careEveryDays == 7)
      UserDefaults.standard.removeObject(forKey: "selftestAlerts")

      // External drive junk: a fake drive folder, cleaned without the confirmation dialog
      let fakeDrive = URL(fileURLWithPath: dir).appending(path: "FakeUSB")
      try FileManager.default.createDirectory(at: fakeDrive.appending(path: ".Trashes/\(getuid())"), withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: fakeDrive.appending(path: "Photos"), withIntermediateDirectories: true)
      try Data(count: 50_000).write(to: fakeDrive.appending(path: ".Trashes/\(getuid())/deleted.mov"))
      try Data(count: 4096).write(to: fakeDrive.appending(path: "Photos/._IMG_2.jpg"))
      try Data(count: 9000).write(to: fakeDrive.appending(path: "Photos/IMG_2.jpg"))
      // The fake drive lives on the start-up disk, where "the Trash" is the user's own: delete instead.
      let freed = m.cleanDrive(Drive(url: fakeDrive, name: "FakeUSB", total: 1, free: 1, format: "ExFAT"), ask: false,
                               remove: { try FileManager.default.removeItem(at: $0) })
      check("drive junk cleaned", (freed ?? 0) >= 50_000 && !FileManager.default.fileExists(atPath: fakeDrive.appending(path: "Photos/._IMG_2.jpg").path))
      check("drive photos kept", FileManager.default.fileExists(atPath: fakeDrive.appending(path: "Photos/IMG_2.jpg").path))
      check("drive cleaning logged", log.entries().contains { $0.tool == "External Drive Junk" })
      check("menu recommendations available", !m.report.recommendations.isEmpty || m.report.grade == .good)

      // Activity
      let summary = ActivitySummary.from(log.entries())
      check("activity sums what was cleaned", summary.bytesFreed > 8_000_000 && summary.itemsRemoved > 5)
      let report = HealthReport.make(stats: m.stats, battery: BatteryInfo.read(), lastScans: m.lastScans)
      check("health report has a grade", [.good, .fair, .critical].contains(report.grade))

      // First-class local-only entry points reuse the existing review-first scanners.
      let cloudModule = m.flow(.cloudFiles)
      let mailModule = m.flow(.emailCleanup)
      check("cloud files has its own entry point", cloudModule.tiles.map(\.id) == ["cloud.synced", "cloud.largeSynced", "cloud.largeCloud", "cloud.all"] && cloudModule.tiles.allSatisfy { $0.action == .cloud })
      check("mail cleanup has its own entry point", mailModule.tiles.count == 1 && mailModule.tiles[0].id == "mailCleanup" && mailModule.tiles[0].action == .trash)

      // Shared clean-result exits preserve a safe review path and a deliberate return to intro.
      let completionFlow = m.flow(.cleanup)
      completionFlow.phase = .results
      completionFlow.completion = CompletionSummary(outcome: .partial, taskCount: 2, completedSteps: 3, failedSteps: 1)
      completionFlow.reviewRemaining()
      check("completion review returns to results", completionFlow.phase == .results && completionFlow.completion == nil)
      completionFlow.completion = CompletionSummary(outcome: .success, taskCount: 1, completedSteps: 1, failedSteps: 0, bytesCleaned: 1_900_000_000)
      completionFlow.completeRun()
      check("completion done returns to intro", completionFlow.phase == .intro && completionFlow.completion == nil)
      // Cleaning one part keeps the rest: findings left after a successful clean are offered for review.
      completionFlow.scanNow()
      check("findings left after a clean are offered for review", completionFlow.hasRemaining)
      let leftTiles = completionFlow.tiles.filter { !$0.isEmpty }
      leftTiles.dropFirst().forEach { $0.groups = [] }
      completionFlow.completion = CompletionSummary(outcome: .success, taskCount: 1, completedSteps: 1, failedSteps: 0, bytesCleaned: 1_000)
      check("one tool left still offers review", completionFlow.hasRemaining && leftTiles.count >= 1)
      leftTiles.first?.groups = []
      check("nothing left offers only Done", !completionFlow.hasRemaining)

      // Trashed-apps pop-over: apps join the list once each, non-apps are skipped, put-back apps drop out.
      var listing = TrashedAppsPopover.Listing()
      let a = URL(fileURLWithPath: "/Users/x/.Trash/A.app"), b = URL(fileURLWithPath: "/Users/x/.Trash/B.app")
      listing.add([a, URL(fileURLWithPath: "/Users/x/.Trash/notes.txt")]); listing.add([a, b])
      check("trashed apps pop-over lists each app once", listing.apps == [a, b])
      listing.prune { $0 != a }
      check("trashed apps pop-over drops apps put back", listing.apps == [b])
      let issue = NSHostingView(rootView: TrashedAppsIssueView(apps: [a, b]))
      check("trashed apps pop-over is 338 pt wide", abs(issue.fittingSize.width - 338) < 1)
      completionFlow.completeRun()

      // Space Map
      m.diskMap.scanNow()
      check("space map sorted", m.diskMap.current?.children.first?.name == "Library")
      // Disk Map removal: progress to "Removal finished", the map and its totals shrink, the run is logged, Undo.
      let lens = m.diskMap
      if let top = lens.current, let file = top.children.flatMap({ [$0] + $0.children }).first(where: { !$0.isFolder && $0.size > 0 && !$0.isCloud }) {
        lens.remove([file])
        for _ in 0..<100 where !(lens.removal?.finished ?? false) { try? await Task.sleep(for: .milliseconds(50)) }
        check("space removal completes", lens.removal?.title == "Removal finished" && !FileManager.default.fileExists(atPath: file.url.path))
        check("space removal shrinks the map", lens.current.map { $0.size == top.size - file.size } ?? false)
        check("space removal is logged", log.entries(module: Module.diskMap.rawValue).first?.items == [file.url.path])
        lens.undoRemoval()
        check("space removal undo restores", FileManager.default.fileExists(atPath: file.url.path))
        check("space removal undo puts the map back without a rescan", !lens.loading && lens.current?.size == top.size)
        lens.scanNow()
      } else {
        check("space removal fixture has a file", false)
      }

      // Every module, phase and review panel opens in a real window
      for mod in Module.allCases {
        m.selection = mod
        for phase in [ModuleFlow.Phase.intro, .results] {
          m.flows[mod]?.phase = phase
          let w = window(MainView(model: m)); w.displayIfNeeded()
          check("window \(mod.title) \(phase)", w.frame.height < 1200)
          w.close()
        }
        for t in m.flows[mod]?.tiles ?? [] where !t.isEmpty {
          m.flows[mod]?.managerTile = t
          let w = window(MainView(model: m)); w.displayIfNeeded()
          check("review \(mod.title) / \(t.title)", w.frame.height < 1200)
          w.close()
          m.flows[mod]?.managerTile = nil
        }
      }
      // Cloud Files: nothing ticked; a failed eviction leaves the file; Move to Trash moves it and Undo brings it back.
      let cloud = tile(.clutter, "cloud")
      check("cloud lists iCloud and Google Drive", cloud.groups.map(\.title) == ["iCloud Drive: Large Files", "iCloud Drive: Other", "Google Drive (test@example.com): Other"])
      check("cloud nothing preselected", cloud.selected.isEmpty)
      let ideas = loc.home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Notes/Ideas.txt")
      cloud.selected = [ideas]
      await m.flow(.clutter).runCloud(cloud, trash: false)
      check("cloud evict of a non-synced file fails safely", exists("Library/Mobile Documents/com~apple~CloudDocs/Notes/Ideas.txt") && { if case .failed = cloud.state { return true }; return false }())
      cloud.selected = [ideas]
      await m.flow(.clutter).runCloud(cloud, trash: true)
      check("cloud trash moves the file", !exists("Library/Mobile Documents/com~apple~CloudDocs/Notes/Ideas.txt") && cloud.canUndo)
      m.flow(.clutter).undo(cloud)
      check("cloud undo restores", exists("Library/Mobile Documents/com~apple~CloudDocs/Notes/Ideas.txt"))
      if let d = UserDefaults(suiteName: "local.sweep.selftest.malware-ignore") {
        d.removePersistentDomain(forName: "local.sweep.selftest.malware-ignore")
        let list = MalwareIgnoreList(defaults: d)
        list.ignore(path: loc.home.appending(path: "Downloads/x.pkg")); list.ignore(teamID: "ABCDE12345")
        let e = AppModel.malwareEntries(list)
        check("ignored threats are listed under Threat Removal", e.map(\.tool) == ["Threat Removal", "Threat Removal"] && e.last?.key == "team:ABCDE12345")
        d.removePersistentDomain(forName: "local.sweep.selftest.malware-ignore")
      }
      check("safety refuses home Library",!SafetyPolicy.canTrash(loc.home.appending(path: "Library"), home: loc.home))
    } catch {
      check("fixture: \(error)", false)
    }
    print("SELFTEST \(pass) passed, \(fail) failed")
    return fail == 0
  }

  /// Draws the window's content into a 2× PNG without the window server.
  static func offscreen(_ w: NSWindow, to url: URL) -> Bool {
    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
    v.cacheDisplay(in: v.bounds, to: rep)
    guard let data = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? data.write(to: url)) != nil
  }

  static func window<V: View>(_ v: V, size: NSSize = NSSize(width: 1200, height: 752)) -> NSWindow {
    let w = KeyableWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.animationBehavior = .none
    w.titlebarAppearsTransparent = true
    w.titleVisibility = .hidden
    w.isReleasedWhenClosed = false
    w.isOpaque = false
    w.backgroundColor = .clear
    w.contentView = NSHostingView(rootView: v.frame(width: size.width, height: size.height))
    w.setContentSize(size)
    w.orderFrontRegardless()
    w.makeKey()
    return w
  }

  /// The titles of every button an accessibility client reaches in this process, asked through the accessibility
  /// API as VoiceOver asks (SwiftUI builds its tree only for a real client). Runs off the main thread while it pumps.
  static func axButtons() -> [String] {
    let pid = ProcessInfo.processInfo.processIdentifier
    nonisolated(unsafe) var out: [String] = []
    nonisolated(unsafe) var done = false
    DispatchQueue.global().async {
      func value(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
      func walk(_ e: AXUIElement, _ d: Int) {
        guard d < 60 else { return }
        if value(e, kAXRoleAttribute) as? String == "AXButton" {
          let t = (value(e, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (value(e, kAXDescriptionAttribute) as? String) ?? ""
          if !t.isEmpty { out.append(t) }
        }
        for k in (value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(k, d + 1) }
      }
      walk(AXUIElementCreateApplication(pid), 0)
      done = true
    }
    let limit = Date().addingTimeInterval(20)
    while !done && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    return out
  }

  /// `--ax-probe`: what accessibility reaches on a results screen, alone and under an open review panel.
  static func axProbe() {
    Entrance.settled = true
    let app = NSApplication.shared
    app.setActivationPolicy(.regular); app.finishLaunching()
    guard let loc = try? fixtureHome(URL(fileURLWithPath: NSTemporaryDirectory() + "sweep-axprobe-home")) else { print("error: fixture"); exit(2) }
    let m = AppModel(locations: loc, network: false, settingsSource: { SweepSettings(largeFileMB: 10) })
    let f = m.flow(.performance); f.scanNow()
    m.selection = .performance; f.phase = .results; f.managerTile = nil; f.completion = nil
    f.tiles.filter { $0.state == .scanning }.forEach { $0.state = .ready }
    let w = window(RootView(model: m))
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    _ = axButtons(); RunLoop.main.run(until: Date().addingTimeInterval(1))  // the first question only makes SwiftUI build its tree
    let open = axButtons()
    f.managerTile = f.tiles.first { !$0.isEmpty }
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    let covered = axButtons()
    w.close()
    let cards = ["Show All Tasks", "Review", "Run Tasks"]
    let leaked = cards.filter(covered.contains)
    print("results:", open); print("manager:", covered)
    print(cards.allSatisfy(open.contains) && leaked.isEmpty ? "ok: the covered results screen is out of reach" : "FAIL: reachable under the manager: \(leaked)")
    exit(cards.allSatisfy(open.contains) && leaked.isEmpty ? 0 : 1)
  }

  static func snapshot(dir: String, only: String?) {
    Entrance.settled = true  // snapshots show cards at rest
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory); app.activate()
    let out = URL(fileURLWithPath: dir)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    guard let loc = try? fixtureHome(URL(fileURLWithPath: NSTemporaryDirectory() + "sweep-snapshot-home")) else { print("error: fixture"); exit(2) }
    let m = AppModel(locations: loc, network: false, settingsSource: { SweepSettings(largeFileMB: 10) })
    for mod in Module.allCases where m.flows[mod] != nil && mod != .toolkit { m.flow(mod).scanNow() }
    let snapLog = CleanupLog(file: URL(fileURLWithPath: NSTemporaryDirectory() + "sweep-snapshot-log.jsonl"))
    try? FileManager.default.removeItem(at: snapLog.file)
    snapLog.append(LogEntry(module: "cleanup", tool: "System Junk", bytes: 1_840_000_000, items: Array(repeating: "x", count: 412)))
    snapLog.append(LogEntry(module: "clutter", tool: "Duplicates", bytes: 620_000_000, items: Array(repeating: "x", count: 37)))
    snapLog.append(LogEntry(module: "cleanup", tool: "AI App Leftovers", bytes: 310_000_000, items: Array(repeating: "x", count: 9)))
    snapLog.append(LogEntry(module: "performance", tool: "Maintenance Tasks", bytes: 0, items: ["Reset DNS Cache", "Rebuild Mail Index"]))
    m.flows.values.forEach { $0.log = snapLog }
    m.battery = BatteryInfo.read()
    m.lastScans = ["quickCheck": Date().addingTimeInterval(-3 * 86400), "cleanup": Date().addingTimeInterval(-3 * 86400)]
    m.flow(.toolkit).tiles.prefix(4).forEach { $0.apply($0.scanner(loc)) }
    m.favorites = ["aiClutter"]
    m.uninstaller.loadNow(); m.uninstaller.select(m.uninstaller.apps.first)
    var states: [(String, () -> Void)] = []
    for mod in Module.allCases {
      let f = m.flows[mod]
      let name = mod.title.replacingOccurrences(of: " ", with: "")
      if mod != .toolkit && mod != .myActivity { states.append(("\(name)-1Intro", { m.selection = mod; f?.phase = .intro; f?.managerTile = nil; f?.completion = nil; m.diskMap.path = [] })) }
      if mod == .toolkit {
        states.append(("Toolkit-2Page", { m.selection = mod }))
      } else if mod == .myActivity {
        states.append(("MyActivity-2Page", { m.selection = mod }))
      } else if let f {
        states.append(("\(name)-2Results", { m.selection = mod; f.phase = .results; f.managerTile = nil; f.completion = nil; f.tiles.filter { $0.state == .scanning }.forEach { $0.state = .ready } }))
        states.append(("\(name)-3Review", { m.selection = mod; f.phase = .results; f.completion = nil; f.managerTile = f.tiles.first { !$0.isEmpty } }))
      } else {
        states.append(("\(name)-2Map", { m.selection = mod; m.diskMap.scanNow() }))
      }
    }
    states.append(("Cleanup-5AIClutter", {
      m.selection = .cleanup; let f = m.flow(.cleanup); f.phase = .results; f.managerTile = f.tiles.first { $0.id == "aiClutter" }
    }))
    states.append(("Clutter-4Duplicates", {
      m.selection = .clutter; let f = m.flow(.clutter); f.phase = .results; f.managerTile = f.tiles.first { $0.id == "duplicates" }
    }))
    states.append(("Clutter-5Cloud", {
      m.selection = .clutter; let f = m.flow(.clutter); f.phase = .results
      let t = f.tiles.first { $0.id == "cloud" }!
      // Show one file as cloud-only (a fixture cannot make a real placeholder).
      t.groups = t.groups.map { g in
        var g = g
        g.items = g.items.map { i in
          i.name.hasPrefix("Talk") ? ScanItem(url: i.url, size: i.size, category: CloudFiles.cloudOnly, modified: i.modified, note: "Not on this Mac") : i
        }
        return g
      }
      t.selected = Set(t.items.filter { $0.name == "Budget.xlsx" }.map(\.url))
      f.managerTile = t
    }))
    states.append(("Applications-4Uninstaller", {
      m.selection = .applications; let f = m.flow(.applications); f.phase = .results; f.managerTile = f.tiles.first { $0.id == "uninstaller" }
    }))
    states.append(("Performance-4Tasks", {
      m.selection = .performance; let f = m.flow(.performance); f.phase = .results; f.managerTile = f.tiles.first { $0.id == "maintenance" }
    }))
    states.append(("Protection-4Privacy", {
      m.selection = .protection; let f = m.flow(.protection); f.phase = .results; f.managerTile = f.tiles.first { $0.id == "privacy.chrome" }
    }))
    states.append(("Protection-6Background", {
      m.selection = .protection; let f = m.flow(.protection); f.managerTile = nil; f.completion = nil; f.phase = .results
      f.tiles.first { $0.id == "threats" }?.state = .scanning
      ScanProgress.shared.set("/Applications/Example.app/Contents/Frameworks/Versions/C/Libraries/libvk_swiftshader.dylib")
    }))
    states.append(("Protection-7Safe", {
      m.selection = .protection; let f = m.flow(.protection); f.managerTile = nil; f.completion = nil; f.phase = .results
      if let t = f.tiles.first(where: { $0.id == "threats" }) { t.state = .ready; t.groups = []; t.stopped = false; t.filesScanned = 224_012 }
    }))
    states.append(("QuickCheck-0Scanning", {
      m.selection = .quickCheck; let f = m.flow(.quickCheck); f.managerTile = nil; f.phase = .scanning; f.scanningIndex = 1
      f.tiles[1].state = .scanning; ScanProgress.shared.set("/Library/LaunchAgents/com.example.agent.plist")
    }))
    states.append(("QuickCheck-3Stopped", {
      m.selection = .quickCheck; let f = m.flow(.quickCheck); f.managerTile = nil; f.completion = nil; f.phase = .results
      for (i, t) in f.tiles.enumerated() { t.state = i == 0 ? .ready : .idle; t.stopped = i != 0 }
    }))
    states.append(("Cleanup-2ResultsNoAccess", {
      m.selection = .cleanup; let f = m.flow(.cleanup); f.managerTile = nil; f.completion = nil; f.phase = .results
      m.fullDiskAccess = false
    }))
    states.append(("Cleanup-0Scanning", {
      m.selection = .cleanup; let f = m.flow(.cleanup); f.managerTile = nil; f.completion = nil; f.phase = .scanning
      m.fullDiskAccess = true
      ScanProgress.shared.set("/Users/me/Library/Caches/com.example.editor")
    }))
    states.append(("Cleanup-4Working", {
      m.selection = .cleanup; let f = m.flow(.cleanup); f.managerTile = nil; f.phase = .working; f.workingTitle = "Cleaning System Junk…"
      f.steps = [WorkStep(title: "User Caches", detail: "5.9 MB", state: .done), WorkStep(title: "User Logs", detail: "201 KB", state: .running), WorkStep(title: "Xcode Junk", detail: "5 MB")]
    }))
    states.append(("Cleanup-6Completion", {
      m.selection = .cleanup; let f = m.flow(.cleanup); f.managerTile = nil; f.phase = .results
      f.completion = CompletionSummary(outcome: .success, taskCount: 1, completedSteps: 5, failedSteps: 0, bytesCleaned: 1_900_000_000)
    }))
    let snapIgnore = IgnoreList(file: URL(fileURLWithPath: NSTemporaryDirectory() + "sweep-snapshot-ignore.json"))
    try? FileManager.default.removeItem(at: snapIgnore.file)
    snapIgnore.add([loc.home.appending(path: "Library/Caches/com.example.music")], tool: "System Junk")
    snapIgnore.add([loc.home.appending(path: "Projects")], tool: "Large Files")
    m.flows.values.forEach { $0.ignore = snapIgnore }
    m.reloadIgnore()
    for d in [PanelDetail.protection, .storage, .memory, .battery, .cpu, .network, .devices] where only == "MenuBarDetails" {
      let w = window(MenuBarPanel(model: m, startDetail: d).fixedSize(), size: NSSize(width: 428, height: 697))
      RunLoop.main.run(until: Date().addingTimeInterval(4.5))
      let url = out.appending(path: "MenuBarDetail-\(d.rawValue).png")
      let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", url.path]; try? p.run(); p.waitUntilExit()
      print(p.terminationStatus == 0 || offscreen(w, to: url) ? "wrote \(url.path)" : "error: \(url.lastPathComponent)")
      w.close()
    }
    if only == nil || only == "MenuBarPanel" {
      let w = window(MenuBarPanel(model: m).fixedSize(), size: NSSize(width: 428, height: 697))
      RunLoop.main.run(until: Date().addingTimeInterval(2.5))
      let url = out.appending(path: "MenuBarPanel.png")
      let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", url.path]; try? p.run(); p.waitUntilExit()
      print(p.terminationStatus == 0 || offscreen(w, to: url) ? "wrote \(url.path)" : "error: MenuBarPanel")
      w.close()
    }
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] where only == nil || only == "Settings" {
      app.appearance = NSAppearance(named: appearance)
      for (name, page) in [("1Privacy", OnboardingView.Page.privacy), ("2Access", .access)] {
        let w = window(OnboardingView(model: m, start: page) {}, size: NSSize(width: 1200, height: 720))
        w.appearance = NSAppearance(named: appearance)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let url = out.appending(path: "Onboarding-\(name)-\(suffix).png")
        print(offscreen(w, to: url) ? "wrote \(url.path)" : "error: Onboarding-\(name)")
        w.close()
      }
      for tab in SettingsTab.allCases {
        // Each tab at its own height, as the window resizes to the tab in the app.
        let pane = SettingsPane(tab: tab, model: m).background(Color(nsColor: .windowBackgroundColor))
        let h = NSHostingView(rootView: pane).fittingSize.height
        let w = window(pane, size: NSSize(width: SettingsMetrics.width, height: h))
        w.appearance = NSAppearance(named: appearance)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let url = out.appending(path: "Settings-\(tab.rawValue)-\(suffix).png")
        print(offscreen(w, to: url) ? "wrote \(url.path)" : "error: Settings-\(tab.rawValue)")
        w.close()
      }
    }
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      app.appearance = NSAppearance(named: appearance)
      for (title, prep) in states where only == nil || title.hasPrefix(only!) {
        prep()
        let w = window(RootView(model: m))
        w.appearance = NSAppearance(named: appearance)
        RunLoop.main.run(until: Date().addingTimeInterval(1.4))
        let url = out.appending(path: "\(title)-\(suffix).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", url.path]
        try? p.run(); p.waitUntilExit()
        // With the screen locked the window server will not capture; draw the view offscreen instead
        // (materials and glass come out flat, layout and colour are exact).
        let ok = p.terminationStatus == 0 || offscreen(w, to: url)
        print(ok ? "wrote \(url.path)" : "error: screencapture failed for \(title)")
        w.close()
      }
    }
    exit(0)
  }
}

final class KeyableWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

/// Holds what the malware monitor reported from its own queue until the self-test reads it.
private final class MonitorBox: @unchecked Sendable {
  private let lock = NSLock()
  private var urls: [URL]?
  func set(_ u: [URL]) { lock.lock(); urls = u; lock.unlock() }
  func get() -> [URL]? { lock.lock(); defer { lock.unlock() }; return urls }
}
