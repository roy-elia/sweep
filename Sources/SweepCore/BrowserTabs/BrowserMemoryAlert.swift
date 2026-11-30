import Foundation

/// "Browser memory use is high": one browser's process family holds at least `threshold` of the Mac's memory.
/// Pure rule; the app samples the running browsers and posts the notification.
public enum BrowserMemoryAlert {
  /// Share of physical memory that counts as high (the default is 0.2).
  public static let defaultThreshold = 0.2
  /// At most one alert per browser in this window.
  public static let cooldown: TimeInterval = 6 * 3600
  public static let enabledKey = "browserMemoryAlert"
  public static let lastSentKey = "browserMemoryAlertLastSent"

  public struct Notice: Equatable, Sendable {
    public let browser: BrowserKind
    public let title: String
    public let body: String
  }

  /// The browsers whose use crosses the threshold and that were not alerted within the cooldown, biggest first.
  public static func evaluate(_ usage: [BrowserKind: BrowserUsage], totalRAM: Int64, lastSent: [BrowserKind: Date],
                              threshold: Double = defaultThreshold, now: Date = Date()) -> [Notice] {
    usage.filter { kind, u in
      u.share(ofRAM: totalRAM) >= threshold && (lastSent[kind].map { now.timeIntervalSince($0) >= cooldown } ?? true)
    }
    .sorted { $0.value.memoryBytes > $1.value.memoryBytes }
    .map { kind, u in
      let gb = ByteCountFormatter.string(fromByteCount: u.memoryBytes, countStyle: .memory)
      let pct = Int((u.share(ofRAM: totalRAM) * 100).rounded())
      return Notice(browser: kind, title: "\(kind.title) memory use is high",
                    body: "\(kind.title) is using \(gb) (\(pct) % of memory). Closing unused tabs can free it up.")
    }
  }
}
