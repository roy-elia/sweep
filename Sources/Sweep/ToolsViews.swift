import AppKit
import SweepCore
import SwiftUI

/// Every tool as its own card: search, favourites first, one Scan per card.
struct ToolkitView: View {
  let flow: ModuleFlow
  @Bindable var model: AppModel
  @State private var search = ""
  /// Scrolled past the big title: the compact header shows on the traffic-light row.
  @State private var compact = false

  var tools: [Tile] {
    let list = flow.tiles.filter { ToolSearch.matches(id: $0.id, title: $0.title, blurb: $0.blurb, query: search) }
    return list.filter { model.favorites.contains($0.id) } + list.filter { !model.favorites.contains($0.id) }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 6) {
            // The title is `regular44` (168 pt wide), the tagline `regular18` on a 24 pt pitch;
            // the content runs from x 140 to 1147 and the search field sits level with the tagline.
            Text("Toolkit").typeStyle(.regular44).foregroundStyle(.primary)
            Text(Module.toolkit.tagline).typeStyle(.regular18).softWhite(Palette.tertiaryText)
              .frame(maxWidth: 470, alignment: .leading).fixedSize(horizontal: false, vertical: true)
          }
          Spacer()
          searchField(width: 260, height: 40).padding(.top, 16).opacity(compact ? 0 : 1).accessibilityHidden(compact)
        }
        .padding(.top, 4).padding(.bottom, 19)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 17) {
          ForEach(tools) { t in ToolCard(tile: t, flow: flow, model: model) }
          if search.isEmpty || "screen cleaning".contains(search.lowercased()) { ScreenCleaningCard() }
          if BrowserTabsCard.matches(search) { BrowserTabsCard() }
        }
        Color.clear.frame(height: 20)
      }
      .padding(.horizontal, Shell.margin)
    }
    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 60 } action: { _, now in compact = now }
    // The sticky header: a blurred band from the window top, 45 pt deep, with the title and a compact search.
    .overlay(alignment: .top) {
      if compact {
        HStack {
          Text("Toolkit").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          searchField(width: 182, height: 32)
        }
        .padding(.horizontal, Shell.margin)
        .frame(height: 45)
        .frame(maxWidth: .infinity)
        .background {
          Rectangle().fill(.ultraThinMaterial)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
        .padding(.top, -MainView.titleStripHeight)
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.18), value: compact)
  }

  /// A frosted field with a magnifier and "Search…", 10 pt corners (260×40, or 182×32 compact).
  private func searchField(width: CGFloat, height: CGFloat) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").font(.system(size: 14)).softWhite(0.6).accessibilityHidden(true)
      TextField("Search…", text: $search).textFieldStyle(.plain).font(.system(size: height > 36 ? 15 : 13))
        .accessibilityIdentifier("tools.search")
    }
    .padding(.horizontal, 12).frame(width: width, height: height)
    .background(Color.ink(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.ink(0.2), lineWidth: 1))
  }
}

struct ToolCard: View {
  let tile: Tile
  let flow: ModuleFlow
  @Bindable var model: AppModel

  var favorite: Bool { model.favorites.contains(tile.id) }
  @State private var hovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        TileIcon(tile: tile, size: 36) {
          Image(systemName: tile.symbol).font(.system(size: 20)).foregroundStyle(.primary)
            .frame(width: 36, height: 36).cardSurface(0.18, radius: 10)
            .accessibilityHidden(true)
        }
        Spacer()
        // The star shows under the pointer, or once the tool is saved.
        Button { if favorite { model.favorites.remove(tile.id) } else { model.favorites.insert(tile.id) } } label: {
          PackArt(key: favorite ? "ui.favoriteFill" : "ui.favorite", size: 20) {
            Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(.primary.opacity(favorite ? 1 : 0.6))
          }
        }
        .opacity(favorite || hovered ? 1 : 0)
        .buttonStyle(.plain).help(favorite ? "Remove from favourites" : "Add to favourites")
        .accessibilityLabel(favorite ? "Remove \(tile.title) from favourites" : "Add \(tile.title) to favourites")
        .accessibilityIdentifier("tools.\(tile.id).favorite")
      }
      Text(tile.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary)
        .padding(.top, 13)  // the title stands 89 pt below the card's top
      // The tool's description (14 pt, 0.75); the scan result lives on the button row.
      Text(tile.blurb).font(.system(size: 14)).softWhite(Palette.secondaryText).lineSpacing(3).lineLimit(3, reservesSpace: true)
      Spacer(minLength: 0)
      HStack {
        if case .ready = tile.state, !tile.isEmpty { Text(tile.headline).font(.system(size: 13, weight: .semibold)).softWhite(Palette.secondaryText).lineLimit(1) }
        Spacer()
        switch tile.state {
        case .scanning, .working: TileSpinner()
        case .ready where !tile.isEmpty:
          ReviewChip(title: "Review") { flow.managerShowsSections = false; flow.managerTile = tile }
          ReviewChip(title: "Scan Again") { flow.scanOne(tile) }
        default:
          ReviewChip(title: "Scan", prominent: true) { flow.scanOne(tile) }.accessibilityIdentifier("tools.\(tile.id).scan")
        }
      }
    }
    .padding(.horizontal, 22).padding(.vertical, 20)
    .frame(maxWidth: .infinity, minHeight: 241, alignment: .topLeading)
    .cardSurface(0.24, radius: 14)
    .onHover { hovered = $0 }
    .accessibilityElement(children: .contain)
  }

  var status: String {
    switch tile.state {
    case .ready, .done: tile.headline
    case .failed(let e): e
    default: tile.blurb
    }
  }
}

// MARK: Screen Wipe Mode

struct ScreenCleaningCard: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Image(systemName: "sparkles.tv").font(.system(size: 20)).foregroundStyle(.primary)
        .frame(width: 36, height: 36).cardSurface(0.18, radius: 10)
        .accessibilityHidden(true)
      Text("Screen Wipe Mode").font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary)
      Text("The keyboard locks while you wipe, so no keys get pressed by accident.").font(.system(size: 14)).softWhite(Palette.secondaryText)
        .lineSpacing(3).lineLimit(3, reservesSpace: true)
      Spacer(minLength: 0)
      HStack { Spacer(); ReviewChip(title: "Open", prominent: true) { ScreenCleaning.start() }.accessibilityIdentifier("tools.screenCleaning") }
    }
    .padding(.horizontal, 22).padding(.vertical, 20)
    .frame(maxWidth: .infinity, minHeight: 241, alignment: .topLeading)
    .cardSurface(0.24, radius: 14)
  }
}

@MainActor
enum ScreenCleaning {
  static var window: NSWindow?
  /// Black covers on the other displays, so every screen can be wiped at once.
  static var covers: [NSWindow] = []
  static var monitor: Any?

  static func start() {
    guard window == nil, let main = NSScreen.main else { return }
    UserDefaults.standard.set(Date(), forKey: HealthState.screenCleaningKey)
    func cover(_ screen: NSScreen) -> NSWindow {
      let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      w.level = .screenSaver
      w.backgroundColor = .black
      w.isReleasedWhenClosed = false
      w.setFrame(screen.frame, display: false)
      return w
    }
    let w = cover(main)
    w.contentView = NSHostingView(rootView: ScreenCleaningView { stop() })
    covers = NSScreen.screens.filter { $0 != main }.map { s in
      let c = cover(s)
      c.contentView = NSHostingView(rootView: Color.black.ignoresSafeArea())
      c.orderFrontRegardless()
      return c
    }
    w.makeKeyAndOrderFront(nil)
    NSApp.activate()
    NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableForceQuit, .disableHideApplication]
    // Swallow every key so wiping the keyboard does nothing.
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { _ in nil }
    window = w
  }

  static func stop() {
    if let m = monitor { NSEvent.removeMonitor(m) }
    monitor = nil
    NSApp.presentationOptions = []
    window?.close()
    window = nil
    covers.forEach { $0.close() }
    covers = []
  }
}

struct ScreenCleaningView: View {
  let done: () -> Void
  @State private var holding = false
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      VStack(spacing: 14) {
        Spacer()
        Text("Keyboard locked. Wipe away.").font(.title2).softWhite(0.5)
        Text("Press and hold the button for two seconds to finish.").font(.callout).softWhite(0.4)
        Text("Hold to Finish")
          .font(.headline).foregroundStyle(.primary)
          .padding(.horizontal, 22).frame(height: 40)
          .background(Color.ink(holding ? 0.35 : 0.15), in: Capsule())
          .onLongPressGesture(minimumDuration: 2, pressing: { holding = $0 }, perform: done)
          .accessibilityAddTraits(.isButton)
          .accessibilityAction { done() }
          .padding(.bottom, 60)
      }
    }
  }
}

// MARK: Log

struct LogSheet: View {
  let module: Module
  let log: CleanupLog
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    let entries = log.entries(module: module == .toolkit ? nil : module.rawValue)
    VStack(alignment: .leading, spacing: 10) {
      Text("\(module.title) Log").font(.headline)
      if entries.isEmpty {
        Text("Nothing removed yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
      } else {
        List(entries, id: \.self) { e in
          DisclosureGroup {
            ForEach(e.items.prefix(200), id: \.self) { Text(($0 as NSString).abbreviatingWithTildeInPath).font(.caption).lineLimit(1).truncationMode(.middle) }
          } label: {
            HStack {
              VStack(alignment: .leading) {
                Text(e.tool)
                Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              if e.bytes > 0 { SizeText(bytes: e.bytes) } else { Text(e.items.count == 1 ? "1 item" : "\(e.items.count) items").foregroundStyle(.secondary) }
            }
          }
        }
        .frame(minHeight: 280)
      }
      HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
    }
    .padding(20).frame(width: 520)
  }
}
