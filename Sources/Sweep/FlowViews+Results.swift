import AppKit
import SweepCore
import SwiftUI

// MARK: Results

struct ResultsView: View {
  let flow: ModuleFlow
  let stats: SystemStats
  var runnable: [Tile] { flow.runnable }

  var body: some View {
    VStack(spacing: 14) {
      // Quick Check's centred block: 6 pt more above it puts the cards at 164–394 and 410–640 pt, as live
            Color.clear.frame(height: flow.module == .quickCheck ? 6 : 0)
      .sheet(isPresented: Binding(get: { flow.showLog }, set: { flow.showLog = $0 })) { LogSheet(module: flow.module, log: flow.log) }
      if FeaturedResults.handles(flow) {
        FeaturedResults(flow: flow, headline: headline, reviewAllTitle: reviewAllTitle)
      } else if flow.module == .cloudFiles {
        CloudResults(flow: flow, stats: stats, reviewAllTitle: reviewAllTitle)
      } else {
        // Quick Check: the headline and fixed-height cards sit as one block, centred.
        if flow.module == .quickCheck { Spacer(minLength: 0) }
        // Quick Check's headline is `regular32` (32 pt Light), 25 pt above the cards. The
        // other modules' is `semibold24` (24 pt Medium, 0.5 tracking: ), 108 pt below the window top, with the cards pinned 56 pt above the bottom.
        // Performance: a two-line headline's lines are 32 pt apart, the first line's top 98 pt
        // down, and its "Show All Tasks" key 23 pt under the second line.
        Group {
          if flow.module != .quickCheck && headline.contains("\n") {
            // Line spacing on one Text did not move its lines; two 28 pt lines stacked 4 pt apart give the 32 pt pitch.
            VStack(spacing: 4) {
              ForEach(Array(headline.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                Text(String(line)).typeStyle(.semibold24)
              }
            }
          } else {
            Text(headline).typeStyle(flow.module == .quickCheck ? .regular32 : .semibold24)
          }
        }
        .foregroundStyle(.primary)
          .multilineTextAlignment(.center)
          .padding(.top, flow.module == .quickCheck ? 18 : 14).padding(.bottom, flow.module == .quickCheck ? 21 : 0)
        if let first = flow.reviewTarget {
          // "Open Privacy Items" / "See All Junk" is a 40 pt bordered key.
          BorderedGlassButton(title: reviewAllTitle) { flow.openReviewAll(first) }
            .accessibilityIdentifier("flow.reviewAll").padding(.top, headline.contains("\n") ? 7 : 10)
        }
        if flow.module == .quickCheck {
          CareGrid(flow: flow, scanning: false).frame(height: CardMetrics.careRow * 2 + CardMetrics.gap)
          Spacer(minLength: 0)
        } else {
          Spacer(minLength: 16)
          TileGrid(flow: flow).padding(.bottom, 28)
        }
      }
      if flow.module == .quickCheck && !runnable.isEmpty {
        // Hidden under an open manager: the disc would otherwise hang out below the sheet.
        PrimaryAction(title: flow.runTitle, module: flow.module, hidden: flow.managerTile != nil, identifier: "flow.run") { if flow.runArmed { flow.perform(runnable) } }
      }
    }
    .overlay(alignment: .bottom) {
      // A short burst of sparks right after a clean or run finishes.
      if let f = flow.finishedAt, Date().timeIntervalSince(f) < 3 {
        FinishBurst(color: flow.module.theme.glow).id(f).padding(.bottom, 52)
      }
    }
    // Cards start 30.5 pt into the content column and end 30.5 pt from the window's edge.
    .padding(.horizontal, 30.5)
  }

  /// The pill under the headline, named for what it opens.
  var reviewAllTitle: String {
    switch flow.module {
    case .cleanup: "See All Junk"
    case .protection: "Open Privacy Items"
    case .performance: "Show All Tasks"
    case .applications: "Open Applications"
    case .clutter: "See All Files"
    case .cloudFiles: "See All Files"
    default: "Review All"
    }
  }

  var headline: String {
    if flow.module == .clutter {
      // Counts the four lists its review shows: Large Files, Duplicates, Similar Images, Downloads.
      let n = flow.tiles.filter { ["largeOld", "duplicates", "similar", "downloads"].contains($0.id) }.reduce(0) { $0 + $1.items.count }
      if n > 0 { return "\(n) files to look through.\nTake the suggestions or choose yourself." }
    }
    if flow.module == .applications, let n = flow.tiles.first(where: { $0.id == "uninstaller" })?.items.count, n > 0 {
      return "We’ve found \(n) \(n == 1 ? "app" : "apps") on your Mac."
    }
    if flow.module == .cleanup {
      let bytes = flow.tiles.filter { $0.action == .trash || $0.action == .emptyTrash }.reduce(0) { $0 + $1.total }
      return bytes > 0 ? "\(ByteFormat.string(bytes)) of junk found." : "Nothing to clean."
    }
    if flow.backgroundTile != nil { return "Checking for threats...\nYou can change the privacy items later." }
    // Privacy results with the malware check stopped.
    if flow.module == .protection, flow.tiles.contains(where: { $0.id == "threats" && $0.stopped }) { return "You can change the privacy items below." }
    if flow.module == .protection, let threats = flow.tiles.first(where: { $0.id == "threats" }), threats.state == .ready {
      return threats.knownThreats == 0 ? "Nothing harmful found.\nYou can change the privacy items below." : "Sweep found \(threats.headline).\nRemove them, then review your privacy items."
    }
    return flow.module.resultsHeadline
  }
}

/// The bordered "Open Applications" / "See All Files" button: 40 pt tall, 8 pt
/// corners, a faint white fill and a hairline rim.
struct BorderedGlassButton: View {
  let title: String
  var prominent = false
  /// Full card width (Activity's cloud card).
  var stretch = false
  let action: () -> Void
  var body: some View {
    // `AwesomeButton.large`: 40 pt tall, 12 pt corners, with the ghost / white key states.
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    Button(action: action) {
      Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1).fixedSize()
        .foregroundStyle(prominent ? Palette.onAccent : Color.primary)
        // "Show All Tasks" is 126 pt wide around a 92 pt label, about 17 pt a side.
        .padding(.horizontal, 16).frame(maxWidth: stretch ? .infinity : nil).frame(height: 40)
        .overlay { if !prominent { shape.strokeBorder(Palette.hairline, lineWidth: 1) } }
        .contentShape(shape)
    }
    .buttonStyle(GhostKeyStyle(prominent: prominent, radius: 12))
  }
}

/// Applications and Duplicates & Clutter results: the module emblem near
/// the top, the headline, a bordered "Manage…" button, and two cards along the bottom — a wide one and a
/// 340 pt one. Every other tool stays one click away in the manager the button opens.
struct FeaturedResults: View {
  let flow: ModuleFlow
  let headline: String
  let reviewAllTitle: String

  /// Applications and Duplicates & Clutter always; Cleanup when only one or two tools found something (for
  /// example System Junk and AI App Leftovers under the emblem, the empty tools left out).
  static func handles(_ flow: ModuleFlow) -> Bool {
    switch flow.module {
    // With updates waiting, Applications drops the emblem for the three-card grid
    // (Updates tall, "Consider removing some applications", App Leftovers); without, the emblem and two cards.
    case .applications: flow.tiles.first { $0.id == "updates" }?.isEmpty ?? true
    case .clutter: true
    case .cleanup: (1...2).contains(flow.tiles.filter { !$0.isEmpty }.count)
    default: false
    }
  }

  /// The two cards shown, falling back to the first tools with findings.
  var featured: [Tile] {
    if flow.module == .cleanup { return flow.tiles.filter { !$0.isEmpty } }
    let ids = flow.module == .applications ? ["unused", "leftovers"] : ["duplicates", "similar"]
    var picked = ids.compactMap { id in flow.tiles.first { $0.id == id } }
    for t in flow.tiles where picked.count < 2 && !picked.contains(where: { $0 === t }) && !t.isEmpty { picked.append(t) }
    return Array(picked.prefix(2))
  }

  var body: some View {
    // Duplicates & Clutter layout (1200 × 720), from the bottom up: the cards end 31 pt above the
    // body's edge, 195 pt tall and 17 pt apart (the right one 340 pt wide); "See All Files" sits 62 pt above
    // them; the headline's lines are 31 pt apart, 27 pt over the key; the emblem (151 pt of art) 59 pt above.
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      Emblem(module: flow.module, size: 134).frame(height: 152)
      headlineView
        .foregroundStyle(flow.module == .applications ? Palette.accentInk : Color.primary).multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 46)
      if let first = flow.reviewTarget {
        BorderedGlassButton(title: reviewAllTitle) { flow.openReviewAll(first) }
          .accessibilityIdentifier("flow.reviewAll").padding(.top, 21)
      }
      Spacer().frame(height: 62)
      HStack(spacing: 17) {
        ForEach(Array(featured.enumerated()), id: \.element.id) { i, t in
          TileCard(tile: t, flow: flow).frame(maxWidth: i == 0 ? .infinity : 340).entrance(i)
        }
      }
      .frame(height: 195)
      // Cards at 494–690 pt.
      .padding(.bottom, 44)
    }
  }

  /// `semibold24`; two lines stacked 3 pt apart for a 31 pt pitch.
  @ViewBuilder var headlineView: some View {
    if headline.contains("\n") {
      VStack(spacing: 3) {
        ForEach(Array(headline.split(separator: "\n").enumerated()), id: \.offset) { _, line in
          Text(String(line)).typeStyle(.semibold24)
        }
      }
    } else {
      Text(headline).typeStyle(.semibold24)
    }
  }
}

/// Cloud Files results: a summary column on the left (where the files
/// are, the total, See All Files, a bar per place and the startup disk) and the one cloud card on the right.
struct CloudResults: View {
  let flow: ModuleFlow
  let stats: SystemStats
  let reviewAllTitle: String

  var result: CloudAccountScan.Result? { CloudAccountScan.shared.last }
  /// Only the cards that found something show.
  var cards: [Tile] { flow.tiles.filter { !$0.isEmpty } }

  var body: some View {
    if let map = flow.cloudMap, let r = result {
      DiskMapResults(model: map, cloud: CloudMapContext(
        provider: r.account.provider, account: r.account.name, used: r.scan.logical, quotaFree: r.quotaFree,
        perform: { nodes, trash in
          let files = CloudTree.files(under: nodes)
          // Unsyncing needs a copy on this Mac; removing takes the chosen entries whole.
          let urls = trash ? nodes.map(\.url) : files.filter { !$0.isCloud }.map(\.url)
          flow.cloudMap = nil
          Task { await flow.runCloudFiles(urls, trash: trash) }
        }))
    } else {
      summary
    }
  }

  /// The account, "4.9 GB Google Drive Files Found", See All Files and the
  /// cloud's and the Mac's storage on the left; the cards and "Only Google Drive files are displayed" on the right.
  private var summary: some View {
    HStack(alignment: .top, spacing: 38) {
      VStack(alignment: .leading, spacing: 0) {
        if let r = result {
          // iCloud: account at y 194, a 32/40 pt title that breaks before
          // "Found", the button 32 pt under it, the meters 54 pt under the button.
          HStack(spacing: 7) {
            CloudServiceIcon(provider: r.account.provider, size: 17)
            Text(r.account.name).font(.system(size: 15)).softWhite(0.85).lineLimit(1).truncationMode(.middle)
          }
          Text(cards.isEmpty ? "Nothing to show here." : "\(ByteFormat.string(r.scan.logical)) \(r.account.provider.shortTitle) Files Found")
            .typeStyle(.regular32).foregroundStyle(.primary).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
          if cards.isEmpty {
            Text("No cloud files found.").font(.system(size: 15)).softWhite(Palette.secondaryText).padding(.top, 8)
          }
          if !r.scan.files.isEmpty {
            BorderedGlassButton(title: reviewAllTitle, prominent: true) { openMap(r) }
              .accessibilityIdentifier("flow.reviewAll").padding(.top, 32)
          }
          VStack(alignment: .leading, spacing: 26) {
            let total = r.quotaFree.map { r.scan.logical + $0 }
            meter(icon: AnyView(CloudServiceIcon(provider: r.account.provider, size: 15)), name: r.account.provider.shortTitle,
                  value: "\(ByteFormat.string(r.scan.logical)) used", info: "Space your files take in \(r.account.provider.shortTitle).",
                  share: total.map { Double(r.scan.logical) / Double(max($0, 1)) } ?? 0.02)
            meter(icon: AnyView(Image(systemName: "laptopcomputer").font(.system(size: 12))), name: FileManager.default.displayName(atPath: "/"),
                  value: "\(ByteFormat.string(r.scan.onDisk)) used", info: nil,
                  share: Double(r.scan.onDisk) / Double(max(stats.diskTotal, 1)))
              .help("Space this account's synced files take on this Mac")
          }
          .frame(width: 295).padding(.top, 54)
        } else {
          Text("No cloud accounts set up").font(.system(size: 30, weight: .regular)).foregroundStyle(.primary)
        }
      }
      .frame(width: 320, alignment: .leading)
      VStack(alignment: .leading, spacing: 12) {
        ForEach(Array(cards.enumerated()), id: \.element.id) { i, t in
          TileCard(tile: t, flow: flow, descriptionLimit: 140).frame(height: cards.count >= 3 ? 150 : 178).entrance(i)
        }
        if let r = result {
          OnlyServiceNote(provider: r.account.provider)
        }
      }
      .padding(.top, 80)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    // The summary column starts ~142 pt under the title strip at x 180; the cards run from x 538 to 31 pt
    // short of the window's edge, their top 80 pt under the account line.
    .padding(.leading, 65).padding(.top, 110)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  private func openMap(_ r: CloudAccountScan.Result) {
    let m = DiskMapModel(root: r.account.root.folders.first ?? flow.locations.home, home: flow.locations.home)
    m.path = [CloudTree.build(r.scan)]
    flow.cloudMap = m
  }

  /// One storage meter of the summary: a small icon and dim 12 pt name, the amount (with an "i" when there is
  /// more to say) and a 5.5 pt bar 12 pt below.
  private func meter(icon: AnyView, name: String, value: String, info: String?, share: Double) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 7) {
        icon.frame(width: 17, height: 15).opacity(0.85).accessibilityHidden(true)
        Text(name).font(.system(size: 12)).softWhite(0.75).lineLimit(1)
        Spacer()
        Text(value).font(.system(size: 12, weight: .semibold)).monospacedDigit().softWhite(0.85)
        if let info { Image(systemName: "info.circle.fill").symbolRenderingMode(.hierarchical).font(.system(size: 13)).opacity(0.8).help(info) }
      }
      GeometryReader { g in
        Capsule().fill(Color.ink(0.18))
          .overlay(alignment: .leading) { Capsule().fill(Color.ink(0.85)).frame(width: max(5.5, g.size.width * min(1, share))) }
      }
      .frame(height: 5.5)
    }
    .accessibilityElement(children: .combine)
    .foregroundStyle(.primary)
    .accessibilityElement(children: .combine)
  }
}

/// "Only Google Drive files are displayed ⓘ".
struct OnlyServiceNote: View {
  let provider: CloudProvider
  @State private var info = false
  var body: some View {
    HStack(spacing: 6) {
      Text("Only \(provider.shortTitle) files are displayed").font(.system(size: 13)).softWhite(Palette.secondaryText)
      Button { info.toggle() } label: {
        Image(systemName: "info.circle.fill").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.55))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("About these files")
      .popover(isPresented: $info, arrowEdge: .bottom) {
        Text("Sweep shows the files in this account's folders on this Mac. Files kept only in the cloud are listed from the placeholders macOS keeps for them.")
          .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).padding(14).frame(width: 260)
      }
    }
  }
}

/// Module results: the first tile is tall on the left, the rest share a grid on the right.
struct TileGrid: View {
  let flow: ModuleFlow
  /// Cleanup shows only the tools that found something; the others show every tool.
  var tiles: [Tile] {
    if flow.module == .applications {
      // Installation Files and macOS Updates join only when they found something.
      return ["updates", "uninstaller", "leftovers"].compactMap { id in flow.tiles.first { $0.id == id } }
        + ["unsupported", "installers", "macosUpdate"].compactMap { id in flow.tiles.first { $0.id == id && !$0.isEmpty } }
    }
    // Local Snapshots appears only when there are local snapshots to thin.
    if flow.module == .performance { return flow.tiles.filter { $0.id != "snapshots" || !$0.isEmpty } }
    guard flow.module == .cleanup else { return flow.tiles }
    let found = flow.tiles.filter { !$0.isEmpty }
    return found.isEmpty ? flow.tiles : found
  }
  var body: some View {
    // Protection: privacy places with nothing in them stay out of the way; permissions get a full row.
    // Only the privacy places with findings, at most a row of them (the permissions card
    // carries any Full Disk Access prompt).
    let rest = Array(tiles.dropFirst()).filter { flow.module != .protection || $0.action != .privacy || !$0.isEmpty }
    let wide = flow.module == .protection ? rest.filter { $0.id == "permissions" } : []
    // Privacy places are ordered by name (Google Chrome, Recent Items, Safari, Wi-Fi
    // Networks) and its cards are the first of them, not the largest.
    let unordered = rest.filter { t in !wide.contains { $0 === t } }
    let others = flow.module == .protection
      ? unordered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } : unordered
    let grid = flow.module == .protection ? Array(others.prefix(2)) : others
    if flow.module != .protection && tiles.count > 5 {
      // Many tools (Duplicates & Clutter): one even grid, four across, so every card keeps its title and buttons.
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
        ForEach(Array(tiles.enumerated()), id: \.element.id) { i, t in TileCard(tile: t, flow: flow, short: true).entrance(i) }
      }
      .frame(maxWidth: .infinity, maxHeight: 420)
    } else if wide.isEmpty && tiles.count <= 2 {
      // Few tools (Performance): one row of equal cards. A tall first card would be half empty here.
      HStack(alignment: .top, spacing: 12) {
        ForEach(Array(tiles.enumerated()), id: \.element.id) { i, t in TileCard(tile: t, flow: flow).entrance(i) }
      }
      .frame(maxHeight: 190)
    } else {
      // The first card tall on the left at a third of the width (339 of 1056 pt), the rest stacked full
      // width on the right; past three, they pair up two across.
      // 196 pt rows, 16 pt apart; the first card spans every row.
      let gap = CardMetrics.gap
      // Two rows on the right. Protection puts the wide permissions card on top and its privacy
      // cards side by side beneath; elsewhere up to two cards stack full width, more pair up.
      let rows = !wide.isEmpty ? wide.count + (grid.isEmpty ? 0 : 1) : (grid.count <= 2 ? grid.count : (grid.count + 1) / 2)
      GeometryReader { g in
        HStack(alignment: .top, spacing: gap) {
          if let first = tiles.first {
            Group {
              if flow.module == .protection && first.id == "threats" { MalwareCard(tile: first, flow: flow) }
              else { TileCard(tile: first, flow: flow, tall: true) }
            }
            // Three equal columns; the right side's cards pair up under the wide one.
            .frame(width: ((g.size.width - 2 * gap) / 3).rounded(.up)).entrance(0)
          }
          VStack(spacing: gap) {
            ForEach(wide) { t in TileCard(tile: t, flow: flow) }
            if !wide.isEmpty {
              HStack(spacing: gap) {
                // These privacy cards carry only their headline and keys.
                ForEach(Array(grid.enumerated()), id: \.element.id) { i, t in TileCard(tile: t, flow: flow, hidesText: true).entrance(i + 1) }
              }
            } else if grid.count <= 2 {
              // Wide cards keep two lines of description (for example Login Items' two sentences).
              ForEach(Array(grid.enumerated()), id: \.element.id) { i, t in TileCard(tile: t, flow: flow, descriptionLimit: 140).entrance(i + 1) }
            } else {
              let pairs = stride(from: 0, to: grid.count, by: 2).map { Array(grid[$0..<min($0 + 2, grid.count)]) }
              ForEach(pairs.indices, id: \.self) { r in
                HStack(spacing: gap) {
                  ForEach(Array(pairs[r].enumerated()), id: \.element.id) { i, t in TileCard(tile: t, flow: flow, descriptionLimit: 60).entrance(r * 2 + i + 1) }
                }
              }
            }
          }
        }
      }
      .frame(height: CGFloat(max(rows, 2)) * CardMetrics.tileRow + CGFloat(max(rows, 2) - 1) * gap)
    }
  }
}
