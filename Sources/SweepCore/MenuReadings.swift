import Foundation

/// The menu's Storage page: how the used space splits into Applications, Desktop, Documents, Downloads
/// and everything else.
public enum StorageBreakdown {
  public struct Part: Equatable, Sendable {
    public let name: String
    public let bytes: Int64
  }

  /// Sizes the four folders (slow: run off the main thread) and gives the rest of `used` to Other.
  public static func measure(home: URL, applications: [URL], used: Int64, isCancelled: () -> Bool = { false }) -> [Part] {
    let apps = applications.reduce(Int64(0)) { $0 + FileSizer.size(of: $1, isCancelled: isCancelled) }
    let folders = ["Desktop", "Documents", "Downloads"].map { Part(name: $0, bytes: FileSizer.size(of: home.appending(path: $0), isCancelled: isCancelled)) }
    return split(applications: apps, folders: folders, used: used)
  }

  public static func split(applications: Int64, folders: [Part], used: Int64) -> [Part] {
    let parts = [Part(name: "Applications", bytes: applications)] + folders
    let counted = parts.reduce(Int64(0)) { $0 + $1.bytes }
    return parts + [Part(name: "Other", bytes: max(0, used - counted))]
  }
}

/// The menu's Network page: how safe the Wi-Fi network's encryption is.
public enum WiFiSecurity: Int, Sendable {
  case open, weak, basic, good, strong

  public var title: String {
    switch self { case .open: "Open"; case .weak: "Weak"; case .basic: "Basic"; case .good: "Good"; case .strong: "Strong" }
  }

  public var advice: String {
    switch self {
    case .open: "Anyone nearby can see what you send. Avoid signing in to anything, or use a VPN."
    case .weak: "This network's encryption (WEP) is easily broken. Avoid sending anything private over it."
    case .basic: "WPA protects this network, but it is dated. WPA2 or WPA3 is safer if your router offers it."
    case .good: "WPA2 keeps what you send private on this network."
    case .strong: "WPA3, the newest Wi-Fi encryption, protects this network."
    }
  }

  /// From CoreWLAN's `CWSecurity` raw value. Unknown (`Int.max`) gives nil.
  public init?(coreWLAN raw: Int) {
    switch raw {
    case 0: self = .open                  // None
    case 1, 6: self = .weak               // WEP, Dynamic WEP
    case 2, 3, 7, 8: self = .basic        // WPA, and WPA/WPA2 mixed (Personal, Enterprise)
    case 4, 5, 9, 10: self = .good        // WPA2 (Personal, Enterprise, and their generic forms)
    case 11, 12, 13: self = .strong       // WPA3 Personal, Enterprise, transition
    case 14, 15: self = .basic            // OWE: encrypted but no password
    default: return nil
    }
  }
}
