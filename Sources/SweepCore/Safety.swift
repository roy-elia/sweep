import Foundation

/// The last line of defence before anything moves to the Trash.
public enum SafetyPolicy {
  static let protectedPrefixes = ["/System", "/usr", "/bin", "/sbin", "/private/var/db", "/Library/Apple", "/cores"]
  /// Folders that must never be trashed themselves (their contents may be).
  static let protectedHomeFolders = ["Library", "Library/Caches", "Library/Logs", "Library/Preferences", "Library/Application Support",
                                     "Library/Containers", "Library/LaunchAgents", "Library/Developer", "Desktop", "Documents",
                                     "Downloads", "Movies", "Music", "Pictures", "Applications", ".Trash", "Library/Mobile Documents",
                                     "Library/Group Containers"]
  /// System folders whose contents may be cleaned but which must never go themselves.
  static let protectedSystemFolders: Set<String> = ["/Library/Caches", "/Library/Logs", "/private/var/log", "/private/var",
                                                    "/private/var/folders", "/private", "/private/tmp"]

  /// The path with symlinks resolved. Foundation drops "/private" when resolving /var, /tmp and
  /// /etc; it is put back so every rule sees one spelling.
  static func resolved(_ url: URL) -> String {
    let path = url.standardizedFileURL.resolvingSymlinksInPath().path
    return ["/var", "/tmp", "/etc"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) ? "/private" + path : path
  }

  public static func canTrash(_ url: URL, home: URL) -> Bool {
    let path = resolved(url)
    let homePath = resolved(home)
    if path == "/" || path == homePath || path.split(separator: "/").count < 2 { return false }
    if protectedPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return false }
    if protectedHomeFolders.contains(where: { path == homePath + "/" + $0 }) { return false }
    if ["/Applications", "/Library", "/Users"].contains(path) { return false }
    if protectedSystemFolders.contains(path) { return false }
    // The per-user folders under /private/var/folders (…/xx/yyyy/C, T, 0) and their parents.
    if path.hasPrefix("/private/var/folders"), path.split(separator: "/").count <= 6 { return false }
    // A sandboxed app's Caches or Logs folder itself; its contents may go.
    if path.hasPrefix(homePath + "/Library/Containers/"), path.hasSuffix("/Data/Library/Caches") || path.hasSuffix("/Data/Library/Logs") { return false }
    if path.hasPrefix("/Applications/"), let id = Bundle(path: path)?.bundleIdentifier, id.hasPrefix("com.apple.") { return false }
    if path.hasPrefix("/Applications/"), AppInventory.appleAppNames.contains(url.deletingPathExtension().lastPathComponent) { return false }
    return true
  }
}

/// Moves items to the Trash and can put them back (Undo).
public struct Trasher: Sendable {
  public struct Moved: Hashable, Sendable { public let original: URL; public let trashed: URL }
  public struct Result: Sendable {
    public var moved: [Moved] = []
    public var failed: [(URL, String)] = []
    public var freed: Int64 = 0
    public init(freed: Int64 = 0) { self.freed = freed }
  }

  public let home: URL
  public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

  public func trash(_ urls: [URL]) -> Result {
    var r = Result()
    for url in urls {
      guard SafetyPolicy.canTrash(url, home: home) else { r.failed.append((url, "Protected location")); continue }
      let size = FileSizer.size(of: url)
      do {
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        r.moved.append(Moved(original: url, trashed: (out as URL?) ?? url))
        r.freed += size
      } catch {
        r.failed.append((url, error.localizedDescription))
      }
    }
    return r
  }

  /// Puts trashed items back where they were. Returns how many came back.
  @discardableResult
  public func restore(_ moved: [Moved]) -> Int {
    moved.reduce(0) { n, m in
      guard m.original.isFileURL, !FileManager.default.fileExists(atPath: m.original.path) else { return n }
      try? FileManager.default.createDirectory(at: m.original.deletingLastPathComponent(), withIntermediateDirectories: true)
      return (try? FileManager.default.moveItem(at: m.trashed, to: m.original)) != nil ? n + 1 : n
    }
  }
}
