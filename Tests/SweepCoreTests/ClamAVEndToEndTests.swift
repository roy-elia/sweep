import Foundation
import Testing
@testable import SweepCore

@Test func clamavRealDatabaseDetectsEndToEnd() throws {
  let src = ClamAVSource(folder: URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support/Sweep/ThreatData/clamav"), network: false)
  guard src.databaseDir() != nil else { return }
  let sigs = try #require(src.load().signatures)
  // A real macOS body rule made only of fixed bytes, any offset, any file type.
  let line = try #require(sigs.yara.split(separator: "\n").first { l in
    l.contains("condition: true and $a }") && !l.contains("?") && !l.contains("[") && !l.contains("(")
  })
  let hex = String(line[line.range(of: "$a = { ")!.upperBound..<line.range(of: " } condition")!.lowerBound]).split(separator: " ")
  let bytes = Data(hex.map { UInt8($0, radix: 16)! })
  let dir = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let f = dir.appending(path: "sample.sh")
  try (Data("#!/bin/sh\n".utf8) + bytes + Data("\n".utf8)).write(to: f)
  var sources = MalwareSources(); sources.clamav = src; sources.clamav?.network = false
  var review = MalwareReview(locations: Locations(home: dir, applicationFolders: [], systemLaunchFolders: []), cacheFile: dir.appending(path: "cache.plist"), fullDiskAccess: false, sources: sources)
  review.extraRoots = [dir]
  let out = review.run()
  let known = out.groups.first { $0.title == "Known Malware" }
  print("E2E rule:", sigs.ruleNames.first { line.contains("rule \($0.key) ") }?.value ?? "?", "→", known?.items.map { $0.category } ?? [], "| note:", out.note.prefix(160))
  #expect(known?.items.contains { $0.url.lastPathComponent == "sample.sh" && $0.category.contains(MalwareRemoval.clamavPrefix) } == true)
  #expect(out.preselect.contains { $0.lastPathComponent == "sample.sh" })
}
