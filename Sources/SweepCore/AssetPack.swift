import Foundation
import ImageIO

/// An optional pack of assets the owner supplies (for example, assets they hold a licence for) that
/// replaces Sweep's own defaults slot by slot. A pack is a folder with a `manifest.json`:
///
///     {"version": 1,
///      "sounds":  {"scanStart": "sounds/start.wav", ...},
///      "modules": {"cleanup": {"emblem": "images/cleanup.png",
///                              "buttonFill": "images/cleanup-fill.png",
///                              "intro":    {"file": "motion/cleanup-intro.heif", "fps": 30, "restFrame": 30},
///                              "scanLoop": {"file": "motion/cleanup-loop.heif", "fps": 30}}}}
///
/// Paths are relative to the pack folder and may not leave it. Any slot left out keeps Sweep's default.
/// See docs/asset-pack.md.
public struct AssetPack: Sendable {
  public struct Sequence: Codable, Equatable, Sendable {
    public var file: String
    public var fps: Double?
    public var restFrame: Int?
  }

  public struct ModuleAssets: Codable, Equatable, Sendable {
    public var emblem: String?
    public var buttonFill: String?
    public var intro: Sequence?
    public var scanLoop: Sequence?
  }

  public struct Manifest: Codable, Sendable {
    public var version: Int
    public var sounds: [String: String]?
    public var modules: [String: ModuleAssets]?
    /// Tool icons by tool id (systemJunk, login, privacy.safari ...), drawn in place of the tool's symbol.
    public var icons: [String: String]?
    /// Interface art by place, drawn in place of a symbol there. Keys are free-form (see docs/asset-pack.md):
    /// `feature.<id>`, `group.<group title>`, `task.<task id>`, `rail.<module>.active|inactive`, `ui.<control>`.
    public var art: [String: String]? = nil
  }

  public static let manifestName = "manifest.json"
  static let audioTypes: Set<String> = ["wav", "caf", "aif", "aiff", "m4a", "mp3"]
  static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "pdf"]
  static let sequenceTypes: Set<String> = ["heic", "heif", "png", "apng", "gif"]
  static let moduleKeys: Set<String> = ["emblem", "buttonFill", "intro", "scanLoop"]

  public let root: URL
  public let manifest: Manifest
  private let rawModuleKeys: [String: [String]]

  public static func load(from root: URL) throws -> AssetPack {
    let data = try Data(contentsOf: root.appending(path: manifestName))
    let manifest = try JSONDecoder().decode(Manifest.self, from: data)
    let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    let modules = raw?["modules"] as? [String: Any] ?? [:]
    let keys = modules.compactMapValues { ($0 as? [String: Any]).map { Array($0.keys) } }
    return AssetPack(root: root.standardizedFileURL, manifest: manifest, rawModuleKeys: keys)
  }

  /// The file for a relative path, or nil if it is missing, absolute, or leaves the pack folder.
  public func url(_ relative: String?) -> URL? {
    guard let relative, safe(relative) else { return nil }
    let u = root.appending(path: relative).standardizedFileURL
    return FileManager.default.fileExists(atPath: u.path) ? u : nil
  }

  public func sound(_ slot: String) -> URL? { url(manifest.sounds?[slot]) }
  public func module(_ id: String) -> ModuleAssets? { manifest.modules?[id] }
  public func icon(_ id: String) -> URL? { url(manifest.icons?[id]) }
  public func art(_ key: String) -> URL? { url(manifest.art?[key]) }

  /// Every problem with the pack, one plain sentence each. Empty means the pack is fine.
  public func validate(soundSlots: Set<String>, moduleIDs: Set<String>, iconIDs: Set<String> = []) -> [String] {
    var problems: [String] = []
    if manifest.version != 1 { problems.append("version must be 1 (found \(manifest.version))") }

    for (slot, path) in (manifest.sounds ?? [:]).sorted(by: { $0.key < $1.key }) {
      guard soundSlots.contains(slot) else {
        problems.append("Unknown sound slot \"\(slot)\" (known: \(soundSlots.sorted().joined(separator: ", ")))")
        continue
      }
      problems += check(path, at: "sounds.\(slot)", types: Self.audioTypes, kind: "an audio file")
    }

    for (id, m) in (manifest.modules ?? [:]).sorted(by: { $0.key < $1.key }) {
      guard moduleIDs.contains(id) else {
        problems.append("Unknown module \"\(id)\" (known: \(moduleIDs.sorted().joined(separator: ", ")))")
        continue
      }
      let at = "modules.\(id)"
      for key in (rawModuleKeys[id] ?? []).sorted() where !Self.moduleKeys.contains(key) {
        problems.append("\(at): unknown key \"\(key)\" (known: \(Self.moduleKeys.sorted().joined(separator: ", ")))")
      }
      if let e = m.emblem { problems += check(e, at: "\(at).emblem", types: Self.imageTypes, kind: "an image") }
      if let f = m.buttonFill { problems += check(f, at: "\(at).buttonFill", types: Self.imageTypes, kind: "an image") }
      for (name, seq) in [("intro", m.intro), ("scanLoop", m.scanLoop)] {
        guard let seq else { continue }
        let p = "\(at).\(name)"
        let fileProblems = check(seq.file, at: p, types: Self.sequenceTypes, kind: "an image sequence (HEIF, APNG or GIF)")
        problems += fileProblems
        if let fps = seq.fps, !(1...120).contains(fps) { problems.append("\(p): fps must be between 1 and 120 (found \(fps))") }
        if let rest = seq.restFrame {
          if rest < 0 { problems.append("\(p): restFrame cannot be negative") }
          if fileProblems.isEmpty, let u = url(seq.file) {
            let count = Self.frameCount(u)
            if rest >= count { problems.append("\(p): restFrame \(rest) is past the last frame (the file has \(count))") }
          }
        }
      }
    }
    for (id, path) in (manifest.icons ?? [:]).sorted(by: { $0.key < $1.key }) {
      guard iconIDs.contains(id) else {
        problems.append("Unknown icon \"\(id)\" (known: \(iconIDs.sorted().joined(separator: ", ")))")
        continue
      }
      problems += check(path, at: "icons.\(id)", types: Self.imageTypes, kind: "an image")
    }
    for (key, path) in (manifest.art ?? [:]).sorted(by: { $0.key < $1.key }) {
      problems += check(path, at: "art.\(key)", types: Self.imageTypes, kind: "an image")
    }
    return problems
  }

  /// Number of images in a file (1 for a still image, 0 if unreadable).
  public static func frameCount(_ url: URL) -> Int {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
    return CGImageSourceGetCount(src)
  }

  private func safe(_ relative: String) -> Bool {
    guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasPrefix("~") else { return false }
    let u = root.appending(path: relative).standardizedFileURL.path
    return u.hasPrefix(root.path + "/")
  }

  private func check(_ path: String, at: String, types: Set<String>, kind: String) -> [String] {
    guard safe(path) else { return ["\(at): \"\(path)\" points outside the pack folder"] }
    guard types.contains((path as NSString).pathExtension.lowercased()) else { return ["\(at): \"\(path)\" is not \(kind)"] }
    guard url(path) != nil else { return ["\(at): \"\(path)\" does not exist"] }
    return []
  }
}

extension AssetPack {
  /// Builds a manifest from file names, so nobody has to write one by hand. Anywhere in the pack:
  /// - `<soundSlot>.<ext>` fills that sound, e.g. `scanDone.wav`.
  /// - `<moduleID>.<emblem|buttonFill|intro|scanLoop>.<ext>` fills that module slot, e.g. `cleanup.intro.heif`.
  /// - `icon.<toolID>.<ext>` fills that tool's icon, e.g. `icon.systemJunk.png` or `icon.privacy.safari.png`.
  /// Sequences get 30 fps and no rest frame; edit the manifest afterwards to change either.
  /// Files that match no slot (or have the wrong type for it) come back in `unmatched`.
  public static func buildManifest(in root: URL, soundSlots: Set<String>, moduleIDs: Set<String>, iconIDs: Set<String> = [])
    -> (manifest: Manifest, unmatched: [String]) {
    let base = root.standardizedFileURL.path + "/"
    var sounds: [String: String] = [:]
    var icons: [String: String] = [:]
    var art: [String: String] = [:]
    var modules: [String: ModuleAssets] = [:]
    var unmatched: [String] = []
    let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                 options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? [])
      .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
      .map { String($0.standardizedFileURL.path.dropFirst(base.count)) }
      .filter { $0 != manifestName }
      .sorted()
    for rel in files {
      let name = (rel as NSString).lastPathComponent
      let ext = (name as NSString).pathExtension.lowercased()
      let parts = (name as NSString).deletingPathExtension.split(separator: ".").map(String.init)
      if parts.count >= 2, parts[0] == "art", imageTypes.contains(ext) {
        // `art.<key>.<ext>`, e.g. `art.group.User Caches.png` or `art.ui.smartTip.png`.
        art[parts.dropFirst().joined(separator: ".")] = rel
      } else if parts.count >= 2, parts[0] == "icon" {
        let id = parts.dropFirst().joined(separator: ".")
        if iconIDs.contains(id), imageTypes.contains(ext) { icons[id] = rel } else { unmatched.append(rel) }
      } else if parts.count == 1, soundSlots.contains(parts[0]), audioTypes.contains(ext) {
        sounds[parts[0]] = rel
      } else if parts.count == 2, moduleIDs.contains(parts[0]) {
        var m = modules[parts[0]] ?? ModuleAssets()
        switch parts[1] {
        case "emblem" where imageTypes.contains(ext): m.emblem = rel
        case "buttonFill" where imageTypes.contains(ext): m.buttonFill = rel
        case "intro" where sequenceTypes.contains(ext): m.intro = Sequence(file: rel, fps: 30, restFrame: nil)
        case "scanLoop" where sequenceTypes.contains(ext): m.scanLoop = Sequence(file: rel, fps: 30, restFrame: nil)
        default: unmatched.append(rel); continue
        }
        modules[parts[0]] = m
      } else {
        unmatched.append(rel)
      }
    }
    return (Manifest(version: 1, sounds: sounds.isEmpty ? nil : sounds, modules: modules.isEmpty ? nil : modules,
                     icons: icons.isEmpty ? nil : icons, art: art.isEmpty ? nil : art), unmatched)
  }

  /// Writes `manifest.json` into the pack folder, pretty-printed with sorted keys.
  public static func write(_ manifest: Manifest, to root: URL) throws {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try enc.encode(manifest).write(to: root.appending(path: manifestName))
  }
}
