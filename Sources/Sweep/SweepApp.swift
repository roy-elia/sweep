import SweepCore
import SwiftUI

@main
enum Entry {
  static func main() {
    let args = CommandLine.arguments
    if args.contains("--recover-purgeable") {
      if let e = PurgeableSpace.recover() { print(e); exit(1) }
      exit(0)
    } else if let i = args.firstIndex(of: "--helper-probe-user") {
      // Test only: ask a helper running in the user's launchd domain to measure one path.
      print(SweepHelperClient.measure([args[i + 1]], timeout: 10, userService: true).map { "\($0)" } ?? "no answer")
      exit(0)
    } else if args.contains("--helper-update-check") {
      // Test only: asks the installed helper to update itself (no password), and reports what happened.
      let bundled = HelperInstaller.bundled ?? "none"
      let before = SweepHelper.state(appBundle: Bundle.main.bundleURL)
      let t = Date()
      let answer = SweepHelperClient.update(from: bundled)
      print("bundled: \(bundled) before: \(before) update answer: \(String(describing: answer)) after \(Int(Date().timeIntervalSince(t)))s; state now: \(SweepHelper.state(appBundle: Bundle.main.bundleURL))")
      exit(0)
    } else if args.contains("--root-check") {
      // Test only: installs the helper if needed (one password prompt), then flushes the DNS cache through it as root.
      let before = SweepHelper.state(appBundle: Bundle.main.bundleURL)
      let direct = SweepHelperClient.perform([.maintenance(MaintenanceTask.flushDNS.rawValue)])
      let ensured = direct == nil ? "\(HelperInstaller.ensure())" : "not needed"
      let result = direct ?? .some(MaintenanceRunner.root([.maintenance(MaintenanceTask.flushDNS.rawValue)], fallback: ""))
      print("ensure: \(ensured)")
      print("helper before: \(before); after: \(SweepHelper.state(appBundle: Bundle.main.bundleURL)); through helper: \(direct != nil); result: \(String(describing: result))")
      exit(0)
    } else if let i = args.firstIndex(of: "--helper-probe") {
      // Test only: ask the root helper for the sizes of the given paths.
      let sizes = SweepHelperClient.measure(Array(args[(i + 1)...]), timeout: 60) ?? [:]
      for (k, v) in sizes.sorted(by: { $0.value > $1.value }) { print(v, k) }
      exit(0)
    } else if args.contains("--crash-for-test") {
      raise(SIGSEGV)
    } else if let i = args.firstIndex(of: "--scan-folder"), args.count > i + 1 {
      let o = args.firstIndex(of: "--out").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil }
      ScanFolder.run(args[i + 1], out: o)
    } else if args.contains("--ax-probe") {
      MainActor.assumeIsolated { Harness.axProbe() }
    } else if let i = args.firstIndex(of: "--report") {
      Report.run(out: args.count > i + 1 ? args[i + 1] : NSTemporaryDirectory() + "sweep-report.json")
    } else     if let i = args.firstIndex(of: "--selftest") {
      Harness.selfTest(dir: args.count > i + 1 ? args[i + 1] : NSTemporaryDirectory() + "sweep-selftest")
    } else if let i = args.firstIndex(of: "--build-manifest") {
      // Writes manifest.json from file names (scanDone.wav, cleanup.intro.heif, ...), then validates it.
      let dir = URL(fileURLWithPath: args.count > i + 1 && !args[i + 1].hasPrefix("--") ? args[i + 1] : "Resources/Licensed")
      MainActor.assumeIsolated {
        let target = dir.appending(path: AssetPack.manifestName)
        if FileManager.default.fileExists(atPath: target.path) && !args.contains("--force") {
          print("error: \(target.path) already exists; add --force to replace it"); exit(1)
        }
        let built = AssetPack.buildManifest(in: dir, soundSlots: Pack.soundSlots, moduleIDs: Pack.moduleIDs, iconIDs: Pack.iconIDs)
        let m = built.manifest
        if m.sounds == nil && m.modules == nil && m.icons == nil {
          print("error: no file in \(dir.path) is named after a slot. Use names like scanDone.wav or cleanup.intro.heif (see docs/asset-pack.md)")
          for u in built.unmatched.prefix(20) { print("  not a slot name: \(u)") }
          exit(1)
        }
        do { try AssetPack.write(m, to: dir) } catch { print("error: \(error.localizedDescription)"); exit(1) }
        for (slot, f) in (m.sounds ?? [:]).sorted(by: { $0.key < $1.key }) { print("sounds.\(slot) = \(f)") }
        for (id, a) in (m.modules ?? [:]).sorted(by: { $0.key < $1.key }) {
          for (k, f) in [("emblem", a.emblem), ("buttonFill", a.buttonFill), ("intro", a.intro?.file), ("scanLoop", a.scanLoop?.file)] {
            if let f { print("modules.\(id).\(k) = \(f)") }
          }
        }
        for (id, f) in (m.icons ?? [:]).sorted(by: { $0.key < $1.key }) { print("icons.\(id) = \(f)") }
        for u in built.unmatched { print("skipped (not a slot name): \(u)") }
        let problems = (try? AssetPack.load(from: dir))?.validate(soundSlots: Pack.soundSlots, moduleIDs: Pack.moduleIDs, iconIDs: Pack.iconIDs) ?? ["could not read it back"]
        for p in problems { print("problem: \(p)") }
        print("wrote \(target.path)\(problems.isEmpty ? "" : " with \(problems.count) problem(s)")")
        exit(problems.isEmpty ? 0 : 1)
      }
    } else if let i = args.firstIndex(of: "--check-pack") {
      // Validates a pack folder and lists every problem; exit 1 if there are any.
      let dir = URL(fileURLWithPath: args.count > i + 1 ? args[i + 1] : "Resources/Licensed")
      MainActor.assumeIsolated {
        guard let pack = try? AssetPack.load(from: dir) else {
          let exists = FileManager.default.fileExists(atPath: dir.appending(path: AssetPack.manifestName).path)
          print(exists ? "error: \(dir.path)/manifest.json is not valid JSON in the manifest format (see docs/asset-pack.md)"
                       : "error: no manifest.json in \(dir.path) yet. Name your files after their slots and run --build-manifest \(dir.path) (see docs/asset-pack.md)")
          exit(1)
        }
        let problems = pack.validate(soundSlots: Pack.soundSlots, moduleIDs: Pack.moduleIDs, iconIDs: Pack.iconIDs)
        for p in problems { print("problem: \(p)") }
        let m = pack.manifest
        print("\(problems.isEmpty ? "OK" : "\(problems.count) problem(s)"): \(m.sounds?.count ?? 0) sound(s), \(m.modules?.count ?? 0) module(s), \(m.icons?.count ?? 0) icon(s) in \(dir.path)")
        exit(problems.isEmpty ? 0 : 1)
      }
    } else if let i = args.firstIndex(of: "--make-sample-pack") {
      let dir = URL(fileURLWithPath: args.count > i + 1 ? args[i + 1] : NSTemporaryDirectory() + "sweep-sample-pack")
      do { try MainActor.assumeIsolated { try SamplePack.write(to: dir) }; print("wrote \(dir.path)"); exit(0) } catch { print("error: \(error)"); exit(1) }
    } else if let i = args.firstIndex(of: "--snapshot") {
      Harness.snapshot(dir: args.count > i + 1 ? args[i + 1] : NSTemporaryDirectory() + "sweep-snaps",
                       only: args.firstIndex(of: "--only").map { args[$0 + 1] })
    } else {
      SweepApp.main()
    }
  }
}

struct SweepApp: App {
  /// One model for the app: the AppKit main window and the menu-bar menu share it.
  @MainActor static let sharedModel = AppModel()
  @State private var model = SweepApp.sharedModel
  /// Settings → Menu → Enable Menu.
  @AppStorage(MenuSettings.enabledKey) private var menuEnabled = true
  @NSApplicationDelegateAdaptor(SweepAppDelegate.self) private var delegate

  var body: some Scene {
    // The main window is an AppKit window (see `MainWindow`): SwiftUI's own window keeps a rectangular
    // shadow, so the clear strip under the body would show a shadow outline.
    // Settings is the only window scene, so stop SwiftUI opening it by itself at launch.
    Settings { SettingsView(model: model) }
    .defaultLaunchBehavior(.suppressed)
    .commands {
      CommandGroup(replacing: .appInfo) { Button("About Sweep") { AboutWindow.show() } }
      CommandGroup(after: .newItem) {
        Button("Quick Check Scan") { model.navigate(to: .quickCheck); model.flow(.quickCheck).scan() }.keyboardShortcut("r", modifiers: [.command, .shift])
      }
      ScanCommands(model: model)
      CommandGroup(replacing: .sidebar) {
        Button(model.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { model.sidebarHidden.toggle() }
          .keyboardShortcut("s", modifiers: [.control, .command])
      }
      CommandMenu("Go") {
        ForEach(Array(Module.allCases.enumerated()), id: \.offset) { i, m in
          // ⌘1–⌘9 only: a key equivalent is one character, and "10" would trap.
          if i < 9 { Button(m.title) { model.navigate(to: m) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)"))) }
          else { Button(m.title) { model.navigate(to: m) } }
        }
      }
    }

    MenuBarExtra(isInserted: $menuEnabled) {
      MenuBarPanel(model: model)
    } label: {
      // The menu-bar mark, as a template image so it takes the menu bar's colour.
      Image(systemName: "sparkles")
    }
    .menuBarExtraStyle(.window)
  }
}

/// Opens the main window at launch and again when the Dock icon is clicked with no window showing.
final class SweepAppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    MainActor.assumeIsolated {
      MainWindow.show(model: SweepApp.sharedModel)
      NSApp.servicesProvider = SweepServices.shared   // Finder's Services > "Remove with Sweep"
    }
  }
  /// `sweep://uninstall?path=…` opens the Uninstaller on that app.
  func application(_ application: NSApplication, open urls: [URL]) {
    MainActor.assumeIsolated {
      let apps = urls.compactMap(AppModel.uninstallPath)
      if !apps.isEmpty { SweepApp.sharedModel.openUninstaller(urls: apps) }
      // The Browser Cleanup pop-up's "Open in Sweep".
      if urls.contains(where: { $0.scheme == "sweep" && $0.host() == "browser-tabs" }) { BrowserTabsWindow.show() }
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { MainActor.assumeIsolated { MainWindow.show(model: SweepApp.sharedModel) } }
    return true
  }
}

/// The main window, owned by AppKit: clear, titled with a full-size content view and a compact toolbar
/// (so the traffic lights sit where they did), movable by its background, its frame remembered. Only a
/// ordinary opaque window with the system background.
@MainActor enum MainWindow {
  private static var window: NSWindow?

  static func show(model: AppModel) {
    if window == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
                       styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                       backing: .buffered, defer: false)
      w.title = "Sweep"
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.toolbar = NSToolbar(identifier: "sweep.main")
      w.toolbarStyle = .unified   // traffic lights 25 pt in
      // Dragged by its background, cards and headline but never from a key (checked
      // live: a drag from its Review key leaves the window still, a drag from a card moves it). AppKit's
      // background drag ignores SwiftUI buttons, so the root view carries a window-drag gesture instead: a
      // button's own press wins over it, everything else moves the window.
      w.isMovableByWindowBackground = false
      w.isReleasedWhenClosed = false
      w.backgroundColor = .windowBackgroundColor
      let root = RootView(model: model)
        .gesture(WindowDragGesture())
      let hosting = NSHostingView(rootView: root)
      // The window's size is its own (1200 × 720 by default). As the window's content
      // view the hosting view would size the window to SwiftUI's minimum plus the unified toolbar.
      hosting.sizingOptions = []
      let container = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 720))
      hosting.frame = container.bounds
      hosting.autoresizingMask = [.width, .height]
      container.addSubview(hosting)
      w.contentView = container
      // Its window goes no smaller than 1200 × 680 (wider and taller are fine) and
      // opens at 1200 × 720 every launch, whatever size it was left at; Sweep's does the same.
      w.minSize = NSSize(width: 900, height: 620)
      let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
      let wanted = NSRect(x: screen.midX - 600, y: screen.midY - 360, width: 1200, height: 720)
      w.setFrame(wanted, display: false)
      window = w
      DispatchQueue.main.async {
        if w.frame != wanted { w.setFrame(wanted, display: true) }
      }
    }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
}

/// Passes the real system appearance down so every screen follows light or dark.
struct RootView: View {
  @Bindable var model: AppModel
  @Environment(\.colorScheme) private var scheme
  /// First run only: the two welcome pages cover the window until they are done.
  @State private var onboarding = Bundle.main.bundleIdentifier != nil && !UserDefaults.standard.bool(forKey: OnboardingView.doneKey)
  var body: some View {
    MainView(model: model, systemScheme: scheme)
      .accessibilityHidden(onboarding)
      .overlay {
        if onboarding { OnboardingView(model: model) { onboarding = false }.ignoresSafeArea().transition(.opacity) }
      }
      .animation(.easeInOut(duration: 0.3), value: onboarding)
      .onChange(of: onboarding, initial: true) { _, on in ActionHost.shared.covered = on }
      .onAppear {
        model.refreshStats()
        guard Bundle.main.bundleIdentifier != nil else { return }
        Notifier.shared.open = { raw in
          if let m = Module(rawValue: raw) { model.navigate(to: m) }
          MainWindow.show(model: model)
        }
        Notifier.shared.start(model: model)
        MalwareWatch.shared.apply(model.settings, model: model)
        model.refreshFullDiskAccess()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
          Task { @MainActor in model.refreshFullDiskAccess() }
        }
        model.watchDrives()
        model.refreshActivity()
      }
  }
}

/// The Scan menu: every action on the current module's screen, so it works from the keyboard and
/// stays reachable when the window's bottom edge is off screen. Items that don't apply are disabled, not hidden.
struct ScanCommands: Commands {
  let model: AppModel

  var body: some Commands {
    // Disk Map and Activity have no scan flow: the menu stays, with every item disabled.
    let flow = model.flows[model.selection]
    let results = flow?.phase == .results
    let reviewing = flow?.managerTile != nil
    // The item reads just "Scan". Each action looks up the module on screen when it is chosen:
    // the menu is rebuilt lazily, so a captured flow could still be the module shown before a switch.
    var now: ModuleFlow? { model.flows[model.selection] }
    CommandMenu("Scan") {
      Button("Scan") { now?.scan() }
        .keyboardShortcut("r").disabled(flow?.phase != .intro)
      Button("Stop Scan") { now?.requestStop() }
        .keyboardShortcut(".").disabled(flow?.phase != .scanning)
      Divider()
      Button(flow?.module == .protection ? "Open Privacy Items" : "Review All") {
        guard let flow = now else { return }
        if let first = flow.reviewTarget { flow.openReviewAll(first) }
      }
        .keyboardShortcut("r", modifiers: [.command, .option]).disabled(!results || flow?.reviewTarget == nil || reviewing)
      Button(flow.map { $0.runnable.isEmpty ? "Run" : "\($0.runTitle) Selected" } ?? "Run") {
        if let flow = now, flow.runArmed { flow.perform(flow.runnable) }
      }
        .keyboardShortcut(.return, modifiers: .command).disabled(!results || (flow?.runnable.isEmpty ?? true) || reviewing)
      Button(flow?.undoTarget.map { "Undo \($0.title)" } ?? "Undo Last Clean") { if let flow = now, let t = flow.undoTarget { flow.undo(t) } }
        .disabled(flow?.undoTarget == nil)
      Divider()
      Button("View Log") { now?.showLog = true }
        .keyboardShortcut("l").disabled(!results)
      Button("Start Over") { now?.managerTile = nil; now?.startOver() }
        .disabled(!results)
    }
  }
}


