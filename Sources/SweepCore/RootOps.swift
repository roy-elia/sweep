import Foundation

/// The things Sweep does as root, as data rather than shell text. The installed helper runs them without a password
/// prompt; without the helper they fall back to the one-time administrator prompt.
/// The helper checks every operation itself (`RootOpPolicy`), so a caller can only ever ask for these few actions,
/// on paths SafetyPolicy allows, and files only ever go to the caller's own Trash.
public enum RootOp: Codable, Sendable, Equatable {
  /// Unlock `from` and its folder, then move it to `to`, a new name directly inside the caller's ~/.Trash.
  case trash(from: String, to: String)
  /// `launchctl bootout system/<label>`, or `launchctl bootout system <plist>` for a plist in /Library/LaunchDaemons
  /// or /Library/LaunchAgents.
  case bootout(String)
  /// `pkgutil --forget <id>`.
  case pkgForget(String)
  /// `networksetup -removepreferredwirelessnetwork <interface> <ssid>`.
  case removeWiFi(interface: String, ssid: String)
  /// `tmutil deletelocalsnapshots <name>`.
  case deleteSnapshot(String)
  /// One of Sweep's maintenance tasks (`MaintenanceTask` raw value), run with its fixed command.
  case maintenance(String)
}

public enum RootOpPolicy {
  /// One program run: arguments (the first is an absolute path) and extra environment.
  public struct Step: Equatable, Sendable {
    public let argv: [String]
    public var env: [String: String] = [:]
    /// Seconds the step may run before the helper stops it; nil waits for it.
    public var timeout: TimeInterval? = nil
    public init(_ argv: [String], env: [String: String] = [:], timeout: TimeInterval? = nil) {
      self.argv = argv; self.env = env; self.timeout = timeout
    }
  }

  static let token = #"^[A-Za-z0-9][A-Za-z0-9._+-]{0,200}$"#

  /// The only places the helper moves things from: where Sweep's cleaning, uninstalling and malware removal
  /// find root-owned items. SafetyPolicy alone is written for the password prompt and allows more (/etc).
  static let trashRoots = ["/Library/", "/Applications/", "/private/var/log/", "/System/Library/Caches/com.apple.coresymbolicationd",
                           "/Users/Deleted Users/", "/Users/Shared/"]
  /// Never, even inside those.
  static let neverTrash = ["/Library/Keychains", "/Library/Security", "/Library/Managed Preferences", "/Library/Apple",
                           "/Library/Updates", "/Library/SystemMigration", "/Library/LaunchDaemons/local.sweep.helper.plist",
                           "/Library/PrivilegedHelperTools/local.sweep.helper"]

  /// True when the helper may move `path` (already resolved) for a caller whose home is `home`.
  static func helperMayTrash(_ path: String, home: String) -> Bool {
    // A root ending in "/" covers what is inside it; one without covers itself and what is inside it.
    let inRoot = trashRoots.contains { $0.hasSuffix("/") ? path.hasPrefix($0) : (path == $0 || path.hasPrefix($0 + "/")) }
      || path.hasPrefix(home + "/")
    // The one thing taken from /Library/SystemMigration: the dyld cache copy a migration leaves behind.
    if matches(path, migrationCache) { return true }
    return inRoot && !neverTrash.contains { path == $0 || path.hasPrefix($0 + "/") }
  }
  static let migrationCache = #"^/Library/SystemMigration/History/Migration-[^/]+/QuarantineRoot/private/var/db/dyld$"#
  static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

  /// The programs an operation runs, or nil when it is refused. `home` and `user` are the caller's.
  public static func steps(_ op: RootOp, home: URL, user: String) -> [Step]? {
    switch op {
    case .trash(let from, let to):
      let src = URL(fileURLWithPath: from), dst = URL(fileURLWithPath: to)
      let trash = SafetyPolicy.resolved(home.appending(path: ".Trash"))
      guard from.hasPrefix("/"), to.hasPrefix("/"), !from.contains("/../"), !to.contains("/../"),
            SafetyPolicy.canTrash(src, home: home), helperMayTrash(SafetyPolicy.resolved(src), home: SafetyPolicy.resolved(home)),
            !LockedItemTrash.hasOutsideLinks(src, deep: true),
            SafetyPolicy.resolved(dst.deletingLastPathComponent()) == trash,
            !dst.lastPathComponent.isEmpty, dst.lastPathComponent != "..", dst.lastPathComponent != ".",
            !FileManager.default.fileExists(atPath: dst.path), !LockedItemTrash.isLink(dst) else { return nil }
      return [Step(["/usr/bin/chflags", "-h", "nouchg", from, src.deletingLastPathComponent().path]),
              Step(["/bin/mv", "-n", from, to])]
    case .bootout(let target):
      if target.hasPrefix("system/") {
        guard matches(String(target.dropFirst("system/".count)), token) else { return nil }
        // A service target stands alone ("launchctl bootout system/<label>"); "bootout system system/<label>"
        // would read it as a plist path and stop nothing.
        return [Step(["/bin/launchctl", "bootout", target])]
      } else {
        let url = URL(fileURLWithPath: target)
        guard !target.contains("/../"), url.pathExtension == "plist", matches(url.lastPathComponent, token),
              ["/Library/LaunchDaemons", "/Library/LaunchAgents"].contains(url.deletingLastPathComponent().path) else { return nil }
      }
      return [Step(["/bin/launchctl", "bootout", "system", target])]
    case .pkgForget(let id):
      guard matches(id, token) else { return nil }
      return [Step(["/usr/sbin/pkgutil", "--forget", id])]
    case .removeWiFi(let iface, let ssid):
      guard matches(iface, #"^en[0-9]{1,2}$"#), !ssid.isEmpty, ssid.utf8.count <= 64, !ssid.contains("\0") else { return nil }
      return [Step(["/usr/sbin/networksetup", "-removepreferredwirelessnetwork", iface, ssid])]
    case .deleteSnapshot(let name):
      guard matches(name, token) else { return nil }
      return [Step(["/usr/bin/tmutil", "deletelocalsnapshots", name])]
    case .maintenance(let raw):
      guard let task = MaintenanceTask(rawValue: raw), task.needsAdmin, matches(user, #"^[A-Za-z0-9._-]{1,64}$"#) else { return nil }
      // The command is the helper's own fixed text; only the caller's name goes in, through the environment.
      return [Step(["/bin/zsh", "-c", task.shellCommand], env: ["SUDO_USER": user, "HOME": home.path], timeout: task.timeLimit)]
    }
  }
}
