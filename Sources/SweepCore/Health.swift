import Darwin
import Foundation
import Security

/// Disk, memory and CPU readings for the menu bar and the Quick Check header.
public struct SystemStats: Sendable {
  public var diskTotal: Int64 = 0
  public var diskFree: Int64 = 0
  public var memoryTotal: Int64 = 0
  public var memoryUsed: Int64 = 0
  public var cpuLoad: Double = 0   // 1-minute load average divided by core count, 0...1+
  public var uptime: TimeInterval = 0

  public init() {}

  public static func read(volume: URL = URL(fileURLWithPath: "/")) -> SystemStats {
    var s = SystemStats()
    if let v = try? volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
      s.diskTotal = Int64(v.volumeTotalCapacity ?? 0)
      s.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
    }
    s.memoryTotal = Int64(ProcessInfo.processInfo.physicalMemory)
    var info = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
    }
    if kr == KERN_SUCCESS {
      let page = Int64(vm_kernel_page_size)
      s.memoryUsed = (Int64(info.active_count) + Int64(info.wire_count) + Int64(info.compressor_page_count)) * page
    }
    var loads = [Double](repeating: 0, count: 3)
    if getloadavg(&loads, 3) > 0 { s.cpuLoad = loads[0] / Double(max(1, ProcessInfo.processInfo.activeProcessorCount)) }
    s.uptime = ProcessInfo.processInfo.systemUptime
    return s
  }

  public var diskUsedFraction: Double { diskTotal > 0 ? Double(diskTotal - diskFree) / Double(diskTotal) : 0 }
  public var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
}

/// Who signed a program, for the Background Check.
public enum SignatureStatus: String, Sendable {
  case apple = "Apple", developer = "Identified developer", adHoc = "Not notarized", unsigned = "Unsigned", invalid = "Damaged signature", missing = "Program missing", unknown = "Not checked"

  public var isConcern: Bool { [.unsigned, .invalid, .missing, .adHoc].contains(self) }

  public static func of(path: String) -> SignatureStatus {
    guard path.hasPrefix("/") else { return .unknown }
    guard FileManager.default.fileExists(atPath: path) else { return .missing }
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return .unknown }
    let check = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: 0), nil)
    if check == errSecCSUnsigned { return .unsigned }
    guard check == errSecSuccess else { return .invalid }
    var req: SecRequirement?
    if SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess, let req,
       SecStaticCodeCheckValidity(code, [], req) == errSecSuccess { return .apple }
    if SecRequirementCreateWithString("anchor apple generic and certificate leaf[subject.OU] exists" as CFString, [], &req) == errSecSuccess, let req,
       SecStaticCodeCheckValidity(code, [], req) == errSecSuccess { return .developer }
    return .adHoc
  }
}


public extension SystemStats {
  /// Space macOS can free on its own when needed (caches, local snapshots): what is available for
  /// important data beyond the plain free space. 0 when the volume does not report it.
  static func purgeableBytes(volume: URL = URL(fileURLWithPath: "/")) -> Int64 {
    guard let v = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
          let important = v.volumeAvailableCapacityForImportantUsage, let free = v.volumeAvailableCapacity else { return 0 }
    return max(0, important - Int64(free))
  }
}
