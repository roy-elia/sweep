import CoreServices
import Darwin
import Foundation

// MARK: - Which maintenance tasks apply

/// Where a task list is shown: the Performance module (and Toolkit) or the Quick Check card.
public enum MaintenanceFlow: Sendable { case module, quickCheck }

/// Facts about this Mac that decide which maintenance tasks are worth offering.
public struct MaintenanceContext: Sendable {
  public var isAppleSilicon: Bool
  public var macOSMajor: Int
  public var rootIsAPFS: Bool
  public var hasTimeMachineSnapshots: Bool
  public var hasPeriodicTool: Bool

  public init(isAppleSilicon: Bool, macOSMajor: Int, rootIsAPFS: Bool, hasTimeMachineSnapshots: Bool, hasPeriodicTool: Bool) {
    self.isAppleSilicon = isAppleSilicon; self.macOSMajor = macOSMajor; self.rootIsAPFS = rootIsAPFS
    self.hasTimeMachineSnapshots = hasTimeMachineSnapshots; self.hasPeriodicTool = hasPeriodicTool
  }

  /// Reads the real Mac. Runs `tmutil listlocalsnapshots /` (read-only).
  public static func current() -> MaintenanceContext {
    MaintenanceContext(isAppleSilicon: MachineInfo.isAppleSilicon,
                       macOSMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                       rootIsAPFS: MachineInfo.fileSystemType("/") == "apfs",
                       hasTimeMachineSnapshots: LocalSnapshotGate.hasTimeMachineSnapshots(volume: "/"),
                       hasPeriodicTool: FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic"))
  }
}

extension MaintenanceTask {
  /// Whether the task is offered at all in a flow on this Mac.
  public func isAvailable(in flow: MaintenanceFlow, _ c: MaintenanceContext) -> Bool {
    switch self {
    case .freeRAM: flow == .module && !c.isAppleSilicon
    // The periodic scripts went away with macOS 14 (the audit reads the gate as "before 14").
    case .periodicScripts: c.macOSMajor < 14 && c.hasPeriodicTool
    case .flushDNS, .freePurgeable: true
    case .thinSnapshots: flow == .module && c.rootIsAPFS && c.hasTimeMachineSnapshots
    case .speedUpMail, .reindexSpotlight, .repairPermissions: flow == .module
    // Tasks not offered in Performance; kept in code for the menu-bar extras.
    case .rebuildLaunchServices, .clearFontCaches: false
    }
  }

  /// Tasks that run inside Sweep instead of through a shell.
  /// How long the helper lets a task run (Reset Home Permissions stops when it hangs: "Waiting for
  /// repair disk permissions script timed out"). Under the helper connection's own 600 s wait.
  public var timeLimit: TimeInterval? { self == .repairPermissions ? 480 : nil }

  public var runsInProcess: Bool {
    self == .freeRAM || self == .speedUpMail || (self == .freePurgeable && PurgeableSpace.isAvailable)
  }
}

public enum MachineInfo {
  public static var isAppleSilicon: Bool {
    var v: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("hw.optional.arm64", &v, &size, nil, 0) == 0 && v == 1
  }

  /// "apfs", "hfs", … for the volume holding `path`.
  public static func fileSystemType(_ path: String) -> String? {
    var s = statfs()
    guard statfs(path, &s) == 0 else { return nil }
    return withUnsafeBytes(of: &s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }
}

/// Local Time Machine snapshots decide whether thinning is offered.
public enum LocalSnapshotGate {
  /// True when `tmutil listlocalsnapshots` wrote nothing to stderr and listed a Time Machine snapshot.
  public static func parse(stdout: String, stderr: String) -> Bool {
    guard stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    return stdout.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("com.apple.TimeMachine") }
  }

  public static func hasTimeMachineSnapshots(volume: String) -> Bool {
    guard let r = Shell.capture("/usr/bin/tmutil", ["listlocalsnapshots", volume]) else { return false }
    return parse(stdout: r.out, stderr: r.err)
  }

  /// Frees up to 1 GiB held by local snapshots, at the highest urgency.
  public static let thinCommand = "tmutil thinlocalsnapshots / 1073741824 3"
}

enum Shell {
  static func capture(_ path: String, _ args: [String]) -> (out: String, err: String, status: Int32)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return nil }
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self), p.terminationStatus)
  }
}

// MARK: - Free up RAM

/// Puts memory under pressure for a moment so macOS drops cached and inactive pages, then gives
/// everything back. Runs as the user; no administrator rights.
public enum MemoryReleaser {
  public struct Pages: Sendable { public var free: Int64; public var inactive: Int64 }

  /// Free and inactive memory in bytes, from the VM statistics.
  public static func pages() -> Pages? {
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &stats) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return nil }
    let page = Int64(vm_kernel_page_size)
    return Pages(free: Int64(stats.free_count) * page, inactive: Int64(stats.inactive_count) * page)
  }

  /// The most it will ever take: free plus inactive memory, less a reserve so the Mac stays responsive.
  public static func budget(_ p: Pages, physical: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)) -> Int64 {
    max(0, p.free + p.inactive - physical / 20)
  }

  /// Allocates, fills and releases memory in chunks. Stops at `limit` (default: the budget), when an
  /// allocation fails, when free memory runs low, after `timeout` seconds or when cancelled.
  /// Returns the bytes it held at the peak.
  @discardableResult
  public static func run(limit: Int64? = nil, chunk: Int = 64 << 20, timeout: TimeInterval = 30,
                         isCancelled: () -> Bool = { false }) -> Int64 {
    guard let start = pages() else { return 0 }
    let cap = limit.map { min($0, budget(start)) } ?? budget(start)
    let reserve = Int64(ProcessInfo.processInfo.physicalMemory) / 20
    let deadline = Date().addingTimeInterval(timeout)
    var held: [(UnsafeMutableRawPointer, Int)] = []
    defer { held.forEach { munmap($0.0, $0.1) } }
    var total: Int64 = 0
    var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
    while total < cap, Date() < deadline, !isCancelled() {
      let size = Int(min(Int64(chunk), cap - total))
      let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
      guard let p, p != MAP_FAILED else { break }
      held.append((p, size))
      // Fill with varied data so the memory compressor cannot squeeze it to nothing.
      let words = p.bindMemory(to: UInt64.self, capacity: size / 8)
      for i in 0..<(size / 8) {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        words[i] = seed
      }
      total += Int64(size)
      if let now = pages(), now.free + now.inactive < reserve { break }
    }
    return total
  }
}

// MARK: - Purgeable space

/// The system's own purgeable-space recovery (CacheDelete), loaded at run time so nothing links
/// against the private framework. When it is missing, callers fall back to the shell commands.
public enum PurgeableSpace {
  private typealias EstimateFn = @convention(c) (CFURL) -> Int64
  private typealias Callback = @convention(block) (Int32, Int64, UnsafeRawPointer?) -> Int32
  private typealias StartFn = @convention(c) (CFURL, Int64, Int32, UnsafeMutablePointer<UnsafeRawPointer?>, DispatchQueue, @escaping Callback) -> Void
  private typealias CancelFn = @convention(c) (UnsafeRawPointer) -> Void

  private struct Symbols: @unchecked Sendable {
    let estimate: EstimateFn
    let start: StartFn
    let cancel: CancelFn?
  }

  private static let symbols: Symbols? = {
    guard let h = dlopen("/System/Library/PrivateFrameworks/CacheDelete.framework/CacheDelete", RTLD_LAZY | RTLD_LOCAL),
          let e = dlsym(h, "CSDiskSpaceGetRecoveryEstimate"), let s = dlsym(h, "CSDiskSpaceStartRecovery") else { return nil }
    return Symbols(estimate: unsafeBitCast(e, to: EstimateFn.self), start: unsafeBitCast(s, to: StartFn.self),
                   cancel: dlsym(h, "CSDiskSpaceCancelRecovery").map { unsafeBitCast($0, to: CancelFn.self) })
  }()

  public static var isAvailable: Bool { symbols != nil }

  /// How much the system says it can give back on the volume; nil without the API.
  public static func estimate(volume: URL = URL(fileURLWithPath: "/")) -> Int64? {
    guard let s = symbols else { return nil }
    return max(0, s.estimate(volume as CFURL))
  }

  /// Asks the system to free the estimated purgeable space. Returns nil on success, else a message.
  public static func recover(volume: URL = URL(fileURLWithPath: "/"), timeout: TimeInterval = 120) -> String? {
    guard let s = symbols else { return "Purgeable space recovery is not available on this Mac." }
    let wanted = max(0, s.estimate(volume as CFURL))
    guard wanted > 0 else { return nil }
    let free = (try? volume.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).flatMap { $0 }.map(Int64.init) ?? 0
    let (target, overflow) = free.addingReportingOverflow(wanted)
    guard !overflow else { return nil }
    return start(volume: volume, target: target, timeout: timeout)
  }

  /// Starts a recovery until `target` bytes are available and waits for it. The callback reports
  /// (finished, bytes now available, error); an error or reaching the target also ends the wait.
  static func start(volume: URL, target: Int64, timeout: TimeInterval) -> String? {
    guard let s = symbols else { return "Purgeable space recovery is not available on this Mac." }
    let done = DispatchSemaphore(value: 0)
    let queue = DispatchQueue(label: "Sweep.purgeable")
    let finished = FinishFlag()
    let failure = Box()
    let callback: Callback = { isDone, available, error in
      if let error { failure.text = (unsafeBitCast(error, to: CFError.self) as Error).localizedDescription }
      if isDone != 0 || error != nil || available >= target, finished.set() { done.signal() }
      return 0
    }
    var operation: UnsafeRawPointer?
    s.start(volume as CFURL, target, 0, &operation, queue, callback)
    let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
    withExtendedLifetime(queue) {}
    if timedOut {
      if let op = operation { s.cancel?(op) }
      return "Freeing purgeable space took too long and was stopped."
    }
    return failure.text.map { "Could not free purgeable space: \($0)" }
  }

  private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var text: String? { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
  }

  private final class FinishFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    /// True the first time only.
    func set() -> Bool { lock.withLock { defer { value = true }; return !value } }
  }
}

// MARK: - Login items

/// The login items macOS opens for this user (the session login-item list).
public enum LoginItemList {
  public struct Entry: Hashable, Sendable { public let name: String; public let url: URL }

  /// Entries whose app or file still exists. nil when the list cannot be read at all.
  public static func read() -> [Entry]? {
    if let items = sharedList() { return items }
    guard let r = Shell.capture("/usr/bin/sfltool", ["dumpbtm"]), r.status == 0 else { return nil }
    return parseBTM(r.out, uid: getuid())
  }

  /// Removes the entry for `url` from the list. Returns nil on success, else a message.
  public static func remove(_ url: URL) -> String? {
    guard let list = LSSharedFileListCreate(nil, kLSSharedFileListSessionLoginItems.takeUnretainedValue(), nil)?.takeRetainedValue() else {
      return "The login item list is not available."
    }
    var seed: UInt32 = 0
    let snapshot = LSSharedFileListCopySnapshot(list, &seed)?.takeRetainedValue() as? [LSSharedFileListItem] ?? []
    let target = url.standardizedFileURL.resolvingSymlinksInPath().path
    guard let item = snapshot.first(where: { resolved($0)?.standardizedFileURL.resolvingSymlinksInPath().path == target }) else {
      return "Not in the login item list."
    }
    let status = LSSharedFileListItemRemove(list, item)
    return status == noErr ? nil : "Could not remove the login item (error \(status))."
  }

  private static func resolved(_ item: LSSharedFileListItem) -> URL? {
    LSSharedFileListItemCopyResolvedURL(item, UInt32(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes), nil)?
      .takeRetainedValue() as URL?
  }

  private static func sharedList() -> [Entry]? {
    guard let list = LSSharedFileListCreate(nil, kLSSharedFileListSessionLoginItems.takeUnretainedValue(), nil)?.takeRetainedValue() else { return nil }
    var seed: UInt32 = 0
    guard let snapshot = LSSharedFileListCopySnapshot(list, &seed)?.takeRetainedValue() as? [LSSharedFileListItem] else { return nil }
    return snapshot.compactMap { item in
      guard let url = resolved(item), FileManager.default.fileExists(atPath: url.path) else { return nil }
      let name = (LSSharedFileListItemCopyDisplayName(item).takeRetainedValue() as String)
      return Entry(name: name.isEmpty ? FileManager.default.displayName(atPath: url.path) : name, url: url)
    }
  }

  /// Reads `sfltool dumpbtm`: enabled app entries in this user's section whose path exists.
  public static func parseBTM(_ text: String, uid: uid_t, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [Entry] {
    var entries: [Entry] = [], inUser = false
    var name = "", type = "", disposition = "", url: URL?
    func flush() {
      if inUser, type.hasPrefix("app"), disposition.contains("enabled"), let u = url, exists(u.path) {
        entries.append(Entry(name: name.isEmpty ? u.deletingPathExtension().lastPathComponent : name, url: u))
      }
      name = ""; type = ""; disposition = ""; url = nil
    }
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("Records for UID") {
        flush()
        inUser = line.dropFirst("Records for UID".count).trimmingCharacters(in: .whitespaces).split(separator: " ").first == "\(uid)"
      } else if line.hasPrefix("#"), line.hasSuffix(":") {
        flush()
      } else if let (k, v) = field(line) {
        switch k {
        case "Name": name = v
        case "Type": type = v
        case "Disposition": disposition = v
        case "URL": url = URL(string: v).flatMap { $0.isFileURL ? $0 : nil }
        default: break
        }
      }
    }
    flush()
    return entries
  }

  private static func field(_ line: String) -> (String, String)? {
    guard let r = line.range(of: ": ") else { return nil }
    return (String(line[..<r.lowerBound]), String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces))
  }
}

// MARK: - Background items

/// How to stop and remove launch agents and daemons: stop the job, then move its plist to the Trash.
public enum BackgroundItemRemoval {
  public struct Plan: Equatable, Sendable {
    /// `launchctl` arguments run as the user, one job each (agents in this user's GUI session).
    public var userStops: [[String]] = []
    /// Plists the user can move to the Trash.
    public var userTrash: [URL] = []
    /// Daemons: stopped and moved to the Trash in one administrator command.
    public var adminItems: [(label: String, plist: URL)] = []

    public static func == (a: Plan, b: Plan) -> Bool {
      a.userStops == b.userStops && a.userTrash == b.userTrash
        && a.adminItems.map(\.label) == b.adminItems.map(\.label) && a.adminItems.map(\.plist) == b.adminItems.map(\.plist)
    }
  }

  /// The job label in a plist, or its file name when it cannot be read (root-only daemons).
  public static func label(of plist: URL) -> String {
    if let data = try? Data(contentsOf: plist),
       let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
       let label = dict["Label"] as? String, !label.isEmpty { return label }
    return plist.deletingPathExtension().lastPathComponent
  }

  public static func plan(_ plists: [URL], uid: uid_t = getuid()) -> Plan {
    var p = Plan()
    for url in plists {
      let label = label(of: url)
      if url.deletingLastPathComponent().lastPathComponent == "LaunchDaemons" {
        p.adminItems.append((label, url))
      } else {
        p.userStops.append(["bootout", "gui/\(uid)/\(label)"])
        p.userTrash.append(url)
      }
    }
    return p
  }

  /// The administrator shell command for daemons and for agent plists the user could not move.
  /// `destination` names the Trash path for each plist.
  /// `adminCommand` as helper operations.
  public static func adminOps(daemons: [(label: String, plist: URL)], plists: [URL], destination: (URL) -> URL) -> [RootOp] {
    daemons.map { RootOp.bootout("system/" + $0.label) } + (daemons.map(\.plist) + plists).map { RootOp.trash(from: $0.path, to: destination($0).path) }
  }

  public static func adminCommand(daemons: [(label: String, plist: URL)], plists: [URL], destination: (URL) -> URL) -> String {
    func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    let stops = daemons.map { "/bin/launchctl bootout \(quote("system/" + $0.label)) 2>/dev/null" }
    let moves = (daemons.map(\.plist) + plists).map { "/bin/mv -n \(quote($0.path)) \(quote(destination($0).path))" }
    return (stops.map { $0 + " || true" } + moves).joined(separator: "; ")
  }
}
