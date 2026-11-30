import Foundation

/// Keeping the Disk Map current after items are removed: removed entries leave the tree and every folder
/// above them shrinks by their size, so the bubbles, the list and the totals follow the disk.
extension SizeNode {
  /// This node without `removed` (anywhere below it), its size and its folders' sizes reduced to match.
  public func removing(_ removed: Set<URL>) -> SizeNode {
    guard !removed.isEmpty, isFolder else { return self }
    var gone: Int64 = 0
    var kids: [SizeNode] = []
    for c in children {
      if removed.contains(c.url) { gone += c.size; continue }
      let k = c.removing(removed)
      gone += c.size - k.size
      kids.append(k)
    }
    guard gone > 0 || kids.count != children.count else { return self }
    var n = SizeNode(url: url, size: max(0, size - gone), isFolder: isFolder, children: kids, isCloud: isCloud, title: title)
    n.isProtected = isProtected
    n.isPurgeable = isPurgeable
    return n
  }

  /// The open path after a removal: each folder is taken from the updated one above it, so sizes agree all the
  /// way down. A folder measured on its own (opened past the scan's depth) is updated in place. The path stops
  /// at a folder that was itself removed.
  public static func path(_ path: [SizeNode], removing removed: Set<URL>) -> [SizeNode] {
    var out: [SizeNode] = []
    for n in path {
      if removed.contains(n.url) { break }
      if let parent = out.last, let kid = parent.children.first(where: { $0.url == n.url }), !kid.children.isEmpty || n.children.isEmpty {
        out.append(kid)
      } else {
        out.append(n.removing(removed))
      }
    }
    return out
  }
}

/// One removal run on the Disk Map: how far it got, what it freed, and what could not be removed.
public struct DiskMapRemovalRun: Equatable, Sendable {
  public struct Failure: Equatable, Sendable {
    public let url: URL
    public let reason: String
    public init(url: URL, reason: String) { self.url = url; self.reason = reason }
  }

  public let total: Int
  public var done = 0
  public var freed: Int64 = 0
  public var removed: [URL] = []
  public var failures: [Failure] = []
  public var finished = false
  public var stopped = false

  public init(total: Int) { self.total = total }

  public var fraction: Double { total == 0 ? 1 : Double(done) / Double(total) }

  /// "Removal finished", or what went wrong.
  public var title: String {
    if !failures.isEmpty && removed.isEmpty { return "Couldn't remove the selected items" }
    if !failures.isEmpty { return "Some items stayed" }
    return stopped ? "Removal stopped" : "Removal finished"
  }
}
