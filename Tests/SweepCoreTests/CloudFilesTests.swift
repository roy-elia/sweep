import Darwin
import Foundation
import Testing
@testable import SweepCore

/// A file with `logical` bytes of length but almost nothing on disk.
@discardableResult
private func sparse(_ s: Sandbox, _ path: String, logical: Int64) throws -> URL {
  let u = try s.file(path, bytes: 0)
  let h = try FileHandle(forWritingTo: u)
  try h.truncate(atOffset: UInt64(logical))
  try h.close()
  return u
}

private func setXattr(_ url: URL, _ name: String) {
  _ = url.withUnsafeFileSystemRepresentation { setxattr($0!, name, "1", 1, 0, XATTR_NOFOLLOW) }
}

private let docs = "Library/Mobile Documents/com~apple~CloudDocs"

@Test func locatorFindsICloudFileProviderAndLegacyFolders() throws {
  let s = try Sandbox()
  try s.file("\(docs)/a.txt")
  try s.file("Library/Mobile Documents/iCloud~com~example~notes/Documents/n.txt")
  try s.file("Library/Mobile Documents/com~apple~mail/private.db")
  try s.file("Library/CloudStorage/GoogleDrive-me@example.com/My Drive/g.txt")
  try s.file("Library/CloudStorage/OneDrive-Personal/o.txt")
  try s.file("Library/CloudStorage/Dropbox/d.txt")
  try s.file("Elsewhere/Dropbox (Work)/w.txt")
  let info: [String: Any] = [
    "business": ["path": s.home.appending(path: "Elsewhere/Dropbox (Work)").path],
    // Points at the File Provider folder already listed: not added twice.
    "personal": ["path": s.home.appending(path: "Library/CloudStorage/Dropbox").path],
  ]
  try s.file(".dropbox/info.json", data: try JSONSerialization.data(withJSONObject: info))
  let roots = CloudLocator(home: s.home).roots()
  #expect(roots.map(\.title) == ["iCloud Drive", "Dropbox", "Google Drive (me@example.com)", "OneDrive (Personal)", "Dropbox (Business)"])
  #expect(roots[0].folders.map(\.lastPathComponent) == ["com~apple~CloudDocs", "Documents"])
  #expect(roots.map(\.kind) == [.iCloud, .fileProvider, .fileProvider, .fileProvider, .legacy])
  #expect(roots.last?.canEvict == false && roots[2].provider == .googleDrive)
}

@Test func scanKeepsFilesUnderTheRootAsGiven() {
  // The enumerator can report /private/var/… for a root under /var/…; results must keep the root's spelling.
  let u = URL(fileURLWithPath: "/private/var/t/home/Docs/a.txt")
  #expect(CloudScanner.underRoot(u, base: "/var/t/home/Docs", resolvedBase: "/private/var/t/home/Docs").path == "/var/t/home/Docs/a.txt")
  let same = URL(fileURLWithPath: "/Users/t/Docs/a.txt")
  #expect(CloudScanner.underRoot(same, base: "/Users/t/Docs", resolvedBase: "/Users/t/Docs") == same)
}

@Test func syncedCardWarnsPastHalf() {
  #expect(CloudScan.overSyncedPercent(0.3) == nil)
  #expect(CloudScan.overSyncedPercent(0.5) == nil)
  #expect(CloudScan.overSyncedPercent(0.57) == 50)
  #expect(CloudScan.overSyncedPercent(0.83) == 80)
  #expect(CloudScan.overSyncedPercent(1.0) == 90)
}

@Test func locatorFindsNothingWithoutCloudFolders() throws {
  let s = try Sandbox()
  #expect(CloudLocator(home: s.home).roots().isEmpty)
  #expect(CloudFiles.groups(CloudFiles.scan(home: s.home)).isEmpty)
}

@Test func scanMeasuresLogicalAndDiskSizesAndFlagsLargeFiles() throws {
  let s = try Sandbox()
  try sparse(s, "\(docs)/Video.mov", logical: 60 << 20)
  try sparse(s, "\(docs)/Exactly50.bin", logical: 50 << 20)
  try s.file("\(docs)/Notes/plan.txt", bytes: 300_000)
  try s.file("\(docs)/.hidden", bytes: 9000)
  try s.file("\(docs)/Notes/.DS_Store", bytes: 9000)
  let scan = CloudScanner().scan(CloudLocator(home: s.home).roots()[0])
  #expect(scan.files.map(\.url.lastPathComponent) == ["Video.mov", "Exactly50.bin", "plan.txt"])
  #expect(scan.files.map(\.isLarge) == [true, false, false])
  #expect(scan.largeCount == 1)
  #expect(scan.logical == (110 << 20) + 300_000)
  // Sparse files take almost nothing on disk; the text file takes at least its length.
  #expect(scan.onDisk >= 300_000 && scan.onDisk < 2_000_000)
}

@Test func scanSkipsPinnedAndServiceManagedItemsAndPackageInternals() throws {
  let s = try Sandbox()
  let pinned = try s.file("\(docs)/Keep.pdf", bytes: 5000)
  setXattr(pinned, "com.apple.fileprovider.pinned#PX")
  let desk = try s.file("\(docs)/Desktop/x.txt", bytes: 5000)
  setXattr(desk.deletingLastPathComponent(), "com.apple.icloud.desktop")
  let ok = try s.file("\(docs)/Free.pdf", bytes: 6000)
  setXattr(ok, "com.apple.fileprovider.fpfs#P")
  try s.file("\(docs)/Talk.key/Data/image.jpg", bytes: 20_000)
  try s.file("\(docs)/Talk.key/Index.zip", bytes: 10_000)
  let scan = CloudScanner().scan(CloudLocator(home: s.home).roots()[0])
  #expect(Set(scan.files.map(\.url.lastPathComponent)) == ["Free.pdf", "Talk.key"])
  #expect(scan.files.first { $0.url.lastPathComponent == "Talk.key" }?.logical == 30_000)
  #expect(scan.protectedCount == 2)
  #expect(CloudItemGuard.isProtected(names: ["com.apple.fileprovider.pinned"]))
  #expect(CloudItemGuard.isProtected(names: ["com.apple.fileprovider.detached#B"]))
  #expect(!CloudItemGuard.isProtected(names: ["com.apple.fileprovider.fpfs#P", "com.apple.quarantine"]))
}

@Test func groupsSplitLargeAndOtherAndMarkCloudOnlyFiles() throws {
  let s = try Sandbox()
  let big = try sparse(s, "Library/CloudStorage/OneDrive-Personal/Backup.zip", logical: 80 << 20)
  try s.file("Library/CloudStorage/OneDrive-Personal/cv.pdf", bytes: 7000)
  try s.file("Dropbox/old.txt", bytes: 7000)
  var scanner = CloudScanner()
  scanner.cloudOnly = { url, _ in url.lastPathComponent == big.lastPathComponent }
  let g = CloudFiles.groups(CloudFiles.scan(home: s.home, scanner: scanner))
  #expect(g.map(\.title) == ["OneDrive (Personal): Large Files", "OneDrive (Personal): Other", "Dropbox: Other"])
  #expect(g[0].items.map(\.category) == [CloudFiles.cloudOnly])
  #expect(g[0].items[0].size == 80 << 20 && g[0].items[0].note == "Not on this Mac")
  #expect(g[1].items.map(\.category) == [CloudFiles.downloaded])
  // An old client's full copy cannot be removed from this Mac alone.
  #expect(g[2].items.map(\.category) == [CloudFiles.fullCopy])
}

@Test func unknownStatusFallsBackToSizeOnDisk() throws {
  let s = try Sandbox()
  try sparse(s, "\(docs)/Placeholder.mov", logical: 10_000_000)
  var scanner = CloudScanner()
  scanner.cloudOnly = { _, _ in nil }
  let f = scanner.scan(CloudLocator(home: s.home).roots()[0]).files
  #expect(f.count == 1 && f[0].isLocal == false && f[0].onDisk == 0)
  #expect(CloudStatus.isDataless(s.home.appending(path: "\(docs)/Placeholder.mov")) == false)
}

@Test func evictorTriesMethodsInOrderAndReportsFailures() throws {
  let a = URL(fileURLWithPath: "/tmp/a"), b = URL(fileURLWithPath: "/tmp/b")
  final class Calls: @unchecked Sendable { var log: [String] = [] }
  let calls = Calls()
  var e = CloudEvictor(methods: [
    { calls.log.append("first \($0.lastPathComponent)"); return "not here" },
    { calls.log.append("second \($0.lastPathComponent)"); return $0 == a ? nil : "refused" },
  ])
  e.onDisk = { _ in 0 }
  let r = e.evict([a, b])
  #expect(r.evicted == [a])
  #expect(r.failed.map(\.0) == [b] && r.failed.first?.1 == "refused")
  #expect(calls.log == ["first a", "second a", "first b", "second b"])
}

@Test func noteSummarizesProvidersAndLeftOutItems() throws {
  let root = CloudRoot(provider: .iCloud, kind: .iCloud, title: "iCloud Drive", folders: [])
  var scan = CloudScan(root: root)
  scan.files = [CloudFile(url: URL(fileURLWithPath: "/x"), logical: 2_000_000, onDisk: 1_000_000, isLocal: true, modified: nil, accessed: nil)]
  scan.protectedCount = 2
  #expect(CloudFiles.note([scan]) == "iCloud Drive: 1 MB on this Mac of 2 MB · 2 kept-downloaded items left out")
  #expect(CloudFiles.note([]).hasPrefix("No iCloud Drive"))
}

@Test func cloudTreeNestsFilesAndNamesAppFolders() {
  let docs = URL(fileURLWithPath: "/Users/t/Library/Mobile Documents/com~apple~CloudDocs")
  let pages = URL(fileURLWithPath: "/Users/t/Library/Mobile Documents/iCloud~com~apple~Pages/Documents")
  let root = CloudRoot(provider: .iCloud, kind: .iCloud, title: "iCloud Drive", folders: [docs, pages])
  var scan = CloudScan(root: root)
  func f(_ u: URL, _ size: Int64, local: Bool) -> CloudFile {
    CloudFile(url: u, logical: size, onDisk: local ? size : 0, isLocal: local, modified: nil, accessed: nil)
  }
  scan.files = [
    f(docs.appending(path: "Work/Report.pdf"), 300, local: true),
    f(docs.appending(path: "Work/Old/Video.mov"), 700, local: false),
    f(docs.appending(path: "Notes.txt"), 10, local: true),
    f(pages.appending(path: "Letter.pages"), 50, local: false),
  ]
  let tree = CloudTree.build(scan)
  #expect(tree.name == "iCloud")
  #expect(tree.size == 1060)
  let work = tree.children.first { $0.name == "Work" }
  #expect(work?.size == 1000)
  #expect(work?.isCloud == false)
  #expect(work?.children.first { $0.name == "Old" }?.isCloud == true)
  let app = tree.children.first { $0.url == pages }
  #expect(app?.name == "Pages")
  #expect(app?.isCloud == true)
  #expect(Set(CloudTree.files(under: [work!]).map(\.url.lastPathComponent)) == ["Report.pdf", "Video.mov"])
}

@Test func cloudAccountsNameTheAccountAndCarryTheService() {
  let r = CloudRoot(provider: .googleDrive, kind: .fileProvider, title: "Google Drive (me@example.com)",
                    folders: [URL(fileURLWithPath: "/Users/t/Library/CloudStorage/GoogleDrive-me@example.com")])
  #expect(CloudLocator.accountName(r, home: URL(fileURLWithPath: "/Users/t")) == "me@example.com")
  let a = CloudAccount(root: r, name: "me@example.com")
  #expect(CloudAccount.provider(ofID: a.id) == .googleDrive)
  #expect(CloudProvider.iCloud.shortTitle == "iCloud")
}
