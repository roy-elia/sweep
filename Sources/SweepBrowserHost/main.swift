import Darwin
import Foundation
import SweepCore

// Sweep's native messaging host. The browser starts it when Sweep's extension connects and passes the calling
// extension's origin as the first argument. It relays frames between the browser (stdin/stdout) and Sweep
// (a Unix socket in ~/Library/Application Support/Sweep/Browser, owner-only), keeps the latest `hello` and
// `snapshot` for Sweep to read when it connects, and exits when the browser closes stdin.

let origin = CommandLine.arguments.dropFirst().first ?? ""
guard origin == BrowserBridge.allowedOrigin else {
  FileHandle.standardError.write(Data("sweep-browser-host: refusing caller \(origin)\n".utf8))
  exit(1)
}

/// The browser that started this host, from the parent process's program path.
func parentBrowser() -> BrowserKind? {
  var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
  guard proc_pidpath(getppid(), &buf, UInt32(buf.count)) > 0 else { return nil }
  return BrowserBridge.browser(forExecutablePath: String(cString: buf))
}

let browser = parentBrowser() ?? .chrome
/// The browser's `.app` folder, for the pop-up's usage figures.
let browserBundle: String? = {
  var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
  guard proc_pidpath(getppid(), &buf, UInt32(buf.count)) > 0 else { return nil }
  return BrowserBridge.bundlePath(forExecutablePath: String(cString: buf))
}()
let folder = BrowserBridge.socketFolder()
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let socketPath = folder.appendingPathComponent("\(browser.rawValue)-\(getpid()).sock").path

let lock = NSLock()
var client: Int32 = -1
var latestHello: Data?
var latestSnapshot: Data?

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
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

func cleanUpAndExit(_ code: Int32) -> Never {
  unlink(socketPath)
  exit(code)
}

// Listen.
let listener = socket(AF_UNIX, SOCK_STREAM, 0)
guard listener >= 0 else { cleanUpAndExit(1) }
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
let pathBytes = Array(socketPath.utf8CString)
guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { cleanUpAndExit(1) }
withUnsafeMutableBytes(of: &addr.sun_path) { dst in pathBytes.withUnsafeBytes { dst.copyMemory(from: $0) } }
unlink(socketPath)
let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
guard bound == 0, listen(listener, 4) == 0 else { cleanUpAndExit(1) }
chmod(socketPath, 0o600)
signal(SIGPIPE, SIG_IGN)
signal(SIGTERM) { _ in unlink(socketPath); _exit(0) }

// Sweep → browser: one client at a time; a new connection replaces the old one.
Thread.detachNewThread {
  while true {
    let fd = accept(listener, nil, nil)
    guard fd >= 0 else { continue }
    // Only the same user may connect (the socket is 0600 as well).
    var uid: uid_t = 0, gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { close(fd); continue }
    lock.lock()
    if client >= 0 { close(client) }
    client = fd
    for f in [latestHello, latestSnapshot].compactMap({ $0 }) { _ = writeAll(fd, BrowserBridge.frame(f)) }
    lock.unlock()
    Thread.detachNewThread {
      var buffer = Data()
      var chunk = [UInt8](repeating: 0, count: 65536)
      while true {
        let n = read(fd, &chunk, chunk.count)
        guard n > 0 else { break }
        buffer.append(chunk, count: n)
        guard let frames = BrowserBridge.unframe(&buffer, limit: BrowserBridge.maxFrameToBrowser) else { break }
        for f in frames {
          lock.lock(); _ = writeAll(STDOUT_FILENO, BrowserBridge.frame(f)); lock.unlock()
        }
      }
      lock.lock()
      if client == fd { client = -1 }
      lock.unlock()
      close(fd)
    }
  }
}

// Browser → Sweep, on the main thread until the browser closes stdin.
var buffer = Data()
var chunk = [UInt8](repeating: 0, count: 65536)
while true {
  let n = read(STDIN_FILENO, &chunk, chunk.count)
  if n < 0 && errno == EINTR { continue }
  guard n > 0 else { break }
  buffer.append(chunk, count: n)
  guard let frames = BrowserBridge.unframe(&buffer) else { break }
  for f in frames {
    // The pop-up's own requests: answered here, so they work while Sweep is closed.
    switch BrowserBridge.messageType(f) {
    case "usage":
      let u = browserBundle.map { BrowserProcessUsage.sample(bundlePath: $0) } ?? BrowserUsage()
      lock.lock(); _ = writeAll(STDOUT_FILENO, BrowserBridge.frame(BrowserBridge.usageReply(u))); lock.unlock()
      continue
    case "openSweep":
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      p.arguments = ["sweep://browser-tabs"]
      try? p.run()
      continue
    default: break
    }
    lock.lock()
    switch BrowserBridge.messageType(f) {
    case "hello": latestHello = f
    case "snapshot": latestSnapshot = f
    default: break
    }
    if client >= 0, !writeAll(client, BrowserBridge.frame(f)) { close(client); client = -1 }
    lock.unlock()
  }
}
cleanUpAndExit(0)
