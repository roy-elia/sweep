import Foundation
import Testing
@testable import SweepCore

@discardableResult
private func makeApp(_ s: Sandbox, _ path: String, id: String, extra: [String: Any] = [:], macOS: Bool = true) throws -> URL {
  let url = s.root.appending(path: path)
  var plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": url.deletingPathExtension().lastPathComponent, "CFBundleShortVersionString": "1.0"]
  plist.merge(extra) { $1 }
  try s.file("Contents/Info.plist", under: url, data: try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
  try s.file(macOS ? "Contents/MacOS/bin" : "Contents/Resources/x", bytes: 1000, under: url)
  return url
}

private func plist(_ dict: [String: Any]) throws -> Data {
  try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
}

/// Sandbox locations that also have a system Library, a launch folder per kind and /var/folders.
private func fullLocations(_ s: Sandbox) -> Locations {
  Locations(home: s.home, applicationFolders: [s.root.appending(path: "Applications")],
            systemLaunchFolders: [s.root.appending(path: "SysLib/LaunchAgents"), s.root.appending(path: "SysLib/LaunchDaemons")],
            systemLibrary: s.root.appending(path: "SysLib"), userCacheDir: s.root.appending(path: "folders/xx/C"))
}

@Test func matcherUsesWholeIDsAndEveryNameWord() {
  let m = AppMatcher(bundleID: "com.Example.Editor", name: "Fancy Editor")
  for n in ["com.example.editor", "ABCDE12345.com.example.editor", "group.com.example.editor", "com.example.editor.savedState",
            "com.example.editor.plist", "com.example.editor.helper", "com.example.editor_7.log"] {
    #expect(m.matches(n, isFile: n.contains("plist")), "\(n)")
  }
  for n in ["com.example.editorial", "xcom.example.editor", "com.example"] { #expect(!m.matches(n, isFile: false), "\(n)") }
  #expect(m.matches("Fancy Editor", isFile: false))
  #expect(m.matches("Fancy Editor Helper", isFile: false))
  #expect(m.matches("Editor Fancy", isFile: false))
  #expect(m.matches("Fancy Editor.log", isFile: true))
  #expect(!m.matches("Fancy", isFile: false))
  #expect(!m.matches("Fancy Editor 2", isFile: false))
  #expect(!m.matches("Fancy Editor.log", isFile: true, byName: false))
  // Names too short to tell apart are not matched by name.
  #expect(!AppMatcher(bundleID: "a.b.c", name: "Go").matches("Go", isFile: false))
}

@Test func discoveryWalksDeepAndKeepsOnlyRealApps() throws {
  let s = try Sandbox()
  try makeApp(s, "Applications/A/B/C/D/E/Deep.app", id: "com.vendor.deep")
  try makeApp(s, "Applications/Broken.app", id: "com.vendor.broken", macOS: false)
  try makeApp(s, "Applications/Windows.pvm/Win.app", id: "com.vendor.vm")
  try makeApp(s, "Applications/Shim.app", id: "com.google.Chrome.app.xyz")
  try makeApp(s, "Applications/Deep.app/Contents/Helpers/Inner.app", id: "com.vendor.inner")
  let elsewhere = try makeApp(s, "home/Tools/Spotted.app", id: "com.vendor.spotted")
  let apps = AppInventory.scan(folders: s.locations.applicationFolders, extra: [elsewhere])
  #expect(Set(apps.map(\.bundleID)) == ["com.vendor.deep", "com.vendor.spotted"])
  // Spotlight results inside another app, the Library, hidden folders or backups are dropped.
  let home = s.home
  let found = [elsewhere, home.appending(path: "Library/X/Y.app"), home.appending(path: ".build/Z.app"),
               URL(fileURLWithPath: "/Applications/A.app/Contents/B.app"), URL(fileURLWithPath: "/Volumes/Backups.backupdb/C.app")]
  #expect(AppDiscovery.userApps(found, home: home) == [elsewhere])
}

@Test func appFilesComeFromEveryLibraryAndLaunchd() throws {
  let s = try Sandbox()
  let loc = fullLocations(s)
  let app = try makeApp(s, "Applications/Google Chrome.app", id: "com.google.Chrome",
                        extra: ["SMPrivilegedExecutables": ["com.google.Chrome.UpdaterPrivilegedHelper": "identifier x"], "CFBundleExecutable": "Google Chrome"])
  try s.file("Contents/Library/LaunchServices/com.google.Keystone.daemon", bytes: 10, under: app)
  let sys = s.root.appending(path: "SysLib")
  let h = s.home.appending(path: "Library")
  let r = s.root
  try s.file("Library/Application Support/Google/Chrome/Default/x")              // vendor folder
  try s.file("Library/Caches/com.google.Chrome/c")
  try s.file("Library/Caches/Google/Chrome/c")
  try s.file("Library/Preferences/com.google.Chrome.plist")
  try s.file("Library/Cookies/com.google.Chrome.binarycookies")
  try s.file("Library/Google Chrome Data/x")                                     // top of ~/Library, by name
  try s.file("Library/Logs/DiagnosticReports/Google Chrome-2026-01-01-1200.ips")
  try s.file("Library/LaunchAgents/com.google.Chrome.wake.plist")
  try s.file("Library/LaunchAgents/updater.plist", data: try plist(["Label": "u", "AssociatedBundleIdentifiers": ["com.google.chrome"]]))
  try s.file("Application Support/Google Chrome/x", under: sys)
  try s.file("Preferences/com.google.Chrome.plist", under: sys)
  try s.file("LaunchDaemons/com.google.Chrome.UpdaterPrivilegedHelper.plist", under: sys)
  try s.file("LaunchDaemons/keystone.plist", under: sys, data: try plist(["Label": "com.google.Keystone.daemon"]))
  try s.file("Logs/DiagnosticReports/Google Chrome_2026-01-01_Mac.diag", under: sys)
  try s.file("Documentation/Applications/com.google.Chrome.help/x", under: sys)
  try s.file("folders/xx/C/com.google.Chrome/x", under: r)
  try s.file("folders/xx/T/com.google.Chrome.tmp/x", under: r)
  let want = [
    h.appending(path: "Application Support/Google/Chrome"), h.appending(path: "Caches/com.google.Chrome"), h.appending(path: "Caches/Google/Chrome"),
    h.appending(path: "Preferences/com.google.Chrome.plist"), h.appending(path: "Cookies/com.google.Chrome.binarycookies"),
    h.appending(path: "Google Chrome Data"), h.appending(path: "Logs/DiagnosticReports/Google Chrome-2026-01-01-1200.ips"),
    h.appending(path: "LaunchAgents/com.google.Chrome.wake.plist"), h.appending(path: "LaunchAgents/updater.plist"),
    sys.appending(path: "Application Support/Google Chrome"), sys.appending(path: "Preferences/com.google.Chrome.plist"),
    sys.appending(path: "LaunchDaemons/com.google.Chrome.UpdaterPrivilegedHelper.plist"), sys.appending(path: "LaunchDaemons/keystone.plist"),
    sys.appending(path: "Logs/DiagnosticReports/Google Chrome_2026-01-01_Mac.diag"), sys.appending(path: "Documentation/Applications/com.google.Chrome.help"),
    r.appending(path: "folders/xx/C/com.google.Chrome"), r.appending(path: "folders/xx/T/com.google.Chrome.tmp"),
  ]
  // Not Chrome's.
  try s.file("Library/Application Support/Google/Drive/x")
  try s.file("Library/Caches/com.google.Chromecast/x")
  try s.file("Library/LaunchAgents/com.other.plist", data: try plist(["Label": "com.other", "AssociatedBundleIdentifiers": "com.other.app"]))
  try s.file("Library/Logs/DiagnosticReports/Google Drive-2026.ips")

  var finder = LeftoverFinder(locations: loc)
  finder.receipts = { ["com.google.Chrome.pkg", "com.other.pkg"] }
  let found = finder.files(bundleID: "com.google.Chrome", name: "Google Chrome", bundle: app)
  let paths = Set(found.filter { $0.category != "Receipts" }.map(\.url.standardizedFileURL.path))
  #expect(paths == Set(want.map(\.standardizedFileURL.path)))
  #expect(found.filter { $0.category == "Receipts" }.map(\.note) == ["com.google.Chrome.pkg"])
  #expect(found.first { $0.name == "keystone.plist" }?.category == "LaunchDaemons")
}

@Test func leftoverAppsCollectEverythingARemovedAppLeft() throws {
  let s = try Sandbox()
  _ = try s.app("Editor", id: "com.example.editor")
  let lib = ["Preferences/com.gone.app.plist", "Containers/com.gone.app", "Application Support/com.gone.app", "Logs/com.gone.app.log",
             "LaunchAgents/com.gone.app.agent.plist", "Preferences/com.gone.app.helper.plist", "Containers/com.example.oldhelper",
             "Caches/com.solo.cache"]
  for p in lib {
    if p.hasSuffix(".plist") || p.hasSuffix(".log") { try s.file("Library/\(p)", bytes: 300) } else { try s.file("Library/\(p)/x", bytes: 300) }
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90 * 86400)], ofItemAtPath: s.home.appending(path: "Library/\(p)").path)
  }
  var finder = LeftoverFinder(locations: s.locations)
  finder.toolFolders = []
  let groups = finder.leftoverApps(installedIDs: ["com.example.editor"])
  // One group: the helper joins its app; Editor's vendor keeps its old helper; a cache alone is not a candidate.
  #expect(groups.map(\.id) == ["com.gone.app"])
  #expect(Set(groups[0].items.map(\.name)) == ["com.gone.app.plist", "com.gone.app", "com.gone.app.log", "com.gone.app.agent.plist", "com.gone.app.helper.plist"])
}

@Test func uninstallStepsUnloadForgetAndClearPreferences() throws {
  let s = try Sandbox()
  let app = try makeApp(s, "Applications/Tool.app", id: "com.vendor.tool")
  try makeApp(s, "Applications/Tool.app/Contents/Library/LoginItems/Tool Helper.app", id: "com.vendor.tool.helper")
  let files = [
    s.home.appending(path: "Library/LaunchAgents/com.vendor.tool.agent.plist"),
    URL(fileURLWithPath: "/Library/LaunchDaemons/com.vendor.tool.daemon.plist"),
    s.home.appending(path: "Library/Preferences/com.vendor.tool.plist"),
    URL(fileURLWithPath: "/private/var/db/receipts/com.vendor.tool.pkg.plist"),
    s.home.appending(path: "Library/Caches/com.vendor.tool"),
  ]
  let st = UninstallSteps.plan(files: files, app: app, home: s.home, uid: 501)
  #expect(st.userBefore.contains(["/bin/launchctl", "bootout", "gui/501", files[0].path]))
  #expect(st.userBefore.contains(["/bin/launchctl", "bootout", "gui/501/com.vendor.tool.helper"]))
  #expect(st.userBefore.contains { $0.first == "/usr/bin/osascript" && $0.last?.contains("login item \"Tool Helper\"") == true })
  #expect(st.adminBefore == ["/bin/launchctl bootout system '/Library/LaunchDaemons/com.vendor.tool.daemon.plist'"])
  #expect(st.userAfter == [["/usr/bin/defaults", "delete", "com.vendor.tool"]])
  #expect(st.adminAfter == ["/usr/sbin/pkgutil --forget 'com.vendor.tool.pkg'"])
  #expect(st.notTrashed == [files[3]])
  #expect(st.dockApps == [app])
  // A reset keeps the app: no login-item or Dock changes.
  let reset = UninstallSteps.plan(files: [], app: nil, home: s.home, uid: 501)
  #expect(reset.userBefore.isEmpty && reset.dockApps.isEmpty)
  // The administrator script moves to the Trash and never removes.
  let script = st.adminScript(moving: [(URL(fileURLWithPath: "/Library/Application Support/Tool"), s.home.appending(path: ".Trash/Tool 1"))]) ?? ""
  #expect(script.contains("/bin/mv -n '/Library/Application Support/Tool'"))
  #expect(!script.contains("rm "))
  #expect(script.range(of: "bootout")!.lowerBound < script.range(of: "/bin/mv")!.lowerBound)
  #expect(script.range(of: "/bin/mv")!.lowerBound < script.range(of: "pkgutil")!.lowerBound)
}

@Test func dockTileIsRemovedOnlyWhenPresent() {
  func tile(_ id: String, _ path: String) -> [String: Any] {
    ["tile-data": ["bundle-identifier": id, "file-data": ["_CFURLString": "file://\(path)/", "_CFURLStringType": 15]]]
  }
  let dock: [String: Any] = ["persistent-apps": [tile("com.vendor.tool", "/Applications/Tool.app"), tile("com.other", "/Applications/Other.app")],
                             "persistent-others": [], "orientation": "bottom"]
  let edited = UninstallSteps.dockRemoving(URL(fileURLWithPath: "/Applications/Tool.app"), bundleID: "com.vendor.tool", from: dock)
  #expect((edited?["persistent-apps"] as? [Any])?.count == 1)
  #expect(edited?["orientation"] as? String == "bottom")
  // Matched by path when the id is unknown.
  #expect(UninstallSteps.dockRemoving(URL(fileURLWithPath: "/Applications/Tool.app"), bundleID: nil, from: dock) != nil)
  #expect(UninstallSteps.dockRemoving(URL(fileURLWithPath: "/Applications/Absent.app"), bundleID: "com.absent", from: dock) == nil)
}

/// A plug-in bundle with its own id, as installers put them in the Library.
@discardableResult
private func makePlugin(_ s: Sandbox, _ path: String, id: String?, under base: URL) throws -> URL {
  let url = base.appending(path: path)
  var info: [String: Any] = ["CFBundleName": url.deletingPathExtension().lastPathComponent]
  if let id { info["CFBundleIdentifier"] = id }
  try s.file("Contents/Info.plist", under: url, data: try plist(info))
  try s.file("Contents/MacOS/x", bytes: 500, under: url)
  return url
}

@Test func uninstallFindsPluginsHelperToolsUserDataInstallersAndOldCrashLogs() throws {
  let s = try Sandbox()
  let loc = fullLocations(s)
  let app = try makeApp(s, "Applications/Fancy Editor.app", id: "com.fancy.editor",
                        extra: ["SMPrivilegedExecutables": ["com.fancy.editor.helper": "identifier x"], "CFBundleExecutable": "Fancy Editor"])
  // A Quick Look generator the app ships inside its bundle and also copies out.
  try makePlugin(s, "Contents/Library/QuickLook/Shipped.qlgenerator", id: "com.fancy.shipped-ql", under: app)
  let sys = s.root.appending(path: "SysLib")
  let h = s.home.appending(path: "Library")
  var want = [
    try makePlugin(s, "PreferencePanes/Fancy Editor.prefPane", id: "com.fancy.editor.prefpane", under: h),
    try makePlugin(s, "QuickLook/Shipped.qlgenerator", id: "com.fancy.shipped-ql", under: h),
    try makePlugin(s, "Spotlight/FancyImporter.mdimporter", id: "com.fancy.editor-importer", under: sys),
    try makePlugin(s, "Screen Savers/Fancy Editor Saver.saver", id: nil, under: h),
    try makePlugin(s, "Extensions/FancyDriver.kext", id: "com.fancy.editor.driver", under: sys),
    try makePlugin(s, "Audio/Plug-Ins/Components/Fancy Editor.component", id: nil, under: sys),
    try makePlugin(s, "Audio/Plug-Ins/CLAP/Fancy Editor.clap", id: nil, under: h),
    try s.file("PrivilegedHelperTools/com.fancy.editor.helper", under: sys),
    try s.file("Downloads/FancyEditor-2.4.1-arm64.dmg"),
    try s.file("Downloads/fancy_editor_setup_3.0.pkg"),
    try s.file("Library/Logs/CrashReporter/Fancy Editor.crash.log"),
    try s.file("Library/Application Support/CrashReporter/Fancy Editor_ABCD1234.plist"),
  ]
  try s.file("Documents/Fancy Editor/project.fe")
  try s.file("Logs/HangReporter/Fancy Editor/hang.txt", under: sys)
  want += [s.home.appending(path: "Documents/Fancy Editor"), sys.appending(path: "Logs/HangReporter/Fancy Editor")]
  // Another app's things, however close their names or ids.
  try makePlugin(s, "PreferencePanes/Fancy Editor Pro.prefPane", id: "com.fancy.editorpro.prefpane", under: h)
  try makePlugin(s, "QuickLook/Fancy Editor.qlgenerator", id: "com.rival.fancyeditor-ql", under: h)
  try makePlugin(s, "Screen Savers/Fancy Editor Pro.saver", id: nil, under: h)
  try makePlugin(s, "Audio/Plug-Ins/VST3/Fancy.vst3", id: nil, under: h)
  try s.file("PrivilegedHelperTools/com.fancy.editorpro.helper", under: sys)
  try s.file("Documents/Fancy Editor Pro/x")
  try s.file("Documents/Fancy/x")
  try s.file("Downloads/Fancy Editor Pro 2.dmg")
  try s.file("Downloads/Fancy Editor notes.txt")
  try s.file("Library/Logs/CrashReporter/Fancy Editor Pro.crash.log")
  try s.file("Logs/HangReporter/Fancy Editor Pro/hang.txt", under: sys)

  var finder = LeftoverFinder(locations: loc)
  finder.receipts = { [] }
  let found = finder.files(bundleID: "com.fancy.editor", name: "Fancy Editor", bundle: app)
  #expect(Set(found.map(\.url.standardizedFileURL.path)) == Set(want.map(\.standardizedFileURL.path)))
  func cat(_ name: String) -> String? { found.first { $0.name == name }?.category }
  #expect(cat("Fancy Editor.prefPane") == "Plugins")
  #expect(cat("FancyDriver.kext") == "Plugins")
  #expect(cat("Fancy Editor.clap") == "Plugins")
  #expect(cat("com.fancy.editor.helper") == "Privileged Helpers")
  #expect(cat("FancyEditor-2.4.1-arm64.dmg") == "Installers")
  #expect(cat("Fancy Editor.crash.log") == "Crash Reports")
  #expect(found.first { $0.url.path.hasSuffix("Documents/Fancy Editor") }?.category == "User Data")
  #expect(found.first { $0.url.path.hasSuffix("HangReporter/Fancy Editor") }?.category == "Crash Reports")
  // User data and installers are offered but never preselected or counted in the app's size.
  #expect(LeftoverFinder.optInCategories == ["User Data", "Installers"])

  // A removed app found by id alone never takes Documents or Downloads.
  let byID = finder.files(bundleID: "com.fancy.editor", name: nil)
  #expect(!byID.contains { LeftoverFinder.optInCategories.contains($0.category) })
  #expect(byID.contains { $0.name == "FancyDriver.kext" })
}

@Test func installerNamesMatchOnlyTheirApp() {
  let m = AppMatcher(bundleID: "com.google.chrome", name: "Google Chrome")
  for n in ["googlechrome.dmg", "Google Chrome 131.0.dmg", "google-chrome_universal.pkg", "GoogleChrome-macOS-arm64.zip", "Google Chrome (1).dmg"] {
    #expect(LeftoverFinder.isInstaller(n, of: m), "\(n)")
  }
  for n in ["Google Drive.dmg", "Google Chrome Canary.dmg", "chrome.dmg", "Google Chrome.txt", "GoogleChromeHelper.zip"] {
    #expect(!LeftoverFinder.isInstaller(n, of: m), "\(n)")
  }
}

@Test func audioPluginsCoverClapAndProToolsFolders() throws {
  let s = try Sandbox()
  let sys = s.root.appending(path: "SystemLibrary")
  try s.file("Library/Audio/Plug-Ins/CLAP/Synth.clap/Contents/x", bytes: 100)
  try s.file("Library/Audio/Plug-Ins/Components/Echo.component/Contents/x", bytes: 100)
  try s.file("Application Support/Avid/Audio/Plug-Ins/Verb.aaxplugin/x", bytes: 100, under: sys)
  try s.file("Application Support/Digidesign/Plug-Ins/Old.dpm/x", bytes: 100, under: sys)
  let found = AudioPlugins.find(library: s.home.appending(path: "Library"), systemLibrary: sys)
  #expect(found.map(\.kind) == ["Components", "RTAS", "CLAP", "AAX"])
  // Pro Tools folders are system-wide only.
  #expect(AudioPlugins.find(library: s.home.appending(path: "Library"), systemLibrary: nil).count == 2)
}

@Test func macOSUpdatesComeFromSoftwareUpdatesList() throws {
  let plist: [String: Any] = ["RecommendedUpdates": [
    ["Display Name": "macOS Tahoe 26.2", "Display Version": "26.2", "Product Key": "082-12345"],
    ["Identifier": "MSU_UPDATE_X"],
  ]]
  let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
  #expect(SystemUpdates.recommended(data) == [SystemUpdates.Update(name: "macOS Tahoe 26.2", version: "26.2", key: "082-12345")])
  #expect(SystemUpdates.recommended(nil).isEmpty)
}

@Test func storesFindSteamAndToolboxAppsAndTagSetappAndBattleNet() throws {
  let s = try Sandbox()
  let ext = s.root.appending(path: "Games")
  let vdf = "\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"\(ext.path)\"\n\t}\n}\n"
  try s.file("Library/Application Support/Steam/steamapps/libraryfolders.vdf", data: Data(vdf.utf8))
  #expect(AppStores.libraryPaths(vdf: vdf) == [ext.path])
  _ = try s.app("Portal", id: "com.valve.portal", under: s.home.appending(path: "Library/Application Support/Steam/steamapps/common/Portal"))
  _ = try s.app("Hades", id: "com.supergiant.hades", under: ext.appending(path: "steamapps/common/Hades"))
  _ = try s.app("IntelliJ IDEA", id: "com.jetbrains.intellij", under: s.home.appending(path: "Library/Application Support/JetBrains/Toolbox/apps/IDEA-U/ch-0/241"))
  let found = Set(AppStores.extraApps(home: s.home).map { $0.deletingPathExtension().lastPathComponent })
  #expect(found == ["Portal", "Hades", "IntelliJ IDEA"])
  let apps = AppInventory.scan(folders: [], extra: AppStores.extraApps(home: s.home))
  #expect(Set(apps.map(\.store)) == [AppStores.steam, AppStores.toolbox])

  #expect(AppStores.store(of: URL(fileURLWithPath: "/Applications/Setapp/CleanShot X.app"), bundleID: "pl.maketheweb.cleanshotx-setapp") == AppStores.setapp)
  let wow = try s.app("World of Warcraft", id: "com.blizzard.worldofwarcraft", under: s.root.appending(path: "Applications/World of Warcraft/_retail_"))
  try s.file(".build.info", bytes: 10, under: s.root.appending(path: "Applications/World of Warcraft"))
  #expect(AppStores.store(of: wow, bundleID: "com.blizzard.worldofwarcraft") == AppStores.blizzard)
  #expect(AppStores.store(of: URL(fileURLWithPath: "/Applications/Safari.app"), bundleID: "com.apple.Safari") == nil)
}
