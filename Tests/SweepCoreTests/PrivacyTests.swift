import Foundation
import Testing
@testable import SweepCore

// MARK: Helpers

private func db(_ url: URL, _ sql: String) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
  p.arguments = [url.path, sql]
  try p.run(); p.waitUntilExit()
  #expect(p.terminationStatus == 0)
}

/// A Chrome profile with 3 visits, 2 searches, 1 download and cookies for two sites (one expired).
private func chrome(_ s: Sandbox, signedIn: Bool = false) throws -> URL {
  let base = s.home.appending(path: "Library/Application Support/Google/Chrome")
  let state: [String: Any] = ["profile": ["last_used": "Profile 1", "info_cache": ["Profile 1": ["user_name": signedIn ? "me@example.com" : ""]]]]
  try s.file("Local State", under: base, data: try JSONSerialization.data(withJSONObject: state))
  let p = base.appending(path: "Profile 1")
  try db(p.appending(path: "History"), """
    CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT); CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER);
    CREATE TABLE keyword_search_terms(term TEXT); CREATE TABLE downloads(id INTEGER PRIMARY KEY);
    INSERT INTO urls(url) VALUES ('a'); INSERT INTO visits(url) VALUES (1),(1),(1);
    INSERT INTO keyword_search_terms VALUES ('x'),('y'); INSERT INTO downloads(id) VALUES (1);
    """)
  let future = Int64((Date().timeIntervalSince1970 + 11_644_473_600 + 86400) * 1_000_000)
  try db(p.appending(path: "Cookies"), """
    CREATE TABLE cookies(host_key TEXT, name TEXT, has_expires INTEGER, expires_utc INTEGER);
    INSERT INTO cookies VALUES ('.a.com','1',1,\(future)),('.a.com','2',0,0),('b.com','3',1,1);
    """)
  try s.file("Sessions/Session_1", under: p)
  try s.file("Sessions/Tabs_1", under: p)
  // An older profile with more history must not be counted: the browser opens the last used one.
  try db(base.appending(path: "Default/History"), "CREATE TABLE visits(id INTEGER); INSERT INTO visits VALUES (1),(2),(3),(4),(5);")
  return p
}

private func records(_ r: PrivacyData.Report?, _ c: PrivacyCategory) -> Int {
  r?.groups.first { $0.title == c.title }?.records ?? -1
}

/// One Safari cookie record: 56-byte header, then host, name, path, value.
private func cookie(_ host: String, expires: Date) -> Data {
  let strings = [host, "n", "/", "v"].map { Data($0.utf8) + Data([0]) }
  var offsets: [Int] = []
  var o = 56
  for s in strings { offsets.append(o); o += s.count }
  func le(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
  var d = le(o) + le(0) + le(0) + le(0)
  for off in offsets { d += le(off) }
  d += Data(count: 8)
  d += withUnsafeBytes(of: expires.timeIntervalSinceReferenceDate) { Data($0) }
  d += withUnsafeBytes(of: Date().timeIntervalSinceReferenceDate) { Data($0) }
  for s in strings { d += s }
  return d
}

// MARK: Tests

@Test func privacyRefRoundTripsKeysWithSpacesAndSlashes() {
  for key in [nil, ".bing.com", "Café Wi-Fi", "a/b network"] as [String?] {
    let r = PrivacyRef(.wifi, .openNetworks, key)
    #expect(PrivacyRef(url: r.url) == r)
  }
  #expect(PrivacyRef(url: URL(fileURLWithPath: "/tmp/x")) == nil)
}

@Test func chromeCountsRecordsOfTheLastUsedProfile() throws {
  let s = try Sandbox()
  _ = try chrome(s)
  let r = PrivacyData(locations: s.locations).scan(.chrome)
  #expect(records(r, .history) == 3)
  #expect(records(r, .searches) == 2)
  #expect(records(r, .downloads) == 1)
  #expect(records(r, .tabs) == 1)
  // Every stored cookie counts, expired and session ones too.
  let cookies = r?.groups.first { $0.title == "Cookies" }
  #expect(cookies?.items.map(\.note) == [".a.com", "b.com"])
  #expect(cookies?.records == 3)
  #expect(r?.groups.flatMap(\.items).allSatisfy { $0.locked == nil || $0.count == 0 } == true)
}

@Test func signedInChromeLocksEverythingButCookies() throws {
  let s = try Sandbox()
  _ = try chrome(s, signedIn: true)
  let r = try #require(PrivacyData(locations: s.locations).scan(.chrome))
  for g in r.groups {
    #expect((g.items.first?.locked == nil) == (g.title == "Cookies"), "\(g.title)")
  }
  let out = PrivacyCleaner(locations: s.locations).remove([PrivacyRef(.chrome, .history)])
  #expect(out.removed == 0 && !out.errors.isEmpty)
  #expect(records(PrivacyData(locations: s.locations).scan(.chrome), .history) == 3)
}

@Test func removingChromeCookiesBacksUpAndUndoRestores() throws {
  let s = try Sandbox()
  _ = try chrome(s)
  let c = PrivacyCleaner(locations: s.locations)
  let out = c.remove([PrivacyRef(.chrome, .cookies, ".a.com"), PrivacyRef(.chrome, .history), PrivacyRef(.chrome, .tabs)])
  #expect(out.errors.isEmpty)
  #expect(!out.backups.isEmpty && out.backups.allSatisfy { $0.copy.path.contains("/.Trash/") })
  var r = PrivacyData(locations: s.locations).scan(.chrome)
  #expect(r?.groups.first { $0.title == "Cookies" }?.items.map(\.note) == ["b.com"], "only the chosen host goes")
  #expect(records(r, .history) == 0)
  #expect(records(r, .tabs) == 0)
  #expect(records(r, .searches) == 2, "searches are their own category")
  PrivacyCleaner.restore(out.backups)
  Trasher(home: s.home).restore(out.moved)
  r = PrivacyData(locations: s.locations).scan(.chrome)
  #expect(r?.groups.first { $0.title == "Cookies" }?.records == 3)
  #expect(records(r, .history) == 3)
  #expect(records(r, .tabs) == 1)
}

@Test func safariCookieFileRoundTripsAndDropsSites() throws {
  let live = Date().addingTimeInterval(86400), old = Date().addingTimeInterval(-86400)
  let jar = BinaryCookies(cookies: [], tail: Data("tail".utf8))
  var raw = jar
  raw.cookies = [cookie("a.com", expires: live), cookie(".b.com", expires: live), cookie(".b.com", expires: old)].map {
    BinaryCookies.Cookie(host: "", expires: Date(), raw: $0)
  }
  let parsed = try #require(BinaryCookies.parse(raw.encoded()))
  #expect(parsed.cookies.map(\.host) == ["a.com", ".b.com", ".b.com"])
  #expect(parsed.counts() == ["a.com": 1, ".b.com": 2])
  #expect(parsed.tail == Data("tail".utf8))
  let without = try #require(BinaryCookies.parse(parsed.removing(hosts: [".b.com"]).encoded()))
  #expect(without.cookies.map(\.host) == ["a.com"])
  let empty = try #require(BinaryCookies.parse(parsed.removing(hosts: ["a.com", ".b.com"]).encoded()))
  #expect(empty.cookies.isEmpty)
}

@Test func safariCountsVisitsCookiesAndDownloads() throws {
  let s = try Sandbox()
  let safari = s.home.appending(path: "Library/Safari")
  try db(safari.appending(path: "History.db"), """
    CREATE TABLE history_items(id INTEGER PRIMARY KEY); CREATE TABLE history_visits(id INTEGER PRIMARY KEY, redirect_source INTEGER);
    INSERT INTO history_items VALUES (1); INSERT INTO history_visits(redirect_source) VALUES (NULL),(NULL),(1);
    """)
  let dl: [String: Any] = ["DownloadHistory": [["DownloadEntryPath": "/x"]]]
  try s.file("Downloads.plist", under: safari, data: try PropertyListSerialization.data(fromPropertyList: dl, format: .binary, options: 0))
  let jar = BinaryCookies(cookies: [cookie("a.com", expires: Date().addingTimeInterval(999))].map { BinaryCookies.Cookie(host: "", expires: Date(), raw: $0) }, tail: Data())
  try s.file("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", data: jar.encoded())
  let r = PrivacyData(locations: s.locations).scan(.safari)
  #expect(records(r, .history) == 2)
  #expect(records(r, .downloads) == 1)
  #expect(r?.groups.first { $0.title == "Cookies" }?.records == 1)
  let out = PrivacyCleaner(locations: s.locations).remove([PrivacyRef(.safari, .cookies, "a.com"), PrivacyRef(.safari, .downloads), PrivacyRef(.safari, .history)])
  #expect(out.errors.isEmpty)
  let after = PrivacyData(locations: s.locations).scan(.safari)
  #expect(after?.records == 0)
  PrivacyCleaner.restore(out.backups)
  #expect(PrivacyData(locations: s.locations).scan(.safari)?.records == 4)
}

@Test func recentItemsListsReadAndRemoveSingleEntries() throws {
  let s = try Sandbox()
  let items: [NSDictionary] = [["Name": "Notes", "uuid": "A"], ["Name": "Maps", "uuid": "B"]]
  let root: NSDictionary = ["items": items, "properties": NSDictionary()]
  let data = try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: false)
  let file = try s.file("Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.RecentApplications.sfl4", data: data)
  let r = PrivacyData(locations: s.locations).scan(.recents)
  #expect(r?.groups.first { $0.title == "Recent Applications" }?.items.map(\.note) == ["Notes", "Maps"])
  #expect(records(r, .recentDocs) == 0)
  let out = PrivacyCleaner(locations: s.locations).remove([PrivacyRef(.recents, .recentApps, "A")])
  #expect(out.removed == 1)
  #expect(RecentList.entries(file).map(\.name) == ["Maps"])
}

@Test func wifiSplitsOpenAndSecureNetworksAndRemovalNeedsAdmin() throws {
  let s = try Sandbox()
  let data = PrivacyData(locations: s.locations, wifi: { [("Cafe", true), ("Home", false), ("Office", false)] })
  let r = data.scan(.wifi)
  #expect(records(r, .openNetworks) == 1)
  #expect(records(r, .secureNetworks) == 2)
  let out = PrivacyCleaner(locations: s.locations).remove([PrivacyRef(.wifi, .openNetworks, "Cafe's")])
  #expect(out.adminCommands.count == 1 && out.adminCommands[0].hasSuffix("'Cafe'\\''s'"))
  #expect(PrivacyData(locations: s.locations).scan(.wifi) == nil, "tests never read the real Wi-Fi list")
}

@Test func permissionsMergeBothDatabasesAndSkipRemovedApps() throws {
  let s = try Sandbox()
  let user = s.home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db")
  let sysLib = s.root.appending(path: "Library")
  let system = sysLib.appending(path: "Application Support/com.apple.TCC/TCC.db")
  try db(user, """
    CREATE TABLE access(service TEXT, client TEXT, auth_value INTEGER);
    INSERT INTO access VALUES ('kTCCServiceCamera','app.a',2),('kTCCServiceMicrophone','app.a',2),('kTCCServiceMicrophone','app.b',2),
      ('kTCCServiceMicrophone','app.gone',2),('kTCCServiceCamera','app.denied',0),('kTCCServiceUbiquity','app.a',2),('kTCCServiceCamera','me',2);
    """)
  try db(system, """
    CREATE TABLE access(service TEXT, client TEXT, auth_value INTEGER);
    INSERT INTO access VALUES ('kTCCServiceAccessibility','/usr/local/bin/tool',2),('kTCCServiceScreenCapture','app.b',2);
    """)
  var loc = s.locations
  loc.systemLibrary = sysLib
  let names = ["app.a": "Alpha", "app.b": "Beta", "app.denied": "Denied", "/usr/local/bin/tool": "tool", "me": "Sweep"]
  let groups = try #require(PermissionScanner(locations: loc, me: "me", resolve: { names[$0] }).scan())
  #expect(groups.map(\.title) == ["Accessibility", "Camera", "Microphone", "Screen Recording"])
  // Programs granted by path are listed while they exist, locked (tccutil resets bundle ids only).
  #expect(PermissionScanner.installedName("/usr/bin/git") == "git")
  #expect(PermissionScanner.installedName("/no/such/tool") == nil)
  #expect(groups.first { $0.title == "Microphone" }?.items.map(\.note) == ["Alpha", "Beta"])
  #expect(PermissionScanner.micAndCameraApps(groups) == 2)
  let tool = try #require(groups.first?.items.first)
  #expect(tool.url.host() == "Accessibility" && tool.url.lastPathComponent == "/usr/local/bin/tool")
  #expect(tool.locked == PermissionScanner.lockedReason)
  #expect(groups.first { $0.title == "Microphone" }?.items.allSatisfy { $0.locked == nil } == true)
  // System extensions come from db.plist, named after their bundle or the app that installed them.
  let dbFile = s.root.appending(path: "db.plist")
  let ext: [String: Any] = ["extensions": [["identifier": "com.example.filter", "container": ["bundlePath": "/Applications/Example VPN.app"]]]]
  try PropertyListSerialization.data(fromPropertyList: ext, format: .xml, options: 0).write(to: dbFile)
  let exts = PermissionScanner.systemExtensions(db: dbFile)
  #expect(exts == ["com.example.filter": "Example VPN (system extension)"])
  #expect(PermissionScanner.isLocked("com.example.filter", extensions: exts) && !PermissionScanner.isLocked("app.a", extensions: exts))
  let empty = try Sandbox()
  #expect(PermissionScanner(locations: empty.locations, me: nil, resolve: { $0 }).scan() == nil)
}

@Test func recordCountsAreShortened() {
  #expect([950, 4321, 26_991, 27_769, 213_400, 1_250_000].map(RecordFormat.short) == ["950", "4.3K", "26K", "27K", "213.4K", "1.2M"])
}

@Test func undoAfterTwoCleansOfOneFileRestoresTheOriginal() throws {
  let s = try Sandbox()
  _ = try chrome(s)
  let c = PrivacyCleaner(locations: s.locations)
  let a = c.remove([PrivacyRef(.chrome, .history)])
  let b = c.remove([PrivacyRef(.chrome, .searches)])
  #expect(a.errors.isEmpty && b.errors.isEmpty)
  #expect(records(PrivacyData(locations: s.locations).scan(.chrome), .searches) == 0)
  PrivacyCleaner.restore(a.backups + b.backups)
  let r = PrivacyData(locations: s.locations).scan(.chrome)
  #expect(records(r, .history) == 3 && records(r, .searches) == 2)
}

@Test func appStoreLookupReadsVersionDateSizeAndNotes() throws {
  let json = #"{"resultCount":1,"results":[{"trackName":"WhatsApp Messenger","version":"26.43.75","currentVersionReleaseDate":"2026-11-02T16:48:57Z","fileSizeBytes":"416272384","releaseNotes":"Fixes."}]}"#
  let r = try #require(AppStoreLookup.parse(Data(json.utf8)))
  #expect(r.version == "26.43.75" && r.size == 416_272_384 && r.notes == "Fixes." && r.date != nil)
  #expect(AppStoreLookup.parse(Data(#"{"resultCount":0,"results":[]}"#.utf8)) == nil)
  #expect(AppStoreLookup.url(bundleID: "a.b", country: "CA")?.absoluteString.contains("country=ca") == true)
}
