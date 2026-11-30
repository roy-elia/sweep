import Foundation

/// Caches found by looking at what is installed rather than at fixed paths: Electron apps' web caches,
/// Gradle's build cache, Dropbox's own cache folders, a Spotify cache moved elsewhere, and the copy of
/// the dyld cache a Migration Assistant run leaves behind.
extension JunkScanner {
  /// Each Electron app keeps Chromium's web cache in ~/Library/Application Support/<app>/Cache.
  /// Apps that AI App Leftovers or the fixed app list already cover are left to those.
  func electronCaches(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    let covered = Set(AIClutterCatalog.sources.map { locations.home.appending(path: $0.path).standardizedFileURL.path })
      .union(Self.appCaches.map { locations.home.appending(path: $0.pattern).standardizedFileURL.path })
    var seen = Set<String>(), out: [ScanItem] = []
    for app in LanguageFiles.apps(in: locations.applicationFolders) where !isCancelled() {
      guard FileManager.default.fileExists(atPath: app.appending(path: "Contents/Frameworks/Electron Framework.framework").path) else { continue }
      let display = app.deletingPathExtension().lastPathComponent
      var names = [display]
      if let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) as? [String: Any] {
        for key in ["CFBundleName", "CFBundleDisplayName"] { if let n = info[key] as? String, !n.contains("/"), !names.contains(n) { names.append(n) } }
      }
      for n in names {
        let cache = locations.lib("Application Support/\(n)/Cache").standardizedFileURL
        guard !covered.contains(cache.path), FileManager.default.fileExists(atPath: cache.path), seen.insert(cache.path).inserted else { continue }
        out.append(item(cache, note: display, isCancelled))
      }
    }
    return out
  }

  /// ~/.gradle/caches, and `.dropbox.cache` inside each Dropbox folder.
  func toolCaches(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    var out: [ScanItem] = []
    let gradle = locations.home.appending(path: ".gradle/caches")
    if FileManager.default.fileExists(atPath: gradle.path) { out.append(item(gradle, note: "Gradle", isCancelled)) }
    var seen = Set<String>()
    for folder in DiskImageScanner.dropboxFolders(home: locations.home) {
      let cache = folder.appending(path: ".dropbox.cache").standardizedFileURL
      guard FileManager.default.fileExists(atPath: cache.path), seen.insert(cache.resolvingSymlinksInPath().path).inserted else { continue }
      out.append(item(cache, note: "Dropbox", isCancelled))
    }
    return out
  }

  /// Spotify's cache when it was moved: `storage.location` (or `storage.last-location`) in its prefs file.
  /// Only the `Storage` folder inside it, or the folder itself when its name says it is a cache.
  func movedSpotifyCache(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    let prefs = locations.lib("Application Support/Spotify/prefs")
    guard let text = try? String(contentsOf: prefs, encoding: .utf8) else { return [] }
    let fixed = locations.lib("Application Support/Spotify/PersistentCache/Storage").standardizedFileURL.path
    var seen = Set<String>(), out: [ScanItem] = []
    for path in Self.spotifyStorageLocations(text) {
      let base = URL(fileURLWithPath: path).standardizedFileURL
      for c in [base.appending(path: "Storage"), base] {
        let isCacheName = c == base ? base.lastPathComponent.lowercased().contains("cache") : true
        guard isCacheName, c.path != fixed, FileManager.default.fileExists(atPath: c.path),
              SafetyPolicy.canTrash(c, home: locations.home), seen.insert(c.path).inserted else { continue }
        out.append(item(c, note: "Spotify cache", isCancelled))
        break
      }
    }
    return out
  }

  /// Values of `storage.location=` and `storage.last-location=` lines, quotes removed.
  static func spotifyStorageLocations(_ prefs: String) -> [String] {
    prefs.split(whereSeparator: \.isNewline).compactMap { line -> String? in
      let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
      guard parts.count == 2, ["storage.location", "storage.last-location"].contains(parts[0]) else { return nil }
      let v = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      return v.hasPrefix("/") ? v : nil
    }
  }

  /// The dyld cache copy under /Library/SystemMigration/History/Migration-*/QuarantineRoot that Migration
  /// Assistant leaves behind (listed with the system caches).
  func migrationCaches(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    guard let lib = locations.systemLibrary else { return [] }
    return Self.expand("SystemMigration/History/Migration-*/QuarantineRoot/private/var/db/dyld", from: lib).map {
      ScanItem(url: $0, size: FileSizer.size(of: $0, isCancelled: isCancelled), category: "System Caches",
               modified: FileSizer.dates($0).modified, accessed: FileSizer.dates($0).accessed, note: "System Migration")
    }
  }

  private func item(_ url: URL, note: String, _ isCancelled: @escaping () -> Bool) -> ScanItem {
    let d = FileSizer.dates(url)
    return ScanItem(url: url, size: FileSizer.size(of: url, isCancelled: isCancelled), category: "User Caches",
                    modified: d.modified, accessed: d.accessed, note: note)
  }
}
