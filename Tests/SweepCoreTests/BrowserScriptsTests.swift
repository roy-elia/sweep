import Foundation
import Testing
@testable import SweepCore

// Scripting interface: text only; no browser is driven.

@Test func listScriptOutputIsParsedIntoTabs() {
  let RS = "\u{1E}", US = "\u{1F}"
  let text = ["11", "1", "5", "false", "normal", "https://a.com/", "A"].joined(separator: US) + RS
    + ["11", "1", "6", "true", "normal", "https://b.com/", "B \(US) with a separator"].joined(separator: US) + RS
    + ["12", "2", "9", "true", "incognito", "missing value", "missing value"].joined(separator: US) + RS
    + "broken" + RS
  var numbering: [String: Int] = [:]
  let r = BrowserScripts.parse(text, browser: .chrome, numbering: &numbering)
  #expect(r.count == 3)
  #expect(r[0].tab.tabID == 5 && r[0].tab.windowID == 11 && r[0].tab.windowIndex == 1 && !r[0].tab.active)
  #expect(r[1].tab.active && r[1].tab.title == "B \(US) with a separator")
  #expect(r[2].tab.incognito && r[2].tab.url == "" && r[2].tab.title == "")
  #expect(r[0].ref == BrowserScripts.Ref(window: "11", tab: "5"))
  #expect(numbering.isEmpty)
}

@Test func textTabIDsGetStableNumbersAndQuotedRefs() {
  let US = "\u{1F}"
  let text = ["W-1", "1", "AB\"C", "true", "normal", "https://a.com", "A"].joined(separator: US)
  var numbering: [String: Int] = [:]
  let first = BrowserScripts.parse(text, browser: .arc, numbering: &numbering)
  let again = BrowserScripts.parse(text, browser: .arc, numbering: &numbering)
  #expect(first[0].tab.tabID == again[0].tab.tabID && first[0].tab.tabID < 0)
  #expect(first[0].ref.tab == "\"AB\\\"C\"" && first[0].ref.window == "\"W-1\"")
}

@Test func scriptsNameTheBrowserAndEscapeIDs() {
  #expect(BrowserScripts.literal("123") == "123")
  #expect(BrowserScripts.literal("a\"b\\c\nd") == "\"a\\\"b\\\\cd\"")
  #expect(BrowserScripts.list(bundleID: "com.google.Chrome").contains("tell application id \"com.google.Chrome\""))
  let close = BrowserScripts.close(bundleID: "com.brave.Browser", [.init(window: "3", tab: "44"), .init(window: "3", tab: "45")])
  #expect(close.contains("close (tab id 44 of window id 3)") && close.contains("close (tab id 45 of window id 3)"))
  #expect(BrowserScripts.focus(bundleID: "com.google.Chrome", .init(window: "3", tab: "44")).contains("set index of w to 1"))
}

/// AppleScript variable names ignore case, so no other name in the list script may equal RS or US.
@Test func listScriptNeverShadowsItsSeparators() {
  let script = BrowserScripts.list(bundleID: "com.google.Chrome").lowercased()
  let names = script.split(whereSeparator: \.isNewline).compactMap { line -> String? in
    let words = line.split(separator: " ")
    guard words.count > 1, words[0] == "set" else { return nil }
    return String(words[1])
  }
  #expect(names.filter { $0 == "us" }.count == 1)
  #expect(names.filter { $0 == "rs" }.count == 1)
}
