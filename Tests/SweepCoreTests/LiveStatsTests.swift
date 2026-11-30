import Foundation
import Testing
@testable import SweepCore

@Test func liveStatsShortModelNames() {
  #expect(LiveStats.shortModel("MacBook Pro (14-inch, M3, 2023)") == "MacBook Pro")
  #expect(LiveStats.shortModel("MacBookPro18,3") == "MacBook Pro")
  #expect(LiveStats.shortModel("MacBookAir10,1") == "MacBook Air")
  #expect(LiveStats.shortModel("Macmini9,1") == "Mac mini")
  #expect(LiveStats.shortModel("Mac14,2") == "Mac14,2")
  #expect(LiveStats.shortModel("") == "Mac")
}

@Test func liveStatsPressureAndLoad() {
  #expect(LiveStats.pressure(freeLevel: 43) == 57)
  #expect(LiveStats.pressure(freeLevel: 120) == 0)
  #expect(LiveSampler.load(from: (100, 1000), to: (152, 1100)) == 52)
  #expect(LiveSampler.load(from: (100, 1000), to: (100, 1000)) == nil)
}

@Test func liveStatsReadsThisMac() {
  #expect(LiveStats.memoryPressure() != nil)
  #expect(LiveStats.cpuTicks() != nil)
  #expect(!LiveStats.modelName().isEmpty)
  #expect(LiveStats.kind(of: "Magic Keyboard") == "keyboard")
}

@Test func liveStatsTemperaturePicksTheHottestDie() {
  #expect(LiveStats.hottestDie([("PMU tdie1", 56.4), ("PMU2 tdie2", 57.0), ("PMU tdev4", -21.8), ("NAND CH0 temp", 60)]) == 57.0)
  #expect(LiveStats.hottestDie([("SOC MTR Temp Sensor0", 47.8)]) == 47.8)
  #expect(LiveStats.hottestDie([("PMU tdev4", -21.8)]) == nil)
}

@Test func liveStatsDetailReadings() {
  let m = LiveStats.memory()
  #expect(m.total > 0 && m.active + m.wired + m.compressed + m.available == m.total)
  #expect((LiveStats.uptime() ?? 0) > 0)
  #expect(LiveStats.cpuSplit(from: (10, 5, 100), to: (40, 15, 200)) ?? (0, 0) == (30, 10))
  let top = LiveStats.parseTop(" 12.0 10240 /Applications/Safari.app/Contents/MacOS/Safari\n 3.0 2048 /System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent\n 5.0 1024 /Applications/Safari.app/Contents/XPCServices/x.xpc/Contents/MacOS/x\n", byMemory: false, limit: 5)
  #expect(top.first?.name == "Safari" && top.first?.cpu == 17 && top.first?.memory == 11264 * 1024)
  #expect(!LiveStats.network().kind.isEmpty)
}
