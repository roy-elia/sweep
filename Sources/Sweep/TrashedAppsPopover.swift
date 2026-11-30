import AppKit
import SwiftUI
import SweepCore

/// The "Uninstall apps fully" issue: a pop-over that
/// drops from the menu-bar icon when apps land in the Trash, lists them, and offers Ignore or Uninstall….
/// Apps trashed while it is up join the list.
@MainActor final class TrashedAppsPopover: NSObject, NSPopoverDelegate {
  static let shared = TrashedAppsPopover()

  /// What the pop-over lists: newest last, one row per bundle path.
  struct Listing: Equatable {
    private(set) var apps: [URL] = []
    mutating func add(_ urls: [URL]) {
      for u in urls where u.pathExtension == "app" && !apps.contains(where: { $0.path == u.path }) { apps.append(u) }
    }
    /// Drops apps that left the Trash (put back, or the Trash was emptied).
    mutating func prune(exists: (URL) -> Bool) { apps.removeAll { !exists($0) } }
  }

  private(set) var listing = Listing()
  private var popover: NSPopover?
  /// Used when the menu-bar icon is hidden (a full menu bar pushes icons behind the notch): the same card,
  /// floating under the menu bar at the top right, where the icon usually sits.
  private var panel: NSPanel?
  private weak var model: AppModel?

  /// Shows (or grows) the pop-over.
  func offer(_ urls: [URL], model: AppModel) {
    self.model = model
    listing.add(urls)
    listing.prune { FileManager.default.fileExists(atPath: $0.path) }
    guard !listing.apps.isEmpty else { close(); return }
    let view = NSHostingController(rootView: TrashedAppsIssueView(apps: listing.apps, ignore: { [weak self] in self?.close() },
                                                                  uninstall: { [weak self] in self?.uninstall() }))
    let size = view.view.fittingSize
    if let p = popover, p.isShown { p.contentViewController = view; p.contentSize = size; return }
    if let panel { place(panel, view: view, size: size); return }
    if !forcePanel, let button = PanelRouter.statusButton(), Self.isShowing(button) {
      let p = NSPopover()
      p.behavior = .applicationDefined   // stays until Ignore or Uninstall…
      p.appearance = NSAppearance(named: .darkAqua)
      p.delegate = self
      p.contentViewController = view
      p.contentSize = size
      p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
      popover = p
      return
    }
    showPanel(view: view, size: size)
  }

  /// The icon is really in the menu bar. AppKit calls a hidden icon visible (macOS hides icons that do not fit
  /// in a full menu bar, or parks them behind a camera notch), so the window server is asked whether its
  /// window is on screen, and on a notched screen the icon must sit clear of the notch.
  static func isShowing(_ button: NSStatusBarButton) -> Bool {
    guard let w = button.window, w.isVisible, let id = CGWindowID(exactly: w.windowNumber), id > 0, let screen = w.screen, screen.frame.contains(w.frame) else { return false }
    let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
    guard let entry = info?.first, entry[kCGWindowIsOnscreen as String] as? Bool == true else { return false }
    let clear = [screen.auxiliaryTopLeftArea, screen.auxiliaryTopRightArea].compactMap { $0 }
    return clear.isEmpty || clear.contains { $0.insetBy(dx: -1, dy: -40).contains(w.frame) }
  }

  private func showPanel(view: NSViewController, size: NSSize) {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .statusBar
    panel.isFloatingPanel = true
    panel.hidesOnDeactivate = false
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    place(panel, view: view, size: size)
    panel.orderFrontRegardless()
    self.panel = panel
  }

  private func place(_ panel: NSPanel, view: NSViewController, size: NSSize) {
    let glass = NSVisualEffectView()
    glass.material = .popover; glass.state = .active; glass.blendingMode = .behindWindow
    glass.wantsLayer = true; glass.layer?.cornerRadius = 16; glass.layer?.masksToBounds = true
    glass.layer?.borderWidth = 0.5; glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
    view.view.frame = NSRect(origin: .zero, size: size)
    glass.addSubview(view.view)
    panel.contentViewController = nil
    panel.contentView = glass
    let screen = NSScreen.main ?? NSScreen.screens.first
    let top = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    panel.setFrame(NSRect(x: top.maxX - size.width - 12, y: top.maxY - size.height - 8, width: size.width, height: size.height), display: true)
    objc_setAssociatedObject(panel, &Self.hostKey, view, .OBJC_ASSOCIATION_RETAIN)
  }
  private static var hostKey = 0

  func close() {
    let p = popover
    popover = nil   // first, so the close below is not taken for the icon leaving the menu bar
    listing = Listing()
    p?.performClose(nil)
    panel?.orderOut(nil)
    panel = nil
    listing = Listing()
  }

  /// The pop-over closed without Ignore or Uninstall… (its icon left the menu bar): the panel takes over.
  func popoverDidClose(_ notification: Notification) {
    guard popover != nil else { return }
    popover = nil
    guard !listing.apps.isEmpty, panel == nil, let model else { return }
    let apps = listing.apps
    listing = Listing()
    DispatchQueue.main.async { [weak self] in self?.offerAsPanel(apps, model: model) }
  }

  private func offerAsPanel(_ urls: [URL], model: AppModel) {
    forcePanel = true
    offer(urls, model: model)
    forcePanel = false
  }
  private var forcePanel = false

  /// Opens the Uninstaller with every listed app and the files it left behind.
  private func uninstall() {
    let urls = listing.apps
    close()
    guard let model else { return }
    let loc = model.locations
    Task {
      let found = await Task.detached(priority: .userInitiated) {
        let finder = LeftoverFinder(locations: loc)
        return urls.compactMap { finder.trashedApp($0)?.app }
      }.value
      guard let first = found.first else { model.navigate(to: .applications); MainWindow.show(model: model); return }
      for app in found.dropFirst().reversed() { model.uninstaller.addTrashed(app) }
      model.openUninstaller(on: first)
      NSApp.activate()
    }
  }
}

/// The pop-over's content: title, description, app rows, then a footer with
/// Ignore on the left and the blue Uninstall… on the right.
struct TrashedAppsIssueView: View {
  let apps: [URL]
  var ignore: () -> Void = {}
  var uninstall: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Uninstall apps fully").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
        Text("Delete apps from the Trash along with their leftover files.")
          .font(.system(size: 13.5)).foregroundStyle(.primary.opacity(0.6))
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.bottom, 18)
      VStack(alignment: .leading, spacing: 10) {
        ForEach(apps, id: \.path) { url in
          HStack(spacing: 22) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().interpolation(.high).frame(width: 34, height: 34)
            Text(url.lastPathComponent).font(.system(size: 14, weight: .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
          }
        }
      }
      .padding(.bottom, 18)
      .accessibilityIdentifier("trashedApps.list")
    }
    .padding(.horizontal, 22).padding(.top, 22)
    .frame(width: 338, alignment: .leading)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        Rectangle().fill(Color.ink(0.12)).frame(height: 1)
        HStack {
          Button("Ignore", action: ignore).buttonStyle(IssueButtonStyle(prominent: false)).accessibilityIdentifier("trashedApps.ignore")
          Spacer()
          Button("Uninstall...", action: uninstall).buttonStyle(IssueButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction).accessibilityIdentifier("trashedApps.uninstall")
        }
        .padding(.horizontal, 20).padding(.vertical, 20)
      }
      .frame(width: 338)
    }
  }
}

/// The issue buttons: a grey rounded "Ignore" and a bright blue "Uninstall...".
private struct IssueButtonStyle: ButtonStyle {
  let prominent: Bool
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(.primary)
      .padding(.horizontal, prominent ? 10 : 9).frame(height: 24)
      .frame(minWidth: prominent ? 82 : 56)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
        .fill(prominent ? Color(red: 0.13, green: 0.52, blue: 1.0) : Color.ink(0.14)))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.ink(prominent ? 0.25 : 0.2), lineWidth: 0.5))
      .opacity(configuration.isPressed ? 0.75 : 1)
      .contentShape(Rectangle())
  }
}
