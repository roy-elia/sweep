import Foundation
import Testing
@testable import SweepCore

private func node(_ path: String, _ size: Int64, _ kids: [SizeNode] = []) -> SizeNode {
  SizeNode(url: URL(fileURLWithPath: path), size: size, isFolder: !kids.isEmpty, children: kids)
}

private let x = node("/r/a/d/x", 5), y = node("/r/a/d/y", 7)
private let d = node("/r/a/d", 12, [x, y]), a1 = node("/r/a/1", 10)
private let a = node("/r/a", 22, [a1, d]), b = node("/r/b", 100)
private let root = node("/r", 122, [a, b])

@Test func removingShrinksEveryFolderAbove() {
  let r = root.removing([x.url, b.url])
  #expect(r.size == 17)
  #expect(r.children.map(\.url.lastPathComponent) == ["a"])
  let na = r.children[0]
  #expect(na.size == 17)
  #expect(na.children.first { $0.url == d.url }?.size == 7)
}

@Test func removingNothingKeepsTheTree() {
  #expect(root.removing([]) == root)
  #expect(root.removing([URL(fileURLWithPath: "/elsewhere")]) == root)
}

@Test func openPathFollowsTheUpdatedTree() {
  let p = SizeNode.path([root, a, d], removing: [x.url])
  #expect(p.map(\.size) == [117, 17, 7])
  // A removed folder on the path closes it there.
  #expect(SizeNode.path([root, a, d], removing: [d.url]).map(\.url) == [root.url, a.url])
}

@Test func removalRunTitles() {
  var run = DiskMapRemovalRun(total: 2)
  run.removed = [x.url]; run.done = 2; run.finished = true
  #expect(run.title == "Removal finished")
  run.failures = [.init(url: y.url, reason: "Permission denied")]
  #expect(run.title == "Some items stayed")
  run.removed = []
  #expect(run.title == "Couldn't remove the selected items")
}
