import Foundation
import SweepCore

/// Sweep's wording for review panes whose scanners carry no description of their own, and for the
/// module intros that several screens share.
enum SweepCopy {
  /// Descriptions by group or category title, used when the scanner left the group's own detail empty.
  static let descriptions: [String: String] = [
    // Duplicates & Clutter
    "Duplicates": "Files and apps whose contents are identical byte for byte, compared by checksum rather than by name. Nothing is selected until you choose which copies go.",
    "Similar Images": "Photos and screenshots that look almost the same, matched by a fingerprint of each picture. Keep the best shot and select the rest.",
    // Maintenance Tasks
    "Recommended": "Tasks that apply to this Mac right now. Each one runs only when you start it.",
    "More Tasks": "Other maintenance that is available on this Mac but not needed today.",
    // Large Files, by kind
    "Documents": "Large PDFs, office files, e-books and text files.",
    "Images": "Large photos, raw files and design documents.",
    "Videos": "Large movies and screen recordings.",
    "Audio": "Large music, recordings and sound files.",
    "Archives": "Large zip files, disk images and installer packages.",
    "Apps": "Large application bundles found outside the usual app folders.",
    "Other": "Large files of other kinds.",
  ]

  static let browsers: Set<String> = ["Safari", "Google Chrome", "Firefox", "Microsoft Edge", "Brave", "Brave Browser", "Arc"]

  static func browserDescription(_ name: String) -> String {
    "Browsing history, cookies, caches and other data \(name) stores here. Clear only what you can do without."
  }

  /// A browser's privacy text, then the caller's own text, then Sweep's description for the title.
  static func description(_ title: String, fallback: String) -> String {
    if browsers.contains(title) { return browserDescription(title) }
    if !fallback.isEmpty { return fallback }
    return descriptions[title] ?? ""
  }

  /// The Maintenance Tasks review header.
  static let maintenanceIntro = "Small fixes macOS can run for you, such as flushing the DNS cache or reindexing Spotlight. Pick the ones you want and run them."

  /// Intro text for the Performance review sections that have none of their own.
  static func categoryText(_ id: String) -> String? {
    switch id {
    case "maintenance", "careTasks": maintenanceIntro
    case "login": "Apps and helpers that launch at login. Delete the unneeded ones."
    case "background": "Helpers and agents with no window. Delete the ones from apps you removed."
    default: nil
    }
  }

  /// Large Files' filter column.
  static let largeFilesIntro = "Files over the size set in Settings, with the date you last opened each one. Old, large files are often safe to archive or remove."

  /// The set column when a card opened it on one place (Desktop, Documents, Photos).
  static let duplicatesFound = "Identical copies of the same file. Sweep keeps one in each set when you use Select; review the rest before moving them to the Trash."
  static let similarsFound = "Pictures that look almost the same. Keep the best shot in each set and select the others."
}
