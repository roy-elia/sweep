import Foundation

/// Second and third tries for items `FileManager.trashItem` could not move.
/// 1. Locked items: clear the user-immutable flag on the item and its folder, then try again.
/// 2. Items that still fail and belong to another user (root): one administrator prompt that
///    moves them into the user's own Trash under a name nothing else uses. Never `rm`.
/// Symlinks are refused at every step: an item that is a link, sits behind a linked folder,
/// or holds links pointing outside itself is left where it is.
public enum LockedItemTrash {
  public struct Plan: Sendable {
    public var command: String = ""
    public var moves: [Trasher.Moved] = []
    /// The moves as helper operations.
    public var ops: [RootOp] { moves.map { .trash(from: $0.original.path, to: $0.trashed.path) } }
  }

  // MARK: Unlock and retry

  /// Retries every failed item after clearing user-immutable flags. Moved items leave `failed`.
  public static func retryUnlocked(_ r: inout Trasher.Result, sizes: [URL: Int64]) {
    var stillFailed: [(URL, String)] = []
    for (url, reason) in r.failed {
      guard FileManager.default.fileExists(atPath: url.path), !hasOutsideLinks(url, deep: false) else { stillFailed.append((url, reason)); continue }
      let parent = url.deletingLastPathComponent()
      let parentWasLocked = isLocked(parent)
      guard isLocked(url) || parentWasLocked else { stillFailed.append((url, reason)); continue }
      setLocked(url, false)
      if parentWasLocked { setLocked(parent, false) }
      do {
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        r.moved.append(Trasher.Moved(original: url, trashed: (out as URL?) ?? url))
        r.freed += sizes[url] ?? 0
      } catch {
        stillFailed.append((url, reason))
      }
      if parentWasLocked { setLocked(parent, true) }
    }
    r.failed = stillFailed
  }

  static func flags(_ url: URL) -> UInt32? {
    var st = stat()
    return lstat(url.path, &st) == 0 ? st.st_flags : nil
  }

  static func isLocked(_ url: URL) -> Bool { (flags(url) ?? 0) & UInt32(UF_IMMUTABLE) != 0 }

  @discardableResult
  static func setLocked(_ url: URL, _ locked: Bool) -> Bool {
    guard let f = flags(url) else { return false }
    let new = locked ? f | UInt32(UF_IMMUTABLE) : f & ~UInt32(UF_IMMUTABLE)
    return new == f || lchflags(url.path, new) == 0
  }

  // MARK: Administrator move

  /// Failed items that may be moved with an administrator prompt: they still exist, SafetyPolicy
  /// allows them, no symlink leads outside them, and they (or their folder) are outside the home
  /// folder or belong to another user.
  public static func adminCandidates(_ failed: [URL], home: URL) -> [URL] {
    let homePath = SafetyPolicy.resolved(home)
    return failed.filter { url in
      guard FileManager.default.fileExists(atPath: url.path) || isLink(url), SafetyPolicy.canTrash(url, home: home),
            !hasOutsideLinks(url, deep: true) else { return false }
      let path = SafetyPolicy.resolved(url)
      return !path.hasPrefix(homePath + "/") || !ownedByUser(url) || !ownedByUser(url.deletingLastPathComponent())
    }
  }

  /// One shell command that unlocks and moves each item into `trash` (the user's ~/.Trash).
  public static func plan(_ urls: [URL], trash: URL) -> Plan {
    var plan = Plan()
    var taken = Set<String>()
    var parts: [String] = []
    for url in urls {
      var dest = trash.appending(path: url.lastPathComponent)
      if FileManager.default.fileExists(atPath: dest.path) || taken.contains(dest.path) || isLink(dest) {
        let ext = url.pathExtension, stem = url.deletingPathExtension().lastPathComponent
        let tag = UUID().uuidString.prefix(8)
        dest = trash.appending(path: ext.isEmpty ? "\(stem) \(tag)" : "\(stem) \(tag).\(ext)")
      }
      taken.insert(dest.path)
      let item = quote(url.path), parent = quote(url.deletingLastPathComponent().path)
      parts.append("/usr/bin/chflags -h nouchg \(item) \(parent); /bin/mv -n \(item) \(quote(dest.path))")
      plan.moves.append(Trasher.Moved(original: url, trashed: dest))
    }
    plan.command = parts.joined(separator: "; ") + "; true"
    return plan
  }

  /// After the command ran: items that left their place and arrived in the Trash count as moved.
  public static func settle(_ r: inout Trasher.Result, plan: Plan, sizes: [URL: Int64]) {
    let fm = FileManager.default
    let done = plan.moves.filter { !fm.fileExists(atPath: $0.original.path) && !isLink($0.original) && (fm.fileExists(atPath: $0.trashed.path) || isLink($0.trashed)) }
    let originals = Set(done.map(\.original))
    r.failed.removeAll { originals.contains($0.0) }
    r.moved += done
    r.freed += done.reduce(0) { $0 + (sizes[$1.original] ?? 0) }
  }

  static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  // MARK: Symlinks and owners

  static func isLink(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
  }

  /// True when the item is a link, a folder on its path is a link that leads elsewhere, or (deep)
  /// a link inside it points outside it. Very large folders that cannot be checked count as unsafe.
  static func hasOutsideLinks(_ url: URL, deep: Bool, limit: Int = 200_000) -> Bool {
    if isLink(url) { return true }
    let literal = url.standardizedFileURL.path
    let normalized = ["/var", "/tmp", "/etc"].contains(where: { literal == $0 || literal.hasPrefix($0 + "/") }) ? "/private" + literal : literal
    let root = SafetyPolicy.resolved(url)
    if root != normalized { return true }
    guard deep else { return false }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [], errorHandler: { _, _ in true }) else { return true }
    var n = 0
    for case let child as URL in e {
      n += 1
      if n > limit { return true }
      guard (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true else { continue }
      guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: child.path) else { return true }
      let target = URL(fileURLWithPath: dest, relativeTo: child.deletingLastPathComponent()).standardizedFileURL
      let t = SafetyPolicy.resolved(target)
      if t != root && !t.hasPrefix(root + "/") { return true }
    }
    return false
  }

  static func ownedByUser(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0 && st.st_uid == getuid()
  }
}
