import Foundation

/// Items and folders the person never wants to see in results again.
/// An ignored folder also hides everything inside it. Stored as JSON.
public struct IgnoreList: Sendable {
  public struct Entry: Codable, Hashable, Sendable {
    public let key: String      // file path, or the full URL for non-file items (permissions, tasks)
    public let tool: String     // where it was ignored, for display
    public let added: Date
    public init(key: String, tool: String, added: Date = Date()) { self.key = key; self.tool = tool; self.added = added }
  }

  public let file: URL
  public init(file: URL) { self.file = file }

  public static var standard: IgnoreList {
    IgnoreList(file: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Sweep/ignore-list.json"))
  }

  public static func key(_ url: URL) -> String { url.isFileURL ? url.standardizedFileURL.path : url.absoluteString }

  public func entries() -> [Entry] {
    guard let d = try? Data(contentsOf: file) else { return [] }
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .iso8601
    return (try? dec.decode([Entry].self, from: d)) ?? []
  }

  func save(_ e: [Entry]) {
    let enc = JSONEncoder()
    enc.dateEncodingStrategy = .iso8601
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? enc.encode(e).write(to: file, options: .atomic)
  }

  public func add(_ urls: [URL], tool: String) {
    var e = entries()
    let have = Set(e.map(\.key))
    e += urls.map(Self.key).filter { !have.contains($0) }.map { Entry(key: $0, tool: tool) }
    save(e)
  }

  public func remove(_ keys: Set<String>) { save(entries().filter { !keys.contains($0.key) }) }

  public func isIgnored(_ url: URL, keys: Set<String>) -> Bool {
    let k = Self.key(url)
    if keys.contains(k) { return true }
    guard url.isFileURL else { return false }
    return keys.contains { $0.hasPrefix("/") && k.hasPrefix($0 + "/") }
  }

  /// Removes ignored items (and groups left empty) from scan results.
  public func filter(_ groups: [ScanGroup], preselect: Set<URL>) -> (groups: [ScanGroup], preselect: Set<URL>) {
    let keys = Set(entries().map(\.key))
    guard !keys.isEmpty else { return (groups, preselect) }
    let g = groups.map { var g = $0; g.items.removeAll { isIgnored($0.url, keys: keys) }; return g }.filter { !$0.items.isEmpty }
    let kept = Set(g.flatMap(\.items).map(\.url))
    return (g, preselect.intersection(kept))
  }
}
