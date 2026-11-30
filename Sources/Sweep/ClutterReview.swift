import AppKit
import AVFoundation
import ImageIO
import QuickLookThumbnailing
import SweepCore
import SwiftUI

/// Duplicates & Clutter review: the clutter checks on the left, filters or sets of copies in the middle, and the files on the
/// right. Duplicates and Similar Images show one set at a time with a large preview and file details.
struct ClutterReviewView: View {
  let flow: ModuleFlow
  let tile: Tile
  var scheme: ColorScheme = .light

  enum Pane: String, CaseIterable, Identifiable {
    case largeOld, duplicates, similar, downloads, dupDownloads, diskImages, cloud
    var id: String { rawValue }
    var isSets: Bool { self == .duplicates || self == .similar }
  }
  enum Sort: String, CaseIterable { case size = "Size", name = "Name", date = "Date" }

  @State private var section: Pane = .largeOld
  @State private var search = ""
  @State private var sort: Sort = .size
  @State private var filter: FileFilter? = .all
  @State private var setIndex: Int?
  @State private var focusedURL: URL?
  @State private var showKind: ClutterKind?
  @State private var confirmCloudTrash = false
  /// Ticking that would leave no copy of a set unticked waits here for "Select every copy?".
  @State private var pendingWholeSet: (() -> Void)?
  /// Similar Images: each picture's sharpness and noise, measured off the main thread when the pane opens.
  @State private var qualities: [URL: ImageQuality] = [:]

  static let tileIDs: Set<String> = Set(Pane.allCases.map(\.rawValue))
  /// "care.clutter" is Quick Check's copy of Duplicate Downloads.
  static func handles(_ t: Tile) -> Bool { tileIDs.contains(t.id) || t.id == "care.clutter" || t.id == "care.largeFiles" || t.isCloudModuleCard }

  static func section(of t: Tile) -> Pane? {
    if t.isCloudModuleCard { return .cloud }
    return t.id == "care.clutter" ? .dupDownloads : t.id == "care.largeFiles" ? .largeOld : Pane(rawValue: t.id)
  }

  var clutterTiles: [Tile] { flow.tiles.filter(Self.handles) }
  /// The four lists; extra tools appear after them only when they found something.
  static let referencePanes: Set<Pane> = [.largeOld, .duplicates, .similar, .downloads, .cloud]
  var sections: [Pane] {
    Pane.allCases.filter { s in clutterTiles.contains { Self.section(of: $0) == s && (Self.referencePanes.contains(s) || !$0.isEmpty) } }
  }
  func tile(for s: Pane) -> Tile? { clutterTiles.first { Self.section(of: $0) == s } }
  /// The card the manager was opened from when it belongs to this section (Cloud Files' three cards share one).
  var current: Tile? { Self.section(of: tile) == section ? tile : tile(for: section) }
  var home: URL { flow.locations.home }

  var body: some View {
    VStack(spacing: 0) {
      header
      HStack(spacing: 0) {
        if showsSections {
          sectionList.frame(width: Self.sectionWidth)
          ManagerColor.separator.frame(width: 1)
        }
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
          .onKeyPress(.space) { quickLookKey() }
      }
      footer
    }
    .sweepManagerChrome(module: flow.module)
    .onAppear(perform: focus)
    .onChange(of: tile.id) { focus() }
    .onChange(of: section) { setIndex = nil; focusedURL = nil; filter = .all }
    .task(id: section) { if section == .similar { await measureSimilar() } }
    .alert("Also delete from cloud storage?", isPresented: $confirmCloudTrash) {
      Button("Move to Trash", role: .destructive) { actCloud(trash: true) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Trashing also removes these files from your cloud account and every device syncing it. Use Remove Local Copy to free space on this Mac only.")
    }
    .alert("Select every copy in this set?", isPresented: Binding(get: { pendingWholeSet != nil }, set: { if !$0 { pendingWholeSet = nil } })) {
      Button("Select All") { pendingWholeSet?(); pendingWholeSet = nil }
      Button("Cancel", role: .cancel) { pendingWholeSet = nil }
    } message: {
      Text("Removing every copy leaves no version of this file on this Mac.")
    }
  }

  func focus() { if let s = Self.section(of: tile) { section = s } }

  var showsSections: Bool { flow.managerShowsSections && sections.count > 1 }

  // Duplicates & Clutter Manager (1200 × 720): categories 257 pt wide, the set column 300 pt (313 pt
  // with no categories), the selected row a flat #E6E3EE wash.
  static var sectionWidth: CGFloat { ManagerCategoryList<Pane>.width }
  static let wash = ManagerColor.wash
  static let quiet = ManagerColor.quiet

  /// From a card's Review key the list holds only the sets that card speaks of ("on Desktop", "Within Photos").
  var focusFirsts: Set<URL>? {
    guard !flow.managerShowsSections, flow.module == .clutter, let t = current else { return nil }
    let sets: [ScanGroup]? = switch section {
    case .duplicates: ClutterFocus.duplicates(t)?.sets
    case .similar: ClutterFocus.photosSimilars(t)?.sets ?? ClutterFocus.recentSimilars(t)?.sets
    default: nil
    }
    return sets.map { Set($0.compactMap(\.items.first?.url)) }
  }

  /// The set column's title and description.
  var paneIntro: (String, String) {
    let focused = focusFirsts != nil
    switch section {
    case .duplicates:
      return focused ? ("Duplicates found", SweepCopy.duplicatesFound)
                     : ("Duplicates", SweepCopy.description("Duplicates", fallback: ""))
    default:
      return focused ? ("Similars found", SweepCopy.similarsFound)
                     : ("Similar Images", SweepCopy.description("Similar Images", fallback: ""))
    }
  }

  // MARK: Header and footer

  var header: some View {
    ManagerHeader(title: flow.module == .cloudFiles ? "Cloud Files Manager" : "Duplicates & Clutter Manager", back: { flow.closeManager() }) {
      ManagerSearchField(text: $search)
      ManagerSortMenu(selection: $sort).accessibilityIdentifier("manager.sort")
    }
  }

  var actionTiles: [Tile] { clutterTiles.filter { !$0.selectedItems.isEmpty && $0.action != .cloud } }

  var selectionText: String {
    // Cloud Files acts on its own files only, so its count stands alone.
    let scope = section == .cloud ? clutterTiles.filter { $0.action == .cloud } : clutterTiles.filter { $0.action != .cloud }
    let n = scope.reduce(0) { $0 + $1.selectedItems.count }
    let bytes = scope.reduce(Int64(0)) { $0 + $1.selectedBytes }
    return n == 0 ? "Nothing selected" : "\(n) \(n == 1 ? "item" : "items") selected | \(ByteFormat.string(bytes))"
  }

  var footer: some View {
    ManagerFooter(summary: selectionText) {
      if section == .cloud, let t = current, t.isCloudModuleCard {
        // Cloud Files Manager: one key, Unsync for files on this Mac, Remove for the rest.
        if t.cloudUnsyncs {
          Button("Unsync") { actCloud(trash: false) }
            .managerPrimary().disabled(ModuleFlow.cloudItems(t, trash: false).isEmpty)
            .help("Gives space back. The files remain online and download when opened.")
            .accessibilityIdentifier("manager.cloudEvict")
        } else {
          Button("Remove") { confirmCloudTrash = true }
            .managerPrimary().disabled(ModuleFlow.cloudItems(t, trash: true).isEmpty)
            .accessibilityIdentifier("manager.cloudTrash")
        }
      } else if section == .cloud, let t = current {
        Button("Move to Trash…") { confirmCloudTrash = true }
          .managerSecondary().disabled(ModuleFlow.cloudItems(t, trash: true).isEmpty)
          .accessibilityIdentifier("manager.cloudTrash")
        Button("Remove Local Copy") { actCloud(trash: false) }
          .managerPrimary()
          .disabled(ModuleFlow.cloudItems(t, trash: false).isEmpty)
          .help("Gives space back. The files remain online and download when opened.")
          .accessibilityIdentifier("manager.cloudEvict")
      } else {
        if let t = current, !t.selected.isEmpty {
          Button("Ignore Selected") { flow.ignoreItems(t, Array(t.selected)) }
            .managerSecondary()
            .help("Hide the selected files from this and future scans. Settings > Ignore List brings them back.")
            .accessibilityIdentifier("manager.ignore")
        }
        Button("Remove") { act() }
          .managerPrimary()
          .disabled(actionTiles.isEmpty)
          .accessibilityIdentifier("manager.act")
      }
    }
  }

  func act() {
    let work = actionTiles
    guard !work.isEmpty else { return }
    flow.managerTile = nil
    flow.perform(work)
  }

  func actCloud(trash: Bool) {
    guard let t = current else { return }
    flow.managerTile = nil
    if t.isCloudModuleCard {
      let urls = ModuleFlow.cloudItems(t, trash: trash).map(\.url)
      Task { await flow.runCloudFiles(urls, trash: trash) }
    } else {
      Task { await flow.runCloud(t, trash: trash) }
    }
  }

  // MARK: Sections

  var sectionList: some View {
    ManagerCategoryList(rows: sections.compactMap { s in tile(for: s).map { (s, $0.title) } }, current: section,
                        pick: { section = $0 },
                        help: { s in tile(for: s).map { $0.isEmpty ? $0.title : "\($0.title): \(ByteFormat.string($0.total))" } },
                        identifier: { "manager.section.\($0.rawValue)" })
  }

  @ViewBuilder var content: some View {
    if let t = current, !t.items.isEmpty {
      switch section {
      case .largeOld, .cloud:
        // Cloud Files reads: All Files, Selected, By Kind, By Size; one flat list.
        HStack(spacing: 0) {
          filterList(t).frame(width: 210)
          Divider()
          fileList(t).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      case .duplicates, .similar:
        HStack(spacing: 0) {
          setList(t).frame(width: showsSections ? 299 : 312)
          ManagerColor.separator.frame(width: 1)
          setDetail(t).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      case .downloads, .dupDownloads, .diskImages:
        groupedList(t)
      }
    } else {
      emptyState
    }
  }

  var emptyState: some View {
    VStack(spacing: 10) {
      Image(systemName: "sparkles").font(.system(size: 40)).foregroundStyle(.tint).accessibilityHidden(true)
      Text(emptyTitle).font(.title3.weight(.semibold))
      Text("There is nothing here to review right now.").foregroundStyle(.secondary)
    }
    .multilineTextAlignment(.center).padding(30)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("manager.empty")
  }

  var emptyTitle: String {
    switch section {
    case .largeOld: "No large or old files found"
    case .duplicates: "No duplicate files found"
    case .similar: "No similar images found"
    case .downloads: "Your downloads are tidy"
    case .dupDownloads: "No repeated downloads"
    case .diskImages: "No disk images found"
    case .cloud: "No cloud files found"
    }
  }

  // MARK: Shared helpers

  func toggle(_ t: Tile, _ url: URL) {
    if t.selected.contains(url) { t.selected.remove(url) } else { t.selected.insert(url) }
  }

  func matchesSearch(_ i: ScanItem) -> Bool {
    search.isEmpty || i.name.localizedCaseInsensitiveContains(search)
  }

  static func date(_ i: ScanItem) -> Date? { i.accessed ?? i.modified }

  func sorted(_ items: [ScanItem]) -> [ScanItem] {
    switch sort {
    case .size: items.sorted { $0.size > $1.size }
    case .name: items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    case .date: items.sorted { (Self.date($0) ?? .distantPast) > (Self.date($1) ?? .distantPast) }
    }
  }

  func checkBox(_ t: Tile, _ i: ScanItem) -> some View {
    Group {
      if let why = i.locked {
        Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 16).help(why).accessibilityLabel("\(i.name) is locked: \(why)")
      } else {
        CheckBox(state: t.selected.contains(i.url) ? .on : .off) { toggle(t, i.url) }.accessibilityLabel("Select \(i.name)")
      }
    }
  }

  func groupBox(_ t: Tile, _ items: [ScanItem], label: String) -> some View {
    let open = items.filter { $0.locked == nil }
    let n = open.filter { t.selected.contains($0.url) }.count
    return CheckBox(state: n == 0 ? .off : n == open.count ? .on : .mixed) {
      if n == open.count { t.selected.subtract(open.map(\.url)) } else { t.selected.formUnion(open.map(\.url)) }
    }
    .accessibilityLabel(label)
    .disabled(open.isEmpty)
  }

  /// Live: 72 pt rows; the checkbox 29 pt in, the 40 pt picture 22 pt after it, the name `semibold14` over a
  /// 12 pt path 16 pt further; the date and size in 13 pt grey, the size ending 37 pt from the edge.
  func fileRow(_ t: Tile, _ i: ScanItem, thumbnail: Bool) -> some View {
    HStack(spacing: 0) {
      checkBox(t, i).frame(width: 16)
      Group {
        if thumbnail { ClutterThumb(url: i.url, size: 40) } else { FileIcon(url: i.url, size: 40) }
      }
      .padding(.leading, 22)
      VStack(alignment: .leading, spacing: 4) {
        Text(i.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(ManagerColor.ink).lineLimit(1).truncationMode(.middle).help(i.name)
        ClutterCrumb(url: i.url, home: home)
      }
      .padding(.leading, 16)
      .layoutPriority(1)
      Spacer(minLength: 12)
      if section == .cloud {
        // Live: a small grey cloud before the date.
        let inCloud = i.category == CloudFiles.cloudOnly
        Image(systemName: inCloud ? "cloud.fill" : "laptopcomputer").font(.system(size: 12)).foregroundStyle(ManagerColor.secondary)
          .help(inCloud ? "Cloud files" : "Files downloaded to this Mac").padding(.trailing, 16)
      }
      if let d = Self.date(i) {
        Text(d.formatted(date: .abbreviated, time: .omitted)).font(.system(size: 13)).foregroundStyle(ManagerColor.secondary)
          .monospacedDigit().fixedSize()
      }
      SizeText(bytes: i.size).font(.system(size: 13, weight: .medium)).foregroundStyle(ManagerColor.secondary)
        .fixedSize().frame(minWidth: 70, alignment: .trailing)
    }
    .padding(.leading, 29).padding(.trailing, 37)
    .frame(height: 72)
    .contentShape(Rectangle())
    .contextMenu { itemMenu(t, i) }
  }

  /// The right-click menu on a file: Quick Look, select, Finder, Get Info, Ignore.
  @ViewBuilder func itemMenu(_ t: Tile, _ i: ScanItem) -> some View {
    // A file only in the cloud has nothing on this Mac to preview; Quick Look would download it.
    Button("Quick Look") { QuickLookPanel.shared.show([i.url]) }.disabled(i.category == CloudFiles.cloudOnly)
    if i.locked == nil {
      Button(t.selected.contains(i.url) ? "Deselect" : "Select") { toggle(t, i.url) }
    }
    Divider()
    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([i.url]) }
    Button("Get Info") { QuickLookPanel.getInfo(i.url) }
    Divider()
    Button("Ignore \"\(i.name)\"") { flow.ignoreItems(t, [i.url]) }
    Button("Ignore Enclosing Folder") { flow.ignoreItems(t, [i.url.deletingLastPathComponent()]) }
  }

  /// Space bar: Quick Look the copy on show in a set, or the ticked files elsewhere.
  func quickLookKey() -> KeyPress.Result {
    guard let t = current else { return .ignored }
    let urls: [URL]
    if section.isSets {
      let visible = visibleSets(t)
      guard let n = chosenSet(t, visible) else { return .ignored }
      let g = t.groups[n]
      urls = [(g.items.first { $0.url == focusedURL } ?? g.items.first)].compactMap { $0?.url }
    } else {
      urls = t.items.filter { t.selected.contains($0.url) && $0.category != CloudFiles.cloudOnly }.map(\.url)
    }
    guard !urls.isEmpty else { return .ignored }
    QuickLookPanel.shared.toggle(urls)
    return .handled
  }

  // MARK: Large Files

  func filterList(_ t: Tile) -> some View {
    let items = t.items
    let kinds = ClutterKind.laofOrder.filter { k in items.contains { ClutterKind.of($0).laof == k } }
    let sizes = SizeBucket.allCases.filter { b in items.contains { b.contains($0.size) } }
    // Cloud Files lists by access date too.
    let ages = AgeFilter.allCases.filter { a in items.contains { a.matches(Self.date($0)) } }
    let order: [FileFilter] = [.all, .selected] + kinds.map { .kind($0) } + sizes.map { .size($0) } + ages.map { .age($0) }
    let laof = section == .largeOld
    return ScrollView {
      // Live: the column's title and description as in Duplicates, then 32 pt rows on a 40 pt pitch, 12 pt in.
      VStack(alignment: .leading, spacing: 0) {
        Text(laof ? "Large Files" : t.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(ManagerColor.ink)
        Text(laof ? SweepCopy.largeFilesIntro : t.blurb)
          .font(.system(size: 14)).foregroundStyle(Self.quiet).lineSpacing(3)
          .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
      }
      .padding(.horizontal, 26).padding(.top, 29).padding(.bottom, 20)
      VStack(alignment: .leading, spacing: 8) {
        filterRow(t, .all, "All Files")
        filterRow(t, .selected, "Selected")
        filterHeading("By Kind")
        ForEach(kinds, id: \.self) { k in filterRow(t, .kind(k), k.rawValue) }
        filterHeading("By Size")
        ForEach(sizes, id: \.self) { b in filterRow(t, .size(b), b.rawValue) }
        if !ages.isEmpty { filterHeading("By Last Opened") }
        ForEach(ages, id: \.self) { a in filterRow(t, .age(a), a.rawValue) }
      }
      .padding(.horizontal, 12).padding(.bottom, 12)
    }
    .managerArrowKeys(order, current: filter ?? .all) { filter = $0 }
    .accessibilityIdentifier("manager.filters")
  }

  func filterHeading(_ text: String) -> some View {
    Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(ManagerColor.ink)
      .padding(.horizontal, 14).frame(height: 32)
      .accessibilityAddTraits(.isHeader)
  }

  func filterRow(_ t: Tile, _ f: FileFilter, _ title: String) -> some View {
    let on = (filter ?? .all) == f
    return HStack {
      Text(title).font(.system(size: 14, weight: on ? .semibold : .regular)).lineLimit(1)
        .foregroundStyle(on ? ManagerColor.ink : ManagerColor.secondary)
      Spacer(minLength: 4)
      SizeText(bytes: t.items.filter { f.matches($0, selected: t.selected) }.reduce(0) { $0 + $1.size })
        .font(.system(size: 14)).foregroundStyle(ManagerColor.secondary)
    }
    .padding(.horizontal, 14).frame(height: 32)
    .background(on ? Self.wash : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .contentShape(Rectangle())
    .onTapGesture { filter = f }
    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default) { filter = f }
    .accessibilityLabel(title)
  }

  func fileList(_ t: Tile) -> some View {
    let f = filter ?? .all
    let rows = sorted(t.items.filter { f.matches($0, selected: t.selected) && matchesSearch($0) })
    return Group {
      if rows.isEmpty {
        Text("No files match.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows) { i in fileRow(t, i, thumbnail: true) }
          }
          .padding(.top, 12)
        }
        .accessibilityIdentifier("manager.files")
      }
    }
  }

  // MARK: Duplicates and Similar Images

  /// Indices into the tile's groups that pass the Show menu and the search, in sort order.
  func visibleSets(_ t: Tile) -> [Int] {
    let focus = focusFirsts
    let idx = t.groups.indices.filter { n in
      let g = t.groups[n]
      guard let first = g.items.first else { return false }
      if let focus, !focus.contains(first.url) { return false }
      if section == .duplicates, let k = showKind, ClutterKind.of(first) != k { return false }
      return search.isEmpty || g.items.contains(where: matchesSearch)
    }
    switch sort {
    case .size: return idx.sorted { t.groups[$0].size > t.groups[$1].size }
    case .name: return idx.sorted { setTitle(t.groups[$0]).localizedStandardCompare(setTitle(t.groups[$1])) == .orderedAscending }
    case .date: return idx.sorted { (t.groups[$0].items.first?.modified ?? .distantPast) > (t.groups[$1].items.first?.modified ?? .distantPast) }
    }
  }

  func setTitle(_ g: ScanGroup) -> String {
    guard let first = g.items.first else { return g.title }
    // The scan's own title: the shared day, or the first picture's name when the days differ.
    if section == .similar { return g.title.isEmpty ? (first.modified?.formatted(date: .abbreviated, time: .omitted) ?? first.name) : g.title }
    return section == .duplicates ? first.name : g.title
  }

  func setList(_ t: Tile) -> some View {
    let visible = visibleSets(t)
    let intro = paneIntro
    return VStack(alignment: .leading, spacing: 0) {
      // Live: the title centred 39 pt down, 26 pt in; 14 pt grey description on a 20 pt pitch; "Show:" 34 pt
      // under its last line; the first row 25 pt under "Show:" (18 pt under the description without it).
      VStack(alignment: .leading, spacing: 0) {
        Text(intro.0).font(.system(size: 17, weight: .semibold)).foregroundStyle(ManagerColor.ink)
        Text(intro.1).font(.system(size: 14)).foregroundStyle(Self.quiet).lineSpacing(3)
          .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
        if section == .duplicates {
          Menu {
            Picker("Show", selection: $showKind) {
              Text("All Files").tag(ClutterKind?.none)
              ForEach(ClutterKind.allCases, id: \.self) { Text($0.rawValue).tag(ClutterKind?.some($0)) }
            }
            .pickerStyle(.inline).labelsHidden()
          } label: { ManagerValueLabel(name: "Show:", value: showKind?.rawValue ?? "All Files") }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
          .fixedSize().accessibilityIdentifier("manager.show")
          .padding(.top, 15).padding(.leading, -2)
        }
      }
      .padding(.horizontal, 26).padding(.top, 29).padding(.bottom, section == .duplicates ? 25 : 18)
      if visible.isEmpty {
        Text("No sets match.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        let chosen = chosenSet(t, visible)
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(visible, id: \.self) { n in
              setRow(t, t.groups[n], selected: n == chosen)
                .contentShape(Rectangle())
                .onTapGesture { setIndex = n; focusedURL = nil }
                .contextMenu {
                  Button("Quick Look") { QuickLookPanel.shared.show(t.groups[n].items.map(\.url)) }
                  Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(t.groups[n].items.map(\.url)) }
                  Divider()
                  Button("Ignore This Set") { flow.ignoreItems(t, t.groups[n].items.map(\.url)) }
                }
                .accessibilityAddTraits(n == chosen ? [.isButton, .isSelected] : .isButton)
            }
          }
          .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .managerArrowKeys(visible, current: chosen) { setIndex = $0; focusedURL = nil }
        .accessibilityIdentifier("manager.sets")
      }
    }
  }

  /// A set: 64 pt tall, its picture 40 pt at 13 pt in, name `semibold14`, size 13 pt grey, a small grey count.
  func setRow(_ t: Tile, _ g: ScanGroup, selected: Bool) -> some View {
    HStack(spacing: 13) {
      if let first = g.items.first { ClutterThumb(url: first.url, size: 40) }
      VStack(alignment: .leading, spacing: 3) {
        Text(setTitle(g)).font(.system(size: 14, weight: .semibold)).foregroundStyle(ManagerColor.ink).lineLimit(1).truncationMode(.tail)
        SizeText(bytes: g.size).font(.system(size: 13)).foregroundStyle(Self.quiet)
      }
      Spacer(minLength: 6)
      if section == .similar, g.items.contains(where: { flawText($0.url) != nil }) {
        Text("Visual Flaws").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color(hex: 0xB25E00))
          .padding(.horizontal, 6).frame(height: 18)
          .background(Color(hex: 0xFFE8CC), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
          .help("Some pictures in this set are blurred or noisy.")
      }
      Text("\(g.items.count)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(ManagerColor.secondary)
        .frame(minWidth: 20, minHeight: 20).padding(.horizontal, 1)
        .background(selected ? Color.white : Color(hex: 0xEFEFEF), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityLabel("\(g.items.count) copies")
    }
    .padding(.leading, 13).padding(.trailing, 11)
    .frame(height: 64)
    .background(selected ? Self.wash : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  func chosenSet(_ t: Tile, _ visible: [Int]) -> Int? {
    if let n = setIndex, visible.contains(n) { return n }
    return visible.first
  }

  /// The copy Sweep suggests keeping among similar images: the best picture (`SetSelector.best`).
  func suggested(_ g: ScanGroup) -> URL? { selector.best(g.items) }

  /// The Select menu's rules: Smartly, Select All, Deselect All, then the keep-one rules.
  var selector: SetSelector {
    let q = qualities
    return SetSelector(home: home, similar: section == .similar, quality: { q[$0]?.score })
  }
  var setRules: [SetSelectionRule] {
    [.smartly, .all, .none] + SetSelectionRule.keepOne + (section == .similar ? [.bestQuality] : [])
  }

  /// Measures every picture in the Similar Images sets (cached per file version) off the main thread.
  func measureSimilar() async {
    guard let t = tile(for: .similar) else { return }
    let urls = t.groups.flatMap { $0.items.map(\.url) }.filter { qualities[$0] == nil }
    guard !urls.isEmpty else { return }
    let found = await Task.detached(priority: .utility) { () -> [URL: ImageQuality] in
      var out: [URL: ImageQuality] = [:]
      for u in urls {
        if Task.isCancelled { break }
        if let q = ImageQualityCache.shared.quality(u) { out[u] = q }
      }
      return out
    }.value
    qualities.merge(found) { a, _ in a }
  }

  /// "Blur", "Noise" or "Blur and Noise" for a picture with visual flaws.
  func flawText(_ url: URL) -> String? {
    guard let f = qualities[url]?.flaws, !f.isEmpty else { return nil }
    return f.map(\.rawValue).joined(separator: " and ")
  }

  func selectSets(_ t: Tile, _ visible: [Int], _ rule: SetSelectionRule) {
    let sets = visible.map { t.groups[$0].items }
    let apply = { var sel = t.selected; selector.apply(rule, to: sets, selected: &sel); t.selected = sel }
    if rule == .all, sets.contains(where: { SetSelector.wouldSelectWholeSet($0, selected: t.selected, adding: $0.map(\.url)) }) {
      pendingWholeSet = apply
    } else {
      apply()
    }
  }

  /// What the Select menu shows: None, All, the rule the ticks match, or Manually.
  func selectWord(_ t: Tile, _ visible: [Int]) -> String {
    selector.state(of: visible.map { t.groups[$0].items }, selected: t.selected, rules: setRules)
  }

  /// A copy's tick in a set: ticking the last unticked copy asks first.
  func setCheckBox(_ t: Tile, _ g: ScanGroup, _ i: ScanItem) -> some View {
    Group {
      if let why = i.locked {
        Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 16).help(why).accessibilityLabel("\(i.name) is locked: \(why)")
      } else {
        CheckBox(state: t.selected.contains(i.url) ? .on : .off) {
          if !t.selected.contains(i.url), SetSelector.wouldSelectWholeSet(g.items, selected: t.selected, adding: [i.url]) {
            pendingWholeSet = { t.selected.insert(i.url) }
          } else {
            toggle(t, i.url)
          }
        }
        .accessibilityLabel("Select \(i.name)")
      }
    }
  }

  @ViewBuilder func setDetail(_ t: Tile) -> some View {
    let visible = visibleSets(t)
    if let n = chosenSet(t, visible), t.groups.indices.contains(n) {
      let g = t.groups[n]
      let focused = g.items.first { $0.url == focusedURL } ?? g.items.first
      let keep = section == .similar ? suggested(g) : nil
      // Live: "Select: None" 25 pt in and 30 pt down; the copies 22 pt under it, 58 pt cells on a 62 pt pitch;
      // the preview 16 pt right of them.
      VStack(alignment: .leading, spacing: 0) {
        ManagerSelectMenu(value: selectWord(t, visible)) {
          Button(SetSelectionRule.smartly.rawValue) { selectSets(t, visible, .smartly) }
          Button(SetSelectionRule.all.rawValue) { selectSets(t, visible, .all) }
          Button(SetSelectionRule.none.rawValue) { selectSets(t, visible, .none) }
          Section("Keep one copy, select the rest") {
            ForEach(setRules.filter { !$0.isMenuHead }, id: \.self) { r in Button(r.rawValue) { selectSets(t, visible, r) } }
          }
        }
        .accessibilityIdentifier("manager.select")
        .help(section == .similar ? "Smartly keeps the best picture in each set and selects the rest."
                                  : "Smartly keeps the copy most likely to be the original in each set and selects the rest.")
        .frame(height: 32)
        .padding(.leading, 25).padding(.top, 30)
        HStack(alignment: .top, spacing: 16) {
          copyStrip(t, g, focused: focused?.url, keep: keep).frame(width: 60)
          if let focused { CopyDetail(item: focused, home: home, suggested: focused.url == keep).id(focused.url) }
        }
        .padding(.leading, 26).padding(.top, 22)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else {
      Text("Choose a set to see its copies.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  func copyStrip(_ t: Tile, _ g: ScanGroup, focused: URL?, keep: URL?) -> some View {
    ScrollView(showsIndicators: false) {
      LazyVStack(spacing: 4) {
        ForEach(g.items) { i in
          let on = i.url == focused
          Button { focusedURL = i.url } label: {
            ClutterThumb(url: i.url, size: 46)
              .frame(width: 58, height: 58)
              .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? ManagerColor.accent : .clear, lineWidth: 2))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .overlay(alignment: .topLeading) { setCheckBox(t, g, i).padding(8) }
          .overlay(alignment: .topTrailing) {
            if i.url == keep {
              Circle().fill(Color(hex: 0x34C759)).frame(width: 10, height: 10).offset(x: -2, y: 2)
                .help("Suggested to keep: the sharpest, cleanest picture in this set.")
                .accessibilityLabel("Suggested to keep")
            }
          }
          .contextMenu { itemMenu(t, i) }
          .overlay(alignment: .bottom) {
            if let flaw = flawText(i.url) {
              Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Color(hex: 0xFF9500))
                .padding(3).background(Circle().fill(.white)).offset(y: -2)
                .help("Visual flaws: \(flaw)").accessibilityLabel("Visual flaws: \(flaw)")
            }
          }
          .accessibilityLabel("Show \(i.name)")
        }
      }
      .padding(1)
    }
    .accessibilityIdentifier("manager.copies")
  }

  // MARK: Downloads

  func groupedList(_ t: Tile) -> some View {
    List {
      ForEach(t.groups) { g in
        let rows = sorted(g.items.filter(matchesSearch))
        if !rows.isEmpty {
          Section {
            ForEach(rows) { i in fileRow(t, i, thumbnail: false) }
          } header: {
            HStack(spacing: 8) {
              groupBox(t, rows, label: "Select all in \(g.title)")
              Text(g.title)
              if section == .cloud { Text(g.detail).listCaption() }
              Spacer()
              SizeText(bytes: rows.reduce(0) { $0 + $1.size })
            }
          }
        }
      }
    }
    .listStyle(.inset)
    .accessibilityIdentifier("manager.files")
  }
}

// MARK: - Filters

extension SetSelectionRule {
  /// Smartly, Select All and Deselect All head the Select menu; the keep-one rules follow under a heading.
  var isMenuHead: Bool { self == .smartly || self == .all || self == .none }
}

extension ClutterReviewView {
  /// File kinds.
  enum ClutterKind: String, CaseIterable, Hashable {
    case applications = "Applications", archives = "Archives", audio = "Audio", documents = "Documents", other = "Other",
         pictures = "Pictures", videos = "Videos"

    static func of(_ i: ScanItem) -> ClutterKind {
      switch FileKind.of(i.url) {
      case .archive: .archives
      case .video: .videos
      case .audio: .audio
      case .image: .pictures
      case .document: .documents
      case .app: .applications
      case .other: .other
      }
    }

    /// Large Files has no Applications or Audio group; those files count as Other.
    var laof: ClutterKind { self == .applications || self == .audio ? .other : self }
    /// Large Files' group order (Archives, Videos, Other).
    static let laofOrder: [ClutterKind] = [.archives, .videos, .pictures, .documents, .other]

    var symbol: String {
      switch self {
      case .applications: "app"
      case .archives: "shippingbox"
      case .videos: "film"
      case .audio: "music.note"
      case .pictures: "photo"
      case .documents: "doc.richtext"
      case .other: "doc"
      }
    }
  }

  /// Huge takes gigabytes, Average hundreds of megabytes up to one (for example a 581 MB
  /// file is Average, 421 MB is Small), Small the rest.
  enum SizeBucket: String, CaseIterable, Hashable {
    case huge = "Huge", average = "Average", small = "Small"
    func contains(_ bytes: Int64) -> Bool {
      let mb: Int64 = 1_000_000
      switch self {
      case .huge: return bytes >= 1000 * mb
      case .average: return bytes >= 500 * mb && bytes < 1000 * mb
      case .small: return bytes < 500 * mb
      }
    }
  }

  /// Access-date ranges that do not overlap (the ranges add up to the total).
  enum AgeFilter: String, CaseIterable, Hashable {
    case oneYear = "1 Year Ago", sixMonths = "6 Months Ago", oneMonth = "1 Month Ago", oneWeek = "1 Week Ago", lastWeek = "Last Week"
    func matches(_ date: Date?, now: Date = Date()) -> Bool {
      guard let date else { return self == .oneYear }
      let days = now.timeIntervalSince(date) / 86400
      switch self {
      case .oneYear: return days >= 365
      case .sixMonths: return days >= 182 && days < 365
      case .oneMonth: return days >= 30 && days < 182
      case .oneWeek: return days >= 7 && days < 30
      case .lastWeek: return days < 7
      }
    }
  }

  enum FileFilter: Hashable {
    case all, selected, kind(ClutterKind), size(SizeBucket), age(AgeFilter)
    func matches(_ i: ScanItem, selected sel: Set<URL>) -> Bool {
      switch self {
      case .all: true
      case .selected: sel.contains(i.url)
      case .kind(let k): ClutterKind.of(i).laof == k
      case .size(let b): b.contains(i.size)
      case .age(let a): a.matches(ClutterReviewView.date(i))
      }
    }
  }
}

// MARK: - Breadcrumb

/// Parent folders from the home folder down ("royelia › Desktop › Shows"). Click to show the file in Finder.
private struct ClutterCrumb: View {
  let url: URL
  let home: URL

  static func text(_ url: URL, home: URL) -> String {
    let h = home.standardizedFileURL.pathComponents
    var parts = url.deletingLastPathComponent().standardizedFileURL.pathComponents
    if parts.starts(with: h), h.count > 1 { parts = Array(parts.dropFirst(h.count - 1)) } else { parts.removeAll { $0 == "/" } }
    return parts.joined(separator: " › ")
  }

  var body: some View {
    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
      Text(Self.text(url, home: home)).listCaption().lineLimit(1).truncationMode(.head).help(url.path)
    }
    .buttonStyle(.plain)
    .help("Show in Finder")
    .accessibilityLabel("Show \(url.lastPathComponent) in Finder")
  }
}

// MARK: - Thumbnails

/// QuickLook thumbnails, made off the main thread and kept in a small cache.
final class ClutterThumbLoader: @unchecked Sendable {
  static let shared = ClutterThumbLoader()
  private let cache: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>()
    c.countLimit = 600
    return c
  }()

  private func key(_ url: URL, _ size: CGFloat) -> NSString { "\(Int(size))|\(url.path)" as NSString }

  func cached(_ url: URL, size: CGFloat) -> NSImage? { cache.object(forKey: key(url, size)) }

  func load(_ url: URL, size: CGFloat, scale: CGFloat) async -> NSImage? {
    if let hit = cached(url, size: size) { return hit }
    if PhotoAsset.identifier(url) != nil {
      guard let image = await Task.detached(operation: { PhotoAsset.thumbnail(url, side: size * scale) }).value else { return nil }
      cache.setObject(image, forKey: key(url, size))
      return image
    }
    let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
    guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) else { return nil }
    let image = rep.nsImage
    cache.setObject(image, forKey: key(url, size))
    return image
  }
}

private struct ClutterThumb: View {
  let url: URL
  let size: CGFloat
  /// The box's height when it is not square.
  var height: CGFloat? = nil
  @State private var image: NSImage?
  @Environment(\.displayScale) private var scale

  init(url: URL, size: CGFloat, height: CGFloat? = nil) {
    self.url = url
    self.size = size
    self.height = height
    _image = State(initialValue: ClutterThumbLoader.shared.cached(url, size: size))
  }

  var body: some View {
    Group {
      if let image { Image(nsImage: image).resizable().scaledToFit() } else { FileIcon(url: url, size: min(size, height ?? size)) }
    }
    .frame(width: size, height: height ?? size)
    .accessibilityHidden(true)
    .task(id: url) {
      if let hit = ClutterThumbLoader.shared.cached(url, size: size) { image = hit; return }
      image = nil
      let s = scale
      if let img = await ClutterThumbLoader.shared.load(url, size: size, scale: s), !Task.isCancelled { image = img }
    }
  }
}

// MARK: - Copy details

private struct FileFacts: Equatable {
  var created: Date?
  var kind: String?
  var dimensions: String?
  var colorSpace: String?
  var profile: String?
  var duration: String?

  static func read(_ url: URL) async -> FileFacts {
    var f = await Task.detached(priority: .userInitiated) { () -> FileFacts in
      var f = FileFacts()
      let v = try? url.resourceValues(forKeys: [.creationDateKey, .localizedTypeDescriptionKey])
      f.created = v?.creationDate
      f.kind = v?.localizedTypeDescription
      if FileKind.of(url) == .image, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
         let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
        if let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int { f.dimensions = "\(w) × \(h)" }
        f.colorSpace = p[kCGImagePropertyColorModel] as? String
        f.profile = p[kCGImagePropertyProfileName] as? String
      }
      return f
    }.value
    if FileKind.of(url) == .video, let d = try? await AVURLAsset(url: url).load(.duration), d.seconds.isFinite, d.seconds > 0 {
      let fmt = DateComponentsFormatter()
      fmt.allowedUnits = d.seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
      fmt.zeroFormattingBehavior = .pad
      f.duration = fmt.string(from: d.seconds)
    }
    return f
  }
}

/// Large preview of one copy and a table of what it is.
private struct CopyDetail: View {
  let item: ScanItem
  let home: URL
  let suggested: Bool
  @State private var facts = FileFacts()

  var body: some View {
    // Live: the picture fitted in a box 324 pt tall reaching 40 pt from the edge; the name `semibold14` 9 pt
    // under it, the path 23 pt lower, then four facts on a 26 pt pitch with their values 94 pt in.
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        ClutterThumb(url: item.url, size: 404, height: 324).frame(maxWidth: .infinity, alignment: .center)
        HStack(spacing: 6) {
          Text(item.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(ManagerColor.ink)
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
          if suggested {
            Circle().fill(Color(hex: 0x34C759)).frame(width: 8, height: 8)
              .help("Suggested to keep: the largest file, so likely the best quality.").accessibilityLabel("Suggested to keep")
          }
        }
        .padding(.top, 9)
        ClutterCrumb(url: item.url, home: home).padding(.top, 4)
        VStack(alignment: .leading, spacing: 9) {
          row("Modified:", item.modified.map(Self.factDate))
          row("Created:", facts.created.map(Self.factDate))
          row("Size:", ByteFormat.string(item.size))
          row("File type:", Self.typeName(item.url) ?? facts.kind)
        }
        .padding(.top, 15)
      }
      .padding(.trailing, 40).padding(.bottom, 20)
    }
    .scrollIndicators(.never)
    .accessibilityIdentifier("manager.preview")
    .task(id: item.url) { facts = await FileFacts.read(item.url) }
  }

  /// The short type shown ("PNG", "JPG", "HEIF"), from the extension.
  static func typeName(_ url: URL) -> String? {
    let e = url.pathExtension.lowercased()
    switch e {
    case "": return nil
    case "jpeg", "jpg": return "JPG"
    case "heic", "heif": return "HEIF"
    case "tif", "tiff": return "TIFF"
    default: return e.uppercased()
    }
  }

  static func factDate(_ d: Date) -> String { d.formatted(.dateTime.day(.twoDigits).month(.abbreviated).year()) }

  func row(_ label: String, _ value: String?) -> some View {
    HStack(spacing: 0) {
      Text(label).font(.system(size: 13)).foregroundStyle(Color(hex: 0x8A8A8E)).frame(width: 94, alignment: .leading)
      Text(value ?? "–").font(.system(size: 13, weight: .semibold)).foregroundStyle(ManagerColor.ink).textSelection(.enabled)
    }
    .frame(height: 17)
  }
}
