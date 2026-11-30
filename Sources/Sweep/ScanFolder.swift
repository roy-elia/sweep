import Foundation
import SweepCore

/// `--scan-folder <dir> [--out <file.json>]`: runs the Threat Removal scan, with every source the app uses, over one
/// folder only, and writes what it found per file. Read-only. Used to compare Sweep with other scanners on a sample
/// set (scripts/compare_malware.py). Nothing in the person's home is walked and the app's own scan cache is untouched.
enum ScanFolder {
  static func run(_ dir: String, out: String?) -> Never {
    let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: root.path) else {
      FileHandle.standardError.write(Data("no such folder: \(root.path)\n".utf8)); exit(2)
    }
    // An empty stand-in home, so only the folder is walked; the downloaded rule data still comes from the real one.
    let scratch = FileManager.default.temporaryDirectory.appending(path: "sweep-scan-folder-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let home = scratch.appending(path: "home")
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let loc = Locations(home: home, applicationFolders: [], systemLaunchFolders: [])
    var review = MalwareReview(locations: loc, cacheFile: scratch.appending(path: "cache.plist"), fullDiskAccess: false,
                               sources: .standard(.current, network: true))
    review.depth = .deep
    review.extraRoots = [root]
    let start = Date()
    let o = review.run()
    var found: [String: [String]] = [:]
    for g in o.groups {
      for item in g.items {
        let path = item.url.resolvingSymlinksInPath().path
        guard path.hasPrefix(root.path + "/") else { continue }
        found[path, default: []].append("\(g.title): \(item.category)")
      }
    }
    let doc: [String: Any] = [
      "folder": root.path, "seconds": Date().timeIntervalSince(start), "filesWalked": o.filesWalked, "filesRead": o.filesRead,
      "archivesOpened": o.archivesOpened, "sources": o.sourcesUsed, "found": found,
    ]
    let data = try! JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
    if let out { try! data.write(to: URL(fileURLWithPath: out)) } else { FileHandle.standardOutput.write(data) }
    FileHandle.standardError.write(Data("Sweep: \(found.count) flagged of \(o.filesWalked) files in \(String(format: "%.1f", Date().timeIntervalSince(start))) s (\(o.sourcesUsed.joined(separator: ", ")))\n".utf8))
    exit(0)
  }
}
