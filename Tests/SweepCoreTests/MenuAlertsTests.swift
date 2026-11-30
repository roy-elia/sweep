import Foundation
import Testing
@testable import SweepCore

// Menu-bar alerts, their buttons and Ignore choices, and the menu's health readings.

private func calmStats() -> SystemStats {
  var s = SystemStats()
  s.diskTotal = 500_000_000_000; s.diskFree = 300_000_000_000; s.memoryTotal = 100; s.memoryUsed = 10
  return s
}

@Test func trashAlertDefaultsToTwoGigabytesAndOffersEmptyTrash() throws {
  #expect(AlertSettings().trashGB == 2)
  let old = try JSONDecoder().decode(AlertSettings.self, from: Data(#"{"enabled":true}"#.utf8))
  #expect(old.trashGB == 2)
  let now = Date()
  let a = AlertRules.evaluate(stats: calmStats(), battery: nil, lastScans: ["quickCheck": now], lastSent: [:], settings: AlertSettings(),
                              trashBytes: 2_500_000_000, now: now)
  #expect(a.map(\.kind) == [.trash])
  #expect(Alert.Kind.trash.actions == [.emptyTrash])
  #expect(Alert.Kind.memory.actions == [.freeUp])
  #expect(Alert.Kind.threats.actions == [.review, .ignoreThreat])
  #expect(AlertAction.emptyTrash.title == "Empty Trash" && AlertAction.freeUp.title == "Free Up" && AlertAction.review.title == "Review")
}

@Test func memoryAlertNamesTheAppsUsingTheMost() {
  var s = calmStats(); s.memoryUsed = 95
  let a = AlertRules.evaluate(stats: s, battery: nil, lastScans: ["quickCheck": Date()], lastSent: [:], settings: AlertSettings(),
                              topMemory: ["Safari", "Xcode", "Mail"])
  #expect(a.first?.kind == .memory)
  #expect(a.first?.body.contains("Safari, Xcode and Mail") == true)
}

@Test func ignoreChoicesSilenceAKindUntilTheirEnd() {
  let cal = Calendar(identifier: .gregorian)
  let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 15))!
  #expect(AlertIgnore.untilTomorrow.until(from: now, calendar: cal) == cal.date(from: DateComponents(year: 2026, month: 11, day: 21)))
  #expect(AlertIgnore.day.until(from: now, calendar: cal) == now.addingTimeInterval(86_400))
  #expect(AlertIgnore.threeDays.until(from: now, calendar: cal) == now.addingTimeInterval(3 * 86_400))
  #expect(AlertIgnore.week.until(from: now, calendar: cal) == now.addingTimeInterval(7 * 86_400))
  #expect(AlertIgnore.forever.until(from: now, calendar: cal) == nil)
  #expect(AlertIgnore.allCases.map(\.title) == ["Until Tomorrow", "Snooze 1 Day", "Snooze 3 Days", "Snooze 1 Week", "Forever"])

  var s = calmStats(); s.diskFree = 5_000_000_000
  let ignored: [Alert.Kind: Date] = [.lowDisk: now.addingTimeInterval(3600)]
  #expect(AlertRules.evaluate(stats: s, battery: nil, lastScans: ["quickCheck": now], lastSent: [:], settings: AlertSettings(),
                              ignored: ignored, now: now).isEmpty)
  #expect(AlertRules.evaluate(stats: s, battery: nil, lastScans: ["quickCheck": now], lastSent: [:], settings: AlertSettings(),
                              ignored: ignored, now: now.addingTimeInterval(7200)).map(\.kind) == [.lowDisk])
  #expect(AlertRules.afterScan(threats: 1, updates: 0, lastSent: [:], settings: AlertSettings(), ignored: [.threats: now.addingTimeInterval(60)], now: now).isEmpty)
}

@Test func notificationActionIdentifiersRoundTrip() {
  for a in AlertAction.allCases { #expect(AlertResponse(identifier: a.identifier) == .action(a)) }
  for i in AlertIgnore.allCases { #expect(AlertResponse(identifier: i.identifier) == .ignore(i)) }
  #expect(AlertResponse(identifier: "com.apple.UNNotificationDefaultActionIdentifier") == .open)
}

@Test func hungAppsAreReportedOnlyAfterTheGracePeriod() {
  var t = HungAppTracker(grace: 60)
  let a = HungAppTracker.App(pid: 42, name: "Editor"), b = HungAppTracker.App(pid: 43, name: "Viewer")
  let t0 = Date()
  #expect(t.update(unresponsive: [a], now: t0).isEmpty)
  #expect(t.update(unresponsive: [a, b], now: t0.addingTimeInterval(30)).isEmpty)
  #expect(t.update(unresponsive: [a, b], now: t0.addingTimeInterval(61)) == [a])
  // Editor answers again, then hangs anew: its clock starts over.
  #expect(t.update(unresponsive: [b], now: t0.addingTimeInterval(95)) == [b])
  #expect(t.update(unresponsive: [a, b], now: t0.addingTimeInterval(100)) == [b])
  let alert = AlertRules.hungApps([a, b])
  #expect(alert?.title == "2 apps are not responding" && alert?.detail == ["42", "43"])
  #expect(alert?.kind.actions == [.forceQuit, .forceQuitAll])
  #expect(AlertRules.hungApps([a])?.title == "Editor is not responding")
  #expect(AlertRules.hungApps([]) == nil)
}

@Test func deviceDriveAndTrashedAppAlerts() {
  let low = AlertRules.deviceBatteries([(name: "Magic Mouse", percent: 12), (name: "Keyboard", percent: 80), (name: "AirPods", percent: 5)])
  #expect(low?.title == "2 devices need charging" && low?.body == "AirPods: 5%, Magic Mouse: 12%" && low?.kind.actions == [.seeDevices])
  #expect(AlertRules.deviceBatteries([(name: "Keyboard", percent: 80)]) == nil)

  let usb = Drive(url: URL(fileURLWithPath: "/Volumes/USB"), name: "USB", total: 100_000_000_000, free: 5_000_000_000, format: "ExFAT")
  let card = Drive(url: URL(fileURLWithPath: "/Volumes/Card"), name: "Card", total: 100_000_000_000, free: 50_000_000_000, format: "FAT32")
  let connected = AlertRules.drivesConnected(before: [card], now: [card, usb])
  #expect(connected.map(\.title) == ["\"USB\" connected"] && connected.first?.detail == ["/Volumes/USB"])
  #expect(AlertRules.drivesAlmostFull([usb, card]).map(\.title) == ["\"USB\" is almost full"])
  #expect(Alert.Kind.driveFull.actions == [.scanDrive] && Alert.Kind.driveConnected.actions == [.show])

  let trash = [URL(fileURLWithPath: "/T/Old.app"), URL(fileURLWithPath: "/T/New.app"), URL(fileURLWithPath: "/T/notes.txt")]
  let apps = AlertRules.trashedApps(before: ["Old.app"], now: trash)
  #expect(apps.map(\.title) == ["Uninstall New correctly"] && apps.first?.detail == ["/T/New.app"] && apps.first?.kind.actions == [.uninstall])

  // Drive alerts come once per drive; a full drive is not repeated within a day.
  let now = Date()
  var s = AlertSettings()
  #expect(AlertRules.admit(connected + connected, lastSent: [.driveConnected: now], settings: s, now: now).count == 2)
  #expect(AlertRules.admit(AlertRules.drivesAlmostFull([usb]), lastSent: [.driveFull: now.addingTimeInterval(-3600)], settings: s, now: now).isEmpty)
  s.off = [.trashedApp]
  #expect(AlertRules.admit(apps, lastSent: [:], settings: s, now: now).isEmpty)
}

@Test func oneHealthScoreForTheMenuAndMyActivity() {
  let now = Date()
  var i = HealthInputs()
  i.diskTotal = 1000; i.diskFree = 500; i.lastScreenCleaning = now
  for k in ["quickCheck", "protection", "cleanup", "performance", "applications", "clutter"] { i.lastScans[k] = now }
  #expect(HealthScore.make(i, now: now).level == .excellent && HealthScore.make(i, now: now).recommendations.isEmpty)

  // Each problem costs points; together they walk down the five levels.
  i.trashBytes = 3_000_000_000
  #expect(HealthScore.make(i, now: now).recommendations.map(\.id) == ["trash"])
  i.monitorOn = false
  #expect(HealthScore.make(i, now: now).score == 80 && HealthScore.make(i, now: now).level == .good)
  i.diskFree = 20
  #expect(HealthScore.make(i, now: now).level == .requiresAttention)
  i.driveFailing = true
  #expect(HealthScore.make(i, now: now).level == .critical)
  #expect(HealthScore.make(i, now: now).recommendations.first?.id == "monitorOff")

  // Threats are always Critical and come first.
  var t = HealthInputs(); t.diskTotal = 1; t.diskFree = 1; t.threats = 2; t.lastScreenCleaning = now; t.lastScans = i.lastScans
  let threats = HealthScore.make(t, now: now)
  #expect(threats.level == .critical && threats.recommendations.first?.action == "Check and Remove")

  // Skip puts a recommendation away for a week.
  var u = HealthInputs(); u.diskTotal = 1; u.diskFree = 1; u.uptime = 9 * 86_400; u.lastScreenCleaning = now; u.lastScans = i.lastScans
  #expect(HealthScore.make(u, now: now).recommendations.map(\.id) == ["restart"])
  u.skipped = ["restart": now.addingTimeInterval(-86_400)]
  #expect(HealthScore.make(u, now: now).recommendations.isEmpty)
  u.skipped = ["restart": now.addingTimeInterval(-8 * 86_400)]
  #expect(HealthScore.make(u, now: now).recommendations.count == 1)
  // Scan age: Quick Check covers every module; without it each module's own date counts.
  var m = HealthInputs(); m.diskTotal = 1; m.diskFree = 1; m.lastScreenCleaning = now
  m.lastScans = ["quickCheck": now.addingTimeInterval(-3 * 86_400), "protection": now.addingTimeInterval(-20 * 86_400)]
  #expect(HealthScore.make(m, now: now).recommendations.isEmpty)
  #expect(HealthLevel.allCases.map(\.title) == ["Excellent", "Good", "Fair", "Requires Attention", "Critical"])
}

@Test func storageSplitsIntoCategoriesAndOther() throws {
  let s = try Sandbox()
  try s.file("Desktop/a.png", bytes: 10_000)
  try s.file("Documents/b.pages", bytes: 30_000)
  try s.file("Downloads/c.zip", bytes: 20_000)
  try s.file("Editor.app/Contents/MacOS/Editor", bytes: 50_000, under: s.root.appending(path: "Applications"))
  let parts = StorageBreakdown.measure(home: s.home, applications: [s.root.appending(path: "Applications")], used: 1_000_000)
  #expect(parts.map(\.name) == ["Applications", "Desktop", "Documents", "Downloads", "Other"])
  #expect(parts[0].bytes >= 50_000 && parts[2].bytes >= 30_000)
  #expect(parts.reduce(0) { $0 + $1.bytes } == 1_000_000)
  // Folders larger than the used figure leave Other at zero rather than negative.
  #expect(StorageBreakdown.split(applications: 5, folders: [], used: 3).last == StorageBreakdown.Part(name: "Other", bytes: 0))
}

@Test func wifiSecurityRatings() {
  #expect(WiFiSecurity(coreWLAN: 0) == .open)
  #expect(WiFiSecurity(coreWLAN: 1) == .weak)
  #expect(WiFiSecurity(coreWLAN: 2) == .basic)
  #expect(WiFiSecurity(coreWLAN: 4) == .good)
  #expect(WiFiSecurity(coreWLAN: 11) == .strong)
  #expect(WiFiSecurity(coreWLAN: Int.max) == nil)
  #expect(WiFiSecurity.strong.title == "Strong" && !WiFiSecurity.open.advice.isEmpty)
}

@Test func activitySplitsWhatWasCleanedAndCountsThisMonthOnly() {
  let cal = Calendar(identifier: .gregorian)
  let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 20))!
  let lastMonth = cal.date(from: DateComponents(year: 2026, month: 10, day: 30))!
  let e = [LogEntry(date: lastMonth, module: "cleanup", tool: "System Junk", bytes: 500, items: ["a"]),
           LogEntry(date: now, module: "cleanup", tool: "Trash Folders", bytes: 100, items: ["b"]),
           LogEntry(date: now, module: "clutter", tool: "Duplicates", bytes: 40, items: ["c"]),
           LogEntry(date: now, module: "applications", tool: "Uninstaller", bytes: 30, items: ["d"]),
           LogEntry(date: now, module: "toolkit", tool: "Large Files", bytes: 7, items: ["e"]),
           LogEntry(date: now, module: "performance", tool: "Maintenance", bytes: 0, items: ["task"])]
  let s = ActivitySummary.from(e, now: now, calendar: cal)
  #expect(s.bytesFreed == 677)
  #expect(s.thisMonth == 177)   // was the total before
  #expect(s.byGroup.map(\.group) == ["System Junk", "Personal Files", "Applications"])
  #expect(s.byGroup.map(\.bytes) == [600, 47, 30])
}

@Test func malwareTallyCountsFilesFromEachScan() {
  let cal = Calendar(identifier: .gregorian)
  let oct = cal.date(from: DateComponents(year: 2026, month: 10, day: 2))!, nov = cal.date(from: DateComponents(year: 2026, month: 11, day: 2))!
  var t = MalwareTally()
  t.add(files: 1000, threats: 0, at: oct, calendar: cal)
  t.add(files: 250, threats: 2, at: nov, calendar: cal)
  #expect(t.files == 1250 && t.thisMonth(nov, calendar: cal) == 250 && t.threatsFound == 2 && t.scans == 2 && t.since == oct)
  let back = try? JSONDecoder().decode(MalwareTally.self, from: JSONEncoder().encode(t))
  #expect(back == t)
}

@Test func screenCleaningReminderEveryTwoWeeksWhenTurnedOn() {
  let now = Date()
  var s = AlertSettings()
  #expect(!s.screenReminder)
  #expect(AlertRules.screenCleaningDue(lastCleaned: nil, settings: s, lastSent: [:], now: now) == nil)
  s.screenReminder = true
  #expect(AlertRules.screenCleaningDue(lastCleaned: now.addingTimeInterval(-3 * 86_400), settings: s, lastSent: [:], now: now) == nil)
  #expect(AlertRules.screenCleaningDue(lastCleaned: now.addingTimeInterval(-15 * 86_400), settings: s, lastSent: [:], now: now)?.kind == .screenCleaning)
  #expect(AlertRules.screenCleaningDue(lastCleaned: nil, settings: s, lastSent: [.screenCleaning: now.addingTimeInterval(-86_400)], now: now) == nil)
}

@Test func quickCheckFinishedSaysWhatHappened() {
  var s = AlertSettings()
  #expect(AlertRules.quickCheckDone(cleaned: nil, found: 2_000_000_000, settings: s)?.title == "Quick Check scan finished")
  #expect(AlertRules.quickCheckDone(cleaned: 1_500_000_000, settings: s)?.body.hasPrefix("1.5 GB cleaned") == true)
  #expect(Alert.Kind.quickCheckDone.actions == [.show] && Alert.Kind.quickCheckDone.quietPeriod == 0)
  s.off = [.quickCheckDone]
  #expect(AlertRules.quickCheckDone(cleaned: 0, settings: s) == nil)
}

@Test func toolkitSearchFindsToolsByWhatTheyDo() {
  #expect(ToolSearch.matches(id: "threats", title: "Threat Removal", blurb: "", query: "antivirus"))
  #expect(ToolSearch.matches(id: "login", title: "Login Items", blurb: "", query: "Startup"))
  #expect(ToolSearch.matches(id: "maintenance", title: "Maintenance", blurb: "", query: "ram cleaner"))
  #expect(ToolSearch.matches(id: "snapshots", title: "Local Snapshots", blurb: "", query: "time machine"))
  #expect(ToolSearch.matches(id: "privacy.chrome", title: "Google Chrome", blurb: "", query: "cookies"))
  #expect(ToolSearch.matches(id: "duplicates", title: "Duplicates", blurb: "", query: "dup"))
  #expect(!ToolSearch.matches(id: "trash", title: "Trash Folders", blurb: "", query: "antivirus"))
  #expect(ToolSearch.matches(id: "trash", title: "Trash Folders", blurb: "", query: " "))
}

@Test func topConsumersKeepTheirProcessIdsAndOnlyAppsCanBeQuit() {
  let text = "  101 12.0 10240 /Applications/Safari.app/Contents/MacOS/Safari\n  102 5.0 1024 /Applications/Safari.app/Contents/XPCServices/x.xpc/Contents/MacOS/x\n    1 1.0 4096 /sbin/launchd\n"
  let top = LiveStats.parseTop(text, byMemory: false, limit: 5, withPID: true)
  #expect(top.first?.name == "Safari" && top.first?.pids == [101, 102] && top.first?.cpu == 17)
  #expect(top.last?.name == "launchd" && top.last?.pids == [1])
  // Only processes that are apps on screen are quit, and never Sweep itself.
  #expect(LiveStats.quittable(pids: [101, 102], apps: [101], own: 500) == [101])
  #expect(LiveStats.quittable(pids: [1], apps: [101], own: 500).isEmpty)
  #expect(LiveStats.quittable(pids: [500], apps: [500], own: 500).isEmpty)
}

@Test func energyConsumersRankAppsByEnergyBetweenTwoReadings() {
  let names: [Int32: String] = [1: "Safari", 2: "Safari", 3: "Music", 4: "Idle"]
  let before: [Int32: UInt64] = [1: 1_000_000_000, 2: 0, 3: 0, 4: 5]
  let after: [Int32: UInt64] = [1: 3_000_000_000, 2: 1_000_000_000, 3: 1_000_000_000, 4: 5, 9: 7_000_000_000]
  let top = LiveStats.energyRank(before: before, after: after, seconds: 2, names: names, limit: 5)
  // Safari used 3 J in 2 s = 1.5 W; Music 0.5 W; a process with no earlier reading or no use is left out.
  #expect(top.map(\.name) == ["Safari", "Music"])
  #expect(top.first?.energy == 1.5 && top.first?.pids == [1, 2])
  #expect(LiveStats.energyRank(before: before, after: after, seconds: 0, names: names, limit: 5).isEmpty)
}
