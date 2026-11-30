import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

public enum FileKind: String, CaseIterable, Sendable {
  case document = "Documents", image = "Images", video = "Videos", audio = "Audio", archive = "Archives", app = "Apps", other = "Other"

  static let map: [String: FileKind] = {
    var m: [String: FileKind] = [:]
    for e in ["pdf", "doc", "docx", "pages", "key", "numbers", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "md", "csv", "epub"] { m[e] = .document }
    for e in ["jpg", "jpeg", "png", "heic", "gif", "tif", "tiff", "raw", "dng", "cr2", "nef", "psd", "webp", "svg"] { m[e] = .image }
    for e in ["mov", "mp4", "m4v", "avi", "mkv", "webm", "braw", "mxf"] { m[e] = .video }
    for e in ["mp3", "wav", "aiff", "aif", "m4a", "flac", "aac", "caf"] { m[e] = .audio }
    for e in ["zip", "dmg", "pkg", "tar", "gz", "tgz", "rar", "7z", "xz", "iso", "xip"] { m[e] = .archive }
    m["app"] = .app
    return m
  }()

  public static func of(_ url: URL) -> FileKind { map[url.pathExtension.lowercased()] ?? .other }

  public var symbol: String {
    switch self {
    case .document: "doc.richtext"
    case .image: "photo"
    case .video: "film"
    case .audio: "waveform"
    case .archive: "shippingbox"
    case .app: "app.dashed"
    case .other: "doc"
    }
  }
}

public enum AgeBucket: String, CaseIterable, Sendable {
  case lastWeek = "This week", overAWeek = "Over a week", overAMonth = "Over a month", overSixMonths = "Over 6 months", overAYear = "Over a year"

  public static func of(_ date: Date?, now: Date = Date()) -> AgeBucket {
    guard let date else { return .overAYear }
    let days = now.timeIntervalSince(date) / 86400
    switch days {
    case ..<7: return .lastWeek
    case ..<30: return .overAWeek
    case ..<182: return .overAMonth
    case ..<365: return .overSixMonths
    default: return .overAYear
    }
  }
}

/// Folders and files the Duplicates & Clutter tools never look at: hidden items, ~/Library, the Music library,
/// developer and system file types, source-control and build folders, and the Photos library package.
public enum ClutterRules {
  public static let skippedExtensions: Set<String> = [
    "lproj", "a", "so", "h", "pch", "c", "hpp", "h++", "cpp", "c++", "m", "swift", "java", "class", "idea", "py", "rb", "php", "css", "js",
    "json", "jar", "lib", "dylib", "dll", "ocx", "pth", "db", "rpl", "hds", "info", "def", "properties", "proofingtool", "bup", "ar", "tmp",
    "hg", "vsd", "xsd", "xslt", "xsl", "entitlements", "xcconfig", "sparsebundle", "dsym", "cer", "crt", "applescript", "version", "asset",
    "prefab", "unity", "html", "scss", "sh", "bash", "scala", "sc", "cs", "cake", "coffee", "cshtml", "csx", "ts", "vim", "vue", "plist",
    "yml", "yaml", "gradle", "md", "ruby", "gemfile", "gem", "sql", "photoslibrary", "musiclibrary", "framework", "xcassets",
  ]
  static let skippedNames = try! NSRegularExpression(
    pattern: #"^(\.git|\.svn|\.trash|\.ds_store|credits.?|infoplist.?|web-inf.?|licen[cs]e.?|node_modules|bower_components|gems|framework|build|backups\.backupdb|gemini duplicates)$"#,
    options: [.caseInsensitive])
  static let skippedPrefixes = ["Library", "Music/iTunes"]

  /// True when `url` (inside `root`) should be left out, along with everything under it.
  public static func skips(_ url: URL, root: URL, buildFolders: Bool = true) -> Bool {
    let name = url.lastPathComponent
    if !buildFolders, name.lowercased() == "build", (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return false }
    if name.hasPrefix(".") { return true }
    if skippedExtensions.contains(url.pathExtension.lowercased()) { return true }
    let stem = url.deletingPathExtension().lastPathComponent
    for n in Set([name, stem]) where skippedNames.firstMatch(in: n, range: NSRange(n.startIndex..., in: n)) != nil { return true }
    let path = url.standardizedFileURL.path, base = root.standardizedFileURL.path
    return skippedPrefixes.contains { path == base + "/" + $0 || path.hasPrefix(base + "/" + $0 + "/") }
  }

  /// Visits every regular file and every package (as one item, never its inside) under `root`.
  /// `buildFolders: false` looks inside folders named build (Duplicates does; Large & Old does not).
  static func walk(root: URL, keys: [URLResourceKey], buildFolders: Bool = true, isCancelled: () -> Bool, visit: (URL, URLResourceValues) -> Void) {
    let all = Set(keys + [.isDirectoryKey, .isPackageKey, .isRegularFileKey])
    guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(all), options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return }
    for case let url as URL in e {
      ScanProgress.shared.report(url)
      if isCancelled() { return }
      guard let v = try? url.resourceValues(forKeys: all) else { continue }
      // Only call skipDescendants on a folder: after a file it skips the rest of the parent folder.
      if skips(url, root: root, buildFolders: buildFolders) { if v.isDirectory == true { e.skipDescendants() }; continue }
      if v.isDirectory == true {
        guard v.isPackage == true else { continue }
        e.skipDescendants()
      } else if v.isRegularFile != true { continue }
      visit(url, v)
    }
  }
}

/// Large files anywhere in the scan folder: size alone qualifies (50 MB by default) and
/// packages count as one item. `olderThan` optionally keeps only files last opened before that date.
public struct LargeOldFinder: Sendable {
  public let minSize: Int64
  public let olderThan: Date?

  public init(minSize: Int64 = 50 << 20, olderThan: Date? = nil) {
    self.minSize = minSize
    self.olderThan = olderThan
  }

  public func scan(root: URL, now: Date = Date(), isCancelled: @escaping () -> Bool = { false }) -> [ScanItem] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .contentAccessDateKey, .totalFileAllocatedSizeKey, .fileSizeKey]
    var out: [ScanItem] = []
    ClutterRules.walk(root: root, keys: keys, isCancelled: isCancelled) { url, v in
      let size = v.isPackage == true ? FileSizer.size(of: url) : Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
      // Applications are kept out of Large Files (a 321 MB app in ~/Applications
      // was not listed); they belong to the Uninstaller.
      guard size >= minSize, url.pathExtension.lowercased() != "app" else { return }
      let lastUse = max(v.contentAccessDate ?? .distantPast, v.contentModificationDate ?? .distantPast)
      if let olderThan, lastUse >= olderThan { return }
      out.append(ScanItem(url: url, size: size, category: FileKind.of(url).rawValue, modified: v.contentModificationDate, accessed: v.contentAccessDate,
                          note: "Last opened: \(AgeBucket.of(lastUse, now: now).rawValue.lowercased())"))
    }
    return out.sorted { $0.size > $1.size }
  }
}

/// Byte-identical files and packages (an app counts as one item, hashed over its sorted contents),
/// grouped by size, then a 64 KB head hash, then a full SHA-256. 100 KB minimum by default.
public struct DuplicateFinder: Sendable {
  public let minSize: Int64
  public init(minSize: Int64 = 100 << 10) { self.minSize = minSize }

  public func scan(roots: [URL], isCancelled: @escaping () -> Bool = { false }) -> [[ScanItem]] {
    var bySize: [Int64: [URL]] = [:]
    var packages = Set<URL>()
    for root in roots {
      ClutterRules.walk(root: root, keys: [.fileSizeKey], buildFolders: false, isCancelled: isCancelled) { url, v in
        let isPackage = v.isPackage == true
        let s = isPackage ? Self.logicalSize(url) : Int64(v.fileSize ?? 0)
        guard s >= minSize else { return }
        if isPackage { packages.insert(url) }
        bySize[s, default: []].append(url)
      }
      if isCancelled() { return [] }
    }
    func digest(_ url: URL, head: Bool) -> String {
      packages.contains(url) ? (head ? "package" : packageHash(url)) : hash(url, limit: head ? 65536 : nil)
    }
    var groups: [[ScanItem]] = []
    for (size, urls) in bySize where urls.count > 1 {
      if isCancelled() { return [] }
      for sameHead in Dictionary(grouping: urls, by: { digest($0, head: true) }).values where sameHead.count > 1 {
        for same in Dictionary(grouping: sameHead, by: { digest($0, head: false) }).values where same.count > 1 {
          let items = same.map { url -> ScanItem in
            let d = FileSizer.dates(url)
            return ScanItem(url: url, size: size, category: FileKind.of(url).rawValue, modified: d.modified, accessed: d.accessed)
          }.sorted { ($0.modified ?? .distantPast, $0.url.path) < ($1.modified ?? .distantPast, $1.url.path) }
          groups.append(items)
        }
      }
    }
    return groups.sorted { $0[0].size * Int64($0.count - 1) > $1[0].size * Int64($1.count - 1) }
  }

  static func contents(_ pkg: URL) -> [(rel: String, url: URL)] {
    guard let e = FileManager.default.enumerator(at: pkg, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [], errorHandler: { _, _ in true }) else { return [] }
    let base = pkg.standardizedFileURL.path
    var out: [(String, URL)] = []
    for case let u as URL in e {
      let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard v?.isRegularFile == true || v?.isSymbolicLink == true else { continue }
      out.append((String(u.standardizedFileURL.path.dropFirst(base.count)), u))
    }
    return out.sorted { $0.0 < $1.0 }
  }

  static func logicalSize(_ pkg: URL) -> Int64 {
    contents(pkg).reduce(0) { $0 + Int64((try? $1.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
  }

  /// Order-independent of the file system: relative path plus content hash of every file, sorted by path.
  func packageHash(_ pkg: URL) -> String {
    var hasher = SHA256()
    for (rel, url) in Self.contents(pkg) {
      hasher.update(data: Data(rel.utf8)); hasher.update(data: Data([0]))
      if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
        hasher.update(data: Data(("->" + dest).utf8))
      } else {
        hasher.update(data: Data(hash(url, limit: nil).utf8))
      }
      hasher.update(data: Data([0]))
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  func hash(_ url: URL, limit: Int?) -> String {
    guard let h = try? FileHandle(forReadingFrom: url) else { return UUID().uuidString }
    defer { try? h.close() }
    var hasher = SHA256()
    var read = 0
    while true {
      let chunk = (try? h.read(upToCount: 1 << 20)) ?? nil
      guard let chunk, !chunk.isEmpty else { break }
      let take = limit.map { min(chunk.count, $0 - read) } ?? chunk.count
      hasher.update(data: chunk.prefix(take))
      read += take
      if let limit, read >= limit { break }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
