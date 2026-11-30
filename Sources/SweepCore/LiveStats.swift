import Darwin
import Foundation
import IOKit
import IOKit.ps

/// The live readings the menu-bar panel shows (memory pressure,
/// CPU load, network throughput, the power source, Bluetooth device batteries and the Mac's model name.
/// Rates need two readings, so `LiveSampler` keeps the previous one.
public enum LiveStats {
  /// Memory pressure in percent: what the kernel reports as not free (`kern.memorystatus_level` is the free share).
  public static func memoryPressure() -> Int? {
    var level: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 else { return nil }
    return pressure(freeLevel: Int(level))
  }

  public static func pressure(freeLevel: Int) -> Int { min(100, max(0, 100 - freeLevel)) }

  /// Busy and total CPU ticks over all cores since boot.
  public static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
    var count: mach_msg_type_number_t = 0
    var info: processor_info_array_t?
    var cpus: natural_t = 0
    guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpus, &info, &count) == KERN_SUCCESS, let info else { return nil }
    defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(count) * MemoryLayout<integer_t>.stride)) }
    var busy: UInt64 = 0, total: UInt64 = 0
    for c in 0..<Int(cpus) {
      let base = c * Int(CPU_STATE_MAX)
      let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
      let sys = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
      let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
      let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
      busy += user + sys + nice
      total += user + sys + nice + idle
    }
    return (busy, total)
  }

  /// Bytes received and sent since boot on the interfaces that carry traffic (not loopback).
  public static func networkBytes(interface: String? = nil) -> (received: UInt64, sent: UInt64) {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return (0, 0) }
    defer { freeifaddrs(head) }
    var rx: UInt64 = 0, tx: UInt64 = 0
    var p: UnsafeMutablePointer<ifaddrs>? = first
    while let a = p {
      let name = String(cString: a.pointee.ifa_name)
      if let addr = a.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), let data = a.pointee.ifa_data,
         interface.map({ $0 == name }) ?? name.hasPrefix("en") {
        let d = data.assumingMemoryBound(to: if_data.self).pointee
        rx += UInt64(d.ifi_ibytes); tx += UInt64(d.ifi_obytes)
      }
      p = a.pointee.ifa_next
    }
    return (rx, tx)
  }

  public struct Power: Equatable, Sendable {
    public let percent: Int
    public let charging: Bool
    public let onAC: Bool
  }

  /// The internal battery's charge, or nil on a Mac without one.
  public static func power() -> Power? {
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for ps in list {
      guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
            d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
      let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, max = d[kIOPSMaxCapacityKey] as? Int ?? 100
      return Power(percent: max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur,
                   charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                   onAC: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
    return nil
  }

  public struct Device: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    /// nil when the device reports no battery level.
    public let percent: Int?
    /// "keyboard", "mouse", "trackpad", "headphones" or "device".
    public let kind: String
  }

  /// Connected Bluetooth accessories (keyboards, mice, trackpads, AirPods), with their battery level where they report one.
  public static func devices() -> [Device] {
    var out: [Device] = []
    for cls in ["AppleDeviceManagementHIDEventService", "IOBluetoothDevice"] {
      var it: io_iterator_t = 0
      guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { continue }
      defer { IOObjectRelease(it) }
      var s = IOIteratorNext(it)
      while s != 0 {
        defer { IOObjectRelease(s); s = IOIteratorNext(it) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(s, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as? [String: Any],
              let name = d["Product"] as? String ?? d["Name"] as? String, !name.isEmpty else { continue }
        let pct = d["BatteryPercent"] as? Int
        // HID services without a reading are built-in parts, not accessories; Bluetooth ones are listed anyway.
        guard pct != nil || cls == "IOBluetoothDevice" else { continue }
        if let i = out.firstIndex(where: { $0.name == name }) {
          if out[i].percent == nil, pct != nil { out[i] = Device(name: name, percent: pct, kind: kind(of: name)) }
          continue
        }
        out.append(Device(name: name, percent: pct, kind: kind(of: name)))
      }
    }
    return out.sorted { $0.name < $1.name }
  }

  static func kind(of name: String) -> String {
    let n = name.lowercased()
    if n.contains("keyboard") { return "keyboard" }
    if n.contains("trackpad") { return "trackpad" }
    if n.contains("mouse") { return "mouse" }
    if n.contains("airpods") || n.contains("beats") || n.contains("headphone") { return "headphones" }
    return "device"
  }

  /// The hottest CPU die sensor in °C (Apple silicon's "PMU tdie" sensors), read through IOHID's event system
  /// as Activity Monitor-style tools do; nil where the sensors are not exposed.
  public static func cpuTemperature() -> Double? {
    typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias CopyProp = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias GetFloat = @convention(c) (AnyObject, Int32) -> Double
    guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
    func f<T>(_ n: String) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
    guard let create: Create = f("IOHIDEventSystemClientCreate"), let setMatching: SetMatching = f("IOHIDEventSystemClientSetMatching"),
          let copyServices: CopyServices = f("IOHIDEventSystemClientCopyServices"), let prop: CopyProp = f("IOHIDServiceClientCopyProperty"),
          let event: CopyEvent = f("IOHIDServiceClientCopyEvent"), let value: GetFloat = f("IOHIDEventGetFloatValue"),
          let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
    _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
    guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return nil }
    var readings: [(String, Double)] = []
    for s in services {
      let name = prop(s, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
      // Event type 15 is temperature; its value field is (15 << 16).
      if let e = event(s, 15, 0, 0)?.takeRetainedValue() { readings.append((name, value(e, 15 << 16))) }
    }
    return hottestDie(readings)
  }

  /// The highest plausible reading among CPU die sensors, else among any CPU sensors.
  public static func hottestDie(_ readings: [(String, Double)]) -> Double? {
    let sane = readings.filter { $0.1 > 0 && $0.1 < 130 }
    let die = sane.filter { $0.0.contains("tdie") }.map(\.1)
    let cpu = sane.filter { $0.0.lowercased().contains("cpu") || $0.0.contains("SOC") }.map(\.1)
    return (die.isEmpty ? cpu : die).max()
  }

  /// "MacBook Pro" from the device tree's product name ("MacBook Pro (14-inch, M3, 2023)"), else from the model id.
  public static func modelName() -> String {
    let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
    defer { if entry != 0 { IOObjectRelease(entry) } }
    if entry != 0, let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data {
      let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespaces))
      if !s.isEmpty { return shortModel(s) }
    }
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: max(size, 1))
    sysctlbyname("hw.model", &buf, &size, nil, 0)
    return shortModel(String(cString: buf))
  }

  public static func shortModel(_ raw: String) -> String {
    let base = raw.components(separatedBy: " (").first ?? raw
    for (id, name) in [("MacBookPro", "MacBook Pro"), ("MacBookAir", "MacBook Air"), ("Macmini", "Mac mini"), ("iMac", "iMac"), ("MacPro", "Mac Pro")]
      where base.hasPrefix(id) && base.dropFirst(id.count).first?.isNumber == true { return name }
    return base.isEmpty ? "Mac" : base
  }
}

/// Turns since-boot counters into rates between two readings.
public final class LiveSampler: @unchecked Sendable {
  private var lastCPU: (busy: UInt64, total: UInt64)?
  private var lastNet: (received: UInt64, sent: UInt64, at: Date)?
  public init() {}

  /// CPU load in percent since the previous call (nil on the first).
  public func cpuLoad() -> Int? {
    guard let now = LiveStats.cpuTicks() else { return nil }
    defer { lastCPU = now }
    guard let last = lastCPU else { return nil }
    return Self.load(from: last, to: now)
  }

  public static func load(from a: (busy: UInt64, total: UInt64), to b: (busy: UInt64, total: UInt64)) -> Int? {
    guard b.total > a.total, b.busy >= a.busy else { return nil }
    return Int((Double(b.busy - a.busy) / Double(b.total - a.total) * 100).rounded())
  }

  /// Bytes a second up and down since the previous call (nil on the first).
  public func network(now: Date = Date()) -> (up: Double, down: Double)? {
    let n = LiveStats.networkBytes()
    defer { lastNet = (n.received, n.sent, now) }
    guard let last = lastNet else { return nil }
    let dt = now.timeIntervalSince(last.at)
    guard dt > 0 else { return nil }
    return (Double(n.sent &- last.sent) / dt, Double(n.received &- last.received) / dt)
  }
}

// MARK: Detail readings (menu-bar detail pages)

public extension LiveStats {
  struct Memory: Equatable, Sendable {
    public var total: Int64 = 0, active: Int64 = 0, wired: Int64 = 0, compressed: Int64 = 0, available: Int64 = 0, swapUsed: Int64 = 0
    public init() {}
  }

  /// Active, wired, compressed and available memory (as Activity Monitor counts them) and swap in use.
  static func memory() -> Memory {
    var m = Memory()
    var size = MemoryLayout<UInt64>.size
    var total: UInt64 = 0
    sysctlbyname("hw.memsize", &total, &size, nil, 0)
    m.total = Int64(total)
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let page = Int64(vm_kernel_page_size)
    let kr = withUnsafeMutablePointer(to: &stats) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
    }
    if kr == KERN_SUCCESS {
      m.active = Int64(stats.active_count) * page
      m.wired = Int64(stats.wire_count) * page
      m.compressed = Int64(stats.compressor_page_count) * page
      m.available = max(0, m.total - m.active - m.wired - m.compressed)
    }
    var swap = xsw_usage()
    var ss = MemoryLayout<xsw_usage>.size
    if sysctlbyname("vm.swapusage", &swap, &ss, nil, 0) == 0 { m.swapUsed = Int64(swap.xsu_used) }
    return m
  }

  /// Time since the Mac started.
  static func uptime(now: Date = Date()) -> TimeInterval? {
    var tv = timeval()
    var size = MemoryLayout<timeval>.size
    guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
    return now.timeIntervalSince1970 - Double(tv.tv_sec)
  }

  /// User and system share of CPU time between two tick readings (percent).
  static func cpuSplit(from a: (user: UInt64, system: UInt64, total: UInt64), to b: (user: UInt64, system: UInt64, total: UInt64)) -> (user: Int, system: Int)? {
    guard b.total > a.total else { return nil }
    let t = Double(b.total - a.total)
    return (Int((Double(b.user &- a.user) / t * 100).rounded()), Int((Double(b.system &- a.system) / t * 100).rounded()))
  }

  static func cpuTicksSplit() -> (user: UInt64, system: UInt64, total: UInt64)? {
    var count: mach_msg_type_number_t = 0
    var info: processor_info_array_t?
    var cpus: natural_t = 0
    guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpus, &info, &count) == KERN_SUCCESS, let info else { return nil }
    defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(count) * MemoryLayout<integer_t>.stride)) }
    var user: UInt64 = 0, sys: UInt64 = 0, total: UInt64 = 0
    for c in 0..<Int(cpus) {
      let b = c * Int(CPU_STATE_MAX)
      let u = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_USER)])) + UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_NICE)]))
      let s = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_SYSTEM)]))
      let i = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_IDLE)]))
      user += u; sys += s; total += u + s + i
    }
    return (user, sys, total)
  }

  struct Process: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let cpu: Double
    public let memory: Int64
    /// Every process counted under this name (an app and its helpers).
    public var pids: [Int32] = []
    /// Watts drawn between two readings (energy consumers only).
    public var energy: Double = 0
  }

  /// The busiest apps and programs, by CPU or by memory, grouped by name (`ps`), with their process ids.
  static func topProcesses(byMemory: Bool, limit: Int = 5) -> [Process] {
    parseTop(psOutput(), byMemory: byMemory, limit: limit, withPID: true)
  }

  /// `ps` lines: pid, CPU percent, resident KB, executable path.
  static func psOutput() -> String {
    let p = Foundation.Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-axo", "pid=,%cpu=,rss=,comm="]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
  }

  /// "/Applications/Safari.app/Contents/MacOS/Safari" → "Safari"; helpers count towards their app.
  static func displayName(_ path: String) -> String {
    path.components(separatedBy: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) } ?? (path as NSString).lastPathComponent
  }

  static func parseTop(_ text: String, byMemory: Bool, limit: Int, withPID: Bool = false) -> [Process] {
    var by: [String: (Double, Int64, [Int32])] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
      var f = line.split(separator: " ", maxSplits: withPID ? 3 : 2, omittingEmptySubsequences: true)
      var pid: Int32?
      if withPID { guard f.count == 4, let p = Int32(f[0]) else { continue }; pid = p; f.removeFirst() }
      guard f.count == 3, let cpu = Double(f[0]), let rss = Int64(f[1]) else { continue }
      let name = displayName(String(f[2]))
      let e = by[name] ?? (0, 0, [])
      by[name] = (e.0 + cpu, e.1 + rss * 1024, e.2 + (pid.map { [$0] } ?? []))
    }
    return by.map { Process(name: $0.key, cpu: $0.value.0, memory: $0.value.1, pids: $0.value.2) }
      .sorted { byMemory ? $0.memory > $1.memory : $0.cpu > $1.cpu }.prefix(limit).map { $0 }
  }

  /// Each process id's display name, from `psOutput()`.
  static func names(_ text: String) -> [Int32: String] {
    var out: [Int32: String] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
      let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
      if f.count == 4, let pid = Int32(f[0]) { out[pid] = displayName(String(f[3])) }
    }
    return out
  }

  /// The process ids that may be quit from a Top Consumers row: apps (the caller passes the pids of running
  /// regular apps), never Sweep itself. Daemons and helpers without an app are left alone.
  static func quittable(pids: [Int32], apps: Set<Int32>, own: Int32 = getpid()) -> [Int32] {
    pids.filter { apps.contains($0) && $0 != own }
  }

  /// Energy each process has used since it started, in nanojoules (`proc_pid_rusage`); processes of other
  /// users are not readable and are skipped.
  static func energyByPID(_ pids: [Int32]) -> [Int32: UInt64] {
    var out: [Int32: UInt64] = [:]
    for pid in pids {
      var info = rusage_info_v6()
      let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
      }
      if ok == 0 { out[pid] = info.ri_energy_nj }
    }
    return out
  }

  /// Apps ranked by the power they drew between two energy readings `seconds` apart, grouped by name.
  static func energyRank(before: [Int32: UInt64], after: [Int32: UInt64], seconds: Double, names: [Int32: String], limit: Int) -> [Process] {
    guard seconds > 0 else { return [] }
    var by: [String: (Double, [Int32])] = [:]
    for (pid, now) in after {
      guard let was = before[pid], now > was, let name = names[pid] else { continue }
      let e = by[name] ?? (0, [])
      by[name] = (e.0 + Double(now - was) / 1e9 / seconds, (e.1 + [pid]).sorted())
    }
    return by.map { Process(name: $0.key, cpu: 0, memory: 0, pids: $0.value.1, energy: $0.value.0) }
      .sorted { $0.energy > $1.energy }.prefix(limit).map { $0 }
  }

  struct BatteryDetail: Equatable, Sendable {
    public var health: Int?
    public var cycles: Int?
    public var temperature: Double?
    /// Minutes to full (charging) or to empty; nil while macOS is still estimating.
    public var minutesLeft: Int?
  }

  static func batteryDetail() -> BatteryDetail? {
    let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard s != 0 else { return nil }
    defer { IOObjectRelease(s) }
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(s, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let d = props?.takeRetainedValue() as? [String: Any] else { return nil }
    var b = BatteryDetail()
    if let max = d["AppleRawMaxCapacity"] as? Int ?? d["NominalChargeCapacity"] as? Int, let design = d["DesignCapacity"] as? Int, design > 0 {
      b.health = Int((Double(max) / Double(design) * 100).rounded())
    }
    b.cycles = d["CycleCount"] as? Int
    if let t = d["Temperature"] as? Int { b.temperature = Double(t) / 100 }
    let charging = d["IsCharging"] as? Bool ?? false
    let minutes = charging ? d["AvgTimeToFull"] as? Int : d["AvgTimeToEmpty"] as? Int
    if let m = minutes, m > 0, m < 65535 { b.minutesLeft = m }
    return b
  }

  struct Network: Equatable, Sendable {
    public var interface = ""
    public var kind = ""
    public var address: String?
    public init() {}
  }

  /// The interface carrying the default route, its kind (Wi-Fi or Ethernet) and its IPv4 address.
  static func network() -> Network {
    var n = Network()
    let p = Foundation.Process()
    p.executableURL = URL(fileURLWithPath: "/sbin/route")
    p.arguments = ["-n", "get", "default"]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    if (try? p.run()) != nil {
      let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      p.waitUntilExit()
      n.interface = text.split(whereSeparator: \.isNewline).first { $0.contains("interface:") }
        .map { String($0.split(separator: ":").last ?? "").trimmingCharacters(in: .whitespaces) } ?? ""
    }
    var head: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&head) == 0, let first = head {
      var a: UnsafeMutablePointer<ifaddrs>? = first
      while let x = a {
        if String(cString: x.pointee.ifa_name) == n.interface, let sa = x.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
          var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
          if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { n.address = String(cString: host) }
        }
        a = x.pointee.ifa_next
      }
      freeifaddrs(head)
    }
    // en0 is the built-in Wi-Fi on Mac laptops; anything else carrying the route is wired (or a VPN/hotspot).
    n.kind = n.interface.isEmpty ? "Not connected" : n.interface.hasPrefix("utun") ? "VPN" : n.interface == "en0" ? "Wi-Fi" : "Ethernet"
    return n
  }
}
