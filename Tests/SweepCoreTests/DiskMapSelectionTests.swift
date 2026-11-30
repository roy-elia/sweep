import Foundation
import Testing
@testable import SweepCore

private func node(_ path: String, _ size: Int64, _ kids: [SizeNode] = []) -> SizeNode {
  SizeNode(url: URL(fileURLWithPath: path), size: size, isFolder: !kids.isEmpty, children: kids)
}

private let a1 = node("/r/a/1", 10), a2 = node("/r/a/2", 20)
private let deep = node("/r/a/d/x", 5), d = node("/r/a/d", 5, [deep])
private let a = node("/r/a", 35, [a1, a2, d]), b = node("/r/b", 100)
private let root = node("/r", 135, [a, b])

@Test func diskMapSelectionSurvivesFolderChangesAndAddsUp() {
  var s = DiskMapSelection()
  s.toggle(b, ancestors: [root])          // ticked at the top
  s.toggle(a1, ancestors: [root, a])      // then inside another folder
  #expect(s.count == 2)
  #expect(s.bytes == 110)
  #expect(s.state(a) == .partial)
  #expect(s.state(root) == .partial)
  #expect(s.state(b) == .all)
  #expect(s.state(a2) == .none)
  #expect(s.items.map(\.url.lastPathComponent) == ["b", "1"])
}

@Test func diskMapSelectingAFolderFoldsInWhatWasTickedInside() {
  var s = DiskMapSelection()
  s.toggle(a1, ancestors: [root, a])
  s.toggle(deep, ancestors: [root, a, d])
  s.toggle(a, ancestors: [root])
  #expect(s.count == 1)
  #expect(s.bytes == 35)
  #expect(s.state(a1) == .all && s.state(deep) == .all)
  s.toggle(a1, ancestors: [root, a])      // untick one item of a ticked folder
  #expect(s.state(a) == .partial)
  #expect(s.state(a1) == .none)
  #expect(s.state(a2) == .all && s.state(d) == .all)
  #expect(s.bytes == 25)
  s.toggle(deep, ancestors: [root, a, d]) // two levels down
  #expect(s.state(d) == .none)
  #expect(s.bytes == 20)
}

@Test func diskMapSelectionForgetsWhatWentToTheTrash() {
  var s = DiskMapSelection()
  s.select(a1); s.select(b)
  s.forget([a.url])
  #expect(s.items.map(\.url) == [b.url])
  s.removeAll()
  #expect(s.isEmpty)
}
