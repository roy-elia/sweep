import Foundation

/// Browsers whose tabs Sweep can list. All of them are Chromium browsers with Chrome's scripting dictionary
/// (windows → tabs with `id`, `title`, `URL`) and Chrome's native messaging folders.
public enum BrowserKind: String, CaseIterable, Codable, Sendable, Comparable {
  case chrome, brave, edge, arc, vivaldi, chromium

  public var title: String {
    switch self {
    case .chrome: "Google Chrome"
    case .brave: "Brave Browser"
    case .edge: "Microsoft Edge"
    case .arc: "Arc"
    case .vivaldi: "Vivaldi"
    case .chromium: "Chromium"
    }
  }

  public var bundleID: String {
    switch self {
    case .chrome: "com.google.Chrome"
    case .brave: "com.brave.Browser"
    case .edge: "com.microsoft.edgemac"
    case .arc: "company.thebrowser.Browser"
    case .vivaldi: "com.vivaldi.Vivaldi"
    case .chromium: "org.chromium.Chromium"
    }
  }

  public init?(bundleID: String) {
    guard let k = Self.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
    self = k
  }

  /// The browser's own folder under `~/Library/Application Support`. Sweep never creates it.
  public var supportFolder: String {
    switch self {
    case .chrome: "Google/Chrome"
    case .brave: "BraveSoftware/Brave-Browser"
    case .edge: "Microsoft Edge"
    case .arc: "Arc/User Data"
    case .vivaldi: "Vivaldi"
    case .chromium: "Chromium"
    }
  }

  /// Where the browser looks for native messaging host manifests (user level), under Application Support.
  public var nativeHostsFolder: String { supportFolder + "/NativeMessagingHosts" }

  public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// One open tab, as the browser's scripting interface or Sweep's extension reported it.
public struct BrowserTab: Identifiable, Hashable, Codable, Sendable {
  public var browser: BrowserKind
  public var windowID: Int
  /// Front-to-back position of the window (1 = frontmost), when known.
  public var windowIndex: Int?
  public var tabID: Int
  public var title: String
  public var url: String
  /// When the tab was first seen open. Only the extension knows this; the scripting interface does not.
  public var openedAt: Date?
  public var lastAccessed: Date?
  /// The selected tab of its window.
  public var active: Bool
  public var pinned: Bool
  /// Discarded by the browser (Sweep's "paused"): it keeps its place but holds no memory until clicked.
  public var paused: Bool
  public var audible: Bool
  public var incognito: Bool

  public init(browser: BrowserKind, windowID: Int, windowIndex: Int? = nil, tabID: Int, title: String, url: String,
              openedAt: Date? = nil, lastAccessed: Date? = nil, active: Bool = false, pinned: Bool = false,
              paused: Bool = false, audible: Bool = false, incognito: Bool = false) {
    self.browser = browser; self.windowID = windowID; self.windowIndex = windowIndex; self.tabID = tabID
    self.title = title; self.url = url; self.openedAt = openedAt; self.lastAccessed = lastAccessed
    self.active = active; self.pinned = pinned; self.paused = paused; self.audible = audible; self.incognito = incognito
  }

  /// Unique within a browser session (Chromium never reuses a tab id until it restarts).
  public var id: String { "\(browser.rawValue):\(tabID)" }

  /// The host without `www.`; `chrome://settings` style pages keep their scheme; local files are "Files".
  public var site: String {
    guard let u = URL(string: url), let scheme = u.scheme?.lowercased() else { return url.isEmpty ? "" : url }
    if scheme == "file" { return "Files" }
    guard let host = u.host, !host.isEmpty else { return url }
    if scheme == "http" || scheme == "https" { return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
    return "\(scheme)://\(host)"
  }

  /// Seconds the tab has been open, when that is known.
  public func age(now: Date = Date()) -> TimeInterval? { openedAt.map { max(0, now.timeIntervalSince($0)) } }
}

/// How long a tab must have been open to count as old: 6 hours, 1 day, 3 days, or 1 to 365 days.
public enum OldTabLimit: Hashable, Sendable, CaseIterable, RawRepresentable {
  case sixHours, oneDay, threeDays, days(Int)

  public static let allCases: [OldTabLimit] = [.sixHours, .oneDay, .threeDays]
  public static let standard = OldTabLimit.oneDay

  public init?(rawValue: String) {
    switch rawValue {
    case "6h": self = .sixHours
    case "1d": self = .oneDay
    case "3d": self = .threeDays
    default:
      guard rawValue.hasSuffix("d"), let n = Int(rawValue.dropLast()) else { return nil }
      self = .days(n)
    }
  }

  public var rawValue: String {
    switch normalized {
    case .sixHours: "6h"
    case .oneDay: "1d"
    case .threeDays: "3d"
    case .days(let n): "\(n)d"
    }
  }

  /// `.days(1)` and `.oneDay` are the same limit; custom days are kept within 1…365.
  public var normalized: OldTabLimit {
    guard case .days(let n) = self else { return self }
    let d = min(365, max(1, n))
    return d == 1 ? .oneDay : d == 3 ? .threeDays : .days(d)
  }

  public var seconds: TimeInterval {
    switch normalized {
    case .sixHours: 6 * 3600
    case .oneDay: 86400
    case .threeDays: 3 * 86400
    case .days(let n): TimeInterval(n) * 86400
    }
  }

  public var title: String {
    switch normalized {
    case .sixHours: "6 hours"
    case .oneDay: "1 day"
    case .threeDays: "3 days"
    case .days(let n): "\(n) days"
    }
  }

  public static func == (a: Self, b: Self) -> Bool { a.seconds == b.seconds }
  public func hash(into h: inout Hasher) { h.combine(seconds) }
}

public enum TabSort: String, CaseIterable, Sendable { case window = "Window", title = "Title", site = "Site", age = "Open Time" }
public enum TabGrouping: String, CaseIterable, Sendable { case none = "None", window = "Window", site = "Site" }

/// Copies of one address in one browser: the newest stays, the rest can go.
public struct DuplicateTabGroup: Identifiable, Hashable, Sendable {
  public let keep: BrowserTab
  public let close: [BrowserTab]
  public var id: String { keep.id }
  public var url: String { keep.url }
}

public struct TabGroup: Identifiable, Hashable, Sendable {
  public let id: String
  public let title: String
  public let tabs: [BrowserTab]
}

/// Pure tab logic: duplicates, old tabs, search, sort and grouping. Nothing here talks to a browser.
public enum BrowserTabLogic {
  /// Newer first: the later open time when both are known, otherwise the higher tab id (Chromium counts up).
  static func newer(_ a: BrowserTab, _ b: BrowserTab) -> Bool {
    if let x = a.openedAt, let y = b.openedAt, x != y { return x > y }
    return a.tabID > b.tabID
  }

  /// Tabs with exactly the same address (query included) in the same browser, across its windows.
  public static func duplicates(_ tabs: [BrowserTab]) -> [DuplicateTabGroup] {
    var order: [String] = []
    var byKey: [String: [BrowserTab]] = [:]
    for t in tabs where !t.url.isEmpty && !t.incognito {
      let k = "\(t.browser.rawValue)\n\(t.url)"
      if byKey[k] == nil { order.append(k) }
      byKey[k, default: []].append(t)
    }
    return order.compactMap { k in
      let copies = byKey[k]!
      guard copies.count > 1 else { return nil }
      let sorted = copies.sorted(by: newer)
      return DuplicateTabGroup(keep: sorted[0], close: Array(sorted.dropFirst()))
    }
  }

  /// What "Close Duplicates" closes: every copy but the newest, never a pinned tab.
  public static func duplicatesToClose(_ tabs: [BrowserTab]) -> [BrowserTab] {
    duplicates(tabs).flatMap { $0.close.filter { !$0.pinned } }
  }

  /// Tabs open longer than the limit. A tab whose open time is unknown is never old; pinned tabs and the
  /// tab in front of each window are left alone.
  public static func oldTabs(_ tabs: [BrowserTab], limit: OldTabLimit, now: Date = Date()) -> [BrowserTab] {
    tabs.filter { t in
      guard !t.pinned, !t.active, let age = t.age(now: now) else { return false }
      return age > limit.seconds
    }
  }

  /// True when at least one tab has a known open time (the extension is connected).
  public static func agesKnown(_ tabs: [BrowserTab]) -> Bool { tabs.contains { $0.openedAt != nil } }

  public static func search(_ tabs: [BrowserTab], _ query: String) -> [BrowserTab] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return tabs }
    return tabs.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.url.localizedCaseInsensitiveContains(q) }
  }

  static func windowKey(_ t: BrowserTab) -> (BrowserKind, Int) { (t.browser, t.windowIndex ?? t.windowID) }

  public static func sort(_ tabs: [BrowserTab], by sort: TabSort) -> [BrowserTab] {
    let indexed = Array(tabs.enumerated())
    func byWindow(_ a: (offset: Int, element: BrowserTab), _ b: (offset: Int, element: BrowserTab)) -> Bool {
      let ka = windowKey(a.element), kb = windowKey(b.element)
      if ka.0 != kb.0 { return ka.0 < kb.0 }
      if ka.1 != kb.1 { return ka.1 < kb.1 }
      return a.offset < b.offset
    }
    let sorted: [(offset: Int, element: BrowserTab)]
    switch sort {
    case .window: sorted = indexed.sorted(by: byWindow)
    case .title:
      sorted = indexed.sorted { a, b in
        let c = a.element.title.localizedCaseInsensitiveCompare(b.element.title)
        return c == .orderedSame ? a.offset < b.offset : c == .orderedAscending
      }
    case .site:
      sorted = indexed.sorted { a, b in
        let c = a.element.site.localizedCaseInsensitiveCompare(b.element.site)
        return c == .orderedSame ? a.offset < b.offset : c == .orderedAscending
      }
    case .age:
      sorted = indexed.sorted { a, b in
        switch (a.element.openedAt, b.element.openedAt) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.offset < b.offset
        }
      }
    }
    return sorted.map(\.element)
  }

  /// Groups in a stable order: windows front to back per browser ("Google Chrome · Window 1"), or sites by name.
  public static func group(_ tabs: [BrowserTab], by grouping: TabGrouping) -> [TabGroup] {
    guard !tabs.isEmpty else { return [] }
    switch grouping {
    case .none:
      return [TabGroup(id: "all", title: "All Tabs", tabs: tabs)]
    case .window:
      var keys: [String] = []
      var groups: [String: [BrowserTab]] = [:]
      var sortKey: [String: (BrowserKind, Int)] = [:]
      for t in tabs {
        let k = "\(t.browser.rawValue):\(t.windowID)"
        if groups[k] == nil { keys.append(k); sortKey[k] = windowKey(t) }
        groups[k, default: []].append(t)
      }
      let ordered = keys.sorted { a, b in
        let x = sortKey[a]!, y = sortKey[b]!
        return x.0 != y.0 ? x.0 < y.0 : x.1 < y.1
      }
      var number: [BrowserKind: Int] = [:]
      return ordered.map { k in
        let b = sortKey[k]!.0
        number[b, default: 0] += 1
        return TabGroup(id: "window:\(k)", title: "\(b.title) · Window \(number[b]!)", tabs: groups[k]!)
      }
    case .site:
      var groups: [String: [BrowserTab]] = [:]
      for t in tabs { groups[t.site, default: []].append(t) }
      return groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        .map { TabGroup(id: "site:\($0)", title: $0.isEmpty ? "No Address" : $0, tabs: groups[$0]!) }
    }
  }
}
