import AppKit
import Foundation
import Testing
@testable import SweepCore

/// A throwaway home folder with helpers to plant files.
final class Sandbox {
  let root: URL
  let home: URL
  init() throws {
    root = FileManager.default.temporaryDirectory.appending(path: "sweep-tests-\(UUID().uuidString)")
    home = root.appending(path: "home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(at: root) }

  var locations: Locations {
    Locations(home: home, applicationFolders: [root.appending(path: "Applications")], systemLaunchFolders: [root.appending(path: "SysLaunch")])
  }

  @discardableResult
  func file(_ path: String, bytes: Int = 4096, under base: URL? = nil, data: Data? = nil) throws -> URL {
    let url = (base ?? home).appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try (data ?? Data(repeating: 7, count: bytes)).write(to: url)
    return url
  }

  func app(_ name: String, id: String, version: String = "1.0", under folder: URL? = nil) throws -> URL {
    let app = (folder ?? root.appending(path: "Applications")).appending(path: "\(name).app")
    let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": version, "CFBundleExecutable": name]
    try file("Contents/Info.plist", under: app, data: try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
    try file("Contents/MacOS/\(name)", bytes: 10000, under: app)
    return app
  }
}

@Test func canaryTestsRun() { #expect(1 + 1 == 2) }

@Test func sizerCountsNestedFiles() throws {
  let s = try Sandbox()
  try s.file("a/b/c.bin", bytes: 10_000)
  try s.file("a/d.bin", bytes: 10_000)
  #expect(FileSizer.size(of: s.home.appending(path: "a")) >= 20_000)
}

@Test func junkFindsCachesLogsXcodeAndTrash() throws {
  let s = try Sandbox()
  try s.file("Library/Caches/com.example.editor/blob", bytes: 50_000)
  try s.file("Library/Caches/com.apple.Safari/blob", bytes: 50_000)
  try s.file("Library/Logs/Example/run.log", bytes: 9000)
  try s.file("Library/Developer/Xcode/DerivedData/Proj-abc/x.o", bytes: 30_000)
  try s.file(".Trash/old.zip", bytes: 20_000)
  try s.file("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/X/a.pdf", bytes: 8000)
  let groups = JunkScanner(locations: s.locations).scan()
  let byTitle = Dictionary(uniqueKeysWithValues: groups.map { ($0.title, $0) })
  #expect(Set(byTitle["User Caches"]?.items.map(\.name) ?? []) == ["com.example.editor", "com.apple.Safari"])
  let picked = Set(JunkScanner.preselect(groups).map(\.lastPathComponent))
  #expect(picked.contains("com.example.editor") && picked.contains("com.apple.Safari"))  // Apple caches are ticked too
  #expect(byTitle["User Logs"]?.items.count == 1)
  #expect(byTitle["Xcode Junk"]?.items.first?.name == "Proj-abc")
  #expect(byTitle["Trash"]?.size ?? 0 >= 20_000)
  #expect(byTitle["Mail Downloads"]?.items.count == 1)
}

@Test func junkFindsBrokenPreferencesAndLoginItems() throws {
  let s = try Sandbox()
  try s.file("Library/Preferences/com.example.bad.plist", data: Data("not a plist".utf8))
  let good = try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0)
  try s.file("Library/Preferences/com.example.good.plist", data: good)
  let agent = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.gone", "ProgramArguments": ["/nonexistent/bin/helper"]], format: .xml, options: 0)
  try s.file("Library/LaunchAgents/com.example.gone.plist", data: agent)
  let groups = JunkScanner(locations: s.locations).scan()
  #expect(groups.first { $0.title == "Broken Preferences" }?.items.map(\.name) == ["com.example.bad.plist"])
  #expect(groups.first { $0.title == "Orphaned Login Items" }?.items.map(\.name) == ["com.example.gone.plist"])
}

@Test func safetyRefusesSystemAndHomeRoots() throws {
  let home = URL(fileURLWithPath: "/Users/someone")
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/"), home: home))
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/System/Library/Foo"), home: home))
  #expect(!SafetyPolicy.canTrash(home, home: home))
  #expect(!SafetyPolicy.canTrash(home.appending(path: "Library"), home: home))
  #expect(!SafetyPolicy.canTrash(home.appending(path: "Library/Caches"), home: home))
  #expect(SafetyPolicy.canTrash(home.appending(path: "Library/Caches/com.example"), home: home))
  #expect(SafetyPolicy.canTrash(URL(fileURLWithPath: "/Applications/Foo.app"), home: home))
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/Applications/Safari.app"), home: home))
}

@Test func duplicatesGroupIdenticalContentOnly() throws {
  let s = try Sandbox()
  let a = try s.file("x/a.bin", data: Data(repeating: 1, count: 70_000))
  let b = try s.file("y/b.bin", data: Data(repeating: 1, count: 70_000))
  try s.file("z/c.bin", data: Data(repeating: 2, count: 70_000))
  try s.file("z/tiny1", data: Data([1]))
  try s.file("z/tiny2", data: Data([1]))
  let groups = DuplicateFinder(minSize: 1024).scan(roots: [s.home])
  #expect(groups.count == 1)
  #expect(Set(groups[0].map(\.url.standardizedFileURL)) == [a.standardizedFileURL, b.standardizedFileURL])
}

@Test func uninstallerFindsAppAndLeftovers() throws {
  let s = try Sandbox()
  _ = try s.app("Editor", id: "com.example.editor", version: "2.1")
  try s.file("Library/Application Support/Editor/db", bytes: 5000)
  try s.file("Library/Caches/com.example.editor/c", bytes: 5000)
  try s.file("Library/Preferences/com.example.editor.plist", bytes: 100)
  try s.file("Library/Containers/com.example.editor/Data/x", bytes: 100)
  try s.file("Library/Saved Application State/com.example.editor.savedState/w", bytes: 100)
  try s.file("Library/Caches/com.example.other/c", bytes: 100)
  let apps = AppInventory.scan(folders: s.locations.applicationFolders)
  #expect(apps.map(\.bundleID) == ["com.example.editor"])
  #expect(apps[0].version == "2.1")
  let left = LeftoverFinder(locations: s.locations).leftovers(for: apps[0])
  #expect(Set(left.map(\.name)) == ["Editor", "com.example.editor", "com.example.editor.plist", "com.example.editor.savedState"])
  #expect(left.filter { $0.name == "com.example.editor" }.count == 2)
}

@Test func orphansAreLeftoversOfMissingApps() throws {
  let s = try Sandbox()
  _ = try s.app("Editor", id: "com.example.editor")
  try s.file("Library/Containers/com.gone.removed/Data/x", bytes: 100)
  try s.file("Library/Preferences/com.gone.removed.plist", bytes: 100)
  try s.file("Library/Preferences/com.example.editor.plist", bytes: 100)
  try s.file("Library/Preferences/com.apple.finder.plist", bytes: 100)
  try s.file("Library/Preferences/.GlobalPreferences.plist", bytes: 100)
  for p in ["Containers/com.gone.removed", "Preferences/com.gone.removed.plist", "Preferences/com.example.editor.plist", "Preferences/com.apple.finder.plist"] {
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90 * 86400)], ofItemAtPath: s.home.appending(path: "Library/\(p)").path)
  }
  let installed = AppInventory.scan(folders: s.locations.applicationFolders)
  let orphans = LeftoverFinder(locations: s.locations).orphans(installedIDs: Set(installed.map(\.bundleID)))
  #expect(Set(orphans.map(\.name)) == ["com.gone.removed", "com.gone.removed.plist"])
}

@Test func leftoversOfAVendorWithAnInstalledAppAreKept() throws {
  let s = try Sandbox()
  _ = try s.app("Editor", id: "com.example.editor")
  try s.file("Library/Containers/com.example.oldhelper/Data/x", bytes: 100)
  try s.file("Library/Containers/io.github.alice.tool/Data/x", bytes: 100)
  _ = try s.app("Other", id: "io.github.bob.other")
  try s.file("Library/HTTPStorages/com.gone.app/x", bytes: 100)
  for p in ["Containers/com.example.oldhelper", "Containers/io.github.alice.tool", "HTTPStorages/com.gone.app"] {
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90 * 86400)], ofItemAtPath: s.home.appending(path: "Library/\(p)").path)
  }
  let installed = AppInventory.scan(folders: s.locations.applicationFolders)
  let orphans = LeftoverFinder(locations: s.locations).orphans(installedIDs: Set(installed.map(\.bundleID)))
  // Same vendor as Editor: kept. Shared hosting domain, different developer: a leftover. HTTPStorages: not counted.
  #expect(orphans.map(\.name) == ["io.github.alice.tool"])
}



@Test func launchItemsReadLabelProgramAndState() throws {
  let s = try Sandbox()
  let ok = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.ok", "Program": "/bin/ls", "RunAtLoad": true], format: .xml, options: 0)
  try s.file("Library/LaunchAgents/com.example.ok.plist", data: ok)
  let gone = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.gone", "ProgramArguments": ["/nope/x"]], format: .xml, options: 0)
  try s.file("SysLaunch/com.example.gone.plist", under: s.root, data: gone)
  let items = LaunchItemScanner(locations: s.locations).scan().sorted { $0.label < $1.label }
  #expect(items.map(\.label) == ["com.example.gone", "com.example.ok"])
  #expect(items[1].programExists && items[1].runAtLoad && items[1].isUserItem)
  #expect(!items[0].programExists && !items[0].isUserItem)
}

@Test func privacyFindsBrowserData() throws {
  let s = try Sandbox()
  try s.file("Library/Application Support/Google/Chrome/Default/History", bytes: 2000)
  try s.file("Library/Application Support/Google/Chrome/Default/Cookies", bytes: 2000)
  try s.file("Library/Caches/Google/Chrome/Default/Cache/f", bytes: 9000)
  let groups = PrivacyScanner(locations: s.locations).scan()
  let chrome = try #require(groups.first { $0.title == "Google Chrome" })
  #expect(Set(chrome.items.map(\.category)) == ["Browsing History", "Cookies", "Cache"])
}

@Test func maintenanceTasksHaveCommands() {
  #expect(MaintenanceTask.allCases.count >= 5)
  for t in MaintenanceTask.allCases { #expect(!t.shellCommand.isEmpty) }
  #expect(MaintenanceTask.flushDNS.needsAdmin)
}

@Test func diskMapBuildsSortedTree() throws {
  let s = try Sandbox()
  try s.file("big/a", bytes: 100_000)
  try s.file("small/a", bytes: 1000)
  let node = DiskMap.build(s.home, depth: 2)
  #expect(node.children.map(\.name) == ["big", "small"])
  #expect(node.size >= 101_000)
}

@Test func trasherMovesAndRestores() throws {
  let s = try Sandbox()
  let f = try s.file("Library/Caches/com.example.x/data", bytes: 100)
  let folder = f.deletingLastPathComponent()
  let result = Trasher(home: s.home).trash([folder])
  #expect(result.failed.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: folder.path))
  let restored = Trasher(home: s.home).restore(result.moved)
  #expect(restored == 1)
  #expect(FileManager.default.fileExists(atPath: f.path))
}

@Test func trasherRefusesUnsafePath() throws {
  let s = try Sandbox()
  let result = Trasher(home: s.home).trash([s.home.appending(path: "Library")])
  #expect(result.moved.isEmpty && result.failed.count == 1)
}

@Test func smartScanSummarisesEverything() throws {
  let s = try Sandbox()
  try s.file("Library/Caches/com.example.editor/blob", bytes: 50_000)
  let summary = SmartScan(locations: s.locations).run()
  #expect(summary.junkBytes >= 50_000)
  #expect(summary.junk.contains { $0.title == "User Caches" })
}

@Test func statsReadThisMac() {
  let s = SystemStats.read()
  #expect(s.diskTotal > 0 && s.diskFree > 0 && s.memoryTotal > 0 && s.memoryUsed > 0)
}

@Test func signatureStatusSeesAppleAndMissing() throws {
  #expect(SignatureStatus.of(path: "/bin/ls") == .apple)
  #expect(SignatureStatus.of(path: "/nope/nothing") == .missing)
  let s = try Sandbox()
  let script = try s.file("tool.sh", data: Data("#!/bin/sh\necho hi\n".utf8))
  #expect(SignatureStatus.of(path: script.path) == .unsigned)
}

@Test func aiClutterListsCachesAndModelsButNotHistory() throws {
  let s = try Sandbox()
  try s.file("Library/Caches/com.anthropic.claudefordesktop/x", bytes: 5000)
  try s.file(".claude/shell-snapshots/a.sh", bytes: 1000)
  try s.file(".claude/projects/p/session.jsonl", bytes: 9000)
  try s.file(".lmstudio/models/pub/model-a/w.gguf", bytes: 20000)
  let groups = AIClutterScanner(locations: s.locations).scan()
  #expect(groups.map(\.title) == ["AI App Leftovers", "Local Models"])
  #expect(Set(groups.flatMap(\.items).compactMap(\.note)) == ["Claude", "Claude Code", "LM Studio"])
  #expect(!groups.flatMap(\.items).contains { $0.url.path.contains("projects") })
  let pre = AIClutterScanner.preselect(groups)
  #expect(pre.count == 1)   // the fresh shell snapshot (changed within the hour) stays unselected
}

@Test func aiClutterListsClaudeCodeTempButSkipsRunningSession() throws {
  let s = try Sandbox()
  let tmp = s.root.appending(path: "tmp/claude-501")
  try s.file("-Users-me-proj/old-session/tasks/out.txt", bytes: 30_000, under: tmp)
  try s.file("-Users-me-proj/live-session/scratchpad/big.bin", bytes: 90_000, under: tmp)
  try s.file("-Users-me-other/fresh-session/f.txt", bytes: 7000, under: tmp)
  try s.file("bash-edit-diff/x.diff", bytes: 2000, under: tmp)
  try s.file("cache-break-state-live-session.json", bytes: 500, under: tmp)
  let old = tmp.appending(path: "-Users-me-proj/old-session")
  let past = Date().addingTimeInterval(-3 * 3600)
  for case let u as URL in FileManager.default.enumerator(at: old, includingPropertiesForKeys: nil)! {
    try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: u.path)
  }
  try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: old.path)
  let scanner = AIClutterScanner(locations: s.locations, claudeTempRoot: tmp, liveSessionIDs: ["live-session"])
  let groups = scanner.scan()
  let junk = try #require(groups.first { $0.title == AIClutterScanner.junkGroup })
  let code = junk.items.filter { $0.note == "Claude Code" }
  #expect(Set(code.map(\.url.lastPathComponent)) == ["old-session", "fresh-session", "bash-edit-diff", "live-session", "cache-break-state-live-session.json"])
  #expect(code.allSatisfy { $0.category == AIClutterScanner.temporaryKind })
  // A running session is counted but locked.
  #expect(code.filter { $0.url.path.contains("live-session") }.allSatisfy { $0.locked == AIClutterScanner.runningLock })
  #expect(code.filter { !$0.url.path.contains("live-session") }.allSatisfy { $0.locked == nil })
  #expect(!AIClutterScanner.preselect(groups).contains { $0.path.contains("live-session") })
  let pre = AIClutterScanner.preselect(groups)
  #expect(pre.contains { $0.lastPathComponent == "old-session" })
  #expect(!pre.contains { $0.lastPathComponent == "fresh-session" })
}

@Test func aiClutterSeesLiveSessionsFromRegistry() throws {
  let s = try Sandbox()
  let me = ProcessInfo.processInfo.processIdentifier
  try s.file(".claude/sessions/\(me).json", data: Data(#"{"pid":\#(me),"sessionId":"alive-1"}"#.utf8))
  try s.file(".claude-other/sessions/1.json", data: Data(#"{"pid":999999,"sessionId":"dead-1"}"#.utf8))
  #expect(AIClutterScanner.runningClaudeSessions(home: s.home).contains("alive-1"))
  #expect(!AIClutterScanner.runningClaudeSessions(home: s.home).contains("dead-1"))
  #expect(AIClutterScanner(locations: s.locations).claudeTempRoot == nil)   // fixture home never reads the real /private/tmp
}

@Test func aiClutterSplitsJunkFromLocalModelsAndSkipsHuggingFace() throws {
  let s = try Sandbox()
  try s.file(".lmstudio/models/pub/m/w.gguf", bytes: 20_000)
  try s.file(".cache/huggingface/hub/blobs/abc", bytes: 40_000)
  try s.file(".cache/huggingface/hub/models--org--name/snapshots/1/w.bin", bytes: 10_000)
  try s.file(".cache/huggingface/hub/CACHEDIR.TAG", bytes: 100)
  try s.file("Library/Application Support/Claude/GraphiteDawnCache/data_0", bytes: 3000)
  try s.file("Library/Application Support/Claude/Partitions/x/Cache/data", bytes: 3000)
  let groups = AIClutterScanner(locations: s.locations, claudeTempRoot: .some(nil), liveSessionIDs: []).scan()
  #expect(groups.map(\.title) == [AIClutterScanner.junkGroup, AIClutterScanner.modelsGroup])
  let local = try #require(groups.first { $0.title == "Local Models" })
  #expect(local.items.map(\.url.lastPathComponent) == ["m"] && local.items.first?.note == "LM Studio")
  #expect(!groups.flatMap(\.items).contains { $0.url.path.contains("huggingface") })
  let junk = try #require(groups.first { $0.title == AIClutterScanner.junkGroup })
  #expect(junk.items.map(\.url.lastPathComponent) == ["GraphiteDawnCache"] && junk.items.first?.note == "Claude")
  #expect(AIClutterScanner.preselect(groups).map(\.lastPathComponent) == ["GraphiteDawnCache"])
}

@Test func universalBinaryCountsOtherSlice() throws {
  let s = try Sandbox()
  var d = Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2])
  func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
  d += be(0x0100000C) + be(0) + be(4096) + be(1000) + be(12)   // arm64
  d += be(0x01000007) + be(0) + be(8192) + be(3000) + be(12)   // x86_64
  let f = try s.file("fat", data: d)
  let native = UniversalBinary.nativeCPU == 0x0100000C ? Int64(3000) : Int64(1000)
  #expect(UniversalBinary.extraBytes(f) == native)
  let thin = try s.file("thin", data: Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]))
  #expect(UniversalBinary.extraBytes(thin) == 0)
}

@Test func threatScannerFlagsSuspiciousAgents() throws {
  let s = try Sandbox()
  func agent(_ label: String, _ program: String) throws {
    let d = try PropertyListSerialization.data(fromPropertyList: ["Label": label, "Program": program], format: .xml, options: 0)
    try s.file("Library/LaunchAgents/\(label).plist", data: d)
  }
  try agent("com.vsearch.helper", "/bin/ls")
  try agent("com.example.tmp", "/tmp/runme")
  try agent("com.example.fine", "/bin/ls")
  let f = ThreatScanner(locations: s.locations).scan { _ in .apple }
  #expect(Set(f.map(\.item.label)) == ["com.vsearch.helper", "com.example.tmp"])
}

@Test func permissionsParseTCCRows() {
  let rows = PermissionEntry.parse("kTCCServiceCamera|com.example.chat|2\nkTCCServiceMicrophone|com.example.chat|0\nbad line\n")
  #expect(rows.count == 2)
  #expect(rows[0].friendlyService == "Camera" && rows[0].allowed && rows[0].resetName == "Camera")
  #expect(!rows[1].allowed)
}

@Test func recentItemsFound() throws {
  let s = try Sandbox()
  try s.file("Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.RecentApplications.sfl3", bytes: 300)
  #expect(RecentItemsScanner(locations: s.locations).scan().map(\.note) == ["Recent Applications"])
}

@Test func versionsCompareNumerically() {
  #expect(Version.isNewer("1.10", than: "1.9"))
  #expect(!Version.isNewer("2.0", than: "2.0.0"))
  #expect(Version.isNewer("3.2.1", than: "3.2"))
}

@Test func appcastPicksNewest() {
  let xml = """
  <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
  <item><title>1.2</title><enclosure url="https://x/1.2.zip" sparkle:version="12" sparkle:shortVersionString="1.2"/></item>
  <item><title>1.10</title><sparkle:shortVersionString>1.10</sparkle:shortVersionString><enclosure url="https://x/1.10.zip" sparkle:version="110"/></item>
  </channel></rss>
  """
  let e = AppcastParser.latest(Data(xml.utf8))
  #expect(e?.version == "1.10" && e?.link == "https://x/1.10.zip")
}

@Test func similarImagesGroupNearCopies() throws {
  let s = try Sandbox()
  func png(_ name: String, w: Int, stripes: Bool) throws {
    let ctx = CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: w))
    ctx.setFillColor(CGColor(red: 1, green: 0.8, blue: 0, alpha: 1))
    if stripes { for i in stride(from: 0, to: w, by: w / 8) { ctx.fill(CGRect(x: i, y: 0, width: w / 16, height: w)) } }
    else { ctx.fillEllipse(in: CGRect(x: w / 4, y: w / 4, width: w / 2, height: w / 2)) }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try s.file("Pictures/\(name).png", data: rep.representation(using: .png, properties: [:])!)
  }
  try png("sun", w: 400, stripes: false)
  try png("sun small", w: 300, stripes: false)
  try png("stripes", w: 400, stripes: true)
  let groups = SimilarImageFinder(minSize: 0).scan(roots: [s.home.appending(path: "Pictures")])
  #expect(groups.count == 1)
  #expect(Set(groups.first?.map(\.name) ?? []) == ["sun.png", "sun small.png"])
}

@Test func snapshotsParse() {
  let out = "Snapshots for disk /:\ncom.apple.TimeMachine.2026-11-01-093000.local\ncom.apple.TimeMachine.2026-11-02-101500.local\n"
  #expect(LocalSnapshots.parse(out) == ["2026-11-01-093000", "2026-11-02-101500"])
  #expect(LocalSnapshots.date("2026-11-02-101500") != nil)
}

@Test func cleanupLogRoundTrips() throws {
  let s = try Sandbox()
  let log = CleanupLog(file: s.root.appending(path: "log/l.jsonl"))
  log.append(LogEntry(module: "cleanup", tool: "System Junk", bytes: 100, items: ["/a"]))
  log.append(LogEntry(module: "clutter", tool: "Duplicates", bytes: 50, items: ["/b"]))
  log.append(LogEntry(module: "cleanup", tool: "System Junk", bytes: 25, items: ["/c"]))
  #expect(log.entries().count == 3)
  #expect(log.entries(module: "cleanup").count == 2)
  #expect(log.totals().first?.tool == "System Junk" && log.totals().first?.bytes == 125)
}

@Test func volumesIncludeStartupDisk() {
  #expect(Volumes.mounted().contains { $0.path == "/" })
}

@Test func batteryParsesIoreg() {
  let out = """
        "BatteryData" = {"DesignCapacity"=1}
        "NominalChargeCapacity" = 3911
        "DesignCapacity" = 5103
        "CycleCount" = 1211
        "AppleRawMaxCapacity" = 3778
  """
  let b = BatteryInfo.parse(out)
  #expect(b == BatteryInfo(maxCapacity: 3778, designCapacity: 5103, cycles: 1211))
  #expect(b?.healthPercent == 74)
  #expect(BatteryInfo.parse("no battery here") == nil)
}

@Test func healthReportGradesAndRecommends() {
  var s = SystemStats()
  s.diskTotal = 1000; s.diskFree = 50; s.memoryTotal = 100; s.memoryUsed = 50
  let now = Date()
  let r = HealthReport.make(stats: s, battery: BatteryInfo(maxCapacity: 65, designCapacity: 100, cycles: 900),
                            lastScans: ["quickCheck": now, "protection": now, "applications": now], now: now)
  // Low disk (20) and a worn but working battery (no penalty under the shared score): Good, one recommendation.
  #expect(r.level == .good && r.score == 80)
  #expect(r.recommendations.map(\.title) == ["Disk space is low"])

  s.diskFree = 600
  let good = HealthReport.make(stats: s, battery: BatteryInfo(maxCapacity: 95, designCapacity: 100, cycles: 10),
                               lastScans: ["quickCheck": now, "protection": now, "applications": now], now: now)
  #expect(good.level == .excellent && good.grade == .good && good.recommendations.isEmpty)

  let stale = HealthReport.make(stats: s, battery: nil, lastScans: [:], now: now)
  #expect(stale.recommendations.first?.target == .quickCheck && stale.score == 74 && stale.level == .fair)
}

@Test func activitySummarySums() {
  let e = [LogEntry(module: "cleanup", tool: "System Junk", bytes: 100, items: ["a", "b"]),
           LogEntry(module: "cleanup", tool: "System Junk", bytes: 50, items: ["c"]),
           LogEntry(module: "clutter", tool: "Duplicates", bytes: 500, items: ["d"]),
           LogEntry(module: "performance", tool: "Maintenance Tasks", bytes: 0, items: ["Reset DNS Cache", "Rebuild Mail Index"])]
  let a = ActivitySummary.from(e)
  #expect(a.bytesFreed == 650 && a.itemsRemoved == 4 && a.tasksRun == 2)
  #expect(a.byTool.map(\.tool) == ["Duplicates", "System Junk"])
}

@Test func ignoreListHidesItemsAndFolders() throws {
  let s = try Sandbox()
  let list = IgnoreList(file: s.root.appending(path: "ignore.json"))
  let a = s.home.appending(path: "Library/Caches/com.example.a")
  let b = s.home.appending(path: "Library/Caches/com.example.b")
  let inFolder = s.home.appending(path: "Projects/keep/big.mov")
  let tcc = URL(string: "sweep-tcc://Camera/com.example.chat")!
  let groups = [ScanGroup(title: "Caches", symbol: "", detail: "", items: [a, b].map { ScanItem(url: $0, size: 10, category: "c") }),
                ScanGroup(title: "Files", symbol: "", detail: "", items: [ScanItem(url: inFolder, size: 10, category: "f")]),
                ScanGroup(title: "Camera", symbol: "", detail: "", items: [ScanItem(url: tcc, size: 0, category: "Camera")])]
  list.add([a], tool: "System Junk")
  list.add([s.home.appending(path: "Projects/keep"), tcc], tool: "Large Files")
  list.add([a], tool: "System Junk")
  #expect(list.entries().count == 3)
  let r = list.filter(groups, preselect: [a, b, inFolder])
  #expect(r.groups.map(\.title) == ["Caches"])
  #expect(r.groups[0].items.map(\.url) == [b])
  #expect(r.preselect == [b])
  list.remove([IgnoreList.key(a)])
  #expect(list.filter(groups, preselect: []).groups.first?.items.count == 2)
}

@Test func alertRulesFireAndStayQuiet() {
  var s = SystemStats()
  s.diskTotal = 500_000_000_000; s.diskFree = 8_000_000_000; s.memoryTotal = 100; s.memoryUsed = 95
  let now = Date()
  let all = AlertRules.evaluate(stats: s, battery: BatteryInfo(maxCapacity: 70, designCapacity: 100, cycles: 900),
                                lastScans: [:], lastSent: [:], settings: AlertSettings(), now: now)
  #expect(Set(all.map(\.kind)) == [.lowDisk, .memory, .battery, .scanOverdue])
  #expect(all.first { $0.kind == .lowDisk }?.module == "cleanup")

  // Sent an hour ago: low disk stays quiet (12 h), memory stays quiet (6 h).
  let sent: [Alert.Kind: Date] = [.lowDisk: now.addingTimeInterval(-3600), .memory: now.addingTimeInterval(-3600), .battery: now, .scanOverdue: now]
  #expect(AlertRules.evaluate(stats: s, battery: nil, lastScans: [:], lastSent: sent, settings: AlertSettings(), now: now).isEmpty)

  var settings = AlertSettings()
  settings.off = [.lowDisk]
  #expect(!AlertRules.evaluate(stats: s, battery: nil, lastScans: [:], lastSent: [:], settings: settings, now: now).contains { $0.kind == .lowDisk })
  settings.enabled = false
  #expect(AlertRules.evaluate(stats: s, battery: nil, lastScans: [:], lastSent: [:], settings: settings, now: now).isEmpty)

  s.diskFree = 200_000_000_000; s.memoryUsed = 40
  #expect(AlertRules.evaluate(stats: s, battery: nil, lastScans: ["quickCheck": now], lastSent: [:], settings: AlertSettings(), now: now).isEmpty)
}

@Test func alertsAfterScan() {
  let a = AlertRules.afterScan(threats: 2, updates: 1, lastSent: [:], settings: AlertSettings())
  #expect(a.map(\.title) == ["2 suspicious items found", "1 app update available"])
  #expect(AlertRules.afterScan(threats: 0, updates: 3, lastSent: [.updates: Date()], settings: AlertSettings()).isEmpty)
}

@Test func threatAlertsNameTheFileAndCarryItsPath() {
  let home = URL(fileURLWithPath: "/Users/x")
  let one = AlertRules.threats([URL(fileURLWithPath: "/Users/x/Downloads/Setup.dmg")], home: home, lastSent: [:], settings: AlertSettings())
  #expect(one?.title == "Threat found: Setup.dmg")
  #expect(one?.body == "Setup.dmg (disk image) in ~/Downloads. Review it in Protection or ignore it.")
  #expect(one?.detail == ["/Users/x/Downloads/Setup.dmg"])
  #expect(Alert.Kind.threats.actions == [.review, .ignoreThreat])
  let three = AlertRules.threats(["/Applications/Bad.app", "/tmp/a.sh", "/tmp/b"].map { URL(fileURLWithPath: $0) }, home: home, lastSent: [:], settings: AlertSettings())
  #expect(three?.title == "3 threats found")
  #expect(three?.body.hasPrefix("Bad.app (app) in /Applications and 2 more") == true)
  var off = AlertSettings(); off.off = [.threats]
  #expect(AlertRules.threats([home], home: home, lastSent: [:], settings: off) == nil)
  #expect(AlertRules.allClear(lastSent: [:], settings: off) == nil)
  #expect(AlertRules.allClear(lastSent: [:], settings: AlertSettings())?.title == "Nothing harmful found")
}

@Test func driveJunkFindsAndCleansOnlyInsideTheDrive() throws {
  let s = try Sandbox()
  let drive = s.root.appending(path: "USB")
  try s.file(".Trashes/\(getuid())/old.mov", bytes: 9000, under: drive)
  try s.file(".Trashes/9999/other-user.mov", bytes: 9000, under: drive)
  try s.file("Photos/._IMG_1.jpg", bytes: 4096, under: drive)
  try s.file("Photos/IMG_1.jpg", bytes: 20000, under: drive)
  let items = DriveJunk.scan(drive)
  #expect(Set(items.map(\.name)) == ["old.mov", "._IMG_1.jpg"])
  let outside = ScanItem(url: s.home.appending(path: "keep.txt"), size: 1, category: "x")
  try s.file("keep.txt", bytes: 1)
  // The sandbox is on the start-up disk; trashing would fill the real ~/.Trash.
  let r = DriveJunk.clean(items + [outside], root: drive, remove: { try FileManager.default.removeItem(at: $0) })
  #expect(r.failed == 1 && r.freed >= 13000)
  #expect(FileManager.default.fileExists(atPath: drive.appending(path: "Photos/IMG_1.jpg").path))
  #expect(FileManager.default.fileExists(atPath: s.home.appending(path: "keep.txt").path))
  #expect(DriveJunk.scan(drive).isEmpty)
}

@Test func externalDrivesExcludeStartupDisk() {
  #expect(!ExternalDrives.list().contains { $0.url.path == "/" })
}

@Test func launchItemsListUnreadableAndDanglingPlists() throws {
  let s = try Sandbox()
  let locked = try s.file("SysLaunch/com.example.rootonly.plist", under: s.root, data: Data("<plist/>".utf8))
  try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
  defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
  try FileManager.default.createSymbolicLink(atPath: s.root.appending(path: "SysLaunch/com.example.gone.plist").path,
                                             withDestinationPath: "/nonexistent/com.example.gone.plist")
  let items = LaunchItemScanner(locations: s.locations).scan().sorted { $0.label < $1.label }
  #expect(items.map(\.label) == ["com.example.gone", "com.example.rootonly"])
  #expect(!items[0].programExists && items[1].programExists)
}

@Test func privacyCoversEveryBrowserProfile() throws {
  let s = try Sandbox()
  try s.file("Library/Application Support/Google/Chrome/Default/History", bytes: 2000)
  try s.file("Library/Application Support/Google/Chrome/Profile 2/History", bytes: 2000)
  try s.file("Library/Application Support/Google/Chrome/Profile 2/Service Worker/CacheStorage/a/b", bytes: 5000)
  try s.file("Library/Application Support/Google/Chrome/GrShaderCache/x", bytes: 1000)
  let chrome = try #require(PrivacyScanner(locations: s.locations).scan().first { $0.title == "Google Chrome" })
  #expect(chrome.items.filter { $0.category == "Browsing History" }.count == 2)
  #expect(chrome.items.filter { $0.category == "Cache" }.count == 2)
  #expect(chrome.detail.hasPrefix("2 profiles"))
}

// MARK: System Junk coverage

@Test func junkUserCachesIncludeContainersDarwinCacheAndAppCaches() throws {
  let s = try Sandbox()
  try s.file("Library/Containers/com.example.sandboxed/Data/Library/Caches/thumbs/a.bin", bytes: 40_000)
  try s.file("Library/Containers/com.apple.mediaanalysisd/Data/Library/Caches/com.apple.mediaanalysisd/x", bytes: 40_000)
  try s.file("Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/stable/account-123/postbox/media/m1", bytes: 30_000)
  try s.file("Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/stable/account-123/postbox/db/db.sqlite", bytes: 30_000)
  try s.file("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4.0.9/abc/Message/MessageTemp/f", bytes: 30_000)
  try s.file("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4.0.9/abc/Message/msg_0.db", bytes: 30_000)
  try s.file("Library/Application Support/Adobe/Common/Media Cache Files/clip.cfa", bytes: 30_000)
  try s.file("Library/Application Support/discord/Cache/Cache_Data/f_0001", bytes: 30_000)
  try s.file("Library/Caches/GeoServices/tiles.db", bytes: 30_000)
  let darwin = s.root.appending(path: "folders/zz/abc/C")
  try s.file("clang/ModuleCache/m.pcm", bytes: 50_000, under: darwin)
  try s.file("com.apple.dock.iconcache", bytes: 20_000, under: darwin)
  try s.file("local.sweep/x", bytes: 20_000, under: darwin)
  var loc = s.locations
  loc.userCacheDir = darwin
  let groups = JunkScanner(locations: loc).scan(only: ["User Caches"])
  let caches = try #require(groups.first)
  // GeoServices and the Dock icon cache are not listed (macOS keeps using them), Discord's web cache is.
  #expect(Set(caches.items.map(\.name)) == ["thumbs", "com.apple.mediaanalysisd", "media", "MessageTemp", "Media Cache Files",
                                            "clang", "Cache"])
  #expect(caches.items.first { $0.name == "media" }?.note == "Telegram cache")
  let picked = Set(JunkScanner.preselect(groups).map(\.lastPathComponent))
  #expect(caches.items.first { $0.name == "Cache" }?.note == "Discord")
  #expect(picked == ["thumbs", "clang", "com.apple.mediaanalysisd", "Cache"])  // media caches stay unticked
}

@Test func junkLogsSkipTinyItemsAndIncludeCrashReportsAndContainers() throws {
  let s = try Sandbox()
  try s.file("Library/Logs/Big/run.log", bytes: 60_000)
  try s.file("Library/Logs/tiny.log", bytes: 100)
  try s.file("Library/Logs/DiagnosticReports/a.ips", bytes: 60_000)
  try s.file("Library/Containers/com.example.app/Data/Library/Logs/app.log", bytes: 30_000)
  let logs = try #require(JunkScanner(locations: s.locations).scan(only: ["User Logs"]).first)
  // DiagnosticReports is listed with the user logs.
  #expect(Set(logs.items.map(\.name)) == ["Big", "DiagnosticReports", "app.log"])
}

@Test func junkSystemCachesAndLogsComeFromSystemFoldersAndArePreselected() throws {
  let s = try Sandbox()
  let lib = s.root.appending(path: "SysLibrary"), varlog = s.root.appending(path: "varlog")
  try s.file("Caches/com.vendor.updater/blob", bytes: 40_000, under: lib)
  try s.file("Logs/Vendor/x.log", bytes: 40_000, under: lib)
  try s.file("Logs/DiagnosticReports/crash.ips", bytes: 40_000, under: lib)
  try s.file("wifi.log", bytes: 40_000, under: varlog)
  try s.file("system.log.3.gz", bytes: 40_000, under: varlog)
  try s.file("powermanagement/x", bytes: 40_000, under: varlog)
  try s.file("custom-daemon.log", bytes: 40_000, under: varlog)
  var loc = s.locations
  loc.systemLibrary = lib
  loc.systemLogs = varlog
  let groups = JunkScanner(locations: loc).scan(only: ["System Caches", "System Logs"])
  #expect(groups.first { $0.title == "System Caches" }?.items.map(\.name) == ["com.vendor.updater"])
  #expect(Set(groups.first { $0.title == "System Logs" }?.items.map(\.name) ?? []) == ["Vendor", "DiagnosticReports", "wifi.log", "system.log.3.gz"])
  #expect(JunkScanner.preselect(groups).count == 5)  // ticked; cleaning asks for the password
  // Without system locations (tests, self-test) nothing outside the home folder is read.
  let outside = JunkScanner(locations: s.locations).scan(only: ["System Caches", "System Logs"])
  #expect(outside.allSatisfy { $0.items.isEmpty })
}

@Test func safetyRefusesSystemCacheAndLogFoldersThemselves() throws {
  let home = URL(fileURLWithPath: "/Users/someone")
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/Library/Caches"), home: home))
  #expect(SafetyPolicy.canTrash(URL(fileURLWithPath: "/Library/Caches/com.vendor.updater"), home: home))
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/private/var/log"), home: home))
  #expect(SafetyPolicy.canTrash(URL(fileURLWithPath: "/private/var/log/wifi.log"), home: home))
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/private/var/folders/zz/abc/C"), home: home))
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/var/folders/zz/abc/C"), home: home))
  #expect(SafetyPolicy.canTrash(URL(fileURLWithPath: "/private/var/folders/zz/abc/C/clang"), home: home))
  #expect(!SafetyPolicy.canTrash(URL(fileURLWithPath: "/var/db/something"), home: home))
  #expect(!SafetyPolicy.canTrash(home.appending(path: "Library/Containers/com.example/Data/Library/Caches"), home: home))
  #expect(SafetyPolicy.canTrash(home.appending(path: "Library/Containers/com.example/Data/Library/Caches/x"), home: home))
  #expect(!SafetyPolicy.canTrash(home.appending(path: "Library/Group Containers"), home: home))
}

/// A fat Mach-O with an arm64 and an x86_64 slice of the given sizes.
private func fatBinary(arm: UInt32, intel: UInt32) -> Data {
  func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
  var d = Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2])
  d += be(0x0100000C) + be(0) + be(4096) + be(arm) + be(12)
  d += be(0x01000007) + be(0) + be(8192) + be(intel) + be(12)
  return d
}

private func makeExecutable(_ url: URL) throws {
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

@Test func universalBinaryCountsEveryExecutableExceptSealedResources() throws {
  let s = try Sandbox()
  let app = try s.app("Fat", id: "com.example.fat")
  let otherSize: UInt32 = UniversalBinary.nativeCPU == 0x0100000C ? 3000 : 1000
  let main = try s.file("Contents/MacOS/Fat", under: app, data: fatBinary(arm: 1000, intel: 3000))
  let framework = try s.file("Contents/Frameworks/Lib.framework/Versions/A/Lib", under: app, data: fatBinary(arm: 1000, intel: 3000))
  let tool = try s.file("Contents/SharedSupport/bin/tool", under: app, data: fatBinary(arm: 1000, intel: 3000))
  let dylib = try s.file("Contents/Frameworks/libx.dylib", under: app, data: fatBinary(arm: 1000, intel: 3000))
  let notExec = try s.file("Contents/Resources/data", under: app, data: fatBinary(arm: 1000, intel: 3000))
  for f in [main, framework, tool, dylib] { try makeExecutable(f) }
  _ = notExec
  let seal = try PropertyListSerialization.data(fromPropertyList: ["files2": ["SharedSupport/bin/tool": ["hash2": Data()],
                                                                              "Frameworks/Lib.framework": ["cdhash": Data()]]],
                                                format: .xml, options: 0)
  try s.file("Contents/_CodeSignature/CodeResources", under: app, data: seal)
  let files = UniversalBinary.thinnableFiles(in: app)
  #expect(Set(files.map(\.url.lastPathComponent)) == ["Fat", "Lib"])
  let items = UniversalBinary.scan(apps: AppInventory.scan(folders: s.locations.applicationFolders), isRestricted: { _ in false })
  #expect(items.map(\.size) == [Int64(otherSize) * 2])
}

@Test func universalBinarySkipsLockedRestrictedAndThinMainApps() throws {
  let s = try Sandbox()
  for name in ["ReadOnly", "Restricted", "ThinMain", "Normal"] {
    let app = try s.app(name, id: "com.example.\(name.lowercased())")
    let main = try s.file("Contents/MacOS/\(name)", under: app,
                          data: name == "ThinMain" ? Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]) : fatBinary(arm: 1000, intel: 3000))
    let helper = try s.file("Contents/Helpers/helper", under: app, data: fatBinary(arm: 1000, intel: 3000))
    try makeExecutable(main); try makeExecutable(helper)
  }
  let readOnly = s.root.appending(path: "Applications/ReadOnly.app")
  try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
  defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnly.path) }
  let items = UniversalBinary.scan(apps: AppInventory.scan(folders: s.locations.applicationFolders),
                                   isRestricted: { $0.lastPathComponent == "Restricted.app" })
  #expect(items.map(\.name) == ["Normal.app"])
}
