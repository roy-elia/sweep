import Foundation

/// Stores other than the App Store that install apps where the application-folder walk does not look, or
/// that the Uninstaller groups by (Setapp, Steam, Battle.net), plus JetBrains Toolbox.
public enum AppStores {
  public static let steam = "Steam", blizzard = "Battle.net", setapp = "Setapp", toolbox = "JetBrains Toolbox"
  public static let all = [setapp, steam, blizzard, toolbox]

  /// App bundles these stores keep outside the application folders: Steam games under each Steam library's
  /// steamapps/common, and JetBrains Toolbox IDEs under its apps folder in Application Support.
  public static func extraApps(home: URL) -> [URL] {
    var out: [URL] = []
    for lib in steamLibraries(home: home) { out += AppDiscovery.walk(lib.appending(path: "steamapps/common"), maxDepth: 3) }
    out += AppDiscovery.walk(home.appending(path: "Library/Application Support/JetBrains/Toolbox/apps"), maxDepth: 6)
    return out
  }

  /// Steam's own folder plus every library listed in steamapps/libraryfolders.vdf.
  static func steamLibraries(home: URL) -> [URL] {
    let root = home.appending(path: "Library/Application Support/Steam")
    var libs = [root]
    if let text = try? String(contentsOf: root.appending(path: "steamapps/libraryfolders.vdf"), encoding: .utf8) {
      libs += libraryPaths(vdf: text).map { URL(fileURLWithPath: $0) }
    }
    var seen = Set<String>()
    return libs.filter { seen.insert($0.standardizedFileURL.path).inserted }
  }

  /// The `"path"  "…"` values of a libraryfolders.vdf.
  static func libraryPaths(vdf: String) -> [String] {
    vdf.split(whereSeparator: \.isNewline).compactMap { line in
      let parts = line.split(separator: "\"", omittingEmptySubsequences: false).map(String.init)
      // `\t\t"path"\t\t"/Volumes/Games/SteamLibrary"` splits into ["\t\t", "path", "\t\t", "/Volumes/…", ""].
      guard parts.count >= 4, parts[1].lowercased() == "path", !parts[3].isEmpty else { return nil }
      return parts[3].replacingOccurrences(of: "\\\\", with: "\\")
    }
  }

  /// Which of these stores installed the app, if any.
  public static func store(of url: URL, bundleID: String) -> String? {
    let parts = url.pathComponents
    if parts.contains("steamapps") { return steam }
    if bundleID.lowercased().hasSuffix("-setapp") || parts.dropLast().contains("Setapp") { return setapp }
    if parts.contains("JetBrains Toolbox") || url.path.contains("/JetBrains/Toolbox/apps/") { return toolbox }
    // Battle.net games keep a .build.info next to the game folder ("World of Warcraft/_retail_/World of Warcraft.app").
    var dir = url.deletingLastPathComponent()
    for _ in 0..<2 {
      if FileManager.default.fileExists(atPath: dir.appending(path: ".build.info").path) { return blizzard }
      dir = dir.deletingLastPathComponent()
    }
    return nil
  }
}
