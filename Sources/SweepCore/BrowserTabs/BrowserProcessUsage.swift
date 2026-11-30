import Foundation

/// The whole browser's footprint: every process whose program lies inside the browser's app bundle
/// (the main app, its renderers, GPU and utility helpers). One total, not per tab.
public struct BrowserUsage: Equatable, Sendable {
  /// Resident memory, summed over the processes (shared pages are counted once per process, as Activity Monitor's
  /// "Memory" column for a process family reads higher than any single number macOS keeps).
  public var memoryBytes: Int64 = 0
  /// Processor use as `ps` reports it: 100 % is one core fully busy.
  public var cpuPercent: Double = 0
  public var processCount = 0

  public init(memoryBytes: Int64 = 0, cpuPercent: Double = 0, processCount: Int = 0) {
    self.memoryBytes = memoryBytes; self.cpuPercent = cpuPercent; self.processCount = processCount
  }

  /// Share of the Mac's memory, 0…1.
  public func share(ofRAM total: Int64) -> Double { total > 0 ? Double(memoryBytes) / Double(total) : 0 }
}

public enum BrowserProcessUsage {
  /// Runs a command and returns its standard output (nil when it could not run). Injected in tests.
  public typealias Runner = @Sendable ([String]) -> String?

  public static let psArguments = ["/bin/ps", "-axo", "pid=,ppid=,rss=,%cpu=,comm="]

  public static let defaultRunner: Runner = { args in
    let p = Process()
    p.executableURL = URL(fileURLWithPath: args[0])
    p.arguments = Array(args.dropFirst())
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
  }

  /// Samples one browser now. `bundlePath` is the browser's `.app` folder.
  public static func sample(bundlePath: String, runner: Runner = defaultRunner) -> BrowserUsage {
    guard let out = runner(psArguments) else { return BrowserUsage() }
    return parse(out, bundlePath: bundlePath)
  }

  /// Sums `ps -axo pid=,ppid=,rss=,%cpu=,comm=` lines whose program path is inside `bundlePath`.
  public static func parse(_ output: String, bundlePath: String) -> BrowserUsage {
    var root = bundlePath
    while root.hasSuffix("/") { root.removeLast() }
    guard !root.isEmpty else { return BrowserUsage() }
    let prefix = root + "/"
    var u = BrowserUsage()
    for line in output.split(separator: "\n") {
      // Four numeric columns, then the program path (which may hold spaces).
      var rest = Substring(line)
      var fields: [Substring] = []
      for _ in 0..<4 {
        rest = rest.drop { $0 == " " || $0 == "\t" }
        guard let end = rest.firstIndex(where: { $0 == " " || $0 == "\t" }) else { fields = []; break }
        fields.append(rest[..<end])
        rest = rest[end...]
      }
      guard fields.count == 4, let rss = Int64(fields[2]), let cpu = Double(fields[3]) else { continue }
      let path = rest.drop { $0 == " " || $0 == "\t" }
      guard path.hasPrefix(prefix) else { continue }
      u.memoryBytes += rss * 1024
      u.cpuPercent += cpu
      u.processCount += 1
    }
    return u
  }
}
