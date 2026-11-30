import Foundation

/// macOS updates Software Update has already found, read from the list it keeps for System Settings
/// (`RecommendedUpdates` in /Library/Preferences/com.apple.SoftwareUpdate.plist). Nothing is downloaded.
public enum SystemUpdates {
  public struct Update: Hashable, Sendable {
    public let name: String
    public let version: String
    public let key: String

    /// "Safari 27.2", but "macOS Tahoe 26.7.3" once: macOS names already end with their version.
    public var label: String {
      version.isEmpty || name.hasSuffix(version) ? name : "\(name) \(version)"
    }
  }

  public static let file = URL(fileURLWithPath: "/Library/Preferences/com.apple.SoftwareUpdate.plist")
  /// System Settings > General > Software Update.
  public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")!

  public static func recommended(_ data: Data?) -> [Update] {
    guard let data, let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
          let list = plist["RecommendedUpdates"] as? [[String: Any]] else { return [] }
    return list.compactMap { d in
      guard let name = d["Display Name"] as? String, !name.isEmpty else { return nil }
      return Update(name: name, version: d["Display Version"] as? String ?? "", key: d["Product Key"] as? String ?? d["Identifier"] as? String ?? name)
    }
  }

  public static func recommended() -> [Update] { recommended(FileManager.default.contents(atPath: file.path)) }
}
