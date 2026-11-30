import CoreServices
import Foundation

/// Disk images (.dmg and other UDIF images) left in the home folder or /Applications, found with
/// Spotlight. Images inside Dropbox folders are left out. Sizes are the space they take on disk.
/// Nothing is selected for you: an installer you keep on purpose looks the same as one you forgot.
public struct DiskImageScanner: Sendable {
  public let home: URL
  public let roots: [URL]

  public init(home: URL, applications: URL = URL(fileURLWithPath: "/Applications")) {
    self.home = home
    roots = [home, applications]
  }

  public static let query = #"(kMDItemContentTypeTree == "com.apple.disk-image-udif") || (kMDItemFSName == "*.dmg"c)"#

  public func scan() -> [ScanItem] {
    let found = Self.spotlight(query: Self.query, scopes: roots)
    return items(from: found)
  }

  /// Turns Spotlight hits into items: inside a scan root, still there, not in Dropbox, one per path.
  func items(from hits: [(path: String, physical: Int64?)]) -> [ScanItem] {
    let dropbox = Self.dropboxFolders(home: home).map { $0.standardizedFileURL.path }
    let bases = roots.map { $0.standardizedFileURL.path }
    var seen = Set<String>()
    var out: [ScanItem] = []
    for h in hits {
      let url = URL(fileURLWithPath: h.path).standardizedFileURL
      let p = url.path
      guard bases.contains(where: { p.hasPrefix($0 + "/") }), !dropbox.contains(where: { p == $0 || p.hasPrefix($0 + "/") }),
            !p.contains("/.Trash/"), seen.insert(p).inserted, FileManager.default.fileExists(atPath: p) else { continue }
      let size = h.physical.flatMap { $0 > 0 ? $0 : nil } ?? FileSizer.size(of: url)
      guard size > 0 else { continue }
      let d = FileSizer.dates(url)
      out.append(ScanItem(url: url, size: size, category: "Disk Images", modified: d.modified, accessed: d.accessed))
    }
    return out.sorted { $0.size > $1.size }
  }

  /// Dropbox account folders: from Dropbox's own info.json, plus the usual places.
  public static func dropboxFolders(home: URL) -> [URL] {
    var out = [home.appending(path: "Dropbox")]
    if let d = try? Data(contentsOf: home.appending(path: ".dropbox/info.json")),
       let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
      for case let acct as [String: Any] in j.values { if let p = acct["path"] as? String { out.append(URL(fileURLWithPath: p)) } }
    }
    let cloud = home.appending(path: "Library/CloudStorage")
    for u in (try? FileManager.default.contentsOfDirectory(at: cloud, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix("Dropbox") {
      out.append(u)
    }
    if let names = try? FileManager.default.contentsOfDirectory(atPath: home.path) {
      for n in names where n.hasPrefix("Dropbox (") { out.append(home.appending(path: n)) }
    }
    return out
  }

  static let physicalSize = "kMDItemPhysicalSize" as CFString

  /// Runs a Spotlight query to the end and returns each hit's path and physical size.
  static func spotlight(query: String, scopes: [URL]) -> [(path: String, physical: Int64?)] {
    guard let q = MDQueryCreate(kCFAllocatorDefault, query as CFString, [kMDItemPath, Self.physicalSize] as CFArray, nil) else { return [] }
    MDQuerySetSearchScope(q, scopes.map(\.path) as CFArray, 0)
    guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
    defer { MDQueryStop(q) }
    var out: [(String, Int64?)] = []
    for i in 0..<MDQueryGetResultCount(q) {
      guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }
      let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
      guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
      let size = (MDItemCopyAttribute(item, Self.physicalSize) as? NSNumber)?.int64Value
      out.append((path, size))
    }
    return out
  }
}
