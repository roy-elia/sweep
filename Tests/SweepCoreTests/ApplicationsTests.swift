import Foundation
import Testing
@testable import SweepCore

/// Writes a minimal bundle (Info.plist plus a payload) at `path` under the sandbox root.
@discardableResult
private func bundle(_ s: Sandbox, _ path: String, id: String, extra: [String: Any] = [:], bytes: Int = 10000) throws -> URL {
  let url = s.root.appending(path: path)
  var plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": url.deletingPathExtension().lastPathComponent, "CFBundleShortVersionString": "1.0"]
  plist.merge(extra) { $1 }
  try s.file("Contents/Info.plist", under: url, data: try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
  try s.file("Contents/MacOS/bin", bytes: bytes, under: url)
  return url
}

private func age(_ s: Sandbox, _ paths: [String], days: Double = 90) throws {
  for p in paths {
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: s.home.appending(path: "Library/\(p)").path)
  }
}

@Test func scanFindsNestedSuitesAndSkipsWebAppShims() throws {
  let s = try Sandbox()
  try bundle(s, "Applications/Utilities/Vendor Suite/ACC/Suite.app", id: "com.vendor.suite")
  try bundle(s, "Applications/Too/Deep/For/Scan/Hidden.app", id: "com.vendor.hidden")
  try bundle(s, "Applications/Chrome Apps.localized/Teams (PWA).app", id: "com.google.Chrome.app.abc", extra: ["CrAppModeShortcutID": "abc"])
  try bundle(s, "Applications/Agent.app", id: "com.vendor.agent", extra: ["LSUIElement": true])
  try bundle(s, "Applications/Helper.app", id: "com.vendor.helper", extra: ["LSBackgroundOnly": "1"])
  let apps = AppInventory.scan(folders: s.locations.applicationFolders)
  // The walk has no depth limit now, so the deeply nested app is found too.
  #expect(Set(apps.map(\.bundleID)) == ["com.vendor.suite", "com.vendor.hidden", "com.vendor.agent", "com.vendor.helper"])
  #expect(apps.filter(\.isBackground).map(\.bundleID).sorted() == ["com.vendor.agent", "com.vendor.helper"])
}

@Test func unusedSkipsAgentsRunningAppsAndRecentLaunches() {
  let now = Date()
  func app(_ id: String, daysAgo: Double?, background: Bool = false) -> AppRecord {
    AppRecord(url: URL(fileURLWithPath: "/Applications/\(id).app"), name: id, bundleID: id, version: "", size: 1,
              lastUsed: daysAgo.map { now.addingTimeInterval(-$0 * 86400) }, isBackground: background)
  }
  let apps = [app("old", daysAgo: 400), app("recent", daysAgo: 10), app("never", daysAgo: nil), app("agent", daysAgo: 400, background: true), app("running", daysAgo: 400)]
  #expect(AppInventory.unused(apps, now: now, running: ["running"]).map(\.bundleID) == ["old", "never"])
}

@Test func appSizeIncludesSupportFiles() throws {
  let s = try Sandbox()
  _ = try s.app("Editor", id: "com.example.editor")
  try s.file("Library/Application Support/Editor/db", bytes: 50000)
  try s.file("Library/Containers/com.example.editor/Data/x", bytes: 20000)
  let apps = LeftoverFinder(locations: s.locations).withSupport(AppInventory.scan(folders: s.locations.applicationFolders))
  #expect(apps[0].supportSize >= 70000)
  #expect(apps[0].totalSize == apps[0].size + apps[0].supportSize)
}

@Test func orphansIgnoreFilesOwnedByInstalledBundles() throws {
  let s = try Sandbox()
  let editor = try bundle(s, "Applications/Editor.app", id: "com.example.editor")
  try bundle(s, "Applications/Editor.app/Contents/PlugIns/Share.appex", id: "com.example.share-extension")
  try bundle(s, "Applications/Suite.app", id: "com.vendor.acc.Suite")
  try bundle(s, "home/Library/Application Support/Vendor/Helpers/Updater.app", id: "com.vendor.updater")
  try s.file(".local/bin/mytool", bytes: 10)
  let lib = [
    "Containers/com.example.share-extension/Data/x",          // extension inside an installed app
    "Containers/com.example.editor.helper/Data/x",            // child of an installed id
    "Application Scripts/ABCDE12345.group.com.example.editor/s", // team-prefixed group of an installed app
    "Application Scripts/TEAM000001.com.other.thing/s",       // group of a team that signed an installed app
    "Containers/com.vendor.acc.anc.ContextMenu/Data/x",       // sibling in the same product namespace
    "HTTPStorages/com.vendor.updater/x",                      // helper living in Application Support
    "HTTPStorages/com.example.mytool/x",                      // command-line tool
    "Preferences/systemgroup.com.apple.thing.plist",          // macOS
    "Preferences/com.firebase.FIRInstallations.plist",        // shared SDK
    "Containers/com.gone.app/Data/x",                         // genuinely orphaned
    "Preferences/com.gone.app.plist",                         // genuinely orphaned
  ]
  for p in lib { try s.file("Library/\(p)", bytes: 500) }
  try FileManager.default.createDirectory(at: s.home.appending(path: "Library/Application Scripts/com.empty.app"), withIntermediateDirectories: true)
  try s.file("Library/Caches/com.fresh.app/c", bytes: 500)
  try age(s, lib.map { p in p.split(separator: "/").prefix(2).joined(separator: "/") } + ["Application Scripts/com.empty.app"])

  var finder = LeftoverFinder(locations: s.locations)
  finder.toolFolders = []
  let ids = Set(["com.example.editor", "com.vendor.acc.Suite"]).union(AppInventory.nestedBundleIDs(in: editor))
    .union(LeftoverFinder.bundleIDs(under: s.home.appending(path: "Library/Application Support")))
  let orphans = finder.orphans(installedIDs: ids, teamIDs: ["TEAM000001"])
  #expect(Set(orphans.map(\.name)) == ["com.gone.app", "com.gone.app.plist"])
  #expect(orphans.allSatisfy { $0.modified != nil })
}

@Test func normalizeStripsTeamAndGroupPrefixes() {
  #expect(LeftoverFinder.normalize("UBF8T346G9.group.com.microsoft.shared") == ("UBF8T346G9", "com.microsoft.shared"))
  #expect(LeftoverFinder.normalize("group.6HB5Y2QTA3.com.psdr.services") == ("6HB5Y2QTA3", "com.psdr.services"))
  #expect(LeftoverFinder.normalize("JQ525L2MZD-com.adobe.flags") == ("JQ525L2MZD", "com.adobe.flags"))
  #expect(LeftoverFinder.normalize("com.example.app") == (nil, "com.example.app"))
  #expect(!LeftoverFinder.isOwned("com.microsoft.teams2", by: "com.microsoft.word"))
  #expect(LeftoverFinder.isOwned("com.adobe.acc.anc.menu", by: "com.adobe.acc.adobecreativecloud"))
}

@Test func systemAppsAreListedProtectedOnlyWhenAskedAndSearchedByIDAlone() throws {
  let s = try Sandbox()
  try bundle(s, "Applications/Notes.app", id: "com.apple.Notes")
  try bundle(s, "Applications/Editor.app", id: "com.example.editor")
  #expect(AppInventory.scan(folders: s.locations.applicationFolders).map(\.bundleID) == ["com.example.editor"])
  let all = AppInventory.scan(folders: s.locations.applicationFolders, systemApps: true)
  #expect(all.map(\.bundleID) == ["com.example.editor", "com.apple.Notes"])
  let notes = try #require(all.first { $0.bundleID == "com.apple.Notes" })
  #expect(notes.isProtected && !all[0].isProtected)
  try s.file("Library/Containers/com.apple.Notes/Data/x", bytes: 1000)
  try s.file("Library/Application Support/Notes/y", bytes: 1000)
  let found = LeftoverFinder(locations: s.locations).leftovers(for: notes).map(\.url.lastPathComponent)
  #expect(found == ["com.apple.Notes"])
}

@Test func trashedAppIsOfferedOnlyWhenItLeftLibraryFiles() throws {
  let s = try Sandbox()
  let editor = try bundle(s, "home/.Trash/Editor.app", id: "com.example.editor")
  let viewer = try bundle(s, "home/.Trash/Viewer.app", id: "com.example.viewer")
  try s.file("Library/Containers/com.example.editor/Data/x", bytes: 1000)
  try s.file("Documents/Viewer/notes.txt", bytes: 1000)
  let finder = LeftoverFinder(locations: s.locations)
  let found = try #require(finder.trashedApp(editor))
  #expect(found.app.isInTrash && found.app.bundleID == "com.example.editor")
  #expect(found.files.map(\.url.lastPathComponent) == ["com.example.editor"])
  // Only a folder in Documents (opt-in) is not worth an alert.
  #expect(finder.trashedApp(viewer) == nil)
}

@Test func macOSUpdateNamesDoNotRepeatTheirVersion() {
  #expect(SystemUpdates.Update(name: "macOS Tahoe 26.7.3", version: "26.7.3", key: "a").label == "macOS Tahoe 26.7.3")
  #expect(SystemUpdates.Update(name: "Safari", version: "27.2", key: "b").label == "Safari 27.2")
  #expect(SystemUpdates.Update(name: "XProtect", version: "", key: "c").label == "XProtect")
}
