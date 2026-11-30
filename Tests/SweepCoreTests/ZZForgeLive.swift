import Foundation
import Testing
@testable import SweepCore

@Test func zzForgeLive() throws {
  guard ProcessInfo.processInfo.environment["SWEEP_LIVE"] == "1" else { return }
  let zip = ThreatHTTP.fetch(URLRequest(url: URL(string: ForgeSource.url)!))
  print("FORGE zip bytes", zip?.count ?? -1)
  let tmp = FileManager.default.temporaryDirectory.appending(path: "forge-\(UUID().uuidString)")
  let ok = ForgeSource(folder: tmp).refresh()
  print("FORGE refresh", ok, (try? String(contentsOf: tmp.appending(path: "stamp.json"), encoding: .utf8)) ?? "-")
}
