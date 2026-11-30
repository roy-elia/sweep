import Foundation

/// Battery condition read from `ioreg -rn AppleSmartBattery`.
public struct BatteryInfo: Equatable, Sendable {
  public let maxCapacity: Int     // mAh the battery holds now
  public let designCapacity: Int  // mAh it held new
  public let cycles: Int

  public var healthPercent: Int { designCapacity > 0 ? Int((Double(maxCapacity) / Double(designCapacity) * 100).rounded()) : 0 }

  /// Parses top-level `"Key" = value` lines; nil on Macs without a battery.
  public static func parse(_ text: String) -> BatteryInfo? {
    var v: [String: Int] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
      let t = line.trimmingCharacters(in: .whitespaces)
      guard t.hasPrefix("\""), let eq = t.range(of: "\" = ") else { continue }
      let key = String(t[t.index(after: t.startIndex)..<eq.lowerBound])
      if let n = Int(t[eq.upperBound...]) { v[key] = n }
    }
    guard let design = v["DesignCapacity"], design > 0, let max = v["AppleRawMaxCapacity"] ?? v["NominalChargeCapacity"] else { return nil }
    return BatteryInfo(maxCapacity: max, designCapacity: design, cycles: v["CycleCount"] ?? 0)
  }

  public static func read() -> BatteryInfo? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
    p.arguments = ["-rn", "AppleSmartBattery"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return parse(String(decoding: data, as: UTF8.self))
  }
}

public enum HealthGrade: String, Sendable, Comparable {
  case good = "Good", fair = "Fair", critical = "Critical"
  var rank: Int { switch self { case .good: 0; case .fair: 1; case .critical: 2 } }
  public static func < (a: HealthGrade, b: HealthGrade) -> Bool { a.rank < b.rank }
}

public struct Recommendation: Hashable, Sendable {
  public enum Target: String, Sendable { case quickCheck, cleanup, protection, performance, applications, clutter, diskMap, none
    /// Not modules: turn the monitor on, open Full Disk Access, empty the Trash, Screen Cleaning, Settings.
    case monitor, diskAccess, trash, screenCleaning, settings }
  public let title: String
  public let detail: String
  public let grade: HealthGrade
  public let target: Target
  /// Stable name, for Skip.
  public var id: String = ""
  /// The button's words.
  public var action: String = "Open"
}

/// Turns readings into a grade and a short list of things worth doing, through the one shared `HealthScore`.
public struct HealthReport: Sendable {
  public let grade: HealthGrade
  public let recommendations: [Recommendation]
  /// The five-level grade and score the menu shows too.
  public var level: HealthLevel = .good
  public var score = 100

  public static func make(_ inputs: HealthInputs, now: Date = Date()) -> HealthReport {
    let s = HealthScore.make(inputs, now: now)
    return HealthReport(grade: s.level.grade, recommendations: s.recommendations, level: s.level, score: s.score)
  }

  /// Readings only, for callers without protection, Trash or drive state.
  public static func make(stats: SystemStats, battery: BatteryInfo?, lastScans: [String: Date], now: Date = Date()) -> HealthReport {
    var i = HealthInputs()
    i.diskFree = stats.diskFree; i.diskTotal = stats.diskTotal
    i.batteryHealth = battery?.healthPercent; i.batteryCycles = battery?.cycles
    i.lastScans = lastScans; i.lastScreenCleaning = now
    return make(i, now: now)
  }
}

/// Files checked by malware scans, recorded from each finished scan (Sweep keeps no count from before it
/// started recording), by month so the page can show this month's share.
public struct MalwareTally: Codable, Equatable, Sendable {
  public var filesByMonth: [String: Int] = [:]
  public var threatsFound = 0
  public var scans = 0
  public var since: Date?
  public init() {}

  public var files: Int { filesByMonth.values.reduce(0, +) }

  static func month(_ d: Date, _ calendar: Calendar) -> String {
    let c = calendar.dateComponents([.year, .month], from: d)
    return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
  }

  public mutating func add(files: Int, threats: Int, at now: Date = Date(), calendar: Calendar = .current) {
    filesByMonth[Self.month(now, calendar), default: 0] += files
    threatsFound += threats
    scans += 1
    if since == nil { since = now }
  }

  public func thisMonth(_ now: Date = Date(), calendar: Calendar = .current) -> Int { filesByMonth[Self.month(now, calendar)] ?? 0 }
}

/// Sums from the cleanup log for the activity page.
public struct ActivitySummary: Sendable {
  public let since: Date?
  public let bytesFreed: Int64
  public let itemsRemoved: Int
  public let tasksRun: Int
  public let byTool: [(tool: String, bytes: Int64)]
  /// Freed bytes split into System Junk, Personal Files and Applications (in that order, empty ones left out).
  public var byGroup: [(group: String, bytes: Int64)] = []
  /// Freed this calendar month.
  public var thisMonth: Int64 = 0

  public static let groups = ["System Junk", "Personal Files", "Applications"]

  /// Which of the three groups a log entry's bytes count towards.
  public static func group(module: String, tool: String) -> String {
    let t = tool.lowercased()
    if module == "applications" || ["uninstall", "leftover", "update", "installer", "binaries", "unused apps"].contains(where: t.contains) {
      return "Applications"
    }
    if ["clutter", "diskMap", "cloudFiles"].contains(module)
        || ["large", "duplicate", "similar", "downloads", "cloud", "disk map", "disk image", "clutter"].contains(where: t.contains) {
      return "Personal Files"
    }
    return "System Junk"
  }

  public static func from(_ entries: [LogEntry], now: Date = Date(), calendar: Calendar = .current) -> ActivitySummary {
    let freed = entries.reduce(0) { $0 + $1.bytes }
    let tasks = entries.filter { $0.bytes == 0 }.reduce(0) { $0 + $1.items.count }
    let removed = entries.filter { $0.bytes > 0 }.reduce(0) { $0 + $1.items.count }
    let byTool = Dictionary(grouping: entries.filter { $0.bytes > 0 }, by: \.tool).map { ($0.key, $0.value.reduce(0) { $0 + $1.bytes }) }.sorted { $0.1 > $1.1 }
    var s = ActivitySummary(since: entries.map(\.date).min(), bytesFreed: freed, itemsRemoved: removed, tasksRun: tasks, byTool: byTool)
    let grouped = Dictionary(grouping: entries.filter { $0.bytes > 0 }) { group(module: $0.module, tool: $0.tool) }
    s.byGroup = groups.compactMap { g in grouped[g].map { (g, $0.reduce(0) { $0 + $1.bytes }) } }
    s.thisMonth = entries.filter { calendar.isDate($0.date, equalTo: now, toGranularity: .month) }.reduce(0) { $0 + $1.bytes }
    return s
  }
}
