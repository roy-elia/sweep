import Foundation

/// One thing worth telling the person about, with where to go to act on it.
public struct Alert: Hashable, Sendable {
  public enum Kind: String, CaseIterable, Codable, Sendable {
    case lowDisk, memory, battery, scanOverdue, threats, updates, trash, behaviour
    case hungApps, deviceBattery, driveConnected, driveFull, trashedApp, quickCheckDone, screenCleaning

    public var title: String {
      switch self {
      case .lowDisk: "Low disk space"
      case .memory: "Memory pressure"
      case .battery: "Battery condition"
      case .scanOverdue: "Quick Check reminder"
      case .threats: "Threats found"
      case .updates: "App updates"
      case .trash: "Full Trash"
      case .behaviour: "Protection notice"
      case .hungApps: "Apps not responding"
      case .deviceBattery: "Device batteries"
      case .driveConnected: "Drive connected"
      case .driveFull: "External drive almost full"
      case .trashedApp: "Uninstall apps correctly"
      case .quickCheckDone: "Quick Check finished"
      case .screenCleaning: "Screen cleaning reminder"
      }
    }

    /// How long to wait before saying the same thing again.
    public var quietPeriod: TimeInterval {
      switch self {
      case .lowDisk: 12 * 3600
      case .memory: 6 * 3600
      case .battery: 30 * 86400
      case .scanOverdue: 7 * 86400
      case .threats: 0
      case .updates: 3 * 86400
      case .trash: 3 * 86400
      case .behaviour: 0
      case .hungApps: 3600
      case .deviceBattery: 12 * 3600
      case .driveConnected, .trashedApp, .quickCheckDone: 0
      case .driveFull: 86400
      case .screenCleaning: 14 * 86400
      }
    }

    /// The buttons the alert carries besides Ignore (clicking the alert itself opens `module`).
    public var actions: [AlertAction] {
      switch self {
      case .trash: [.emptyTrash]
      case .memory: [.freeUp]
      case .threats: [.review, .ignoreThreat]
      case .behaviour, .updates, .lowDisk, .scanOverdue: [.review]
      case .battery: []
      case .hungApps: [.forceQuit, .forceQuitAll]
      case .deviceBattery: [.seeDevices]
      case .driveConnected, .quickCheckDone: [.show]
      case .driveFull: [.scanDrive]
      case .trashedApp: [.uninstall]
      case .screenCleaning: [.tryNow]
      }
    }
  }

  public let kind: Kind
  public let title: String
  public let body: String
  public let module: String   // Module raw value to open on click
  /// What the buttons act on (process ids, an app's path, a drive's path, a threat's files); empty for most kinds.
  public var detail: [String] = []

  public init(kind: Kind, title: String, body: String, module: String, detail: [String] = []) {
    self.kind = kind; self.title = title; self.body = body; self.module = module; self.detail = detail
  }
}

/// A button on an alert.
public enum AlertAction: String, CaseIterable, Sendable {
  case emptyTrash, freeUp, review, forceQuit, forceQuitAll, uninstall, seeDevices, show, scanDrive, tryNow
  /// A threat alert's Ignore: its files go on the malware Ignore List (the alert kind itself is never muted).
  case ignoreThreat

  public var title: String {
    switch self {
    case .emptyTrash: "Empty Trash"
    case .freeUp: "Free Up"
    case .review: "Review"
    case .forceQuit: "Force Quit"
    case .forceQuitAll: "Force Quit Them All"
    case .uninstall: "Uninstall…"
    case .seeDevices: "Show All Devices"
    case .show: "Show"
    case .scanDrive: "Clean Up…"
    case .tryNow: "Try Now"
    case .ignoreThreat: "Ignore"
    }
  }

  /// Destructive buttons are drawn red and need the Mac unlocked.
  public var destructive: Bool { [.emptyTrash, .forceQuit, .forceQuitAll].contains(self) }
  public var identifier: String { "sweep.action.\(rawValue)" }
}

/// How long to keep an alert kind quiet when the person chooses Ignore.
public enum AlertIgnore: String, CaseIterable, Sendable {
  case untilTomorrow, day, threeDays, week, forever

  public var title: String {
    switch self {
    case .untilTomorrow: "Until Tomorrow"
    case .day: "Snooze 1 Day"
    case .threeDays: "Snooze 3 Days"
    case .week: "Snooze 1 Week"
    case .forever: "Forever"
    }
  }

  public var identifier: String { "sweep.ignore.\(rawValue)" }

  /// When the quiet ends; nil for Forever (the kind is switched off in Settings instead, where it can be turned back on).
  public func until(from now: Date, calendar: Calendar = .current) -> Date? {
    switch self {
    case .untilTomorrow: calendar.startOfDay(for: now.addingTimeInterval(86_400))
    case .day: now.addingTimeInterval(86_400)
    case .threeDays: now.addingTimeInterval(3 * 86_400)
    case .week: now.addingTimeInterval(7 * 86_400)
    case .forever: nil
    }
  }
}

/// What the person did with a notification.
public enum AlertResponse: Equatable, Sendable {
  case open, dismiss
  case action(AlertAction)
  case ignore(AlertIgnore)

  public init(identifier: String) {
    if let a = AlertAction.allCases.first(where: { $0.identifier == identifier }) { self = .action(a) }
    else if let i = AlertIgnore.allCases.first(where: { $0.identifier == identifier }) { self = .ignore(i) }
    else if identifier == "com.apple.UNNotificationDismissActionIdentifier" { self = .dismiss }
    else { self = .open }
  }
}

public struct AlertSettings: Codable, Equatable, Sendable {
  public var enabled = true
  public var off: [Alert.Kind] = []
  public var lowDiskGB: Int = 20
  /// Days between Quick Check reminders (3, 7, 14 or 30).
  public var careEveryDays: Int = 7
  /// The Trash alert fires when the Trash holds more than this (2 GB by default).
  public var trashGB: Int = 2
  /// Remind every two weeks to clean the screen (off until turned on).
  public var screenReminder = false
  public init() {}

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    // Kinds saved by a newer build are dropped rather than failing the whole load.
    off = (try c.decodeIfPresent([String].self, forKey: .off) ?? []).compactMap(Alert.Kind.init(rawValue:))
    lowDiskGB = try c.decodeIfPresent(Int.self, forKey: .lowDiskGB) ?? 20
    careEveryDays = try c.decodeIfPresent(Int.self, forKey: .careEveryDays) ?? 7
    trashGB = try c.decodeIfPresent(Int.self, forKey: .trashGB) ?? 2
    screenReminder = try c.decodeIfPresent(Bool.self, forKey: .screenReminder) ?? false
  }

  public func allows(_ k: Alert.Kind) -> Bool { enabled && !off.contains(k) }
}

/// Decides which alerts to send now, given readings and when each kind was last sent.
public enum AlertRules {
  public static func evaluate(stats: SystemStats, battery: BatteryInfo?, lastScans: [String: Date],
                              lastSent: [Alert.Kind: Date], settings: AlertSettings, trashBytes: Int64 = 0,
                              topMemory: [String] = [], ignored: [Alert.Kind: Date] = [:], now: Date = Date()) -> [Alert] {
    var out: [Alert] = []
    let careEvery = Double(max(1, settings.careEveryDays)) * 86400
    func quiet(_ k: Alert.Kind) -> Bool {
      guard let t = lastSent[k] else { return false }
      return now.timeIntervalSince(t) < (k == .scanOverdue ? careEvery : k.quietPeriod)
    }
    func add(_ a: Alert) { if settings.allows(a.kind), !quiet(a.kind), !isIgnored(a.kind, ignored, now) { out.append(a) } }

    let freeGB = Double(stats.diskFree) / 1_000_000_000
    if stats.diskTotal > 0, freeGB < Double(settings.lowDiskGB) {
      add(Alert(kind: .lowDisk, title: "The startup disk is nearly full",
                body: "Only \(ByteFormat.string(stats.diskFree)) left. Run Cleanup to get space back.", module: "cleanup"))
    }
    if stats.memoryFraction > 0.92 {
      add(Alert(kind: .memory, title: "Your Mac is short on memory",
                body: "\(Int(stats.memoryFraction * 100))% in use." + (topMemory.isEmpty ? "" : " Using the most: \(list(topMemory.prefix(3))).")
                  + " Quit apps you are not using, or Free Up to release inactive memory.", module: "performance"))
    }
    if let b = battery, b.healthPercent < 80 {
      add(Alert(kind: .battery, title: "Your battery is wearing out",
                body: "After \(b.cycles) cycles it keeps \(b.healthPercent)% of its original capacity.", module: "myActivity"))
    }
    let lastCare = lastScans["quickCheck"]
    if lastCare.map({ now.timeIntervalSince($0) > careEvery }) ?? true {
      let days = max(1, settings.careEveryDays)
      let ago = days == 7 ? "a week" : days == 14 ? "two weeks" : days == 30 ? "a month" : "\(days) days"
      add(Alert(kind: .scanOverdue, title: "Time for Quick Check",
                body: lastCare == nil ? "Run your first Quick Check scan." : "Your last Quick Check scan was over \(ago) ago.", module: "quickCheck"))
    }
    if settings.trashGB > 0, trashBytes > Int64(settings.trashGB) * 1_000_000_000 {
      add(Alert(kind: .trash, title: "Your Trash is getting full",
                body: "It holds \(ByteFormat.string(trashBytes)). Empty it to get the space back.", module: "cleanup"))
    }
    return out
  }

  /// A threat the monitor or the background scan found, naming the file, its kind and where it is.
  public static func threats(_ urls: [URL], home: URL, lastSent: [Alert.Kind: Date], settings: AlertSettings, now: Date = Date()) -> Alert? {
    guard let first = urls.first, settings.allows(.threats),
          lastSent[.threats].map({ now.timeIntervalSince($0) >= Alert.Kind.threats.quietPeriod }) ?? true else { return nil }
    let title = urls.count == 1 ? "Threat found: \(first.lastPathComponent)" : "\(urls.count) threats found"
    let lead = "\(first.lastPathComponent) (\(threatKind(first))) in \(place(first.deletingLastPathComponent(), home: home))"
    let more = urls.count == 1 ? "" : urls.count == 2 ? " and \(urls[1].lastPathComponent)" : " and \(urls.count - 1) more"
    return Alert(kind: .threats, title: title, body: lead + more + ". Review it in Protection or ignore it.", module: "protection",
                 detail: urls.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString })
  }

  /// The background scan found nothing.
  public static func allClear(lastSent: [Alert.Kind: Date], settings: AlertSettings) -> Alert? {
    guard settings.allows(.threats) else { return nil }
    return Alert(kind: .threats, title: "Nothing harmful found", body: "The background scan found no malware.", module: "protection")
  }

  static func threatKind(_ url: URL) -> String {
    switch url.pathExtension.lowercased() {
    case "app": "app"
    case "dmg", "iso": "disk image"
    case "pkg", "mpkg": "installer"
    case "zip", "jar", "tar", "tgz", "gz", "bz2", "xz", "7z", "rar": "archive"
    case "plist": "startup item"
    case "sh", "command", "py", "pl", "rb", "scpt", "js": "script"
    case "dylib", "so", "bundle", "plugin", "kext": "plug-in"
    default: url.isFileURL ? "program" : "setting"
    }
  }

  static func place(_ folder: URL, home: URL) -> String {
    let p = folder.standardizedFileURL.path, h = home.standardizedFileURL.path
    if p == h { return "your home folder" }
    if p.hasPrefix(h + "/") { return "~" + p.dropFirst(h.count) }
    return p
  }

  /// Alerts that come from scan results rather than readings.
  public static func afterScan(threats: Int, updates: Int, lastSent: [Alert.Kind: Date], settings: AlertSettings,
                               ignored: [Alert.Kind: Date] = [:], now: Date = Date()) -> [Alert] {
    var out: [Alert] = []
    func ok(_ k: Alert.Kind) -> Bool {
      settings.allows(k) && !isIgnored(k, ignored, now) && (lastSent[k].map { now.timeIntervalSince($0) >= k.quietPeriod } ?? true)
    }
    if threats > 0, ok(.threats) {
      out.append(Alert(kind: .threats, title: "\(threats) suspicious item\(threats == 1 ? "" : "s") found",
                       body: "Check them in Protection before they run again.", module: "protection"))
    }
    if updates > 0, ok(.updates) {
      out.append(Alert(kind: .updates, title: "\(updates) app update\(updates == 1 ? "" : "s") available",
                       body: "Open Applications to see which apps have new versions.", module: "applications"))
    }
    return out
  }

  /// Ignored until a time that has not come yet.
  public static func isIgnored(_ k: Alert.Kind, _ ignored: [Alert.Kind: Date], _ now: Date) -> Bool {
    ignored[k].map { now < $0 } ?? false
  }

  /// "A, B and C".
  static func list<S: Sequence>(_ names: S) -> String where S.Element == String {
    let a = Array(names)
    guard let last = a.last, a.count > 1 else { return a.joined() }
    return a.dropLast().joined(separator: ", ") + " and " + last
  }
}

// MARK: Background alerts (hung apps, devices, drives, trashed apps)

/// Default values; these are Sweep's choices.
public enum BackgroundAlertDefaults {
  /// An app must stay unresponsive this long before it is reported.
  public static let hungGrace: TimeInterval = 60
  /// A connected device's battery at or below this percent is low.
  public static let deviceLowPercent = 20
  /// An external drive with less than this share free is almost full.
  public static let driveFullFraction = 0.10
}

/// Remembers since when each app has been unresponsive, and reports the ones past the grace period.
public struct HungAppTracker: Sendable {
  public struct App: Hashable, Sendable {
    public let pid: Int32
    public let name: String
    public init(pid: Int32, name: String) { self.pid = pid; self.name = name }
  }
  private var since: [App: Date] = [:]
  public let grace: TimeInterval
  public init(grace: TimeInterval = BackgroundAlertDefaults.hungGrace) { self.grace = grace }

  /// `unresponsive` is this check's list; an app that answers again is forgotten.
  public mutating func update(unresponsive: [App], now: Date = Date()) -> [App] {
    let current = Set(unresponsive)
    since = since.filter { current.contains($0.key) }
    for a in unresponsive where since[a] == nil { since[a] = now }
    return unresponsive.filter { now.timeIntervalSince(since[$0] ?? now) >= grace }
  }
}

public extension AlertRules {
  /// Keeps the alerts the settings allow and that are not in a quiet period or ignored.
  static func admit(_ alerts: [Alert], lastSent: [Alert.Kind: Date], settings: AlertSettings, ignored: [Alert.Kind: Date] = [:], now: Date = Date()) -> [Alert] {
    alerts.filter { a in
      settings.allows(a.kind) && !isIgnored(a.kind, ignored, now)
        && (lastSent[a.kind].map { now.timeIntervalSince($0) >= a.kind.quietPeriod } ?? true)
    }
  }

  static func hungApps(_ apps: [HungAppTracker.App]) -> Alert? {
    guard let first = apps.first else { return nil }
    let title = apps.count == 1 ? "\(first.name) is not responding" : "\(apps.count) apps are not responding"
    return Alert(kind: .hungApps, title: title,
                 body: apps.count == 1 ? "Force quit it to get back to work. Unsaved changes in it will be lost."
                   : "\(list(apps.map(\.name))) is not responding. Force quitting restores your Mac but discards unsaved changes.",
                 module: "performance", detail: apps.map { String($0.pid) })
  }

  static func deviceBatteries(_ devices: [(name: String, percent: Int)], low: Int = BackgroundAlertDefaults.deviceLowPercent) -> Alert? {
    let weak = devices.filter { $0.percent <= low }.sorted { $0.percent < $1.percent }
    guard let first = weak.first else { return nil }
    return Alert(kind: .deviceBattery, title: weak.count == 1 ? "\(first.name) needs charging" : "\(weak.count) devices need charging",
                 body: weak.map { "\($0.name): \($0.percent)%" }.joined(separator: ", "), module: "quickCheck", detail: weak.map(\.name))
  }

  /// One alert for each drive in `now` that was not in `before`.
  static func drivesConnected(before: [Drive], now: [Drive]) -> [Alert] {
    let had = Set(before.map(\.url))
    return now.filter { !had.contains($0.url) }.map {
      Alert(kind: .driveConnected, title: "\"\($0.name)\" connected",
            body: "\(ByteFormat.string($0.free)) available of \(ByteFormat.string($0.total)).", module: "quickCheck", detail: [$0.url.path])
    }
  }

  static func drivesAlmostFull(_ drives: [Drive], fraction: Double = BackgroundAlertDefaults.driveFullFraction) -> [Alert] {
    drives.filter { $0.total > 0 && Double($0.free) / Double($0.total) < fraction }.map {
      Alert(kind: .driveFull, title: "\"\($0.name)\" is almost full",
            body: "Only \(ByteFormat.string($0.free)) left. Clean up its junk to get space back.", module: "quickCheck", detail: [$0.url.path])
    }
  }

  /// Quick Check finished while Sweep was in the background: a scan (with what it found) or a clean (with what it freed).
  static func quickCheckDone(cleaned: Int64?, found: Int64 = 0, settings: AlertSettings) -> Alert? {
    guard settings.allows(.quickCheckDone) else { return nil }
    if let cleaned {
      return Alert(kind: .quickCheckDone, title: "Quick Check cleanup finished",
                   body: cleaned > 0 ? "\(ByteFormat.string(cleaned)) cleaned. Show the results in Sweep." : "Every task ran. Show the results in Sweep.",
                   module: "quickCheck")
    }
    return Alert(kind: .quickCheckDone, title: "Quick Check scan finished",
                 body: found > 0 ? "\(ByteFormat.string(found)) of junk and more is ready to review." : "Tasks are waiting for you.",
                 module: "quickCheck")
  }

  /// The two-week reminder to wipe the screen, when it is turned on and the screen was last cleaned long enough ago.
  static func screenCleaningDue(lastCleaned: Date?, settings: AlertSettings, lastSent: [Alert.Kind: Date], now: Date = Date()) -> Alert? {
    guard settings.screenReminder else { return nil }
    let every = Alert.Kind.screenCleaning.quietPeriod
    if let l = lastCleaned, now.timeIntervalSince(l) < every { return nil }
    let a = Alert(kind: .screenCleaning, title: "Time to wipe your screen", body: "Screen Wipe Mode locks the keyboard so you can wipe the screen and keys.",
                  module: "toolkit")
    return admit([a], lastSent: lastSent, settings: settings, now: now).first
  }

  /// Apps that appeared in the Trash since the last look.
  static func trashedApps(before: Set<String>, now: [URL]) -> [Alert] {
    now.filter { $0.pathExtension == "app" && !before.contains($0.lastPathComponent) }.map {
      let name = $0.deletingPathExtension().lastPathComponent
      return Alert(kind: .trashedApp, title: "Uninstall \(name) correctly",
                   body: "Moving an app to the Trash leaves its support files behind. Sweep can find and remove them too.",
                   module: "applications", detail: [$0.path])
    }
  }
}
