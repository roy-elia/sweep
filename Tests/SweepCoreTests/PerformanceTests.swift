import Foundation
import Testing
@testable import SweepCore

private let intel = MaintenanceContext(isAppleSilicon: false, macOSMajor: 26, rootIsAPFS: true, hasTimeMachineSnapshots: true, hasPeriodicTool: false)

@Test func freeRAMHiddenOnAppleSiliconAndInQuickCheck() {
  var arm = intel
  arm.isAppleSilicon = true
  #expect(MaintenanceTask.freeRAM.isAvailable(in: .module, intel))
  #expect(!MaintenanceTask.freeRAM.isAvailable(in: .module, arm))
  #expect(!MaintenanceTask.freeRAM.isAvailable(in: .quickCheck, intel))
  #expect(!MaintenanceTask.freeRAM.needsAdmin)
  #expect(MaintenanceTask.freeRAM.runsInProcess)
}

@Test func speedUpMailCompactsEachIndexThenReimports() throws {
  let s = try Sandbox()
  #expect(MailSpeedUp.find(home: s.home) == .noMailFolders)
  try FileManager.default.createDirectory(at: s.home.appending(path: "Library/Mail/V10/MailData"), withIntermediateDirectories: true)
  #expect(MailSpeedUp.find(home: s.home) == .noMailFolders)
  let db = s.home.appending(path: "Library/Mail/V10/MailData/Envelope Index")
  FileManager.default.createFile(atPath: db.path, contents: nil)
  #expect(SQLite.exec(db, ["CREATE TABLE messages (id INTEGER, subject TEXT)"]
    + (0..<300).map { "INSERT INTO messages VALUES (\($0), '\(String(repeating: "s", count: 300))')" } + ["DELETE FROM messages"]) == nil)
  let before = FileSizer.size(of: db)
  #expect(MailSpeedUp.find(home: s.home) == .indexes([db]))
  final class Box: @unchecked Sendable { var imported: [URL] = [] }
  let box = Box()
  #expect(MailSpeedUp.run([db], home: s.home, importer: { box.imported.append($0) }).isEmpty)
  #expect(FileSizer.size(of: URL(fileURLWithPath: db.path)) < before)
  #expect(box.imported == [s.home.appending(path: "Library/Mail")])
  #expect(MaintenanceTask.speedUpMail.runsInProcess && !MaintenanceTask.speedUpMail.needsAdmin)
}

@Test func performanceResultsUseSweepWording() {
  #expect(PerformanceCopy.done(.runTasks, count: 3) == "3 Maintenance Tasks Completed")
  #expect(PerformanceCopy.done(.loginItems, count: 1) == "1 Login Item Removed")
  #expect(PerformanceCopy.done(.backgroundItems, count: 2) == "2 Background Items Removed")
  #expect(PerformanceCopy.taskError(.flushDNS, .unknown) == "\"Reset DNS Cache\" failed to run, and macOS gave no reason.")
  #expect(PerformanceCopy.failure(fromToolError: "execution error: User canceled. (-128)") == .notAuthorized)
  #expect(PerformanceCopy.failure(fromToolError: "Cancelled.") == .notAuthorized)
  #expect(PerformanceCopy.failure(fromToolError: "Waiting for the script timed out") == .timedOut)
  #expect(PerformanceCopy.failure(fromToolError: "zsh: no matches found") == .unknown)
}

@Test func thinSnapshotsNeedTimeMachineSnapshotsOnAPFS() {
  var c = intel
  #expect(MaintenanceTask.thinSnapshots.isAvailable(in: .module, c))
  #expect(!MaintenanceTask.thinSnapshots.isAvailable(in: .quickCheck, c))
  c.hasTimeMachineSnapshots = false
  #expect(!MaintenanceTask.thinSnapshots.isAvailable(in: .module, c))
  c.hasTimeMachineSnapshots = true; c.rootIsAPFS = false
  #expect(!MaintenanceTask.thinSnapshots.isAvailable(in: .module, c))
  #expect(MaintenanceTask.thinSnapshots.shellCommand == "tmutil thinlocalsnapshots / 1073741824 3")
}

@Test func snapshotListingGate() {
  let listed = "Snapshots for disk /:\ncom.apple.TimeMachine.2026-11-01-101010.local\n"
  #expect(LocalSnapshotGate.parse(stdout: listed, stderr: ""))
  #expect(!LocalSnapshotGate.parse(stdout: "Snapshots for disk /:\n", stderr: ""))
  #expect(!LocalSnapshotGate.parse(stdout: "Snapshots for disk /:\ncom.apple.os.update-ABC\n", stderr: ""))
  #expect(!LocalSnapshotGate.parse(stdout: listed, stderr: "Error: something"))
}

@Test func quickCheckTaskListIsShort() {
  var old = intel
  old.macOSMajor = 13; old.hasPeriodicTool = true
  let care = MaintenanceTask.allCases.filter { $0.isAvailable(in: .quickCheck, old) }
  #expect(Set(care) == [.periodicScripts, .flushDNS, .freePurgeable])
  #expect(MaintenanceTask.allCases.filter { $0.isAvailable(in: .quickCheck, intel) } == [.flushDNS, .freePurgeable])
  #expect(!MaintenanceTask.periodicScripts.isAvailable(in: .module, intel))
}

@Test func memoryReleaserStaysWithinItsLimit() {
  let p = MemoryReleaser.pages()
  #expect(p != nil)
  #expect(MemoryReleaser.budget(MemoryReleaser.Pages(free: 100, inactive: 50), physical: 1000) == 100)
  #expect(MemoryReleaser.budget(MemoryReleaser.Pages(free: 10, inactive: 0), physical: 1000) == 0)
  #expect(MemoryReleaser.run(limit: 0) == 0)
  let held = MemoryReleaser.run(limit: 8 << 20, chunk: 1 << 20)
  #expect(held <= 8 << 20)
  #expect(held == 8 << 20 || held < 8 << 20)
  #expect(MemoryReleaser.run(limit: 8 << 20, chunk: 1 << 20, isCancelled: { true }) == 0)
}

@Test func purgeableEstimateComesFromTheSystem() {
  // The private API is looked up at run time; when present the estimate is never negative.
  if PurgeableSpace.isAvailable {
    #expect((PurgeableSpace.estimate() ?? -1) >= 0)
    #expect(!MaintenanceTask.freePurgeable.needsAdmin)
  } else {
    #expect(PurgeableSpace.estimate() == nil)
    #expect(MaintenanceTask.freePurgeable.needsAdmin)
  }
}

@Test func loginItemsFromBTMDump() {
  let dump = """
  ========================
   Records for UID 501 : 1234
  ========================
   #1:
                   UUID: A
                   Name: Raycast
                   Type: app (0x2)
            Disposition: [enabled, allowed, notified] (0xb)
                    URL: file:///Applications/Raycast.app/
   #2:
                   Name: Gone
                   Type: app (0x2)
            Disposition: [enabled, allowed, notified] (0xb)
                    URL: file:///Applications/Gone.app/
   #3:
                   Name: Off
                   Type: app (0x2)
            Disposition: [disabled, allowed] (0x2)
                    URL: file:///Applications/Off.app/
   #4:
                   Name: Helper
                   Type: agent (0x8)
            Disposition: [enabled, allowed, notified] (0xb)
                    URL: file:///Library/LaunchAgents/x.plist
  ========================
   Records for UID 502 : 5678
  ========================
   #1:
                   Name: Other
                   Type: app (0x2)
            Disposition: [enabled, allowed, notified] (0xb)
                    URL: file:///Applications/Other.app/
  """
  let present: Set<String> = ["/Applications/Raycast.app", "/Applications/Off.app", "/Applications/Other.app"]
  let e = LoginItemList.parseBTM(dump, uid: 501, exists: { present.contains(URL(fileURLWithPath: $0).standardizedFileURL.path) })
  #expect(e.map(\.name) == ["Raycast"])
}

@Test func loginItemsListOnlyExistingPaths() {
  // Read-only: the real list, if readable, never holds a missing path.
  for e in LoginItemList.read() ?? [] { #expect(FileManager.default.fileExists(atPath: e.url.path)) }
}

@Test func backgroundItemRemovalStopsThenTrashes() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "sweep-bg-\(UUID().uuidString)")
  let agents = root.appending(path: "Library/LaunchAgents"), daemons = root.appending(path: "LaunchDaemons")
  try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: daemons, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let agent = agents.appending(path: "file-name.plist")
  try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.agent"], format: .xml, options: 0).write(to: agent)
  let daemon = daemons.appending(path: "com.example.daemon.plist")
  try Data("not a plist".utf8).write(to: daemon)

  let plan = BackgroundItemRemoval.plan([agent, daemon], uid: 501)
  #expect(plan.userStops == [["bootout", "gui/501/com.example.agent"]])
  #expect(plan.userTrash == [agent])
  #expect(plan.adminItems.map(\.label) == ["com.example.daemon"])

  let cmd = BackgroundItemRemoval.adminCommand(daemons: plan.adminItems, plists: [], destination: { URL(fileURLWithPath: "/T/" + $0.lastPathComponent) })
  #expect(cmd == "/bin/launchctl bootout 'system/com.example.daemon' 2>/dev/null || true; /bin/mv -n '\(daemon.path)' '/T/com.example.daemon.plist'")
  #expect(!cmd.contains("rm "))
}
