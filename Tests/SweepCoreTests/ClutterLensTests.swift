import CoreGraphics
import Foundation
import Testing
@testable import SweepCore

// MARK: Which duplicate copy is kept

private func copy(_ path: String, days: Double = 10, home: URL) -> ScanItem {
  ScanItem(url: home.appending(path: path), size: 200_000, category: "Other", modified: Date(timeIntervalSince1970: 1_700_000_000 - days * 86400))
}

@Test func copyNumbersAreReadFromNames() {
  #expect(DuplicateKeeper.copyNumber("report.pdf") == 0)
  #expect(DuplicateKeeper.copyNumber("report 2.pdf") == 2)
  #expect(DuplicateKeeper.copyNumber("report (1).pdf") == 1)
  #expect(DuplicateKeeper.copyNumber("report(3).pdf") == 3)
  #expect(DuplicateKeeper.copyNumber("report copy.pdf") == 1)
  #expect(DuplicateKeeper.copyNumber("report copy 4.pdf") == 4)
  #expect(DuplicateKeeper.copyNumber("Report - Copy.docx") == 1)
  #expect(DuplicateKeeper.copyNumber("IMG_2024.jpg") == 0)
}

@Test func keeperRulesBreakTiesInOrder() {
  let home = URL(fileURLWithPath: "/Users/t")
  let k = DuplicateKeeper(home: home)
  func kept(_ items: [ScanItem]) -> String { k.order(items)[0].url.path.replacingOccurrences(of: home.path + "/", with: "") }

  // 1. A copy in Downloads goes first, even when it is the original name and the oldest.
  #expect(kept([copy("Downloads/a.pdf", days: 900, home: home), copy("Documents/a 2.pdf", days: 1, home: home)]) == "Documents/a 2.pdf")
  // 2. Then the higher copy number, even when that copy is older.
  #expect(kept([copy("Documents/a 2.pdf", days: 900, home: home), copy("Desktop/a.pdf", days: 1, home: home)]) == "Desktop/a.pdf")
  #expect(kept([copy("x/a (2).pdf", home: home), copy("y/a (1).pdf", home: home)]) == "y/a (1).pdf")
  // 3. Then a copy outside the Photos library.
  #expect(kept([copy("Pictures/a.jpg", days: 900, home: home), copy("Pictures/P.photoslibrary/originals/a.jpg", days: 1, home: home)])
          == "Pictures/P.photoslibrary/originals/a.jpg")
  // 4. Then the older copy.
  #expect(kept([copy("x/a.pdf", days: 30, home: home), copy("y/a.pdf", days: 5, home: home)]) == "y/a.pdf")
  // 5. Then the deeper path.
  #expect(kept([copy("x/deep/er/a.pdf", home: home), copy("y/a.pdf", home: home)]) == "y/a.pdf")
  // 6. Then the shorter name.
  #expect(kept([copy("x/ab.pdf", home: home), copy("y/abc.pdf", home: home)]) == "y/abc.pdf")
  // 7. Then path order: the path that sorts first goes.
  #expect(kept([copy("x/ab.pdf", home: home), copy("y/ab.pdf", home: home)]) == "y/ab.pdf")
}

@Test func keeperOrderListsTheRestMostRemovableFirst() {
  let home = URL(fileURLWithPath: "/Users/t")
  let items = [copy("Documents/a.pdf", home: home), copy("Downloads/a.pdf", home: home), copy("Desktop/a copy.pdf", home: home)]
  #expect(DuplicateKeeper(home: home).order(items).map(\.name) == ["a.pdf", "a.pdf", "a copy.pdf"])
  #expect(DuplicateKeeper(home: home).order(items)[0].url.path.hasSuffix("Documents/a.pdf"))
}

// MARK: Old Disk Images

@Test func diskImagesStayInsideRootsAndOutsideDropbox() throws {
  let s = try Sandbox()
  let apps = s.root.appending(path: "Applications")
  let keep = try s.file("Downloads/Tool.dmg", bytes: 50_000)
  let inApps = try s.file("Old.dmg", bytes: 20_000, under: apps)
  let box = try s.file("Dropbox/Shared/Thing.dmg", bytes: 30_000)
  let boxCustom = try s.file("Work Box/Other.dmg", bytes: 30_000)
  try s.file(".dropbox/info.json", data: Data(#"{"business":{"path":"\#(s.home.path)/Work Box"}}"#.utf8))
  let trashed = try s.file(".Trash/Gone.dmg", bytes: 30_000)
  let outside = try s.file("Elsewhere/x.dmg", bytes: 30_000, under: s.root)
  let scanner = DiskImageScanner(home: s.home, applications: apps)
  let hits: [(path: String, physical: Int64?)] = [
    (keep.path, 1_234_567), (inApps.path, nil), (box.path, 1), (boxCustom.path, 1), (trashed.path, 1), (outside.path, 1),
    (s.home.appending(path: "Downloads/missing.dmg").path, 9), (keep.path, 1_234_567),
  ]
  let items = scanner.items(from: hits)
  #expect(items.map(\.name) == ["Tool.dmg", "Old.dmg"])
  #expect(items[0].size == 1_234_567)  // Spotlight's physical size wins
  #expect(items[1].size > 0)           // measured when Spotlight has none
}

@Test func diskImageQueryAsksForUDIFAndDmg() {
  #expect(DiskImageScanner.query.contains("com.apple.disk-image-udif"))
  #expect(DiskImageScanner.query.contains("*.dmg"))
}

// MARK: 256-bit image hash

@Test func imageHashIs256BitsAndNeedsAMinimumSize() throws {
  func image(_ w: Int, _ h: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.2, alpha: 1)); ctx.fillEllipse(in: CGRect(x: w / 4, y: h / 4, width: w / 3, height: h / 3))
    return ctx.makeImage()!
  }
  #expect(ImageHash.of(image(127, 127)) == nil)   // long side under 128
  #expect(ImageHash.of(image(200, 31)) == nil)    // short side under 32
  let a = try #require(ImageHash.of(image(256, 192)))
  #expect(a.words.count == 4)
  #expect(try #require(ImageHash.of(image(200, 32))).words.count == 4)
  // The same picture at another size stays within 15 bits.
  let b = try #require(ImageHash.of(image(180, 135)))
  #expect(ImageHash.distance(a, b) <= ImageHash.similarBits)
  #expect(ImageHash.isSimilar(a, b))
}

@Test func imageHashDistanceCountsAllFourWords() {
  let a = ImageHash.Print(words: [0, 0, 0, 0]), b = ImageHash.Print(words: [1, 3, 7, 0xF])
  #expect(ImageHash.distance(a, b) == 1 + 2 + 3 + 4)
  #expect(SimilarImageFinder().maxDistance == 17)
}

@Test func imageHashSplitsUnrelatedPicturesAndKeepsNearCopies() {
  // Smooth random landscapes from a fixed seed: blobs of light and dark, like a photo cut down to 64 px.
  func picture(seed: UInt64, shift: Double = 0) -> [Double] {
    var x = seed
    func rnd() -> Double { x = x &* 6364136223846793005 &+ 1442695040888963407; return Double(x >> 33) / Double(1 << 31) }
    let blobs = (0..<12).map { _ in (rnd() * 64, rnd() * 64, rnd() * 14 + 4, rnd() * 200 - 100) }
    return (0..<(64 * 64)).map { i in
      let px = Double(i % 64), py = Double(i / 64)
      return 128 + shift + blobs.reduce(0) { $0 + $1.3 * exp(-((px - $1.0) * (px - $1.0) + (py - $1.1) * (py - $1.1)) / (2 * $1.2 * $1.2)) }
    }
  }
  let a = ImageHash.of(grey: picture(seed: 1)), b = ImageHash.of(grey: picture(seed: 2))
  #expect(ImageHash.distance(a, b) > 3 * ImageHash.similarBits)
  // Brighter by a few levels: still the same picture.
  #expect(ImageHash.isSimilar(a, ImageHash.of(grey: picture(seed: 1, shift: 6))))
}

@Test func similarSetsCanBeLimitedToOnesHoldingALibraryPicture() {
  // Two look-alike pairs: one of folder files only, one with a Photos library picture in it.
  let near = ImageHash.Print(words: [0, 0, 0, 0]), alsoNear = ImageHash.Print(words: [1, 0, 0, 0])
  let far = ImageHash.Print(words: [~0, ~0, 0, 0]), alsoFar = ImageHash.Print(words: [~0, ~0, 1, 0])
  let photo = ScanItem(url: PhotoAsset.url(identifier: "A/L0/001", name: "IMG_1.heic"), size: 400, category: "Photos")
  let c: [SimilarImageFinder.Candidate] = [
    .init(url: URL(fileURLWithPath: "/nowhere/frame_1.png"), size: 10, hash: near),
    .init(url: URL(fileURLWithPath: "/nowhere/frame_2.png"), size: 11, hash: alsoNear),
    .init(url: URL(fileURLWithPath: "/nowhere/2541.jpeg"), size: 20, hash: far),
    .init(url: photo.url, size: photo.size, hash: alsoFar, item: photo),
  ]
  let f = SimilarImageFinder()
  #expect(f.sets(c).count == 2)
  let anchored = f.sets(c, anchored: { $0.item != nil })
  #expect(anchored.count == 1)
  #expect(anchored.first?.contains { $0.url == photo.url } == true)
}

@Test func aLibraryPictureWithAnExactFileCopyLeavesSimilarsToTheFile() throws {
  // A Photos picture whose original is byte for byte a file on disk is a duplicate, so the
  // file stands in for it; the library set disappears from "Similars Found Within Photos".
  let dir = FileManager.default.temporaryDirectory.appending(path: "sweep-libcopy-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let original = dir.appending(path: "UUID.heic"), copy = dir.appending(path: "lp_image 6.HEIC"), other = dir.appending(path: "UUID2.heic")
  try Data(repeating: 7, count: 300).write(to: original)
  try Data(repeating: 7, count: 300).write(to: copy)
  try Data(repeating: 9, count: 300).write(to: other)
  let near = ImageHash.Print(words: [0, 0, 0, 0]), alsoNear = ImageHash.Print(words: [1, 0, 0, 0])
  let a = ScanItem(url: PhotoAsset.url(identifier: "A/L0/001", name: "lp_image.heic"), size: 300, category: "Photos")
  let b = ScanItem(url: PhotoAsset.url(identifier: "B/L0/001", name: "lp_image.heic"), size: 300, category: "Photos")
  var ca = SimilarImageFinder.Candidate(url: a.url, size: 300, hash: near, item: a); ca.file = original
  var cb = SimilarImageFinder.Candidate(url: b.url, size: 300, hash: alsoNear, item: b); cb.file = other
  let file = SimilarImageFinder.Candidate(url: copy, size: 300, hash: near)
  let sets = SimilarImageFinder().sets([ca, cb, file])
  #expect(sets.count == 1)
  #expect(Set(sets[0].map(\.url)) == [copy, b.url])
  // Without the copy on disk both library pictures form the set.
  #expect(Set(SimilarImageFinder().sets([ca, cb]).first?.map(\.url) ?? []) == [a.url, b.url])
}

@Test func keptFolderSizesDropFoldersWithChangesInside() {
  let sizes = ["/Users/a/Library/Caches": 1, "/Users/a/Library/Containers/x": 2, "/Applications/Foo.app": 3, "/Users/a/Libraryx": 4]
  let kept = ScanSession.unchanged(sizes, changed: ["/Users/a/Library/Caches/com.foo/sub", "/Applications/Foo.app", "/tmp/elsewhere"])
  #expect(Set(kept.keys) == ["/Users/a/Library/Containers/x", "/Users/a/Libraryx"])
  #expect(ScanSession.unchanged(sizes, changed: []).count == 4)
  // A sibling whose name sorts between "b" and "b/…" must not hide a change inside "b".
  #expect(ScanSession.unchanged(["/A/b": 1], changed: ["/A/b c", "/A/b/x"]).isEmpty)
}
