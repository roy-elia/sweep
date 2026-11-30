import Foundation
import Testing
@testable import SweepCore

@Test func driveJunkCoversMacAndWindowsNames() throws {
  let s = try Sandbox()
  let d = s.root.appending(path: "Drive")
  try s.file(".DS_Store", under: d)
  try s.file(".Spotlight-V100/Store-V2/x", under: d)
  try s.file("docs/Thumbs.db", under: d)
  try s.file("docs/desktop.ini", under: d)
  try s.file("$RECYCLE.BIN/S-1/a", under: d)
  try s.file("System Volume Information/tracking.log", under: d)
  try s.file(".VolumeIcon.icns", under: d)
  try s.file("._.VolumeIcon.icns", under: d)
  try s.file("._.Trashes", under: d)
  try s.file("Backups.backupdb/Mac/.DS_Store", under: d)
  try s.file(".Trashes/\(getuid())/gone.mov", under: d)
  try s.file("keep/readme.txt", under: d)
  let names = Set(DriveJunk.scan(d).map { $0.url.resolvingSymlinksInPath().path.replacingOccurrences(of: d.resolvingSymlinksInPath().path + "/", with: "") })
  #expect(names == [".DS_Store", ".Spotlight-V100", "docs/Thumbs.db", "docs/desktop.ini", "$RECYCLE.BIN", "System Volume Information", ".Trashes/\(getuid())/gone.mov"])
}

@Test func appleDoubleFilesKeepTheirTagsAndGoWhenOrphaned() throws {
  let s = try Sandbox()
  let d = s.root.appending(path: "Drive")
  var tagged = try s.file("a/tagged.jpg", under: d)
  try s.file("a/._tagged.jpg", under: d)
  try s.file("a/plain.jpg", under: d)
  try s.file("a/._plain.jpg", under: d)
  try s.file("a/._orphan.jpg", under: d)
  var rv = URLResourceValues(); rv.tagNames = ["Red"]
  try tagged.setResourceValues(rv)
  let names = Set(DriveJunk.scan(d).map(\.name))
  #expect(names == ["._plain.jpg", "._orphan.jpg"])
}
