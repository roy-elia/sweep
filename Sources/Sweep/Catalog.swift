import AppKit
import SweepCore

/// What each module checks. Every tile is a scanner plus the action its button runs.
@MainActor
enum Catalog {
  typealias Out = (groups: [ScanGroup], preselect: Set<URL>, note: String?)

  static func all(_ loc: Locations, settings: @escaping @Sendable () -> SweepSettings, network: Bool = true) -> [Module: ModuleFlow] {
    var m: [Module: ModuleFlow] = [:]
    m[.cleanup] = ModuleFlow(.cleanup, tiles: [systemJunk(), aiClutter(), mail(), trashBins(), extraBinaries()], locations: loc)
    m[.protection] = ModuleFlow(.protection, tiles: [threats(network: network), permissions()] + privacyTiles(), locations: loc)
    m[.performance] = ModuleFlow(.performance, tiles: [maintenance(recommendedOnly: false), loginItems(), backgroundItems(), snapshots()], locations: loc)
    m[.applications] = ModuleFlow(.applications, tiles: [uninstaller(), updates(network: network), unusedApps(), leftovers(), installationFiles(), macOSUpdates(), unsupportedApps()], locations: loc)
    // Sweep opens Duplicates & Clutter with nothing selected, so its copy of Duplicate Downloads starts unticked.
    m[.clutter] = ModuleFlow(.clutter, tiles: [duplicates(settings), similarImages(settings), largeOld(settings), downloads(), duplicateDownloads(ticked: false), unusedDiskImages(), cloudFiles()], locations: loc)
    // These are intentionally local-only views. They never sign into a mail or cloud account; they make
    // the existing on-disk scanners easier to discover and keep their actions review-first.
    m[.cloudFiles] = ModuleFlow(.cloudFiles, tiles: cloudModuleTiles(), locations: loc)
    m[.emailCleanup] = ModuleFlow(.emailCleanup, tiles: [mailCleanup()], locations: loc)
    // Toolkit: every tool on its own, with its own state, so a single scan does not disturb the modules.
    let tools = [systemJunk(), aiClutter(), mail(), trashBins(), extraBinaries(), threats(network: network), permissions(),
                 maintenance(recommendedOnly: false), loginItems(), backgroundItems(), snapshots(), uninstaller(), updates(network: network),
                 unusedApps(), leftovers(), duplicates(settings), similarImages(settings), largeOld(settings), downloads(), duplicateDownloads(), unusedDiskImages(), cloudFiles()] + privacyTiles()
    let toolsFlow = ModuleFlow(.toolkit, tiles: tools.sorted { $0.title < $1.title }, locations: loc)
    toolsFlow.phase = .results
    m[.toolkit] = toolsFlow
    let care = [
      QuickCheckCards.junk([systemJunk(), extraBinaries(), mail(), trashBins()]),
      relabel(threats(network: network), "care.protection", "Protection"),
      relabel(maintenance(recommendedOnly: true), "care.performance", "Performance"),
      relabel(updates(network: network, vitalOnly: true), "care.applications", "Applications"),
      relabel(duplicateDownloads(), "care.clutter", "Duplicates & Clutter"),
    ]
    m[.quickCheck] = ModuleFlow(.quickCheck, tiles: care, locations: loc)
    for mod in [Module.cleanup, .protection, .performance, .applications, .clutter, .cloudFiles, .emailCleanup] {
      for t in m[mod]?.tiles ?? [] { Pack.iconModules[t.iconID] = mod }
    }
    return m
  }

  static func relabel(_ t: Tile, _ id: String, _ title: String) -> Tile {
    let n = Tile(id, title, symbol: t.symbol, blurb: t.blurb, action: t.action, metric: t.metric, empty: t.emptyText, scanner: t.scanner)
    n.noun = id == "care.cleanup" ? "junk" : t.noun
    n.iconID = t.iconID
    return n
  }

  nonisolated static func group(_ title: String, _ symbol: String, _ detail: String = "", _ items: [ScanItem]) -> [ScanGroup] {
    items.isEmpty ? [] : [ScanGroup(title: title, symbol: symbol, detail: detail, items: items)]
  }

  // MARK: Cleanup

  static func systemJunk() -> Tile {
    Tile("systemJunk", "System Junk", symbol: "archivebox.fill", blurb: "Caches, logs, developer leftovers, broken preferences and login items.",
         action: .trash, empty: "No system junk") { loc in
      let g = JunkScanner(locations: loc).scan(only: JunkScanner.systemJunkTitles)
      return (g, JunkScanner.preselect(g), nil)
    }
  }

  static func aiClutter() -> Tile {
    Tile("aiClutter", "AI App Leftovers", symbol: "sparkles.rectangle.stack.fill", blurb: "Cache, log and temporary files left by AI tools, plus models you downloaded.",
         action: .trash, empty: "No AI clutter") { loc in
      // Sweep opens AI App Leftovers with nothing ticked ("Select: None"), so its card offers only Review.
      let g = AIClutterScanner(locations: loc).scan()
      return (g, [], nil)
    }
  }

  static func mail() -> Tile {
    Tile("mail", "Mail Attachments", symbol: "paperclip", blurb: "Copies of attachments Mail keeps on this Mac and files you opened from Mail. Mail downloads attachments again when needed.",
         action: .trash, empty: "No mail attachments") { loc in
      let r = MailScanner(locations: loc).scan()
      return (r.groups, r.preselect, nil)
    }
  }

  /// A dedicated entry point for the same local Mail cache scanner used by Cleanup. It does not connect
  /// to, index, or alter a mail provider; it only surfaces files Mail already keeps on this Mac.
  static func mailCleanup() -> Tile {
    Tile("mailCleanup", "Mail on This Mac", symbol: "envelope.badge.fill",
         blurb: "Attachments, messages in Mail Trash and downloaded files kept locally. Nothing is selected until you review it.",
         action: .trash, empty: "No local mail files", icon: "mail") { loc in
      let r = MailScanner(locations: loc).scan(includeTrash: true)
      return (r.groups, [], "Sweep only reviews local Mail files. It never signs into or changes an email account.")
    }
  }

  static func trashBins() -> Tile {
    Tile("trash", "Trash Folders", symbol: "trash.fill", blurb: "What is already in the Trash on this Mac, on your other disks and in iCloud. Emptying it deletes these for good.",
         action: .emptyTrash, empty: "Trash is empty") { loc in
      // Mail's Trash mailboxes are a bin too ("Mail Trashes").
      let g = TrashBinScanner(locations: loc).scan() + [MailScanner(locations: loc).trashGroup()].compactMap { $0 }
      return (g, Set(g.flatMap(\.items).map(\.url)), nil)
    }
  }

  static func extraBinaries() -> Tile {
    Tile("binaries", "Unused Architectures", symbol: "cpu.fill", blurb: "Apps that ship code for both Apple silicon and Intel. Sweep reports the size; it never modifies signed apps.",
         action: .reveal, empty: "No extra binaries") { loc in
      // Apps that are open are left alone (that is how Sweep leaves itself out).
      let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
      let apps = AppInventory.scan(folders: loc.applicationFolders).filter { !running.contains($0.url.standardizedFileURL.path) }
      let items = UniversalBinary.scan(apps: apps)
      return (group("Dual-Architecture Apps", "cpu", "Space taken by code for the other processor type.", items), [], nil)
    }
  }

  // MARK: Protection

  static func threats(network: Bool) -> Tile {
    Tile("threats", "Threat Removal", symbol: "shield.lefthalf.filled", blurb: "Files that match Apple's XProtect malware rules and the malware sources in Settings, plus background programs and browser add-ons to review.",
         action: .trash, metric: .count("threat", "threats"), empty: "No threats") { loc in
      var review = MalwareReview(locations: loc, sources: .standard(loc, network: network))
      // The depth and external-drive choices in Settings apply to the real Mac only, not to a test home.
      if loc.home == FileManager.default.homeDirectoryForCurrentUser {
        let s = SweepSettings.load()
        review.depth = s.malwareDepth
        if s.malwareDepth == .deep || s.scanExternalDrives { review.extraRoots = ExternalDrives.list().map(\.url) }
        review.openDiskImages = s.scanDiskImages
        review.openArchives = s.scanArchives
        review.mailAttachmentsOn = s.scanMailAttachments
        review.includeCloudFiles = !s.excludeCloudFiles
      }
      let run = MalwareRun.shared.begin()
      let r = review.run { MalwareRun.shared.isCancelled(run) }
      MalwareRun.shared.finish(run, files: r.filesWalked)
      // The panel's "Last scanned file" also counts the full malware scan's last file.
      let last = ScanProgress.shared.path
      if last.hasPrefix("/") { LastScanned.shared.set(URL(fileURLWithPath: last).lastPathComponent); LastScanned.shared.persist() }
      return (r.groups, r.preselect, r.note)
    }
  }

  /// One tile per place that keeps traces: each browser, the Recent Items lists, saved Wi-Fi networks.
  static func privacyTiles() -> [Tile] { PrivacySource.allCases.map(privacy) }

  /// What is selected after a scan: browsing traces and recent items. Never cookies (they sign you out),
  /// passwords, form data or Wi-Fi networks; never anything locked.
  nonisolated static let privacyPreselect: Set<PrivacyCategory> = [.history, .searches, .downloads, .tabs, .recentApps, .recentDocs, .recentServers]

  static func privacy(_ source: PrivacySource) -> Tile {
    Tile("privacy.\(source.rawValue)", source.title, symbol: source.symbol, blurb: source.blurb, action: .privacy,
         metric: .records("item", "items"), empty: "No \(source.title) items") { loc in
      guard let r = PrivacyData(locations: loc).scan(source) else { return ([], [], nil) }
      let pre = r.groups.flatMap(\.items).filter { i in
        i.locked == nil && i.count > 0 && PrivacyRef(url: i.url).map { privacyPreselect.contains($0.category) } == true
      }
      return (r.groups, Set(pre.map(\.url)), r.note)
    }
  }

  static func permissions() -> Tile {
    Tile("permissions", "App Permissions", symbol: "video.fill", blurb: "Apps allowed to use your camera, microphone, screen and other protected data.",
         action: .revoke, metric: .count("permission", "permissions"), empty: "No permissions found") { loc in
      guard let g = PermissionScanner(locations: loc).scan() else { return ([], [], PrivacyData.needsFullDiskAccess) }
      return (g, [], nil)
    }
  }

  // MARK: Performance

  static func maintenance(recommendedOnly: Bool) -> Tile {
    Tile(recommendedOnly ? "careTasks" : "maintenance", "Maintenance Tasks", symbol: "wrench.and.screwdriver.fill",
         blurb: "Quick fixes for DNS, purgeable space, Spotlight, Mail and permissions.",
         action: .runTasks, metric: .count("task", "tasks"), empty: "No tasks", icon: "maintenance") { _ in
      // Only tasks that apply to this Mac; Quick Check runs its own short list, never memory.
      let flow: MaintenanceFlow = recommendedOnly ? .quickCheck : .module
      let context = MaintenanceContext.current()
      let offered = MaintenanceTask.allCases.filter { $0.isAvailable(in: flow, context) }
      let recommended = offered
      let purgeable = PurgeableSpace.estimate() ?? SystemStats.purgeableBytes()
      func item(_ t: MaintenanceTask) -> ScanItem {
        var sub = t.needsAdmin && SweepHelper.state(appBundle: Bundle.main.bundleURL) != .installed ? ["Needs your password once"] : []
        if t == .freePurgeable && purgeable > 0 { sub.insert("Up to \(ByteFormat.string(purgeable))", at: 0) }
        return ScanItem(url: URL(string: "sweep-task:\(t.rawValue)")!, size: t == .freePurgeable ? purgeable : 0,
                        category: sub.joined(separator: " · "), note: t.detail)
      }
      var g = [ScanGroup(title: "Recommended", symbol: "star", detail: "", items: recommended.map(item))]
      if !recommendedOnly {
        g.append(ScanGroup(title: "More Tasks", symbol: "ellipsis.circle", detail: "", items: offered.filter { !recommended.contains($0) }.map(item)))
      }
      // Sweep opens Maintenance Tasks with nothing ticked; its card's Run Tasks runs the recommended
      // ones (`Tile.runRecommended`). Quick Check's short list starts ticked.
      return (g, recommendedOnly ? Set(recommended.map { item($0).url }) : [], nil)
    }
  }

  static func loginItems() -> Tile {
    Tile("login", "Login Items", symbol: "power", blurb: "Apps that open when you log in.", action: .removeLoginItems,
         metric: .count("login item", "login items"), empty: "No login items listed") { loc in
      guard loc.home == FileManager.default.homeDirectoryForCurrentUser else { return ([], [], nil) }
      guard let entries = LoginItemList.read() else { return ([], [], "Sweep could not read your login items.") }
      let items = entries.map { ScanItem(url: $0.url, size: 0, category: "Login Items", note: $0.name) }
      return (group("Login Items", "power", "Opens at login.", items), [], nil)
    }
  }

  static func backgroundItems() -> Tile {
    Tile("background", "Background Items", symbol: "gearshape.2.fill", blurb: "Background agents and helpers registered on this Mac. Entries whose app is gone are preselected.",
         action: .removeBackgroundItems, metric: .count("item", "items"), empty: "No background items found") { loc in
      // Sweep lists launch agents (the user's and /Library's) and launch daemons in one list, named
      // by the program they start (it listed Sweep's own helper). Sweep leaves its own helper out.
      let all = LaunchItemScanner(locations: loc).scan().filter { !$0.label.hasPrefix("com.apple.") && $0.label != SweepHelper.label }
      let items = all.map { i in
        ScanItem(url: i.plist, size: FileSizer.size(of: i.plist), category: "Background Items",
                 note: i.programExists ? i.program : "Program missing: \(i.program)")
      }
      let broken = Set(zip(all, items).filter { !$0.0.programExists }.map(\.1.url))
      return (group("Background Items", "gearshape.2.fill", "", items), broken, nil)
    }
  }

  /// A background item's name: the app its program lives in ("Java Updater"),
  /// else the program's own name.
  nonisolated static func backgroundItemTitle(program: String) -> String {
    let path = program.hasPrefix("Program missing: ") ? String(program.dropFirst("Program missing: ".count)) : program
    let parts = path.split(separator: "/")
    if let app = parts.last(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
    return parts.last.map(String.init) ?? path
  }

  // MARK: Applications

  nonisolated static func appItems(_ apps: [AppRecord], category: String) -> [ScanItem] {
    apps.map { a in
      let version = a.version.isEmpty ? a.bundleID : "Version \(a.version)"
      let note = a.supportSize > 0 ? "\(version) · App \(ByteFormat.string(a.size)) + \(ByteFormat.string(a.supportSize)) of support files" : version
      return ScanItem(url: a.url, size: a.totalSize, category: category, accessed: a.lastUsed, note: note)
    }
  }

  /// Bundle ids LaunchServices and PlugInKit know about at a path that still exists.
  nonisolated static func isRegistered(_ id: String, extensions: Set<String>) -> Bool {
    if extensions.contains(id) { return true }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
    return FileManager.default.fileExists(atPath: url.path)
  }

  /// Ids of app extensions PlugInKit has registered (`pluginkit -mA`), read-only.
  nonisolated static func registeredExtensionIDs() -> Set<String> {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
    p.arguments = ["-mA"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
    return Set(lines.compactMap { l in
      let t = l.drop { $0 == " " || $0 == "+" || $0 == "-" || $0 == "!" || $0 == "=" || $0 == "?" || $0 == "\t" }
      return t.split(separator: "(").first.map { String($0).trimmingCharacters(in: .whitespaces) }
    })
  }

  static func uninstaller() -> Tile {
    Tile("uninstaller", "Uninstaller", symbol: "xmark.app.fill", blurb: "Remove apps together with the files they keep in your Library.",
         action: .uninstaller, metric: .count("app", "apps"), empty: "No apps") { loc in
      var t = Date()
      let inventory = AppInventory.scan(locations: loc, systemApps: AppInventory.systemAppsShown)
      ScanTimings.note(.applications, "uninstaller.inventory", Date().timeIntervalSince(t)); t = Date()
      let apps = LeftoverFinder(locations: loc).withSupport(inventory) { name, secs in
        if secs > 1 { ScanTimings.note(.applications, "support:\(name)", secs) }
      }
      ScanTimings.note(.applications, "uninstaller.support", Date().timeIntervalSince(t))
      return (group("All Applications", "square.grid.2x2", "Sizes include each app's files in your Library.", appItems(apps, category: "Applications")), [], nil)
    }
  }

  /// `vitalOnly`: Quick Check lists only updates the developer marks as critical.
  static func updates(network: Bool, vitalOnly: Bool = false) -> Tile {
    Tile("updates", "Updates", symbol: "arrow.down.app.fill", blurb: "App Store and developer-feed updates for your apps.",
         action: .openApps, metric: .count("update", "updates"), empty: "No important updates") { loc in
      guard network else { return ([], [], nil) }
      func fetch(_ url: URL) -> Data? {
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("Sweep", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var body: Data?
        URLSession.shared.dataTask(with: req) { d, _, _ in body = d; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 7)
        return body
      }
      var store: [ScanItem] = [], web: [ScanItem] = []
      let ignored = UpdaterRules.ignoredIDs()
      for app in AppInventory.scan(locations: loc) {
        ScanProgress.shared.set(app.name)
        if ignored.contains(app.bundleID) || UpdaterRules.skips(app) { continue }
        // Without a known version nothing can be compared (iPhone apps keep theirs inside a wrapper).
        if app.version.isEmpty || FileManager.default.fileExists(atPath: app.url.appending(path: "Wrapper").path) { continue }
        if AppMeta.isFromAppStore(app) {
          // Sweep asks the App Store through MasKit, which "is not supported on this macOS version":
          // on macOS 14 and later it lists no App Store updates (only some third-party apps appear, while
          // the App Store's own badge counts more). The App Store keeps offering those.
          if vitalOnly || ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 14 { continue }
          guard let u = AppStoreLookup.url(bundleID: app.bundleID), let d = fetch(u), let r = AppStoreLookup.parse(d),
                Version.isNewer(r.version, than: app.version) else { continue }
          store.append(ScanItem(url: app.url, size: r.size, category: "App Store", modified: r.date, note: "\(app.version) → \(r.version)", info: r.notes))
        } else {
          guard let feed = AppMeta.feedURL(app), feed.scheme == "https", let d = fetch(feed), let latest = AppcastParser.latest(d),
                latest.isNewer(thanVersion: app.version, build: Bundle(url: app.url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String),
                !vitalOnly || latest.critical else { continue }
          web.append(ScanItem(url: app.url, size: latest.size, category: "Other", modified: latest.date,
                              note: "\(app.version) → \(latest.version)", info: latest.notes))
        }
      }
      // Sweep ticks every update it lists ("2 Updates Selected"), so its card offers Update.
      return (group("Available Updates", "arrow.down.circle", "Updates are installed by the App Store or by the app.", store + web),
              Set((store + web).map(\.url)), nil)
    }
  }

  /// The "Legacy 32-bit Apps" card: apps that can no longer run on this Mac.
  static func unsupportedApps() -> Tile {
    Tile("unsupported", "Legacy 32-bit Apps", symbol: "exclamationmark.octagon.fill", blurb: "32-bit apps. This macOS version can't open them.",
         action: .uninstaller, metric: .count("app", "apps"), empty: "No 32-bit apps") { loc in
      let apps = LeftoverFinder(locations: loc).withSupport(AppInventory.scan(locations: loc).filter { AppInventory.is32BitOnly($0.url) })
      return (group("Unsupported Applications", "exclamationmark.octagon", "", appItems(apps, category: "Unsupported")), [], nil)
    }
  }

  static func unusedApps() -> Tile {
    Tile("unused", "Unused Apps", symbol: "moon.zzz.fill", blurb: "Apps you have not opened in six months.", action: .uninstaller,
         metric: .count("app", "apps"), empty: "No unused apps") { loc in
      let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
      let apps = LeftoverFinder(locations: loc).withSupport(AppInventory.unused(AppInventory.scan(locations: loc), running: running))
      return (group("Not Opened in 6 Months", "moon.zzz", "", appItems(apps, category: "Unused")), [], nil)
    }
  }

  static func leftovers() -> Tile {
    Tile("leftovers", "Leftovers", symbol: "puzzlepiece.fill", blurb: "Support files of apps that are no longer installed.", action: .trash, empty: "No leftovers") { loc in
      var finder = LeftoverFinder(locations: loc)
      let extensions = registeredExtensionIDs()
      finder.isRunningOrRegistered = { id in isRegistered(id, extensions: extensions) }
      // One group per removed app, holding everything it left anywhere.
      // A sandbox container with no Data folder (only macOS's own metadata file) never held
      // anything and counts as 0 KB; those are listed but not ticked; the rest count whole; and a
      // leftover is named after the app the container metadata records ("MacKeeper StopAd Second Ad Base").
      let apps = finder.leftoverApps(installed: AppInventory.scan(locations: loc)).map { app -> ScanGroup in
        let items = app.items.map { i -> ScanItem in
          guard i.url.deletingLastPathComponent().lastPathComponent == "Containers" else { return i }
          let held = FileManager.default.fileExists(atPath: i.url.appending(path: "Data").path)
          return ScanItem(url: i.url, size: held ? i.size : 0, category: i.category,
                          modified: i.modified, accessed: i.accessed, note: i.note, count: i.count, locked: i.locked, info: i.info)
        }
        let name = items.lazy.compactMap { Self.containerAppName($0.url) }.first ?? app.id
        return ScanGroup(title: name, symbol: "puzzlepiece", detail: "\(items.count) \(items.count == 1 ? "item" : "items")", items: items)
      }
      let ticked = Set(apps.flatMap(\.items).filter { $0.size > 0 }.map(\.url))
      return (apps, ticked, nil)
    }
  }

  /// The app a sandbox container belonged to, from the metadata macOS keeps in it
  /// (`MCMMetadataInfo` › … › `application_bundle`, the path of the app or extension).
  nonisolated static func containerAppName(_ container: URL) -> String? {
    let meta = container.appending(path: ".com.apple.containermanagerd.metadata.plist")
    guard let d = NSDictionary(contentsOf: meta) as? [String: Any] else { return nil }
    func find(_ v: Any, depth: Int) -> String? {
      guard depth < 6, let dict = v as? [String: Any] else { return nil }
      if let path = dict["application_bundle"] as? String { return path }
      for x in dict.values { if let p = find(x, depth: depth + 1) { return p } }
      return nil
    }
    guard let path = find(d, depth: 0) else { return nil }
    let name = (path as NSString).lastPathComponent
    return (name as NSString).deletingPathExtension.isEmpty ? nil : (name as NSString).deletingPathExtension
  }

  // MARK: Duplicates & Clutter

  nonisolated static func dupGroups(_ sets: [[ScanItem]], home: URL) -> Out {
    let sets = sets.map(DuplicateKeeper(home: home).order)
    let g = sets.map { s in ScanGroup(title: s[0].name, symbol: FileKind.of(s[0].url).symbol, detail: "\(s.count) copies, \(ByteFormat.string(s[0].size)) each", items: s) }
    return (g, Set(sets.flatMap { $0.dropFirst() }.map(\.url)), nil)
  }

  static func duplicates(_ settings: @escaping @Sendable () -> SweepSettings) -> Tile {
    Tile("duplicates", "Duplicates", symbol: "square.on.square.fill", blurb: "Byte-for-byte identical files and apps. One copy of each is kept, preferring the original name outside Downloads.", action: .trash, empty: "No duplicates") { loc in
      let photos = PhotoLibraryScanner.duplicates()
      let r = dupGroups(DuplicateFinder(minSize: settings().duplicateMinKB << 10).scan(roots: [settings().scope(loc)]) + photos.sets, home: loc.home)
      // Nothing is ticked: you choose which copies go (none starts selected).
      return (r.groups, [], photos.note)
    }
  }

  static func duplicateDownloads(ticked: Bool = true) -> Tile {
    Tile("dupDownloads", "Duplicate Downloads", symbol: "arrow.down.doc.fill", blurb: "Files you downloaded more than once.", action: .trash,
         metric: .count("duplicate download", "duplicate downloads"), empty: "No repeated downloads") { loc in
      let r = dupGroups(DuplicateFinder().scan(roots: [loc.home.appending(path: "Downloads")]), home: loc.home)
      return (r.groups.map { var g = $0; g.items = Array(g.items); return g }, ticked ? r.preselect : [], nil)
    }
  }

  static func downloads() -> Tile {
    Tile("downloads", "Downloads", symbol: "arrow.down.circle.fill", blurb: "Files you downloaded with Safari, Chrome or Slack that are still on your Mac.",
         action: .trash, empty: "No downloads to review") { loc in
      let safariRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.Safari" }
      let r = DownloadsScanner(home: loc.home).scan(safariRunning: safariRunning)
      return (r.groups, r.preselect, nil)
    }
  }

  static func unusedDiskImages() -> Tile {
    Tile("diskImages", "Old Disk Images", symbol: "opticaldiscdrive.fill", blurb: "Installer .dmg files you never deleted from your home folder or Applications.",
         action: .trash, empty: "No disk images") { loc in
      let items = DiskImageScanner(home: loc.home, applications: loc.applicationFolders.first ?? URL(fileURLWithPath: "/Applications")).scan()
      return (group("Disk Images", "opticaldiscdrive", "Installers and other disk images. Nothing is selected for you.", items), [], nil)
    }
  }

  /// The "Installation Files" card on the Applications results (group "Installers"): the same disk
  /// images Duplicates & Clutter lists, nothing ticked.
  static func installationFiles() -> Tile {
    relabel(unusedDiskImages(), "installers", "Installation Files")
  }

  /// The "macOS Updates Are Available" card: the updates Software Update already found. Its key opens
  /// System Settings, where they install; Sweep installs nothing itself.
  static func macOSUpdates() -> Tile {
    Tile("macosUpdate", "macOS Updates", symbol: "apple.logo", blurb: "macOS updates Software Update has found for this Mac.",
         action: .reveal, metric: .count("update", "updates"), empty: "macOS is current") { loc in
      guard loc.home == FileManager.default.homeDirectoryForCurrentUser else { return ([], [], nil) }
      let items = SystemUpdates.recommended().map { u in
        ScanItem(url: URL(string: "sweep-macos-update:" + (u.key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "update"))!,
                 size: 0, category: "macOS", note: u.label)
      }
      return (group("macOS Updates", "apple.logo", "", items), [], nil)
    }
  }

  /// The Local Snapshots tool (`TimeMachineSnapshotFlowCoordinator`): it thins the local snapshots
  /// (`tmutil thinlocalsnapshots`) rather than deleting them, and its card shows only when there are some.
  static func snapshots() -> Tile {
    Tile("snapshots", "Local Snapshots", symbol: "clock.arrow.circlepath", blurb: "Local snapshots Time Machine keeps on this disk. Thinning them frees space; your backup drive is not touched.",
         action: .runTasks, metric: .count("task", "tasks"), empty: "No local snapshots") { loc in
      let context = MaintenanceContext.current()
      guard loc.home == FileManager.default.homeDirectoryForCurrentUser, context.rootIsAPFS, context.hasTimeMachineSnapshots else { return ([], [], nil) }
      let t = MaintenanceTask.thinSnapshots
      let item = ScanItem(url: URL(string: "sweep-task:\(t.rawValue)")!, size: 0, category: "", note: t.detail)
      return (group("Local Snapshots", "clock.arrow.circlepath", "", [item]), [item.url], nil)
    }
  }

  static func similarImages(_ settings: @escaping @Sendable () -> SweepSettings) -> Tile {
    Tile("similar", "Similar Images", symbol: "photo.on.rectangle.angled", blurb: "Photos and screenshots that look nearly the same. Nothing is selected for you.",
         action: .trash, empty: "No similar images") { loc in
      // Files and the Photos library are compared together, so a picture saved from Photos into a folder pairs with
      // its library original. Its card then speaks only of the sets with a library
      // picture in them ("15 Similars Found Within Photos"); its full list keeps every set.
      // Folders first, then the library: a scan stopped part-way has folder sets and no Photos ones
      // ("21 Fresh Similar Images Found"); what was fingerprinted so far is kept for a Stop (`PartialResults`).
      let finder = SimilarImageFinder()
      let seen = CandidateBox()
      let originalNames = NameBox()
      let groups = { (sets: [[ScanItem]]) in sets.map { set in
        // Title by the day the pictures were made when they share one, like a camera roll; otherwise by the first
        // picture's file name, a library picture's original file's ("C8650E86-C628-435B-….heic").
        let days = Set(set.map { $0.modified.map { Calendar.current.startOfDay(for: $0) } })
        let name = originalNames.names[set[0].url] ?? set[0].name
        let title = days.count == 1 ? (days.first!.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? name) : name
        return ScanGroup(title: title, symbol: "photo", detail: "\(set.count) similar images", items: set)
      } }
      let token = PartialResults.shared.set("similar") { (groups(finder.sets(seen.all)), [], nil) }
      defer { PartialResults.shared.clear("similar", token) }
      // Fingerprints of unchanged pictures come from the last scan (the repeat scan decodes only new pictures).
      let prints = ImageHashCache(file: loc.home == FileManager.default.homeDirectoryForCurrentUser ? ImageHashCache.standard
                                    : loc.home.appending(path: "Library/Caches/local.sweep/image-prints.plist"))
      let files = finder.candidates(roots: [settings().scope(loc)], cache: prints, found: seen.append)
      let photos = PhotoLibraryScanner.similarCandidates(cache: prints)
      prints.save()
      // `defaults write local.sweep SimilarDebug -bool YES` writes each Photos set's members and distances to
      // ~/Library/Caches/local.sweep/similar-debug.txt.
      var lines: [String] = []
      let debug = UserDefaults.standard.bool(forKey: "SimilarDebug")
      let explain: ((String) -> Void)? = debug ? { lines.append($0) } : nil
      defer {
        if debug, let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appending(path: "local.sweep") {
          try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          try? lines.joined(separator: "\n").write(to: dir.appending(path: "similar-debug.txt"), atomically: true, encoding: .utf8)
        }
      }
      // Sweep compares library originals as files, so the same 100 KB floor applies to them (its sets
      // never held the library's 16 KB and 34 KB pictures).
      let library = photos.candidates.filter { $0.size >= finder.minSize }
      originalNames.names = Dictionary(library.compactMap { c in c.file.map { (c.url, $0.lastPathComponent) } }, uniquingKeysWith: { a, _ in a })
      // Sweep does set a folder file beside its library original ("Apr 14, 2026": 1716.png
      // with the library's copy). Six of its seven sets are Sweep's; it leaves out nine July Live Photo pairs that
      // nothing readable tells apart from the Jul 28 pair it keeps, and adds an Aug 17 pair.
      return (groups(finder.sets(files + library, explain: explain)), [], photos.note)
    }
  }

  /// Library pictures' original file names by item URL, filled once the library has been read.
  final class NameBox: @unchecked Sendable { var names: [URL: String] = [:] }

  static func largeOld(_ settings: @escaping @Sendable () -> SweepSettings) -> Tile {
    Tile("largeOld", "Large Files", symbol: "doc.on.doc.fill", blurb: "Files over \(settings().largeFileMB) MB, with when you last opened them.", action: .trash, empty: "No large or old files") { loc in
      let s = settings()
      let items = LargeOldFinder(minSize: s.largeFileMB << 20).scan(root: s.scope(loc))
      let g = FileKind.allCases.compactMap { k -> ScanGroup? in
        let i = items.filter { $0.category == k.rawValue }
        return i.isEmpty ? nil : ScanGroup(title: k.rawValue, symbol: k.symbol, detail: "", items: i)
      }
      return (g, [], nil)
    }
  }
}

/// The malware walk in progress, shared with the scan loop: Stop and Start Over cancel it (it can run for
/// minutes in the background), and its file count shows on the Protection card
/// ("224.0K files scanned").
final class MalwareRun: @unchecked Sendable {
  static let shared = MalwareRun()
  private let lock = NSLock()
  private var started = 0, cancelledThrough = 0
  private var files: [Int: Int] = [:]

  /// Starts a run and returns its number.
  func begin() -> Int { lock.withLock { started += 1; return started } }
  func isCancelled(_ run: Int) -> Bool { lock.withLock { run <= cancelledThrough } }
  /// Cancels every run started so far.
  func cancelAll() { lock.withLock { cancelledThrough = started } }
  func finish(_ run: Int, files n: Int) { lock.withLock { files = [run: n] } }
  /// Files the last finished run looked at.
  var lastFiles: Int? { lock.withLock { files.values.first } }
}
