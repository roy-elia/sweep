import Foundation
import Testing
@testable import SweepCore

@Test func lockedItemsAreUnlockedAndRetried() throws {
  let s = try Sandbox()
  let folder = s.home.appending(path: "Library/Caches/com.example.locked")
  let f = try s.file("Library/Caches/com.example.locked/data", bytes: 100)
  #expect(LockedItemTrash.setLocked(f, true) && LockedItemTrash.setLocked(folder, true))
  defer { LockedItemTrash.setLocked(f, false); LockedItemTrash.setLocked(folder, false) }
  var r = Trasher(home: s.home).trash([f])
  #expect(r.failed.count == 1)  // the locked file and its locked folder stop the Trash
  LockedItemTrash.retryUnlocked(&r, sizes: [f: 100])
  #expect(r.failed.isEmpty && r.moved.count == 1 && r.freed == 100)
  #expect(!FileManager.default.fileExists(atPath: f.path))
  #expect(LockedItemTrash.isLocked(folder))  // the folder is locked again afterwards
  // Clean up the copy in the Trash.
  if let m = r.moved.first { LockedItemTrash.setLocked(m.trashed, false); try? FileManager.default.removeItem(at: m.trashed) }
}

@Test func adminMoveRefusesLinksAndQuotesPaths() throws {
  let s = try Sandbox()
  let outside = try s.file("outside/secret", bytes: 10, under: s.root)
  let link = s.root.appending(path: "Library/Caches/linked")
  try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.deletingLastPathComponent())
  let inner = s.root.appending(path: "Library/Caches/inner")
  try s.file("Library/Caches/inner/ok", bytes: 10, under: s.root)
  try FileManager.default.createSymbolicLink(at: inner.appending(path: "escape"), withDestinationURL: outside)
  let selfLink = s.root.appending(path: "Library/Caches/selfref")
  try s.file("Library/Caches/selfref/a", bytes: 10, under: s.root)
  try FileManager.default.createSymbolicLink(atPath: selfLink.appending(path: "b").path, withDestinationPath: "a")
  let plain = try s.file("Library/Caches/it's here.log", bytes: 10, under: s.root)
  #expect(LockedItemTrash.hasOutsideLinks(link, deep: false))
  #expect(LockedItemTrash.hasOutsideLinks(inner, deep: true) && !LockedItemTrash.hasOutsideLinks(inner, deep: false))
  #expect(!LockedItemTrash.hasOutsideLinks(selfLink, deep: true))
  // Outside the (sandbox) home folder, links are filtered out.
  #expect(Set(LockedItemTrash.adminCandidates([link, inner, selfLink, plain], home: s.home)) == [selfLink, plain])

  let trash = s.root.appending(path: "Trash")
  try s.file("it's here.log", bytes: 1, under: trash)   // name taken: the move gets a unique one
  let plan = LockedItemTrash.plan([plain, selfLink], trash: trash)
  #expect(plan.moves.count == 2 && plan.moves[0].trashed.lastPathComponent != "it's here.log")
  #expect(plan.moves[0].trashed.pathExtension == "log" && plan.moves[1].trashed.lastPathComponent == "selfref")
  #expect(plan.command.contains("/bin/mv -n '\(s.root.path)/Library/Caches/it'\\''s here.log'") && !plan.command.contains("rm "))
  #expect(plan.command.contains("/usr/bin/chflags -h nouchg"))

  // Run the plan as this user (the files are ours) and settle the result.
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/sh")
  p.arguments = ["-c", plan.command]
  try p.run(); p.waitUntilExit()
  var r = Trasher.Result()
  r.failed = [(plain, "denied"), (selfLink, "denied")]
  LockedItemTrash.settle(&r, plan: plan, sizes: [plain: 10, selfLink: 20])
  #expect(r.failed.isEmpty && r.moved.count == 2 && r.freed == 30)
  #expect(FileManager.default.fileExists(atPath: trash.appending(path: "selfref/a").path))
}
