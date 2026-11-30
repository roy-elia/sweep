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

/// An Edge profile with every category filled once and the given Preferences.
private func edge(_ s: Sandbox, prefs: [String: Any]?, localStateUser: String = "me@example.com") throws {
  let base = s.home.appending(path: "Library/Application Support/Microsoft Edge")
  let state: [String: Any] = ["profile": ["last_used": "Default", "info_cache": ["Default": ["user_name": localStateUser]]]]
  try s.file("Local State", under: base, data: try JSONSerialization.data(withJSONObject: state))
  let p = base.appending(path: "Default")
  if let prefs { try s.file("Preferences", under: p, data: try JSONSerialization.data(withJSONObject: prefs)) }
  try sqlite(p.appending(path: "History"), """
    CREATE TABLE visits(id INTEGER); CREATE TABLE downloads(id INTEGER); CREATE TABLE keyword_search_terms(term TEXT);
    INSERT INTO visits VALUES (1); INSERT INTO downloads VALUES (1); INSERT INTO keyword_search_terms VALUES ('x');
    """)
  try sqlite(p.appending(path: "Web Data"), "CREATE TABLE autofill(name TEXT); INSERT INTO autofill VALUES ('n');")
  try sqlite(p.appending(path: "Login Data"), "CREATE TABLE logins(id INTEGER); INSERT INTO logins VALUES (1);")
  try sqlite(p.appending(path: "Cookies"), "CREATE TABLE cookies(host_key TEXT, has_expires INTEGER, expires_utc INTEGER); INSERT INTO cookies VALUES ('a.com',0,0);")
  try s.file("Sessions/Session_1", under: p)
}

private func lockedTitles(_ s: Sandbox) -> Set<String> {
  let r = PrivacyData(locations: s.locations).scan(.edge)
  return Set((r?.groups ?? []).filter { $0.items.contains { $0.locked != nil && $0.count > 0 } }.map(\.title))
}

private let all: Set<String> = ["Autofill Values", "Browsing History", "Downloads History", "Saved Passwords", "Search Queries", "Tabs From Before"]

@Test func signedInWithoutSyncLocksNothing() throws {
  let s = try Sandbox()
  try edge(s, prefs: ["account_info": [["account_id": "1"]], "sync": ["has_setup_completed": false], "google": ["services": ["consented_to_sync": false]]])
  #expect(lockedTitles(s).isEmpty)
}

@Test func syncEverythingLocksEveryCategoryButCookies() throws {
  let s = try Sandbox()
  try edge(s, prefs: ["account_info": [["account_id": "1"]], "sync": ["has_setup_completed": true, "keep_everything_synced": true],
                      "google": ["services": ["consented_to_sync": true]]])
  #expect(lockedTitles(s) == all)
  let out = PrivacyCleaner(locations: s.locations).remove([PrivacyRef(.edge, .history), PrivacyRef(.edge, .cookies, "a.com")])
  #expect(out.errors.count == 1, "history refused, cookies removed")
}

@Test func onlyTheSyncedTypesAreLocked() throws {
  let s = try Sandbox()
  let sync: [String: Any] = ["has_setup_completed": true, "keep_everything_synced": false,
                             "typed_urls": true, "tabs": true, "passwords": false, "autofill": false]
  try edge(s, prefs: ["account_info": [["account_id": "1"]], "sync": sync, "google": ["services": ["consented_to_sync": true]]])
  #expect(lockedTitles(s) == ["Browsing History", "Downloads History", "Tabs From Before"])
}

@Test func newerProfilesUseThePerTypeStatusMap() throws {
  let s = try Sandbox()
  let map: [String: Bool] = ["autofill": true, "history": true, "passwords": false, "sessions": false, "search_engines": true]
  try edge(s, prefs: ["account_info": [["account_id": "1"]], "sync": ["data_type_status_for_sync_to_signin": map],
                      "google": ["services": ["consented_to_sync": true]]])
  #expect(lockedTitles(s) == ["Autofill Values", "Browsing History", "Downloads History", "Search Queries"])
}

@Test func withoutPreferencesASignedInProfileStaysLocked() throws {
  let s = try Sandbox()
  try edge(s, prefs: nil)
  #expect(lockedTitles(s) == all)
  let t = try Sandbox()
  try edge(t, prefs: nil, localStateUser: "")
  #expect(lockedTitles(t).isEmpty)
}
