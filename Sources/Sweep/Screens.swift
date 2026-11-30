import SweepCore
import SwiftUI

struct StatsStrip: View {
  let stats: SystemStats
  var body: some View {
    GroupBox {
      HStack(spacing: 24) {
        Meter(title: "Disk", value: stats.diskUsedFraction, detail: "\(ByteFormat.string(stats.diskFree)) free of \(ByteFormat.string(stats.diskTotal))")
        Meter(title: "Memory", value: stats.memoryFraction, detail: "\(ByteFormat.string(stats.memoryUsed)) in use")
        Meter(title: "CPU", value: min(1, stats.cpuLoad), detail: "\(Int(min(1, stats.cpuLoad) * 100))% busy")
      }
      .padding(8)
    }
  }
}

struct Meter: View {
  let title: String, value: Double, detail: String
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.subheadline.weight(.semibold))
      ProgressView(value: value).tint(value > 0.9 ? .orange : Palette.accentInk)
      Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

struct UninstallerScreen: View {
  @Bindable var model: UninstallerModel
  /// Limit the list to these apps (Unused Apps); nil shows all.
  var focus: Set<URL>? = nil
  @State private var confirm: Bool? = nil

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        TextField("Search apps", text: $model.search).textFieldStyle(.roundedBorder).padding(10)
          .accessibilityIdentifier("uninstaller.search")
        List(model.filtered.filter { focus?.contains($0.url) ?? true }, selection: Binding(get: { model.current?.id }, set: { id in model.select(model.apps.first { $0.id == id }) })) { app in
          HStack(spacing: 10) {
            FileIcon(url: app.url, size: 24)
            VStack(alignment: .leading, spacing: 1) {
              Text(app.name).lineLimit(1)
              Text(app.version.isEmpty ? app.bundleID : "Version \(app.version)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            SizeText(bytes: app.size)
          }
          .tag(app.id)
        }
        .overlay { if model.loading && model.apps.isEmpty { ProgressView() } }
      }
      .frame(width: 280)
      Divider()
      detail.frame(maxWidth: .infinity)
    }
    .onAppear { if model.apps.isEmpty { model.load() } }
    .confirmationDialog(confirm == true ? "Remove \(model.current?.name ?? "")?" : "Reset \(model.current?.name ?? "")?",
                        isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
      Button(confirm == true ? "Move to Trash" : "Reset") { model.remove(keepApp: confirm != true); confirm = nil }
    } message: {
      Text(confirm == true ? "The app quits and moves to the Trash with its support files." : "The app stays; its settings and support files move to the Trash.")
    }
  }

  @ViewBuilder var detail: some View {
    if let app = model.current {
      ZStack(alignment: .bottom) {
        List {
          Section {
            HStack(spacing: 14) {
              FileIcon(url: app.url, size: 56)
              VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.title2.weight(.semibold))
                Text(app.bundleID).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if let used = app.lastUsed { Text("Last opened \(used.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary) }
              }
            }
            .padding(.vertical, 6)
            if let m = model.message { Label(m, systemImage: "info.circle").foregroundStyle(.secondary) }
          }
          Section("Support files (\(model.leftovers.count))") {
            if model.leftovers.isEmpty { Text("No support files found.").foregroundStyle(.secondary) }
            ForEach(model.leftovers) { item in
              ItemRow(item: item, isOn: model.selectedLeftovers.contains(item.url)) {
                if model.selectedLeftovers.contains(item.url) { model.selectedLeftovers.remove(item.url) } else { model.selectedLeftovers.insert(item.url) }
              }
            }
          }
          Color.clear.frame(height: 56).listRowSeparator(.hidden)
        }
        ActionBar(summary: "\(ByteFormat.string(model.removalBytes)) to free") {
          if !model.lastMoved.isEmpty { Button("Undo") { model.undo() } }
          Button("Reset") { confirm = false }.disabled(model.selectedLeftovers.isEmpty).accessibilityIdentifier("uninstaller.reset")
          Button("Uninstall") { confirm = true }.primaryAction().accessibilityIdentifier("uninstaller.remove")
        }
      }
    } else {
      VStack(spacing: 10) {
        if let m = model.message { Label(m, systemImage: "checkmark.circle").font(.headline) ; if !model.lastMoved.isEmpty { Button("Undo") { model.undo() } } }
        else { Text("Choose an app on the left.").foregroundStyle(.secondary) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

struct DiskMapScreen: View {
  @Bindable var model: DiskMapModel
  @State private var confirm: SizeNode?

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        ForEach(Array(model.path.enumerated()), id: \.offset) { i, n in
          if i > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
          Button(i == 0 ? n.url.path(percentEncoded: false).abbreviatingHome : n.name) { model.up(to: i) }.buttonStyle(.link)
        }
        Spacer()
        Button("Choose Folder…") {
          let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
          if p.runModal() == .OK, let u = p.url { model.scan(u) }
        }
        Button("Rescan") { model.scan() }.accessibilityIdentifier("space.rescan")
      }
      .padding(12)
      Divider()
      if model.loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
      else if let node = model.current { bars(node) }
      else { Text("Nothing measured yet.").foregroundStyle(.secondary) }
    }
    .confirmationDialog("Move \(confirm?.name ?? "") to the Trash?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
      Button("Move to Trash") { if let c = confirm { model.trash(c) }; confirm = nil }
    }
  }

  func bars(_ node: SizeNode) -> some View {
    let top = max(1, node.children.first?.size ?? 1)
    return List(node.children.prefix(200)) { child in
      HStack(spacing: 10) {
        FileIcon(url: child.url)
        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text(child.name).lineLimit(1).truncationMode(.middle)
            SpaceBadges(node: child)
            Spacer()
            SizeText(bytes: child.size)
          }
          GeometryReader { g in
            Capsule().fill(Palette.accent).frame(width: max(3, g.size.width * CGFloat(child.size) / CGFloat(top)))
          }
          .frame(height: 6)
          .accessibilityHidden(true)
        }
        if child.isFolder { Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true) }
      }
      .contentShape(Rectangle())
      .onTapGesture { model.open(child) }
      .contextMenu {
        if !child.isPurgeable {
          Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([child.url]) }
          Button("Move to Trash…") { confirm = child }.disabled(child.isProtected)
        }
      }
    }
  }
}

/// Small marks beside a Disk Map row: protected by macOS, in iCloud, or purgeable space.
struct SpaceBadges: View {
  let node: SizeNode
  var body: some View {
    HStack(spacing: 4) {
      if node.isProtected { badge("lock.fill", "Protected by macOS") }
      if node.isCloud { badge("icloud", "In iCloud: files not downloaded take no space here") }
      if node.isPurgeable { badge("arrow.triangle.2.circlepath", "Space macOS frees on its own when it needs room, such as local snapshots and caches") }
    }
  }

  func badge(_ symbol: String, _ text: String) -> some View {
    Image(systemName: symbol).font(.caption2).foregroundStyle(.secondary).help(text).accessibilityLabel(text)
  }
}
