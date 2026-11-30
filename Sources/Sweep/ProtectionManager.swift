import AppKit
import SweepCore
import SwiftUI

/// Protection review: the three checks on the left, their places or services in the middle, and what each
/// keeps on the right, with a checkbox per record group. Locked groups show why instead of a checkbox.
struct ProtectionManagerView: View {
  let flow: ModuleFlow
  let tile: Tile
  var scheme: ColorScheme = .light

  enum Section: String, CaseIterable, Identifiable {
    case malware = "Threat Removal", privacy = "Privacy", permissions = "Application Permissions"
    var id: String { rawValue }
  }
  enum Sort: String, CaseIterable { case name = "Name", count = "Items" }

  @State private var section: Section = .privacy
  @State private var sourceID: String?
  @State private var serviceID: String?
  @State private var expanded: Set<String> = []
  @State private var search = ""
  @State private var sort: Sort = .name
  @State private var infoFor: String?

  static func handles(_ t: Tile) -> Bool { t.id == "threats" || t.id == "permissions" || t.action == .privacy }

  var scanned: [Tile] { flow.tiles.filter { $0.state != .idle && $0.state != .scanning } }
  var privacyTiles: [Tile] { scanned.filter { $0.action == .privacy && (!$0.isEmpty || $0.note != nil) } }
  var permTile: Tile? { scanned.first { $0.id == "permissions" } }
  var threatTile: Tile? { scanned.first { $0.id == "threats" } }
  var source: Tile? { privacyTiles.first { $0.id == sourceID } ?? privacyTiles.first }
  var service: ScanGroup? { permTile?.groups.first { $0.id == serviceID } ?? permTile?.groups.first }

  var body: some View {
    VStack(spacing: 0) {
      header
      HStack(spacing: 0) {
        sections.frame(width: 258)
        Divider()
        middle.frame(width: 301)
        Divider()
        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      footer
    }
    .sweepManagerChrome(module: flow.module)
    .onAppear(perform: focus)
    .onChange(of: tile.id) { focus() }
  }

  func focus() {
    if tile.id == "threats" { section = .malware }
    else if tile.id == "permissions" {
      // The card is about the mic and camera, so open on Camera (or Microphone), not the first service by name.
      section = .permissions
      serviceID = (permTile?.groups.first { $0.title == "Camera" } ?? permTile?.groups.first { $0.title == "Microphone" })?.id
    }
    else { section = .privacy; sourceID = tile.id }
  }

  // MARK: Header and footer

  var header: some View {
    ManagerHeader(title: "Protection Manager", back: { flow.closeManager() }) {
      ManagerSearchField(text: $search)
      ManagerSortMenu(selection: $sort)
    }
  }

  var footer: some View {
    ManagerFooter(summary: selectionText) {
      Button(actionTitle) { act() }
        .managerPrimary()
        .disabled(actionTiles.isEmpty)
        .accessibilityIdentifier("manager.act")
    }
  }

  var actionTiles: [Tile] {
    switch section {
    case .privacy: privacyTiles.filter { !$0.selected.isEmpty }
    case .permissions: permTile.map { $0.selected.isEmpty ? [] : [$0] } ?? []
    case .malware: threatTile.map { $0.selected.isEmpty ? [] : [$0] } ?? []
    }
  }

  var actionTitle: String { section == .permissions ? "Revoke" : "Remove" }

  var selectionText: String {
    switch section {
    case .privacy:
      let n = privacyTiles.reduce(0) { $0 + $1.selectedRecords }
      return n == 0 ? "No privacy items chosen" : "\(RecordFormat.short(n)) privacy \(n == 1 ? "item" : "items") selected"
    case .permissions:
      let n = permTile?.selected.count ?? 0
      return n == 0 ? "No permissions selected" : "\(n) \(n == 1 ? "permission" : "permissions") selected"
    case .malware:
      let n = threatTile?.selected.count ?? 0
      return n == 0 ? "No threats selected" : "\(n) \(n == 1 ? "threat" : "threats") selected"
    }
  }

  func act() {
    let work = actionTiles
    guard !work.isEmpty else { return }
    flow.managerTile = nil
    flow.perform(work)
  }

  // MARK: Columns

  var sections: some View {
    ScrollView {
      VStack(spacing: 2) {
        ForEach(Section.allCases) { s in
          Text(s.rawValue).font(.system(size: 13, weight: s == section ? .semibold : .medium)).lineLimit(1)
            .foregroundStyle(s == section ? ManagerColor.ink : ManagerColor.secondary)
            .managerSelectableRow(s == section) { section = s }
            .accessibilityIdentifier("manager.section.\(s)")
        }
      }
      .padding(10)
    }
    .managerArrowKeys(Section.allCases, current: section) { section = $0 }
  }

  @ViewBuilder var middle: some View {
    switch section {
    case .privacy:
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          intro("Privacy", "Clear your browsing traces and the lists macOS keeps of what you opened and joined.")
          ForEach(privacyTiles) { t in
            row(symbol: t.symbol, tile: t, title: t.title, sub: t.note != nil ? "Requires Full Disk Access" : "\(RecordFormat.short(t.records)) \(t.records == 1 ? "item" : "items")",
                badge: t.note != nil ? nil : RecordFormat.short(t.records), selected: t.id == source?.id) { sourceID = t.id }
              .accessibilityIdentifier("manager.source.\(t.id)")
          }
        }
        .padding(10)
      }
      .managerArrowKeys(privacyTiles.map(\.id), current: source?.id) { sourceID = $0 }
    case .permissions:
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          intro("Application Permissions", "Apps you allowed to use parts of your Mac. Revoke what an app no longer needs; it will ask again next time.")
          if let n = permTile?.note { Text(n).font(.caption).foregroundStyle(.orange).padding(.horizontal, 10) }
          ForEach(permTile?.groups ?? []) { g in
            row(symbol: g.symbol, title: g.title, sub: "\(g.items.count) \(g.items.count == 1 ? "item" : "items")",
                badge: "\(g.items.count)", selected: g.id == service?.id) { serviceID = g.id }
              .accessibilityIdentifier("manager.service.\(g.title)")
          }
        }
        .padding(10)
      }
      .managerArrowKeys((permTile?.groups ?? []).map(\.id), current: service?.id) { serviceID = $0 }
    case .malware:
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          intro("Threat Removal", threatTile?.note ?? "Background programs that are unsigned, hidden, run from temporary folders or match known adware.")
          ForEach(threatTile?.groups ?? []) { g in
            row(symbol: g.symbol, title: g.title, sub: g.items.count == 1 ? "1 item" : "\(g.items.count) items")
              .padding(.horizontal, 10).padding(.vertical, 6)
          }
        }
        .padding(10)
      }
    }
  }

  func intro(_ title: String, _ text: String) -> some View {
    ManagerIntro(title: title, text: text).padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
  }

  func row(symbol: String, tile: Tile? = nil, title: String, sub: String, badge: String? = nil, selected: Bool, select: @escaping () -> Void) -> some View {
    row(symbol: symbol, tile: tile, title: title, sub: sub, badge: badge).managerSelectableRow(selected, action: select)
  }

  func row(symbol: String, tile: Tile? = nil, title: String, sub: String, badge: String? = nil) -> some View {
    HStack(spacing: 10) {
      if let tile {
        TileIcon(tile: tile, size: 28) { Image(systemName: symbol).font(.system(size: 18)).frame(width: 28).foregroundStyle(.tint) }
      } else {
        Image(systemName: symbol).font(.system(size: 18)).frame(width: 28).foregroundStyle(.tint)
      }
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
        Text(sub).font(.system(size: 11)).foregroundStyle(ManagerColor.secondary)
      }
      Spacer(minLength: 4)
      if let badge { ManagerBadge(text: badge) }
    }
    .padding(.vertical, 2)
  }

  @ViewBuilder var detail: some View {
    switch section {
    case .privacy:
      if let t = source { privacyDetail(t) } else { empty("No privacy items found.") }
    case .permissions:
      if let t = permTile, let g = service { permissionDetail(t, g) }
      else { empty(permTile?.note ?? "No apps have extra permissions.") }
    case .malware:
      if let t = threatTile, !t.isEmpty { threatDetail(t) } else { empty(threatTile?.note ?? "Nothing harmful found.") }
    }
  }

  func empty(_ text: String) -> some View {
    Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  func detailHeader(_ title: String, _ text: String, state: CheckBox.State = .on, select: @escaping (Bool) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      ManagerIntro(title: title, text: text).frame(maxWidth: 520, alignment: .leading)
      ManagerSelectMenu(value: state.selectWord) {
        Button("All") { select(true) }
        Button("None") { select(false) }
      }
      .accessibilityIdentifier("manager.select")
    }
    .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 8)
  }

  func selectState(_ t: Tile, _ urls: [URL]) -> CheckBox.State {
    let n = urls.filter(t.selected.contains).count
    return n == 0 ? .off : n == urls.count ? .on : .mixed
  }

  // MARK: Privacy detail

  func privacyDetail(_ t: Tile) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      detailHeader(t.title, t.note ?? t.blurb, state: selectState(t, t.items.filter { $0.locked == nil && $0.count > 0 }.map(\.url))) { all in
        let urls = t.items.filter { $0.locked == nil && $0.count > 0 }.map(\.url)
        if all { t.selected.formUnion(urls) } else { t.selected.subtract(urls) }
      }
      List {
        ForEach(sortedGroups(t)) { g in
          categoryRow(t, g)
          if expanded.contains(t.id + g.id) {
            ForEach(sortedEntries(g)) { i in entryRow(t, i) }
          }
        }
        .listRowSeparator(.hidden)
      }
      .listStyle(.inset)
    }
  }

  /// A category with entries of its own (cookies per site, networks, recent items) can be opened.
  func isList(_ g: ScanGroup) -> Bool { g.items.contains { PrivacyRef(url: $0.url)?.key != nil } }

  func sortedGroups(_ t: Tile) -> [ScanGroup] {
    let q = search.trimmingCharacters(in: .whitespaces)
    let gs = q.isEmpty ? t.groups : t.groups.filter { g in g.title.localizedCaseInsensitiveContains(q) || g.items.contains { ($0.note ?? "").localizedCaseInsensitiveContains(q) } }
    return sort == .count ? gs.sorted { $0.records > $1.records } : gs
  }

  func sortedEntries(_ g: ScanGroup) -> [ScanItem] {
    let q = search.trimmingCharacters(in: .whitespaces)
    let items = q.isEmpty || g.title.localizedCaseInsensitiveContains(q) ? g.items : g.items.filter { ($0.note ?? "").localizedCaseInsensitiveContains(q) }
    return sort == .count ? items.sorted { $0.count > $1.count } : items.sorted { ($0.note ?? "").localizedStandardCompare($1.note ?? "") == .orderedAscending }
  }

  func categoryRow(_ t: Tile, _ g: ScanGroup) -> some View {
    let open = g.items.filter { $0.locked == nil && $0.count > 0 }
    let chosen = open.filter { t.selected.contains($0.url) }.count
    let lock = g.items.first?.locked
    let key = t.id + g.id
    return HStack(spacing: 10) {
      if open.isEmpty {
        // A small square "i" key where there is nothing to select.
        Button { infoFor = key } label: { InfoKey() }
          .buttonStyle(.plain).frame(width: 20)
          .help(lock ?? "")
          .popover(isPresented: Binding(get: { infoFor == key }, set: { if !$0 { infoFor = nil } })) {
            Text(lock ?? PrivacyData.nothing).font(.callout).padding(12).frame(width: 260)
          }
          .accessibilityLabel("Why \(g.title) cannot be removed")
      } else {
        CheckBox(state: chosen == 0 ? .off : chosen == open.count ? .on : .mixed) {
          if chosen == open.count { t.selected.subtract(open.map(\.url)) } else { t.selected.formUnion(open.map(\.url)) }
        }
        .accessibilityLabel(g.title)
        .accessibilityIdentifier("manager.check.\(g.title)")
      }
      // Privacy rows: 40 pt art, `semibold14` name with no caption line (the detail is the tooltip),
      // the count in `medium14` at secondary ink, on the managers' 72 pt pitch.
      PackArt(key: "group.\(g.title)", size: 40) { Image(systemName: g.symbol).font(.system(size: 24)).foregroundStyle(.tint).frame(width: 40) }
        .padding(.horizontal, 6)
      Text(g.title).typeStyle(.semibold14).help(g.detail)
      Spacer()
      Text("\(RecordFormat.short(g.records)) \(g.records == 1 ? "item" : "items")").typeStyle(.medium14).foregroundStyle(.secondary).monospacedDigit()
      if isList(g) {
        Button { if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) } } label: {
          ChevronMark(expanded: expanded.contains(key))
        }
        .buttonStyle(.plain).foregroundStyle(.tint).frame(width: 20)
        .accessibilityLabel(expanded.contains(key) ? "Hide \(g.title)" : "Show \(g.title)")
        .accessibilityIdentifier("manager.expand.\(g.title)")
      } else {
        Color.clear.frame(width: 24)
      }
    }
    .frame(minHeight: 72)
  }

  func entryRow(_ t: Tile, _ i: ScanItem) -> some View {
    HStack(spacing: 10) {
      if i.locked == nil {
        CheckBox(state: t.selected.contains(i.url) ? .on : .off) {
          if t.selected.contains(i.url) { t.selected.remove(i.url) } else { t.selected.insert(i.url) }
        }
        .accessibilityLabel(i.note ?? i.name)
      } else {
        Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 16).help(i.locked ?? "")
      }
      Text(i.note ?? i.name).lineLimit(1).truncationMode(.middle)
      Spacer()
      if i.count != 1 || PrivacyRef(url: i.url)?.category == .cookies {
        Text("\(i.count) \(i.count == 1 ? "item" : "items")").listCaption().monospacedDigit()
      }
      Color.clear.frame(width: 20)
    }
    .padding(.leading, 48).padding(.vertical, 2)
  }

  // MARK: Permissions detail

  func permissionDetail(_ t: Tile, _ g: ScanGroup) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      let open = g.items.filter { $0.locked == nil }.map(\.url)
      detailHeader(g.title, "Apps you allowed to use \(g.title). Revoking makes the app ask again the next time it needs it.", state: selectState(t, open)) { all in
        if all { t.selected.formUnion(open) } else { t.selected.subtract(open) }
      }
      List {
        ForEach(sortedEntries(g)) { i in
          HStack(spacing: 10) {
            if i.locked == nil {
              CheckBox(state: t.selected.contains(i.url) ? .on : .off) {
                if t.selected.contains(i.url) { t.selected.remove(i.url) } else { t.selected.insert(i.url) }
              }
              .accessibilityLabel(i.note ?? i.name)
            } else {
              // System extensions and programs granted by path are changed in System Settings.
              Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 22).help(i.locked ?? "")
                .accessibilityLabel("\(i.note ?? i.name), locked")
            }
            // 32 pt app icon, `semibold14` name, the recommended sparkle on recommended apps.
            AppIcon(bundleID: i.url.lastPathComponent).frame(width: 32, height: 32).padding(.horizontal, 10)
            Text(i.note ?? i.name).typeStyle(.semibold14)
            Spacer()
            SmartTipMark(subject: InsightSubject(name: i.note ?? i.name, url: i.url, context: g.title)).padding(.trailing, 14)
          }
          .frame(minHeight: 72)
        }
        .listRowSeparator(.hidden)
      }
      .listStyle(.inset)
      HStack {
        Spacer()
        // The pane for this service (Full Disk Access, Camera…), or Privacy & Security as a whole.
        Button(g.items.contains { $0.locked != nil } && g.title == "Full Disk Access" ? "Open Full Disk Access Pane" : "Open Privacy & Security Settings") {
          if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(Self.privacyAnchor(g.title))") { NSWorkspace.shared.open(u) }
        }
        .accessibilityIdentifier("manager.openPrivacySettings")
      }
      .padding(.horizontal, 20).padding(.vertical, 10)
    }
  }

  /// System Settings anchors for the Privacy & Security panes.
  static func privacyAnchor(_ title: String) -> String {
    ["Accessibility": "Accessibility", "Automation": "Automation", "Camera": "Camera", "Contacts": "Contacts", "Calendars": "Calendars",
     "Full Disk Access": "AllFiles", "Input Monitoring": "ListenEvent", "Microphone": "Microphone", "Photos": "Photos",
     "Reminders": "Reminders", "Screen Recording": "ScreenCapture", "Speech Recognition": "SpeechRecognition",
     "Desktop Folder": "FilesAndFolders", "Documents Folder": "FilesAndFolders", "Downloads Folder": "FilesAndFolders",
     "Network Volumes": "FilesAndFolders", "Removable Volumes": "FilesAndFolders"][title] ?? "Privacy"
  }

  // MARK: Malware detail

  func threatDetail(_ t: Tile) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      detailHeader("Suspicious Items", "Remove only what you do not recognize. Items go to the Trash.", state: selectState(t, t.items.map(\.url))) { all in
        if all { t.selected = Set(t.items.map(\.url)) } else { t.selected = [] }
      }
      List {
        ForEach(t.items) { i in
          HStack(spacing: 10) {
            if i.locked == nil {
              CheckBox(state: t.selected.contains(i.url) ? .on : .off) {
                if t.selected.contains(i.url) { t.selected.remove(i.url) } else { t.selected.insert(i.url) }
              }
            }
            VStack(alignment: .leading, spacing: 2) {
              Text(i.note ?? i.name).typeStyle(.semibold14)
              // The malware type, from the rules it matched, with what that kind of malware does.
              if let type = MalwareType.of(category: i.category) {
                Text(type.rawValue).font(.system(size: 12, weight: .semibold)).foregroundStyle(ManagerColor.accent)
                  .help(type.blurb).accessibilityLabel("\(type.rawValue): \(type.blurb)")
              }
              Text(i.category + " · " + (i.locked ?? i.url.path)).listCaption().lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            ignoreMenu(t, i)
          }
          .frame(minHeight: 72)
        }
        .listRowSeparator(.hidden)
      }
      .listStyle(.inset)
    }
  }
}

extension ProtectionManagerView {
  /// Ignore a malware result by path, or everything from its developer by Team ID. Kept in UserDefaults.
  func ignoreMenu(_ t: Tile, _ i: ScanItem) -> some View {
    Menu("Ignore") {
      Button("Ignore This Item") { ignoreThreat(t, i.url, team: nil) }
      if let team = MalwareIgnoreList.teamID(of: i.url) {
        Button("Ignore Everything from Developer \(team)") { ignoreThreat(t, i.url, team: team) }
      }
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .accessibilityIdentifier("manager.ignore.\(i.name)")
  }

  func ignoreThreat(_ t: Tile, _ url: URL, team: String?) {
    let list = MalwareIgnoreList()
    if let team { list.ignore(teamID: team) } else { list.ignore(path: url) }
    let gone: (ScanItem) -> Bool = { $0.url == url || (team != nil && MalwareIgnoreList.teamID(of: $0.url) == team) }
    t.selected = t.selected.filter { u in !t.items.contains { $0.url == u && gone($0) } }
    t.groups = t.groups.map { var g = $0; g.items.removeAll(where: gone); return g }.filter { !$0.items.isEmpty }
    // Settings > Ignore List > Threat Removal shows it, where it can be taken off the list again.
    flow.onIgnoreChanged()
  }
}

/// A checkbox that can also show a mixed state.
struct CheckBox: View {
  enum State { case on, off, mixed }
  let state: State
  let toggle: () -> Void
  var body: some View {
    Button(action: toggle) {
      // The manager checkbox: a small rounded square, pink filled with a white mark when on.
      ZStack {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .fill(state == .off ? AnyShapeStyle(Color.white) : AnyShapeStyle(ManagerColor.accent))
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .strokeBorder(state == .off ? Palette.accent : .clear, lineWidth: 1)
        if state != .off {
          Image(systemName: state == .on ? "checkmark" : "minus").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.primary)
        }
      }
      .frame(width: 16, height: 16)
      .frame(width: 22, height: 22)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(state == .on ? "on" : state == .mixed ? "mixed" : "off")
    .accessibilityAddTraits(.isToggle)
  }
}

/// Asks before Sweep changes system settings for malware rows: a cron line, a configuration profile or a
/// hijacked browser setting. Files only go to the Trash and need no extra question.
@MainActor enum MalwareSettingsConfirm {
  static func ask(_ items: [ScanItem], locations: Locations) -> Bool {
    let rows = items.filter { PersistenceRemover.isSetting($0.url) && MalwareRemoval.isThreat($0) }
    // A test home never runs the system tools, so there is nothing to confirm.
    guard !rows.isEmpty, locations.home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL else { return true }
    let a = NSAlert()
    a.messageText = rows.count == 1 ? "Change this setting?" : "Change these \(rows.count) settings?"
    let list = rows.prefix(8).map { r in
      "• \(r.note ?? r.name): " + (r.category.hasPrefix(MalwareRemoval.reviewPrefix) ? String(r.category.dropFirst(MalwareRemoval.reviewPrefix.count)) : r.category)
    }
    a.informativeText = (list + ["", "Scheduled commands are taken out of your crontab, profiles are removed, and browser settings are reset. "
      + "A copy of the old crontab and browser settings goes to the Trash."]).joined(separator: "\n")
    a.addButton(withTitle: "Remove")
    a.addButton(withTitle: "Cancel")
    return a.runModal() == .alertFirstButtonReturn
  }
}

/// The icon of an installed app, by bundle id.
struct AppIcon: View {
  let bundleID: String
  var body: some View {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
    } else {
      Image(systemName: "app.dashed").resizable().scaledToFit().foregroundStyle(.secondary)
    }
  }
}
