import Foundation
import CoreServices

/// Measures allocated size on disk. Follows no symlinks; unreadable items count as 0.
public enum FileSizer {
  static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]

  public static func size(of url: URL, isCancelled: () -> Bool = { false }) -> Int64 {
    guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
    if values.isSymbolicLink == true { return 0 }
    if values.isDirectory != true { return fileSize(values) }
    let key = url.resolvingSymlinksInPath().standardizedFileURL.path
    let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    if let hit = ScanSession.shared.size(key, modified: modified) { return hit }
    var cancelled = false
    let total = walk(url) { if isCancelled() { cancelled = true }; return cancelled }
    if !cancelled { ScanSession.shared.remember(key, total, modified: modified) }
    return total
  }

  private static func walk(_ url: URL, isCancelled: () -> Bool) -> Int64 {
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return 0 }
    var total: Int64 = 0
    var n = 0
    for case let child as URL in e {
      n += 1
      if n % 2048 == 0, isCancelled() { break }
      ScanProgress.shared.report(child)
      guard let v = try? child.resourceValues(forKeys: Set(keys)), v.isDirectory != true, v.isSymbolicLink != true else { continue }
      total += fileSize(v)
    }
    return total
  }

  static func fileSize(_ v: URLResourceValues) -> Int64 {
    Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
  }

  /// Immediate children of a folder, hidden ones included, or [] if unreadable.
  public static func children(of url: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [])) ?? []
  }

  public static func dates(_ url: URL) -> (modified: Date?, accessed: Date?) {
    let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .contentAccessDateKey])
    return (v?.contentModificationDate, v?.contentAccessDate)
  }
}

/// Folder sizes and app lists measured during one scan, so the tools of a module that look at the same
/// folders (Applications sizes every app and its support files three times) measure them once. Folder sizes are
/// also kept between scans: a scan starts from the last one's
/// sizes minus every folder macOS's file-system event history says changed since (and any whose own date moved).
/// Off outside a scan; a clean forgets everything.
public final class ScanSession: @unchecked Sendable {
  public static let shared = ScanSession(store: ScanSession.defaultStore)
  /// Where sizes are kept between scans; nil keeps them only for one scan (tests).
  let store: URL?
  private let lock = NSLock()
  private var depth = 0
  private var sizes: [String: Entry] = [:]
  private var values: [String: Any] = [:]
  private var startEvent: UInt64 = 0

  struct Entry: Codable { var size: Int64; var modified: Double }
  struct Saved: Codable { var event: UInt64; var sizes: [String: Entry] }

  /// Only the app keeps sizes between scans; the self-test and the tests measure afresh.
  static var defaultStore: URL? {
    guard Bundle.main.bundleIdentifier == "local.sweep" else { return nil }
    return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appending(path: "local.sweep/folder-sizes.json")
  }

  init(store: URL?) { self.store = store }

  public func begin() {
    let first = lock.withLock { depth += 1; return depth == 1 }
    guard first else { return }
    let now = FSEventsGetCurrentEventId()
    let kept = loadKept()
    lock.withLock { startEvent = now; sizes = kept }
  }

  public func end() {
    let last: (UInt64, [String: Entry])? = lock.withLock {
      depth = max(0, depth - 1)
      guard depth == 0 else { return nil }
      defer { sizes = [:]; values = [:] }
      return (startEvent, sizes)
    }
    if let (event, kept) = last { save(Saved(event: event, sizes: kept)) }
  }

  /// Something changed on disk (a clean): forget what was measured, now and between scans.
  public func invalidate() {
    lock.withLock { sizes = [:]; values = [:] }
    if let store { try? FileManager.default.removeItem(at: store) }
  }

  func size(_ path: String, modified: Date?) -> Int64? {
    lock.withLock {
      guard depth > 0, let e = sizes[path] else { return nil }
      return e.modified == (modified?.timeIntervalSinceReferenceDate ?? 0) ? e.size : nil
    }
  }
  func remember(_ path: String, _ v: Int64, modified: Date?) {
    lock.withLock { if depth > 0 { sizes[path] = Entry(size: v, modified: modified?.timeIntervalSinceReferenceDate ?? 0) } }
  }

  /// A value computed once per scan (the installed apps, the Library listings).
  public func value<T>(_ key: String, _ make: () -> T) -> T {
    if let v = lock.withLock({ depth > 0 ? values[key] as? T : nil }) { return v }
    let v = make()
    lock.withLock { if depth > 0 { values[key] = v } }
    return v
  }

  // MARK: Between scans

  private func loadKept() -> [String: Entry] {
    guard let store, let d = try? Data(contentsOf: store), let saved = try? JSONDecoder().decode(Saved.self, from: d) else { return [:] }
    guard let changed = Self.changedFolders(since: saved.event) else { return [:] }
    return Self.unchanged(saved.sizes, changed: changed)
  }

  /// The sizes whose folder had nothing inside it (or itself) change.
  static func unchanged<V>(_ sizes: [String: V], changed: Set<String>) -> [String: V] {
    if changed.isEmpty { return sizes }
    let sorted = changed.sorted()
    return sizes.filter { path, _ in
      if changed.contains(path) { return false }
      let prefix = path.hasSuffix("/") ? path : path + "/"
      // First changed folder at or after "path/": anything inside sorts right there.
      var lo = 0, hi = sorted.count
      while lo < hi { let mid = (lo + hi) / 2; if sorted[mid] < prefix { lo = mid + 1 } else { hi = mid } }
      return !(lo < sorted.count && sorted[lo].hasPrefix(prefix))
    }
  }

  private func save(_ s: Saved) {
    guard let store, !s.sizes.isEmpty, let d = try? JSONEncoder().encode(s) else { return }
    try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? d.write(to: store, options: .atomic)
  }

  /// Folders (without a trailing slash) that macOS recorded changes in since `event`, or nil when the history
  /// can't be read in time or is too long to be worth it (then everything is measured again).
  static func changedFolders(since event: UInt64, timeout: TimeInterval = 3, limit: Int = 200_000) -> Set<String>? {
    final class Box: @unchecked Sendable {
      let lock = NSLock(); var paths = Set<String>(); var done = false; var overflow = false; var limit = 0
      let sem = DispatchSemaphore(value: 0)
    }
    let box = Box()
    box.limit = limit
    var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }
      let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
      let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
      box.lock.lock(); defer { box.lock.unlock() }
      for i in 0..<count {
        let f = flags[i]
        if f & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { if !box.done { box.done = true; box.sem.signal() }; continue }
        if f & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 { box.overflow = true }
        if i < list.count { var p = list[i]; while p.count > 1 && p.hasSuffix("/") { p.removeLast() }; box.paths.insert(p) }
      }
      if box.paths.count > box.limit { box.overflow = true }
    }
    guard let stream = FSEventStreamCreate(nil, callback, &context, ["/"] as CFArray, event, 0,
                                           FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)) else { return nil }
    let queue = DispatchQueue(label: "local.sweep.fsevents")
    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); return nil }
    let finished = box.sem.wait(timeout: .now() + timeout) == .success
    FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
    return box.lock.withLock { finished && !box.overflow ? box.paths : nil }
  }
}
