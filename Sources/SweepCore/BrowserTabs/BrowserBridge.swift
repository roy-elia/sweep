import CryptoKit
import Foundation

/// Sweep's browser extension talks to Sweep through a native messaging host:
///
///     extension service worker <-stdio-> sweep-browser-host <-Unix socket-> Sweep
///
/// Chrome starts the host when the extension connects and only lets the extension named in the host manifest
/// do so. The host relays frames both ways and keeps the latest `hello` and `snapshot` for Sweep to read when it
/// connects. Frames are a 4-byte little-endian length followed by UTF-8 JSON, on both legs.
public enum BrowserBridge {
  public static let hostName = "local.sweep.browser"
  public static let protocolVersion = 1
  /// The public key in the extension's manifest; it fixes the unpacked extension's ID wherever it is loaded from.
  public static let extensionKey =
    "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA2yFFWrGZTH2RP0s9X/QMX8uDSZDsmdDmU/HccaySEaThzh4OEWUDT8iVfruP+VT0xWMEnQNZvOULcuGTwgX3L+Oifl/Bfc4xF47/KnwJFfbC8JakL6YGdt/mBECLhk82lAFQTZcW/VQoVTDsvwOq3JPo3tdpsNvGfpQR4HY4dCz+CKfPVshb7PXaBmEAi0V5sVnX5f5LaPy0U4+U99PD4YqN6yQzSnUidUGYKz44q1pJVV3zXH38nqs10mv6pUSurdlInDSNkqyCQp7p3FBdX6LMCAzEf2XFXvaADEIJwpjIxpaUY3kzFhKfwPN117mA37sdki7R83x3ugKlcO7hiQIDAQAB"
  public static var extensionID: String { extensionID(publicKeyBase64: extensionKey) ?? "" }
  public static var allowedOrigin: String { "chrome-extension://\(extensionID)/" }
  /// Chrome refuses host-to-extension messages over 1 MB; extension-to-host ones may reach 64 MB.
  public static let maxFrameToBrowser = 1 << 20
  public static let maxFrameFromBrowser = 64 << 20

  /// Chromium's ID for an extension with this key: the first 16 bytes of SHA-256 of the DER key, as hex digits
  /// written with the letters a to p.
  public static func extensionID(publicKeyBase64: String) -> String? {
    guard let der = Data(base64Encoded: publicKeyBase64) else { return nil }
    let letters = Array("abcdefghijklmnop")
    return String(SHA256.hash(data: der).prefix(16).flatMap { [letters[Int($0 >> 4)], letters[Int($0 & 15)]] })
  }

  // MARK: Framing

  public static func frame(_ json: Data) -> Data {
    var n = UInt32(json.count).littleEndian
    return Data(bytes: &n, count: 4) + json
  }

  /// Takes every whole frame off the front of `buffer`. Returns nil when a frame claims more than `limit` bytes
  /// (the stream is then unusable).
  public static func unframe(_ buffer: inout Data, limit: Int = maxFrameFromBrowser) -> [Data]? {
    var out: [Data] = []
    while buffer.count >= 4 {
      let b = buffer.startIndex
      let n = Int(buffer[b]) | Int(buffer[b + 1]) << 8 | Int(buffer[b + 2]) << 16 | Int(buffer[b + 3]) << 24
      guard n <= limit else { return nil }
      guard buffer.count >= 4 + n else { break }
      out.append(Data(buffer[(b + 4)..<(b + 4 + n)]))
      buffer = Data(buffer[(b + 4 + n)...])
    }
    return out
  }

  /// The `type` field of a message, without decoding the rest.
  public static func messageType(_ json: Data) -> String? {
    (try? JSONSerialization.jsonObject(with: json) as? [String: Any])?["type"] as? String
  }

  // MARK: Browser Cleanup pop-up

  /// The browser's `.app` folder from one of its program paths (`…/Google Chrome.app/Contents/MacOS/Google Chrome`).
  public static func bundlePath(forExecutablePath path: String) -> String? {
    guard let r = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : nil }
    return String(path[..<r.lowerBound]) + ".app"
  }

  /// The host's answer to the pop-up's `usage` request: the whole browser's processor and memory use, sampled
  /// here so the pop-up works while Sweep is closed. `cpuPercent` is per core (100 = one core busy).
  public static func usageReply(_ u: BrowserUsage, ramBytes: Int64 = Int64(ProcessInfo.processInfo.physicalMemory),
                                cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> Data {
    let obj: [String: Any] = ["type": "usage", "cpuPercent": (u.cpuPercent * 10).rounded() / 10, "memoryBytes": u.memoryBytes,
                              "processCount": u.processCount, "ramBytes": ramBytes, "cores": cores]
    return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
  }

  // MARK: Messages

  public struct Hello: Codable, Sendable { public var type = "hello"; public var `protocol`: Int; public var extensionVersion: String }

  public struct SnapshotTab: Codable, Sendable {
    public var id: Int
    public var windowId: Int
    public var index: Int?
    public var title: String?
    public var url: String?
    public var active: Bool?
    public var pinned: Bool?
    public var discarded: Bool?
    public var audible: Bool?
    public var incognito: Bool?
    /// Milliseconds since 1970, as Chrome gives them.
    public var lastAccessed: Double?
    public var openedAt: Double?
  }

  public struct Snapshot: Codable, Sendable {
    public var type = "snapshot"
    public var takenAt: Double
    public var tabs: [SnapshotTab]
  }

  /// Sweep's requests: `close`, `discard` (pause), `reload` (resume), `focus`, `snapshot`.
  public struct Command: Codable, Equatable, Sendable {
    public var type: String
    public var tabIds: [Int]
    public init(_ type: String, tabIds: [Int] = []) { self.type = type; self.tabIds = tabIds }
  }

  public struct Welcome: Codable, Sendable {
    public var type = "welcome"
    public var `protocol` = BrowserBridge.protocolVersion
    public var bundledExtensionVersion: String
    public init(bundledExtensionVersion: String) { self.bundledExtensionVersion = bundledExtensionVersion }
  }

  /// A snapshot as Sweep's tabs. Windows are numbered front to back in the order Chrome lists them.
  public static func tabs(from s: Snapshot, browser: BrowserKind) -> [BrowserTab] {
    var windowOrder: [Int: Int] = [:]
    for t in s.tabs where windowOrder[t.windowId] == nil { windowOrder[t.windowId] = windowOrder.count + 1 }
    func date(_ ms: Double?) -> Date? { ms.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil } }
    return s.tabs.map { t in
      BrowserTab(browser: browser, windowID: t.windowId, windowIndex: windowOrder[t.windowId], tabID: t.id,
                 title: t.title ?? "", url: t.url ?? "", openedAt: date(t.openedAt), lastAccessed: date(t.lastAccessed),
                 active: t.active ?? false, pinned: t.pinned ?? false, paused: t.discarded ?? false,
                 audible: t.audible ?? false, incognito: t.incognito ?? false)
    }
  }

  // MARK: Places

  /// `~/Library/Application Support/Sweep/Browser`: one socket per running host, named `<browser>-<pid>.sock`.
  public static func socketFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Application Support/Sweep/Browser", isDirectory: true)
  }

  /// Where Sweep keeps the copy of the extension that the browser loads, so it survives reinstalling Sweep.
  public static func extensionFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Application Support/Sweep/BrowserExtension", isDirectory: true)
  }

  /// The browser that started a host, from the program path of the host's parent process: the first `.app`
  /// folder in the path whose bundle id Sweep knows (helpers inside the app are skipped over).
  public static func browser(forExecutablePath path: String, bundleID: (URL) -> String? = { Bundle(url: $0)?.bundleIdentifier }) -> BrowserKind? {
    var url = URL(fileURLWithPath: path)
    var candidates: [URL] = []
    while url.path != "/" {
      if url.pathExtension == "app" { candidates.append(url) }
      url.deleteLastPathComponent()
    }
    // Outermost first: Chrome's helpers live in `Google Chrome.app/.../Google Chrome Helper.app`.
    for c in candidates.reversed() { if let id = bundleID(c), let k = BrowserKind(bundleID: id) { return k } }
    return nil
  }
}

/// Writes, checks and removes the host manifest in each browser's `NativeMessagingHosts` folder.
public enum BrowserHostManifest {
  public static var fileName: String { BrowserBridge.hostName + ".json" }

  public static func json(hostPath: String) -> Data {
    let m: [String: Any] = [
      "name": BrowserBridge.hostName,
      "description": "Sweep browser tabs bridge",
      "path": hostPath,
      "type": "stdio",
      "allowed_origins": [BrowserBridge.allowedOrigin],
    ]
    return (try? JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys])) ?? Data()
  }

  /// Browsers installed for this user: their support folder exists. Sweep never creates one.
  public static func installedBrowsers(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [BrowserKind] {
    BrowserKind.allCases.filter {
      var dir: ObjCBool = false
      return FileManager.default.fileExists(atPath: supportURL(home).appendingPathComponent($0.supportFolder).path, isDirectory: &dir) && dir.boolValue
    }
  }

  static func supportURL(_ home: URL) -> URL { home.appendingPathComponent("Library/Application Support", isDirectory: true) }

  public static func manifestURL(_ k: BrowserKind, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    supportURL(home).appendingPathComponent(k.nativeHostsFolder, isDirectory: true).appendingPathComponent(fileName)
  }

  /// Writes the manifest for every installed browser where it is missing or different. Returns the browsers written.
  @discardableResult
  public static func install(hostPath: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [BrowserKind] {
    let data = json(hostPath: hostPath)
    var written: [BrowserKind] = []
    for k in installedBrowsers(home: home) {
      let url = manifestURL(k, home: home)
      if (try? Data(contentsOf: url)) == data { continue }
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
      written.append(k)
    }
    return written
  }

  /// True when any browser has Sweep's manifest (the owner turned the extension on).
  public static func isInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
    BrowserKind.allCases.contains { FileManager.default.fileExists(atPath: manifestURL($0, home: home).path) }
  }

  public static func remove(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
    for k in BrowserKind.allCases { try? FileManager.default.removeItem(at: manifestURL(k, home: home)) }
  }
}
