import Foundation
import Testing
@testable import SweepCore

private func plistData(_ d: [String: Any]) throws -> Data {
  try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
}

@Test func iosBackupsGroupByDeviceAndKeepTheNewestUnticked() throws {
  let s = try Sandbox()
  let base = "Library/Application Support/MobileSync/Backup"
  func backup(_ id: String, device: String?, daysAgo: Double) throws {
    var info: [String: Any] = ["Product Type": "iPhone15,2"]
    if let device { info["Device Name"] = device }
    try s.file("\(base)/\(id)/Info.plist", data: plistData(info))
    try s.file("\(base)/\(id)/Status.plist", data: plistData(["Date": Date(timeIntervalSinceNow: -daysAgo * 86400)]))
    try s.file("\(base)/\(id)/Manifest.db", bytes: 20_000)
  }
  try backup("phone-old", device: "Roy's iPhone", daysAgo: 30)
  try backup("phone-new", device: "Roy's iPhone", daysAgo: 1)
  try backup("pad-only", device: "iPad", daysAgo: 90)
  try backup("broken", device: nil, daysAgo: 5)
  let groups = JunkScanner(locations: s.locations).scan(only: ["iOS Device Backups"])
  let g = try #require(groups.first)
  #expect(Set(g.items.compactMap(\.note)) == ["Roy's iPhone", "iPad", JunkScanner.brokenBackupsLabel])
  #expect(Set(JunkScanner.preselect(groups).map(\.lastPathComponent)) == ["phone-old", "broken"])
  // Newest first, whatever the size.
  #expect(JunkScanner(locations: s.locations).iosBackups { false }.map(\.name) == ["phone-new", "broken", "phone-old", "pad-only"])
}

@Test func deletedUsersListsOnlyDiskImagesAndTicksNone() throws {
  let s = try Sandbox()
  let lib = s.root.appending(path: "Library")
  try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
  try s.file("Users/Deleted Users/olduser.dmg", bytes: 40_000, under: s.root)
  try s.file("Users/Deleted Users/olduser/Documents/a.txt", bytes: 40_000, under: s.root)
  try s.file("Users/Deleted Users/notes.txt", bytes: 40_000, under: s.root)
  var loc = s.locations
  loc.systemLibrary = lib
  let groups = JunkScanner(locations: loc).scan(only: ["Deleted Users"])
  #expect(groups.first?.items.map(\.name) == ["olduser.dmg"])
  #expect(JunkScanner.preselect(groups).isEmpty)
}

@Test func xcodeTicksOnlyProjectBuildsDeviceLogsAndUnavailableSimulators() throws {
  let s = try Sandbox()
  let x = "Library/Developer/Xcode"
  try s.file("\(x)/DerivedData/App-abc/Build/x.o", bytes: 30_000)
  try s.file("\(x)/DerivedData/ModuleCache.noindex/m.pcm", bytes: 30_000)
  try s.file("\(x)/DerivedData/SymbolCache.noindex/s", bytes: 30_000)
  try s.file("\(x)/DerivedData/ModuleCache/old.pcm", bytes: 30_000)
  try s.file("\(x)/iOS Device Logs/log.db", bytes: 30_000)
  try s.file("\(x)/iOS DeviceSupport/17.0 (21A329)/Symbols/x", bytes: 30_000)
  try s.file("\(x)/watchOS DeviceSupport/10.0/Symbols/x", bytes: 30_000)
  try s.file("Library/Developer/CoreSimulator/Caches/dyld/x", bytes: 30_000)
  let groups = JunkScanner(locations: s.locations).scan(only: ["Xcode Junk"])
  let g = try #require(groups.first)
  #expect(!g.items.contains { $0.name == "ModuleCache" })
  #expect(Set(g.items.compactMap(\.note)).isSuperset(of: ["Derived Data", "iOS Device Logs", "iOS Device Support", "watchOS Device Support", "Simulator Caches"]))
  #expect(Set(JunkScanner.preselect(groups).map(\.lastPathComponent)) == ["App-abc", "iOS Device Logs"])
  // A simulator simctl calls unavailable is ticked; an available one is not.
  let dead = ScanItem(url: s.home.appending(path: "dead"), size: 1, category: "Xcode Junk", note: "iPhone 8", info: JunkScanner.unavailableSimulatorInfo)
  let live = ScanItem(url: s.home.appending(path: "live"), size: 1, category: "Xcode Junk", note: "iPhone 16")
  #expect(JunkScanner.xcodeTicks([dead, live]) == [dead.url])
}

// MARK: Batch B sources

@Test func languageFilesListUnusedStringsFoldersByLanguage() throws {
  let s = try Sandbox()
  let app = try s.app("Plain", id: "com.example.plain")
  for lang in ["en", "Base", "fr_CA", "de", "French", "ja"] { try s.file("Contents/Resources/\(lang).lproj/Localizable.strings", bytes: 5000, under: app) }
  try s.file("Contents/Resources/ja.lproj/Help.png", bytes: 5000, under: app)      // not only strings: kept
  try s.file("Contents/Resources/de.lproj/Main.nib/keyedobjects.nib", bytes: 5000, under: app)
  try s.file("Contents/Frameworks/Kit.framework/Versions/A/_CodeSignature/CodeResources", bytes: 100, under: app)
  try s.file("Contents/Frameworks/Kit.framework/Versions/A/Resources/es.lproj/x.strings", bytes: 5000, under: app)
  try FileManager.default.createSymbolicLink(at: app.appending(path: "Contents/Frameworks/Kit.framework/Versions/Current"),
                                             withDestinationURL: URL(fileURLWithPath: "A"))
  let signed = try s.app("Sealed", id: "com.example.sealed")
  try s.file("Contents/_CodeSignature/CodeResources", bytes: 100, under: signed)
  try s.file("Contents/Resources/de.lproj/Localizable.strings", bytes: 5000, under: signed)
  let apple = try s.app("Pages", id: "com.apple.iWork.Pages")
  try s.file("Contents/Resources/de.lproj/Localizable.strings", bytes: 5000, under: apple)

  // An empty folder is listed at 0 KB beside a language that holds something; an all-empty language is not.
  try FileManager.default.createDirectory(at: signed.appending(path: "Contents/Resources/es_419.lproj"), withIntermediateDirectories: true)
  try s.file("Contents/Resources/es_419.lproj/Localizable.strings", bytes: 5000, under: app)
  try FileManager.default.createDirectory(at: signed.appending(path: "Contents/Resources/it.lproj"), withIntermediateDirectories: true)

  let apps = LanguageFiles.apps(in: [s.root.appending(path: "Applications")])
  let items = LanguageFiles(apps: apps, keep: ["en", "fr"]).scan()
  // Signed apps included, grouped by language, named by app, every folder ticked.
  #expect(Set(items.map { "\($0.note!)/\($0.info!)/\($0.name)" }) == [
    "German/Plain.app/de.lproj", "German/Sealed.app/de.lproj",
    "Spanish (Latin America)/Plain.app/es_419.lproj", "Spanish (Latin America)/Sealed.app/es_419.lproj"])
  #expect(LanguageFiles.ticks(items) == Set(items.map(\.url)))
  #expect(LanguageFiles.isSigned(signed) && !LanguageFiles.isSigned(app))
  #expect(LanguageFiles.languageCode("English.lproj") == "en" && LanguageFiles.languageCode("ua.lproj") == "uk" && LanguageFiles.languageCode("Base.lproj") == "base")
}

@Test func documentVersionsTickOnlyMiddleVersionsSavedWithinFourHours() throws {
  let doc = URL(fileURLWithPath: "/Users/x/Report.pages")
  let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
  func v(_ hours: Double) -> ScanItem {
    let d = t0.addingTimeInterval(hours * 3600)
    return ScanItem(url: DocumentVersions.itemURL(doc, d), size: 10, category: "Document Versions", modified: d, note: "Report.pages")
  }
  let items = [v(0), v(1), v(2), v(10), v(11)]   // oldest, close, close, far, newest
  #expect(DocumentVersions.ticks(items) == [items[1].url, items[2].url])
  #expect(DocumentVersions.ticks([v(0), v(1)]).isEmpty)
  let parsed = try #require(DocumentVersions.parse(items[3].url))
  #expect(parsed.doc.path == doc.path && parsed.date == t0.addingTimeInterval(36000))
  #expect(items[3].url.scheme == DocumentVersions.scheme && !items[3].url.isFileURL)
}

@Test func brokenLaunchPlistsUseWorkingDirectoryAndSkipDeclaredHelpers() throws {
  let s = try Sandbox()
  func agent(_ folder: URL, _ name: String, _ d: [String: Any]) throws {
    try s.file("\(name).plist", under: folder, data: plistData(d))
  }
  let user = s.home.appending(path: "Library/LaunchAgents"), sys = s.root.appending(path: "SysLaunch")
  try s.file("tools/run", bytes: 10, under: s.root)
  try agent(user, "ok.relative", ["Label": "ok.relative", "ProgramArguments": ["tools/run"], "WorkingDirectory": s.root.path])
  try agent(user, "gone.relative", ["Label": "gone.relative", "ProgramArguments": ["tools/missing"], "WorkingDirectory": s.root.path])
  try agent(user, "ok.path", ["Label": "ok.path", "ProgramArguments": ["sh"]])
  try agent(user, "no.program", ["Label": "no.program"])
  try agent(user, "bundle.program", ["Label": "bundle.program", "BundleProgram": "Contents/MacOS/x"])
  try agent(sys, "com.example.gone.daemon", ["Label": "com.example.gone.daemon", "Program": "/nonexistent/daemon"])
  try agent(sys, "com.example.helper", ["Label": "com.example.helper", "Program": "/nonexistent/helper"])
  let app = try s.app("Helped", id: "com.example.helped")
  try s.file("Contents/Info.plist", under: app, data: plistData(["CFBundleIdentifier": "com.example.helped", "SMPrivilegedExecutables": ["com.example.helper": "anchor"]]))
  let items = BrokenLoginItems(locations: s.locations).launchPlists()
  #expect(Set(items.map(\.name)) == ["gone.relative.plist", "no.program.plist", "com.example.gone.daemon.plist"])
  // Through the System Junk scan, the system daemon shows up too.
  let g = try #require(JunkScanner(locations: s.locations).scan(only: ["Orphaned Login Items"]).first)
  #expect(g.items.count == 3)
}

@Test func loginItemsWithMissingTargetsBecomeSpecialItems() throws {
  let items = BrokenLoginItems.loginItems([("Finder Helper", "/System/Library/CoreServices/Finder.app"), ("Gone", "/Applications/Gone.app"), ("Empty", "")])
  #expect(items.map(\.url.lastPathComponent) == ["Gone", "Empty"])
  #expect(items.allSatisfy { $0.url.scheme == BrokenLoginItems.scheme })
  // The Trasher never sees them.
  let file = ScanItem(url: URL(fileURLWithPath: "/tmp/x"), size: 1, category: "User Caches")
  let r = SpecialJunkItems.remove([file], home: URL(fileURLWithPath: "/tmp"))
  #expect(r.rest == [file] && r.errors.isEmpty)
}

@Test func xcodeSimulatorsRuntimesAndArchivesAreReadAndLabelled() throws {
  let s = try Sandbox()
  let devices = s.home.appending(path: "Library/Developer/CoreSimulator/Devices")
  try s.file("AAA/data/x", bytes: 20_000, under: devices)
  try s.file("BBB/data/x", bytes: 20_000, under: devices)
  try s.file("CCC/data/x", bytes: 20_000, under: devices)
  let json = """
  {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-17-0": [
    {"udid": "AAA", "name": "iPhone 15", "state": "Shutdown", "isAvailable": true},
    {"udid": "BBB", "name": "iPhone 8", "state": "Shutdown", "isAvailable": false},
    {"udid": "CCC", "name": "iPad", "state": "Booted", "isAvailable": true},
    {"udid": "DDD", "name": "No folder", "state": "Shutdown", "isAvailable": false}]}}
  """
  let sims = JunkScanner.simulators(Data(json.utf8), devicesRoot: devices)
  #expect(sims.map(\.name) == ["AAA", "BBB", "CCC"])
  #expect(sims[0].note == "Simulator: iPhone 15 (iOS 17.0)" && sims[2].locked != nil)
  #expect(JunkScanner.xcodeTicks(sims) == [sims[1].url])
  let rt = """
  {"X": {"deletable": true, "path": "/Library/Developer/CoreSimulator/Images/X.dmg", "sizeBytes": 7000000000, "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-17-2", "build": "21C62"},
   "Y": {"deletable": false, "path": "/Library/Developer/CoreSimulator/Images/Y.dmg", "sizeBytes": 1}}
  """
  let runtimes = JunkScanner.runtimes(Data(rt.utf8))
  #expect(runtimes.map(\.note) == ["Runtime: iOS 17.2 (21C62)"] && runtimes.first?.size == 7_000_000_000)

  let info: [String: Any] = ["Name": "Demo", "CreationDate": Date(), "ApplicationProperties": ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "34"]]
  try s.file("Library/Developer/Xcode/Archives/2026-11-04/Demo 4-11-26.xcarchive/Info.plist", data: plistData(info))
  try s.file("Library/Developer/Xcode/Archives/2026-11-04/Demo 4-11-26.xcarchive/Products/a", bytes: 20_000)
  try s.file("Library/Developer/Xcode/DocumentationCache/iOS 17.0/x", bytes: 20_000)
  let darwin = s.root.appending(path: "C")
  try s.file("org.llvm.clang/ModuleCache/m.pcm", bytes: 20_000, under: darwin)
  var loc = s.locations
  loc.userCacheDir = darwin
  let groups = JunkScanner(locations: loc).scan(only: ["Xcode Junk", "User Caches"])
  let xcode = try #require(groups.first { $0.title == "Xcode Junk" })
  #expect(xcode.items.contains { $0.note?.hasPrefix("Archive: Demo 1.2 (34), ") == true })
  #expect(Set(xcode.items.compactMap(\.note)).isSuperset(of: ["Documentation Cache", "Module Caches"]))
  #expect(JunkScanner.preselect([xcode]).isEmpty)
  #expect(groups.first { $0.title == "User Caches" }?.items.contains { $0.name == "org.llvm.clang" } == false)
}

@Test func systemJunkListsNewGroupsEvenWhenEmpty() throws {
  let s = try Sandbox()
  let titles = Set(JunkScanner(locations: s.locations).scan(only: JunkScanner.systemJunkTitles).map(\.title))
  #expect(titles.isSuperset(of: ["Language Files", "Document Versions", "iOS Device Backups", "Deleted Users", "Xcode Junk", "Orphaned Login Items"]))
}

@Test func aiToolCachesAreListedOnlyInAIClutter() throws {
  let s = try Sandbox()
  try s.file("Library/Caches/com.anthropic.claudefordesktop/Cache_Data/f", bytes: 50_000)
  try s.file("Library/Caches/claude-cli-nodejs/x", bytes: 50_000)
  try s.file("Library/Caches/com.example.editor/blob", bytes: 50_000)
  let names = JunkScanner(locations: s.locations).userCaches { false }.map(\.name)
  #expect(names == ["com.example.editor"])
}

@Test func electronGradleDropboxAndMovedSpotifyCachesAreFound() throws {
  let s = try Sandbox()
  // An Electron app (folder named after the app) and one that is not Electron.
  let app = try s.app("Slackish", id: "com.example.slackish")
  try FileManager.default.createDirectory(at: app.appending(path: "Contents/Frameworks/Electron Framework.framework"), withIntermediateDirectories: true)
  _ = try s.app("Plain", id: "com.example.plain")
  try s.file("Library/Application Support/Slackish/Cache/data_1", bytes: 20_000)
  try s.file("Library/Application Support/Plain/Cache/data_1", bytes: 20_000)
  try s.file(".gradle/caches/modules-2/x.jar", bytes: 30_000)
  try s.file("Dropbox/.dropbox.cache/old/f", bytes: 40_000)
  let moved = s.root.appending(path: "Ext/SpotifyCache")
  try s.file("Storage/blob", bytes: 50_000, under: moved)
  try s.file("Library/Application Support/Spotify/prefs", data: Data("autologin.username=\"x\"\nstorage.location=\"\(moved.path)\"\n".utf8))
  let items = JunkScanner(locations: s.locations).userCaches { false }
  let byPath = Dictionary(items.map { ($0.url.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
  let electron = byPath[s.home.appending(path: "Library/Application Support/Slackish/Cache").standardizedFileURL.path]
  #expect(electron?.note == "Slackish")
  #expect(byPath[s.home.appending(path: "Library/Application Support/Plain/Cache").standardizedFileURL.path] == nil)
  #expect(byPath[s.home.appending(path: ".gradle/caches").standardizedFileURL.path]?.note == "Gradle")
  #expect(byPath[s.home.appending(path: "Dropbox/.dropbox.cache").standardizedFileURL.path]?.note == "Dropbox")
  let spotify = byPath[moved.appending(path: "Storage").standardizedFileURL.path]
  #expect(spotify?.note == "Spotify cache")
  // Plain caches are ticked; the moved Spotify cache may hold offline music, so it is not.
  let ticks = JunkScanner.preselect([ScanGroup(title: "User Caches", symbol: "", detail: "", items: items)])
  #expect(electron.map { ticks.contains($0.url) } == true)
  #expect(spotify.map { ticks.contains($0.url) } == false)
}

@Test func migrationDyldCacheIsListedWithSystemCaches() throws {
  let s = try Sandbox()
  let lib = s.root.appending(path: "Library")
  try s.file("SystemMigration/History/Migration-1234/QuarantineRoot/private/var/db/dyld/dyld_shared_cache_arm64e", bytes: 60_000, under: lib)
  try s.file("SystemMigration/History/Migration-1234/QuarantineRoot/private/var/db/other/keep", bytes: 60_000, under: lib)
  var loc = s.locations
  loc.systemLibrary = lib
  let items = JunkScanner(locations: loc).systemCaches { false }
  #expect(items.map(\.url.lastPathComponent) == ["dyld"])
  #expect(items.first?.note == "System Migration")
}

@Test func printingAndPeriodicLogsAreSystemLogs() throws {
  let s = try Sandbox()
  let varlog = s.root.appending(path: "varlog")
  try s.file("cups/access_log", bytes: 40_000, under: varlog)
  try s.file("daily.out", bytes: 40_000, under: varlog)
  try s.file("weekly.out", bytes: 40_000, under: varlog)
  try s.file("monthly.out", bytes: 40_000, under: varlog)
  var loc = s.locations
  loc.systemLogs = varlog
  let names = Set(JunkScanner(locations: loc).systemLogs { false }.map(\.name))
  #expect(names == ["access_log", "daily.out", "weekly.out", "monthly.out"])
}

@Test func downloadsLogIsListedAndClearedWithoutRemovingTheDatabase() throws {
  let s = try Sandbox()
  let db = s.home.appending(path: "Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2")
  try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
  FileManager.default.createFile(atPath: db.path, contents: nil)
  let rows = (0..<200).map { "INSERT INTO LSQuarantineEvent VALUES ('id\($0)', 'https://example.com/\(String(repeating: "x", count: 200))')" }
  #expect(SQLite.exec(db, ["CREATE TABLE LSQuarantineEvent (LSQuarantineEventIdentifier TEXT, LSQuarantineDataURLString TEXT)"] + rows) == nil)
  let item = try #require(JunkScanner(locations: s.locations).userLogs { false }.first { $0.url.scheme == QuarantineLog.scheme })
  #expect(item.note == "com.apple.LaunchServices")
  #expect(item.count == 200)
  let r = SpecialJunkItems.remove([item], home: s.home)
  #expect(r.rest.isEmpty && r.errors.isEmpty)
  #expect(r.freed > 0)
  #expect(FileManager.default.fileExists(atPath: db.path))
  #expect(SQLite.count(db, "SELECT COUNT(*) FROM LSQuarantineEvent") == 0)
  #expect(JunkScanner(locations: s.locations).userLogs { false }.allSatisfy { $0.url.scheme != QuarantineLog.scheme })
}

@Test func simulatorsAndRuntimesAreRemovedThroughSimctl() {
  final class Calls: @unchecked Sendable { var list: [[String]] = [] }
  let calls = Calls()
  let dev = URL(fileURLWithPath: "/Users/x/Library/Developer/CoreSimulator/Devices/AAAA-1111")
  let sim = ScanItem(url: dev, size: 100, category: "Xcode Junk", note: "Simulator: iPhone 15 (iOS 17.0)")
  let rt = ScanItem(url: URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Volumes/iOS_21A/x.simruntime"), size: 900,
                    category: "Xcode Junk", note: "Runtime: iOS 17.0")
  let unknownRt = ScanItem(url: URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Volumes/old/y.simruntime"), size: 50,
                           category: "Xcode Junk", note: "Runtime: iOS 16.0")
  let cache = ScanItem(url: URL(fileURLWithPath: "/Users/x/Library/Caches/foo"), size: 10, category: "User Caches")
  let list = #"{"RT-1":{"identifier":"RT-1","path":"/Library/Developer/CoreSimulator/Volumes/iOS_21A/x.simruntime","deletable":true}}"#
  let r = SimulatorRemoval.remove([sim, rt, unknownRt, cache], run: { calls.list.append($0); return true }, runtimeList: { Data(list.utf8) })
  #expect(calls.list == [["simctl", "delete", "AAAA-1111"], ["simctl", "runtime", "delete", "RT-1"]])
  #expect(r.freed == 1000)
  #expect(r.rest.map(\.url) == [unknownRt.url, cache.url])
  // A failed simctl leaves the item to the Trash.
  let failed = SimulatorRemoval.remove([sim], run: { _ in false }, runtimeList: { nil })
  #expect(failed.rest.map(\.url) == [sim.url] && failed.freed == 0)
}
