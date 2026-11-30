import Foundation
import Testing
@testable import SweepCore

@Test func extensionIDComesFromTheManifestKey() throws {
  // Computed with: base64 -d key | shasum -a 256 | cut -c1-32 | tr 0-9a-f a-p
  #expect(BrowserBridge.extensionID == "nlngikehomhhkohombjoblpbmlnifhil")
  #expect(BrowserBridge.allowedOrigin == "chrome-extension://nlngikehomhhkohombjoblpbmlnifhil/")
  // The shipped extension carries the same key, so its ID matches the host manifest.
  let manifestURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources/BrowserExtension/manifest.json")
  let m = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
  #expect(m["key"] as? String == BrowserBridge.extensionKey)
  #expect((m["permissions"] as? [String])?.contains("nativeMessaging") == true)
}

@Test func framesRoundTripAndWaitForWholeFrames() {
  let a = Data(#"{"type":"hello"}"#.utf8), b = Data(#"{"type":"snapshot","takenAt":1,"tabs":[]}"#.utf8)
  var stream = BrowserBridge.frame(a) + BrowserBridge.frame(b)
  var buffer = stream.prefix(6)
  #expect(BrowserBridge.unframe(&buffer)?.isEmpty == true)
  #expect(buffer.count == 6)
  #expect(BrowserBridge.unframe(&stream) == [a, b])
  #expect(stream.isEmpty)
  #expect(BrowserBridge.messageType(b) == "snapshot")
  var huge = Data([0xFF, 0xFF, 0xFF, 0x7F])
  #expect(BrowserBridge.unframe(&huge, limit: 1024) == nil)
}

@Test func snapshotBecomesTabsWithTimesAndPausedState() throws {
  let json = #"""
  {"type":"snapshot","takenAt":1700000000000,"tabs":[
    {"id":7,"windowId":30,"index":0,"title":"A","url":"https://a.com/","active":true,"pinned":false,"discarded":false,
     "audible":false,"incognito":false,"lastAccessed":1700000000000,"openedAt":1699990000000},
    {"id":8,"windowId":31,"title":"B","url":"https://b.com/","discarded":true,"openedAt":null}]}
  """#
  let s = try JSONDecoder().decode(BrowserBridge.Snapshot.self, from: Data(json.utf8))
  let tabs = BrowserBridge.tabs(from: s, browser: .brave)
  #expect(tabs.count == 2)
  #expect(tabs[0].active && tabs[0].windowIndex == 1 && tabs[0].openedAt == Date(timeIntervalSince1970: 1_699_990_000))
  #expect(tabs[1].paused && tabs[1].windowIndex == 2 && tabs[1].openedAt == nil && tabs[1].browser == .brave)
  let cmd = try JSONEncoder().encode(BrowserBridge.Command("discard", tabIds: [8]))
  #expect(try JSONDecoder().decode(BrowserBridge.Command.self, from: cmd) == BrowserBridge.Command("discard", tabIds: [8]))
}

@Test func hostManifestIsWrittenOnlyForInstalledBrowsers() throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-bridge-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: home) }
  let support = home.appendingPathComponent("Library/Application Support")
  try FileManager.default.createDirectory(at: support.appendingPathComponent("Google/Chrome"), withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: support.appendingPathComponent("Arc/User Data"), withIntermediateDirectories: true)
  #expect(BrowserHostManifest.isInstalled(home: home) == false)
  #expect(try BrowserHostManifest.install(hostPath: "/Apps/Sweep.app/Contents/Helpers/sweep-browser-host", home: home) == [.chrome, .arc])
  #expect(try BrowserHostManifest.install(hostPath: "/Apps/Sweep.app/Contents/Helpers/sweep-browser-host", home: home).isEmpty)  // unchanged
  let url = BrowserHostManifest.manifestURL(.chrome, home: home)
  #expect(url.path.hasSuffix("Google/Chrome/NativeMessagingHosts/local.sweep.browser.json"))
  let m = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  #expect(m["name"] as? String == "local.sweep.browser" && m["type"] as? String == "stdio")
  #expect(m["allowed_origins"] as? [String] == [BrowserBridge.allowedOrigin])
  #expect(!FileManager.default.fileExists(atPath: BrowserHostManifest.manifestURL(.edge, home: home).path))
  #expect(BrowserHostManifest.isInstalled(home: home))
  BrowserHostManifest.remove(home: home)
  #expect(BrowserHostManifest.isInstalled(home: home) == false)
}

@Test func hostFindsTheBrowserFromItsParentProgram() {
  let ids = ["/Applications/Google Chrome.app": "com.google.Chrome",
             "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app": "com.google.Chrome.helper"]
  let lookup: (URL) -> String? = { ids[$0.path] }
  #expect(BrowserBridge.browser(forExecutablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", bundleID: lookup) == .chrome)
  #expect(BrowserBridge.browser(forExecutablePath: "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/H", bundleID: lookup) == .chrome)
  #expect(BrowserBridge.browser(forExecutablePath: "/usr/bin/true", bundleID: lookup) == nil)
}

@Test func browserCarePopUpGetsChromeUsageFromTheHost() throws {
  #expect(BrowserBridge.bundlePath(forExecutablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome") == "/Applications/Google Chrome.app")
  #expect(BrowserBridge.bundlePath(forExecutablePath: "/usr/bin/true") == nil)
  let data = BrowserBridge.usageReply(BrowserUsage(memoryBytes: 2_000_000_000, cpuPercent: 123.456, processCount: 9), ramBytes: 16_000_000_000, cores: 8)
  let m = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(m["type"] as? String == "usage")
  #expect(m["cpuPercent"] as? Double == 123.5)
  #expect((m["memoryBytes"] as? NSNumber)?.int64Value == 2_000_000_000)
  #expect(m["ramBytes"] as? Int == 16_000_000_000 && m["cores"] as? Int == 8)
}

@Test func browserCareExtensionShipsItsToolbarPopUp() throws {
  let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources/BrowserExtension")
  let m = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any])
  let action = try #require(m["action"] as? [String: Any])
  let popup = try #require(action["default_popup"] as? String)
  for f in [popup, "popup.js", "popup.css", "lib.js", "content.js", "suspended.html", "suspended.js", "suspended.css", "icons/16.png", "icons/128.png"] {
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(f).path), "\(f)")
  }
  // Pages and tab titles are shown with DOM calls only: never through innerHTML.
  for f in ["popup.js", "suspended.js", "lib.js", "content.js", "background.js"] {
    let js = try String(contentsOf: folder.appendingPathComponent(f), encoding: .utf8)
    #expect(!js.contains("innerHTML"), "\(f)")
  }
  // Per-tab figures come from the page counter; Chrome's machine figures from system.cpu and system.memory.
  let perms = try #require(m["permissions"] as? [String])
  for p in ["tabs", "nativeMessaging", "scripting", "system.cpu", "system.memory", "favicon", "sessions"] { #expect(perms.contains(p), "\(p)") }
  let scripts = try #require(m["content_scripts"] as? [[String: Any]])
  #expect((scripts.first?["js"] as? [String]) == ["content.js"])
  // The counter sends nothing over the network.
  let counter = try String(contentsOf: folder.appendingPathComponent("content.js"), encoding: .utf8)
  for net in ["fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket"] { #expect(!counter.contains(net), "\(net)") }
}
