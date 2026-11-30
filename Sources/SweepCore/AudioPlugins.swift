import Foundation

/// One audio plug-in bundle: Audio Unit, VST, VST3, CLAP, HAL driver, MAS, AAX (Avid) or RTAS (Digidesign).
public struct AudioPlugin: Identifiable, Hashable, Sendable {
  public let url: URL
  public let kind: String
  public let size: Int64
  public var id: URL { url }
  public init(url: URL, kind: String, size: Int64) { self.url = url; self.kind = kind; self.size = size }
}

/// The audio plug-ins in the user's and the system Library.
public enum AudioPlugins {
  /// Folders under Library/Audio/Plug-Ins, by the kind shown.
  static let audioFolders = ["Components", "VST", "VST3", "CLAP", "HAL", "MAS"]
  /// Pro Tools plug-ins, installed only system-wide.
  static let avidFolders = [("Application Support/Avid/Audio/Plug-Ins", "AAX"), ("Application Support/Digidesign/Plug-Ins", "RTAS")]

  /// `systemLibrary` is /Library on the Mac and nil (or a sandbox folder) in tests.
  public static func find(library: URL, systemLibrary: URL?) -> [AudioPlugin] {
    var places: [(URL, String)] = []
    for lib in [systemLibrary, library].compactMap({ $0 }) {
      places += audioFolders.map { (lib.appending(path: "Audio/Plug-Ins/\($0)"), $0) }
    }
    if let s = systemLibrary { places += avidFolders.map { (s.appending(path: $0.0), $0.1) } }
    var out: [AudioPlugin] = []
    for (folder, kind) in places {
      for u in FileSizer.children(of: folder) where !u.lastPathComponent.hasPrefix(".") {
        out.append(AudioPlugin(url: u, kind: kind, size: FileSizer.size(of: u)))
      }
    }
    return out.sorted { $0.url.lastPathComponent.localizedCaseInsensitiveCompare($1.url.lastPathComponent) == .orderedAscending }
  }
}
