import Foundation
import Testing
@testable import SweepCore

private func manifest(_ digests: [String]) -> Data {
  let layers = digests.map { ["mediaType": "x", "digest": "sha256:\($0)"] }
  return try! JSONSerialization.data(withJSONObject: ["config": ["mediaType": "c", "digest": "sha256:cfg"], "layers": layers])
}

@Test func aiClutterFindsNewToolPathsAndDropsStatsig() throws {
  let s = try Sandbox()
  let tmp = s.root.appending(path: "tmp")
  for p in [".codex/tmp/a", ".codex/cache/codex_apps_tools/a", "Library/Application Support/Codex/DawnCache/a",
            "Library/Application Support/Cursor/Service Worker/CacheStorage/a", ".gemini/antigravity-browser-profile/Default/Cache/a",
            ".gemini/antigravity-browser-profile/component_crx_cache/a", ".cache/chrome-devtools-mcp/chrome-profile/Default/GrShaderCache/a",
            ".cache/opencode/a", ".local/share/opencode/log/a", ".claude/telemetry/a", ".claude/stats-cache.json", ".claude/statsig/a",
            ".local/share/cursor-agent/x.log", ".local/share/cursor-agent/keep.txt"] {
    try s.file(p, bytes: 3000)
  }
  try s.file("codex-browser-use-1/a", bytes: 3000, under: tmp)
  try s.file("opencode-x/a", bytes: 3000, under: tmp)
  try s.file("other/a", bytes: 3000, under: tmp)
  let scanner = AIClutterScanner(locations: s.locations, claudeTempRoot: tmp.appending(path: "claude-501"), liveSessionIDs: [])
  let junk = try #require(scanner.scan().first { $0.title == AIClutterScanner.junkGroup })
  let rel = Set(junk.items.map { $0.url.path.components(separatedBy: s.root.lastPathComponent + "/").last! })
  for p in ["home/.codex/tmp", "home/.codex/cache/codex_apps_tools", "home/Library/Application Support/Codex/DawnCache",
            "home/Library/Application Support/Cursor/Service Worker/CacheStorage", "home/.gemini/antigravity-browser-profile/Default/Cache",
            "home/.gemini/antigravity-browser-profile/component_crx_cache", "home/.cache/chrome-devtools-mcp/chrome-profile/Default/GrShaderCache",
            "home/.cache/opencode", "home/.local/share/opencode/log", "home/.claude/telemetry", "home/.claude/stats-cache.json",
            "home/.local/share/cursor-agent/x.log", "tmp/codex-browser-use-1", "tmp/opencode-x"] {
    #expect(rel.contains(p), "\(p) missing")
  }
  #expect(!rel.contains { $0.contains("statsig") || $0.hasSuffix("keep.txt") || $0 == "tmp/other" })
}

@Test func staleClaudeVersionsExcludeTheActiveOne() throws {
  let s = try Sandbox()
  try s.file(".local/share/claude/versions/2.1.300", bytes: 5000)
  let active = try s.file(".local/share/claude/versions/2.1.305", bytes: 5000)
  try FileManager.default.createDirectory(at: s.home.appending(path: ".local/bin"), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: s.home.appending(path: ".local/bin/claude"), withDestinationURL: active)
  let scanner = AIClutterScanner(locations: s.locations, claudeTempRoot: .some(nil), liveSessionIDs: [])
  let groups = scanner.scan()
  let stale = groups.flatMap(\.items).filter { $0.category == "Stale Versions" }
  #expect(stale.map(\.name) == ["2.1.300"])
  #expect(!AIClutterScanner.preselect(groups).contains { $0.lastPathComponent == "2.1.300" })
}

@Test func ollamaModelsAreRowsWithOnlyTheirOwnBlobs() throws {
  let s = try Sandbox()
  let m = ".ollama/models/manifests/registry.ollama.ai/library"
  try s.file("\(m)/llama3/latest", data: manifest(["shared", "ownA"]))
  try s.file("\(m)/phi/3b", data: manifest(["shared", "ownB"]))
  for b in ["shared", "ownA", "ownB", "cfg"] { try s.file(".ollama/models/blobs/sha256-\(b)", bytes: 10_000) }
  let scanner = AIClutterScanner(locations: s.locations, claudeTempRoot: .some(nil), liveSessionIDs: [])
  let groups = scanner.scan()
  let models = try #require(groups.first { $0.title == AIClutterScanner.modelsGroup }).items
  #expect(Set(models.map { LocalModels.title($0.url) }) == ["llama3:latest", "phi:3b"])
  // cfg is used by both manifests too, so each model owns one blob.
  #expect(models.allSatisfy { $0.size >= 10_000 && $0.size < 20_000 })
  #expect(AIClutterScanner.preselect(groups).isEmpty)
  // Removing only llama3 takes its own blob, not the shared ones.
  let urls = LocalModels.removalURLs([models.first { LocalModels.title($0.url) == "llama3:latest" }!.url]).map(\.lastPathComponent)
  #expect(Set(urls) == ["latest", "sha256-ownA"])
  // Removing both frees everything.
  let both = LocalModels.removalURLs(models.map(\.url)).map(\.lastPathComponent)
  #expect(Set(both) == ["latest", "3b", "sha256-ownA", "sha256-ownB", "sha256-shared", "sha256-cfg"])
}

@Test func lmStudioModelsAreFoldersPerModel() throws {
  let s = try Sandbox()
  try s.file(".lmstudio/models/acme/big-7b/w.gguf", bytes: 9000)
  try s.file(".lmstudio/models/acme/small/w.gguf", bytes: 4000)
  try s.file(".lmstudio/models/.internal/x", bytes: 4000)
  let items = LocalModels.scan(home: s.home)
  #expect(Set(items.map { LocalModels.title($0.url) }) == ["acme/big-7b", "acme/small"])
}

@Test func updaterSkipsAppsAndAppcastItemsTheMacCannotRun() throws {
  let s = try Sandbox()
  let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0)
  #expect(UpdaterRules.exceeds("26.0", os: os) && UpdaterRules.exceeds("15.3", os: os))
  #expect(!UpdaterRules.exceeds("15.2", os: os) && !UpdaterRules.exceeds("14", os: os))
  let app = try s.app("Future", id: "com.example.future")
  var info = try #require(NSMutableDictionary(contentsOf: app.appending(path: "Contents/Info.plist")))
  info["LSMinimumSystemVersion"] = "26.0"
  try (info as NSDictionary).write(to: app.appending(path: "Contents/Info.plist"))
  let rec = try #require(AppInventory.scan(folders: [s.root.appending(path: "Applications")]).first)
  #expect(UpdaterRules.skips(rec, os: os))
  let apple = AppRecord(url: URL(fileURLWithPath: "/System/Applications/Mail.app"), name: "Mail", bundleID: "com.apple.mail", version: "1", size: 1, lastUsed: nil)
  #expect(UpdaterRules.skips(apple, os: os))
  let xml = """
  <rss xmlns:sparkle="x"><channel>
  <item><sparkle:version>5</sparkle:version><sparkle:shortVersionString>5.0</sparkle:shortVersionString><sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion></item>
  <item><sparkle:version>4</sparkle:version><sparkle:shortVersionString>4.5-beta</sparkle:shortVersionString><sparkle:channel>beta</sparkle:channel></item>
  <item><sparkle:version>3</sparkle:version><sparkle:shortVersionString>3.9</sparkle:shortVersionString><sparkle:informationalUpdate/></item>
  <item><sparkle:version>2</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString><sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion></item>
  </channel></rss>
  """
  #expect(AppcastParser.latest(Data(xml.utf8), os: os)?.version == "2.0")
}

@Test func updaterIgnoreListLivesInUserDefaults() throws {
  let d = try #require(UserDefaults(suiteName: "sweep-test-\(UUID().uuidString)"))
  UpdaterRules.ignore("com.a", d); UpdaterRules.ignore("com.b", d)
  #expect(UpdaterRules.ignoredIDs(d) == ["com.a", "com.b"])
  UpdaterRules.unignore("com.a", d)
  #expect(UpdaterRules.ignoredIDs(d) == ["com.b"])
}

@Test func appcastGivesDateSizeAndNotesInTheUsersLanguage() {
  let xml = """
  <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><description>Feed</description><item>
    <sparkle:shortVersionString>10.15.1</sparkle:shortVersionString>
    <description><![CDATA[<html><head><title>Mac app changelog</title></head><body><h1>v. 10.15.1</h1><ul><li>Fixes &amp; more.</li></ul></body></html>]]></description>
    <description xml:lang="pl"><![CDATA[<h1>v. 10.15.1</h1><p>Poprawki.</p>]]></description>
    <pubDate>Mon, 09 Nov 2026 16:32:28 +0200</pubDate>
    <enclosure url="https://example.com/a.zip" length="297986611"/>
  </item></channel></rss>
  """
  let e = AppcastParser.latest(Data(xml.utf8))
  #expect(e?.version == "10.15.1" && e?.size == 297_986_611)
  #expect(e?.date == AppcastParser.rfc822.date(from: "Mon, 09 Nov 2026 16:32:28 +0200"))
  #expect(e?.notes == "Mac app changelog\n\nv. 10.15.1\n\n\u{2014} Fixes & more.")
}
