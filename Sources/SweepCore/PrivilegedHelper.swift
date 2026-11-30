import Foundation
import Security

/// Sweep's privileged helper: a small root daemon, installed once with the administrator password. It measures
/// folders macOS keeps root-only (the system caches and logs) and runs Sweep's few root operations (`RootOp`:
/// moving system junk to the Trash, stopping system launch jobs, maintenance tasks), so cleaning needs no password,
/// It never deletes: files only move into the caller's own Trash.
public enum SweepHelper {
  public static let label = "local.sweep.helper"
  /// Raise when the helper's behaviour changes; Settings then offers an update. Rebuilds alone do not.
  public static let version = "5"
  public static let installedBinary = "/Library/PrivilegedHelperTools/local.sweep.helper"
  public static let launchdPlist = "/Library/LaunchDaemons/local.sweep.helper.plist"
  /// Inside Sweep.app.
  public static let bundledPath = "Contents/Library/LaunchServices/local.sweep.helper"

  /// Only processes signed as Sweep with Sweep's own certificate may talk to the helper.
  public static let clientRequirement =
    #"identifier "local.sweep" and certificate leaf = H"412b28b8db950e2e8af30ab02e5491d6945fc841""#

  /// Folders whose direct children the helper will measure. Nothing outside them, ever.
  public static let allowedRoots = ["/Library/Caches", "/System/Library/Caches", "/Library/Logs", "/private/var/log"]

  /// True when `path` is an existing direct child of an allowed root, reached without symlinks.
  public static func isAllowed(_ path: String, roots: [String] = allowedRoots) -> Bool {
    guard path.hasPrefix("/"), !path.contains("/../"), !path.hasSuffix("/..") else { return false }
    let url = URL(fileURLWithPath: path)
    let parent = url.deletingLastPathComponent().path
    guard roots.contains(parent) else { return false }
    var st = stat()
    guard lstat(path, &st) == 0, st.st_mode & S_IFMT != S_IFLNK else { return false }
    // The parent itself must be the real folder, not a link to somewhere else.
    return url.deletingLastPathComponent().resolvingSymlinksInPath().path == URL(fileURLWithPath: parent).resolvingSymlinksInPath().path
  }

  /// Allocated size of each allowed path; others are left out of the answer.
  public static func measure(_ paths: [String], roots: [String] = allowedRoots) -> [String: Int64] {
    var out: [String: Int64] = [:]
    for p in paths.prefix(500) where isAllowed(p, roots: roots) {
      out[p] = FileSizer.size(of: URL(fileURLWithPath: p))
    }
    return out
  }

  /// The script one administrator prompt runs to install (or update) the helper from `bundled`.
  public static func installScript(bundled: String) -> String {
    let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
    <key>Label</key><string>\(label)</string>
    <key>ProgramArguments</key><array><string>\(installedBinary)</string></array>
    <key>MachServices</key><dict><key>\(label)</key><true/></dict>
    </dict></plist>
    """
    let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    return [
      "launchctl bootout system/\(label) 2>/dev/null || true",
      "mkdir -p /Library/PrivilegedHelperTools",
      "cp \(q(bundled)) \(installedBinary)",
      "chown root:wheel \(installedBinary)",
      "chmod 755 \(installedBinary)",
      "printf %s \(q(plist)) > \(launchdPlist)",
      "chown root:wheel \(launchdPlist)",
      "chmod 644 \(launchdPlist)",
      "launchctl bootstrap system \(launchdPlist)",
    ].joined(separator: " && ")
  }

  /// Stops the helper and moves its two files into `trash` (the user's Trash).
  public static func removeScript(trash: String, stamp: String) -> String {
    let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    return [
      "launchctl bootout system/\(label) 2>/dev/null || true",
      "[ ! -e \(launchdPlist) ] || mv -n \(launchdPlist) \(q(trash + "/local.sweep.helper \(stamp).plist"))",
      "[ ! -e \(installedBinary) ] || mv -n \(installedBinary) \(q(trash + "/local.sweep.helper \(stamp)"))",
    ].joined(separator: "; ")
  }

  public enum State: Equatable, Sendable { case notInstalled, outdated, installed }

  /// Asks the installed helper for its version (`--version`, run as this user, no privileges).
  public static func state(appBundle: URL) -> State {
    let fm = FileManager.default
    guard fm.fileExists(atPath: launchdPlist), fm.isExecutableFile(atPath: installedBinary) else { return .notInstalled }
    return installedVersion() == version ? .installed : .outdated
  }

  /// What the installed helper says its version is (nil when it does not answer).
  public static var installedVersionText: String? { installedVersion() }

  static func installedVersion(timeout: TimeInterval = 3) -> String? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: installedBinary)
    p.arguments = ["--version"]
    p.standardOutput = out; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    // An old helper without --version starts listening instead of answering; stop it.
    if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
    return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// What the helper answers over XPC.
@objc public protocol SweepHelperProtocol {
  func measure(_ paths: [String], reply: @escaping ([String: NSNumber]) -> Void)
  /// Runs JSON-encoded `[RootOp]`; replies with the error text, or nil when every operation succeeded.
  func perform(_ ops: Data, reply: @escaping (String?) -> Void)
  /// Replaces the installed helper with the binary at `path` when it is signed as Sweep's helper with Sweep's
  /// certificate, then quits so launchd starts the new copy. Lets a new Sweep update its helper without a password.
  func update(_ path: String, reply: @escaping (String?) -> Void)
}

extension SweepHelper {
  /// The signature a replacement helper must carry: Sweep's helper identifier and Sweep's own certificate.
  public static let helperRequirement =
    #"identifier "local.sweep.helper" and certificate leaf = H"412b28b8db950e2e8af30ab02e5491d6945fc841""#

  /// True when the file at `path` is a regular file whose signature is valid and meets `helperRequirement`.
  public static func isSweepHelper(_ path: String, requirement: String = helperRequirement) -> Bool {
    var st = stat()
    guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return false }
    var code: SecStaticCode?, req: SecRequirement?
    guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
    return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), req) == errSecSuccess
  }

  /// Copies a verified helper over `target` (as root): to a temporary file beside it, checked again there, then renamed.
  public static func replaceHelper(from source: String, target: String = installedBinary) -> String? {
    guard isSweepHelper(source) else { return "Not Sweep's helper." }
    let tmp = target + ".new"
    unlink(tmp)
    do { try FileManager.default.copyItem(atPath: source, toPath: tmp) } catch { return error.localizedDescription }
    guard chown(tmp, 0, 0) == 0 || getuid() != 0, chmod(tmp, 0o755) == 0, isSweepHelper(tmp) else { unlink(tmp); return "Copy failed its check." }
    guard rename(tmp, target) == 0 else { unlink(tmp); return String(cString: strerror(errno)) }
    return nil
  }

  /// Runs `ops` as root for the caller (`uid`). Each one is checked first; a refused one is reported, never run.
  public static func perform(_ ops: [RootOp], uid: uid_t) -> String? {
    guard let pw = getpwuid(uid), let name = String(validatingCString: pw.pointee.pw_name),
          let dir = String(validatingCString: pw.pointee.pw_dir) else { return "Unknown user." }
    let home = URL(fileURLWithPath: dir)
    var errors: [String] = []
    for op in ops.prefix(2000) {
      guard let steps = RootOpPolicy.steps(op, home: home, user: name) else { errors.append("Refused: \(op)"); continue }
      for step in steps {
        if let e = run(step) { errors.append(e); break }
      }
    }
    return errors.isEmpty ? nil : errors.joined(separator: "\n")
  }

  /// Runs one step; the error text, or nil when it worked. A step with a time limit is stopped when it runs over.
  static func run(_ step: RootOpPolicy.Step) -> String? {
    let p = Process(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: step.argv[0])
    p.arguments = Array(step.argv.dropFirst())
    p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"].merging(step.env) { $1 }
    p.standardOutput = FileHandle.nullDevice; p.standardError = err
    let exited = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in exited.signal() }
    do { try p.run() } catch { return error.localizedDescription }
    // Collected as it arrives: another process that inherited the pipe can keep it open long after this one
    // has exited, and what was already written must not be lost to that wait.
    final class Text: @unchecked Sendable {
      private let lock = NSLock(); private var data = Data()
      func add(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
      var value: String { lock.lock(); defer { lock.unlock() }; return String(data: data, encoding: .utf8) ?? "" }
    }
    let text = Text(), read = DispatchSemaphore(value: 0)
    err.fileHandleForReading.readabilityHandler = { h in
      let d = h.availableData
      if d.isEmpty { h.readabilityHandler = nil; read.signal() } else { text.add(d) }
    }
    if exited.wait(timeout: step.timeout.map { .now() + $0 } ?? .distantFuture) == .timedOut {
      p.terminate()
      if exited.wait(timeout: .now() + 5) == .timedOut { kill(p.processIdentifier, SIGKILL) }
      return "Waiting for the task timed out."
    }
    // A child left holding the pipe open must not hold the helper up.
    _ = read.wait(timeout: .now() + (text.value.isEmpty ? 10 : 0.5))
    err.fileHandleForReading.readabilityHandler = nil
    let message = text.value.trimmingCharacters(in: .whitespacesAndNewlines)
    // Stopping a job that is not loaded is fine, like the shell fallback's `|| true`.
    guard p.terminationStatus != 0, step.argv[0] != "/bin/launchctl" else { return nil }
    return message.isEmpty ? "\(step.argv[0]) failed" : message
  }
}

/// Asks the installed helper for sizes. Returns nil when it is not installed or does not answer.
public enum SweepHelperClient {
  /// `userService` reaches a copy running in the user's own launchd domain (used only to test it).
  public static func measure(_ paths: [String], timeout: TimeInterval = 60, userService: Bool = false) -> [String: Int64]? {
    guard !paths.isEmpty, userService || FileManager.default.fileExists(atPath: SweepHelper.launchdPlist) else { return nil }
    let c = NSXPCConnection(machServiceName: SweepHelper.label, options: userService ? [] : .privileged)
    c.remoteObjectInterface = NSXPCInterface(with: SweepHelperProtocol.self)
    c.resume()
    defer { c.invalidate() }
    let done = DispatchSemaphore(value: 0)
    let box = Box()
    let proxy = c.remoteObjectProxyWithErrorHandler { _ in done.signal() } as? SweepHelperProtocol
    proxy?.measure(paths) { r in box.value = r.mapValues { $0.int64Value }; done.signal() }
    guard proxy != nil, done.wait(timeout: .now() + timeout) == .success else { return nil }
    return box.value
  }

  /// Asks the installed helper (any version that has `update`) to replace itself with the copy inside this Sweep.
  /// Returns nil on success; launchd starts the new copy on the next message.
  public static func update(from bundled: String, timeout: TimeInterval = 30) -> String? {
    guard FileManager.default.fileExists(atPath: SweepHelper.launchdPlist) else { return "Not installed." }
    let c = NSXPCConnection(machServiceName: SweepHelper.label, options: .privileged)
    c.remoteObjectInterface = NSXPCInterface(with: SweepHelperProtocol.self)
    c.resume()
    defer { c.invalidate() }
    let done = DispatchSemaphore(value: 0)
    let box = ReplyBox()
    let proxy = c.remoteObjectProxyWithErrorHandler { e in box.set(e.localizedDescription); done.signal() } as? SweepHelperProtocol
    proxy?.update(bundled) { e in box.set(e); done.signal() }
    guard proxy != nil, done.wait(timeout: .now() + timeout) == .success, let answer = box.get() else { return "No answer." }
    return answer
  }

  /// Runs root operations through the installed helper. nil when the helper is missing, too old or does not answer
  /// (the caller then falls back to the password prompt); otherwise the helper's answer (nil inner value = success).
  public static func perform(_ ops: [RootOp], timeout: TimeInterval = 600) -> String?? {
    guard !ops.isEmpty, SweepHelper.state(appBundle: Bundle.main.bundleURL) == .installed,
          let data = try? JSONEncoder().encode(ops) else { return nil }
    let c = NSXPCConnection(machServiceName: SweepHelper.label, options: .privileged)
    c.remoteObjectInterface = NSXPCInterface(with: SweepHelperProtocol.self)
    c.resume()
    defer { c.invalidate() }
    let done = DispatchSemaphore(value: 0)
    let box = ReplyBox()
    let proxy = c.remoteObjectProxyWithErrorHandler { _ in done.signal() } as? SweepHelperProtocol
    proxy?.perform(data) { e in box.set(e); done.signal() }
    guard proxy != nil, done.wait(timeout: .now() + timeout) == .success, let answer = box.get() else { return nil }
    return .some(answer)
  }

  private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock(); private var v: String??
    func set(_ e: String?) { lock.withLock { v = .some(e) } }
    func get() -> String?? { lock.withLock { v } }
  }

  private final class Box: @unchecked Sendable {
    private let lock = NSLock(); private var v: [String: Int64]?
    var value: [String: Int64]? { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
  }
}
