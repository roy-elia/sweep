import AppKit
import SweepCore
import SwiftUI

/// Applications review: Uninstaller and Updater on the left, filters or updates in the middle, and the apps
/// (with their support files) or the chosen update's details on the right. Leftovers open their own review.
struct AppsReviewView: View {
  let flow: ModuleFlow
  let tile: Tile
  let uninstaller: UninstallerModel
  var scheme: ColorScheme = .light

  enum Section: String, CaseIterable, Identifiable {
    case uninstaller = "Uninstaller", updater = "Updater", leftovers = "Leftovers"
    var id: String { rawValue }
    var symbol: String {
      switch self {
      case .uninstaller: "xmark.app"
      case .updater: "arrow.down.app"
      case .leftovers: "puzzlepiece"
      }
    }
  }

  enum Filter: Hashable {
    case all, unused, unsupported, suspicious, selected, appStore, otherStore, store(String), vendor(String), audioPlugins
  }

  enum Sort: String, CaseIterable { case name = "Name", size = "Size", date = "Last Opened" }

  @State private var section: Section = .uninstaller
  @State private var filter: Filter = .all
  @State private var search = ""
  @State private var sort: Sort = .name
  /// Apps whose bundle is checked (the "Binaries" row).
  @State private var pickedApps: Set<URL> = []
  /// Support files checked, across all apps.
  @State private var pickedFiles: Set<URL> = []
  @State private var expandedApps: Set<URL> = []
  @State private var expandedCats: Set<String> = []
  /// Support files per app, filled in off the main thread.
  @State private var files: [URL: [ScanItem]] = [:]
  @State private var signatures: [URL: SignatureStatus] = [:]
  @State private var plugins: [AudioPlugin]?
  @State private var confirmUninstall = false
  @State private var terminator = AppTerminator()
  @State private var working = false
  @State private var updateID: URL?
  /// Ignore List keys, read when the panel opens and after an app is ignored here.
  @State private var ignoredKeys: Set<String> = []
  /// Audio plug-ins ticked in the Audio Plugins filter, removed on their own (no app goes with them).
  @State private var pickedPlugins: Set<URL> = []
  @State private var confirmPlugins = false

  static func handles(_ t: Tile) -> Bool { ["uninstaller", "unused", "updates", "unsupported"].contains(t.id) }

  var body: some View {
    VStack(spacing: 0) {
      header
      HStack(spacing: 0) {
        if flow.managerShowsSections {
          sections.frame(width: 190)
          Divider()
        }
        middle.frame(width: 250)
        Divider()
        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      footer
    }
    .sweepManagerChrome(module: flow.module)
    .onAppear {
      ignoredKeys = Set(flow.ignore.entries().map(\.key))
      focus()
      // Sweep opens the Updater from its card sorted by "Last Opened".
      if tile.id == "updates" && !flow.managerShowsSections { sort = .date }
      if uninstaller.apps.isEmpty && !uninstaller.loading { uninstaller.load() }
    }
    .onChange(of: tile.id) { focus() }
    .onChange(of: uninstaller.focusApp) { focusTrashed() }
    .onChange(of: uninstaller.apps.count) { focusTrashed() }
    .task(id: uninstaller.apps.map(\.id)) { await loadDetails() }
    .task { await loadPlugins() }
    .confirmationDialog(confirmTitle, isPresented: $confirmUninstall, titleVisibility: .visible) {
      Button("Uninstall", role: .destructive) {
        terminator.gate(selectedApps.map(\.bundleID).filter { $0 != Bundle.main.bundleIdentifier }) { Task { await uninstall() } }
      }
      Button("Cancel", role: .cancel) {}
    } message: { Text(confirmMessage) }
    .confirmationDialog(pluginConfirmTitle, isPresented: $confirmPlugins, titleVisibility: .visible) {
      Button("Remove", role: .destructive) { Task { await removePlugins() } }
      Button("Cancel", role: .cancel) {}
    } message: { Text("The checked plug-ins move to the Trash (\(ByteFormat.string(pluginBytes))). Quit your audio apps first; ones in /Library ask for your password.") }
    .sheet(isPresented: Binding(get: { terminator.isPresented }, set: { if !$0 { terminator.ignoreAndContinue() } })) {
      AppTerminatorSheet(terminator: terminator)
    }
  }

  func focus() {
    switch tile.id {
    case "updates": section = .updater
    case "unused": section = .uninstaller; filter = .unused
    case "unsupported": section = .uninstaller; filter = .unsupported
    default: section = .uninstaller; filter = .all
    }
    focusTrashed()
  }

  /// Opened on one app (the trashed-app alert, Finder's "Remove with Sweep"): that app shown expanded and
  /// ticked; for an app already in the Trash, or a protected one, only its files.
  func focusTrashed() {
    guard let u = uninstaller.focusApp, let a = uninstaller.apps.first(where: { $0.url == u }) else { return }
    uninstaller.focusApp = nil
    section = .uninstaller; filter = .all; search = ""
    ensureFiles(a)
    if !a.isInTrash && !a.isProtected { pickedApps.insert(a.url) }
    pickedFiles.formUnion(defaultFiles(a).map(\.url))
    expandedApps.insert(a.url)
  }

  // MARK: Tiles

  func tile(_ id: String) -> Tile? { flow.tiles.first { $0.id == id } }
  var updatesTile: Tile? { tile("updates") }
  var unusedURLs: Set<URL> { Set(tile("unused")?.items.map(\.url) ?? []) }
  var unsupportedURLs: Set<URL> { Set(tile("unsupported")?.items.map(\.url) ?? []) }

  // MARK: Header and footer

  var header: some View {
    ManagerHeader(title: "Applications Manager", back: { flow.managerTile = nil }) {
      ManagerSearchField(text: $search)
        .accessibilityLabel("Search by name or bundle id")
      ManagerSortMenu(selection: $sort, title: { $0.rawValue })
        .accessibilityIdentifier("manager.sort")
    }
  }

  @ViewBuilder var footer: some View {
    ManagerFooter(summary: selectionText) {
      if section == .uninstaller, let m = uninstaller.message {
        Text(m).font(.callout).foregroundStyle(ManagerColor.secondary).lineLimit(2).frame(maxWidth: 260, alignment: .leading)
        if !uninstaller.lastMoved.isEmpty { Button("Undo") { undo() }.managerSecondary().accessibilityIdentifier("manager.undo") }
      }
    } trailing: {
      if section == .updater {
        Button("Update") { update() }
          .managerPrimary()
          .disabled(chosenUpdates.isEmpty)
          .accessibilityIdentifier("manager.act")
      } else {
        Button("Uninstall") { if filter == .audioPlugins { confirmPlugins = true } else { confirmUninstall = true } }
          .managerPrimary()
          .disabled((filter == .audioPlugins ? pickedPlugins.isEmpty : selectedApps.isEmpty) || working)
          .accessibilityIdentifier("manager.act")
      }
    }
  }

  var selectionText: String {
    if section == .updater {
      let n = chosenUpdates.count
      return n == 0 ? "No updates chosen" : "\(n) \(n == 1 ? "update" : "updates") selected"
    }
    if filter == .audioPlugins {
      let n = pickedPlugins.count
      return "\(n == 0 ? "No" : "\(n)") \(n == 1 ? "plugin" : "plugins") selected | \(ByteFormat.string(pluginBytes))"
    }
    let n = selectedApps.count
    // "No Applications Selected | 0 KB".
    return "\(n == 0 ? "No" : "\(n)") \(n == 1 ? "application" : "applications") selected | \(ByteFormat.string(selectedBytes))"
  }

  // MARK: Left column

  var sections: some View {
    let pick: (Section) -> Void = { s in
      if s == .leftovers { if let t = tile("leftovers") { flow.managerTile = t } } else { section = s }
    }
    let shown = Section.allCases.filter { $0 != .leftovers || tile("leftovers") != nil }
    return ScrollView {
      VStack(spacing: 2) {
        ForEach(shown) { s in
          Text(s.rawValue).font(.system(size: 13, weight: s == section ? .semibold : .medium)).lineLimit(1)
            .foregroundStyle(s == section ? ManagerColor.ink : ManagerColor.secondary)
            .managerSelectableRow(s == section) { pick(s) }
            .accessibilityIdentifier("manager.section.\(s)")
        }
      }
      .padding(10)
    }
    .managerArrowKeys(shown, current: section, select: pick)
  }

  // MARK: Middle column

  @ViewBuilder var middle: some View {
    switch section {
    case .uninstaller, .leftovers: filters
    case .updater: updateList
    }
  }

  var filters: some View {
    let apps = uninstaller.apps
    let stores = AppStores.all.filter { s in apps.contains { $0.store == s } }
    let order: [Filter] = [.all, .unused] + (unsupportedURLs.isEmpty ? [] : [.unsupported]) + [.suspicious, .selected, .appStore] + stores.map { .store($0) } + [.otherStore] + vendorCounts.map { .vendor($0.name) } + [.audioPlugins]
    return ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        ManagerIntro(title: "Uninstaller", text: "Uninstall apps together with the files they leave behind.")
          .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
        filterRow(.all, "All Applications", "square.grid.2x2", apps.count)
        filterRow(.unused, "Unused", "moon.zzz", apps.filter { unusedURLs.contains($0.url) }.count)
        if !unsupportedURLs.isEmpty { filterRow(.unsupported, "32-bit", "exclamationmark.octagon", unsupportedURLs.count) }
        filterRow(.suspicious, "Suspicious", "exclamationmark.shield", suspiciousCount)
        filterRow(.selected, "Selected", "checkmark.circle", selectedApps.count)
        filterHeading("Stores")
        filterRow(.appStore, "App Store", "bag", apps.filter(isStore).count)
        ForEach(stores, id: \.self) { s in filterRow(.store(s), s, Self.storeSymbol(s), apps.filter { $0.store == s }.count) }
        filterRow(.otherStore, "Other", "globe", apps.filter { !isStore($0) && $0.store == nil }.count)
        filterHeading("Vendors")
        ForEach(vendorCounts, id: \.name) { v in filterRow(.vendor(v.name), v.name, "building.2", v.count) }
        filterHeading("Plugins")
        filterRow(.audioPlugins, "Audio Plugins", "waveform", plugins?.count)
      }
      .padding(10)
    }
    .managerArrowKeys(order, current: filter) { filter = $0 }
  }

  func filterHeading(_ text: String) -> some View {
    Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(ManagerColor.ink)
      .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
      .accessibilityAddTraits(.isHeader)
  }

  func filterRow(_ f: Filter, _ title: String, _ symbol: String, _ count: Int?) -> some View {
    let on = filter == f
    return HStack {
      Text(title).font(.system(size: 13, weight: on ? .medium : .regular)).lineLimit(1)
        .foregroundStyle(on ? ManagerColor.ink : ManagerColor.secondary)
      Spacer()
      if let count { Text("\(count)").font(.system(size: 13)).foregroundStyle(ManagerColor.secondary).monospacedDigit() }
      else { ProgressView().controlSize(.mini) }
    }
    .padding(.horizontal, 2).padding(.vertical, 1)
    .background { if on { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.accentWash).padding(.horizontal, -2) } }
    .managerSelectableRow(false) { filter = f }
    .accessibilityAddTraits(on ? .isSelected : [])
    .accessibilityLabel(title)
    .accessibilityIdentifier("manager.filter.\(title)")
  }

  var suspiciousCount: Int? {
    guard signatures.count >= uninstaller.apps.count else { return nil }
    return uninstaller.apps.filter(isSuspicious).count
  }

  /// Unsigned apps, and apps whose name or id matches known adware. A broken seal alone (an app that edited
  /// its own resources, an iPhone app's wrapper) is common in legitimate apps and is not counted.
  func isSuspicious(_ a: AppRecord) -> Bool {
    if signatures[a.url] == .unsigned { return true }
    let text = (a.name + " " + a.bundleID).lowercased()
    return ThreatScanner.adwareMarkers.contains { $0 != "mackeeper" && text.contains($0) }
  }
  func isStore(_ a: AppRecord) -> Bool { AppMeta.isFromAppStore(a) }

  static func storeSymbol(_ s: String) -> String {
    switch s {
    case AppStores.steam, AppStores.blizzard: "gamecontroller"
    case AppStores.toolbox: "hammer"
    default: "square.stack.3d.up"
    }
  }

  var vendorCounts: [(name: String, count: Int)] {
    let g = Dictionary(grouping: uninstaller.apps, by: { Self.vendorName($0.bundleID) })
    return g.map { ($0.key, $0.value.count) }.filter { $0.1 > 0 }.sorted { a, b in
      if (a.0 == "Other") != (b.0 == "Other") { return b.0 == "Other" }
      return a.0.localizedCaseInsensitiveCompare(b.0) == .orderedAscending
    }
  }

  /// Publishers of software suites. Single-app developers go under "Other", so the list stays short.
  static let vendors: [String: String] = [
    "com.adobe": "Adobe", "com.apple": "Apple", "com.google": "Google", "com.microsoft": "Microsoft", "com.jetbrains": "JetBrains",
    "com.macpaw": "MacPaw", "org.mozilla": "Mozilla", "com.autodesk": "Autodesk", "com.corel": "Corel", "com.oracle": "Oracle",
    "com.native-instruments": "Native Instruments", "com.ableton": "Ableton", "com.omnigroup": "The Omni Group", "com.readdle": "Readdle",
  ]

  /// "com.adobe.Photoshop" → "Adobe"; vendors not in the table go under "Other".
  static func vendorName(_ bundleID: String) -> String {
    let key = bundleID.lowercased().split(separator: ".").prefix(2).joined(separator: ".")
    return vendors[key] ?? "Other"
  }

  // MARK: Right column (apps)

  @ViewBuilder var detail: some View {
    switch section {
    case .uninstaller, .leftovers:
      if filter == .audioPlugins { pluginList }
      else if uninstaller.loading && uninstaller.apps.isEmpty { ProgressView("Finding apps…").frame(maxWidth: .infinity, maxHeight: .infinity) }
      else if shownApps.isEmpty { empty(search.isEmpty ? "No apps here." : "No apps match your search.") }
      else { appList }
    case .updater:
      if let u = focusedUpdate { updateDetail(u) } else { empty(updatesTile?.note ?? "Your apps are up to date.") }
    }
  }

  func empty(_ text: String) -> some View {
    Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  var shownApps: [AppRecord] {
    let q = search.trimmingCharacters(in: .whitespaces)
    var apps = uninstaller.apps.filter { a in
      if flow.ignore.isIgnored(a.url, keys: ignoredKeys) { return false }
      return switch filter {
      case .all, .audioPlugins: true
      case .unused: unusedURLs.contains(a.url)
      case .unsupported: unsupportedURLs.contains(a.url)
      case .suspicious: isSuspicious(a)
      case .selected: isSelected(a)
      case .appStore: isStore(a)
      case .otherStore: !isStore(a) && a.store == nil
      case .store(let s): a.store == s
      case .vendor(let v): Self.vendorName(a.bundleID) == v
      }
    }
    if !q.isEmpty { apps = apps.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.bundleID.localizedCaseInsensitiveContains(q) } }
    switch sort {
    case .name: return apps
    case .size: return apps.sorted { totalSize($0) > totalSize($1) }
    case .date: return apps.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
    }
  }

  var appList: some View {
    List {
      ForEach(shownApps) { a in
        appRow(a)
        if expandedApps.contains(a.url) {
          binariesRow(a)
          ForEach(categories(a), id: \.title) { c in
            categoryRow(a, c)
            if expandedCats.contains(a.url.path + "|" + c.title) {
              ForEach(c.items) { i in fileRow(i) }
            }
          }
        }
      }
    }
    .listStyle(.inset)
  }

  func appRow(_ a: AppRecord) -> some View {
    HStack(spacing: 10) {
      CheckBox(state: appState(a)) { toggleApp(a) }
        .accessibilityLabel("Select \(a.name)").accessibilityIdentifier("manager.check.\(a.bundleID)")
      // Applications Manager: 32 pt icon, `semibold14` name, then the Item Notes sparkle, the
      // last-opened date and the size in their own columns, on a 72 pt pitch with no rules.
      FileIcon(url: a.url, size: 32).padding(.horizontal, 8)
      Text(a.name).typeStyle(.semibold14).lineLimit(1)
      Spacer()
      SmartTipMark(subject: InsightSubject(name: a.name, url: a.url, size: totalSize(a), context: "Applications"))
        .padding(.trailing, 18)
      Text(a.lastUsed.map { $0.formatted(.dateTime.month(.abbreviated).day().year()) } ?? "Never opened")
        .typeStyle(.semibold12).foregroundStyle(ManagerColor.secondary).frame(width: 96, alignment: .leading)
      SizeText(bytes: totalSize(a)).typeStyle(.semibold12).frame(width: 64, alignment: .trailing)
      expandButton(expandedApps.contains(a.url), a.name) {
        if expandedApps.contains(a.url) { expandedApps.remove(a.url) } else { ensureFiles(a); expandedApps.insert(a.url) }
      }
      .accessibilityIdentifier("manager.expand.\(a.bundleID)")
    }
    .frame(minHeight: 72)
    .contentShape(Rectangle())
    .contextMenu { Button("Ignore") { ignoreApp(a) } }
    .listRowSeparator(.hidden)
  }

  func expandButton(_ open: Bool, _ name: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { ChevronMark(expanded: open) }
    .buttonStyle(.plain).foregroundStyle(.tint).frame(width: 24)
    .accessibilityLabel(open ? "Hide \(name) files" : "Show \(name) files")
  }

  func binariesRow(_ a: AppRecord) -> some View {
    HStack(spacing: 10) {
      CheckBox(state: pickedApps.contains(a.url) ? .on : .off) {
        if pickedApps.contains(a.url) { pickedApps.remove(a.url) } else { pickedApps.insert(a.url) }
      }
      .disabled(a.isProtected || a.isInTrash)
      .accessibilityLabel("Remove \(a.name) itself")
      Image(systemName: "app").font(.system(size: 16)).foregroundStyle(.tint).frame(width: 24)
      VStack(alignment: .leading, spacing: 1) {
        Text("Binaries")
        if a.isInTrash {
          Text("Already in the Trash; only the files it left behind remain.").listCaption()
        } else if a.isProtected {
          Text("macOS protects this app, so it stays. Its related files can still be removed to reset it.")
            .listCaption().fixedSize(horizontal: false, vertical: true)
        } else if !pickedApps.contains(a.url) && hasPickedFiles(a) {
          Text("The app itself stays; deleting the ticked files resets it.").listCaption()
        }
      }
      Spacer()
      SizeText(bytes: a.size)
      Color.clear.frame(width: 20)
    }
    .padding(.leading, 28).padding(.vertical, 2)
  }

  struct Category { let title: String; let symbol: String; let items: [ScanItem] }

  static let categoryNames: [String: (String, String)] = [
    "Application Support": ("Supporting Files", "folder"), "Caches": ("Caches", "archivebox"), "Preferences": ("Preferences", "gearshape"),
    "Containers": ("Containers", "shippingbox"), "Group Containers": ("Group Containers", "shippingbox.fill"),
    "Saved Application State": ("Saved State", "rectangle.stack"), "Logs": ("Logs", "doc.text"), "HTTPStorages": ("Web Data", "network"),
    "WebKit": ("Web Data", "network"), "Cookies": ("Cookies", "network"), "Application Scripts": ("Scripts", "applescript"),
    "LaunchAgents": ("Launch Agents", "bolt.horizontal"), "LaunchDaemons": ("Launch Daemons", "bolt.horizontal.fill"),
    "Crash Reports": ("Crash Reports", "exclamationmark.triangle"), "Temporary Files": ("Temporary Files", "clock"),
    "Receipts": ("Installer Receipts", "shippingbox.and.arrow.backward"), "Library": ("Library Files", "folder.fill"),
    "PDF Services": ("PDF Services", "doc.richtext"), "Help": ("Help", "questionmark.circle"),
    "Plugins": ("Plugins", "puzzlepiece.extension"), "Privileged Helpers": ("Privileged Helpers", "lock.shield"),
    "User Data": ("User Data", "doc.on.doc"), "Installers": ("Installers", "shippingbox.circle"),
  ]

  func categories(_ a: AppRecord) -> [Category] {
    let g = Dictionary(grouping: files[a.url] ?? [], by: { Self.categoryNames[$0.category]?.0 ?? $0.category })
    return g.map { k, v in
      Category(title: k, symbol: Self.categoryNames.values.first { $0.0 == k }?.1 ?? "doc", items: v.sorted { $0.size > $1.size })
    }
    .sorted { $0.items.reduce(0) { $0 + $1.size } > $1.items.reduce(0) { $0 + $1.size } }
  }

  func categoryRow(_ a: AppRecord, _ c: Category) -> some View {
    let n = c.items.filter { pickedFiles.contains($0.url) }.count
    let key = a.url.path + "|" + c.title
    return HStack(spacing: 10) {
      CheckBox(state: n == 0 ? .off : n == c.items.count ? .on : .mixed) {
        if n == c.items.count { pickedFiles.subtract(c.items.map(\.url)) } else { pickedFiles.formUnion(c.items.map(\.url)) }
      }
      .accessibilityLabel("\(c.title) of \(a.name)")
      Image(systemName: c.symbol).font(.system(size: 16)).foregroundStyle(.tint).frame(width: 24)
      VStack(alignment: .leading, spacing: 1) {
        Text(c.title)
        if c.title == "User Data" { Text("Your own files made with this app. Not ticked with the app.").listCaption() }
        if c.title == "Installers" { Text("Downloaded installers of this app. Not ticked with the app.").listCaption() }
      }
      Text("\(c.items.count)").listCaption().monospacedDigit()
      Spacer()
      SizeText(bytes: c.items.reduce(0) { $0 + $1.size })
      expandButton(expandedCats.contains(key), c.title) {
        if expandedCats.contains(key) { expandedCats.remove(key) } else { expandedCats.insert(key) }
      }
    }
    .padding(.leading, 28).padding(.vertical, 2)
  }

  func fileRow(_ i: ScanItem) -> some View {
    HStack(spacing: 10) {
      CheckBox(state: pickedFiles.contains(i.url) ? .on : .off) {
        if pickedFiles.contains(i.url) { pickedFiles.remove(i.url) } else { pickedFiles.insert(i.url) }
      }
      .accessibilityLabel("Select \(i.name)")
      FileIcon(url: i.url, size: 18)
      Text(i.name).lineLimit(1).truncationMode(.middle).help(i.url.path(percentEncoded: false).abbreviatingHome)
      Spacer()
      SizeText(bytes: i.size)
      Button { NSWorkspace.shared.activateFileViewerSelecting([i.url]) } label: { Image(systemName: "magnifyingglass") }
        .buttonStyle(.plain).foregroundStyle(.secondary).frame(width: 20)
        .help("Show in Finder").accessibilityLabel("Show \(i.name) in Finder")
    }
    .padding(.leading, 62).padding(.vertical, 1)
  }

  // MARK: Selection

  func appFiles(_ a: AppRecord) -> [ScanItem] { files[a.url] ?? [] }
  func hasPickedFiles(_ a: AppRecord) -> Bool { appFiles(a).contains { pickedFiles.contains($0.url) } }
  func isSelected(_ a: AppRecord) -> Bool { pickedApps.contains(a.url) || hasPickedFiles(a) }
  var selectedApps: [AppRecord] { uninstaller.apps.filter(isSelected) }

  /// The app's files ticked with it: everything but its documents and downloaded installers, which are
  /// listed for the person to tick themselves.
  func defaultFiles(_ a: AppRecord) -> [ScanItem] { appFiles(a).filter { !LeftoverFinder.optInCategories.contains($0.category) } }

  func appState(_ a: AppRecord) -> CheckBox.State {
    let fs = defaultFiles(a)
    let n = fs.filter { pickedFiles.contains($0.url) }.count
    // A protected macOS app's bundle never goes, so its files alone decide the tick.
    let bin = a.isProtected || a.isInTrash ? hasPickedFiles(a) : pickedApps.contains(a.url)
    if bin && n == fs.count { return .on }
    if !bin && !hasPickedFiles(a) { return .off }
    return .mixed
  }

  func toggleApp(_ a: AppRecord) {
    ensureFiles(a)
    if appState(a) == .on { pickedApps.remove(a.url); pickedFiles.subtract(appFiles(a).map(\.url)) }
    else { if !a.isProtected && !a.isInTrash { pickedApps.insert(a.url) }; pickedFiles.formUnion(defaultFiles(a).map(\.url)) }
  }

  /// Finds an app's support files now when the background pass has not reached it yet.
  func ensureFiles(_ a: AppRecord) {
    if files[a.url] == nil { files[a.url] = LeftoverFinder(locations: uninstaller.locations).leftovers(for: a) }
  }

  func totalSize(_ a: AppRecord) -> Int64 {
    if files[a.url] != nil { return a.size + defaultFiles(a).reduce(0) { $0 + $1.size } }
    if let i = tile("uninstaller")?.items.first(where: { $0.url == a.url }) { return i.size }
    return a.totalSize
  }

  var selectedBytes: Int64 {
    selectedApps.reduce(0) { sum, a in
      sum + (pickedApps.contains(a.url) ? a.size : 0) + appFiles(a).filter { pickedFiles.contains($0.url) }.reduce(0) { $0 + $1.size }
    }
  }

  // MARK: Background work

  func loadDetails() async {
    let apps = uninstaller.apps.filter { files[$0.url] == nil || signatures[$0.url] == nil }
    guard !apps.isEmpty else { return }
    let loc = uninstaller.locations
    let sigs = await Task.detached(priority: .utility) {
      Dictionary(uniqueKeysWithValues: apps.map { ($0.url, SignatureStatus.of(path: $0.url.path)) })
    }.value
    if Task.isCancelled { return }
    signatures.merge(sigs) { a, _ in a }
    let found = await Task.detached(priority: .utility) {
      let finder = LeftoverFinder(locations: loc)
      return Dictionary(uniqueKeysWithValues: apps.map { ($0.url, finder.leftovers(for: $0)) })
    }.value
    if Task.isCancelled { return }
    files.merge(found) { a, _ in a }
  }

  func loadPlugins() async {
    guard plugins == nil else { return }
    let loc = uninstaller.locations
    plugins = await Task.detached(priority: .utility) { AudioPlugins.find(library: loc.library, systemLibrary: loc.systemLibrary) }.value
  }

  var pluginBytes: Int64 { (plugins ?? []).filter { pickedPlugins.contains($0.url) }.reduce(0) { $0 + $1.size } }
  var pluginConfirmTitle: String { "Remove \(pickedPlugins.count) audio \(pickedPlugins.count == 1 ? "plugin" : "plugins")?" }

  func removePlugins() async {
    let urls = (plugins ?? []).map(\.url).filter(pickedPlugins.contains)
    guard !urls.isEmpty else { return }
    working = true
    let r = await uninstaller.removeFiles(urls)
    working = false
    let gone = Set(r.moved.map(\.original))
    pickedPlugins.subtract(gone)
    plugins?.removeAll { gone.contains($0.url) }
  }

  @ViewBuilder var pluginList: some View {
    let q = search.trimmingCharacters(in: .whitespaces)
    let list = (plugins ?? []).filter { q.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(q) }
    let sorted = sort == .size ? list.sorted { $0.size > $1.size } : list
    if plugins == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    else if sorted.isEmpty { empty("No audio plugins found.") }
    else {
      List {
        ForEach(sorted) { p in
          let removable = SafetyPolicy.canTrash(p.url, home: uninstaller.locations.home)
          HStack(spacing: 10) {
            CheckBox(state: pickedPlugins.contains(p.url) ? .on : .off) {
              if pickedPlugins.contains(p.url) { pickedPlugins.remove(p.url) } else { pickedPlugins.insert(p.url) }
            }
            .disabled(!removable)
            .accessibilityLabel("Select \(p.url.deletingPathExtension().lastPathComponent)")
            FileIcon(url: p.url, size: 24)
            VStack(alignment: .leading, spacing: 1) {
              Text(p.url.deletingPathExtension().lastPathComponent).lineLimit(1)
              Text("\(p.kind) · \(p.url.deletingLastPathComponent().path(percentEncoded: false).abbreviatingHome)")
                .listCaption().lineLimit(1).truncationMode(.middle)
              if !removable { Text("Protected plugin, skipped.").listCaption() }
            }
            Spacer()
            SizeText(bytes: p.size)
            Button { NSWorkspace.shared.activateFileViewerSelecting([p.url]) } label: { Image(systemName: "magnifyingglass") }
              .buttonStyle(.plain).foregroundStyle(.secondary)
              .help("Show in Finder").accessibilityLabel("Show \(p.url.lastPathComponent) in Finder")
          }
          .padding(.vertical, 3)
        }
      }
      .listStyle(.inset)
    }
  }

  // MARK: Uninstall

  var confirmTitle: String {
    let n = selectedApps.count
    return "Uninstall \(n) \(n == 1 ? "app" : "apps")?"
  }

  /// Sweep's own bundle is among the checked apps.
  var removesSelf: Bool { pickedApps.contains { $0.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL } }

  var confirmMessage: String {
    let kept = selectedApps.filter { !pickedApps.contains($0.url) }
    let inTrash = kept.filter(\.isInTrash).count, resets = kept.count - inTrash
    var s = "Checked apps and files move to the Trash (\(ByteFormat.string(selectedBytes))). Apps that are running are listed first so you can quit them."
    if removesSelf { s += " Sweep itself is checked: it will remove its files and quit." }
    if resets > 0 { s += " \(resets) \(resets == 1 ? "app stays installed and only loses" : "apps stay installed and only lose") the checked files." }
    if inTrash > 0 { s += " \(inTrash) \(inTrash == 1 ? "app is" : "apps are") already in the Trash: only the files left behind are removed." }
    return s
  }

  func uninstall() async {
    // Apps left running at the quit step (Ignore) are not touched.
    let batch = selectedApps.filter { !terminator.skipped.contains($0.bundleID) }.map { a in
      UninstallerModel.Removal(app: a, keepApp: !pickedApps.contains(a.url), files: appFiles(a).filter { pickedFiles.contains($0.url) }.map(\.url))
    }
    guard !batch.isEmpty else { return }
    working = true
    let r = await uninstaller.remove(batch)
    // Sweep removes itself last and quits (`ApplicationBundleSelfRemover`).
    if r.moved.contains(where: { $0.original.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL }) { NSApp.terminate(nil); return }
    working = false
    let gone = Set(r.moved.map(\.original))
    pickedApps.subtract(gone)
    pickedFiles.subtract(gone)
    for (k, v) in files { files[k] = v.filter { !gone.contains($0.url) } }
    for id in ["uninstaller", "unused", "unsupported"] {
      guard let t = tile(id) else { continue }
      t.groups = t.groups.map { var g = $0; g.items.removeAll { gone.contains($0.url) }; return g }.filter { !$0.items.isEmpty }
      t.selected.subtract(gone)
    }
  }

  func undo() {
    uninstaller.undo()
    files = [:]
    plugins = nil
    Task { await loadPlugins() }
    for id in ["uninstaller", "unused", "unsupported"] {
      guard let t = tile(id) else { continue }
      let s = t.scanner, loc = uninstaller.locations
      Task { flow.deliver(t, await Task.detached { s(loc) }.value) }
    }
  }

  // MARK: Updater

  var updates: [ScanItem] {
    let q = search.trimmingCharacters(in: .whitespaces)
    let items = (updatesTile?.items ?? []).filter { q.isEmpty || Self.appName($0).localizedCaseInsensitiveContains(q) }
    switch sort {
    case .name: return items.sorted { Self.appName($0).localizedCaseInsensitiveCompare(Self.appName($1)) == .orderedAscending }
    case .size: return items.sorted { $0.size > $1.size }
    // "Last Opened": when each app was last used, most recent first (NordVPN, Tuple).
    case .date:
      // Spotlight's launch date only: a scan reads every bundle, so the access-date fallback would put the apps
      // just looked at first (Tuple, never opened, before NordVPN).
      func opened(_ u: URL) -> Date {
        guard let item = MDItemCreateWithURL(nil, u as CFURL) else { return .distantPast }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date ?? .distantPast
      }
      let used = Dictionary(items.map { ($0.url, opened($0.url)) }, uniquingKeysWith: { a, _ in a })
      return items.sorted { used[$0.url]! > used[$1.url]! }
    }
  }

  var focusedUpdate: ScanItem? { updates.first { $0.url == updateID } ?? updates.first }
  var chosenUpdates: [ScanItem] { (updatesTile?.items ?? []).filter { updatesTile?.selected.contains($0.url) == true } }

  static func appName(_ i: ScanItem) -> String { i.url.deletingPathExtension().lastPathComponent }
  static func versions(_ i: ScanItem) -> (old: String, new: String) {
    let parts = (i.note ?? "").components(separatedBy: " → ")
    return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
  }

  var updateList: some View {
    ScrollView {
     LazyVStack(alignment: .leading, spacing: 2) {
      ManagerIntro(title: "Updater", text: "Keep your apps up to date with the latest versions and fixes.")
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
      if updates.isEmpty {
        Text(updatesTile?.note ?? "No updates found.").font(.callout).foregroundStyle(ManagerColor.secondary).padding(.horizontal, 10)
      }
      ForEach(updates) { u in
        HStack(spacing: 8) {
          if let t = updatesTile {
            CheckBox(state: t.selected.contains(u.url) ? .on : .off) {
              if t.selected.contains(u.url) { t.selected.remove(u.url) } else { t.selected.insert(u.url) }
            }
            .accessibilityLabel("Select \(Self.appName(u))").accessibilityIdentifier("manager.check.\(Self.appName(u))")
          }
          FileIcon(url: u.url, size: 28)
          VStack(alignment: .leading, spacing: 1) {
            Text(Self.appName(u)).font(.system(size: 13, weight: .medium)).lineLimit(1)
            // Sweep lists the installed version ("NordVPN / Version 10.14.1"); the new one is in the detail pane.
            Text("Version \(Self.versions(u).old)").font(.system(size: 11)).foregroundStyle(ManagerColor.secondary)
          }
          Spacer(minLength: 0)
        }
        .managerSelectableRow(u.url == focusedUpdate?.url) { updateID = u.url }
        .accessibilityIdentifier("manager.update.\(Self.appName(u))")
        .contextMenu { Button("Ignore this update") { ignoreUpdate(u) } }
      }
     }
     .padding(10)
    }
    .managerArrowKeys(updates.map(\.url), current: focusedUpdate?.url) { updateID = $0 }
  }

  /// Hides the app from the Uninstaller (Settings > Ignore List > Uninstaller restores it).
  func ignoreApp(_ a: AppRecord) {
    pickedApps.remove(a.url); pickedFiles.subtract(appFiles(a).map(\.url)); expandedApps.remove(a.url)
    flow.ignoreItems(tile("uninstaller") ?? tile, [a.url])
    ignoredKeys = Set(flow.ignore.entries().map(\.key))
  }

  /// Stops offering this app's updates (kept in UserDefaults) and drops it from the list now.
  func ignoreUpdate(_ u: ScanItem) {
    if let id = Bundle(url: u.url)?.bundleIdentifier { UpdaterRules.ignore(id) }
    guard let t = updatesTile else { return }
    t.groups = t.groups.map { var g = $0; g.items.removeAll { $0.url == u.url }; return g }.filter { !$0.items.isEmpty }
    t.selected.remove(u.url)
  }

  func updateDetail(_ u: ScanItem) -> some View {
    let v = Self.versions(u)
    return VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        FileIcon(url: u.url, size: 56)
        Text(Self.appName(u)).font(.largeTitle.weight(.semibold)).lineLimit(1)
      }
      Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
        fact("Source", u.category)
        fact("Version", "\(v.old) › \(v.new)")
        fact("Release Date", u.modified.map { $0.formatted(.dateTime.month(.abbreviated).day().year()) } ?? "Unknown")
        fact("Update Size", u.size > 0 ? ByteFormat.string(u.size) : "Unknown")
      }
      Text("What's New").font(.system(size: 15, weight: .semibold))
      ScrollView {
        Text(u.info.flatMap { $0.isEmpty ? nil : $0 } ?? "The developer did not publish release notes for this version.")
          .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityIdentifier("manager.notes")
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  func fact(_ k: String, _ v: String) -> some View {
    GridRow {
      Text(k).foregroundStyle(.secondary)
      Text(v)
    }
  }

  /// App Store updates open the store's Updates page; others open the app so its own updater runs.
  func update() {
    let chosen = chosenUpdates
    guard !chosen.isEmpty else { return }
    if chosen.contains(where: { $0.category == "App Store" }), let store = URL(string: "macappstore://showUpdatesPage") {
      NSWorkspace.shared.open(store)
    }
    for u in chosen where u.category != "App Store" { NSWorkspace.shared.open(u.url) }
    flow.managerTile = nil
  }
}

extension UninstallerModel {
  /// One app to uninstall (or reset, when `keepApp`) with the support files chosen for it.
  struct Removal: Sendable {
    let app: AppRecord
    let keepApp: Bool
    let files: [URL]
  }

  /// Moves files that belong to no listed app (audio plug-ins) to the Trash, root-owned ones through the helper.
  func removeFiles(_ urls: [URL]) async -> Trasher.Result {
    let home = locations.home
    let holder = AppRecord(url: urls[0], name: "", bundleID: "", version: "", size: 0, lastUsed: nil)
    let r = await Task.detached { UninstallRunner.run([.init(app: holder, removeApp: false, files: urls)], home: home) }.value
    lastMoved = r.moved
    message = r.failed.isEmpty ? "Removed \(r.moved.count) \(r.moved.count == 1 ? "item" : "items"), freed \(ByteFormat.string(r.freed))."
      : "\(r.failed.count) item(s) could not be moved: \(r.failed[0].1)."
    return r
  }

  /// Moves the apps (unless kept) and their chosen files to the Trash in one batch. Running apps are
  /// offered for quitting beforehand by `AppTerminator`; one left running on purpose is not quit here.
  func remove(_ batch: [Removal]) async -> Trasher.Result {
    let home = locations.home
    let jobs = batch.map { UninstallRunner.Job(app: $0.app, removeApp: !$0.keepApp, files: $0.files) }
    let r = await Task.detached { UninstallRunner.run(jobs, home: home) }.value
    lastMoved = r.moved
    let gone = Set(r.moved.map(\.original))
    let removed = batch.filter { gone.contains($0.app.url) }.count
    let reset = batch.filter { $0.keepApp && !$0.app.isInTrash && $0.files.contains(where: gone.contains) }.count
    apps.removeAll { gone.contains($0.url) }
    // A trashed app whose files went is done with.
    let cleared = Set(batch.filter { $0.app.isInTrash && $0.files.contains(where: gone.contains) }.map(\.app.url))
    trashed.removeAll { cleared.contains($0.url) }
    apps.removeAll { cleared.contains($0.url) }
    if let c = current, gone.contains(c.url) { current = nil; leftovers = [] }
    var parts: [String] = []
    if removed > 0 { parts.append("Removed \(removed) \(removed == 1 ? "app" : "apps")") }
    if reset > 0 { parts.append("\(parts.isEmpty ? "Reset" : "reset") \(reset) \(reset == 1 ? "app" : "apps")") }
    if !cleared.isEmpty {
      let n = cleared.count
      parts.append("\(parts.isEmpty ? "Removed" : "removed") what \(n) \(n == 1 ? "trashed app" : "trashed apps") left behind")
    }
    let done = parts.isEmpty ? "Nothing was moved" : parts.joined(separator: ", ") + ", freed \(ByteFormat.string(r.freed))"
    message = r.failed.isEmpty ? done + "."
      : "\(done). \(r.failed.count) item(s) could not be moved: \(r.failed[0].1). Apps in /Applications may need Finder."
    return r
  }
}
