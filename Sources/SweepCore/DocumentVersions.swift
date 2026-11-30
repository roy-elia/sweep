import Foundation

/// Old saved versions (NSFileVersion) of Pages, Keynote, Numbers and Sketch documents.
/// Each item stands for one version. Its URL uses the `sweep-version` scheme: the path is the
/// document's path plus a readable label, and the query holds the version's exact date, so the
/// item can never be mistaken for a file to move.
public enum DocumentVersions {
  public static let scheme = "sweep-version"
  /// A version saved this soon after the previous one is a near-duplicate.
  static let closeInterval: TimeInterval = 4 * 3600

  static let contentTypes = [
    "com.apple.iwork.pages.sffpages", "com.apple.iwork.pages.pages", "com.apple.iwork.pages.sfftemplate",
    "com.apple.iwork.keynote.sffkey", "com.apple.iwork.keynote.key", "com.apple.iwork.keynote.sffkth",
    "com.apple.iwork.numbers.sffnumbers", "com.apple.iwork.numbers.numbers", "com.apple.iwork.numbers.sfftemplate",
    "com.apple.iwork.pages.pages-tef", "com.apple.iwork.keynote.key-tef", "com.apple.iwork.numbers.numbers-tef",
    "com.bohemiancoding.sketch.drawing", "com.bohemiancoding.sketch.drawing.single",
  ]
  static let apps: [String: String] = ["pages": "Pages", "key": "Keynote", "numbers": "Numbers", "sketch": "Sketch"]

  /// Documents Spotlight knows about in the home folder.
  public static func documents(in home: URL) -> [URL] {
    let types = contentTypes.map { "kMDItemContentType == '\($0)'" }
    // By name too, for files Spotlight typed generically; not ".key", which many unrelated files use.
    let names = ["pages", "numbers", "sketch"].map { "kMDItemFSName == '*.\($0)'c" }
    guard let out = JunkTools.output("/usr/bin/mdfind", ["-onlyin", home.path, (types + names).joined(separator: " || ")], timeout: 20) else { return [] }
    return Set(out.split(separator: "\n").map(String.init)).sorted().map { URL(fileURLWithPath: $0) }
      .filter { apps[$0.pathExtension.lowercased()] != nil && !$0.path.contains("/.Trash/") }
  }

  /// Every non-current version of each document, with a size. The note is the document's name.
  public static func scan(_ docs: [URL], isCancelled: () -> Bool = { false }) -> [ScanItem] {
    docs.flatMap { doc -> [ScanItem] in
      guard !isCancelled() else { return [] }
      let versions = (NSFileVersion.otherVersionsOfItem(at: doc) ?? []).compactMap { v -> (NSFileVersion, Date)? in
        v.modificationDate.map { (v, $0) }
      }
      return versions.compactMap { v, date in
        let size = FileSizer.size(of: v.url)
        guard size > 0 else { return nil }
        return ScanItem(url: itemURL(doc, date), size: size, category: "Document Versions", modified: date,
                        note: doc.lastPathComponent, info: apps[doc.pathExtension.lowercased()])
      }
    }
  }

  static func itemURL(_ doc: URL, _ date: Date) -> URL {
    var c = URLComponents()
    c.scheme = scheme
    c.path = doc.path + "/" + "Saved " + date.formatted(date: .abbreviated, time: .shortened).replacingOccurrences(of: "/", with: "-")
    c.queryItems = [URLQueryItem(name: "t", value: String(date.timeIntervalSinceReferenceDate))]
    return c.url!
  }

  /// The document and version date an item stands for.
  static func parse(_ url: URL) -> (doc: URL, date: Date)? {
    guard url.scheme == scheme, let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let t = c.queryItems?.first(where: { $0.name == "t" })?.value.flatMap(TimeInterval.init) else { return nil }
    return (URL(fileURLWithPath: c.path).deletingLastPathComponent(), Date(timeIntervalSinceReferenceDate: t))
  }

  /// Per document, oldest first: a version is ticked when it is neither the oldest nor the newest
  /// and was saved less than 4 hours after the one before it.
  static func ticks(_ items: [ScanItem]) -> Set<URL> {
    var out = Set<URL>()
    for (_, list) in Dictionary(grouping: items, by: { parse($0.url)?.doc.path ?? "" }) {
      let sorted = list.sorted { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
      guard sorted.count > 2 else { continue }
      for i in 1..<(sorted.count - 1) {
        if let a = sorted[i - 1].modified, let b = sorted[i].modified, b.timeIntervalSince(a) < closeInterval { out.insert(sorted[i].url) }
      }
    }
    return out
  }

  /// Copies each version into the Trash, then removes it from the document's version store.
  /// A version whose copy fails is left alone.
  public static func remove(_ items: [ScanItem], trash: URL) -> (freed: Int64, errors: [String]) {
    var freed: Int64 = 0, errors: [String] = []
    for item in items {
      guard let (doc, date) = parse(item.url) else { continue }
      guard let v = (NSFileVersion.otherVersionsOfItem(at: doc) ?? []).first(where: {
        $0.modificationDate.map { abs($0.timeIntervalSince(date)) < 0.001 } ?? false
      }) else { errors.append("\(doc.lastPathComponent): version no longer exists"); continue }
      let stem = doc.deletingPathExtension().lastPathComponent, ext = doc.pathExtension
      let label = date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: ".")
      let dest = JunkTools.unique(trash.appending(path: "\(stem) (version \(label)).\(ext)"))
      do {
        try FileManager.default.copyItem(at: v.url, to: dest)
        try v.remove()
        freed += item.size
      } catch {
        errors.append("\(doc.lastPathComponent): \(error.localizedDescription)")
      }
    }
    return (freed, errors)
  }
}

/// Small process and naming helpers for the System Junk sources.
enum JunkTools {
  /// Runs a tool and returns its standard output, or nil on failure or after `timeout` seconds.
  static func output(_ path: String, _ args: [String], timeout: TimeInterval) -> String? {
    guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    do { try p.run() } catch { return nil }
    var data = Data()
    let reader = DispatchQueue(label: "junk.tool.read")
    let readDone = DispatchSemaphore(value: 0)
    reader.async { data = out.fileHandleForReading.readDataToEndOfFile(); readDone.signal() }
    if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); _ = readDone.wait(timeout: .now() + 2); return nil }
    readDone.wait()
    return p.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
  }

  /// `url`, or the same name with " 2", " 3" … before the extension when something already has it.
  static func unique(_ url: URL) -> URL {
    let fm = FileManager.default
    guard fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil else { return url }
    let dir = url.deletingLastPathComponent(), ext = url.pathExtension, stem = url.deletingPathExtension().lastPathComponent
    for n in 2... {
      let candidate = dir.appending(path: ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
      if !fm.fileExists(atPath: candidate.path) && (try? fm.destinationOfSymbolicLink(atPath: candidate.path)) == nil { return candidate }
    }
    return url
  }
}
