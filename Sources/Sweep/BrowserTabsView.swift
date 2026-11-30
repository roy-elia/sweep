import AppKit
import SweepCore
import SwiftUI
import UserNotifications

// Browser Tabs: Sweep's own tab manager for Chromium browsers. It needs no setup: tabs come from each browser's
// scripting interface (macOS asks once per browser for permission), memory and processor use from sampling the
// browser's processes. Pausing tabs and open times need Sweep's browser extension (see BrowserBridge).

/// Runs AppleScript through `osascript` (off the main thread; the script is passed on standard input).
enum BrowserScriptRunner {
  static func run(_ source: String) -> Result<String, BrowserScriptError> {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-"]
    let input = Pipe(), out = Pipe(), err = Pipe()
    p.standardInput = input; p.standardOutput = out; p.standardError = err
    do { try p.run() } catch { return .failure(.other(error.localizedDescription)) }
    input.fileHandleForWriting.write(Data(source.utf8))
    try? input.fileHandleForWriting.close()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return .failure(BrowserScriptError(stderr: errText)) }
    var s = String(decoding: data, as: UTF8.self)
    if s.hasSuffix("\n") { s.removeLast() }
    return .success(s)
  }
}

enum BrowserScriptError: Error, Equatable {
  case notAllowed, notRunning, other(String)

  init(stderr: String) {
    if stderr.contains("-1743") { self = .notAllowed }
    else if stderr.contains("-600") || stderr.contains("-609") { self = .notRunning }
    else { self = .other(stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  var message: String {
    switch self {
    case .notAllowed: "Sweep is not allowed to control this browser. Turn it on in System Settings › Privacy & Security › Automation."
    case .notRunning: "The browser quit."
    case .other(let s): s.isEmpty ? "The browser did not answer." : s
    }
  }
}

/// The running Chromium browsers Sweep knows, with their app folder.
@MainActor func runningBrowsers() -> [(kind: BrowserKind, bundlePath: String)] {
  var seen = Set<BrowserKind>()
  return NSWorkspace.shared.runningApplications.compactMap { app in
    guard let id = app.bundleIdentifier, let k = BrowserKind(bundleID: id), let url = app.bundleURL, seen.insert(k).inserted else { return nil }
    return (k, url.path)
  }.sorted { $0.kind < $1.kind }
}

/// Samples every given browser with one `ps` call (off the main thread).
func sampleBrowsers(_ browsers: [(kind: BrowserKind, bundlePath: String)]) -> [BrowserKind: BrowserUsage] {
  guard !browsers.isEmpty, let out = BrowserProcessUsage.defaultRunner(BrowserProcessUsage.psArguments) else { return [:] }
  var r: [BrowserKind: BrowserUsage] = [:]
  for b in browsers { r[b.kind] = BrowserProcessUsage.parse(out, bundlePath: b.bundlePath) }
  return r
}

@MainActor @Observable
final class BrowserTabsStore {
  static let shared = BrowserTabsStore()

  /// Tabs from the scripting interface, for browsers without the extension connected.
  private var scriptTabs: [BrowserTab] = []
  /// Tabs from the extension, by host socket (one per browser profile).
  private var bridgeTabs: [String: (browser: BrowserKind, tabs: [BrowserTab])] = [:]
  private(set) var usage: [BrowserKind: BrowserUsage] = [:]
  private(set) var browsers: [BrowserKind] = []
  private(set) var errors: [BrowserKind: String] = [:]
  private(set) var loading = false
  private(set) var lastRefresh: Date?
  private var refs: [String: BrowserScripts.Ref] = [:]
  private var numbering: [BrowserKind: [String: Int]] = [:]

  init() {
    BrowserBridgeClient.shared.onSnapshot = { path, kind, snapshot in
      let tabs = snapshot.map { BrowserBridge.tabs(from: $0, browser: kind) }
      Task { @MainActor in BrowserTabsStore.shared.apply(path: path, browser: kind, tabs: tabs) }
    }
  }

  /// Browsers whose tabs come from Sweep's extension (open times, pause and resume work there).
  var bridgedBrowsers: Set<BrowserKind> { Set(bridgeTabs.values.map(\.browser)) }

  var tabs: [BrowserTab] {
    let bridged = bridgedBrowsers
    return scriptTabs.filter { !bridged.contains($0.browser) } + bridgeTabs.keys.sorted().flatMap { bridgeTabs[$0]!.tabs }
  }

  var duplicates: [DuplicateTabGroup] { BrowserTabLogic.duplicates(tabs) }

  private func apply(path: String, browser: BrowserKind, tabs: [BrowserTab]?) {
    bridgeTabs[path] = tabs.map { (browser, $0) }
    if tabs != nil, !browsers.contains(browser) { browsers = (browsers + [browser]).sorted() }
  }

  private func socket(of t: BrowserTab) -> String? {
    bridgeTabs.first { $0.value.browser == t.browser && $0.value.tabs.contains { $0.tabID == t.tabID } }?.key
  }

  func refresh() {
    guard !loading else { return }
    loading = true
    BrowserBridgeClient.shared.connectAll()
    let running = runningBrowsers()
    // A browser whose extension answers needs no script (and no Automation permission).
    let bridged = bridgedBrowsers.union(BrowserBridgeClient.shared.connectedBrowsers)
    let numbering = self.numbering
    Task.detached(priority: .userInitiated) {
      var tabs: [BrowserTab] = [], refs: [String: BrowserScripts.Ref] = [:], errors: [BrowserKind: String] = [:]
      var numbering = numbering
      for b in running where !bridged.contains(b.kind) {
        switch BrowserScriptRunner.run(BrowserScripts.list(bundleID: b.kind.bundleID)) {
        case .success(let text):
          var n = numbering[b.kind] ?? [:]
          for (t, r) in BrowserScripts.parse(text, browser: b.kind, numbering: &n) { tabs.append(t); refs[t.id] = r }
          numbering[b.kind] = n
        case .failure(let e): errors[b.kind] = e.message
        }
      }
      let usage = sampleBrowsers(running)
      await MainActor.run { [tabs, refs, errors, numbering] in
        self.scriptTabs = tabs; self.refs = refs; self.errors = errors; self.numbering = numbering
        self.usage = usage; self.browsers = running.map(\.kind)
        self.loading = false; self.lastRefresh = Date()
      }
    }
  }

  /// Sends one request per profile to the extension; returns the tabs it could not take.
  private func sendToBridge(_ type: String, _ list: [BrowserTab]) -> [BrowserTab] {
    var rest: [BrowserTab] = [], byPath: [String: [Int]] = [:]
    for t in list { if let p = socket(of: t) { byPath[p, default: []].append(t.tabID) } else { rest.append(t) } }
    for (p, ids) in byPath where !BrowserBridgeClient.shared.send(.init(type, tabIds: ids), to: p) {
      rest += list.filter { ids.contains($0.tabID) && socket(of: $0) == p }
    }
    return rest
  }

  /// Closes the tabs (through the extension, or one script per browser), then lists again.
  func close(_ list: [BrowserTab]) {
    let rest = sendToBridge("close", list)
    let byBrowser = Dictionary(grouping: rest.compactMap { t in refs[t.id].map { (t.browser, $0) } }, by: \.0)
    let ids = Set(rest.map(\.id))
    scriptTabs.removeAll { ids.contains($0.id) }
    guard !byBrowser.isEmpty else { return }
    Task.detached(priority: .userInitiated) {
      for (kind, pairs) in byBrowser { _ = BrowserScriptRunner.run(BrowserScripts.close(bundleID: kind.bundleID, pairs.map(\.1))) }
      await MainActor.run { self.refresh() }
    }
  }

  /// Pause frees a tab's memory and keeps its place (the browser's own discard); the tab in front is skipped.
  func pause(_ list: [BrowserTab]) { _ = sendToBridge("discard", list.filter { !$0.active && !$0.paused }) }
  func resume(_ list: [BrowserTab]) { _ = sendToBridge("reload", list.filter(\.paused)) }
  func canPause(_ t: BrowserTab) -> Bool { bridgedBrowsers.contains(t.browser) }

  func focus(_ t: BrowserTab) {
    if sendToBridge("focus", [t]).isEmpty { NSRunningApplication.runningApplications(withBundleIdentifier: t.browser.bundleID).first?.activate(); return }
    guard let r = refs[t.id] else { return }
    Task.detached { _ = BrowserScriptRunner.run(BrowserScripts.focus(bundleID: t.browser.bundleID, r)) }
  }
}

// MARK: Window

@MainActor enum BrowserTabsWindow {
  private static var window: NSWindow?

  static func show() {
    if window == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                       styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
      w.title = "Browser Tabs"
      w.isReleasedWhenClosed = false
      w.appearance = NSAppearance(named: .darkAqua)
      w.minSize = NSSize(width: 560, height: 420)
      w.contentView = NSHostingView(rootView: BrowserTabsView(store: .shared))
      w.center()
      window = w
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
    BrowserTabsStore.shared.refresh()
  }
}

/// Three steps the owner takes in the browser (Sweep cannot load an extension itself), and turning it off.
struct BrowserExtensionSetupSheet: View {
  let done: () -> Void
  @State private var on = BrowserBridgeSetup.isOn
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Browser Cleanup").font(.title2.weight(.semibold))
      Text("Sweep's browser extension adds a toolbar button showing Chrome's CPU and memory use, the heaviest tabs, duplicate and old tabs, and a searchable list of every tab you can pause or close. It also tells Sweep how long each tab has been open so Sweep can pause them. It only talks to Sweep on this Mac and sends nothing elsewhere.")
        .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
      if on {
        VStack(alignment: .leading, spacing: 8) {
          Text("1. In Chrome (or Brave, Edge, Arc, Vivaldi), open the address chrome://extensions")
          Text("2. Turn on Developer mode (top right).")
          // The Open panel hides ~/Library, so dragging the folder onto the page is the dependable way in.
          Text("3. Click Show Folder in Finder and drag the BrowserExtension folder onto the Extensions page. (Or click Load unpacked, press ⌘⇧G, paste the path from Copy Folder Path, press Return and click Select.)")
          Text("4. Click the puzzle-piece button in the toolbar and pin Sweep Browser Cleanup.")
        }
        .textSelection(.enabled)
        HStack {
          Button("Show Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([BrowserBridge.extensionFolder()]) }
          Button("Copy Folder Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(BrowserBridge.extensionFolder().path, forType: .string) }
          Button("Copy Address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("chrome://extensions", forType: .string) }
        }
      }
      if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
      HStack {
        if on {
          Button("Turn Off") { BrowserBridgeSetup.turnOff(); on = false }
            .help("Removes Sweep's helper files. Remove the extension itself in chrome://extensions.")
        }
        Spacer()
        if on { Button("Done", action: done).keyboardShortcut(.defaultAction) }
        else {
          Button("Cancel", action: done).keyboardShortcut(.cancelAction)
          Button("Turn On") { error = BrowserBridgeSetup.turnOn(); on = BrowserBridgeSetup.isOn }
            .keyboardShortcut(.defaultAction).accessibilityIdentifier("browserTabs.turnOn")
        }
      }
    }
    .padding(22).frame(width: 500)
  }
}

struct BrowserTabsView: View {
  @Bindable var store: BrowserTabsStore
  @State private var page = Page.all
  @State private var search = ""
  @State private var sort = TabSort.window
  @AppStorage(BrowserMemoryAlert.enabledKey) private var alertOn = true
  @AppStorage("browserOldTabLimit") private var oldLimitRaw = OldTabLimit.standard.rawValue
  @State private var showSetup = false

  enum Page: String, CaseIterable { case all = "All Tabs", duplicates = "Duplicates", old = "Old Tabs" }

  private var oldLimit: OldTabLimit { OldTabLimit(rawValue: oldLimitRaw) ?? .standard }
  private var oldTabs: [BrowserTab] { BrowserTabLogic.oldTabs(store.tabs, limit: oldLimit) }
  private var pages: [Page] { BrowserTabLogic.agesKnown(store.tabs) ? Page.allCases : [.all, .duplicates] }

  private func pageTitle(_ p: Page) -> String {
    switch p {
    case .all: "All Tabs (\(store.tabs.count))"
    case .duplicates: "Duplicates (\(store.duplicates.reduce(0) { $0 + $1.close.count }))"
    case .old: "Old Tabs (\(oldTabs.count))"
    }
  }

  private var shown: [BrowserTab] { BrowserTabLogic.sort(BrowserTabLogic.search(store.tabs, search), by: sort) }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      usageRow
      HStack {
        Picker("", selection: $page) { ForEach(pages, id: \.self) { Text(pageTitle($0)).tag($0) } }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
          .accessibilityIdentifier("browserTabs.page")
        Spacer()
        if page == .all {
          Picker("Sort", selection: $sort) { ForEach(TabSort.allCases.filter { $0 != .age || BrowserTabLogic.agesKnown(store.tabs) }, id: \.self) { Text($0.rawValue).tag($0) } }
            .fixedSize()
          TextField("Search tabs", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
            .accessibilityIdentifier("browserTabs.search")
        }
        Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
          .help("List the tabs again").accessibilityLabel("Refresh").disabled(store.loading)
      }
      ForEach(store.browsers.filter { store.errors[$0] != nil }, id: \.self) { k in
        Label("\(k.title): \(store.errors[k] ?? "")", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
      }
      switch page {
      case .all: allTabs
      case .duplicates: duplicatesList
      case .old: oldTabsList
      }
      extensionRow
      Toggle("Notify me when a browser uses more than \(Int(BrowserMemoryAlert.defaultThreshold * 100)) % of memory", isOn: $alertOn)
        .font(.callout).accessibilityIdentifier("browserTabs.alert")
    }
    .padding(18)
    .frame(minWidth: 560, minHeight: 420)
    .sheet(isPresented: $showSetup) { BrowserExtensionSetupSheet { showSetup = false; store.refresh() } }
  }

  private var oldTabsList: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Open longer than").foregroundStyle(.secondary)
        Picker("", selection: $oldLimitRaw) {
          ForEach(OldTabLimit.allCases + [.days(7), .days(30)], id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
        .labelsHidden().fixedSize().accessibilityLabel("Old tab limit")
        Spacer()
      }
      List { ForEach(oldTabs) { TabRow(tab: $0, store: store) } }
        .overlay { if oldTabs.isEmpty { Text("No old tabs").foregroundStyle(.secondary) } }
      HStack {
        Text("Open time is counted from when Sweep's extension first saw the tab. Pinned tabs and the tab in front are kept.")
          .font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("Close \(oldTabs.count) Old Tabs") { store.close(oldTabs) }
          .disabled(oldTabs.isEmpty).accessibilityIdentifier("browserTabs.closeOld")
      }
    }
  }

  /// Pausing and open times need Sweep's extension; this row says whether it is on and offers to set it up.
  private var extensionRow: some View {
    HStack {
      if !store.bridgedBrowsers.isEmpty {
        Label("Sweep's extension is connected in \(store.bridgedBrowsers.sorted().map(\.title).joined(separator: ", ")).", systemImage: "checkmark.circle")
          .font(.callout).foregroundStyle(.secondary)
        Spacer()
        let others = store.tabs.filter { store.canPause($0) && !$0.active && !$0.paused }
        Button("Pause \(others.count) Background Tabs") { store.pause(others) }.disabled(others.isEmpty)
          .help("Frees their memory; each tab reloads when you click it")
      } else {
        Text("To pause tabs and see how long they have been open, add Sweep's extension to your browser.")
          .font(.callout).foregroundStyle(.secondary)
        Spacer()
      }
      Button(BrowserBridgeSetup.isOn ? "Extension…" : "Set Up Extension…") { showSetup = true }
        .accessibilityIdentifier("browserTabs.setup")
    }
  }

  private var usageRow: some View {
    HStack(spacing: 12) {
      if store.browsers.isEmpty && !store.loading {
        Text("No supported browser is open. Sweep lists tabs from Chrome, Brave, Edge, Arc, Vivaldi and Chromium.")
          .foregroundStyle(.secondary)
      }
      ForEach(store.browsers, id: \.self) { k in
        let u = store.usage[k] ?? BrowserUsage()
        VStack(alignment: .leading, spacing: 2) {
          Text(k.title).font(.headline)
          Text("\(store.tabs.filter { $0.browser == k }.count) tabs · \(ByteCountFormatter.string(fromByteCount: u.memoryBytes, countStyle: .memory)) · CPU \(Int(u.cpuPercent.rounded())) %")
            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(10).background(Color.ink(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
      }
      Spacer()
      if store.loading { ProgressView().controlSize(.small) }
    }
  }

  private var allTabs: some View {
    List {
      ForEach(shown) { t in TabRow(tab: t, store: store) }
    }
    .overlay { if shown.isEmpty && !store.loading { Text(search.isEmpty ? "No tabs" : "No tabs match").foregroundStyle(.secondary) } }
  }

  private var duplicatesList: some View {
    VStack(alignment: .leading, spacing: 8) {
      List {
        ForEach(store.duplicates) { g in
          Section("\(g.keep.title.isEmpty ? g.url : g.keep.title) — \(g.close.count + 1) copies") {
            TabRow(tab: g.keep, store: store, note: "Kept")
            ForEach(g.close) { TabRow(tab: $0, store: store) }
          }
        }
      }
      .overlay { if store.duplicates.isEmpty && !store.loading { Text("No duplicate tabs").foregroundStyle(.secondary) } }
      HStack {
        Spacer()
        Button("Close \(BrowserTabLogic.duplicatesToClose(store.tabs).count) Duplicates") { store.close(BrowserTabLogic.duplicatesToClose(store.tabs)) }
          .disabled(store.duplicates.isEmpty).keyboardShortcut(.defaultAction)
          .accessibilityIdentifier("browserTabs.closeDuplicates")
      }
    }
  }
}

private struct TabRow: View {
  let tab: BrowserTab
  let store: BrowserTabsStore
  var note: String? = nil

  var body: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(tab.title.isEmpty ? tab.url : tab.title).lineLimit(1)
        Text([tab.site, tab.incognito ? "Incognito" : nil, store.browsers.count > 1 ? tab.browser.title : nil, tab.active ? "Showing" : nil]
              .compactMap { $0 }.joined(separator: " · "))
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
      if tab.paused { Text("Paused").font(.caption).foregroundStyle(.secondary) }
      if store.canPause(tab) && !tab.active {
        Button { tab.paused ? store.resume([tab]) : store.pause([tab]) } label: { Image(systemName: tab.paused ? "play.circle" : "pause.circle") }
          .buttonStyle(.borderless).help(tab.paused ? "Resume this tab" : "Pause this tab").accessibilityLabel("\(tab.paused ? "Resume" : "Pause") \(tab.title)")
      }
      Button { store.focus(tab) } label: { Image(systemName: "arrow.up.forward.app") }
        .buttonStyle(.borderless).help("Show this tab").accessibilityLabel("Show \(tab.title)")
      Button { store.close([tab]) } label: { Image(systemName: "xmark.circle.fill") }
        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Close this tab").accessibilityLabel("Close \(tab.title)")
    }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) { store.focus(tab) }
  }
}

// MARK: Toolkit card

struct BrowserTabsCard: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Image(systemName: "macwindow.on.rectangle").font(.system(size: 20)).foregroundStyle(.primary)
        .frame(width: 36, height: 36).cardSurface(0.18, radius: 10)
        .accessibilityHidden(true)
      Text("Browser Tabs").font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary)
      Text("See every open tab in Chrome and other Chromium browsers, how much memory they use, and close duplicates.")
        .font(.system(size: 14)).softWhite(Palette.secondaryText).lineSpacing(3).lineLimit(3, reservesSpace: true)
      Spacer(minLength: 0)
      HStack { Spacer(); ReviewChip(title: "Open", prominent: true) { BrowserTabsWindow.show() }.accessibilityIdentifier("tools.browserTabs") }
    }
    .padding(.horizontal, 22).padding(.vertical, 20)
    .frame(maxWidth: .infinity, minHeight: 241, alignment: .topLeading)
    .cardSurface(0.24, radius: 14)
  }

  static func matches(_ search: String) -> Bool {
    search.isEmpty || ["browser tabs", "chrome", "tabs"].contains { $0.contains(search.lowercased()) || search.lowercased().contains($0) }
  }
}

// MARK: High-memory alert

/// Samples the running browsers every 10 minutes and posts "memory use is high" at most every 6 hours per browser.
@MainActor final class BrowserMemoryWatch {
  static let shared = BrowserMemoryWatch()
  static let userInfoKey = "browserTabs"
  private var timer: Timer?

  func start() {
    UserDefaults.standard.register(defaults: [BrowserMemoryAlert.enabledKey: true])
    BrowserBridgeSetup.refreshIfOn()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { _ in Task { @MainActor in BrowserMemoryWatch.shared.check() } }
  }

  var lastSent: [BrowserKind: Date] {
    get {
      let raw = UserDefaults.standard.dictionary(forKey: BrowserMemoryAlert.lastSentKey) as? [String: Date] ?? [:]
      return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in BrowserKind(rawValue: k).map { ($0, v) } })
    }
    set { UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }), forKey: BrowserMemoryAlert.lastSentKey) }
  }

  func check() {
    guard UserDefaults.standard.bool(forKey: BrowserMemoryAlert.enabledKey) else { return }
    let running = runningBrowsers()
    guard !running.isEmpty else { return }
    Task.detached(priority: .utility) {
      let usage = sampleBrowsers(running)
      await MainActor.run { BrowserMemoryWatch.shared.post(usage) }
    }
  }

  private func post(_ usage: [BrowserKind: BrowserUsage]) {
    let notices = BrowserMemoryAlert.evaluate(usage, totalRAM: Int64(ProcessInfo.processInfo.physicalMemory), lastSent: lastSent)
    guard !notices.isEmpty else { return }
    var sent = lastSent
    for n in notices {
      sent[n.browser] = Date()
      guard Bundle.main.bundleIdentifier != nil else { continue }   // the debug binary has no Notification Center
      let c = UNMutableNotificationContent()
      c.title = n.title; c.body = n.body; c.sound = .default
      c.userInfo = ["module": "toolkit", Self.userInfoKey: true]
      c.threadIdentifier = "browserMemory"
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sweep.browserMemory.\(n.browser.rawValue)", content: c, trigger: nil))
    }
    lastSent = sent
  }
}
