import Foundation

/// Downloaded AI models, one row each: Ollama (from its manifests) and LM Studio (model folders).
public enum LocalModels {
  struct OllamaModel { let manifest: URL; let blobs: [String] }

  static func ollamaRoot(_ home: URL) -> URL { home.appending(path: ".ollama/models") }

  static func ollamaManifests(root: URL) -> [OllamaModel] {
    let dir = root.appending(path: "manifests")
    guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
    var out: [OllamaModel] = []
    for case let u as URL in e {
      guard (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
            let d = try? Data(contentsOf: u), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
      var digests: [String] = []
      if let c = (j["config"] as? [String: Any])?["digest"] as? String { digests.append(c) }
      digests += (j["layers"] as? [[String: Any]] ?? []).compactMap { $0["digest"] as? String }
      out.append(OllamaModel(manifest: u, blobs: digests.map { $0.replacingOccurrences(of: ":", with: "-") }))
    }
    return out
  }

  /// One item per Ollama manifest and per LM Studio model folder. An Ollama model's size counts
  /// only the blobs no other manifest uses. The rows are never preselected.
  public static func scan(home: URL) -> [ScanItem] {
    ollamaItems(home: home) + lmStudioItems(home: home)
  }

  static func ollamaItems(home: URL) -> [ScanItem] {
    let root = ollamaRoot(home)
    let models = ollamaManifests(root: root)
    var uses: [String: Int] = [:]
    for m in models { for b in Set(m.blobs) { uses[b, default: 0] += 1 } }
    return models.map { m in
      ScanProgress.shared.report(m.manifest)
      let own = Set(m.blobs).filter { uses[$0] == 1 }
      let bytes = own.reduce(Int64(0)) { $0 + FileSizer.size(of: root.appending(path: "blobs/\($1)")) }
      let dates = FileSizer.dates(m.manifest)
      return ScanItem(url: m.manifest, size: bytes + FileSizer.size(of: m.manifest), category: AIClutterScanner.modelKind, modified: dates.modified, accessed: dates.accessed, note: "Ollama")
    }
  }

  static func lmStudioItems(home: URL) -> [ScanItem] {
    var out: [ScanItem] = []
    for rel in [".lmstudio/models", ".cache/lm-studio/models"] {
      for publisher in FileSizer.children(of: home.appending(path: rel)) where !publisher.lastPathComponent.hasPrefix(".") {
        for model in FileSizer.children(of: publisher) where !model.lastPathComponent.hasPrefix(".") {
          ScanProgress.shared.report(model)
          let dates = FileSizer.dates(model)
          out.append(ScanItem(url: model, size: FileSizer.size(of: model), category: AIClutterScanner.modelKind, modified: dates.modified, accessed: dates.accessed, note: "LM Studio"))
        }
      }
    }
    return out
  }

  /// What a model row shows: `name:tag` for an Ollama manifest, `publisher/model` for LM Studio.
  public static func title(_ url: URL) -> String {
    let parts = url.standardizedFileURL.pathComponents
    if let i = parts.lastIndex(of: "manifests"), i >= 2, parts[i - 1] == "models", parts[i - 2] == ".ollama", parts.count - i - 1 >= 3 {
      var rest = Array(parts[(i + 1)...])
      let tag = rest.removeLast()
      if rest.count >= 2, rest[0] == "registry.ollama.ai" { rest.removeFirst(); if rest.count >= 2, rest[0] == "library" { rest.removeFirst() } }
      return rest.joined(separator: "/") + ":" + tag
    }
    if parts.contains("models"), parts.contains(where: { $0 == ".lmstudio" || $0 == "lm-studio" }), parts.count >= 2 {
      return parts.suffix(2).joined(separator: "/")
    }
    return url.lastPathComponent
  }

  /// The files to move to the Trash for a set of chosen items: an Ollama manifest brings along the
  /// blobs that no manifest outside the chosen set still uses.
  public static func removalURLs(_ chosen: [URL]) -> [URL] {
    var out: [URL] = []
    var done = Set<String>()
    var byRoot: [URL: [URL]] = [:]
    for u in chosen {
      let parts = u.standardizedFileURL.pathComponents
      if let i = parts.lastIndex(of: "manifests"), i >= 2, parts[i - 1] == "models", parts[i - 2] == ".ollama" {
        byRoot[URL(fileURLWithPath: NSString.path(withComponents: Array(parts[..<i])), isDirectory: true), default: []].append(u)
      } else { out.append(u) }
    }
    for (root, manifests) in byRoot {
      let all = ollamaManifests(root: root)
      let chosenPaths = Set(manifests.map { $0.standardizedFileURL.path })
      let kept = Set(all.filter { !chosenPaths.contains($0.manifest.standardizedFileURL.path) }.flatMap(\.blobs))
      out += manifests
      for m in all where chosenPaths.contains(m.manifest.standardizedFileURL.path) {
        for b in m.blobs where !kept.contains(b) && done.insert(root.path + "/" + b).inserted {
          let blob = root.appending(path: "blobs/\(b)")
          if FileManager.default.fileExists(atPath: blob.path) { out.append(blob) }
        }
      }
    }
    return out
  }
}
