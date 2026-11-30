import Darwin
import Foundation

/// Folders Disk Map leaves out, with everything under them: the Data volume's second name for the
/// same files (`/System/Volumes/Data`), `/.nofollow`, other mounted volumes, and the Reminders store,
/// which macOS guards without Full Disk Access (reading it would make macOS ask).
public struct DiskMapRules: Sendable {
  public var paths: Set<String>
  public var prefixes: [String]

  public init(paths: Set<String> = [], prefixes: [String] = []) {
    self.paths = paths
    self.prefixes = prefixes
  }

  /// Mount points that are part of the startup disk rather than volumes of their own.
  static let notVolumes: Set<String> = ["/", "/private/var/vm", "/home", "/net"]

  public static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser, fullDiskAccess: Bool? = nil) -> DiskMapRules {
    var paths: Set<String> = ["/System/Volumes/Data", "/.nofollow"]
    paths.formUnion(mountPoints().filter { !notVolumes.contains($0) })
    if !(fullDiskAccess ?? ThreatScanner.hasFullDiskAccess(home: home)) {
      paths.insert(home.appending(path: "Library/Reminders").standardizedFileURL.path)
    }
    return DiskMapRules(paths: paths, prefixes: ["/System/Volumes/Data/", "/.nofollow/"])
  }

  static func mountPoints() -> [String] {
    var buf: UnsafeMutablePointer<statfs>?
    let n = getmntinfo(&buf, MNT_NOWAIT)
    guard n > 0, let buf else { return [] }
    return (0..<Int(n)).map { i in
      withUnsafePointer(to: buf[i].f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
    }
  }

  public func skips(_ path: String) -> Bool {
    paths.contains(path) || prefixes.contains { path.hasPrefix($0) }
  }

  /// The rules for a scan that starts at `root`: a rule that covers the root itself is dropped, so
  /// choosing a mounted drive or a folder inside a skipped place still measures it.
  public func scoped(to root: String) -> DiskMapRules {
    DiskMapRules(paths: paths.filter { !(root == $0 || root.hasPrefix($0 + "/")) }, prefixes: prefixes.filter { !root.hasPrefix($0) && root + "/" != $0 })
  }
}

/// How far a Disk Map scan has got, for the ring around its Stop button. On a volume it is the bytes
/// measured so far against the volume's used space (measured against "Used space on
/// volume" the same way); in a folder, the share of its subfolders measured.
public final class DiskMapProgress: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes: Int64 = 0
  private var done = 0
  private var jobs = 0
  /// Bytes the scan expects to find; 0 when unknown.
  public let expected: Int64

  public init(expected: Int64 = 0) { self.expected = expected }

  /// The used space of the volume at `url`, or 0 when `url` is not the top of a volume.
  public static func expectedBytes(for url: URL) -> Int64 {
    guard DiskMapWalker.isVolumeRoot(url),
          let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
          let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage else { return 0 }
    return max(0, Int64(total) - free)
  }

  func add(bytes b: Int64) { lock.withLock { bytes += b } }
  func setJobs(_ n: Int) { lock.withLock { jobs = n } }
  func finishJob() { lock.withLock { done += 1 } }

  /// 0 to 0.99 while measuring; the scan's end takes it to full.
  public var fraction: Double {
    lock.withLock {
      let f = expected > 0 ? Double(bytes) / Double(expected) : jobs > 0 ? Double(done) / Double(jobs) : 0
      return min(0.99, max(0, f))
    }
  }
}

/// Builds the Disk Map tree. The folders down to `depth` are listed first; then every folder at
/// the bottom of that tree is measured in full by up to four workers at once. Sizes are space on disk
/// (512-byte blocks), so files whose contents live only in iCloud count as nothing.
public enum DiskMapWalker {
  public static let workers = 4
  static let datalessFlag: UInt32 = 0x4000_0000    // SF_DATALESS: contents are in the cloud
  static let restrictedFlag: UInt32 = 0x0008_0000  // SF_RESTRICTED: System Integrity Protection

  final class Pending {
    let url: URL
    let isFolder: Bool
    var size: Int64
    var job: Int?
    var children: [Pending] = []
    let isProtected: Bool
    let isCloud: Bool
    init(url: URL, isFolder: Bool, size: Int64, isProtected: Bool, isCloud: Bool) {
      self.url = url; self.isFolder = isFolder; self.size = size; self.isProtected = isProtected; self.isCloud = isCloud
    }
  }

  public static func build(_ url: URL, depth: Int, rules: DiskMapRules? = nil, purgeable: Bool = true,
                           progress: DiskMapProgress? = nil,
                           isCancelled: @escaping () -> Bool = { false }) -> SizeNode {
    let rules = (rules ?? .current()).scoped(to: url.standardizedFileURL.path)
    var jobs: [Pending] = []
    let top = skeleton(url, depth: depth, rules: rules, jobs: &jobs, isCancelled: isCancelled)
    progress?.setJobs(jobs.count)
    let lock = NSLock()
    var next = 0
    DispatchQueue.concurrentPerform(iterations: max(1, min(workers, jobs.count))) { _ in
      while true {
        lock.lock(); let i = next; next += 1; lock.unlock()
        guard i < jobs.count, !isCancelled() else { return }
        let size = deepSize(jobs[i].url.standardizedFileURL.path, rules: rules, progress: progress, isCancelled: isCancelled)
        lock.lock(); jobs[i].size = size; lock.unlock()
        progress?.finishJob()
      }
    }
    var node = materialize(top)
    if purgeable, node.isFolder, isVolumeRoot(url) {
      let p = purgeableSize(volume: url)
      if p > 0 {
        node.children.append(SizeNode(url: URL(string: "sweep-purgeable:\(url.path)")!, size: p, isFolder: false, children: [], isPurgeable: true))
        node.children.sort { $0.size > $1.size }
        node = SizeNode(url: node.url, size: node.size + p, isFolder: true, children: node.children, isProtected: node.isProtected, isCloud: node.isCloud)
      }
    }
    return node
  }

  static func skeleton(_ url: URL, depth: Int, rules: DiskMapRules, jobs: inout [Pending], isCancelled: () -> Bool) -> Pending {
    var st = stat()
    let ok = lstat(url.path, &st) == 0
    let isDirEntry = ok && (st.st_mode & S_IFMT) == S_IFDIR
    let v = try? url.resourceValues(forKeys: [.isPackageKey, .isUbiquitousItemKey])
    let isFolder = isDirEntry && v?.isPackage != true
    let path = url.standardizedFileURL.path
    let flags = ok ? st.st_flags : 0
    let protected = flags & restrictedFlag != 0 || path == "/System" || path.hasPrefix("/System/")
    let cloud = flags & datalessFlag != 0 || v?.isUbiquitousItem == true
    let isFile = ok && (st.st_mode & S_IFMT) == S_IFREG
    let p = Pending(url: url, isFolder: isFolder, size: isFile ? Int64(st.st_blocks) * 512 : 0, isProtected: protected, isCloud: cloud)
    guard isDirEntry else { return p }
    if isFolder, depth > 0 {
      ScanProgress.shared.report(url)
      p.children = FileSizer.children(of: url)
        .filter { $0.lastPathComponent != ".DS_Store" && !rules.skips($0.standardizedFileURL.path) }
        .map { skeleton($0, depth: depth - 1, rules: rules, jobs: &jobs, isCancelled: isCancelled) }
    } else {
      p.job = jobs.count
      jobs.append(p)
    }
    return p
  }

  static func materialize(_ p: Pending) -> SizeNode {
    guard p.isFolder, p.job == nil else {
      return SizeNode(url: p.url, size: p.size, isFolder: p.isFolder, children: [], isProtected: p.isProtected, isCloud: p.isCloud)
    }
    let kids = p.children.map(materialize).sorted { $0.size > $1.size }
    return SizeNode(url: p.url, size: kids.reduce(0) { $0 + $1.size }, isFolder: true, children: kids, isProtected: p.isProtected, isCloud: p.isCloud)
  }

  /// Space on disk of everything under `path`, symlinks not followed, skipped folders left out.
  static func deepSize(_ path: String, rules: DiskMapRules, progress: DiskMapProgress? = nil, isCancelled: () -> Bool) -> Int64 {
    guard let c = strdup(path) else { return 0 }
    defer { free(c) }
    var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
    guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return 0 }
    defer { fts_close(fts) }
    var total: Int64 = 0
    var reported: Int64 = 0
    defer { progress?.add(bytes: total - reported) }
    var n = 0
    let checkRules = !rules.paths.isEmpty || !rules.prefixes.isEmpty
    while let e = fts_read(fts) {
      n += 1
      if n % 4096 == 0 {
        if isCancelled() { break }
        ScanProgress.shared.set(String(cString: e.pointee.fts_path))
        progress?.add(bytes: total - reported); reported = total
      }
      switch Int32(e.pointee.fts_info) {
      case FTS_D:
        if checkRules, e.pointee.fts_level > 0, rules.skips(String(cString: e.pointee.fts_path)) { fts_set(fts, e, FTS_SKIP) }
      case FTS_F, FTS_DEFAULT:
        if let s = e.pointee.fts_statp { total += Int64(s.pointee.st_blocks) * 512 }
      default:
        break
      }
    }
    return total
  }

  /// True for `/` and the top folder of other internal, non-removable volumes.
  static func isVolumeRoot(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    if path == "/" { return true }
    guard let v = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeIsEjectableKey, .volumeIsRemovableKey]),
          v.volume?.standardizedFileURL.path == path else { return false }
    return v.volumeIsEjectable != true && v.volumeIsRemovable != true
  }

  /// Space macOS can give back on its own on this volume: its own recovery estimate, which counts local
  /// Time Machine snapshots, or else the gap between the free space and the space free for important data.
  public static func purgeableSize(volume: URL) -> Int64 {
    typealias Estimate = @convention(c) (CFURL) -> UInt64
    if let lib = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY),
       let sym = dlsym(lib, "CSDiskSpaceGetRecoveryEstimate") {
      let bytes = unsafeBitCast(sym, to: Estimate.self)(volume as CFURL)
      if bytes > 0, bytes < UInt64(Int64.max) { return Int64(bytes) }
    }
    return SystemStats.purgeableBytes(volume: volume)
  }
}
