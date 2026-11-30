import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SweepCore

@Test func browserHijackFlagsUnknownSearchAndHijackerStartPages() throws {
  func prefs(_ search: String, home: String = "https://www.apple.com", startup: [String] = []) -> Data {
    try! JSONSerialization.data(withJSONObject: [
      "default_search_provider_data": ["template_url_data": ["url": search]],
      "homepage": home, "session": ["startup_urls": startup],
    ])
  }
  let f = URL(fileURLWithPath: "/tmp/Preferences")
  #expect(BrowserHijack.chromiumFindings(prefs("https://www.google.com/search?q={searchTerms}"), browser: "Chrome", file: f).isEmpty)
  #expect(BrowserHijack.chromiumFindings(prefs("https://duckduckgo.com/?q={searchTerms}"), browser: "Chrome", file: f).isEmpty)
  let bad = BrowserHijack.chromiumFindings(prefs("https://search.searchbaron.com/s?q={searchTerms}", startup: ["https://searchmarquis.com"]), browser: "Chrome", file: f)
  #expect(bad.map(\.reason) == ["Chrome's search engine was changed to search.searchbaron.com", "Chrome opens searchmarquis.com at start"])
  #expect(BrowserHijack.chromiumFindings(Data("not json".utf8), browser: "Chrome", file: f).isEmpty)
}

@Test func networkWatchFlagsOnlyUnsignedProgramsInTemporaryPlaces() {
  let home = URL(fileURLWithPath: "/Users/me")
  let programs: [String: Int32] = [
    "/private/tmp/.x/agent": 1, "/Users/Shared/upd": 2, "/Users/me/Downloads/tool": 3, "/Users/me/Library/.hidden/svc": 4,
    "/Users/me/Projects/app/.build/debug/App": 5, "/Applications/Safari.app/Contents/MacOS/Safari": 6, "/private/var/folders/ab/T/signed": 7,
  ]
  let found = NetworkWatch.check(home: home, programs: programs) { $0.hasSuffix("signed") ? .developer : .adHoc }
  #expect(found.map(\.url.path) == ["/Users/Shared/upd", "/Users/me/Downloads/tool", "/Users/me/Library/.hidden/svc", "/private/tmp/.x/agent"])
  #expect(found.first?.reason == "Unsigned program in a shared folder reached the internet")
}

@Test func startupWatchReportsNewItemsWithTheirConcern() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "sw-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: home) }
  let agents = home.appending(path: "Library/LaunchAgents")
  try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
  let loc = Locations(home: home, applicationFolders: [], systemLaunchFolders: [])
  let known = StartupWatch.current(loc)
  try PropertyListSerialization.data(fromPropertyList: ["Label": "com.bad.updater", "ProgramArguments": ["/private/tmp/upd"]], format: .xml, options: 0)
    .write(to: agents.appending(path: "com.bad.updater.plist"))
  let new = StartupWatch.newItems(loc, known: known) { _ in .developer }
  #expect(new.count == 1)
  #expect(new.first?.concern == "Runs from a temporary or shared folder")
}

@Test func imagePrintsAreCachedByFile() throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: "ih-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  // A 300×300 picture with a gradient, big enough to fingerprint.
  let n = 300
  let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  for y in 0..<n { ctx.setFillColor(red: CGFloat(y) / CGFloat(n), green: 0.3, blue: 0.6, alpha: 1); ctx.fill(CGRect(x: 0, y: y, width: n, height: 1)) }
  let img = ctx.makeImage()!
  let url = dir.appending(path: "a.png")
  let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
  let file = dir.appending(path: "prints.plist")
  let first = ImageHashCache(file: file)
  let p1 = first.print(url)
  first.save()
  #expect(p1 != nil && first.misses == 1)
  let second = ImageHashCache(file: file)
  #expect(second.print(url) == p1 && second.hits == 1 && second.misses == 0)
  // Through the finder: same prints, served from the cache.
  let third = ImageHashCache(file: file)
  let c = SimilarImageFinder(minSize: 0).candidates(roots: [dir], cache: third)
  #expect(c.map(\.hash) == [p1!] && third.hits == 1)
}
