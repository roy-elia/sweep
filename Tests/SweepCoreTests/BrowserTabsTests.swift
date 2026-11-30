import Foundation
import Testing
@testable import SweepCore

private let now = Date(timeIntervalSince1970: 2_000_000_000)

private func tab(_ id: Int, _ url: String, window: Int = 1, title: String? = nil, opened: TimeInterval? = nil,
                 browser: BrowserKind = .chrome, pinned: Bool = false, active: Bool = false) -> BrowserTab {
  BrowserTab(browser: browser, windowID: window, tabID: id, title: title ?? "Tab \(id)", url: url,
             openedAt: opened.map { now.addingTimeInterval(-$0) }, active: active, pinned: pinned)
}

@Test func browserTabSiteDropsWwwAndScheme() {
  #expect(tab(1, "https://www.example.com/a?b=1").site == "example.com")
  #expect(tab(1, "http://news.example.org").site == "news.example.org")
  #expect(tab(1, "chrome://settings/").site == "chrome://settings")
  #expect(tab(1, "file:///Users/me/a.html").site == "Files")
  #expect(tab(1, "").site == "")
}

@Test func duplicateTabsMatchTheExactAddressAndKeepTheNewest() {
  let tabs = [
    tab(1, "https://a.com/x?q=1", opened: 7200),
    tab(2, "https://a.com/x?q=1", window: 2, opened: 60),       // newest: kept
    tab(3, "https://a.com/x?q=2", opened: 10),                  // different query: not a duplicate
    tab(4, "https://a.com/x?q=1", opened: 3600),
    tab(5, "https://a.com/x?q=1", browser: .brave),             // other browser: its own group
  ]
  let groups = BrowserTabLogic.duplicates(tabs)
  #expect(groups.count == 1)
  #expect(groups[0].keep.tabID == 2)
  #expect(Set(groups[0].close.map(\.tabID)) == [1, 4])
  #expect(BrowserTabLogic.duplicatesToClose(tabs).map(\.tabID).sorted() == [1, 4])
}

@Test func duplicatesWithoutAnAgeKeepTheHighestTabID() {
  // Chromium hands out tab ids in increasing order, so the highest id is the most recently opened.
  let tabs = [tab(10, "https://b.com"), tab(42, "https://b.com"), tab(7, "https://b.com")]
  let g = BrowserTabLogic.duplicates(tabs)
  #expect(g.first?.keep.tabID == 42)
  #expect(g.first?.close.map(\.tabID).sorted() == [7, 10])
}

@Test func pinnedDuplicatesAreNeverClosed() {
  let tabs = [tab(1, "https://c.com", pinned: true), tab(2, "https://c.com"), tab(3, "https://c.com")]
  #expect(BrowserTabLogic.duplicatesToClose(tabs).map(\.tabID) == [2])
}

@Test func oldTabsUseTheOpenTimeOnlyWhenItIsKnown() {
  let tabs = [
    tab(1, "https://a.com", opened: 7 * 3600),
    tab(2, "https://b.com", opened: 5 * 3600),
    tab(3, "https://c.com"),                                     // age unknown: never old
    tab(4, "https://d.com", opened: 30 * 86400, pinned: true),   // pinned: kept
    tab(5, "https://e.com", opened: 30 * 86400, active: true),   // the tab in front: kept
    tab(6, "https://f.com", opened: 4 * 86400),
  ]
  #expect(BrowserTabLogic.oldTabs(tabs, limit: .sixHours, now: now).map(\.tabID) == [1, 6])
  #expect(BrowserTabLogic.oldTabs(tabs, limit: .oneDay, now: now).map(\.tabID) == [6])
  #expect(BrowserTabLogic.oldTabs(tabs, limit: .threeDays, now: now).map(\.tabID) == [6])
  #expect(BrowserTabLogic.oldTabs(tabs, limit: .days(5), now: now).isEmpty)
  #expect(BrowserTabLogic.agesKnown(tabs))
  #expect(BrowserTabLogic.agesKnown([tabs[2]]) == false)
}

@Test func oldTabLimitsAndCustomDaysAreClamped() {
  #expect(OldTabLimit.sixHours.seconds == 6 * 3600)
  #expect(OldTabLimit.oneDay.seconds == 86400)
  #expect(OldTabLimit.days(0).seconds == 86400)
  #expect(OldTabLimit.days(1000).seconds == 365 * 86400)
  #expect(OldTabLimit.days(3) == .threeDays)
  #expect(OldTabLimit.oneDay.title == "1 day")
  #expect(OldTabLimit(rawValue: OldTabLimit.days(12).rawValue) == .days(12))
}

@Test func searchMatchesTitleOrAddress() {
  let tabs = [tab(1, "https://docs.swift.org", title: "The Swift Book"), tab(2, "https://example.com/swift", title: "Other"), tab(3, "https://x.com", title: "X")]
  #expect(BrowserTabLogic.search(tabs, "swift").map(\.tabID) == [1, 2])
  #expect(BrowserTabLogic.search(tabs, "  ").count == 3)
  #expect(BrowserTabLogic.search(tabs, "BOOK").map(\.tabID) == [1])
}

@Test func sortOrders() {
  let tabs = [
    tab(1, "https://b.com", window: 2, title: "beta", opened: 100),
    tab(2, "https://a.com", window: 1, title: "Alpha", opened: 50),
    tab(3, "https://c.com", window: 1, title: "gamma"),
  ]
  #expect(BrowserTabLogic.sort(tabs, by: .window).map(\.tabID) == [2, 3, 1])
  #expect(BrowserTabLogic.sort(tabs, by: .title).map(\.tabID) == [2, 1, 3])
  #expect(BrowserTabLogic.sort(tabs, by: .site).map(\.tabID) == [2, 1, 3])
  // Oldest first; tabs with no known age go last.
  #expect(BrowserTabLogic.sort(tabs, by: .age).map(\.tabID) == [1, 2, 3])
}

@Test func groupByWindowAndSite() {
  let tabs = [
    tab(1, "https://a.com/1", window: 7), tab(2, "https://b.com", window: 9), tab(3, "https://www.a.com/2", window: 9),
    tab(4, "https://a.com/3", window: 7, browser: .edge),
  ]
  let byWindow = BrowserTabLogic.group(tabs, by: .window)
  #expect(byWindow.map(\.title) == ["Google Chrome · Window 1", "Google Chrome · Window 2", "Microsoft Edge · Window 1"])
  #expect(byWindow.map { $0.tabs.map(\.tabID) } == [[1], [2, 3], [4]])
  let bySite = BrowserTabLogic.group(tabs, by: .site)
  #expect(bySite.map(\.title) == ["a.com", "b.com"])
  #expect(bySite[0].tabs.map(\.tabID) == [1, 3, 4])
  #expect(BrowserTabLogic.group(tabs, by: .none).count == 1)
  #expect(BrowserTabLogic.group([], by: .none).isEmpty)
}

// MARK: Process totals

private let psOutput = """
  100     1  512000  12.5 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
  101   100  204800   3.0 /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1.0/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)
  102   100  102400   0.5 /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1.0/Helpers/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)
  103   100    1024   0.0 /Users/me/Applications/Sweep.app/Contents/MacOS/Sweep
  200     1  999999  50.0 /Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary
  300     1   10000   1.0 /Applications/Brave Browser.app/Contents/MacOS/Brave Browser
garbage line
"""

@Test func browserUsageSumsTheProcessesInsideTheAppBundle() {
  let u = BrowserProcessUsage.parse(psOutput, bundlePath: "/Applications/Google Chrome.app")
  #expect(u.processCount == 3)
  #expect(u.memoryBytes == (512000 + 204800 + 102400) * 1024)
  #expect(abs(u.cpuPercent - 16.0) < 0.001)
  // "Google Chrome Canary.app" shares the prefix but is another app.
  #expect(BrowserProcessUsage.parse(psOutput, bundlePath: "/Applications/Google Chrome Canary.app").processCount == 1)
  #expect(BrowserProcessUsage.parse(psOutput, bundlePath: "/Applications/Arc.app") == BrowserUsage())
}

@Test func browserUsageGoesThroughTheInjectedRunner() {
  nonisolated(unsafe) var asked: [String] = []
  let u = BrowserProcessUsage.sample(bundlePath: "/Applications/Brave Browser.app/") { args in asked = args; return psOutput }
  #expect(asked.first == "/bin/ps")
  #expect(u.memoryBytes == 10000 * 1024 && u.processCount == 1)
  #expect(BrowserProcessUsage.sample(bundlePath: "/Applications/Brave Browser.app") { _ in nil } == BrowserUsage())
  #expect(u.share(ofRAM: 10000 * 1024 * 4) == 0.25)
  #expect(u.share(ofRAM: 0) == 0)
}

@Test func browserKindsKnowTheirFolders() {
  #expect(BrowserKind.chrome.bundleID == "com.google.Chrome")
  #expect(BrowserKind.chrome.nativeHostsFolder == "Google/Chrome/NativeMessagingHosts")
  #expect(BrowserKind.arc.nativeHostsFolder == "Arc/User Data/NativeMessagingHosts")
  #expect(BrowserKind(bundleID: "com.brave.Browser") == .brave)
  #expect(Set(BrowserKind.allCases.map(\.bundleID)).count == BrowserKind.allCases.count)
}
