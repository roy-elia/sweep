import Foundation
import Testing
@testable import SweepCore

private let home = FileManager.default.homeDirectoryForCurrentUser

@Test func rootTrashMovesSystemJunkIntoTheCallersTrashOnly() throws {
  let trash = home.appending(path: ".Trash").path
  let cache = "/Library/Caches/com.apple.iconservices.store"
  let ok = RootOpPolicy.steps(.trash(from: cache, to: trash + "/com.apple.iconservices.store sweeptest"), home: home, user: "me")
  #expect(ok?.map(\.argv.first) == ["/usr/bin/chflags", "/bin/mv"])
  #expect(ok?.last?.argv == ["/bin/mv", "-n", cache, trash + "/com.apple.iconservices.store sweeptest"])
  // Anywhere but the caller's own Trash is refused.
  #expect(RootOpPolicy.steps(.trash(from: cache, to: "/tmp/x"), home: home, user: "me") == nil)
  #expect(RootOpPolicy.steps(.trash(from: cache, to: trash + "/../x"), home: home, user: "me") == nil)
  #expect(RootOpPolicy.steps(.trash(from: cache, to: "/Users/someoneelse/.Trash/x"), home: home, user: "me") == nil)
  // Protected places are refused, whatever the destination.
  for p in ["/", "/System/Library/CoreServices", "/usr/bin/sudo", "/Library", "/Applications", "/bin/sh", "/etc/sudoers", home.path] {
    #expect(RootOpPolicy.steps(.trash(from: p, to: trash + "/x sweeptest"), home: home, user: "me") == nil, "\(p)")
  }
  #expect(RootOpPolicy.steps(.trash(from: "relative/path", to: trash + "/x"), home: home, user: "me") == nil)
  // Only the folders Sweep cleans, and never keychains, security settings or the helper itself.
  for p in ["/private/etc/pam.d/sudo", "/private/var/db/dslocal", "/Library/Keychains/System.keychain", "/Library/Security/x",
            "/Library/PrivilegedHelperTools/local.sweep.helper", "/opt/x", "/usr/local/bin/x"] {
    #expect(RootOpPolicy.steps(.trash(from: p, to: trash + "/x sweeptest"), home: home, user: "me") == nil, "\(p)")
  }
  for p in ["/Library/Logs/CrashReporter", "/private/var/log/wifi.log", "/System/Library/Caches/com.apple.coresymbolicationd",
            "/Library/LaunchDaemons/com.example.plist", "/Applications/Example.app",
            "/Library/SystemMigration/History/Migration-ABC/QuarantineRoot/private/var/db/dyld"] {
    #expect(RootOpPolicy.helperMayTrash(p, home: home.path), "\(p)")
  }
  // Nothing else of a migration's history.
  for p in ["/Library/SystemMigration/History/Migration-ABC", "/Library/SystemMigration/History/Migration-ABC/QuarantineRoot/private/var/db/dslocal"] {
    #expect(!RootOpPolicy.helperMayTrash(p, home: home.path), "\(p)")
  }
}

@Test func rootLaunchJobsPackagesNetworksAndSnapshotsAreChecked() {
  #expect(RootOpPolicy.steps(.bootout("system/com.example.daemon"), home: home, user: "me")?.first?.argv
          == ["/bin/launchctl", "bootout", "system/com.example.daemon"])
  #expect(RootOpPolicy.steps(.bootout("/Library/LaunchDaemons/com.example.daemon.plist"), home: home, user: "me")?.first?.argv
          == ["/bin/launchctl", "bootout", "system", "/Library/LaunchDaemons/com.example.daemon.plist"])
  #expect(RootOpPolicy.steps(.bootout("/Library/LaunchDaemons/com.example.daemon.plist"), home: home, user: "me") != nil)
  #expect(RootOpPolicy.steps(.bootout("/System/Library/LaunchDaemons/com.apple.x.plist"), home: home, user: "me") == nil)
  #expect(RootOpPolicy.steps(.bootout("/Library/LaunchDaemons/../../etc/x.plist"), home: home, user: "me") == nil)
  #expect(RootOpPolicy.steps(.bootout("system/x; rm -rf /"), home: home, user: "me") == nil)
  #expect(RootOpPolicy.steps(.pkgForget("com.example.pkg"), home: home, user: "me") != nil)
  #expect(RootOpPolicy.steps(.pkgForget("-rf"), home: home, user: "me") == nil)
  #expect(RootOpPolicy.steps(.removeWiFi(interface: "en0", ssid: "Café; $(x)"), home: home, user: "me")?.first?.argv
          == ["/usr/sbin/networksetup", "-removepreferredwirelessnetwork", "en0", "Café; $(x)"])
  #expect(RootOpPolicy.steps(.removeWiFi(interface: "en0;x", ssid: "a"), home: home, user: "me") == nil)
  #expect(RootOpPolicy.steps(.deleteSnapshot("2026-11-13-101010"), home: home, user: "me") != nil)
  #expect(RootOpPolicy.steps(.deleteSnapshot("x y"), home: home, user: "me") == nil)
}

@Test func rootMaintenanceRunsOnlySweepsOwnCommands() {
  let s = RootOpPolicy.steps(.maintenance("flushDNS"), home: home, user: "roy")
  #expect(s?.first?.argv == ["/bin/zsh", "-c", MaintenanceTask.flushDNS.shellCommand])
  #expect(s?.first?.env["SUDO_USER"] == "roy")
  #expect(RootOpPolicy.steps(.maintenance("speedUpMail"), home: home, user: "roy") == nil)  // runs as the user, not root
  #expect(RootOpPolicy.steps(.maintenance("rm -rf /"), home: home, user: "roy") == nil)
  #expect(RootOpPolicy.steps(.maintenance("flushDNS"), home: home, user: "roy; x") == nil)
  // Reset Home Permissions has a time limit; the others wait.
  #expect(RootOpPolicy.steps(.maintenance("repairPermissions"), home: home, user: "roy")?.first?.timeout == 480)
  #expect(s?.first?.timeout == nil)
}

@Test func helperStopsAStepThatRunsOverItsTimeLimit() {
  let start = Date()
  #expect(SweepHelper.run(RootOpPolicy.Step(["/bin/sleep", "120"], timeout: 0.5)) == "Waiting for the task timed out.")
  #expect(Date().timeIntervalSince(start) < 60)  // loose: the whole suite runs at once
  #expect(SweepHelper.run(RootOpPolicy.Step(["/bin/sh", "-c", "echo bad >&2; exit 3"])) == "bad")
  #expect(SweepHelper.run(RootOpPolicy.Step(["/usr/bin/true"])) == nil)
}

@Test func helperOperationsMirrorTheShellFallback() {
  let trash = URL(fileURLWithPath: "/Users/me/.Trash")
  let plan = LockedItemTrash.plan([URL(fileURLWithPath: "/Library/Caches/A")], trash: trash)
  #expect(plan.ops == [.trash(from: "/Library/Caches/A", to: plan.moves[0].trashed.path)])
  var st = UninstallSteps()
  st.adminBeforeOps = [.bootout("/Library/LaunchDaemons/a.plist")]; st.adminAfterOps = [.pkgForget("a")]
  #expect(st.adminOps(moving: [(URL(fileURLWithPath: "/Library/A"), trash.appending(path: "A"))])
          == [.bootout("/Library/LaunchDaemons/a.plist"), .trash(from: "/Library/A", to: "/Users/me/.Trash/A"), .pkgForget("a")])
  let ops = BackgroundItemRemoval.adminOps(daemons: [("com.x.d", URL(fileURLWithPath: "/Library/LaunchDaemons/com.x.d.plist"))], plists: [],
                                           destination: { trash.appending(path: $0.lastPathComponent) })
  #expect(ops == [.bootout("system/com.x.d"), .trash(from: "/Library/LaunchDaemons/com.x.d.plist", to: "/Users/me/.Trash/com.x.d.plist")])
}

@Test func helperMovesASystemCacheItemIntoTheTrash() throws {
  // /Library/Caches is writable by every user (sticky), so this runs without root; the helper runs the same steps as root.
  let name = "sweep-helper-test-\(UUID().uuidString.prefix(8))"
  let src = URL(fileURLWithPath: "/Library/Caches/\(name)")
  guard FileManager.default.createFile(atPath: src.path, contents: Data("x".utf8)) else { return }
  let dst = home.appending(path: ".Trash/\(name)")
  defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
  #expect(SweepHelper.perform([.trash(from: src.path, to: dst.path)], uid: getuid()) == nil)
  #expect(!FileManager.default.fileExists(atPath: src.path))
  #expect(FileManager.default.fileExists(atPath: dst.path))
  // A refused operation is reported and nothing runs.
  #expect(SweepHelper.perform([.trash(from: "/private/etc/hosts", to: dst.path + "2")], uid: getuid())?.hasPrefix("Refused") == true)
  #expect(FileManager.default.fileExists(atPath: "/private/etc/hosts"))
}

@Test func helperOnlyAcceptsAReplacementSignedAsSweepsHelper() throws {
  // Apple's own tools and unsigned files are refused.
  #expect(!SweepHelper.isSweepHelper("/bin/ls"))
  #expect(!SweepHelper.isSweepHelper("/nonexistent"))
  let dir = FileManager.default.temporaryDirectory.appending(path: "sweep-helper-update-\(UUID().uuidString.prefix(8))")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let target = dir.appending(path: "installed").path
  try Data("old".utf8).write(to: URL(fileURLWithPath: target))
  #expect(SweepHelper.replaceHelper(from: "/bin/ls", target: target) == "Not Sweep's helper.")
  #expect(try String(contentsOfFile: target, encoding: .utf8) == "old")
  // The signed helper inside a built Sweep is accepted and replaces the target.
  let built = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "dist/Sweep.app/" + SweepHelper.bundledPath).path
  guard SweepHelper.isSweepHelper(built) else { return }
  #expect(SweepHelper.replaceHelper(from: built, target: target) == nil)
  #expect(FileManager.default.contentsEqual(atPath: built, andPath: target))
}
