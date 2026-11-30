import Foundation
import SQLite3
import Testing
@testable import SweepCore

private func accountsDB(at url: URL, accounts: [(id: String, type: String, active: Int)]) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  var db: OpaquePointer?
  #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
  defer { sqlite3_close(db) }
  var sql = "CREATE TABLE ZACCOUNTTYPE (Z_PK INTEGER PRIMARY KEY, ZIDENTIFIER VARCHAR); CREATE TABLE ZACCOUNT (Z_PK INTEGER PRIMARY KEY, ZACTIVE INTEGER, ZACCOUNTTYPE INTEGER, ZIDENTIFIER VARCHAR);"
  var types: [String] = []
  for a in accounts where !types.contains(a.type) { types.append(a.type) }
  for (i, t) in types.enumerated() { sql += "INSERT INTO ZACCOUNTTYPE VALUES (\(i + 1), '\(t)');" }
  for (i, a) in accounts.enumerated() { sql += "INSERT INTO ZACCOUNT VALUES (\(i + 1), \(a.active), \(types.firstIndex(of: a.type)! + 1), '\(a.id)');" }
  #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
}

@Test func trashBinsListEveryVolumeAndCloudTrash() throws {
  let s = try Sandbox()
  let uid = getuid()
  try s.file(".Trash/a.dmg", bytes: 5000)
  try s.file("Library/Mobile Documents/com~apple~CloudDocs/.Trash/gone.pdf", bytes: 6000)
  try s.file("Library/Mobile Documents/com~apple~Pages/Documents/.Trash/old.pages", bytes: 7000)
  try s.file("Library/CloudStorage/Dropbox/.Trash/x.bin", bytes: 8000)
  try s.file("Library/CloudStorage/NoAttr/.Trash/y.bin", bytes: 9000)
  let dropbox = s.home.appending(path: "Library/CloudStorage/Dropbox/.Trash")
  #expect(setxattr(dropbox.path, "com.apple.fileprovider.trash", "1", 1, 0, 0) == 0)
  // A File Provider trash that is really the iCloud one must not be counted twice.
  try FileManager.default.createDirectory(at: s.home.appending(path: "Library/CloudStorage/Twin"), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: s.home.appending(path: "Library/CloudStorage/Twin/.Trash"),
                                             withDestinationURL: s.home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/.Trash"))
  let vol = s.root.appending(path: "Volumes/Stick")
  try s.file(".Trashes/\(uid)/movie.mov", bytes: 9000, under: vol)
  try s.file(".Trashes/\(uid + 1)/other.mov", bytes: 9000, under: vol)
  let groups = TrashBinScanner(locations: s.locations, uid: uid, volumes: [vol]).scan()
  #expect(groups.map(\.title) == ["Trash", "iCloud Drive Trash", "iCloud Pages Trash", "Dropbox Trash", "Stick Trash"])
  #expect(groups.last?.items.map(\.name) == ["movie.mov"])
}

@Test func mailAttachmentsOnlyFromEnabledImapAccounts() throws {
  let s = try Sandbox()
  let mail = s.home.appending(path: "Library/Mail")
  try s.file("PersistenceInfo.plist", under: mail,
             data: try PropertyListSerialization.data(fromPropertyList: ["LastUsedVersionDirectoryName": "V10"], format: .xml, options: 0))
  try s.file("V9/IMAP-ON/INBOX.mbox/g/Data/Attachments/1/2/old.pdf", bytes: 1000, under: mail)
  try s.file("V10/ON/INBOX.mbox/g/Data/Attachments/1/2/a.pdf", bytes: 20000, under: mail)
  try s.file("V10/ON/INBOX.mbox/g/Data/Messages/1.emlx", bytes: 100, under: mail)
  try s.file("V10/OFF/INBOX.mbox/g/Data/Attachments/1/2/b.pdf", bytes: 20000, under: mail)
  try s.file("V10/POP/INBOX.mbox/g/Data/Attachments/1/2/c.pdf", bytes: 20000, under: mail)
  try s.file("V10/MailData/Attachments/x.bin", bytes: 20000, under: mail)
  try accountsDB(at: s.home.appending(path: "Library/Accounts/Accounts4.sqlite"),
                 accounts: [("ON", "com.apple.account.IMAP", 1), ("OFF", "com.apple.account.IMAP", 0), ("POP", "com.apple.account.POP", 1)])
  let r = MailScanner(locations: s.locations).scan()
  #expect(r.groups.map(\.title) == ["Mail Attachments"])
  #expect(r.groups[0].items.map(\.name) == ["a.pdf"])
  #expect(r.preselect == Set(r.groups[0].items.map(\.url)))
}

@Test func mailFallsBackToEveryAccountAndHighestVersion() throws {
  let s = try Sandbox()
  let mail = s.home.appending(path: "Library/Mail")
  try s.file("V9/A/INBOX.mbox/g/Data/Attachments/1/old.pdf", bytes: 5000, under: mail)
  try s.file("V10/A/INBOX.mbox/g/Data/Attachments/1/a.pdf", bytes: 5000, under: mail)
  try s.file("V10/B/INBOX.mbox/g/Data/Attachments/1/b.pdf", bytes: 5000, under: mail)
  let r = MailScanner(locations: s.locations).scan()
  #expect(Set(r.groups[0].items.map(\.name)) == ["a.pdf", "b.pdf"])
}

@Test func mailTrashTakesMessagesAndTheirAttachments() throws {
  let s = try Sandbox()
  let mail = s.home.appending(path: "Library/Mail")
  let box = "V10/A/Deleted Messages.mbox/g/Data/0/Messages"
  try s.file("\(box)/55.emlx", bytes: 3000, under: mail)
  try s.file("\(box)/55.2.emlxpart", bytes: 3000, under: mail)
  try s.file("\(box)/56.emlx", bytes: 3000, under: mail)
  try s.file("V10/A/Deleted Messages.mbox/g/Data/0/Attachments/55/2/doc.pdf", bytes: 30000, under: mail)
  try s.file("V10/A/INBOX.mbox/g/Data/0/Messages/9.emlx", bytes: 3000, under: mail)
  let r = MailScanner(locations: s.locations).scan(includeTrash: true)
  #expect(r.groups.map(\.title) == ["Mail Trash"])   // trash attachments are not counted twice
  let names = Set(r.groups[0].items.map(\.name))
  #expect(names == ["55.emlx", "55.2.emlxpart", "56.emlx", "55"])
  #expect(r.preselect.count == 4)
  // In Cleanup they are Trash Folders' "Mail Trashes", not Mail Attachments'.
  #expect(MailScanner(locations: s.locations).scan().groups.isEmpty)
  let bin = try #require(MailScanner(locations: s.locations).trashGroup())
  #expect(bin.title == "Mail Trashes" && Set(bin.items.map(\.name)) == names)
  // Only the ticked message goes, deleted for good like the other bins; the inbox is refused.
  let gone = try #require(bin.items.first { $0.name == "56.emlx" })
  let inbox = mail.appending(path: "V10/A/INBOX.mbox/g/Data/0/Messages/9.emlx")
  let removal = TrashBinScanner.remove([gone.url, inbox], sizes: [gone.url: gone.size])
  #expect(removal.removed == [gone.url] && removal.failed.map(\.0) == [inbox])
  #expect(!FileManager.default.fileExists(atPath: gone.url.path) && FileManager.default.fileExists(atPath: inbox.path))
  #expect(MailScanner.isMailTrashEntry(mail.appending(path: "V10/A/Deleted Messages.mbox/g/Data/0/Attachments/55")))
}

@Test func mailDownloadsTickOnlyUnmodifiedFiles() throws {
  let s = try Sandbox()
  let same = try s.file("Library/Mail Downloads/untouched.pdf", bytes: 5000)
  let edited = try s.file("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/edited.pdf", bytes: 5000)
  let t0 = Date(timeIntervalSince1970: 1_700_000_000)
  var rv = URLResourceValues(); rv.creationDate = t0; rv.contentModificationDate = t0
  var u1 = same; try u1.setResourceValues(rv)
  rv.contentModificationDate = t0.addingTimeInterval(3600)
  var u2 = edited; try u2.setResourceValues(rv)
  let r = MailScanner(locations: s.locations).scan()
  #expect(Set(r.groups[0].items.map(\.name)) == ["untouched.pdf", "edited.pdf"])
  #expect(r.preselect.map(\.lastPathComponent) == ["untouched.pdf"])
}

@Test func trashBinsRemoveOnlyTickedEntries() throws {
  let s = try Sandbox()
  let uid = getuid()
  let keep = try s.file(".Trash/keep.txt", bytes: 3000)
  let gone = try s.file(".Trash/gone.txt", bytes: 4000)
  let locked = try s.file(".Trash/Locked/inner.txt", bytes: 2000)
  #expect(chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)
  let vol = s.root.appending(path: "Volumes/Stick")
  let volItem = try s.file(".Trashes/\(uid)/movie.mov", bytes: 9000, under: vol)
  let notBin = try s.file("Documents/report.txt", bytes: 100)
  let lockedDir = locked.deletingLastPathComponent()
  let r = TrashBinScanner.remove([gone, lockedDir, volItem, notBin], sizes: [gone: 4000, lockedDir: 2000, volItem: 9000])
  #expect(Set(r.removed) == [gone, lockedDir, volItem])
  #expect(r.freed == 15000)
  #expect(r.failed.map(\.0) == [notBin])
  #expect(FileManager.default.fileExists(atPath: keep.path))
  #expect(FileManager.default.fileExists(atPath: notBin.path))
  #expect(!FileManager.default.fileExists(atPath: gone.path))
  // The whole Trash may be emptied only when nothing unticked is left in it.
  let scanner = TrashBinScanner(locations: s.locations, uid: uid, volumes: [vol])
  #expect(!scanner.onlyLeft([]))
  #expect(scanner.onlyLeft([keep]))
}
