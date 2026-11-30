import AppKit
import SweepCore
import UserNotifications

/// Sends Sweep's alerts through Notification Center and opens the right module on click.
/// Checks readings every 30 minutes while Sweep runs (the menu bar item keeps it running).
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = Notifier()

  private let defaultsKey: String
  private let poster: ((Alert) -> Void)?
  private var timer: Timer?
  /// Opens a module by its raw value (set by the app).
  var open: (String) -> Void = { _ in }

  /// `poster` replaces Notification Center (self-test); `defaultsKey` keeps its memory apart.
  init(defaultsKey: String = "alertsLastSent", poster: ((Alert) -> Void)? = nil) {
    self.defaultsKey = defaultsKey
    self.poster = poster
  }

  var lastSent: [Alert.Kind: Date] {
    get {
      let raw = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Date] ?? [:]
      return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Alert.Kind(rawValue: k).map { ($0, v) } })
    }
    set { UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }), forKey: defaultsKey) }
  }

  /// Kinds the person chose to Ignore, and until when.
  var ignored: [Alert.Kind: Date] {
    get {
      let raw = UserDefaults.standard.dictionary(forKey: defaultsKey + ".ignored") as? [String: Date] ?? [:]
      return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Alert.Kind(rawValue: k).map { ($0, v) } })
    }
    set { UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }), forKey: defaultsKey + ".ignored") }
  }

  /// Ends an Ignore early (the kind's switch was turned back on in Settings).
  func clearIgnore(_ k: Alert.Kind) { ignored[k] = nil }

  /// What an alert's buttons do. The self-test swaps in fakes, so nothing is emptied, freed or force quit.
  struct Handlers {
    /// Asks "Empty the Trash?" first, then empties it.
    var emptyTrash: @MainActor () -> Void = { Notifier.confirmEmptyTrash() }
    var freeUp: @MainActor () -> Void = { Task.detached { _ = MaintenanceRunner.run([.freeRAM]) } }
    var forceQuit: @MainActor ([pid_t]) -> Void = { pids in pids.forEach { NSRunningApplication(processIdentifier: $0)?.forceTerminate() } }
    var uninstall: @MainActor (URL) -> Void = { _ in }
    var seeDevices: @MainActor () -> Void = {}
    var cleanDrive: @MainActor (URL) -> Void = { _ in }
    var showDrive: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    var screenCleaning: @MainActor () -> Void = { ScreenCleaning.start() }
  }
  var handlers = Handlers()
  /// Turns a kind off in Settings (Ignore → Forever).
  var turnOff: (Alert.Kind) -> Void = { _ in }

  static func confirmEmptyTrash() {
    let a = NSAlert()
    a.messageText = "Empty the Trash?"
    a.informativeText = "Items in the Trash are deleted for good. This cannot be undone."
    a.addButton(withTitle: "Empty Trash")
    a.addButton(withTitle: "Cancel")
    a.buttons.first?.hasDestructiveAction = true
    NSApp.activate()
    guard a.runModal() == .alertFirstButtonReturn else { return }
    if let e = TrashBin.empty() {
      let f = NSAlert(); f.messageText = "The Trash was not emptied"; f.informativeText = e; f.runModal()
    }
  }

  /// Acts on a click on an alert or one of its buttons.
  func handle(_ response: AlertResponse, kind: Alert.Kind?, module: String, detail: [String], now: Date = Date()) {
    switch response {
    case .dismiss: return
    case .open: open(module)
    case .ignore(let i):
      guard let kind else { return }
      if let until = i.until(from: now) { ignored[kind] = until } else { turnOff(kind) }
    case .action(let a):
      switch a {
      case .emptyTrash: handlers.emptyTrash()
      case .freeUp: handlers.freeUp()
      case .review: open(module)
      case .forceQuit: handlers.forceQuit(detail.prefix(1).compactMap { pid_t($0) })
      case .forceQuitAll: handlers.forceQuit(detail.compactMap { pid_t($0) })
      case .uninstall: detail.first.map { handlers.uninstall(URL(fileURLWithPath: $0)) }
      case .seeDevices: handlers.seeDevices()
      case .show: if let p = detail.first { handlers.showDrive(URL(fileURLWithPath: p)) } else { open(module) }
      case .scanDrive: detail.first.map { handlers.cleanDrive(URL(fileURLWithPath: $0)) }
      case .tryNow: handlers.screenCleaning()
      case .ignoreThreat: MalwareWatch.shared.ignore(detail)
      }
    }
  }

  /// One notification category per alert kind: its buttons, then the Ignore choices.
  static func categories() -> Set<UNNotificationCategory> {
    Set(Alert.Kind.allCases.map { k in
      let buttons = k.actions.map { UNNotificationAction(identifier: $0.identifier, title: $0.title, options: $0.destructive ? [.destructive, .authenticationRequired, .foreground] : [.foreground]) }
      // Threat alerts are never muted for a while: their Ignore is per file (`ignoreThreat`).
      let ignore = k == .threats ? [] : AlertIgnore.allCases.map { UNNotificationAction(identifier: $0.identifier, title: "Ignore \($0.title)", options: []) }
      return UNNotificationCategory(identifier: k.rawValue, actions: buttons + ignore, intentIdentifiers: [], options: [])
    })
  }

  private var center: UNUserNotificationCenter? {
    // Notification Center needs a real app bundle; the debug binary has none.
    Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
  }

  func start(model: AppModel) {
    center?.delegate = self
    center?.setNotificationCategories(Self.categories())
    turnOff = { [weak model] k in
      guard let model, !model.settings.alerts.off.contains(k) else { return }
      model.settings.alerts.off.append(k); model.applySettings()
    }
    handlers.uninstall = { [weak model] url in
      // The app is already in the Trash: the Uninstaller opens on it with the files it left behind ticked.
      guard let model else { return }
      model.navigate(to: .applications); MainWindow.show(model: model)
      let loc = model.locations
      Task {
        let found = await Task.detached(priority: .userInitiated) { LeftoverFinder(locations: loc).trashedApp(url)?.app }.value
        guard let app = found else { model.flow(.applications).scan(); return }
        model.openUninstaller(on: app)
      }
    }
    handlers.cleanDrive = { [weak model] url in
      guard let model, let d = model.drives.first(where: { $0.url.path == url.path }) else { return }
      model.cleanDrive(d)   // shows what it found and asks first
    }
    handlers.seeDevices = { PanelRouter.open(.devices) }
    BackgroundMonitor.shared.start(model: model)
    model.flow(.quickCheck).onCleaned = { [weak self, weak model] _, bytes in
      guard let self, let model, !NSApp.isActive else { return }
      self.quickCheckFinished(cleaned: bytes, settings: model.settings.alerts)
    }
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self, weak model] _ in
      Task { @MainActor in if let model { self?.checkReadings(model) } }
    }
    // First check a minute after launch, so it never fires during startup.
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self, weak model] in if let model { self?.checkReadings(model) } }
    BrowserMemoryWatch.shared.start()
  }

  /// Asks macOS for permission; macOS only shows its prompt once.
  func requestPermission(_ done: @escaping @MainActor (Bool) -> Void = { _ in }) {
    guard let center else { done(false); return }
    center.requestAuthorization(options: [.alert, .sound]) { ok, _ in Task { @MainActor in done(ok) } }
  }

  func permissionStatus(_ done: @escaping @MainActor (UNAuthorizationStatus) -> Void) {
    guard let center else { done(.denied); return }
    center.getNotificationSettings { s in let status = s.authorizationStatus; Task { @MainActor in done(status) } }
  }

  @discardableResult
  func checkReadings(_ model: AppModel) -> [Alert] {
    model.refreshStats()
    // The apps using the most memory are named only when the memory alert is about to fire.
    let top = model.stats.memoryFraction > 0.92 ? LiveStats.topProcesses(byMemory: true, limit: 3).map(\.name) : []
    let alerts = AlertRules.evaluate(stats: model.stats, battery: model.battery ?? BatteryInfo.read(), lastScans: model.lastScans,
                                     lastSent: lastSent, settings: model.settings.alerts, topMemory: top, ignored: ignored)
      + (AlertRules.screenCleaningDue(lastCleaned: UserDefaults.standard.object(forKey: HealthState.screenCleaningKey) as? Date,
                                      settings: model.settings.alerts, lastSent: lastSent).map { [$0] } ?? [])
    send(alerts)
    guard poster == nil, Bundle.main.bundleIdentifier != nil else { return alerts }
    // The Trash is sized off the main thread; its alert follows when the size is known.
    if model.settings.alerts.allows(.trash) {
      let settings = model.settings.alerts, sent = lastSent, ign = ignored
      Task.detached(priority: .utility) {
        let bytes = FileSizer.size(of: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash"))
        var quiet = SystemStats(); quiet.memoryTotal = 1
        let trash = AlertRules.evaluate(stats: quiet, battery: nil, lastScans: ["quickCheck": Date()], lastSent: sent, settings: settings,
                                        trashBytes: bytes, ignored: ign)
          .filter { $0.kind == .trash }
        await MainActor.run { self.send(trash) }
      }
    }
    MalwareWatch.shared.backgroundScanIfDue(model: model)
    return alerts
  }

  /// After a scan finishes while Sweep is in the background.
  @discardableResult
  func afterScan(threats: Int, updates: Int, settings: AlertSettings) -> [Alert] {
    let alerts = AlertRules.afterScan(threats: threats, updates: updates, lastSent: lastSent, settings: settings, ignored: ignored)
    send(alerts)
    return alerts
  }

  /// Threats from the monitor or the background scan: one alert naming the file, with Review and Ignore buttons.
  func threats(_ urls: [URL], settings: AlertSettings) {
    guard let a = AlertRules.threats(urls, home: FileManager.default.homeDirectoryForCurrentUser, lastSent: lastSent, settings: settings) else { return }
    send([a])
  }

  /// The background scan's all-clear.
  func allClear(settings: AlertSettings) {
    if let a = AlertRules.allClear(lastSent: lastSent, settings: settings) { send([a]) }
  }

  /// Quick Check finished a scan (cleaned nil) or a clean while Sweep was not in front.
  @discardableResult
  func quickCheckFinished(cleaned: Int64?, found: Int64 = 0, settings: AlertSettings) -> [Alert] {
    let a = AlertRules.quickCheckDone(cleaned: cleaned, found: found, settings: settings).map { [$0] } ?? []
    let out = AlertRules.admit(a, lastSent: lastSent, settings: settings, ignored: ignored)
    send(out)
    return out
  }

  func send(_ alerts: [Alert]) {
    guard !alerts.isEmpty else { return }
    var sent = lastSent
    for a in alerts {
      sent[a.kind] = Date()
      if a.kind == .threats { Sounds.play(.malwareAlert) }
      if let poster { poster(a); continue }
      guard let center else { continue }
      let c = UNMutableNotificationContent()
      c.title = a.title
      c.body = a.body
      c.sound = .default
      c.userInfo = ["module": a.module, "kind": a.kind.rawValue, "detail": a.detail]
      c.categoryIdentifier = a.kind.rawValue
      c.threadIdentifier = a.kind.rawValue
      center.add(UNNotificationRequest(identifier: "sweep.\(a.kind.rawValue)", content: c, trigger: nil))
    }
    lastSent = sent
  }

  /// A test notification from Settings, so you can see what they look like.
  func sendSample() {
    let a = Alert(kind: .scanOverdue, title: "Sweep notifications are on", body: "Click to open Quick Check.", module: "quickCheck")
    guard let center else { return }
    let c = UNMutableNotificationContent()
    c.title = a.title; c.body = a.body; c.sound = .default; c.userInfo = ["module": a.module]
    center.add(UNNotificationRequest(identifier: "sweep.sample", content: c, trigger: nil))
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    [.banner, .sound]
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    let module = info["module"] as? String ?? "quickCheck"
    // The browser memory alert posts its own notification (no Alert.Kind); clicking it opens Browser Tabs.
    if info[BrowserMemoryWatch.userInfoKey] != nil {
      await MainActor.run { self.open(module); BrowserTabsWindow.show() }
      return
    }
    let kind = (info["kind"] as? String).flatMap(Alert.Kind.init(rawValue:))
    let detail = info["detail"] as? [String] ?? []
    let r = AlertResponse(identifier: response.actionIdentifier)
    await MainActor.run { self.handle(r, kind: kind, module: module, detail: detail) }
  }
}
