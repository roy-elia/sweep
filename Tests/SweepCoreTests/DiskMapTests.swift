import Foundation
import Testing
@testable import SweepCore

@Test func diskMapRulesCoverSystemPlacesAndReminders() {
  let home = URL(fileURLWithPath: "/Users/t")
  let without = DiskMapRules.current(home: home, fullDiskAccess: false)
  #expect(without.skips("/System/Volumes/Data"))
  #expect(without.skips("/System/Volumes/Data/Users"))
  #expect(without.skips("/.nofollow"))
  #expect(without.skips("/.nofollow/x"))
  #expect(without.skips("/Users/t/Library/Reminders"))
  #expect(!without.skips("/Users/t/Library"))
  #expect(!without.skips("/Users"))
  #expect(!DiskMapRules.current(home: home, fullDiskAccess: true).skips("/Users/t/Library/Reminders"))
  // Mounted volumes other than the startup disk are left out; the startup disk itself is not.
  #expect(!without.skips("/"))
  for m in DiskMapRules.mountPoints() where !DiskMapRules.notVolumes.contains(m) { #expect(without.skips(m)) }
}

@Test func diskMapRulesStepAsideForTheChosenRoot() {
  let r = DiskMapRules(paths: ["/Volumes/Drive", "/System/Volumes/Data"], prefixes: ["/System/Volumes/Data/"])
  #expect(!r.scoped(to: "/Volumes/Drive").skips("/Volumes/Drive"))
  #expect(r.scoped(to: "/Volumes/Drive").skips("/System/Volumes/Data/x"))
  #expect(!r.scoped(to: "/System/Volumes/Data/Users").skips("/System/Volumes/Data/Users/t"))
  #expect(r.scoped(to: "/").skips("/Volumes/Drive"))
}

@Test func diskMapSkipsRuledOutFoldersAtEveryDepth() throws {
  let s = try Sandbox()
  try s.file("keep/a", bytes: 40_000)
  try s.file("skip/a", bytes: 400_000)
  try s.file("deep/one/two/three/skip/b", bytes: 400_000)
  try s.file("deep/one/two/three/c", bytes: 8000)
  let base = s.home.standardizedFileURL.path
  let rules = DiskMapRules(paths: [base + "/skip", base + "/deep/one/two/three/skip"])
  let node = DiskMapWalker.build(s.home, depth: 2, rules: rules)
  #expect(node.children.map(\.name).sorted() == ["deep", "keep"])
  let deep = try #require(node.children.first { $0.name == "deep" })
  #expect(deep.size < 100_000)  // the skipped folder four levels down is not counted
  #expect(node.children.allSatisfy { !$0.isPurgeable })
}

@Test func diskMapWorkersAddUpLikeOneWalk() throws {
  let s = try Sandbox()
  for i in 0..<12 { try s.file("f\(i)/sub/x", bytes: 1000 * (i + 1)); try s.file("f\(i)/y", bytes: 5000) }
  let parallel = DiskMapWalker.build(s.home, depth: 1, rules: DiskMapRules())
  let serial = DiskMapWalker.deepSize(s.home.path, rules: DiskMapRules(), isCancelled: { false })
  #expect(parallel.size == serial)
  #expect(parallel.children.count == 12)
  #expect(parallel.children.first?.name == "f11")
}

@Test func diskMapFlagsProtectedItems() throws {
  var jobs: [DiskMapWalker.Pending] = []
  let sys = DiskMapWalker.skeleton(URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"), depth: 0, rules: DiskMapRules(), jobs: &jobs, isCancelled: { false })
  #expect(sys.isProtected)
  let s = try Sandbox()
  let f = try s.file("mine.txt", bytes: 10)
  let mine = DiskMapWalker.skeleton(f, depth: 0, rules: DiskMapRules(), jobs: &jobs, isCancelled: { false })
  #expect(!mine.isProtected && !mine.isCloud)
}

@Test func diskMapPurgeableOnlyOnVolumeRoots() throws {
  let s = try Sandbox()
  #expect(DiskMapWalker.isVolumeRoot(URL(fileURLWithPath: "/")))
  #expect(!DiskMapWalker.isVolumeRoot(s.home))
  #expect(DiskMapWalker.purgeableSize(volume: URL(fileURLWithPath: "/")) >= 0)
  let p = SizeNode(url: URL(string: "sweep-purgeable:/")!, size: 5, isFolder: false, children: [], isPurgeable: true)
  #expect(p.name == "Purgeable Space")
}
