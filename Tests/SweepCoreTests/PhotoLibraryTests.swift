import Foundation
import Testing
@testable import SweepCore

@Test func photoLinksKeepTheAssetIdAndShowTheFileName() {
  let u = PhotoAsset.url(identifier: "9F1C-22AB/L0/001", name: "IMG 0042.HEIC")
  #expect(u.scheme == "sweep-photo")
  #expect(PhotoAsset.identifier(u) == "9F1C-22AB/L0/001")
  #expect(u.lastPathComponent == "IMG 0042.HEIC")
  #expect(!u.isFileURL)
  #expect(PhotoAsset.identifier(URL(fileURLWithPath: "/Users/t/a.jpg")) == nil)
}

@Test func photoSimilarSetsAreGreedyAndNeedTwo() {
  let base: [UInt64] = [0xFFFF, 0, 0, 0]
  let near = ImageHash.Print(words: [0xFFFF ^ 0b111, 0, 0, 0])               // 3 bits off
  let far = ImageHash.Print(words: [0xFFFF, .max, 0, 0])                      // 64 bits off
  let alone = ImageHash.Print(words: [0, 0, .max, .max])
  #expect(PhotoLibraryScanner.group([ImageHash.Print(words: base), far, near, alone]) == [[0, 2]])
  #expect(PhotoLibraryScanner.group([alone]).isEmpty)
}

@Test func photoRemovalIgnoresFilesAndUndoLeavesPhotosAlone() throws {
  var r = Trasher.Result()
  PhotoLibraryRemover.remove([ScanItem(url: URL(fileURLWithPath: "/tmp/x.jpg"), size: 1, category: "x")], into: &r)
  #expect(r.moved.isEmpty && r.failed.isEmpty)
  let p = PhotoAsset.url(identifier: "A/L0/001", name: "a.jpg")
  #expect(Trasher().restore([Trasher.Moved(original: p, trashed: p)]) == 0)
  #expect(!PhotoLibraryScanner.deniedNote.isEmpty)
}
