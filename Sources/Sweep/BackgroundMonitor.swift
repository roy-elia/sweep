import AppKit
import OSLog
import SweepCore

private let trashLog = Logger(subsystem: "local.sweep", category: "trash")

/// Asks the window server whether each app on screen is answering events, as Force Quit Applications does.
/// The calls are private (looked up at run time); where they are missing every app counts as responsive.
enum HungAppProbe {
  private typealias Connection = @convention(c) () -> Int32
  private typealias Unresponsive = @convention(c) (Int32, UnsafePointer<UInt32>) -> UInt8
  private typealias ProcessForPID = @convention(c) (Int32, UnsafeMutablePointer<UInt32>) -> Int32

  private static let calls: (Connection, Unresponsive, ProcessForPID)? = {
    guard let cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
          let services = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW),
          let c = dlsym(cg, "CGSMainConnectionID"), let u = dlsym(cg, "CGSEventIsAppUnresponsive"),
          let p = dlsym(services, "GetProcessForPID") else { return nil }
    return (unsafeBitCast(c, to: Connection.self), unsafeBitCast(u, to: Unresponsive.self), unsafeBitCast(p, to: ProcessForPID.self))
  }()

  static func isUnresponsive(_ pid: pid_t) -> Bool {
    guard let (connection, unresponsive, processFor) = calls else { return false }
    var psn: [UInt32] = [0, 0]
    guard processFor(pid, &psn) == 0 else { return false }
    return unresponsive(connection(), psn) != 0
  }

  /// Apps with a Dock icon that are not answering right now.
  static func unresponsiveApps() -> [HungAppTracker.App] {
    NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid() }
      .filter { isUnresponsive($0.processIdentifier) }
      .map { HungAppTracker.App(pid: $0.processIdentifier, name: $0.localizedName ?? "An app") }
  }
}

/// The background checks behind the menu's alerts: apps that stop responding, connected devices running low,
/// drives being connected or filling up, and apps dragged to the Trash. Each feeds `Notifier`.
@MainActor
final class BackgroundMonitor {
  static let shared = BackgroundMonitor()

  private var tracker = HungAppTracker()
  private var timer: Timer?
  private var ticks = 0
  private var trashSource: DispatchSourceFileSystemObject?
  private var trashNames: Set<String> = []
  private weak var model: AppModel?
  /// Replaced in the self-test so no real app is probed.
  var probe: () -> [HungAppTracker.App] = { HungAppProbe.unresponsiveApps() }

  func start(model: AppModel) {
    self.model = model
    timer?.invalidate()
    // Every 15 s: hung apps. Every 5 min (20 ticks): device batteries and nearly full drives.
    timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    watchTrash(model.locations.home.appending(path: ".Trash"))
  }

  private func tick() {
    guard let model else { return }
    checkHungApps(model)
    ticks += 1
    if ticks % 20 == 1 {
      checkDevices(model)
      model.notifier.send(admit(AlertRules.drivesAlmostFull(model.drives), model))
    }
  }

  private func admit(_ alerts: [Alert], _ model: AppModel) -> [Alert] {
    AlertRules.admit(alerts, lastSent: model.notifier.lastSent, settings: model.settings.alerts, ignored: model.notifier.ignored)
  }

  @discardableResult
  func checkHungApps(_ model: AppModel, now: Date = Date()) -> [Alert] {
    guard model.settings.alerts.allows(.hungApps) else { return [] }
    let hung = tracker.update(unresponsive: probe(), now: now)
    let out = admit(AlertRules.hungApps(hung).map { [$0] } ?? [], model)
    model.notifier.send(out)
    return out
  }

  func checkDevices(_ model: AppModel) {
    guard model.settings.alerts.allows(.deviceBattery) else { return }
    let bt = LiveStats.devices().compactMap { d in d.percent.map { (name: d.name, percent: $0) } }
    let phones = MobileDevices.shared.phones.values.map { (name: $0.name, percent: $0.percent) }
    model.notifier.send(admit(AlertRules.deviceBatteries(bt + phones).map { [$0] } ?? [], model))
  }

  /// Called when the list of drives changes: a new drive is announced, and a nearly full one offered a clean up.
  func drivesChanged(before: [Drive], after: [Drive], model: AppModel) {
    let added = Set(after.map(\.url)).subtracting(before.map(\.url))
    model.notifier.send(admit(AlertRules.drivesConnected(before: before, now: after)
                              + AlertRules.drivesAlmostFull(after.filter { added.contains($0.url) }), model))
  }

  /// Watches the Trash folder; an app that lands in it gets the offer to remove its leftovers too.
  private func watchTrash(_ trash: URL) {
    trashSource?.cancel()
    trashNames = Set((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? [])
    let fd = open(trash.path, O_EVTONLY)
    guard fd >= 0 else { trashLog.error("cannot watch the Trash (errno \(errno))"); return }   // no Full Disk Access
    trashLog.info("watching the Trash")
    let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
    src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.trashChanged(trash) } }
    src.setCancelHandler { close(fd) }
    src.resume()
    trashSource = src
  }

  func trashChanged(_ trash: URL) {
    let now = (try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []
    defer { trashNames = Set(now.map(\.lastPathComponent)) }
    guard let model else { return }
    let offers = AlertRules.trashedApps(before: trashNames, now: now)
    trashLog.info("Trash changed: \(offers.count) new app(s)")
    guard !offers.isEmpty else { return }
    // Sweep offers the uninstall only when the app left files behind and no other copy is installed.
    let loc = model.locations
    Task {
      let kept = await Task.detached(priority: .utility) {
        let finder = LeftoverFinder(locations: loc)
        return offers.filter { a in
          guard let p = a.detail.first, let found = finder.trashedApp(URL(fileURLWithPath: p)) else { return false }
          return !NSWorkspace.shared.urlsForApplications(withBundleIdentifier: found.app.bundleID).contains { !AppRecord.isTrashPath($0) }
        }
      }.value
      let out = admit(kept, model)
      trashLog.info("trashed apps: \(kept.count) with leftovers, \(out.count) allowed")
      guard !out.isEmpty else { return }
      // Sweep drops its issue pop-over from the menu-bar icon instead of sending a notification.
      TrashedAppsPopover.shared.offer(out.compactMap { $0.detail.first.map(URL.init(fileURLWithPath:)) }, model: model)
    }
  }
}
