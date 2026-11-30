import Foundation

/// System Junk sources that need more than "list the children of a folder", and the tick rules
/// for them. Items carry a `note` that names their device, source or app; the review groups
/// these by note (`groupedByNote`).
extension JunkScanner {
  /// Owner label for iOS backups whose Info.plist has no device name.
  /// A backup folder with no device name (an empty one too) as "Unknown device".
  public static let brokenBackupsLabel = "Unknown device"
  /// The `info` of a simulator that `simctl` reports as unavailable. Those are ticked.
  public static let unavailableSimulatorInfo = "Unavailable simulator"
  /// Groups whose review rows are grouped by the item's note instead of by folder.
  public static let groupedByNote: Set<String> = ["iOS Device Backups", "Xcode Junk", "Language Files", "Document Versions"]
  /// Inside DerivedData these are shared by every project and rebuilt slowly; listed, never ticked.
  static let sharedDerivedData: Set<String> = ["ModuleCache.noindex", "SymbolCache.noindex"]

  // MARK: iOS device backups

  /// One item per backup folder. The note is the device name (or "Unknown device"), `modified` the backup date.
  func iosBackups(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    let base = locations.lib("Application Support/MobileSync/Backup")
    return FileSizer.children(of: base).compactMap { url -> ScanItem? in
      guard !isCancelled(), !url.lastPathComponent.hasPrefix("."), Self.isFolder(url) else { return nil }
      let info = Self.plist(url.appending(path: "Info.plist"))
      let device = (info?["Device Name"] as? String)?.trimmingCharacters(in: .whitespaces)
      let date = (Self.plist(url.appending(path: "Status.plist"))?["Date"] as? Date)
        ?? (info?["Last Backup Date"] as? Date) ?? FileSizer.dates(url).modified
      let product = info?["Product Type"] as? String
      return ScanItem(url: url, size: FileSizer.size(of: url, isCancelled: isCancelled), category: "iOS Device Backups",
                      modified: date, note: (device?.isEmpty == false ? device! : Self.brokenBackupsLabel), info: product)
    }
    .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
  }

  /// Every backup except the newest of each device; all broken backups.
  static func backupTicks(_ items: [ScanItem]) -> Set<URL> {
    var out = Set<URL>()
    for (device, list) in Dictionary(grouping: items, by: { $0.note ?? brokenBackupsLabel }) {
      if device == brokenBackupsLabel { out.formUnion(list.map(\.url)); continue }
      let newest = list.max { ($0.modified ?? .distantPast, $1.url.path) < ($1.modified ?? .distantPast, $0.url.path) }
      out.formUnion(list.filter { $0.url != newest?.url }.map(\.url))
    }
    return out
  }

  // MARK: Deleted users

  /// Disk images macOS saves when an account is deleted with "Save the home folder in a disk image".
  func deletedUsers(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    guard let root = locations.deletedUsers else { return [] }
    return children(root, category: "Deleted Users", isCancelled).filter {
      $0.url.pathExtension.lowercased() == "dmg" && !$0.name.hasPrefix(".") && !Self.isFolder($0.url)
    }
  }

  // MARK: Xcode

  /// Each Xcode source, with the note the review groups it under.
  func xcodeJunk(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    let dev = locations.lib("Developer"), xcode = dev.appending(path: "Xcode")
    func list(_ folder: URL, _ note: String, skip: Set<String> = []) -> [ScanItem] {
      children(folder, category: "Xcode Junk", isCancelled).filter { !skip.contains($0.name) }.map { $0.with(note: note) }
    }
    func single(_ url: URL, _ note: String) -> [ScanItem] {
      guard FileManager.default.fileExists(atPath: url.path), !isCancelled() else { return [] }
      let d = FileSizer.dates(url)
      return [ScanItem(url: url, size: FileSizer.size(of: url, isCancelled: isCancelled), category: "Xcode Junk",
                       modified: d.modified, accessed: d.accessed, note: note)]
    }
    var items = list(xcode.appending(path: "DerivedData"), "Derived Data", skip: ["ModuleCache"])
    items += single(xcode.appending(path: "iOS Device Logs"), "iOS Device Logs")
    for os in ["iOS", "tvOS", "watchOS", "macOS"] {
      items += list(xcode.appending(path: "\(os) DeviceSupport"), "\(os) Device Support")
    }
    items += list(dev.appending(path: "CoreSimulator/Caches"), "Simulator Caches")
    items += xcodeMoreSources(isCancelled)
    return items
  }

  /// DerivedData projects (not the shared module and symbol caches), iOS device logs and unavailable simulators.
  static func xcodeTicks(_ items: [ScanItem]) -> Set<URL> {
    Set(items.filter { i in
      let parent = i.url.deletingLastPathComponent()
      if parent.lastPathComponent == "DerivedData", parent.deletingLastPathComponent().lastPathComponent == "Xcode" {
        return !sharedDerivedData.contains(i.name)
      }
      if i.name == "iOS Device Logs", parent.lastPathComponent == "Xcode" { return true }
      return i.info == unavailableSimulatorInfo
    }.map(\.url))
  }

  /// Ticks for the groups this file owns; nil for any other group.
  static func smartTicks(_ g: ScanGroup) -> Set<URL>? {
    switch g.title {
    case "iOS Device Backups": backupTicks(g.items)
    case "Deleted Users": []
    case "Xcode Junk": xcodeTicks(g.items)
    case "Language Files": LanguageFiles.ticks(g.items)
    case "Document Versions": DocumentVersions.ticks(g.items)
    default: nil
    }
  }

  // MARK: Helpers

  static func isFolder(_ url: URL) -> Bool {
    let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    return v?.isDirectory == true && v?.isSymbolicLink != true
  }

  static func plist(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
  }
}

extension Locations {
  /// /Users/Deleted Users: the Users folder next to the system Library. nil when system folders are skipped.
  var deletedUsers: URL? { systemLibrary.map { $0.deletingLastPathComponent().appending(path: "Users/Deleted Users") } }
}

extension ScanItem {
  func with(note: String?, info: String? = nil) -> ScanItem {
    ScanItem(url: url, size: size, category: category, modified: modified, accessed: accessed, note: note, count: count,
             locked: locked, info: info ?? self.info)
  }
}
