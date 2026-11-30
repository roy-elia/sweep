import Foundation

/// What is ticked in a Disk Map. It lives above any one folder, so moving between folders keeps it,
/// and one review can hold items from several folders. A ticked folder covers everything under it; a folder
/// with some ticked items below it shows as partly ticked.
public struct DiskMapSelection: Equatable, Sendable {
  public enum State: Equatable, Sendable { case none, partial, all }

  /// The ticked entries, none of them inside another ticked one.
  public private(set) var nodes: [URL: SizeNode] = [:]

  public init() {}

  public var isEmpty: Bool { nodes.isEmpty }
  public var count: Int { nodes.count }
  /// Bytes the ticked entries take (each counted once, since none sits inside another).
  public var bytes: Int64 { nodes.values.reduce(0) { $0 + $1.size } }
  /// The ticked entries, largest first.
  public var items: [SizeNode] { nodes.values.sorted { $0.size != $1.size ? $0.size > $1.size : $0.url.path < $1.url.path } }

  static func key(_ u: URL) -> String { u.standardizedFileURL.path }
  static func isInside(_ child: URL, _ folder: URL) -> Bool {
    let c = key(child), f = key(folder)
    return c.hasPrefix(f == "/" ? "/" : f + "/") && c != f
  }

  /// Ticked itself or through a ticked folder above it.
  public func isCovered(_ url: URL) -> Bool {
    nodes.keys.contains { $0 == url || Self.isInside(url, $0) }
  }

  public func state(_ node: SizeNode) -> State {
    if isCovered(node.url) { return .all }
    return nodes.keys.contains { Self.isInside($0, node.url) } ? .partial : .none
  }

  /// Ticks `node`; anything already ticked inside it folds into it.
  public mutating func select(_ node: SizeNode) {
    guard !isCovered(node.url) else { return }
    for k in nodes.keys where Self.isInside(k, node.url) { nodes[k] = nil }
    nodes[node.url] = node
  }

  /// Unticks `node` and everything under it. When it was ticked through a folder above it, that folder is
  /// replaced by its other entries along `ancestors` (the open path, root first), so they stay ticked.
  public mutating func deselect(_ node: SizeNode, ancestors: [SizeNode]) {
    for k in nodes.keys where k == node.url || Self.isInside(k, node.url) { nodes[k] = nil }
    guard let top = ancestors.first(where: { nodes[$0.url] != nil }), let start = ancestors.firstIndex(of: top) else { return }
    nodes[top.url] = nil
    // Walk down from the ticked folder to the node, ticking every sibling on the way.
    let chain = Array(ancestors[start...])
    for (i, folder) in chain.enumerated() {
      let next = i + 1 < chain.count ? chain[i + 1].url : node.url
      for c in folder.children where c.url != next && !c.isPurgeable && !c.isOtherItems { nodes[c.url] = c }
      if next == node.url { break }
    }
  }

  public mutating func toggle(_ node: SizeNode, ancestors: [SizeNode]) {
    if isCovered(node.url) { deselect(node, ancestors: ancestors) } else { select(node) }
  }

  public mutating func removeAll() { nodes = [:] }

  /// Drops entries that went to the Trash (and whatever was ticked inside them).
  public mutating func forget(_ urls: [URL]) {
    for u in urls { for k in nodes.keys where k == u || Self.isInside(k, u) { nodes[k] = nil } }
  }
}
