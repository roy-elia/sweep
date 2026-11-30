import AppKit
import SweepCore

/// `--report <file.json>`: runs every module's scan on this Mac and writes the numbers.
/// Read-only: nothing is moved, deleted or changed.
@MainActor
enum Report {
  static func run(out: String) {
    _ = NSApplication.shared
    let m = AppModel()
    var modules: [[String: Any]] = []
    if CommandLine.arguments.contains("--disk-map") { modules.append(diskMap(m.locations.home)) }
    // `--module Protection` limits the report to one module.
    let only = CommandLine.arguments.firstIndex(of: "--module").flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
    for mod in Module.allCases where m.flows[mod] != nil && mod != .toolkit && (only == nil || mod.title == only) {
      let f = m.flow(mod)
      var tiles: [[String: Any]] = []
      for t in f.tiles {
        let start = Date()
        f.deliver(t, t.scanner(m.locations))
        tiles.append([
          "id": t.id, "title": t.title, "bytes": t.total, "count": t.items.count, "records": t.records, "headline": t.headline,
          "selectedBytes": t.selectedBytes, "selectedCount": t.selected.count, "note": t.note ?? "",
          "seconds": Date().timeIntervalSince(start),
          "groups": t.groups.map { g in
            ["title": g.title, "bytes": g.size, "count": g.items.count, "records": g.records, "locked": g.items.first?.locked ?? "",
             "top": g.items.sorted { $0.size > $1.size }.prefix(15).map { ["path": $0.url.isFileURL ? $0.url.path : $0.url.absoluteString, "bytes": $0.size, "note": $0.note ?? ""] }]
          },
        ])
        FileHandle.standardError.write(Data("\(mod.title) / \(t.title): \(ByteFormat.string(t.total)), \(t.items.count) items\n".utf8))
      }
      modules.append(["module": mod.title, "tiles": tiles])
    }
    let stats = SystemStats.read()
    let doc: [String: Any] = ["date": ISO8601DateFormatter().string(from: Date()), "diskFree": stats.diskFree, "modules": modules]
    let data = try! JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")
    exit(0)
  }

  /// `--disk-map`: times a Disk Map of the home folder, as the window builds it (depth 3).
  static func diskMap(_ root: URL) -> [String: Any] {
    let start = Date()
    let n = DiskMap.build(root, depth: 3)
    let s = Date().timeIntervalSince(start)
    FileHandle.standardError.write(Data("Disk Map / \(root.path): \(ByteFormat.string(n.size)) in \(String(format: "%.1f", s)) s\n".utf8))
    return ["module": "Disk Map", "seconds": s, "bytes": n.size,
            "top": n.children.prefix(15).map { ["path": $0.url.path, "bytes": $0.size] }]
  }
}
