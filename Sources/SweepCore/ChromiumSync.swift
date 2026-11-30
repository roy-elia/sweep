import Foundation

/// What a Chromium profile syncs, read from its `Preferences` file.
/// Data that sync would bring straight back cannot be removed; cookies are never synced.
public struct ChromiumSync: Sendable, Equatable {
  /// The user is signed in with sync turned on.
  public let enabled: Bool
  /// The "sync everything" choice; nil when the profile never stored one.
  let keepEverything: Bool?
  let flags: [String: Bool]

  /// Which sync data type each privacy category is stored as (first one that is set decides).
  static func types(_ c: PrivacyCategory) -> [String] {
    switch c {
    case .autofill: ["autofill", "autofill_profiles"]
    case .history, .downloads: ["typed_urls", "history"]
    case .passwords: ["passwords"]
    case .tabs: ["tabs", "sessions"]
    case .searches: ["search_engines"]
    default: []
    }
  }

  /// The profile is signed in with sync on, but its Preferences file is missing or unreadable.
  public static func assumed(signedIn: Bool) -> ChromiumSync {
    ChromiumSync(enabled: signedIn, keepEverything: nil, flags: [:])
  }

  public static let none = assumed(signedIn: false)

  public static func read(profile dir: URL) -> ChromiumSync? {
    guard let d = try? Data(contentsOf: dir.appending(path: "Preferences")),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    let sync = j["sync"] as? [String: Any] ?? [:]
    let services = (j["google"] as? [String: Any])?["services"] as? [String: Any] ?? [:]
    let accounts = j["account_info"] as? [[String: Any]] ?? []
    let account = accounts.contains { !(($0["account_id"] as? String) ?? "").isEmpty }
      || !((sync["gaia_id"] as? String) ?? "").isEmpty
      || !((services["last_gaia_id"] as? String) ?? "").isEmpty
    // Sync is on once the user has set it up; signing in to the browser without sync leaves both unset.
    let on = account && ((services["consented_to_sync"] as? Bool) == true || (sync["has_setup_completed"] as? Bool) == true)
    var flags: [String: Bool] = [:]
    // Newer profiles keep the per-type state in a map; the older flat flags win when both exist.
    for (k, v) in sync["data_type_status_for_sync_to_signin"] as? [String: Bool] ?? [:] { flags[k] = v }
    for (k, v) in sync { if let b = v as? Bool { flags[k] = b } }
    let keep = sync["keep_everything_synced"] as? Bool
    return ChromiumSync(enabled: on, keepEverything: keep, flags: flags)
  }

  public func syncs(_ c: PrivacyCategory) -> Bool {
    guard enabled, c != .cookies else { return false }
    let types = Self.types(c)
    guard !types.isEmpty else { return false }
    if keepEverything == true { return true }
    let known = types.compactMap { flags[$0] }
    // Nothing recorded for this type: sync was never narrowed, so it is synced.
    return known.isEmpty ? keepEverything != false : known.contains(true)
  }
}
