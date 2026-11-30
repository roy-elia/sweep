import Foundation
import Testing
@testable import SweepCore

// A harmless marker string and a one-line rule that looks for it. No real malware is used anywhere.
private let marker = "SWEEP-PARITY-MARKER-91ab"
private let tinyRule = "rule SweepParityMarker { strings: $a = \"\(marker)\" condition: $a }"

private func write(_ url: URL, _ text: String, executable: Bool = false) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(text.utf8).write(to: url)
  if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
}

private func review(_ s: Sandbox) throws -> MalwareReview {
  try write(s.home.appending(path: "Downloads/evil.sh"), "#!/bin/sh\n# \(marker)\n")
  try write(s.root.appending(path: "Applications/Bad.app/Contents/MacOS/Bad"), "\(marker)", executable: true)
  try write(s.root.appending(path: "USB/tool.sh"), "#!/bin/sh\n# \(marker)\n")
  let ruleFile = s.root.appending(path: "rules.yara")
  try write(ruleFile, tinyRule)
  let name = "sweep-tests-\(UUID().uuidString)"
  let d = UserDefaults(suiteName: name)!
  d.removePersistentDomain(forName: name)
  return MalwareReview(locations: s.locations, rules: XProtectRules(file: ruleFile, version: "p1"), cacheFile: s.root.appending(path: "cache.plist"),
                       ignore: MalwareIgnoreList(defaults: d), fullDiskAccess: true,
                       persistence: PersistenceScanner(locations: s.locations, fullDiskAccess: true, run: { _, _ in nil }))
}

private func known(_ o: MalwareReview.Output) -> Set<String> {
  Set((o.groups.first { $0.title == "Known Malware" }?.items ?? []).map(\.url.lastPathComponent))
}

@Test func scanDepthChoosesHowMuchIsWalked() throws {
  let s = try Sandbox()
  var r = try review(s)
  r.depth = .quick
  #expect(known(r.run()) == ["Bad.app"])            // apps and launch agents only
  r.depth = .balanced
  #expect(known(r.run()) == ["Bad.app", "evil.sh"])
  r.depth = .deep
  r.extraRoots = [s.root.appending(path: "USB")]    // external drives
  #expect(known(r.run()) == ["Bad.app", "evil.sh", "tool.sh"])
  #expect(MalwareScanDepth.quick.options.depth < MalwareScanDepth.balanced.options.depth)
  #expect(MalwareScanDepth.deep.options.maxFileBytes > MalwareScanDepth.balanced.options.maxFileBytes)
  #expect(MalwareScanDepth(rawValue: "nonsense") == nil)
}

@Test func quickCheckReminderFollowsTheChosenInterval() {
  var stats = SystemStats()
  stats.diskTotal = 500_000_000_000; stats.diskFree = 300_000_000_000; stats.memoryTotal = 100; stats.memoryUsed = 10
  let now = Date()
  let fourDaysAgo = ["quickCheck": now.addingTimeInterval(-4 * 86400)]
  var settings = AlertSettings()
  #expect(AlertRules.evaluate(stats: stats, battery: nil, lastScans: fourDaysAgo, lastSent: [:], settings: settings, now: now).isEmpty)
  settings.careEveryDays = 3
  #expect(AlertRules.evaluate(stats: stats, battery: nil, lastScans: fourDaysAgo, lastSent: [:], settings: settings, now: now).map(\.kind) == [.scanOverdue])
  // Reminded two days ago with a 3-day interval: quiet. Reminded four days ago: again.
  #expect(AlertRules.evaluate(stats: stats, battery: nil, lastScans: fourDaysAgo, lastSent: [.scanOverdue: now.addingTimeInterval(-2 * 86400)], settings: settings, now: now).isEmpty)
  #expect(!AlertRules.evaluate(stats: stats, battery: nil, lastScans: fourDaysAgo, lastSent: [.scanOverdue: now.addingTimeInterval(-4 * 86400)], settings: settings, now: now).isEmpty)
  settings.careEveryDays = 30
  #expect(AlertRules.evaluate(stats: stats, battery: nil, lastScans: fourDaysAgo, lastSent: [:], settings: settings, now: now).isEmpty)
}

@Test func trashAlertFiresOverTheThreshold() {
  var stats = SystemStats()
  stats.diskTotal = 500_000_000_000; stats.diskFree = 300_000_000_000; stats.memoryTotal = 100; stats.memoryUsed = 10
  let now = Date(), scans = ["quickCheck": now]
  var settings = AlertSettings()
  settings.trashGB = 2
  #expect(AlertRules.evaluate(stats: stats, battery: nil, lastScans: scans, lastSent: [:], settings: settings, trashBytes: 1_000_000_000, now: now).isEmpty)
  let a = AlertRules.evaluate(stats: stats, battery: nil, lastScans: scans, lastSent: [:], settings: settings, trashBytes: 3_000_000_000, now: now)
  #expect(a.map(\.kind) == [.trash])
  #expect(a.first?.module == "cleanup")
}

@Test func alertSettingsSavedBeforeTheNewOptionsStillLoad() throws {
  let old = #"{"enabled":true,"off":["memory"],"lowDiskGB":35}"#
  let s = try JSONDecoder().decode(AlertSettings.self, from: Data(old.utf8))
  #expect(s.lowDiskGB == 35 && s.off == [.memory] && s.careEveryDays == 7 && s.trashGB == 2)
  let back = try JSONDecoder().decode(AlertSettings.self, from: JSONEncoder().encode(s))
  #expect(back == s)
}

@Test func backgroundScanIsDueOnlyAfterTheInterval() {
  let now = Date()
  #expect(BackgroundScan.due(last: nil, everyDays: 7, now: now))
  #expect(!BackgroundScan.due(last: now.addingTimeInterval(-6 * 86400), everyDays: 7, now: now))
  #expect(BackgroundScan.due(last: now.addingTimeInterval(-8 * 86400), everyDays: 7, now: now))
}

@Test func monitorChecksOnlyNewFilesThatCouldRun() throws {
  let s = try Sandbox()
  let evil = s.home.appending(path: "Downloads/evil.sh"), fine = s.home.appending(path: "Downloads/fine.sh")
  let partial = s.home.appending(path: "Downloads/movie.crdownload"), inApp = s.root.appending(path: "Applications/Bad.app/Contents/MacOS/Bad")
  try write(evil, "#!/bin/sh\n# \(marker)\n")
  try write(fine, "#!/bin/sh\necho hi\n")
  try write(partial, marker)
  try write(inApp, marker, executable: true)
  let gone = s.home.appending(path: "Downloads/gone.sh").path

  let targets = MalwareMonitor.targets(for: [evil.path, evil.path, fine.path, partial.path, inApp.path, gone, s.home.appending(path: "Downloads/.DS_Store").path])
  #expect(Set(targets.map(\.lastPathComponent)) == ["evil.sh", "fine.sh", "Bad.app"])

  let scanner = MalwareFileScanner(rules: try YaraRules(source: tinyRule), cache: nil)
  let hits = MalwareMonitor.check(paths: [evil.path, fine.path, partial.path, inApp.path, gone], scanner: scanner)
  #expect(Set(hits.keys.map(\.lastPathComponent)) == ["evil.sh", "Bad.app"])
  #expect(hits.values.allSatisfy { $0 == ["SweepParityMarker"] })

  let watched = MalwareMonitor.watched(s.locations, fullDiskAccess: false).map(\.path)
  #expect(watched.contains(s.home.appending(path: "Library/LaunchAgents").path))
  #expect(!watched.contains(s.home.appending(path: "Downloads").path))
  #expect(MalwareMonitor.watched(s.locations, fullDiskAccess: true).map(\.path).contains(s.home.appending(path: "Downloads").path))
  #expect(MalwareMonitor.watched(s.locations, fullDiskAccess: true).map(\.path).contains(s.home.appending(path: "Documents").path))

  // Chrome-family Extensions folders are watched; app launches check the bundle unless it is part of macOS.
  let ext = s.home.appending(path: "Library/Application Support/BraveSoftware/Brave-Browser/Profile 2/Extensions")
  try FileManager.default.createDirectory(at: ext, withIntermediateDirectories: true)
  #expect(MalwareMonitor.watched(s.locations, fullDiskAccess: false).map(\.path).contains(ext.path))
  #expect(MalwareMonitor.launchTarget(URL(fileURLWithPath: "/System/Applications/Mail.app")) == nil)
  #expect(MalwareMonitor.launchTarget(URL(fileURLWithPath: "/Applications/Bad.app"))?.lastPathComponent == "Bad.app")
  // A flagged file that is gone is forgotten; a settings row stays.
  let setting = URL(string: "sweep-persistence://cron/0")!
  #expect(MalwareMonitor.stillPresent([evil, s.home.appending(path: "gone.sh"), setting]) == [evil, setting])
}

@Test func appcastOffersANewerBuildOfTheSameVersion() {
  let xml = """
  <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
  <item><pubDate>2026-12-11 21:12:34</pubDate><enclosure url="https://example.com/b.zip" sparkle:version="283494" sparkle:shortVersionString="13.2.0" length="170000000"/></item>
  <item><pubDate>2026-06-11 19:26:04</pubDate><enclosure url="https://example.com/a.zip" sparkle:version="283467" sparkle:shortVersionString="13.2.0" length="1"/></item>
  </channel></rss>
  """
  let e = AppcastParser.latest(Data(xml.utf8))
  #expect(e?.version == "13.2.0")
  #expect(e?.build == "283494")
  #expect(e?.date != nil)
  #expect(e?.isNewer(thanVersion: "13.2.0", build: "283467") == true)
  #expect(e?.isNewer(thanVersion: "13.2.0", build: "283494") == false)
  #expect(e?.isNewer(thanVersion: "13.2.0", build: nil) == false)
  #expect(e?.isNewer(thanVersion: "13.3.0", build: "1") == false)
  #expect(e?.isNewer(thanVersion: "13.1.0", build: "999999") == true)
}

@Test func largeOldLeavesApplicationsToTheUninstaller() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "sweep-largeold-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  let app = root.appending(path: "Applications/Big.app/Contents/MacOS")
  try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
  try Data(count: 300_000).write(to: app.appending(path: "Big"))
  try Data(count: 300_000).write(to: root.appending(path: "movie.mov"))
  let found = LargeOldFinder(minSize: 100_000).scan(root: root).map(\.url.lastPathComponent)
  #expect(found == ["movie.mov"])
}
