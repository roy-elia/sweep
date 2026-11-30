import Foundation
import Testing
@testable import SweepCore

@Test func clamavHexConversion() {
  #expect(ClamAVYara.hex("cafebabe0000??00") == "ca fe ba be 00 00 ?? 00")
  #expect(ClamAVYara.hex("41424344*45464748") == "41 42 43 44 [-] 45 46 47 48")
  #expect(ClamAVYara.hex("41424344{4-8}4546") == "41 42 43 44 [4-8] 45 46")
  #expect(ClamAVYara.hex("41424344{-8}4546") == "41 42 43 44 [0-8] 45 46")
  #expect(ClamAVYara.hex("41424344{10}4546") == "41 42 43 44 [10] 45 46")
  #expect(ClamAVYara.hex("4142(4344|4546)4748") == "41 42 ( 43 44 | 45 46 ) 47 48")
  #expect(ClamAVYara.hex("4a?b4344") == "4a ?b 43 44")
  #expect(ClamAVYara.hex("41!(42|43)4445") == nil)   // negation
  #expect(ClamAVYara.hex("(B)41424344") == nil)       // word anchor
  #expect(ClamAVYara.hex("4142") == nil)              // too short to be specific
  #expect(ClamAVYara.hex("*41424344") == nil)         // YARA cannot start with a jump
}

@Test func clamavNdbAndLdbRulesCompile() throws {
  let ndb = ClamAVYara.rule(ndb: "Osx.Trojan.Test-1:9:*:5f5f5445585400005f5f74657874", id: "clamav_0")!
  let ldb = ClamAVYara.rule(ldb: "Osx.Malware.Test-2;Engine:51-255,Target:0;0&1&2>1;6576696c5f6d61726b6572;0:23212f62696e2f7368;6375726c::i", id: "clamav_1")!
  let pcre = ClamAVYara.rule(ldb: "Multios.Test-3;Target:0;0&1;61626364656667;0/eval\\(base64/i", id: "clamav_2")!
  let rules = try YaraRules(source: [ndb, ldb, pcre].joined(separator: "\n"))
  #expect(rules.count == 3)
  // ldb: starts with #!/bin/sh, has evil_marker, and "curl" (any case) more than once.
  let hit = Data("#!/bin/sh\nevil_marker\nCURL x; curl y\n".utf8)
  #expect(rules.scan(data: hit) == ["clamav_1"])
  #expect(rules.scan(data: Data("#!/bin/sh\nevil_marker\ncurl once\n".utf8)).isEmpty)
  #expect(rules.scan(data: Data("abcdefg eval(base64 ...".utf8)) == ["clamav_2"])
  // Group counts and byte comparisons are skipped, not mistranslated.
  #expect(ClamAVYara.rule(ldb: "Osx.X;Target:0;(0|1)>1;41424344;45464748", id: "x") == nil)
  #expect(ClamAVYara.rule(ldb: "Osx.X;Target:0,Container:CL_TYPE_ZIP;0;41424344", id: "x") == nil)
  #expect(ClamAVYara.rule(ndb: "Win.X:1:*:41424344", id: "x") == nil)
}

@Test func clamavBuildKeepsMacSignaturesAndMatchesHashes() throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: "clam-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let sample = dir.appending(path: "sample.bin")
  let bytes = Data("this stands in for a Mac malware sample".utf8)
  try bytes.write(to: sample)
  let md5 = try #require(ClamAVSignatures.digests(sample, md5: true, sha1: false, sha256: false)?.first)
  let sha = try #require(ClamAVSignatures.digests(sample, md5: false, sha1: false, sha256: true)?.first)
  let s = ClamAVDatabase.build(version: "main1-daily2", texts: [
    "hdb": ["\(md5):\(bytes.count):Osx.Trojan.Sample-1\n\(md5):\(bytes.count):Win.Trojan.Other-1\n"],
    "hsb": ["\(sha):*:Macos.Adware.Sample-2\n00:1:Osx.Bad-3\n"],
    "ndb": ["Osx.Body.Sample-4:0:*:7374616e647320696e\nOsx.Withdrawn-5:0:*:7374616e647320696e\n"],
    "ign2": ["Osx.Withdrawn-5\n"],
  ])
  #expect(s.hashCount == 2)
  #expect(s.ruleCount == 1 && s.ruleNames.values.contains("Osx.Body.Sample-4"))
  #expect(s.match(file: sample, size: Int64(bytes.count)) == "Osx.Trojan.Sample-1")
  #expect(s.match(file: sample, size: 999) == "Macos.Adware.Sample-2")
  // Through the scanner, with the converted rules too.
  let xp = try YaraRules(source: "rule nothing { condition: false }")
  var scanner = MalwareFileScanner(rules: xp, cache: nil)
  scanner.clamav = s
  scanner.extras = [ExtraRuleSet(prefix: "clamav", rules: try YaraRules(source: s.yara), names: s.ruleNames, cache: nil)]
  let c = MalwareCandidate(url: sample, read: .whole, size: Int64(bytes.count), mtime: 0, ctime: 0)
  #expect(scanner.match(c) == ["clamav:Osx.Body.Sample-4"])
  #expect(scanner.withClamHash([], c) == ["clamav:Osx.Trojan.Sample-1"])
  let r = scanner.scan([c])
  #expect(Set(r.matches[sample] ?? []) == ["clamav:Osx.Body.Sample-4", "clamav:Osx.Trojan.Sample-1"])
  let items = MalwareReview.knownItems(r.matches)
  #expect(items.first?.category.contains(MalwareRemoval.clamavPrefix) == true)
}

@Test func clamavReadsHeaderVersions() {
  #expect(ClamAVDatabase.headerVersion("ClamAV-VDB:14 Nov 2026 07-25 -0500:28183:2345:90:x:y:builder:0") == 28183)
  #expect(ClamAVDatabase.headerVersion("not a header") == nil)
}

/// Runs only where ClamAV is installed: the real database yields thousands of macOS signatures that compile.
@Test func clamavExtractsTheInstalledDatabase() throws {
  let src = ClamAVSource(folder: FileManager.default.temporaryDirectory.appending(path: "clam-real-\(UUID().uuidString)"), network: false)
  guard src.databaseDir() != nil else { return }
  let loaded = src.load()
  let s = try #require(loaded.signatures)
  print("ClamAV \(s.version): \(s.hashCount) hashes, \(s.ruleCount) rules, \(s.skipped) skipped")
  #expect(s.hashCount > 10_000)
  #expect(s.ruleCount > 100)
  #expect(loaded.rules != nil)
  try? FileManager.default.removeItem(at: src.folder)
}

@Test func mailPassReadsOnlyAttachmentsAndArchives() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "mail-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  let att = root.appending(path: "V10/acct/INBOX.mbox/x/Data/1/2/Attachments/77/2")
  try FileManager.default.createDirectory(at: att, withIntermediateDirectories: true)
  try Data("PK\u{3}\u{4}zip".utf8).write(to: att.appending(path: "invoice.zip"))
  try Data("#!/bin/sh\necho hi\n".utf8).write(to: att.appending(path: "run.command"))
  try Data("not an attachment".utf8).write(to: root.appending(path: "V10/acct/INBOX.mbox/x/Data/1/2/3.emlx"))
  var o = MalwareWalkOptions(); o.depth = 24
  let w = MalwareWalker(roots: [root], options: o, attachmentsOnly: true).walk()
  #expect(w.files == 2)
  #expect(Set(w.candidates.map(\.url.lastPathComponent)) == ["invoice.zip", "run.command"])
  #expect(w.candidates.first { $0.url.lastPathComponent == "invoice.zip" }?.read == .head)
  // The ordinary walk never takes a zip.
  #expect(MalwareWalker(roots: [att]).walk().candidates.map(\.url.lastPathComponent) == ["run.command"])
}
