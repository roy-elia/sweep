import Foundation

/// Xcode sources beyond DerivedData and device support: archives, module and documentation
/// caches, simulators and downloaded simulator runtimes. None of these is ticked except
/// simulators `simctl` reports as unavailable.
extension JunkScanner {
  /// Folders in the per-user cache folder that hold clang module caches. Listed under Xcode, not User Caches.
  static func isModuleCacheFolder(_ name: String) -> Bool {
    name == "org.llvm.clang" || name == "org.llvm.clang.\(NSUserName())"
  }

  func xcodeMoreSources(_ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    let dev = locations.lib("Developer"), xcode = dev.appending(path: "Xcode")
    var items = xcodeArchives(xcode.appending(path: "Archives"), isCancelled)
    if let darwin = locations.userCacheDir {
      for folder in FileSizer.children(of: darwin) where Self.isModuleCacheFolder(folder.lastPathComponent) {
        let cache = folder.appending(path: "ModuleCache")
        guard FileManager.default.fileExists(atPath: cache.path), !isCancelled() else { continue }
        items.append(ScanItem(url: cache, size: FileSizer.size(of: cache, isCancelled: isCancelled), category: "Xcode Junk", note: "Module Caches"))
      }
    }
    items += children(xcode.appending(path: "DocumentationCache"), category: "Xcode Junk", isCancelled).map { $0.with(note: "Documentation Cache") }
    let devices = dev.appending(path: "CoreSimulator/Devices")
    if FileManager.default.fileExists(atPath: devices.path), JunkTools.output("/usr/bin/xcrun", ["--find", "simctl"], timeout: 10) != nil {
      if let json = JunkTools.output("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"], timeout: 30) {
        items += Self.simulators(Data(json.utf8), devicesRoot: devices)
      }
      if let json = JunkTools.output("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"], timeout: 30) {
        items += Self.runtimes(Data(json.utf8))
      }
    }
    return items
  }

  /// `Archives/<date>/<name>.xcarchive` with a readable Info.plist, titled from it.
  func xcodeArchives(_ root: URL, _ isCancelled: @escaping () -> Bool) -> [ScanItem] {
    FileSizer.children(of: root).flatMap { day in
      FileSizer.children(of: day).compactMap { archive -> ScanItem? in
        guard !isCancelled(), archive.pathExtension == "xcarchive", let info = Self.plist(archive.appending(path: "Info.plist")) else { return nil }
        let props = info["ApplicationProperties"] as? [String: Any]
        var title = info["Name"] as? String ?? archive.deletingPathExtension().lastPathComponent
        if let v = props?["CFBundleShortVersionString"] as? String { title += " \(v)" }
        if let b = props?["CFBundleVersion"] as? String { title += " (\(b))" }
        let created = info["CreationDate"] as? Date
        if let created { title += ", " + created.formatted(date: .abbreviated, time: .shortened) }
        return ScanItem(url: archive, size: FileSizer.size(of: archive, isCancelled: isCancelled), category: "Xcode Junk",
                        modified: created, note: "Archive: \(title)")
      }
    }
  }

  /// "com.apple.CoreSimulator.SimRuntime.iOS-17-0" → "iOS 17.0".
  static func runtimeName(_ key: String) -> String {
    let tail = key.components(separatedBy: ".").last ?? key
    guard let dash = tail.firstIndex(of: "-") else { return tail }
    return String(tail[..<dash]) + " " + tail[tail.index(after: dash)...].replacingOccurrences(of: "-", with: ".")
  }

  /// Simulators from `simctl list devices -j`, sized by their data folder. Running ones are locked.
  static func simulators(_ json: Data, devicesRoot: URL) -> [ScanItem] {
    guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
          let byRuntime = root["devices"] as? [String: [[String: Any]]] else { return [] }
    return byRuntime.sorted { $0.key < $1.key }.flatMap { runtime, devices in
      devices.compactMap { d -> ScanItem? in
        guard let udid = d["udid"] as? String, !udid.isEmpty, !udid.contains("/") else { return nil }
        let folder = devicesRoot.appending(path: udid)
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let name = d["name"] as? String ?? udid
        let state = d["state"] as? String ?? ""
        let available = d["isAvailable"] as? Bool ?? true
        return ScanItem(url: folder, size: FileSizer.size(of: folder), category: "Xcode Junk",
                        note: "Simulator: \(name) (\(runtimeName(runtime)))",
                        locked: state == "Shutdown" || state.isEmpty ? nil : "This simulator is \(state.lowercased()).",
                        info: available ? nil : unavailableSimulatorInfo)
      }
    }
  }

  /// Downloaded runtimes `simctl runtime list -j` marks deletable.
  static func runtimes(_ json: Data) -> [ScanItem] {
    guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: [String: Any]] else { return [] }
    return root.values.compactMap { r -> ScanItem? in
      guard r["deletable"] as? Bool == true, let path = r["path"] as? String, path.hasPrefix("/") else { return nil }
      let url = URL(fileURLWithPath: path)
      let size = (r["sizeBytes"] as? NSNumber)?.int64Value ?? FileSizer.size(of: url)
      var title = (r["runtimeIdentifier"] as? String).map(runtimeName) ?? (r["identifier"] as? String) ?? "Runtime"
      if let b = r["build"] as? String { title += " (\(b))" }
      return ScanItem(url: url, size: size, category: "Xcode Junk", note: "Runtime: \(title)")
    }
    .sorted { $0.url.path < $1.url.path }
  }
}

/// Simulators and downloaded runtimes are removed through `simctl`, so CoreSimulator's
/// own records stay right; moving their folders to the Trash would leave Xcode listing devices that are gone.
public enum SimulatorRemoval {
  /// Runs a tool; true when it exited with 0.
  public typealias Run = @Sendable (_ args: [String]) -> Bool
  static let xcrun: Run = { JunkTools.output("/usr/bin/xcrun", $0, timeout: 120) != nil }

  static func isSimulator(_ i: ScanItem) -> Bool {
    i.category == "Xcode Junk" && i.note?.hasPrefix("Simulator: ") == true && i.url.isFileURL
      && i.url.deletingLastPathComponent().lastPathComponent == "Devices"
      && i.url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "CoreSimulator"
  }
  static func isRuntime(_ i: ScanItem) -> Bool {
    i.category == "Xcode Junk" && i.note?.hasPrefix("Runtime: ") == true && i.url.isFileURL
  }

  /// Removes the simulators and runtimes among `items` and returns the rest. An item `simctl` could not
  /// remove stays in the rest, so it goes to the Trash as before. `runtimeList` is `simctl runtime list -j`.
  static func remove(_ items: [ScanItem], run: Run = xcrun,
                     runtimeList: () -> Data? = { JunkTools.output("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"], timeout: 30).map { Data($0.utf8) } })
    -> (rest: [ScanItem], freed: Int64) {
    var rest: [ScanItem] = [], freed: Int64 = 0
    let runtimes = items.filter(isRuntime)
    let ids = runtimes.isEmpty ? [:] : runtimeIdentifiers(runtimeList())
    for i in items {
      var args: [String]?
      if isSimulator(i) { args = ["simctl", "delete", i.url.lastPathComponent] }
      else if isRuntime(i), let id = ids[i.url.standardizedFileURL.path] { args = ["simctl", "runtime", "delete", id] }
      if let args, run(args) { freed += i.size } else { rest.append(i) }
    }
    return (rest, freed)
  }

  /// Runtime path → identifier, from `simctl runtime list -j` (keyed by identifier).
  static func runtimeIdentifiers(_ json: Data?) -> [String: String] {
    guard let json, let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: [String: Any]] else { return [:] }
    var out: [String: String] = [:]
    for (key, r) in root {
      guard let path = r["path"] as? String, path.hasPrefix("/") else { continue }
      out[URL(fileURLWithPath: path).standardizedFileURL.path] = (r["identifier"] as? String) ?? key
    }
    return out
  }
}
