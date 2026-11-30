import AppKit
import Darwin
import SweepCore

/// Sweep's side of the browser extension bridge: connects to every host socket, receives tab snapshots and sends
/// requests (close, pause, resume, focus). One connection per browser profile.
final class BrowserBridgeClient: @unchecked Sendable {
  static let shared = BrowserBridgeClient()

  struct Connection { let browser: BrowserKind; let fd: Int32 }
  private let lock = NSLock()
  private var connections: [String: Connection] = [:]   // by socket path

  /// Called on a background thread with the socket path, its browser and the latest snapshot (nil: disconnected).
  var onSnapshot: @Sendable (String, BrowserKind, BrowserBridge.Snapshot?) -> Void = { _, _, _ in }

  /// Connects to sockets not yet connected and removes sockets nobody listens on.
  func connectAll() {
    let folder = BrowserBridge.socketFolder()
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where name.hasSuffix(".sock") {
      let path = folder.appendingPathComponent(name).path
      guard let kind = BrowserKind(rawValue: String(name.prefix { $0 != "-" })) else { continue }
      lock.lock(); let known = connections[path] != nil; lock.unlock()
      if known { continue }
      let fd = Self.connect(path)
      if fd < 0 {
        if errno == ECONNREFUSED { unlink(path) }   // the host is gone
        continue
      }
      lock.lock(); connections[path] = Connection(browser: kind, fd: fd); lock.unlock()
      if let v = BrowserBridgeSetup.bundledVersion, let data = try? JSONEncoder().encode(BrowserBridge.Welcome(bundledExtensionVersion: v)) {
        _ = Self.writeAll(fd, BrowserBridge.frame(data))
      }
      Thread.detachNewThread { [weak self] in self?.read(path: path, browser: kind, fd: fd) }
    }
  }

  var connectedBrowsers: Set<BrowserKind> { lock.lock(); defer { lock.unlock() }; return Set(connections.values.map(\.browser)) }

  /// Sends a request to the host at `path`.
  @discardableResult
  func send(_ command: BrowserBridge.Command, to path: String) -> Bool {
    lock.lock(); let c = connections[path]; lock.unlock()
    guard let c, let data = try? JSONEncoder().encode(command) else { return false }
    return Self.writeAll(c.fd, BrowserBridge.frame(data))
  }

  private func read(path: String, browser: BrowserKind, fd: Int32) {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 65536)
    let decoder = JSONDecoder()
    loop: while true {
      let n = Darwin.read(fd, &chunk, chunk.count)
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { break }
      buffer.append(chunk, count: n)
      guard let frames = BrowserBridge.unframe(&buffer) else { break }
      for f in frames where BrowserBridge.messageType(f) == "snapshot" {
        if let s = try? decoder.decode(BrowserBridge.Snapshot.self, from: f) { onSnapshot(path, browser, s) }
      }
    }
    lock.lock(); connections[path] = nil; lock.unlock()
    close(fd)
    onSnapshot(path, browser, nil)
  }

  private static func connect(_ path: String) -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return -1 }
    withUnsafeMutableBytes(of: &addr.sun_path) { dst in bytes.withUnsafeBytes { dst.copyMemory(from: $0) } }
    let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    if r != 0 { let e = errno; close(fd); errno = e; return -1 }
    return fd
  }

  private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
      var off = 0
      while off < raw.count {
        let n = write(fd, raw.baseAddress! + off, raw.count - off)
        if n <= 0 { if n < 0 && errno == EINTR { continue }; return false }
        off += n
      }
      return true
    }
  }
}

/// Turning the extension on and off: copies the extension where the browser loads it from and writes the host
/// manifests. Sweep cannot load or remove the extension itself; the owner does that in the browser.
enum BrowserBridgeSetup {
  /// The host program: inside the app, or next to the debug binary.
  static var hostPath: String? {
    let inApp = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sweep-browser-host")
    if FileManager.default.isExecutableFile(atPath: inApp.path) { return inApp.path }
    let dev = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("SweepBrowserHost")
    return dev.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0.path : nil }
  }

  /// The extension shipped with Sweep: in the app's resources, or the source tree for a debug binary.
  static var bundledExtension: URL? {
    if let r = Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension"), FileManager.default.fileExists(atPath: r.appendingPathComponent("manifest.json").path) { return r }
    var dir = Bundle.main.executableURL?.deletingLastPathComponent()
    while let d = dir, d.path != "/" {
      let c = d.appendingPathComponent("Resources/BrowserExtension")
      if FileManager.default.fileExists(atPath: c.appendingPathComponent("manifest.json").path) { return c }
      dir = d.deletingLastPathComponent()
    }
    return nil
  }

  static func version(of folder: URL) -> String? {
    guard let d = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
          let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return m["version"] as? String
  }

  static var bundledVersion: String? { bundledExtension.flatMap(version(of:)) }
  static var isOn: Bool { BrowserHostManifest.isInstalled() }

  /// Copies the extension and writes the manifests. Returns an error message, or nil.
  static func turnOn() -> String? {
    guard let host = hostPath else { return "Sweep's browser helper is missing from the app." }
    guard let src = bundledExtension else { return "Sweep's browser extension is missing from the app." }
    do {
      try copyExtension(from: src)
      let browsers = BrowserHostManifest.installedBrowsers()
      guard !browsers.isEmpty else { return "No supported browser is installed." }
      try BrowserHostManifest.install(hostPath: host)
    } catch { return error.localizedDescription }
    return nil
  }

  static func turnOff() {
    BrowserHostManifest.remove()
    try? FileManager.default.removeItem(at: BrowserBridge.extensionFolder())
  }

  /// At launch: keep the manifests pointing at this copy of Sweep and the extension copy up to date.
  static func refreshIfOn() {
    guard isOn, let host = hostPath else { return }
    try? BrowserHostManifest.install(hostPath: host)
    if let src = bundledExtension, version(of: src) != version(of: BrowserBridge.extensionFolder()) { try? copyExtension(from: src) }
  }

  private static func copyExtension(from src: URL) throws {
    let dst = BrowserBridge.extensionFolder()
    let fm = FileManager.default
    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
    let tmp = dst.deletingLastPathComponent().appendingPathComponent("BrowserExtension.new")
    try? fm.removeItem(at: tmp)
    try fm.copyItem(at: src, to: tmp)
    if fm.fileExists(atPath: dst.path) { _ = try fm.replaceItemAt(dst, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: dst) }
  }
}
