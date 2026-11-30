import AppKit
import SweepCore

/// Readings the Mac health score needs that are slow to take (Trash size, the drive's S.M.A.R.T. status),
/// refreshed off the main thread and kept between looks.
@MainActor @Observable
final class HealthState {
  static let shared = HealthState()
  var trashBytes: Int64?
  var smartStatus: String?
  @ObservationIgnored private var refreshing = false

  func refresh(home: URL) {
    guard !refreshing else { return }
    refreshing = true
    Task.detached(priority: .utility) {
      let bytes = FileSizer.size(of: home.appending(path: ".Trash"))
      let smart = Self.readSMART()
      await MainActor.run { self.trashBytes = bytes; self.smartStatus = smart; self.refreshing = false }
    }
  }

  /// "Verified", "Failing" or nil, from `diskutil info /`.
  nonisolated static func readSMART() -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
    p.arguments = ["info", "-plist", "/"]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])?["SMARTStatus"] as? String
  }

  static let skippedKey = "recommendationsSkipped"
  static let screenCleaningKey = "lastScreenCleaning"
  var skipped: [String: Date] = (UserDefaults.standard.dictionary(forKey: skippedKey) as? [String: Date]) ?? [:] {
    didSet { UserDefaults.standard.set(skipped, forKey: Self.skippedKey) }
  }
}

/// Numbers Activity keeps beside the cleanup log.
@MainActor enum ActivityRecords {
  static var key = "malwareTally"
  static var malware: MalwareTally {
    get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(MalwareTally.self, from: $0) } ?? MalwareTally() }
    set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
  }

  /// After a scan: the files a malware check went through, and what it found.
  static func recordScan(_ flow: ModuleFlow) {
    for t in flow.tiles where t.id == "threats" || t.id == "care.protection" {
      guard let files = t.filesScanned, !t.stopped else { continue }
      malware.add(files: files, threats: t.items.count)
    }
  }
}

extension AppModel {
  /// Everything the shared score reads, as it is right now.
  func healthInputs() -> HealthInputs {
    let h = HealthState.shared
    var i = HealthInputs()
    i.threats = MalwareWatch.shared.flagged.count
    i.monitorOn = settings.malwareMonitor
    i.fullDiskAccess = fullDiskAccess
    i.diskFree = stats.diskFree; i.diskTotal = stats.diskTotal
    i.trashBytes = h.trashBytes
    i.trashLimit = Int64(max(1, settings.alerts.trashGB)) * 1_000_000_000
    i.batteryHealth = battery?.healthPercent; i.batteryCycles = battery?.cycles
    i.driveFailing = h.smartStatus == "Failing"
    i.uptime = LiveStats.uptime()
    i.lastScans = lastScans
    i.menuOn = UserDefaults.standard.object(forKey: MenuSettings.enabledKey) as? Bool ?? true
    i.lastScreenCleaning = UserDefaults.standard.object(forKey: HealthState.screenCleaningKey) as? Date
    i.skipped = h.skipped
    return i
  }

  /// The one Mac health result, shown by the menu and by Activity.
  var health: HealthReport { HealthReport.make(healthInputs()) }

  func skip(_ r: Recommendation) { HealthState.shared.skipped[r.id] = Date() }

  /// Does what a recommendation's button says.
  func perform(_ r: Recommendation) {
    switch r.target {
    case .monitor: settings.malwareMonitor = true; applySettings()
    case .diskAccess: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    case .trash: Notifier.shared.handlers.emptyTrash(); HealthState.shared.refresh(home: locations.home)
    case .screenCleaning: ScreenCleaning.start()
    case .settings: NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    case .none:
      if r.id == "battery" || r.id == "driveHealth" { NSWorkspace.shared.open(URL(string: "https://support.apple.com/mac")!) } else { skip(r) }
    default:
      guard let m = Module(rawValue: r.target.rawValue) else { return }
      navigate(to: m); MainWindow.show(model: self)
      if r.id != "threats" { flow(m).scan() }
    }
  }
}
