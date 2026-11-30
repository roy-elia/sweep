import AppKit
import SweepCore
import SwiftUI

/// Groups scan items by the app or tool that owns them. Pure and deterministic: owners are sorted by total size
/// (largest first), ties by name; items inside an owner by size, ties by name.
enum OwnerGrouping {
  typealias Owner = (owner: String, bundleID: String?, items: [ScanItem])

  static let ownerFolders = ["Caches", "Logs", "Application Support", "HTTPStorages"]

  /// `byNote`: the owner is the item's note (a tool name, e.g. AI App Leftovers's "Claude Code"), when it has one.
  static func groups(_ items: [ScanItem], appName: (String) -> String?, byNote: Bool = false) -> [Owner] {
    var order: [String] = []
    var byOwner: [String: (bundleID: String?, items: [ScanItem])] = [:]
    for item in items {
      let (name, id) = byNote && !(item.note ?? "").isEmpty ? (item.note!, nil) : owner(of: item, appName: appName)
      if byOwner[name] == nil { order.append(name); byOwner[name] = (id, []) }
      byOwner[name]!.items.append(item)
      if byOwner[name]!.bundleID == nil { byOwner[name]!.bundleID = id }
    }
    let result: [Owner] = order.map { name in
      let entry = byOwner[name]!
      return (name, entry.bundleID, entry.items.sorted(by: itemOrder))
    }
    return result.sorted { a, b in
      let sa = total(a.items), sb = total(b.items)
      if sa != sb { return sa > sb }
      return nameOrder(a.owner, b.owner)
    }
  }

  static func total(_ items: [ScanItem]) -> Int64 { items.reduce(0) { $0 + $1.size } }

  static func nameOrder(_ a: String, _ b: String) -> Bool {
    let c = a.compare(b, options: [.caseInsensitive, .numeric])
    return c == .orderedSame ? a < b : c == .orderedAscending
  }

  static func itemOrder(_ a: ScanItem, _ b: ScanItem) -> Bool {
    if a.size != b.size { return a.size > b.size }
    if a.name != b.name { return nameOrder(a.name, b.name) }
    return a.url.absoluteString < b.url.absoluteString
  }

  /// The owner name and, when it is an installed app, its bundle id.
  static func owner(of item: ScanItem, appName: (String) -> String?) -> (String, String?) {
    let parts = item.url.pathComponents
    // 1. App sandbox containers.
    for folder in ["Group Containers", "Containers"] {
      if let i = parts.firstIndex(of: folder), i + 1 < parts.count {
        let id = parts[i + 1]
        for candidate in candidates(id) {
          if let name = appName(candidate) { return (appTitle(name), candidate) }
        }
        return (id, nil)
      }
    }
    // 2. Per-app folders in the Library.
    if let i = parts.firstIndex(where: { ownerFolders.contains($0) }), i + 1 < parts.count {
      let first = parts[i + 1]
      if first.contains("."), let name = appName(first) { return (appTitle(name), first) }
      return (first, nil)
    }
    // 3. The item itself.
    let own = item.name.isEmpty ? item.url.absoluteString : item.name
    return (own, nil)
  }

  static func appTitle(_ name: String) -> String { name.hasSuffix(".app") ? name : name + ".app" }

  /// Bundle ids to try for a container folder name: as is, then without a "group." prefix or a team id prefix.
  static func candidates(_ id: String) -> [String] {
    var out = [id]
    var rest = id
    if rest.hasPrefix("group.") { rest.removeFirst("group.".count); out.append(rest) }
    let comps = rest.split(separator: ".", maxSplits: 1).map(String.init)
    if comps.count == 2, comps[0].count == 10, comps[0].allSatisfy({ $0.isUppercase || $0.isNumber }) {
      out.append(comps[1])
      if comps[1].hasPrefix("group.") { out.append(String(comps[1].dropFirst("group.".count))) }
    }
    return out
  }
}

/// Installed app names by bundle id, cached for the session.
@MainActor enum InstalledApps {
  private static var cache: [String: String?] = [:]
  static func name(_ bundleID: String) -> String? {
    if let hit = cache[bundleID] { return hit }
    let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { $0.deletingPathExtension().lastPathComponent }
    cache[bundleID] = name
    return name
  }
}

/// General review panel: the module's tiles on the left; for file tiles their groups in the middle and the items by
/// owner on the right; for task and list tiles (Performance) one flat list on the right.
struct ModuleReviewView: View {
  let flow: ModuleFlow
  let tile: Tile
  var scheme: ColorScheme = .light

  enum Sort: String, CaseIterable { case size = "Size", name = "Name" }

  @State private var sectionID: String?
  @State private var groupID: String?
  @State private var expanded: Set<String> = []
  @State private var search = ""
  // Cleanup sorts by size, Performance and Protection by name.
  @State private var sort: Sort
  @State private var infoFor: URL?

  static let clutterIDs: Set<String> = ["duplicates", "similar", "largeOld", "downloads", "dupDownloads"]
  static let appIDs: Set<String> = ["uninstaller", "unused", "updates"]
  static let flatIDs: Set<String> = ["maintenance", "careTasks", "login", "background", "snapshots"]

  static func handles(_ t: Tile) -> Bool {
    !(ProtectionManagerView.handles(t) || clutterIDs.contains(t.id) || appIDs.contains(t.id))
  }

  static func isFlat(_ t: Tile) -> Bool {
    flatIDs.contains(t.id) || [.runTasks, .removeLoginItems, .deleteSnapshots].contains(t.action)
  }

  init(flow: ModuleFlow, tile: Tile, scheme: ColorScheme) {
    self.flow = flow
    self.tile = tile
    self.scheme = scheme
    _sort = State(initialValue: flow.module == .performance || flow.module == .protection ? .name : .size)
  }

  var sectionTiles: [Tile] {
    let ts = flow.tiles.filter(Self.handles)
    return ts.contains { $0 === tile } ? ts : [tile] + ts
  }
  var current: Tile { sectionTiles.first { $0.id == sectionID } ?? tile }
  var currentGroup: ScanGroup? {
    groups(of: current).first { $0.id == groupID && !isBlank($0) } ?? groups(of: current).first { !isBlank($0) }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      // From a card, that one category shows; from "Show All Tasks" / "Review All" its categories
      // stand in a column on the left (live Performance Manager).
      HStack(spacing: 0) {
        if showsSections {
          ManagerCategoryList(rows: navTiles.map { ($0.id, Self.categoryTitle($0)) }, current: current.id, pick: pickSection)
            .frame(width: ManagerCategoryList<String>.width)
          ManagerColor.separator.frame(width: 1)
        }
        if Self.isFlat(current) {
          flatList.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          middle.frame(width: showsSections ? 300 : ManagerMetrics.leftColumn)
          ManagerColor.separator.frame(width: 1)
          detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      footer
    }
    .sweepManagerChrome(module: flow.module)
    .onAppear(perform: focus)
    .onChange(of: tile.id) { focus() }
  }

  func focus() {
    sectionID = tile.id
    groupID = nil
  }

  // MARK: Header and footer

  var header: some View {
    ManagerHeader(title: "\(flow.module.title) Manager", back: { flow.closeManager() }) {
      ManagerSearchField(text: $search)
      ManagerSortMenu(selection: $sort).accessibilityIdentifier("manager.sort")
    }
  }

  var actionTiles: [Tile] { footerTiles.filter { !$0.selected.isEmpty } }

  /// The tools the footer counts and acts on: every section in Review All, only the open tool when the
  /// manager came from one card (it counts what is on screen).
  var footerTiles: [Tile] { flow.managerShowsSections ? sectionTiles : [current] }

  var selectionText: String {
    let n = footerTiles.reduce(0) { $0 + $1.selectedItems.count }
    let bytes = footerTiles.reduce(Int64(0)) { $0 + $1.selectedBytes }
    // Footers: "No Items Selected", "5 Tasks Selected" for maintenance.
    let noun = current.action == .runTasks ? (n == 1 ? "task" : "tasks") : (n == 1 ? "item" : "items")
    if n == 0 {
      // Cleanup Manager with nothing ticked: "No Items Selected | 0 KB".
      if current.action != .runTasks, case .bytes = current.metric { return "Nothing selected | \(ByteFormat.string(0))" }
      return "No \(current.action == .runTasks ? "tasks" : "items") selected"
    }
    let count = "\(n) \(noun) selected"
    return bytes > 0 && current.action != .runTasks ? "\(count) | \(ByteFormat.string(bytes))" : count
  }

  var footer: some View {
    ManagerFooter(summary: selectionText) {
      // Footer keys: "Clean Up", "Remove", "Revoke", "Run", "Uninstall", "Update".
      Button(current.action == .runTasks ? "Run" : current.actionTitle) { act() }
        .managerPrimary()
        .disabled(actionTiles.isEmpty)
        .accessibilityIdentifier("manager.act")
    }
  }

  func act() {
    let work = actionTiles
    guard !work.isEmpty else { return }
    flow.managerTile = nil
    flow.perform(work)
  }

  // MARK: Sections

  var showsSections: Bool { flow.managerShowsSections && navTiles.count > 1 }

  func pickSection(_ id: String) {
    if sectionTiles.contains(where: { $0.id == id }) { sectionID = id; groupID = nil }
    else if let t = flow.tiles.first(where: { $0.id == id }) { flow.managerTile = t }
  }

  /// The category names and descriptions.
  static func categoryTitle(_ t: Tile) -> String {
    switch t.id {
    case "maintenance", "careTasks": "Maintenance Tasks"
    case "login": "Login Items"
    case "background": "Background Items"
    default: t.title
    }
  }

  static func categoryText(_ t: Tile) -> String? { SweepCopy.categoryText(t.id) }

  /// The module's other review sections (Uninstaller, Updater) are listed too and open their own panel.
  var navTiles: [Tile] {
    flow.tiles.filter { t in sectionTiles.contains { $0 === t } || (AppsReviewView.handles(t) && t.id != "unused") }
  }

  var sections: some View {
    let pick: (String) -> Void = { id in
      if sectionTiles.contains(where: { $0.id == id }) { sectionID = id; groupID = nil }
      else if let t = flow.tiles.first(where: { $0.id == id }) { flow.managerTile = t }
    }
    return ScrollView {
      VStack(spacing: 2) {
        ForEach(navTiles) { t in
          let on = t.id == current.id
          HStack(spacing: 8) {
            TileIcon(tile: t, size: 18) { Image(systemName: t.symbol).foregroundStyle(.tint) }
            Text(t.title).font(.system(size: 13, weight: on ? .semibold : .medium)).lineLimit(1)
              .foregroundStyle(on ? ManagerColor.ink : ManagerColor.secondary)
          }
          .managerSelectableRow(on) { pick(t.id) }
          .accessibilityIdentifier("manager.section.\(t.id)")
        }
      }
      .padding(10)
    }
    .managerArrowKeys(navTiles.map(\.id), current: current.id, select: pick)
  }

  // MARK: Middle column (groups)

  func isBlank(_ g: ScanGroup) -> Bool { g.size == 0 && g.items.isEmpty }

  /// System Junk's card Review lists only what the scan recommends (User Cache
  /// Files 10.4 GB there, 11 GB in See All Junk) and leaves out groups with nothing recommended.
  func groups(of t: Tile) -> [ScanGroup] {
    guard !flow.managerShowsSections, t.id == "systemJunk" else { return t.groups }
    // A group of nothing but 0 KB (an empty iOS backup folder) is not there either.
    return t.groups.map { var g = $0; g.items = g.items.filter { t.recommended.contains($0.url) }; return g }.filter { !$0.items.isEmpty && $0.size > 0 }
  }

  func amount(_ t: Tile, _ g: ScanGroup) -> String {
    switch t.metric {
    case .bytes: ByteFormat.string(g.size)
    case .count(let one, let many): "\(g.items.count) \(g.items.count == 1 ? one : many)"
    case .records(let one, let many): "\(RecordFormat.short(g.records)) \(g.records == 1 ? one : many)"
    }
  }

  var middle: some View {
    let t = current
    let chosen = currentGroup?.id
    // Live Cleanup Manager: the category's title and description, then its groups as 64 pt rows on a 68 pt pitch,
    // 12 pt in, a 38 pt icon 13 pt in, the name `semibold14` over its 12 pt grey amount; no badge.
    return ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        ManagerColumnIntro(title: t.title, text: SweepCopy.description(t.title, fallback: t.blurb))
        if let note = t.note { Text(note).font(.caption).foregroundStyle(.orange).padding(.horizontal, 26).padding(.top, 6) }
        VStack(spacing: 4) {
          ForEach(groups(of: t)) { g in
            let blank = isBlank(g)
            HStack(spacing: 16) {
              PackArt(key: "group.\(g.title)", size: 38) {
                Image(systemName: g.symbol).font(.system(size: 24)).frame(width: 38, height: 38)
                  .foregroundStyle(blank ? AnyShapeStyle(ManagerColor.checkOff) : AnyShapeStyle(.tint))
              }
              .opacity(blank ? 0.45 : 1)
              VStack(alignment: .leading, spacing: 2) {
                Text(g.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                  .foregroundStyle(blank ? ManagerColor.secondary : ManagerColor.ink)
                Text(amount(t, g)).font(.system(size: 12, weight: .medium)).foregroundStyle(ManagerColor.secondary).monospacedDigit()
              }
              Spacer(minLength: 4)
            }
            .padding(.leading, 13).frame(height: 64)
            .background(g.id == chosen ? ManagerColor.wash : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { if !blank { groupID = g.id } }
            .accessibilityAddTraits(g.id == chosen ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("manager.group.\(g.title)")
          }
        }
        .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 12)
      }
    }
    .managerArrowKeys(groups(of: t).filter { !isBlank($0) }.map(\.id), current: chosen) { groupID = $0 }
  }

  // MARK: Right column (owners)

  func empty(_ text: String, symbol: String = "checkmark.circle") -> some View {
    VStack(spacing: 10) {
      Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(.secondary).accessibilityHidden(true)
      Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
    .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("manager.empty")
  }

  func emptyText(_ t: Tile) -> String {
    if t.state == .idle { return "Not scanned yet." }
    if t.state == .scanning { return "Still looking…" }
    return "Nothing to clean here."
  }

  /// All / None, and "Smartly" where the scan recommended
  /// something: it puts back the scan's own ticks for these items.
  func selectMenu(_ value: String = "All", smart: (() -> Void)? = nil, _ select: @escaping (Bool) -> Void) -> some View {
    ManagerSelectMenu(value: value) {
      if let smart { Button("Smartly") { smart() } }
      Button("All") { select(true) }
      Button("None") { select(false) }
    }
    .accessibilityIdentifier("manager.select")
  }

  /// Re-applies the scan's recommendation to `urls` of `t`; nil when it recommended nothing there.
  func smartSelect(_ t: Tile, _ urls: [URL]) -> (() -> Void)? {
    guard urls.contains(where: t.recommended.contains) else { return nil }
    return {
      t.selected.subtract(urls)
      t.selected.formUnion(urls.filter(t.recommended.contains))
    }
  }

  func open(_ items: [ScanItem]) -> [URL] { items.filter { $0.locked == nil }.map(\.url) }

  func toggle(_ t: Tile, _ urls: [URL]) {
    if !urls.isEmpty && urls.allSatisfy(t.selected.contains) { t.selected.subtract(urls) } else { t.selected.formUnion(urls) }
  }

  func state(_ t: Tile, _ urls: [URL]) -> CheckBox.State {
    let n = urls.filter(t.selected.contains).count
    return n == 0 ? .off : n == urls.count ? .on : .mixed
  }

  func owners(_ g: ScanGroup) -> [OwnerGrouping.Owner] {
    let all = OwnerGrouping.groups(g.items, appName: InstalledApps.name, byNote: current.id == "aiClutter" || JunkScanner.groupedByNote.contains(g.title))
    let q = search.trimmingCharacters(in: .whitespaces)
    var shown: [OwnerGrouping.Owner] = all.compactMap { o in
      if q.isEmpty || o.owner.localizedCaseInsensitiveContains(q) { return o }
      let hits = o.items.filter { $0.name.localizedCaseInsensitiveContains(q) }
      return hits.isEmpty ? nil : (o.owner, o.bundleID, hits)
    }
    if sort == .name {
      shown = shown.map { ($0.owner, $0.bundleID, $0.items.sorted { OwnerGrouping.nameOrder($0.name, $1.name) }) }
        .sorted { OwnerGrouping.nameOrder($0.owner, $1.owner) }
    }
    return shown
  }

  @ViewBuilder var detail: some View {
    let t = current
    if let g = currentGroup {
      // Live Cleanup Manager: the group's title and description 27 pt in, "Select: None" 24 pt under them, then
      // 72 pt owner rows from 6 pt under that.
      VStack(alignment: .leading, spacing: 0) {
        ManagerColumnIntro(title: g.title, text: SweepCopy.description(g.title, fallback: g.detail), width: 480)
          .padding(.leading, 1)
        selectMenu(state(t, open(g.items)).selectWord, smart: smartSelect(t, open(g.items))) { all in
          let urls = open(g.items)
          if all { t.selected.formUnion(urls) } else { t.selected.subtract(urls) }
        }
        .frame(height: 32).padding(.leading, 25).padding(.top, 24).padding(.bottom, 6)
        let list = owners(g)
        if list.isEmpty {
          empty(search.isEmpty ? "Nothing to clean here." : "No matches.", symbol: search.isEmpty ? "checkmark.circle" : "magnifyingglass")
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(list, id: \.owner) { o in
                ownerRow(t, g, o)
                if expanded.contains(key(t, g, o.owner)) {
                  ForEach(o.items) { i in childRow(t, i, showCategory: t.id == "aiClutter") }
                }
              }
            }
            .padding(.leading, 29).padding(.trailing, 25).padding(.bottom, 12)
          }
        }
      }
    } else {
      empty(emptyText(t), symbol: t.state == .idle ? "magnifyingglass" : "checkmark.circle")
    }
  }

  func key(_ t: Tile, _ g: ScanGroup, _ owner: String) -> String { t.id + "|" + g.id + "|" + owner }

  func ownerRow(_ t: Tile, _ g: ScanGroup, _ o: OwnerGrouping.Owner) -> some View {
    let urls = open(o.items)
    let k = key(t, g, o.owner)
    let isOpen = expanded.contains(k)
    // Live: the checkbox, the 40 pt icon 21 pt after it, the name 18 pt after that; the sparkle 26 pt before the
    // size, the size 38 pt before the 20 pt chevron.
    return HStack(spacing: 0) {
      if urls.isEmpty {
        Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 16).help(o.items.first?.locked ?? "")
          .accessibilityLabel("\(o.owner) cannot be removed")
      } else {
        CheckBox(state: state(t, urls)) { toggle(t, urls) }
          .accessibilityLabel(o.owner)
          .accessibilityIdentifier("manager.check.\(o.owner)")
      }
      Group {
        if let id = o.bundleID { AppIcon(bundleID: id) } else if let first = o.items.first { FileIcon(url: first.url, size: 38) }
      }
      .frame(width: 40, height: 40).padding(.leading, 21).padding(.trailing, 18).accessibilityHidden(true)
      // `semibold14` (14 pt Medium).
      Text(o.owner).typeStyle(.semibold14).lineLimit(1).truncationMode(.middle).help(o.owner).layoutPriority(1)
      Spacer()
      // The Item Notes sparkle (`smart-tip`, 24 pt) on every row.
      if let first = o.items.first {
        SmartTipMark(subject: InsightSubject(name: o.owner, url: first.url, size: OwnerGrouping.total(o.items), context: g.title))
          .padding(.trailing, 26)
      }
      // `semibold12` (12 pt Medium, 0.3 tracking).
      SizeText(bytes: OwnerGrouping.total(o.items)).typeStyle(.semibold12).fixedSize().padding(.trailing, 38)
      Button { if isOpen { expanded.remove(k) } else { expanded.insert(k) } } label: {
        ChevronMark(expanded: isOpen)
      }
      .buttonStyle(.plain).foregroundStyle(.tint).frame(width: 20)
      .accessibilityLabel(isOpen ? "Hide files of \(o.owner)" : "Show files of \(o.owner)")
      .accessibilityIdentifier("manager.expand.\(o.owner)")
    }
    .frame(height: 72)
    .accessibilityIdentifier("manager.owner.\(o.owner)")
  }

  func childRow(_ t: Tile, _ i: ScanItem, showCategory: Bool) -> some View {
    HStack(spacing: 10) {
      if i.locked == nil {
        CheckBox(state: t.selected.contains(i.url) ? .on : .off) { toggle(t, [i.url]) }
          .accessibilityLabel(i.name)
      } else {
        Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 16).help(i.locked ?? "")
          .accessibilityLabel("\(i.name) cannot be removed")
      }
      FileIcon(url: i.url, size: 20)
      Text(i.name).lineLimit(1).truncationMode(.middle).help(i.url.path(percentEncoded: false))
      if showCategory, !i.category.isEmpty {
        Text(i.category).listCaption().lineLimit(1).layoutPriority(-1)
      }
      Spacer()
      SizeText(bytes: i.size).font(.callout)
      Color.clear.frame(width: 20)
    }
    .padding(.leading, 30).padding(.vertical, 1)
  }

  // MARK: Flat list (Performance)

  func task(_ i: ScanItem) -> MaintenanceTask? { Self.task(i) }

  static func task(_ i: ScanItem) -> MaintenanceTask? {
    guard i.url.scheme == "sweep-task" else { return nil }
    let raw = String(i.url.absoluteString.dropFirst("sweep-task:".count))
    return MaintenanceTask(rawValue: raw) ?? MaintenanceTask(rawValue: i.url.lastPathComponent)
  }

  func title(_ i: ScanItem) -> String {
    if let t = task(i) { return t.title }
    if i.url.scheme == "sweep-snap" { return i.note ?? String(i.url.absoluteString.dropFirst("sweep-snap:".count)) }
    if i.category == "Login Items", let n = i.note { return n }
    if i.category == "Background Items", let n = i.note { return Catalog.backgroundItemTitle(program: n) }
    if i.category == AIClutterScanner.modelKind { return LocalModels.title(i.url) }
    // Each language's rows are named by app ("Claude.app").
    if i.category == "Language Files", let app = i.info { return app }
    return i.name.isEmpty ? (i.note ?? i.url.absoluteString) : i.name
  }

  func subtitle(_ i: ScanItem) -> String? {
    if task(i) != nil { return i.category.isEmpty ? i.note : i.category }
    if i.url.scheme == "sweep-snap" { return String(i.url.absoluteString.dropFirst("sweep-snap:".count)) }
    if i.category == "Login Items" { return i.url.path(percentEncoded: false).abbreviatingHome }
    return i.note
  }

  /// The .app a login or background item belongs to, when one can be found.
  func appURL(_ i: ScanItem) -> URL? { Self.appURL(i) }

  /// The app a login or background item belongs to, when it is on disk.
  static func appURL(_ i: ScanItem) -> URL? {
    let paths = [i.url.isFileURL ? i.url.path(percentEncoded: false) : nil, i.note].compactMap { $0 }
    for p in paths {
      let clean = p.hasPrefix("Program missing: ") ? String(p.dropFirst("Program missing: ".count)) : p
      if let r = clean.range(of: ".app", options: .caseInsensitive) {
        let app = String(clean[..<r.upperBound])
        if FileManager.default.fileExists(atPath: app) { return URL(fileURLWithPath: app) }
      }
    }
    return nil
  }

  func flatItems(_ g: ScanGroup) -> [ScanItem] {
    let q = search.trimmingCharacters(in: .whitespaces)
    let items = q.isEmpty ? g.items : g.items.filter { title($0).localizedCaseInsensitiveContains(q) || ($0.note ?? "").localizedCaseInsensitiveContains(q) }
    switch sort {
    case .name: return items.sorted { OwnerGrouping.nameOrder(title($0), title($1)) }
    case .size:
      return items.enumerated().sorted { a, b in a.element.size != b.element.size ? a.element.size > b.element.size : a.offset < b.offset }.map(\.element)
    }
  }

  var flatList: some View {
    let t = current
    let groups = groups(of: t).map { ($0, flatItems($0)) }.filter { !$0.1.isEmpty }
    // The card's own wording from its Review key; the category's from the categories column.
    let text = showsSections ? (Self.categoryText(t) ?? t.blurb) : (t.id == "maintenance" ? SweepCopy.maintenanceIntro : (Self.categoryText(t) ?? t.blurb))
    return VStack(alignment: .leading, spacing: 0) {
      // Live Performance Manager: title and description as in every column, then 72 pt rows from 23 pt under it.
      ManagerColumnIntro(title: Self.categoryTitle(t), text: text, width: 540)
      if let note = t.note { Text(note).font(.caption).foregroundStyle(.orange).padding(.horizontal, 26).padding(.top, 6) }
      if t.id != "maintenance" && t.id != "careTasks" {
        selectMenu(state(t, open(t.items)).selectWord, smart: smartSelect(t, open(t.items))) { all in
          let urls = open(t.items)
          if all { t.selected.formUnion(urls) } else { t.selected.subtract(urls) }
        }
        .padding(.horizontal, 26).padding(.top, 14)
      }
      if groups.isEmpty {
        if t.items.isEmpty { empty(t.state == .ready ? t.emptyText + "." : emptyText(t)) } else { empty("No matches.", symbol: "magnifyingglass") }
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.0.id) { g, items in
              if groups.count > 1 {
                Text(g.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(ManagerColor.secondary)
                  .padding(.leading, 28).padding(.top, 12).padding(.bottom, 4)
              }
              ForEach(items) { i in flatRow(t, i) }
            }
          }
          .padding(.top, 26)
        }
      }
    }
  }

  func flatRow(_ t: Tile, _ i: ScanItem) -> some View {
    let name = title(i)
    // Live: the checkbox 28 pt in, the 40 pt art 21 pt after it, the name 17 pt after that, "i" 22 pt from the edge.
    return HStack(spacing: 0) {
      if i.locked == nil {
        CheckBox(state: t.selected.contains(i.url) ? .on : .off) { toggle(t, [i.url]) }
          .accessibilityLabel(name)
          .accessibilityIdentifier("manager.check.\(name)")
      } else {
        Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 16).help(i.locked ?? "")
          .accessibilityLabel("\(name) cannot be changed")
      }
      Group {
        if let task = task(i) {
          PackArt(key: "task.\(task.rawValue)", size: 40) { Image(systemName: task.symbol).font(.system(size: 24)).foregroundStyle(.tint) }
        } else if i.url.scheme == "sweep-snap" {
          Image(systemName: "clock.arrow.circlepath").font(.system(size: 18)).foregroundStyle(.tint)
        } else if let app = appURL(i) {
          FileIcon(url: app, size: 36)
        } else {
          FileIcon(url: i.url, size: 36)
        }
      }
      // Performance Manager rows: 40 pt art or 36 pt app icon, a `semibold14` name, a caption only
      // for a size ("Up to 2.2 GB"), the Item Notes sparkle or the "i" key on the right, 72 pt pitch.
      .frame(width: 40, height: 40).padding(.leading, 19).padding(.trailing, 17).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).typeStyle(.semibold14).lineLimit(1).truncationMode(.middle)
          .help(subtitle(i) ?? "")
        if let s = subtitle(i), s.hasPrefix("Up to") {
          Text(s).font(.system(size: 12, weight: .semibold)).foregroundStyle(ManagerColor.secondary).lineLimit(1)
        }
      }
      Spacer()
      if task(i) == nil, i.url.scheme != "sweep-snap" {
        SmartTipMark(subject: InsightSubject(name: name, url: appURL(i) ?? i.url, size: i.size, context: t.title)).padding(.trailing, 6)
      }
      if let task = task(i) {
        Button { infoFor = i.url } label: { InfoKey() }
          .buttonStyle(.plain)
          .popover(isPresented: Binding(get: { infoFor == i.url }, set: { if !$0 { infoFor = nil } })) {
            Text(task.detail).font(.callout).padding(12).frame(width: 260).fixedSize(horizontal: false, vertical: true)
          }
          .accessibilityLabel("About \(task.title)")
          .accessibilityIdentifier("manager.info.\(task.rawValue)")
      }
    }
    .padding(.leading, 26).padding(.trailing, 22)
    .frame(minHeight: 72)
  }
}
