import Foundation

/// The five Mac health levels, best first.
public enum HealthLevel: Int, Comparable, CaseIterable, Sendable {
  case excellent, good, fair, requiresAttention, critical
  public static func < (a: HealthLevel, b: HealthLevel) -> Bool { a.rawValue < b.rawValue }
  public var title: String {
    switch self { case .excellent: "Excellent"; case .good: "Good"; case .fair: "Fair"; case .requiresAttention: "Requires Attention"; case .critical: "Critical" }
  }
  /// The three-step grade older screens use.
  public var grade: HealthGrade {
    switch self { case .excellent, .good: .good; case .fair, .requiresAttention: .fair; case .critical: .critical }
  }
  /// The cut-offs on the 0–100 score.
  public static func of(score: Int) -> HealthLevel {
    score >= 90 ? .excellent : score >= 75 ? .good : score >= 55 ? .fair : score >= 35 ? .requiresAttention : .critical
  }
}

/// Everything the score looks at. Each reading is optional where a Mac may not have it.
public struct HealthInputs: Sendable {
  public var threats = 0
  public var monitorOn = true
  public var fullDiskAccess = true
  public var diskFree: Int64 = 0
  public var diskTotal: Int64 = 0
  public var trashBytes: Int64?
  public var trashLimit: Int64 = 2_000_000_000
  public var batteryHealth: Int?
  public var batteryCycles: Int?
  /// S.M.A.R.T. says the start-up drive is failing.
  public var driveFailing = false
  public var uptime: TimeInterval?
  public var lastScans: [String: Date] = [:]
  public var menuOn = true
  public var lastScreenCleaning: Date?
  /// Recommendations put away with Skip, by id, and when.
  public var skipped: [String: Date] = [:]
  public init() {}
}

/// One shared Mac health score and recommendation list for the menu and Activity: start at 100, take off
/// a penalty for every problem found, and map what is left to five levels. Found threats are always Critical.
/// The penalties and day counts are Sweep's own choices.
public struct HealthScore: Sendable {
  public let score: Int
  public let level: HealthLevel
  /// Most urgent first; skipped ones are left out.
  public let recommendations: [Recommendation]

  /// How long Skip puts a recommendation away.
  public static let skipFor: TimeInterval = 7 * 86_400

  public static func make(_ i: HealthInputs, now: Date = Date()) -> HealthScore {
    var penalty = 0
    var recs: [(Recommendation, Int)] = []   // with a priority, lower first
    func add(_ id: String, _ title: String, _ detail: String, _ grade: HealthGrade, _ target: Recommendation.Target, _ action: String,
             penalty p: Int, priority: Int) {
      penalty += p
      recs.append((Recommendation(title: title, detail: detail, grade: grade, target: target, id: id, action: action), priority))
    }
    func days(_ key: String) -> Double { i.lastScans[key].map { now.timeIntervalSince($0) / 86_400 } ?? .infinity }

    if i.threats > 0 {
      add("threats", "Threats need your attention", "\(i.threats) \(i.threats == 1 ? "threat" : "threats") found. Review and remove to stay protected.",
          .critical, .protection, "Check and Remove", penalty: 100, priority: 0)
    }
    if !i.monitorOn {
      add("monitorOff", "Malware monitor is off", "Turn on Malware Monitor to catch threats as they arrive.",
          .fair, .monitor, "Turn On", penalty: 15, priority: 1)
    }
    if i.driveFailing {
      add("driveHealth", "Drive health is poor", "The start-up drive reports it is failing. Back up now and plan to replace it.",
          .critical, .none, "Learn More", penalty: 45, priority: 2)
    }
    if !i.fullDiskAccess {
      add("diskAccess", "Give Sweep Full Disk Access", "Give Sweep full access in System Settings to include junk it can't see now.",
          .fair, .diskAccess, "Allow Access…", penalty: 0, priority: 3)
    }
    let free = i.diskTotal > 0 ? Double(i.diskFree) / Double(i.diskTotal) : 1
    if free < 0.10 {
      add("lowDisk", "Disk space is low", "Only \(ByteFormat.string(i.diskFree)) of storage left.",
          free < 0.03 ? .critical : .fair, .quickCheck, "Run Quick Check", penalty: free < 0.03 ? 40 : 20, priority: 4)
    }
    if let b = i.batteryHealth, b < 60 {
      add("battery", "Battery health is poor", "It keeps \(b)% of its original capacity\(i.batteryCycles.map { " after \($0) cycles" } ?? ""). Consider a battery replacement.",
          .critical, .none, "Learn More", penalty: 25, priority: 5)
    }
    if let t = i.trashBytes, t > i.trashLimit {
      add("trash", "Empty the Trash", "It holds \(ByteFormat.string(t)) you could have back.", .fair, .trash, "Empty Trash", penalty: 5, priority: 6)
    }
    let care = days("quickCheck")
    if care > 7 {
      add("quickCheck", care.isInfinite ? "Quick Check has not run yet" : "Your Mac needs some attention",
          care.isInfinite ? "One scan checks junk, threats, speed, apps and clutter." : "No Quick Check for over a week.",
          .fair, .quickCheck, "Run Quick Check", penalty: 10, priority: 7)
    }
    // Each module that has gone long without a scan; Quick Check counts for all of them.
    for (key, limit, title, detail, action, target, p) in [
      ("protection", 14.0, "Look for malware", "No malware check in the last two weeks.", "Run Threat Scan", Recommendation.Target.protection, 5),
      ("cleanup", 14.0, "Clear out junk", "No junk cleanup in the last two weeks.", "Find Junk", .cleanup, 3),
      ("performance", 30.0, "Run maintenance tasks", "Maintenance tasks have not run this month.", "Check Performance", .performance, 3),
      ("applications", 30.0, "Manage your apps", "Apps were not checked for updates and leftovers this month.", "Review Applications", .applications, 3),
      ("clutter", 30.0, "See what uses your storage", "Large, old and duplicate files were not reviewed this month.", "Scan Duplicates & Clutter", .clutter, 2),
    ] where min(days(key), care) > limit {
      add(key, title, detail, .good, target, action, penalty: p, priority: 8)
    }
    if let up = i.uptime, up > 7 * 86_400 {
      add("restart", "Restart your Mac", "Up for \(Int(up / 86_400)) days without a restart.", .good, .none, "OK", penalty: 5, priority: 9)
    }
    if !i.menuOn {
      add("menuOff", "The menu bar item is off", "Switch it on to see health details here.", .good, .settings, "Open Settings…", penalty: 0, priority: 10)
    }
    if i.lastScreenCleaning.map({ now.timeIntervalSince($0) > 30 * 86_400 }) ?? true {
      add("screen", "Time to wipe the screen", "Wipe the screen safely with Screen Wipe Mode.",
          .good, .screenCleaning, "Try Screen Wipe Mode", penalty: 0, priority: 11)
    }

    let score = max(0, 100 - penalty)
    let level = i.threats > 0 ? .critical : HealthLevel.of(score: score)
    let shown = recs.sorted { $0.1 < $1.1 }.map(\.0).filter { r in i.skipped[r.id].map { now.timeIntervalSince($0) > skipFor } ?? true }
    return HealthScore(score: score, level: level, recommendations: shown)
  }
}
