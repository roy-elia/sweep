import Foundation
import Testing
@testable import SweepCore

@Test func browserMemoryAlertFiresAboveThresholdAndRespectsCooldown() {
  let gb: Int64 = 1 << 30
  let now = Date(timeIntervalSince1970: 1_000_000)
  let usage: [BrowserKind: BrowserUsage] = [.chrome: BrowserUsage(memoryBytes: 4 * gb), .brave: BrowserUsage(memoryBytes: 1 * gb),
                                            .edge: BrowserUsage(memoryBytes: 5 * gb)]
  let r = BrowserMemoryAlert.evaluate(usage, totalRAM: 16 * gb, lastSent: [:], now: now)
  #expect(r.map(\.browser) == [.edge, .chrome])   // 31 % and 25 %; Brave at 6 % stays quiet
  #expect(r[1].title == "Google Chrome memory use is high" && r[1].body.contains("25 %"))
  let recent = BrowserMemoryAlert.evaluate(usage, totalRAM: 16 * gb, lastSent: [.edge: now.addingTimeInterval(-3600)], now: now)
  #expect(recent.map(\.browser) == [.chrome])
  let later = BrowserMemoryAlert.evaluate(usage, totalRAM: 16 * gb, lastSent: [.edge: now.addingTimeInterval(-7 * 3600)], now: now)
  #expect(later.count == 2)
  #expect(BrowserMemoryAlert.evaluate(usage, totalRAM: 0, lastSent: [:], now: now).isEmpty)
}
