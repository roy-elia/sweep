import SweepCore
import SwiftUI

/// Review panel: categories on the left, items on the right, one action at the bottom.
struct ManagerView: View {
  let flow: ModuleFlow
  @Bindable var tile: Tile
  let uninstaller: UninstallerModel
  var scheme: ColorScheme = .light

  enum Sort: String, CaseIterable { case size = "Size", name = "Name", date = "Date" }
  @State private var groupID: String?
  @State private var search = ""
  @State private var sort: Sort = .size

  var reviewable: [Tile] { flow.tiles.filter { !$0.isEmpty } }

  var body: some View {
    VStack(spacing: 0) {
      header
      if tile.action == .uninstaller {
        UninstallerScreen(model: uninstaller, focus: tile.id == "unused" ? Set(tile.items.map(\.url)) : nil)
      } else {
        HStack(spacing: 0) {
          sidebar.frame(width: 250)
          Divider()
          items.frame(maxWidth: .infinity)
        }
        footer
      }
    }
    .sweepManagerChrome(module: flow.module)
    .onAppear { groupID = tile.groups.first?.id }
    .onChange(of: tile.id) { groupID = tile.groups.first?.id }
  }

  var header: some View {
    ManagerHeader(title: "\(flow.module.title) Manager", back: { flow.closeManager() }) {
      if reviewable.count > 1 {
        Menu {
          Picker("", selection: Binding(get: { tile.id }, set: { id in if let t = reviewable.first(where: { $0.id == id }) { flow.managerTile = t } })) {
            ForEach(reviewable) { Text($0.title).tag($0.id) }
          }
          .pickerStyle(.inline).labelsHidden()
        } label: { ManagerValueLabel(name: "Show:", value: tile.title) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityIdentifier("manager.tilePicker")
      }
      if tile.action != .uninstaller {
        ManagerSearchField(text: $search)
        ManagerSortMenu(selection: $sort)
      }
    }
  }

  var currentGroup: ScanGroup? { tile.groups.first { $0.id == groupID } ?? tile.groups.first }

  var sidebar: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ManagerIntro(title: tile.title, text: tile.blurb, note: tile.note)
          .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
        ForEach(tile.groups) { g in
          HStack(spacing: 8) {
            groupCheck(g)
            VStack(alignment: .leading, spacing: 1) {
              Text(g.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
              Text(sizeText(g)).font(.system(size: 11)).foregroundStyle(ManagerColor.secondary)
            }
            Spacer(minLength: 4)
            ManagerBadge(text: sizeText(g))
          }
          .managerSelectableRow(g.id == (currentGroup?.id)) { groupID = g.id }
        }
      }
      .padding(10)
    }
    .managerArrowKeys(tile.groups.map(\.id), current: currentGroup?.id) { groupID = $0 }
  }

  func sizeText(_ g: ScanGroup) -> String {
    if case .bytes = tile.metric { return ByteFormat.string(g.size) }
    return "\(g.items.count) item\(g.items.count == 1 ? "" : "s")"
  }

  func groupCheck(_ g: ScanGroup) -> some View {
    let on = g.items.allSatisfy { tile.selected.contains($0.url) }
    let some = g.items.contains { tile.selected.contains($0.url) }
    return Button {
      for i in g.items { if on { tile.selected.remove(i.url) } else { tile.selected.insert(i.url) } }
    } label: {
      CheckBox(state: on ? .on : (some ? .mixed : .off)) {}.allowsHitTesting(false)
    }
    .buttonStyle(.plain)
    .disabled(!canSelect)
    .accessibilityLabel("Select all \(g.title)")
    .accessibilityValue(on ? "All selected" : (some ? "Some selected" : "None selected"))
  }

  var canSelect: Bool { ![.reveal, .openApps].contains(tile.action) }

  var visibleItems: [ScanItem] {
    var list = currentGroup?.items ?? []
    if !search.isEmpty { list = list.filter { label($0).localizedCaseInsensitiveContains(search) || $0.url.path.localizedCaseInsensitiveContains(search) } }
    switch sort {
    case .size: list.sort { $0.size > $1.size }
    case .name: list.sort { label($0).localizedCaseInsensitiveCompare(label($1)) == .orderedAscending }
    case .date: list.sort { ($0.modified ?? $0.accessed ?? .distantPast) > ($1.modified ?? $1.accessed ?? .distantPast) }
    }
    return list
  }

  func label(_ i: ScanItem) -> String {
    switch i.url.scheme {
    case "sweep-task": MaintenanceTask(rawValue: i.url.lastPathComponent)?.title ?? i.name
    case "sweep-tcc": i.note ?? i.name
    default: tile.action == .removeLoginItems ? (i.note ?? i.name) : i.name
    }
  }

  func detail(_ i: ScanItem) -> String {
    switch i.url.scheme {
    case "sweep-task": return [i.note, i.category.isEmpty ? nil : i.category].compactMap { $0 }.joined(separator: " · ")
    case "sweep-tcc": return i.url.lastPathComponent
    default:
      let loc = (i.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
      if tile.id == "threats" { return "\(i.category) · \(loc)" }
      return [i.note, loc].compactMap { $0 }.joined(separator: " · ")
    }
  }

  var items: some View {
    VStack(spacing: 0) {
      if let g = currentGroup {
        HStack {
          VStack(alignment: .leading, spacing: 14) {
            ManagerIntro(title: g.title, text: g.detail).frame(maxWidth: 520, alignment: .leading)
            if canSelect {
              let n = g.items.filter { tile.selected.contains($0.url) }.count
              ManagerSelectMenu(value: n == 0 ? "None" : n == g.items.count ? "All" : "Some") {
                Button("Select All") { g.items.forEach { tile.selected.insert($0.url) } }
                Button("Select None") { g.items.forEach { tile.selected.remove($0.url) } }
              }
              .accessibilityIdentifier("manager.selectMenu")
            }
          }
          Spacer()
        }
        .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 8)
      }
      List(visibleItems) { item in
        HStack(spacing: 10) {
          if canSelect {
            let on = tile.selected.contains(item.url)
            CheckBox(state: on ? .on : .off) { if on { tile.selected.remove(item.url) } else { tile.selected.insert(item.url) } }
              .accessibilityLabel("Select \(label(item))")
          }
          icon(item)
          VStack(alignment: .leading, spacing: 1) {
            Text(label(item)).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Text(detail(item)).listCaption().lineLimit(1).truncationMode(.middle)
          }
          Spacer()
          if item.size > 0 { SizeText(bytes: item.size) }
          if item.url.isFileURL {
            Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: { Image(systemName: "magnifyingglass") }
              .buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show \(label(item)) in Finder")
          }
          if tile.action == .openApps { Button("Open") { NSWorkspace.shared.open(item.url) } }
          Button { flow.ignoreItems(tile, [item.url]) } label: { Image(systemName: "eye.slash") }
            .buttonStyle(.borderless).help("Ignore: never show this again")
            .accessibilityLabel("Ignore \(label(item))")
        }
        .contextMenu {
          Button("Ignore \(label(item))") { flow.ignoreItems(tile, [item.url]) }
          if item.url.isFileURL {
            Button("Ignore Enclosing Folder") { flow.ignoreItems(tile, [item.url.deletingLastPathComponent()]) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
          }
        }
      }
      .listStyle(.inset)
      .overlay { if visibleItems.isEmpty { Text("Nothing here").foregroundStyle(.secondary) } }
    }
  }

  @ViewBuilder func icon(_ i: ScanItem) -> some View {
    if i.url.isFileURL { FileIcon(url: i.url, size: 22) }
    else if let t = MaintenanceTask(rawValue: i.url.lastPathComponent), i.url.scheme == "sweep-task" {
      Image(systemName: t.symbol).foregroundStyle(Palette.accentInk).frame(width: 22)
    } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: i.url.lastPathComponent) {
      FileIcon(url: app, size: 22)
    } else { Image(systemName: "app.dashed").frame(width: 22) }
  }

  var footer: some View {
    ManagerFooter(summary: summary) {
      if !tile.lastMoved.isEmpty { Button("Undo") { flow.undo(tile) }.managerSecondary().accessibilityIdentifier("manager.undo") }
      if !tile.selected.isEmpty {
        Button("Ignore Selected") { flow.ignoreItems(tile, Array(tile.selected)) }.managerSecondary().accessibilityIdentifier("manager.ignore")
      }
    } trailing: {
      if tile.action == .reveal {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(tile.items.map(\.url)) }.managerPrimary()
      } else if tile.action != .openApps {
        Button(tile.action == .trash ? "Move to Trash" : tile.actionTitle) {
          flow.managerTile = nil
          flow.perform([tile])
        }
        .managerPrimary().keyboardShortcut(.defaultAction).disabled(tile.selected.isEmpty).accessibilityIdentifier("manager.act")
      }
    }
  }

  var summary: String {
    let n = tile.selectedItems.count
    if n == 0 { return "Nothing selected" }
    if case .bytes = tile.metric { return "\(n) selected · \(ByteFormat.string(tile.selectedBytes))" }
    return "\(n) selected"
  }
}
