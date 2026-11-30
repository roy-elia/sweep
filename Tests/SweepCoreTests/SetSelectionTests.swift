import Foundation
import Testing
@testable import SweepCore

private let home = URL(fileURLWithPath: "/Users/t")
private func item(_ path: String, _ size: Int64, _ day: Double, locked: String? = nil) -> ScanItem {
  ScanItem(url: URL(fileURLWithPath: path), size: size, category: "dup", modified: Date(timeIntervalSince1970: day * 86_400), locked: locked)
}

private let docs = item("/Users/t/Documents/report.pdf", 100, 10)
private let dl = item("/Users/t/Downloads/report.pdf", 100, 30)
private let copy = item("/Users/t/Desktop/report copy.pdf", 100, 20)
private let set1 = [docs, dl, copy]

@Test func setRulesKeepOneCopyEach() {
  let s = SetSelector(home: home, similar: false)
  // Smartly follows the keeper chain: the Downloads copy and the " copy" go, Documents stays.
  #expect(s.ticks(.smartly, in: set1) == [dl.url, copy.url])
  #expect(s.keep(.newest, in: set1) == dl.url)
  #expect(s.keep(.oldest, in: set1) == docs.url)
  let a = item("/a/big.jpg", 900, 1), b = item("/a/small.jpg", 10, 2)
  #expect(s.keep(.largest, in: [a, b]) == a.url)
  #expect(s.keep(.smallest, in: [a, b]) == b.url)
  #expect(s.ticks(.all, in: set1).count == 3)
  #expect(s.ticks(.none, in: set1).isEmpty)
}

@Test func setRulesNeverTickALockedCopy() {
  let locked = item("/Users/t/Downloads/x.pdf", 100, 99, locked: "In use")
  let s = SetSelector(home: home, similar: false)
  #expect(!s.ticks(.all, in: [docs, locked]).contains(locked.url))
  #expect(s.keep(.newest, in: [docs, locked]) == docs.url)
}

@Test func setSelectionStateNamesTheRuleOrManually() {
  let s = SetSelector(home: home, similar: false)
  var sel: Set<URL> = []
  #expect(s.state(of: [set1], selected: sel, rules: SetSelectionRule.allCases) == "None")
  // Smartly and Oldest both keep the Documents copy here, so test with Newest (keeps Downloads).
  s.apply(.newest, to: [set1], selected: &sel)
  #expect(s.state(of: [set1], selected: sel, rules: [.smartly] + SetSelectionRule.keepOne) == "Newest")
  sel.remove(docs.url)
  #expect(s.state(of: [set1], selected: sel, rules: [.smartly] + SetSelectionRule.keepOne) == "Manually")
  s.apply(.all, to: [set1], selected: &sel)
  #expect(s.state(of: [set1], selected: sel, rules: SetSelectionRule.allCases) == "All")
}

@Test func tickingTheLastCopyOfASetIsCaught() {
  #expect(SetSelector.wouldSelectWholeSet(set1, selected: [dl.url, copy.url], adding: [docs.url]))
  #expect(!SetSelector.wouldSelectWholeSet(set1, selected: [dl.url], adding: [docs.url]))
  #expect(!SetSelector.wouldSelectWholeSet(set1, selected: Set(set1.map(\.url)), adding: []))
}

@Test func bestQualityPrefersTheScoreThenSize() {
  let a = item("/p/a.jpg", 900, 1), b = item("/p/b.jpg", 100, 1)
  let scored = SetSelector(home: home, similar: true, quality: { $0 == b.url ? 0.9 : 0.2 })
  #expect(scored.keep(.bestQuality, in: [a, b]) == b.url)
  #expect(scored.keep(.smartly, in: [a, b]) == b.url)
  let unscored = SetSelector(home: home, similar: true)
  #expect(unscored.keep(.bestQuality, in: [a, b]) == a.url)
}
