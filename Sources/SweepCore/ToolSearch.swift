import Foundation

/// Toolkit search: a tool matches by its name, its description, or words people use for what it does
/// ("antivirus" finds Threat Removal, "startup" finds Login Items). The word lists are Sweep's own.
public enum ToolSearch {
  public static let keywords: [String: [String]] = [
    "systemJunk": ["cache", "caches", "logs", "temporary", "temp files", "junk", "cleaner", "clean up", "free space", "xcode"],
    "aiClutter": ["ai", "llm", "models", "ollama", "chatgpt", "claude", "machine learning"],
    "mail": ["email", "attachments", "mail downloads"],
    "trash": ["bin", "recycle", "empty trash", "deleted files"],
    "binaries": ["universal", "intel", "apple silicon", "lipo", "architecture"],
    "threats": ["virus", "antivirus", "malware", "adware", "spyware", "trojan", "security", "scan for threats", "infection"],
    "permissions": ["privacy", "camera", "microphone", "screen recording", "access", "tcc"],
    "maintenance": ["speed up", "optimize", "dns", "ram", "ram cleaner", "memory", "purgeable", "reindex", "spotlight", "repair", "tune up"],
    "login": ["startup", "start up", "boot", "launch at login", "open at login", "autostart"],
    "background": ["launch agents", "daemons", "helpers", "background processes", "startup"],
    "uninstaller": ["uninstall", "remove apps", "delete apps", "app remover"],
    "updates": ["update", "upgrade", "new version", "outdated", "updater"],
    "unused": ["unused", "old apps", "forgotten apps", "rarely used"],
    "leftovers": ["remnants", "residue", "orphaned", "uninstalled apps", "traces"],
    "duplicates": ["duplicate", "copies", "same files", "identical", "dupes"],
    "dupDownloads": ["duplicate", "downloaded twice", "copies"],
    "downloads": ["downloads folder", "downloaded files", "installers"],
    "diskImages": ["dmg", "installer", "disk image", "iso"],
    "similar": ["photos", "pictures", "screenshots", "similar photos", "look alike"],
    "largeOld": ["big files", "large files", "old files", "space hogs", "storage"],
    "cloud": ["icloud", "google drive", "dropbox", "onedrive", "cloud"],
    "snapshots": ["time machine", "backup", "local snapshots", "apfs"],
  ]

  /// Privacy tools share one list.
  static let privacyWords = ["privacy", "history", "cookies", "browser", "traces", "autofill", "recent items"]

  public static func matches(id: String, title: String, blurb: String, query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return true }
    if title.lowercased().contains(q) || blurb.lowercased().contains(q) { return true }
    let words = (keywords[id] ?? []) + (id.hasPrefix("privacy.") ? privacyWords : [])
    return words.contains { $0.contains(q) || q.contains($0) && $0.count >= 3 }
  }
}
