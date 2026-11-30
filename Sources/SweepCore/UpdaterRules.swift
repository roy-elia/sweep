import Foundation

/// Which apps and appcast items the Updates scan may offer, and the list of updates the person turned off.
public enum UpdaterRules {
  public static let ignoredKey = "ignoredUpdateBundleIDs"

  /// True when `required` ("13.0", "26") is above `os`.
  public static func exceeds(_ required: String, os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
    let r = required.split(separator: ".").compactMap { Int($0) }
    guard !r.isEmpty else { return false }
    let o = [os.majorVersion, os.minorVersion, os.patchVersion]
    for i in 0..<max(r.count, o.count) {
      let a = i < r.count ? r[i] : 0, b = i < o.count ? o[i] : 0
      if a != b { return a > b }
    }
    return false
  }

  /// Apps never offered an update: macOS's own, and apps that cannot run on this macOS.
  public static func skips(_ app: AppRecord, os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                           fromAppStore: Bool? = nil) -> Bool {
    if app.url.path.hasPrefix("/System/") { return true }
    if app.bundleID.hasPrefix("com.apple."), !(fromAppStore ?? AppMeta.isFromAppStore(app)) { return true }
    if let min = Bundle(url: app.url)?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String, exceeds(min, os: os) { return true }
    return false
  }

  public static func ignoredIDs(_ defaults: UserDefaults = .standard) -> Set<String> {
    Set(defaults.stringArray(forKey: ignoredKey) ?? [])
  }
  public static func ignore(_ bundleID: String, _ defaults: UserDefaults = .standard) {
    guard !bundleID.isEmpty else { return }
    defaults.set(Array(ignoredIDs(defaults).union([bundleID])).sorted(), forKey: ignoredKey)
  }
  public static func unignore(_ bundleID: String, _ defaults: UserDefaults = .standard) {
    defaults.set(Array(ignoredIDs(defaults).subtracting([bundleID])).sorted(), forKey: ignoredKey)
  }
}
