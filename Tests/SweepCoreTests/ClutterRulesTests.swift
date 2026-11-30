import AppKit
import Foundation
import SQLite3
import Testing
@testable import SweepCore

// MARK: Shared Duplicates & Clutter rules

@Test func clutterRulesSkipDeveloperAndSystemItems() throws {
  let s = try Sandbox()
  let home = s.home
  for p in ["Library/x", "Music/iTunes/x", ".cache", "proj/.git", "proj/node_modules", "proj/build", "LICENSE.txt", "page.html", "data.json",
            "Photos Library.photoslibrary", "p.rep/idata/~00000000.db", "Kit.framework"] {
    #expect(ClutterRules.skips(home.appending(path: p), root: home), "\(p) should be skipped")
  }
  for p in ["Desktop/movie.mov", "Music/song.mp3", "builder/x.zip", "Apps/Clipper.app", "notes.pdf"] {
    #expect(!ClutterRules.skips(home.appending(path: p), root: home), "\(p) should be kept")
  }
}

@Test func clutterWalkKeepsGoingAfterASkippedFile() throws {
  let s = try Sandbox()
  try s.file("site/a.css", bytes: 10)
  try s.file("site/images/clip.mov", bytes: 10)
  var seen: [String] = []
  ClutterRules.walk(root: s.home, keys: [], isCancelled: { false }) { u, _ in seen.append(u.lastPathComponent) }
  #expect(seen == ["clip.mov"])
}

// MARK: Large & Old

@Test func largeOldListsFilesOver50MBRegardlessOfAge() throws {
  let s = try Sandbox()
  let big = try s.file("Desktop/clip.mov", bytes: 600_000)
  let old = try s.file("Documents/old.pdf", bytes: 1000)
  try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-900 * 86400)], ofItemAtPath: old.path)
  try s.file("Documents/notes.html", bytes: 600_000)   // developer file type
  try s.file("proj/build/out.mov", bytes: 600_000)     // build folder
  try s.file("Library/Caches/huge.mov", bytes: 600_000)
  let pkg = try s.file("Archive.bundle/Contents/blob", bytes: 600_000)
  let items = LargeOldFinder(minSize: 500_000).scan(root: s.home)
  #expect(Set(items.map(\.name)) == [big.lastPathComponent, "Archive.bundle"])
  #expect(!items.contains { $0.url.path == pkg.path })
  #expect(items.allSatisfy { $0.note?.hasPrefix("Last opened") == true })
  #expect(LargeOldFinder().minSize == 50 << 20)
}

@Test func largeOldCanStillFilterByLastOpened() throws {
  let s = try Sandbox()
  let old = try s.file("a/old.mov", bytes: 2000)
  try s.file("a/new.mov", bytes: 2000)
  let past = Date().addingTimeInterval(-400 * 86400)
  try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: old.path)
  let t = timeval(tv_sec: Int(past.timeIntervalSince1970), tv_usec: 0)
  var times = [t, t]
  _ = utimes(old.path, &times)
  let items = LargeOldFinder(minSize: 1000, olderThan: Date().addingTimeInterval(-365 * 86400)).scan(root: s.home)
  #expect(items.map(\.name) == ["old.mov"])
}

// MARK: Duplicates

@Test func duplicatesUse100KBMinimumAndSkipIgnoredTypes() throws {
  let s = try Sandbox()
  let big = Data(repeating: 3, count: 150_000)
  try s.file("a/photo.png", data: big)
  try s.file("b/photo copy.png", data: big)
  let small = Data(repeating: 4, count: 50_000)
  try s.file("a/small.png", data: small)
  try s.file("b/small.png", data: small)
  let page = Data(repeating: 5, count: 150_000)
  try s.file("a/index.html", data: page)
  try s.file("b/index.html", data: page)
  try s.file(".cache/photo.png", data: big)
  let groups = DuplicateFinder().scan(roots: [s.home])
  #expect(groups.count == 1)
  #expect(Set(groups[0].map(\.name)) == ["photo.png", "photo copy.png"])
}

@Test func duplicatesCompareAppBundlesAsWholeItems() throws {
  let s = try Sandbox()
  func app(_ dir: String, exe: UInt8) throws {
    try s.file("\(dir)/Clipper.app/Contents/MacOS/Clipper", data: Data(repeating: exe, count: 120_000))
    try s.file("\(dir)/Clipper.app/Contents/Info.plist", data: Data("<plist/>".utf8))
  }
  try app("Applications", exe: 1)
  try app("clipper/dist", exe: 1)
  try app("old", exe: 2)  // same size, different contents
  let groups = DuplicateFinder().scan(roots: [s.home])
  #expect(groups.count == 1)
  #expect(groups[0].count == 2 && groups[0].allSatisfy { $0.name == "Clipper.app" })
  #expect(!groups[0].contains { $0.url.path.contains("/old/") })
  // Hashing is deterministic.
  let f = DuplicateFinder()
  let u = s.home.appending(path: "Applications/Clipper.app")
  #expect(f.packageHash(u) == f.packageHash(u))
}

// MARK: Similar Images

@Test func similarImagesSkipSmallImagesAndExactCopies() throws {
  let s = try Sandbox()
  func png(_ name: String, w: Int, noise: Bool) throws -> URL {
    let ctx = CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: w))
    ctx.setFillColor(CGColor(red: 0.95, green: 0.85, blue: 0.5, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: w / 3))
    ctx.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.1, alpha: 1)); ctx.fillEllipse(in: CGRect(x: w * 6 / 10, y: w * 6 / 10, width: w / 5, height: w / 5))
    if noise {  // fine noise keeps the file over 100 KB without changing what the picture looks like
      var g = SystemRandomNumberGenerator()
      for _ in 0..<(w * w / 6) { ctx.setFillColor(CGColor(gray: .random(in: 0...1, using: &g), alpha: 0.08)); ctx.fill(CGRect(x: Int.random(in: 0..<w), y: Int.random(in: 0..<w), width: 1, height: 1)) }
    }
    return try s.file("Pictures/\(name).png", data: NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!)
  }
  let a = try png("sun", w: 700, noise: true)
  let b = try png("sun 2", w: 650, noise: true)
  try FileManager.default.copyItem(at: a, to: s.home.appending(path: "Pictures/sun copy.png"))
  let tiny = try png("sun tiny", w: 120, noise: false)
  #expect(try #require(try a.resourceValues(forKeys: [.fileSizeKey]).fileSize) >= 100 << 10)
  #expect(try #require(try tiny.resourceValues(forKeys: [.fileSizeKey]).fileSize) < 100 << 10)
  let groups = SimilarImageFinder().scan(roots: [s.home])
  #expect(groups.count == 1)
  let names = Set(groups.first?.map(\.name) ?? [])
  #expect(names.count == 2 && names.contains(b.lastPathComponent) && !names.contains(tiny.lastPathComponent))
}

@Test func imageHashSeparatesDifferentPictures() throws {
  let s = try Sandbox()
  func png(_ name: String, stripes: Bool) throws -> URL {
    let w = 300
    let ctx = CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: w))
    ctx.setFillColor(CGColor(red: 1, green: 0.8, blue: 0, alpha: 1))
    if stripes { for i in stride(from: 0, to: w, by: w / 8) { ctx.fill(CGRect(x: i, y: 0, width: w / 16, height: w)) } }
    else { ctx.fillEllipse(in: CGRect(x: w / 4, y: w / 4, width: w / 2, height: w / 2)) }
    return try s.file("\(name).png", data: NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!)
  }
  let sun = try #require(ImageHash.of(try png("sun", stripes: false)))
  let stripes = try #require(ImageHash.of(try png("stripes", stripes: true)))
  #expect(ImageHash.distance(sun, stripes) > SimilarImageFinder().maxDistance)
}

// MARK: Downloads

@Test func downloadsComeFromBrowserHistoryOnly() throws {
  let s = try Sandbox()
  let home = s.home
  let chromeFile = try s.file("Downloads/report.pdf", bytes: 3000)
  let safariFile = try s.file("Downloads/Setup.dmg", bytes: 5000)
  let slackOld = try s.file("Downloads/slides.key", bytes: 4000)
  let slackNew = try s.file("Downloads/notes.txt", bytes: 4000)
  try s.file("Downloads/unknown.zip", bytes: 9000)           // not in any history
  try s.file("Downloads/empty.txt", bytes: 0)

  // Chrome: a History database with a downloads table, plus Local State naming the profile.
  let chrome = home.appending(path: "Library/Application Support/Google/Chrome")
  try s.file("Local State", under: chrome, data: Data(#"{"profile":{"info_cache":{"Profile 2":{}}}}"#.utf8))
  let db = chrome.appending(path: "Profile 2/History")
  try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
  var h: OpaquePointer?
  #expect(sqlite3_open(db.path, &h) == SQLITE_OK)
  let sql = "CREATE TABLE downloads (target_path TEXT, end_time INTEGER, state INTEGER);"
    + "INSERT INTO downloads VALUES ('\(chromeFile.path)', 13300000000000000, 1), ('\(home.path)/Downloads/gone.zip', 0, 1), ('\(home.path)/Downloads/empty.txt', 0, 1);"
  #expect(sqlite3_exec(h, sql, nil, nil, nil) == SQLITE_OK)
  sqlite3_close(h)

  let partial = try s.file("Downloads/Big.zip.download/Big.zip", bytes: 2000)
  let safari: [String: Any] = ["DownloadHistory": [
    ["DownloadEntryPath": safariFile.path, "DownloadEntryDateFinishedKey": Date(), "DownloadEntryProgressBytesSoFar": 5000, "DownloadEntryProgressTotalToLoad": 5000],
    ["DownloadEntryPath": partial.path, "DownloadEntryProgressBytesSoFar": 2000, "DownloadEntryProgressTotalToLoad": 90000],
  ]]
  try s.file("Library/Safari/Downloads.plist", data: try PropertyListSerialization.data(fromPropertyList: safari, format: .binary, options: 0))

  let now = Date()
  let slack = #"{"downloads":{"T1":{"a":{"path":"\#(slackOld.path)","endTime":\#((now.timeIntervalSince1970 - 40 * 86400) * 1000),"downloadState":"completed"},"b":{"path":"\#(slackNew.path)","endTime":\#(now.timeIntervalSince1970 * 1000),"downloadState":"completed"}}}}"#
  try s.file("Library/Application Support/Slack/storage/root-state.json", data: Data(slack.utf8))

  let r = DownloadsScanner(home: home).scan(now: now, safariRunning: false)
  #expect(r.groups.map(\.title) == ["Google Chrome Downloads", "Safari Downloads", "Slack Downloads"])
  #expect(Set(r.groups.flatMap(\.items).map(\.name)) == ["report.pdf", "Setup.dmg", "Big.zip.download", "slides.key", "notes.txt"])
  // Only the unfinished Safari download is ticked; the finished one is listed only.
  #expect(Set(r.preselect.map(\.lastPathComponent)) == ["Big.zip.download", "slides.key"])
  #expect(DownloadsScanner(home: home).scan(now: now, safariRunning: true).preselect.map(\.lastPathComponent) == ["slides.key"])
}

@Test func downloadsIsEmptyWithoutHistory() throws {
  let s = try Sandbox()
  try s.file("Downloads/Setup.dmg", bytes: 5000)
  #expect(DownloadsScanner(home: s.home).scan().groups.isEmpty)
}
