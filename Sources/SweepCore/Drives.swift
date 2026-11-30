import Foundation

/// An external or removable disk the person can clean and eject.
public struct Drive: Identifiable, Hashable, Sendable {
  public var id: URL { url }
  public let url: URL
  public let name: String
  public let total: Int64
  public let free: Int64
  public let format: String

  public init(url: URL, name: String, total: Int64, free: Int64, format: String) {
    self.url = url; self.name = name; self.total = total; self.free = free; self.format = format
  }
}

public enum ExternalDrives {
  static let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
                                       .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeLocalizedFormatDescriptionKey, .volumeIsRootFileSystemKey]

  /// Mounted volumes that are not the internal disk (USB, SD cards, disk images, network shares excluded).
  public static func list() -> [Drive] {
    let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
    return vols.compactMap { u in
      guard let v = try? u.resourceValues(forKeys: Set(keys)), v.volumeIsRootFileSystem != true, u.path.hasPrefix("/Volumes/") else { return nil }
      let external = v.volumeIsInternal == false || v.volumeIsEjectable == true || v.volumeIsRemovable == true
      guard external else { return nil }
      return Drive(url: u, name: v.volumeName ?? u.lastPathComponent, total: Int64(v.volumeTotalCapacity ?? 0),
                   free: Int64(v.volumeAvailableCapacity ?? 0), format: v.volumeLocalizedFormatDescription ?? "")
    }
  }
}

/// Junk on other disks: that disk's Trash for this user, the metadata macOS leaves (.DS_Store,
/// Spotlight and fsevents indexes, "._" AppleDouble files on FAT, exFAT and NTFS) and what Windows
/// leaves (Thumbs.db, desktop.ini, recycle bins). Removing these is permanent.
public enum DriveJunk {
  /// Folders that are never walked: each disk's Trash is read on its own above, and a Time Machine
  /// backup disk is left alone.
  static let neverDescend: Set<String> = [".Trashes", "Backups.backupdb"]
  /// Names macOS keeps on a disk and rebuilds on its own.
  static let macJunkNames: Set<String> = [".DS_Store", ".Spotlight-V100", ".TemporaryItems", ".fseventsd"]
  /// Names Windows leaves behind.
  static let windowsJunkNames: Set<String> = ["Thumbs.db", "desktop.ini", "RECYCLED", "RECYCLER", "$RECYCLE.BIN"]
  /// The disk's own icon, and the AppleDouble companions of the disk's own bookkeeping, are not junk.
  static let kept: Set<String> = [".VolumeIcon.icns", "._.VolumeIcon.icns", "._.Trashes", "._."]

  /// What kind of junk this entry is, or nil if it is not junk.
  static func junkCategory(name: String, path: String, dir: String, isDirectory: Bool) -> String? {
    if kept.contains(name) { return nil }
    if macJunkNames.contains(name) { return "Mac Metadata Files" }
    if windowsJunkNames.contains(name) { return "Windows Junk" }
    if name == "System Volume Information" { return isDirectory && access(path, W_OK) == 0 ? "Windows Junk" : nil }
    if name.hasPrefix("._"), !isDirectory {
      // An AppleDouble file whose partner carries Finder tags is how a non-Mac disk stores those tags.
      let partner = URL(fileURLWithPath: dir + "/" + name.dropFirst(2))
      if let tags = try? partner.resourceValues(forKeys: [.tagNamesKey]).tagNames, !tags.isEmpty { return nil }
      return "Mac Metadata Files"
    }
    return nil
  }

  public static func scan(_ root: URL, uid: uid_t = getuid(), limit: Int = 50_000) -> [ScanItem] {
    var items: [ScanItem] = []
    let trash = root.appending(path: ".Trashes/\(uid)")
    for u in FileSizer.children(of: trash) {
      items.append(ScanItem(url: u, size: FileSizer.size(of: u), category: "Drive Trash"))
    }
    // Foundation's directory listings hide "._" files, so read names with readdir.
    func names(_ dir: String) -> [String]? {
      guard let d = opendir(dir) else { return nil }
      defer { closedir(d) }
      var out: [String] = []
      while let e = readdir(d) {
        let name = withUnsafeBytes(of: e.pointee.d_name) { raw in
          String(decoding: raw.prefix(Int(e.pointee.d_namlen)), as: UTF8.self)
        }
        if name != "." && name != ".." { out.append(name) }
      }
      return out
    }
    var stack = [root.path]
    var n = 0
    while let dir = stack.popLast(), n < limit {
      guard let list = names(dir) else { continue }
      for name in list where !Self.neverDescend.contains(name) {
        n += 1
        let path = dir + "/" + name
        var st = stat()
        guard lstat(path, &st) == 0 else { continue }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if let category = Self.junkCategory(name: name, path: path, dir: dir, isDirectory: isDir) {
          let u = URL(fileURLWithPath: path)
          items.append(ScanItem(url: u, size: FileSizer.size(of: u), category: category))
        } else if isDir {
          stack.append(path)
        }
      }
    }
    return items
  }

  /// Moves the items to the Trash (on an external drive, that drive's own Trash). Only paths inside `root` are touched.
  /// `remove` is for tests: a fake drive in a temporary folder sits on the start-up disk, where the Trash is the
  /// user's own, so tests delete their fixture files instead.
  @discardableResult
  public static func clean(_ items: [ScanItem], root: URL,
                           remove: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> (freed: Int64, failed: Int) {
    let base = root.standardizedFileURL.path + "/"
    var freed: Int64 = 0, failed = 0
    for i in items {
      guard i.url.standardizedFileURL.path.hasPrefix(base) else { failed += 1; continue }
      if (try? remove(i.url)) != nil { freed += i.size } else { failed += 1 }
    }
    return (freed, failed)
  }
}
