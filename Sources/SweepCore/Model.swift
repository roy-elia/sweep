import Foundation

/// One file or folder a scan found, with the bytes it would free.
public struct ScanItem: Identifiable, Hashable, Sendable {
  public var id: URL { url }
  public let url: URL
  public let size: Int64
  public let category: String
  public let modified: Date?
  public let accessed: Date?
  public let note: String?
  /// How many records this item stands for (cookies of a site, rows of a history database). 1 for a file.
  public let count: Int
  /// Why this item cannot be removed, shown instead of a checkbox. nil when it can.
  public let locked: String?
  /// Longer text for the detail pane (an update's release notes).
  public let info: String?

  public init(url: URL, size: Int64, category: String, modified: Date? = nil, accessed: Date? = nil, note: String? = nil,
              count: Int = 1, locked: String? = nil, info: String? = nil) {
    self.count = count
    self.info = info
    self.locked = locked
    self.url = url
    self.size = size
    self.category = category
    self.modified = modified
    self.accessed = accessed
    self.note = note
  }

  public var name: String { url.lastPathComponent }
}

/// Items of one category, e.g. "User Caches".
public struct ScanGroup: Identifiable, Hashable, Sendable {
  public var id: String { title }
  public let title: String
  public let symbol: String
  public let detail: String
  public var items: [ScanItem]
  public var size: Int64 { items.reduce(0) { $0 + $1.size } }
  /// Records in the group (sum of item counts).
  public var records: Int { items.reduce(0) { $0 + $1.count } }

  public init(title: String, symbol: String, detail: String, items: [ScanItem]) {
    self.title = title
    self.symbol = symbol
    self.detail = detail
    self.items = items
  }
}

public enum ByteFormat {
  /// Sizes use decimal units and three significant digits at most ("114 GB", "21.6 GB", "4.9 MB",
  /// "957 MB", "0 KB"), never "36.07 GB" as `ByteCountFormatter` gives.
  public static func string(_ bytes: Int64) -> String {
    if bytes <= 0 { return "0 KB" }
    let units = ["KB", "MB", "GB", "TB", "PB"]
    var v = Double(bytes) / 1000
    var u = 0
    while v >= 999.5 && u < units.count - 1 { v /= 1000; u += 1 }
    if v < 1 { return "1 KB" }
    let text: String
    if v >= 99.95 { text = String(format: "%.0f", v) }
    else {
      let one = String(format: "%.1f", v)
      text = one.hasSuffix(".0") ? String(one.dropLast(2)) : one
    }
    return "\(text) \(units[u])"
  }
}

/// The folders a scan looks in. Tests point this at a temporary folder.
public struct Locations: Sendable {
  public var home: URL
  public var applicationFolders: [URL]
  public var systemLaunchFolders: [URL]
  /// /Library, for system-wide caches and logs. nil skips them (tests, self-test).
  public var systemLibrary: URL?
  /// /private/var/log. nil skips it.
  public var systemLogs: URL?
  /// The per-user cache folder macOS keeps under /var/folders (DARWIN_USER_CACHE_DIR). nil skips it.
  public var userCacheDir: URL?

  public init(home: URL, applicationFolders: [URL], systemLaunchFolders: [URL],
              systemLibrary: URL? = nil, systemLogs: URL? = nil, userCacheDir: URL? = nil) {
    self.home = home
    self.applicationFolders = applicationFolders
    self.systemLaunchFolders = systemLaunchFolders
    self.systemLibrary = systemLibrary
    self.systemLogs = systemLogs
    self.userCacheDir = userCacheDir
  }

  public static var current: Locations {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return Locations(
      home: home,
      applicationFolders: [URL(fileURLWithPath: "/Applications"), home.appending(path: "Applications")],
      systemLaunchFolders: [URL(fileURLWithPath: "/Library/LaunchAgents"), URL(fileURLWithPath: "/Library/LaunchDaemons")],
      systemLibrary: URL(fileURLWithPath: "/Library"),
      systemLogs: URL(fileURLWithPath: "/private/var/log"),
      userCacheDir: darwinUserCacheDir
    )
  }

  /// The folder confstr(_CS_DARWIN_USER_CACHE_DIR) names, e.g. /var/folders/xx/yyyy/C.
  public static var darwinUserCacheDir: URL? {
    var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 else { return nil }
    let path = String(cString: buf)
    return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
  }

  public var library: URL { home.appending(path: "Library") }
  public func lib(_ path: String) -> URL { library.appending(path: path) }
}

/// Short record counts the way the cards show them: 950, 4.3K, 26K, 213.4K, 1.2M.
public enum RecordFormat {
  public static func short(_ n: Int) -> String {
    func dec(_ v: Double, _ unit: String) -> String {
      let t = (v * 10).rounded(.down) / 10
      return (t == t.rounded() ? String(Int(t)) : String(format: "%.1f", t)) + unit
    }
    switch n {
    case ..<1000: return "\(n)"
    case ..<10_000: return dec(Double(n) / 1000, "K")
    case ..<100_000: return "\(n / 1000)K"
    case ..<1_000_000: return dec(Double(n) / 1000, "K")
    default: return dec(Double(n) / 1_000_000, "M")
    }
  }
}
