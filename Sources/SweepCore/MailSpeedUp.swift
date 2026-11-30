import Foundation
import SQLite3

/// Rebuild Mail Index: with Mail quit, VACUUM each `~/Library/Mail/V*/MailData/Envelope Index`,
/// then have Spotlight import ~/Library/Mail again. Quitting and reopening Mail is the caller's (AppKit) part.
public enum MailSpeedUp {
  public static let mailBundleID = "com.apple.mail"
  // The result sentences.
  public static let noMailFolders = "Rebuild Mail Index did not run: no mail folders were found."
  public static let noAccess = "Rebuild Mail Index can't read Mail's index without Full Disk Access. Allow Sweep under System Settings > Privacy & Security > Full Disk Access, then retry."
  public static let mailDidNotQuit = "Mail is still open, so Rebuild Mail Index was skipped."

  public enum Found: Equatable, Sendable {
    case noAccess, noMailFolders
    case indexes([URL])
  }

  /// The Envelope Index files, or why there are none.
  public static func find(home: URL) -> Found {
    let mail = home.appending(path: "Library/Mail")
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: mail.path, isDirectory: &isDir), isDir.boolValue else { return .noMailFolders }
    // ~/Library/Mail is guarded by macOS: without Full Disk Access it cannot be listed.
    guard let versions = try? FileManager.default.contentsOfDirectory(atPath: mail.path) else { return .noAccess }
    let found = versions.filter { $0.range(of: #"^V\d+$"#, options: .regularExpression) != nil }
      .map { mail.appending(path: "\($0)/MailData/Envelope Index") }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
      .sorted { $0.path < $1.path }
    return found.isEmpty ? .noMailFolders : .indexes(found)
  }

  /// Compacts each index and starts Spotlight's re-import of the Mail folder. Returns error lines.
  /// `importer` runs `/usr/bin/mdimport <folder>`; it is started and not waited for.
  public static func run(_ indexes: [URL], home: URL, importer: (URL) -> Void = startImport) -> [String] {
    var errors: [String] = []
    for db in indexes {
      if let e = vacuum(db) { errors.append("\"Rebuild Mail Index\": \(e)") }
    }
    if errors.count < indexes.count { importer(home.appending(path: "Library/Mail")) }
    return errors
  }

  static func vacuum(_ db: URL) -> String? {
    var h: OpaquePointer?
    guard sqlite3_open_v2(db.path, &h, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      let e = h.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open the index"; sqlite3_close(h); return e
    }
    defer { sqlite3_close(h) }
    sqlite3_busy_timeout(h, 5000)
    guard sqlite3_exec(h, "VACUUM;", nil, nil, nil) == SQLITE_OK else { return String(cString: sqlite3_errmsg(h)) }
    return nil
  }

  public static func startImport(_ folder: URL) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/mdimport")
    p.arguments = [folder.path]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try? p.run()
  }
}
