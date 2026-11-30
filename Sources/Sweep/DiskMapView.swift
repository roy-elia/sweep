// Disk Map results: a bubble map.
//
// Host note: show `DiskMapResults(model:)` whenever `!model.path.isEmpty` (that is, once a scan has
// produced a tree and it is not loading). It draws no background of its own, so put it over the Disk Map
// module background. It reuses DiskMapModel's tree, `open`, `up(to:)` and `trash` (Trash, never delete),
// and asks before anything goes to the Trash.

import AppKit
import SweepCore
import SwiftUI

/// Cloud Files' map of one account (See All Files): Disk Map's layout
/// with the service's name over the list, a tick box and an "on this Mac / in the cloud" mark on every row,
/// the account's storage in the footer and Check & Unsync / Check & Remove in place of Check and Remove.
struct CloudMapContext {
  let provider: CloudProvider
  let account: String
  /// Bytes the account's files take, and the iCloud space left, for the footer bar.
  let used: Int64
  let quotaFree: Int64?
  /// Unsync (`false`) or remove (`true`) the files under the chosen entries.
  let perform: (_ nodes: [SizeNode], _ trash: Bool) -> Void
}

struct DiskMapResults: View {
  @Bindable var model: DiskMapModel
  var cloud: CloudMapContext? = nil

  @State private var hovered: URL?
  @State private var forward: [SizeNode] = []
  @State private var confirmOne: SizeNode?
  @State private var confirmChecked = false
  @State private var info: URL?

  private var current: SizeNode? { model.current }
  @State private var othersOpen = false

  /// The list runs largest first, then an "Other items" row that folds the
  /// 0 KB entries away, then the volume's purgeable space, greyed. The map draws the same entries and one
  /// small bubble for Other items; purgeable space gets no bubble.
  private var entries: [SizeNode] { (current?.children ?? []).filter { !$0.isPurgeable }.sorted { $0.size > $1.size } }
  /// Entries under this many bytes fold into Other items.
  private var otherLimit: Int64 {
    guard cloud != nil, let top = entries.first?.size else { return SizeNode.otherItemsLimit }
    return max(SizeNode.otherItemsLimit, Int64(Double(top) * SizeNode.cloudOtherShare))
  }
  private var children: [SizeNode] { entries.filter { $0.size >= otherLimit } }
  private var others: [SizeNode] { entries.filter { $0.size < otherLimit } }
  private var purgeable: [SizeNode] { (current?.children ?? []).filter(\.isPurgeable) }
  private var bubbles: [SizeNode] {
    guard let c = current, !others.isEmpty else { return children }
    return (children + [SizeNode.otherItems(others, in: c.url)]).sorted { $0.size > $1.size }
  }
  /// The ticked entries from every folder (the selection is kept while moving between folders).
  private var checkedNodes: [SizeNode] { model.selection.items }
  private var checkedBytes: Int64 { model.selection.bytes }
  private var noneChecked: Bool { model.selection.isEmpty }
  /// Something chosen has a copy on this Mac to unsync (files only in the cloud have none).
  private var canUnsync: Bool { CloudTree.files(under: checkedNodes).contains { !$0.isCloud } }

  var body: some View {
    ZStack {
      if confirmChecked {
        removalPanel.transition(.opacity.combined(with: .scale(scale: 0.96)))
      } else {
        mapBody.transition(.opacity)
      }
    }
    .animation(Motion.panel, value: confirmChecked)
  }

  private var mapBody: some View {
    VStack(spacing: 14) {
      if cloud == nil { topBar }
      pathBar
      HStack(alignment: .top, spacing: 18) {
        listPanel.frame(width: 380)
        SpaceBubbleMap(
          parent: current, nodes: bubbles, hovered: $hovered,
          open: { drill($0) }, trash: { confirmOne = $0 }, blue: cloud != nil,
          selection: model.selection, toggle: { toggle($0) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      footer
    }
    .padding(.horizontal, 18)
    .padding(.bottom, 16)
    .foregroundStyle(.primary)
    .onChange(of: current?.url) { hovered = nil; othersOpen = false }
    .overlay { if cloud == nil, let run = model.removal { DiskMapRemovalPanel(model: model, run: run) } }
    .confirmationDialog(
      "Move \(confirmOne?.name ?? "") to the Trash?",
      isPresented: Binding(get: { confirmOne != nil }, set: { if !$0 { confirmOne = nil } })
    ) {
      Button("Move to Trash") { if let c = confirmOne { model.trash(c) }; confirmOne = nil }
    }
  }

  // MARK: Review before removal

  /// A frosted panel with a close button, the emblem on the left, "Review files before
  /// removal", one row per chosen item (tick, icon, name, volume, size) and a footer with the pink Remove.
  /// Unticking a row here keeps it; nothing moves until Remove, and what moves goes to the Trash.
  @State private var reviewSet: [SizeNode] = []
  /// The cloud review removes (true) or unsyncs (false).
  @State private var reviewTrash = false

  private var removalPanel: some View {
    let keep = reviewSet.filter { model.selection.isCovered($0.url) }
    let bytes = keep.reduce(0) { $0 + $1.size }
    let volume = cloud?.account ?? FileManager.default.displayName(atPath: model.root.path)
    let heading = cloud == nil ? "Check files before removing" : reviewTrash ? "Check cloud files before removing" : "Check cloud files before unsyncing"
    return HStack(spacing: 48) {
      Emblem(module: cloud == nil ? .diskMap : .cloudFiles, size: 190)
      VStack(alignment: .leading, spacing: 18) {
        Text(heading).font(.system(size: 26, weight: .regular)).foregroundStyle(.primary)
          .accessibilityAddTraits(.isHeader)
        if cloud != nil {
          let mac = Host.current().localizedName ?? "this Mac"
          Text(reviewTrash ? "These files are deleted from \(mac) and from the cloud account."
                           : "These files will be deleted from \(mac) but stay in cloud storage.")
            .font(.system(size: 13)).softWhite(0.75).fixedSize(horizontal: false, vertical: true)
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            ForEach(reviewSet, id: \.url) { n in
              HStack(spacing: 12) {
                Button { reviewToggle(n) } label: {
                  Image(systemName: model.selection.isCovered(n.url) ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16)).foregroundStyle(.primary)
                }
                .buttonStyle(.plain).accessibilityLabel(cloud != nil && !reviewTrash ? "Unsync \(n.name)" : "Remove \(n.name)")
                .accessibilityValue(model.selection.isCovered(n.url) ? "selected" : "not selected")
                FileIcon(url: n.url, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                  Text(n.name).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                  Text(volume).font(.system(size: 12)).softWhite(0.7)
                }
                Spacer(minLength: 12)
                Text(ByteFormat.string(n.size)).font(.system(size: 13)).softWhite(0.85).monospacedDigit()
              }
            }
          }
        }
        .frame(maxHeight: 240)
      }
      .frame(maxWidth: 440, alignment: .leading)
    }
    .foregroundStyle(.primary)
    .padding(40)
    .actionPanel(cloud == nil ? .diskMap : .cloudFiles)
    .overlay(alignment: .topLeading) {
      Button { confirmChecked = false } label: {
        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.85))
          .frame(width: 26, height: 26).background(Color.ink(0.14), in: Circle())
      }
      .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
      .padding(.leading, ActionPanel.inset.leading + 16).padding(.top, ActionPanel.inset.top + 16)
    }
    .overlay(alignment: .bottomTrailing) {
      HStack(spacing: 12) {
        Image(systemName: "info.circle").font(.system(size: 14)).opacity(0.8).accessibilityHidden(true)
        Text(keep.isEmpty ? "Nothing selected" : "\(keep.count) Item\(keep.count == 1 ? "" : "s") selected")
          .font(.system(size: 13, weight: .semibold))
        Rectangle().fill(Color.ink(0.4)).frame(width: 1, height: 14)
        Text(ByteFormat.string(bytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
        Button {
          // Disk Map: removed items leave the selection as they go; what fails stays ticked (DiskMapRemoval.swift).
          if let cloud { cloud.perform(keep, reviewTrash); model.selection.removeAll() } else { model.remove(keep) }
          confirmChecked = false
        } label: {
          Text(cloud != nil && !reviewTrash ? "Unsync" : "Remove").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 16).frame(height: 30)
            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(keep.isEmpty ? 0.4 : 1)
        }
        .buttonStyle(.plain).disabled(keep.isEmpty)
        .accessibilityIdentifier("space.remove")
      }
      .foregroundStyle(.primary)
      .padding(.trailing, ActionPanel.inset.trailing + ActionPanel.controlInset)
      .padding(.bottom, ActionPanel.inset.bottom + ActionPanel.controlInset)
    }
  }

  // MARK: Navigation

  private func drill(_ node: SizeNode) {
    guard node.isFolder, !node.isPurgeable else { return }
    forward = []
    withAnimation(.timingCurve(0.4, 0.6, 0, 1, duration: 0.7)) { model.open(node) }
  }

  private func back() {
    guard model.path.count > 1, let last = model.path.last else { return }
    forward.append(last)
    model.up(to: model.path.count - 2)
  }

  private func goForward() {
    guard let next = forward.popLast() else { return }
    model.path.append(next)
  }

  // MARK: Top

  private var topBar: some View {
    // Start Over lives in the window's title strip, next to the module name.
    EmptyView()
  }

  private var pathBar: some View {
    ZStack {
      HStack(spacing: 6) {
        navButton("chevron.left", enabled: model.path.count > 1, help: "Back", action: back)
        navButton("chevron.right", enabled: !forward.isEmpty, help: "Forward", action: goForward)
        Spacer()
      }
      if let c = current {
        HStack(spacing: 6) {
          if let cloud, model.path.count == 1 {
            // Live: the account's email at the top of the map.
            Text(cloud.account).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
          } else {
            FileIcon(url: c.url, size: 16)
            Text(displayName(c)).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
          }
        }
        .padding(.horizontal, 90)
        .help(c.url.path(percentEncoded: false))
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 48)
    .background(glassPanel(16))
  }

  private func navButton(_ symbol: String, enabled: Bool, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      // A 24 pt ghost tile behind each arrow, shown whether or not the arrow can go anywhere.
      Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.primary.opacity(enabled ? 0.9 : 0.45))
        .frame(width: 24, height: 24)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .help(help)
    .accessibilityLabel(help)
  }

  // MARK: List

  private var listPanel: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let c = current {
        HStack(spacing: 14) {
          if let cloud, model.path.count == 1 { CloudServiceIcon(provider: cloud.provider, size: 46) } else { FileIcon(url: c.url, size: 46) }
          VStack(alignment: .leading, spacing: 4) {
            Text(displayName(c)).font(.system(size: 16, weight: .medium)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 8) {
              Text(ByteFormat.string(c.size))
              Rectangle().fill(Color.ink(0.5)).frame(width: 1, height: 12)
              Text("\(Self.compactCount(Self.itemCount(c))) items")
            }
            .font(.system(size: 13, weight: .medium)).opacity(0.75)
          }
        }
        .padding(.horizontal, 18).padding(.top, 20)

        HStack(spacing: 6) {
          Text("Select:").font(.system(size: 14, weight: .semibold))
          Menu {
            Button("All") { for n in entries where Self.tickable(n, cloudMap: cloud != nil) { model.selection.select(n) } }
            Button("None") { model.selection.removeAll() }
          } label: {
            HStack(spacing: 4) {
              Text(selectLabel)
              Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 14, weight: .medium)).opacity(0.8)
          }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 8)

        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(children) { row($0) }
            if !others.isEmpty {
              otherItemsRow
              if othersOpen { ForEach(others) { row($0) } }
            }
            ForEach(purgeable) { row($0) }
          }
          .padding(.horizontal, 8).padding(.bottom, 10)
        }
        .scrollIndicators(.never)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .background(glassPanel(18))
  }

  private func row(_ n: SizeNode) -> some View {
    let lit = hovered == n.url
    let state = model.selection.state(n)
    let isChecked = state == .all
    return HStack(spacing: 12) {
      if cloud != nil {
        // The cloud map: a tick box where Disk Map has its ⓘ.
        Button { toggle(n) } label: {
          Image(systemName: isChecked ? "checkmark.square.fill" : state == .partial ? "minus.square.fill" : "square").font(.system(size: 16))
            .foregroundStyle(state != .none ? Palette.accentInk : Color.ink(0.7))
            .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isChecked ? "Deselect \(n.name)" : "Select \(n.name)")
        .accessibilityValue(state == .partial ? "partly selected" : "")
      } else {
      Button { info = n.url } label: {
        Image(systemName: "info").font(.system(size: 10, weight: .bold))
          .frame(width: 18, height: 18)
          .background(Color.ink(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
      }
      .buttonStyle(.plain)
      .help("Info")
      .accessibilityLabel("Info about \(n.name)")
      .popover(isPresented: Binding(get: { info == n.url }, set: { if !$0 { info = nil } }), arrowEdge: .trailing) {
        SpaceInfoCard(node: n).padding(14).frame(width: 260)
      }
      }
      SpaceNodeIcon(node: n, size: 30)
      Text(n.name).font(.system(size: 15, weight: .medium)).lineLimit(1).truncationMode(.middle)
        .opacity(n.isPurgeable ? 0.5 : 1)
      if !n.isPurgeable && cloud == nil { SpaceBadges(node: n) }
      Spacer(minLength: 6)
      if cloud != nil {
        let help = n.isCloud ? "Cloud files" : "Files downloaded to this Mac"
        Image(systemName: n.isCloud ? "cloud.fill" : "laptopcomputer").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.6))
          .help(help).accessibilityLabel(help)
      } else if Self.tickable(n, cloudMap: false) && (lit || state != .none) {
        Button { toggle(n) } label: {
          Image(systemName: isChecked ? "checkmark.circle.fill" : state == .partial ? "minus.circle.fill" : "circle")
            .font(.system(size: 16)).foregroundStyle(state != .none ? Palette.accentInk : Color.ink(0.7))
        }
        .buttonStyle(.plain)
        .help(state == .partial ? "Some items inside are selected" : isChecked ? "Selected: \(ByteFormat.string(n.size))" : "Select")
        .accessibilityLabel(isChecked ? "Deselect \(n.name)" : "Select \(n.name)")
        .accessibilityValue(state == .partial ? "partly selected" : "")
      } else if n.isCloud && !n.isOtherItems && lit {
        // Files only in the cloud are left to Cloud Files.
        Image(systemName: "lock.fill").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.6))
          .help(Self.cloudLockReason).accessibilityLabel(Self.cloudLockReason)
      }
      Text(ByteFormat.string(n.size)).font(.system(size: 13, weight: .medium)).monospacedDigit().opacity(0.85)
    }
    .padding(.horizontal, 10)
    // Rows sit on a 44 pt pitch (42 pt row, 2 pt apart).
    .frame(height: 42)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.ink(lit ? 0.16 : 0)))
    .contentShape(Rectangle())
    .onHover { inside in
      if inside { hovered = n.url } else if hovered == n.url { hovered = nil }
    }
    .onTapGesture { n.isFolder ? drill(n) : toggle(n) }
    .contextMenu { nodeMenu(n) }
    .animation(.easeInOut(duration: 0.3), value: lit)
  }

  /// A disclosure chevron where the ⓘ sits, "Other items" and the group's size; it opens
  /// in place to list the 0 KB entries.
  private var otherItemsRow: some View {
    Button { withAnimation(.easeOut(duration: 0.15)) { othersOpen.toggle() } } label: {
      HStack(spacing: 12) {
        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
          .rotationEffect(.degrees(othersOpen ? 90 : 0))
          .frame(width: 18, height: 18)
        Text("Other items").font(.system(size: 15, weight: .medium)).opacity(0.85)
        Spacer(minLength: 6)
        Text(ByteFormat.string(others.reduce(0) { $0 + $1.size })).font(.system(size: 13, weight: .medium)).monospacedDigit().opacity(0.85)
      }
      .padding(.horizontal, 10)
      .frame(height: 42)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Other items")
    .accessibilityValue(othersOpen ? "expanded" : "collapsed")
  }

  @ViewBuilder private func nodeMenu(_ n: SizeNode) -> some View {
    if !n.isPurgeable {
      if n.isFolder { Button("Open") { drill(n) } }
      // Files only in the cloud have nothing local to preview; opening them would start a download.
      Button("Quick Look") { QuickLookPanel.shared.show([n.url]) }.disabled(n.isCloud || n.isOtherItems)
      if Self.removable(n) && !n.isOtherItems {
        Button(model.selection.isCovered(n.url) ? "Deselect" : "Select") { toggle(n) }
      }
      Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([n.url]) }
      // On the cloud map removal goes through Check & Remove, which says it deletes from the cloud too.
      if cloud == nil { Button("Move to Trash…") { confirmOne = n }.disabled(n.isProtected || n.isCloud) }
    }
  }

  private func toggle(_ n: SizeNode) {
    guard Self.tickable(n, cloudMap: cloud != nil) else { return }
    model.selection.toggle(n, ancestors: model.path)
  }

  /// In the review panel every row is one ticked entry, so it unticks (or ticks again) on its own.
  private func reviewToggle(_ n: SizeNode) {
    if model.selection.isCovered(n.url) { model.selection.deselect(n, ancestors: []) } else { model.selection.select(n) }
  }

  /// The Select menu's title for the open folder: None, All, or how many entries are ticked overall.
  private var selectLabel: String {
    let removable = entries.filter(Self.removable)
    if noneChecked { return "None" }
    if !removable.isEmpty, removable.allSatisfy({ model.selection.isCovered($0.url) }) { return "All" }
    return "\(model.selection.count)"
  }

  // MARK: Footer

  private var footer: some View {
    HStack(alignment: .center, spacing: 0) {
      Group {
        if let cloud { CloudUsage(provider: cloud.provider, used: cloud.used, free: cloud.quotaFree) } else { VolumeUsage(url: model.root, selected: checkedBytes) }
      }
      .frame(width: 380)
      Spacer()
      HStack(spacing: 10) {
        Image(systemName: "info.circle.fill").symbolRenderingMode(.hierarchical).font(.system(size: 15)).opacity(0.8)
          .help("Counts items in every selected folder.")
        Text(noneChecked ? "Nothing selected" : "\(model.selection.count) Item\(model.selection.count == 1 ? "" : "s") selected")
          .font(.system(size: 15, weight: .semibold))
        Rectangle().fill(Color.ink(0.4)).frame(width: 1, height: 18)
        Text(checkedBytes == 0 ? "0 KB" : ByteFormat.string(checkedBytes)).font(.system(size: 15, weight: .semibold)).monospacedDigit()
      }
      Spacer()
      if cloud != nil {
        // Files on this Mac can be unsynced (kept in the cloud) or removed (deleted from the cloud too).
        Button { reviewTrash = true; reviewSet = checkedNodes; confirmChecked = true } label: {
          Text("Check & Remove").font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary.opacity(noneChecked ? 0.4 : 0.9))
            .padding(.horizontal, 16).frame(height: 38)
            .background(Color.ink(0.1), in: Capsule())
        }
        .buttonStyle(.plain).disabled(noneChecked).padding(.trailing, 10)
        .accessibilityIdentifier("cloud.reviewRemove")
      }
      Button { reviewTrash = false; reviewSet = checkedNodes; confirmChecked = true } label: {
        Text(cloud == nil ? "Check and Remove" : "Check & Unsync").font(.system(size: 14, weight: .semibold))
          // A 163 × 39 pt rounded rectangle in the managers' magenta; disabled it reads #651886 with #945EAB text.
          .padding(.horizontal, 18).frame(height: 39)
          .foregroundStyle(Palette.onAccent.opacity(noneChecked ? 0.6 : 1))
          .background(
            RoundedRectangle(cornerRadius: ManagerMetrics.primaryRadius, style: .continuous)
              .fill(Palette.accent)
              .opacity(noneChecked ? 0.6 : 1)
          )
      }
      .buttonStyle(.plain)
      .disabled(noneChecked || (cloud != nil && !canUnsync))
      .accessibilityIdentifier("space.reviewRemove")
    }
    .frame(height: 50)
  }

  // MARK: Helpers

  private func glassPanel(_ radius: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
      .fill(Color.ink(0.07))
      .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.ink(0.08), lineWidth: 1))
  }

  private func displayName(_ n: SizeNode) -> String {
    n.url.path == "/" || n.url.pathComponents.count <= 3 && n.url.path.hasPrefix("/Volumes")
      ? FileManager.default.displayName(atPath: n.url.path) : n.name
  }

  static func removable(_ n: SizeNode) -> Bool { !n.isProtected && !n.isPurgeable }
  /// Can be ticked: removable, not the "Other items" group, and (outside Cloud Files' map) not only in the cloud.
  static func tickable(_ n: SizeNode, cloudMap: Bool) -> Bool { removable(n) && !n.isOtherItems && (cloudMap || !n.isCloud) }
  static let cloudLockReason = "This item lives only in the cloud. Use Cloud Files to manage it."

  /// Items measured under a node (the scan only walks a few levels, so this is a floor, not a census).
  static func itemCount(_ n: SizeNode) -> Int { n.children.reduce(n.children.count) { $0 + itemCount($1) } }

  static func compactCount(_ n: Int) -> String {
    switch n {
    case 1_000_000...: return "\(n / 1_000_000)M"
    case 1_000...: return "\(n / 1_000)K"
    default: return "\(n)"
    }
  }
}

// MARK: Bubble map

struct SpaceBubbleMap: View {
  let parent: SizeNode?
  let nodes: [SizeNode]
  @Binding var hovered: URL?
  let open: (SizeNode) -> Void
  let trash: (SizeNode) -> Void
  /// Cloud Files' map draws its bubbles in the module's blue.
  var blue = false
  /// What is ticked, and how to tick a bubble: a tick sits on the bubble's rim, shown on hover or once ticked.
  var selection = DiskMapSelection()
  var toggle: ((SizeNode) -> Void)? = nil

  @State private var packed: [CirclePack.Circle] = []
  @State private var packedNodes: [SizeNode] = []
  @State private var appeared = false

  static let maxBubbles = 40
  /// Disk Map layout: a bubble's radius follows size^0.3 of
  /// the largest one's, never under 0.19 of it, and neighbours sit 0.21 of the largest radius apart.
  static let exponent = 0.3
  static let minimumRadius = 0.19
  static let gap: CGFloat = 0.21
  private var key: String { (parent?.url.path ?? "") + "#\(nodes.count)#\(nodes.first?.size ?? 0)" }

  /// The packing for these nodes, computed straight away so the first frame (and a snapshot) already has it.
  private static func layout(_ nodes: [SizeNode]) -> ([SizeNode], [CirclePack.Circle]) {
    let shown = Array(nodes.prefix(maxBubbles))
    let top = Double(max(1, shown.first?.size ?? 1))
    let radii = shown.map { CGFloat(max(minimumRadius, pow(Double(max(0, $0.size)) / top, exponent))) }
    return (shown, CirclePack.pack(radii, gap: gap))
  }

  var body: some View {
    GeometryReader { geo in
      let (packedNodes, packed) = self.packedNodes.isEmpty ? Self.layout(nodes) : (self.packedNodes, self.packed)
      let fit = CirclePack.fit(packed, in: geo.size, inset: 12)
      ZStack(alignment: .topLeading) {
        ForEach(Array(zip(packedNodes.indices, packedNodes)), id: \.1.id) { i, n in
          if i < fit.count {
            let c = fit[i]
            bubble(n, radius: c.r, lit: hovered == n.url)
              .scaleEffect(appeared || Entrance.settled ? 1 : 0.2)
              .opacity(appeared || Entrance.settled ? 1 : 0)
              .animation(.spring(response: 0.55, dampingFraction: 0.68).delay(Double(min(i, 20)) * 0.018), value: appeared)
              .position(x: c.x, y: c.y)
          }
        }
        if let h = hovered, let i = packedNodes.firstIndex(where: { $0.url == h }), i < fit.count {
          let c = fit[i]
          let w: CGFloat = 250
          let right = c.x + c.r + 14 + w <= geo.size.width + 40
          SpaceTooltip(node: packedNodes[i], pointsLeft: right)
            .frame(width: w)
            .fixedSize(horizontal: false, vertical: true)
            .position(x: right ? c.x + c.r + 10 + w / 2 : c.x - c.r - 10 - w / 2, y: c.y)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
    .task(id: key) {
      // Area follows size; the tiniest items still get a dot you can see and hover.
      let (shown, circles) = Self.layout(nodes)
      var t = Transaction(); t.disablesAnimations = true
      withTransaction(t) {
        appeared = false
        packedNodes = shown
        packed = circles
      }
      try? await Task.sleep(for: .milliseconds(30))
      appeared = true
    }
  }

  private func bubble(_ n: SizeNode, radius r: CGFloat, lit: Bool) -> some View {
    ZStack {
      let tint = blue ? Module.cloudFiles.theme.accent : Palette.accent
      Circle().fill(LinearGradient(colors: [tint.opacity(0.10), tint.opacity(lit ? 0.30 : 0.22)], startPoint: .top, endPoint: .bottom))
      Circle().strokeBorder(tint.opacity(0.65), lineWidth: 1)
      if lit {
        Circle().stroke(tint, lineWidth: 3)
      }
      label(n, r: r)
    }
    .frame(width: r * 2, height: r * 2)
    .overlay(alignment: .topTrailing) { tick(n, radius: r, lit: lit) }
    .brightness(lit ? 0.05 : 0)
    .contentShape(Circle())
    .onHover { inside in
      withAnimation(.easeOut(duration: 0.12)) {
        if inside { hovered = n.url } else if hovered == n.url { hovered = nil }
      }
    }
    .onTapGesture { if n.isFolder { open(n) } else if DiskMapResults.tickable(n, cloudMap: blue) { toggle?(n) } }
    .contextMenu {
      if !n.isPurgeable && !n.isOtherItems {
        if n.isFolder { Button("Open") { open(n) } }
        Button("Quick Look") { QuickLookPanel.shared.show([n.url]) }.disabled(n.isCloud)
        if let toggle, DiskMapResults.tickable(n, cloudMap: blue) {
          Button(selection.isCovered(n.url) ? "Deselect" : "Select") { toggle(n) }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([n.url]) }
        Button("Move to Trash…") { trash(n) }.disabled(n.isProtected || (!blue && n.isCloud))
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(n.name), \(ByteFormat.string(n.size))")
    .accessibilityAddTraits(n.isFolder ? .isButton : [])
  }

  /// The tick on a bubble: a circle at the upper right (on the rim, 45° up), filled once ticked, a dash when
  /// only some of the folder's contents are ticked.
  @ViewBuilder private func tick(_ n: SizeNode, radius r: CGFloat, lit: Bool) -> some View {
    let state = selection.state(n)
    if let toggle, DiskMapResults.tickable(n, cloudMap: blue), lit || state != .none, r >= 12 {
      let inset = r * (1 - 0.7071) - 9
      Button { toggle(n) } label: {
        Image(systemName: state == .all ? "checkmark.circle.fill" : state == .partial ? "minus.circle.fill" : "circle")
          .font(.system(size: 18)).foregroundStyle(state != .none ? Palette.accentInk : Color.ink(0.85))
          .background(Circle().fill(Color.black.opacity(0.35)))
      }
      .buttonStyle(.plain)
      .offset(x: -inset, y: inset)
      .help(state == .all ? "Selected: \(ByteFormat.string(n.size))" : state == .partial ? "Some items inside are selected" : "Select")
      .accessibilityLabel(state == .all ? "Deselect \(n.name)" : "Select \(n.name)")
    }
  }

  /// Labels: name and size from about 70 pt radius (13–17 pt semibold, scaling with the bubble), the
  /// name alone from 33 pt, the folder icon alone below that.
  @ViewBuilder private func label(_ n: SizeNode, r: CGFloat) -> some View {
    let font = Font.system(size: min(17, max(11, 9 + r * 0.06)), weight: .semibold)
    if r >= 70 {
      VStack(spacing: r * 0.12) {
        SpaceNodeIcon(node: n, size: min(116, r * 0.74))
        VStack(spacing: 0) {
          Text(n.name).lineLimit(1).truncationMode(.middle)
          Text(ByteFormat.string(n.size)).monospacedDigit()
        }
        .font(font).foregroundStyle(.primary.opacity(0.9))
        .multilineTextAlignment(.center)
        .frame(maxWidth: r * 1.5)
      }
      .offset(y: r * 0.08)
    } else if r >= 33 {
      VStack(spacing: r * 0.12) {
        SpaceNodeIcon(node: n, size: r * 0.74)
        Text(n.name).lineLimit(1).truncationMode(.middle).font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.primary.opacity(0.9)).frame(maxWidth: r * 1.6)
      }
      .offset(y: r * 0.08)
    } else {
      SpaceNodeIcon(node: n, size: r * 0.9)
    }
  }
}

/// The dark tooltip beside a hovered bubble.
struct SpaceTooltip: View {
  let node: SizeNode
  var pointsLeft = true

  var body: some View {
    SpaceInfoCard(node: node)
      .padding(.horizontal, 14).padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.card))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.hairline, lineWidth: 1))
      .overlay(alignment: pointsLeft ? .leading : .trailing) {
        Image(systemName: pointsLeft ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill")
          .font(.system(size: 12)).foregroundStyle(Palette.card)
          .offset(x: pointsLeft ? -9 : 9)
      }
      .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
  }
}

/// Name, kind, size and date: shared by the tooltip and the ⓘ popover.
struct SpaceInfoCard: View {
  let node: SizeNode

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(node.name).font(.system(size: 14, weight: .bold)).lineLimit(1).truncationMode(.middle)
      Text(kind).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(hex: 0xF5B83D))
      Text(sizeLine).font(.system(size: 13)).opacity(0.85)
      if let d = modified {
        Text("Modified: \(d.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 13)).opacity(0.85)
      }
    }
    .foregroundStyle(.primary)
  }

  private var kind: String {
    if node.isPurgeable { return "Purgeable Space" }
    if node.isOtherItems { return "\(node.children.count) small item\(node.children.count == 1 ? "" : "s")" }
    if node.isProtected { return node.isFolder ? "System folder" : "System file" }
    if node.isCloud { return "In iCloud" }
    return node.isFolder ? "Folder" : "File"
  }

  private var sizeLine: String {
    let s = "Size: \(ByteFormat.string(node.size))"
    guard node.isFolder, !node.children.isEmpty else { return s }
    return s + "  |  \(DiskMapResults.compactCount(DiskMapResults.itemCount(node))) items"
  }

  private var modified: Date? {
    node.isPurgeable || node.isOtherItems ? nil : (try? node.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
  }
}

/// "Macintosh HD   210 GB of 245 GB used" over a bar in parts: used, purgeable (dimmer), the ticked items
/// (pink, inside the used part) and free, each with its own tooltip.
struct VolumeUsage: View {
  let url: URL
  /// Bytes ticked on the map, drawn as a part of the used space.
  var selected: Int64 = 0

  static func gb(_ b: Int64) -> String {
    let f = ByteCountFormatter(); f.countStyle = .file; f.allowedUnits = [.useGB, .useTB]
    f.isAdaptive = false
    return f.string(fromByteCount: b)
  }

  var body: some View {
    let v = try? url.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                              .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
    let total = Int64(v?.volumeTotalCapacity ?? 0)
    let free = v?.volumeAvailableCapacityForImportantUsage ?? 0
    let used = max(0, total - free)
    let strictFree = Int64(v?.volumeAvailableCapacity ?? Int(free))
    let parts = VolumeBarParts(total: total, used: used, purgeable: max(0, free - strictFree), selected: selected)
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(v?.volumeLocalizedName ?? "Disk").font(.system(size: 15, weight: .semibold))
        Spacer()
        if total > 0 {
          Text("\(Self.gb(used)) of \(Self.gb(total)) used").font(.system(size: 14, weight: .medium)).opacity(0.75)
        }
      }
      GeometryReader { g in
        let w = g.size.width
        ZStack(alignment: .leading) {
          Capsule().fill(Color.ink(0.15)).help(parts.tip("Free", parts.free))
          HStack(spacing: 0) {
            Rectangle().fill(Color.ink(0.9)).frame(width: w * parts.share(parts.used - parts.selected))
              .help(parts.tip("Used", parts.used))
            Rectangle().fill(Palette.accentInk).frame(width: w * parts.share(parts.selected))
              .help(parts.tip("Selected", parts.selected))
            Rectangle().fill(Color.ink(0.45)).frame(width: w * parts.share(parts.purgeable))
              .help(parts.tip("Purgeable", parts.purgeable))
          }
          .clipShape(Capsule())
        }
      }
      .frame(height: 5)
      .accessibilityHidden(true)
    }
    .accessibilityElement(children: .combine)
  }
}

/// The parts of a storage bar. `used` does not include purgeable space; `selected` is a part of `used`.
struct VolumeBarParts {
  let total: Int64
  let used: Int64
  let purgeable: Int64
  let selected: Int64

  init(total: Int64, used: Int64, purgeable: Int64, selected: Int64) {
    self.total = max(0, total)
    self.used = min(max(0, used), self.total)
    self.purgeable = min(max(0, purgeable), self.total - self.used)
    self.selected = min(max(0, selected), self.used)
  }
  var free: Int64 { max(0, total - used - purgeable) }
  func share(_ b: Int64) -> CGFloat { total > 0 ? CGFloat(Double(max(0, b)) / Double(total)) : 0 }
  /// "Used: 120 GB (49% of total)".
  func tip(_ title: String, _ b: Int64) -> String {
    let pct = total > 0 ? Int((Double(b) / Double(total) * 100).rounded()) : 0
    return "\(title): \(ByteFormat.string(b)) (\(pct)% of total)"
  }
}

// MARK: Circle packing

/// Greedy circle packing: biggest first, each next circle placed tangent to two placed ones (or one,
/// as a fallback) at the free spot nearest the middle. Fine for the ≤ 40 bubbles a level shows.
enum CirclePack {
  struct Circle: Equatable { var x: CGFloat; var y: CGFloat; var r: CGFloat }

  static func pack(_ radii: [CGFloat], gap: CGFloat = 0) -> [Circle] {
    var placed: [Circle] = []
    for r in radii {
      if placed.isEmpty { placed.append(Circle(x: 0, y: 0, r: r)); continue }
      if placed.count == 1 {
        let a = placed[0]
        placed.append(Circle(x: a.x + a.r + r + gap, y: a.y, r: r)); continue
      }
      var best: Circle?
      var bestD = CGFloat.infinity
      func consider(_ x: CGFloat, _ y: CGFloat) {
        let d = x * x + y * y * 1.5   // a little wider than tall
        guard d < bestD else { return }
        for p in placed {
          let dx = p.x - x, dy = p.y - y
          let m = p.r + r + gap - 1e-6
          if dx * dx + dy * dy < m * m { return }
        }
        bestD = d; best = Circle(x: x, y: y, r: r)
      }
      for i in placed.indices {
        for j in placed.indices where j > i {
          let a = placed[i], b = placed[j]
          let ra = a.r + r + gap, rb = b.r + r + gap
          let dx = b.x - a.x, dy = b.y - a.y
          let d = (dx * dx + dy * dy).squareRoot()
          guard d > 0, d <= ra + rb, d >= abs(ra - rb) else { continue }
          let l = (ra * ra - rb * rb + d * d) / (2 * d)
          let h = max(0, ra * ra - l * l).squareRoot()
          let mx = a.x + dx * l / d, my = a.y + dy * l / d
          consider(mx + h * dy / d, my - h * dx / d)
          consider(mx - h * dy / d, my + h * dx / d)
        }
      }
      if best == nil {
        for p in placed {
          for k in 0..<24 {
            let t = CGFloat(k) / 24 * 2 * .pi
            consider(p.x + cos(t) * (p.r + r + gap), p.y + sin(t) * (p.r + r + gap))
          }
        }
      }
      placed.append(best ?? Circle(x: 0, y: (placed.map { $0.y + $0.r }.max() ?? 0) + r + gap, r: r))
    }
    return placed
  }

  /// Scales and centres a packing into a view of `size`.
  static func fit(_ circles: [Circle], in size: CGSize, inset: CGFloat) -> [Circle] {
    guard !circles.isEmpty, size.width > 2 * inset, size.height > 2 * inset else { return [] }
    let minX = circles.map { $0.x - $0.r }.min()!, maxX = circles.map { $0.x + $0.r }.max()!
    let minY = circles.map { $0.y - $0.r }.min()!, maxY = circles.map { $0.y + $0.r }.max()!
    let w = max(1e-6, maxX - minX), h = max(1e-6, maxY - minY)
    // A lone folder should not swallow the whole pane.
    let cap = min(size.width, size.height) * 0.42 / (circles.map(\.r).max() ?? 1)
    let s = min((size.width - 2 * inset) / w, (size.height - 2 * inset) / h, cap)
    let ox = size.width / 2 - (minX + w / 2) * s, oy = size.height / 2 - (minY + h / 2) * s
    return circles.map { Circle(x: $0.x * s + ox, y: $0.y * s + oy, r: $0.r * s) }
  }
}

/// A Disk Map entry's icon: the item's own; the start-up disk tinted purple for purgeable space; a soft dot for the Other items bubble.
struct SpaceNodeIcon: View {
  let node: SizeNode
  let size: CGFloat
  var body: some View {
    if node.isOtherItems {
      Circle().fill(Color.ink(0.4)).frame(width: size * 0.4, height: size * 0.4)
        .frame(width: size, height: size).accessibilityHidden(true)
    } else if node.isPurgeable {
      FileIcon(url: URL(fileURLWithPath: "/"), size: size).colorMultiply(Palette.accent)
    } else {
      FileIcon(url: node.url, size: size)
    }
  }
}


/// A cloud service's mark: the asset pack's art when it has one, else a symbol on a soft tile.
struct CloudServiceIcon: View {
  let provider: CloudProvider
  var size: CGFloat = 46
  var body: some View {
    PackArt(key: "provider.\(provider.title)", size: size) {
      Image(systemName: provider == .iCloud ? "icloud.fill" : provider.symbol)
        .font(.system(size: size * 0.48)).foregroundStyle(provider == .iCloud ? Color(hex: 0x4A9FD8) : Color.primary)
        .frame(width: size, height: size)
        .background(Color.ink(0.12), in: RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
    .accessibilityHidden(true)
  }
}

/// "iCloud   4.9 GB used" over a thin bar.
struct CloudUsage: View {
  let provider: CloudProvider
  let used: Int64
  /// Space left on the account, when known: the bar then shows the share used.
  let free: Int64?
  var body: some View {
    let total = free.map { used + $0 }
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(provider.shortTitle).font(.system(size: 14, weight: .semibold))
        Spacer()
        // macOS reports only the space left on the account, not the plan's size, so no "of" total.
        Text("\(ByteFormat.string(used)) used")
          .font(.system(size: 13, weight: .medium)).monospacedDigit().opacity(0.85)
      }
      GeometryReader { g in
        Capsule().fill(Color.ink(0.18))
          .overlay(alignment: .leading) {
            Capsule().fill(Color.ink(0.85))
              .frame(width: max(4, g.size.width * min(1, total.map { Double(used) / Double(max($0, 1)) } ?? 0.02)))
          }
      }
      .frame(height: 4)
    }
    .accessibilityElement(children: .combine)
  }
}
