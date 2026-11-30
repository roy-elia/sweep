import Foundation
import Testing
@testable import SweepCore

private func sqlite(_ url: URL, _ sql: String) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
  p.arguments = [url.path, sql]
  try p.run(); p.waitUntilExit()
  #expect(p.terminationStatus == 0)
}

private func count(_ r: PrivacyData.Report?, _ c: PrivacyCategory) -> Int {
  r?.groups.first { $0.title == c.title }?.records ?? -1
}

/// A Firefox install with two profiles: the install's default has real data, the other must be ignored.
private func firefox(_ s: Sandbox, ini: String? = nil) throws -> URL {
  let root = s.home.appending(path: "Library/Application Support/Firefox")
  try s.file("profiles.ini", under: root, data: Data((ini ?? """
    [Profile1]
    Name=old
    IsRelative=1
    Path=Profiles/old.default
    Default=1

    [Profile0]
    Name=main
    IsRelative=1
    Path=Profiles/abc.default-release

    [Install4F96D1932A9F858E]
    Default=Profiles/abc.default-release
    Locked=1
    """).utf8))
  let p = root.appending(path: "Profiles/abc.default-release")
  let future = Int(Date().timeIntervalSince1970) + 86400
  try sqlite(p.appending(path: "places.sqlite"), """
    CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url TEXT);
    CREATE TABLE moz_historyvisits(id INTEGER PRIMARY KEY, place_id INTEGER, visit_type INTEGER);
    CREATE TABLE moz_bookmarks(id INTEGER PRIMARY KEY, fk INTEGER);
    CREATE TABLE moz_anno_attributes(id INTEGER PRIMARY KEY, name TEXT);
    CREATE TABLE moz_annos(id INTEGER PRIMARY KEY, place_id INTEGER, anno_attribute_id INTEGER);
    INSERT INTO moz_places VALUES (1,'a'),(2,'b'),(3,'file'),(4,'old file');
    INSERT INTO moz_bookmarks(fk) VALUES (2);
    INSERT INTO moz_historyvisits(place_id,visit_type) VALUES (1,1),(1,2),(2,1),(3,7);
    INSERT INTO moz_anno_attributes VALUES (1,'downloads/destinationFileURI'),(2,'bookmarkProperties/description');
    INSERT INTO moz_annos(place_id,anno_attribute_id) VALUES (3,1),(4,1),(1,2);
    """)
  try sqlite(p.appending(path: "cookies.sqlite"), """
    CREATE TABLE moz_cookies(id INTEGER PRIMARY KEY, host TEXT, expiry INTEGER);
    INSERT INTO moz_cookies(host,expiry) VALUES ('.a.com',\(future)),('.a.com',\(future)),('b.com',1),('c.com',\(future * 1000));
    """)
  try sqlite(p.appending(path: "formhistory.sqlite"), "CREATE TABLE moz_formhistory(id INTEGER PRIMARY KEY, value TEXT); INSERT INTO moz_formhistory(value) VALUES ('x'),('y');")
  try s.file("logins.json", under: p, data: Data(#"{"nextId":3,"logins":[{"id":1},{"id":2}]}"#.utf8))
  try s.file("sessionstore.jsonlz4", under: p)
  try s.file("sessionstore-backups/recovery.jsonlz4", under: p)
  try s.file("sessionstore-backups/previous.jsonlz4", under: p)
  // The other profile has more history; it must not be counted.
  try sqlite(root.appending(path: "Profiles/old.default/places.sqlite"),
             "CREATE TABLE moz_historyvisits(id INTEGER, visit_type INTEGER); INSERT INTO moz_historyvisits VALUES (1,1),(2,1),(3,1),(4,1);")
  return p
}

@Test func firefoxCountsTheInstallDefaultProfile() throws {
  let s = try Sandbox()
  _ = try firefox(s)
  let r = PrivacyData(locations: s.locations).scan(.firefox)
  #expect(count(r, .history) == 3, "visit types below 7 only")
  #expect(count(r, .downloads) == 2, "one download visit plus one annotated place without a visit")
  #expect(count(r, .autofill) == 2)
  #expect(count(r, .passwords) == 2)
  #expect(count(r, .tabs) == 3)
  let cookies = r?.groups.first { $0.title == "Cookies" }
  #expect(cookies?.items.map(\.note) == [".a.com", "b.com", "c.com"], "expired cookies count too")
  #expect(cookies?.records == 4)
  #expect(r?.groups.flatMap(\.items).allSatisfy { $0.locked == nil || $0.count == 0 } == true)
  #expect(PrivacySource.firefox.bundleID == "org.mozilla.firefox")
}

@Test func firefoxFallsBackToTheProfileMarkedDefault() throws {
  let s = try Sandbox()
  let root = s.home.appending(path: "Library/Application Support/Firefox")
  try s.file("profiles.ini", under: root, data: Data("[Profile0]\nIsRelative=1\nPath=Profiles/x.default\nDefault=1\n".utf8))
  #expect(PrivacyData(locations: s.locations).firefoxProfile() == nil, "folder missing")
  try sqlite(root.appending(path: "Profiles/x.default/places.sqlite"), "CREATE TABLE moz_historyvisits(visit_type INTEGER); INSERT INTO moz_historyvisits VALUES (1);")
  #expect(PrivacyData(locations: s.locations).firefoxProfile()?.lastPathComponent == "x.default")
  #expect(count(PrivacyData(locations: s.locations).scan(.firefox), .history) == 1)
  #expect(PrivacyData(locations: try Sandbox().locations).scan(.firefox) == nil)
}

@Test func firefoxRemovalBacksUpAndUndoRestores() throws {
  let s = try Sandbox()
  _ = try firefox(s)
  let out = PrivacyCleaner(locations: s.locations).remove([
    PrivacyRef(.firefox, .history), PrivacyRef(.firefox, .downloads), PrivacyRef(.firefox, .cookies, ".a.com"),
    PrivacyRef(.firefox, .autofill), PrivacyRef(.firefox, .tabs), PrivacyRef(.firefox, .passwords),
  ])
  #expect(out.errors.isEmpty, "\(out.errors)")
  #expect(!out.backups.isEmpty && out.backups.allSatisfy { $0.copy.path.contains("/.Trash/") })
  var r = PrivacyData(locations: s.locations).scan(.firefox)
  #expect(count(r, .history) == 0 && count(r, .downloads) == 0 && count(r, .autofill) == 0)
  #expect(count(r, .tabs) == 0 && count(r, .passwords) == 0)
  #expect(r?.groups.first { $0.title == "Cookies" }?.items.map(\.note) == ["b.com", "c.com"], "only the chosen host goes")
  // Places that nothing refers to are dropped; the bookmarked and the annotated one stay.
  let places = try #require(PrivacyData(locations: s.locations).firefoxProfile()).appending(path: "places.sqlite")
  #expect(SQLite.query(places, "SELECT id FROM moz_places ORDER BY id")?.map { $0[0] } == ["1", "2"])
  PrivacyCleaner.restore(out.backups)
  Trasher(home: s.home).restore(out.moved)
  r = PrivacyData(locations: s.locations).scan(.firefox)
  #expect(count(r, .history) == 3 && count(r, .downloads) == 2 && count(r, .autofill) == 2)
  #expect(count(r, .tabs) == 3 && count(r, .passwords) == 2)
  #expect(r?.groups.first { $0.title == "Cookies" }?.records == 4)
}
