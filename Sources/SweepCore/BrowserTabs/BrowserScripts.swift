import Foundation

/// AppleScript text for Chromium browsers (Chrome's scripting dictionary: windows → tabs with `id`, `title`,
/// `URL`, `active tab`, `mode`), and the parser for what the list script returns. The app runs the scripts;
/// this file only builds and reads text, so it is tested without a browser.
public enum BrowserScripts {
  /// Record and field separators in the list script's output (ASCII RS and US never occur in an address).
  static let recordSeparator: Character = "\u{1E}"
  static let fieldSeparator: Character = "\u{1F}"

  /// Where a tab lives in script terms: the window's and the tab's `id` as AppleScript literals.
  public struct Ref: Hashable, Sendable {
    public let window: String
    public let tab: String
  }

  /// Lists every tab of every window in one call per window property (3 Apple events a window, not 3 a tab).
  /// Output: one record per tab, `windowID US windowIndex US tabID US active US mode US URL US title RS`.
  public static func list(bundleID: String) -> String {
    """
    set RS to character id 30
    set US to character id 31
    set out to ""
    tell application id \(literal(bundleID))
      set wi to 0
      repeat with w in (every window)
        set wi to wi + 1
        set wid to id of w
        set m to "normal"
        try
          set m to (mode of w) as text
        end try
        set aid to missing value
        try
          set aid to id of active tab of w
        end try
        set ids to id of every tab of w
        -- AppleScript names ignore case: these must not reuse RS or US (a list named `us` replaced the separator).
        set tabURLs to URL of every tab of w
        set tabTitles to title of every tab of w
        repeat with k from 1 to count of ids
          set t to item k of ids
          set out to out & (wid as text) & US & (wi as text) & US & (t as text) & US & ((t = aid) as text) & US & m & US & (item k of tabURLs as text) & US & (item k of tabTitles as text) & RS
        end repeat
      end repeat
    end tell
    return out
    """
  }

  /// Closes the given tabs; tabs that are already gone are skipped. Returns how many closed.
  public static func close(bundleID: String, _ refs: [Ref]) -> String {
    let lines = refs.map { r in
      """
          try
            close (tab id \(r.tab) of window id \(r.window))
            set n to n + 1
          end try
      """
    }
    return """
    set n to 0
    tell application id \(literal(bundleID))
    \(lines.joined(separator: "\n"))
    end tell
    return n
    """
  }

  /// Brings the tab's window to the front, selects the tab and activates the browser.
  public static func focus(bundleID: String, _ r: Ref) -> String {
    """
    tell application id \(literal(bundleID))
      set w to window id \(r.window)
      set i to 0
      set found to 0
      repeat with t in (every tab of w)
        set i to i + 1
        if (id of t) = \(r.tab) then set found to i
      end repeat
      if found > 0 then
        try
          set active tab index of w to found
        on error
          try
            tell tab found of w to select
          end try
        end try
      end if
      set index of w to 1
      activate
    end tell
    """
  }

  /// A script literal for an id or text: digits stay a number, anything else is a quoted, escaped string.
  public static func literal(_ s: String) -> String {
    if !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }) { return s }
    let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
      .filter { $0 != "\n" && $0 != "\r" }
    return "\"\(escaped)\""
  }

  /// Reads the list script's output. Numeric ids become the tab's id; text ids (Arc) get a stable number from
  /// `numbering`, which the caller keeps so actions can find the script id again.
  public static func parse(_ text: String, browser: BrowserKind, numbering: inout [String: Int]) -> [(tab: BrowserTab, ref: Ref)] {
    func number(_ raw: String) -> Int {
      if let n = Int(raw) { return n }
      if let d = Double(raw), d.rounded() == d, abs(d) < 9e15 { return Int(d) }
      if let n = numbering[raw] { return n }
      let n = -(numbering.count + 1)   // negative: never collides with a browser's own numbers
      numbering[raw] = n
      return n
    }
    var out: [(BrowserTab, Ref)] = []
    for record in text.split(separator: recordSeparator, omittingEmptySubsequences: true) {
      let f = record.split(separator: fieldSeparator, maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
      guard f.count == 7, let wi = Int(f[1]) else { continue }
      let wid = f[0], tid = f[2]
      guard !wid.isEmpty, !tid.isEmpty else { continue }
      var title = f[6]
      if title == "missing value" { title = "" }
      let url = f[5] == "missing value" ? "" : f[5]
      let tab = BrowserTab(browser: browser, windowID: number(wid), windowIndex: wi, tabID: number(tid),
                           title: title, url: url, active: f[3] == "true", incognito: f[4] == "incognito")
      out.append((tab, Ref(window: literal(wid), tab: literal(tid))))
    }
    return out
  }
}
