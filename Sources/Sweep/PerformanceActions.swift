import AppKit
import SweepCore

/// What the Performance buttons do beyond running shell commands.
enum PerformanceActions {
  /// Runs the tasks Sweep does itself (memory, purgeable space). Returns error messages.
  static func runInProcess(_ tasks: [MaintenanceTask]) -> [String] {
    var errors: [String] = []
    if tasks.contains(.freeRAM) { MemoryReleaser.run() }
    if tasks.contains(.freePurgeable), MaintenanceTask.freePurgeable.runsInProcess, let e = recoverPurgeableInHelper() { errors.append(e) }
    if tasks.contains(.speedUpMail) { errors += speedUpMail() }
    return errors
  }

  /// Rebuild Mail Index: Mail is asked to quit (politely before this task), the index is
  /// compacted and re-imported, and Mail opens again in the background if it was running.
  static func speedUpMail(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
    let indexes: [URL]
    switch MailSpeedUp.find(home: home) {
    case .noAccess: return [MailSpeedUp.noAccess]
    case .noMailFolders: return [MailSpeedUp.noMailFolders]
    case .indexes(let found): indexes = found
    }
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: MailSpeedUp.mailBundleID).filter { !$0.isTerminated }
    let appURL = running.first?.bundleURL
    if !running.isEmpty {
      running.forEach { $0.terminate() }
      let deadline = Date().addingTimeInterval(20)
      while running.contains(where: { !$0.isTerminated }), Date() < deadline { Thread.sleep(forTimeInterval: 0.25) }
      if running.contains(where: { !$0.isTerminated }) { return [MailSpeedUp.mailDidNotQuit] }
    }
    let errors = MailSpeedUp.run(indexes, home: home)
    if let appURL {
      let config = NSWorkspace.OpenConfiguration()
      config.activates = false
      NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }
    return errors
  }

  /// Runs `Sweep --recover-purgeable` and reads its result, so a fault in the private API cannot quit Sweep.
  static func recoverPurgeableInHelper(arguments: [String] = ["--recover-purgeable"]) -> String? {
    guard let exe = Bundle.main.executableURL else { return "Sweep could not find itself." }
    let p = Process(), out = Pipe()
    p.executableURL = exe; p.arguments = arguments; p.standardOutput = out; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return error.localizedDescription }
    p.waitUntilExit()
    let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if p.terminationReason == .uncaughtSignal { return "Freeing purgeable space failed (the system call crashed); nothing else was affected." }
    if p.terminationStatus == 0 { return nil }
    return text.isEmpty ? "Freeing purgeable space failed." : text
  }

  /// Takes each item off the login item list; System Events is the fallback.
  static func removeLoginItems(_ items: [ScanItem]) -> [String] {
    items.compactMap { i in
      guard LoginItemList.remove(i.url) != nil else { return nil }
      let name = (i.note ?? i.url.deletingPathExtension().lastPathComponent).replacingOccurrences(of: "\"", with: "")
      return MaintenanceRunner.tool("/usr/bin/osascript", ["-e", "tell application \"System Events\" to delete login item \"\(name)\""])
    }
  }

  /// Stops each background job, then moves its plist to the Trash. Daemons and root-owned
  /// plists go in one administrator command.
  static func removeBackgroundItems(_ items: [ScanItem], home: URL) -> (Trasher.Result, [String]) {
    let plan = BackgroundItemRemoval.plan(items.map(\.url))
    for args in plan.userStops { _ = MaintenanceRunner.tool("/bin/launchctl", args) }  // not loaded is fine
    var r = Trasher(home: home).trash(plan.userTrash)
    let stuck = r.failed.map(\.0).filter { SafetyPolicy.canTrash($0, home: home) && FileManager.default.fileExists(atPath: $0.path) }
    let daemons = plan.adminItems.filter { SafetyPolicy.canTrash($0.plist, home: home) }
    var errors: [String] = []
    if !stuck.isEmpty || !daemons.isEmpty {
      let trash = home.appending(path: ".Trash")
      // One destination per item, shared by the helper's operations and the shell fallback.
      let dest = Dictionary((daemons.map(\.plist) + stuck).map { ($0, trash.appending(path: "\($0.lastPathComponent) \(UUID().uuidString.prefix(8))")) },
                            uniquingKeysWith: { a, _ in a })
      let to = { (u: URL) in dest[u] ?? trash.appending(path: u.lastPathComponent) }
      let cmd = BackgroundItemRemoval.adminCommand(daemons: daemons, plists: stuck, destination: to)
      let ops = BackgroundItemRemoval.adminOps(daemons: daemons, plists: stuck, destination: to)
      if let e = MaintenanceRunner.root(ops, fallback: cmd) {
        errors.append(e)
      } else {
        let done = Set(stuck + daemons.map(\.plist))
        let sizes = Dictionary(items.map { ($0.url, $0.size) }, uniquingKeysWith: { a, _ in a })
        r.failed.removeAll { done.contains($0.0) }
        r.freed += done.reduce(0) { $0 + (sizes[$1] ?? 0) }
      }
    }
    return (r, errors + r.failed.map { "\($0.0.lastPathComponent): \($0.1)" })
  }
}
