import Foundation
import Testing
@testable import SweepCore

@Test func helperMeasuresOnlyDirectChildrenOfAllowedRoots() throws {
  let base = FileManager.default.temporaryDirectory.appending(path: "helper-\(UUID().uuidString)").resolvingSymlinksInPath()
  defer { try? FileManager.default.removeItem(at: base) }
  let root = base.appending(path: "Caches"), outside = base.appending(path: "Private")
  try FileManager.default.createDirectory(at: root.appending(path: "com.vendor/deep"), withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
  try Data(count: 5000).write(to: root.appending(path: "com.vendor/deep/blob"))
  try Data(count: 5000).write(to: outside.appending(path: "secret"))
  try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: outside)
  let roots = [root.path]
  #expect(SweepHelper.isAllowed(root.appending(path: "com.vendor").path, roots: roots))
  #expect(!SweepHelper.isAllowed(root.appending(path: "com.vendor/deep").path, roots: roots))  // not a direct child
  #expect(!SweepHelper.isAllowed(outside.appending(path: "secret").path, roots: roots))       // outside the roots
  #expect(!SweepHelper.isAllowed(root.appending(path: "link").path, roots: roots))            // a symlink out
  #expect(!SweepHelper.isAllowed(root.path + "/com.vendor/../../Private/secret", roots: roots))
  let sizes = SweepHelper.measure([root.appending(path: "com.vendor").path, outside.appending(path: "secret").path], roots: roots)
  #expect(sizes.keys.sorted() == [root.appending(path: "com.vendor").path])
  #expect((sizes.values.first ?? 0) >= 5000)
}

@Test func helperRootsAreTheSystemCacheAndLogFolders() {
  #expect(SweepHelper.allowedRoots == ["/Library/Caches", "/System/Library/Caches", "/Library/Logs", "/private/var/log"])
  #expect(!SweepHelper.isAllowed("/Users/x/Library/Caches/a"))
  #expect(!SweepHelper.isAllowed("/etc/sudoers"))
}

@Test func installAndRemoveScriptsTouchOnlyTheHelperFiles() {
  let install = SweepHelper.installScript(bundled: "/Users/r/Applications/Sweep.app/Contents/Library/LaunchServices/local.sweep.helper")
  #expect(install.contains("launchctl bootstrap system /Library/LaunchDaemons/local.sweep.helper.plist"))
  #expect(install.contains("cp '/Users/r/Applications/Sweep.app/Contents/Library/LaunchServices/local.sweep.helper' /Library/PrivilegedHelperTools/local.sweep.helper"))
  #expect(!install.contains("rm "))
  let remove = SweepHelper.removeScript(trash: "/Users/r/.Trash", stamp: "20261105")
  #expect(remove.contains("mv -n /Library/LaunchDaemons/local.sweep.helper.plist '/Users/r/.Trash/local.sweep.helper 20261105.plist'"))
  #expect(!remove.contains("rm "))
}

@Test func rootOnlyFoldersTakeTheHelpersSizeWhenItAnswers() throws {
  let base = FileManager.default.temporaryDirectory.appending(path: "helper2-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: base) }
  let locked = base.appending(path: "locked")
  try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
  chmod(locked.path, 0o000)
  defer { chmod(locked.path, 0o755) }
  let items = [ScanItem(url: locked, size: 0, category: "System Caches")]
  #expect(JunkScanner.measureRootOnly(items) { _ in nil }.first?.size == 0)
  #expect(JunkScanner.measureRootOnly(items) { paths in Dictionary(uniqueKeysWithValues: paths.map { ($0, 931) }) }.first?.size == 931)
}
