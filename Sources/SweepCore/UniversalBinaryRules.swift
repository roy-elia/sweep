import Foundation
import Security

/// Which apps and which files inside them count towards Unused Architectures.
///
/// An app is skipped when it could not be thinned safely: the user cannot write to it (apps
/// installed by root, which includes App Store apps), it is locked, its signature carries the
/// "restrict" flag, its main program is not itself universal (then only helpers carry the other
/// processor's code), or it is Sweep itself. Inside an app, only extension-less executable files
/// count, and files the bundle's signature seals as plain resources (helper tools in
/// SharedSupport, for example) are left out, because rewriting them breaks the seal.
extension UniversalBinary {
  public struct ThinnableFile: Hashable, Sendable {
    public let url: URL
    public let extra: Int64
  }

  static func shouldScan(_ app: AppRecord, isRestricted: (URL) -> Bool) -> Bool {
    let path = app.url.path
    if let own = Bundle.main.bundleIdentifier, own == app.bundleID { return false }
    if app.bundleID.hasPrefix("local.sweep") || app.bundleID.hasPrefix("com.apple.") { return false }
    if !FileManager.default.isWritableFile(atPath: path) { return false }
    if let attrs = try? FileManager.default.attributesOfItem(atPath: path), (attrs[.immutable] as? Bool) == true { return false }
    guard let exe = Bundle(url: app.url)?.executableURL, extraBytes(exe) > 0 else { return false }
    if isRestricted(app.url) { return false }
    return true
  }

  /// True when the app's code signature has the restrict flag (set by apps that refuse to be modified).
  public static func hasRestrictedSignature(_ url: URL) -> Bool {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let dict = info as? [String: Any], let flags = dict[kSecCodeInfoFlags as String] as? UInt32 else { return false }
    return SecCodeSignatureFlags(rawValue: flags).contains(.restrict)
  }

  /// Executable files in a bundle that hold code for the other processor, with the bytes thinning would free.
  public static func thinnableFiles(in bundle: URL) -> [ThinnableFile] {
    let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isExecutableKey]
    guard let e = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return [] }
    var candidates: [URL] = []
    var sealed = Set<String>()
    for case let url as URL in e {
      let name = url.lastPathComponent
      let ext = url.pathExtension
      if ext == "lproj" { e.skipDescendants(); continue }
      guard ext.isEmpty else { continue }
      if name == "CodeResources" { sealed.formUnion(sealedResources(url)); continue }
      guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isDirectory != true, v.isSymbolicLink != true, v.isExecutable == true else { continue }
      candidates.append(url)
    }
    return candidates.compactMap { url in
      if sealed.contains(url.standardizedFileURL.path) { return nil }
      ScanProgress.shared.report(url)
      let extra = extraBytes(url)
      return extra > 0 ? ThinnableFile(url: url, extra: extra) : nil
    }
  }

  /// Absolute paths of the files a `_CodeSignature/CodeResources` seals by path. Nested bundles
  /// (frameworks, helper apps) are listed by folder, so their own executables do not match.
  static func sealedResources(_ codeResources: URL) -> Set<String> {
    guard codeResources.deletingLastPathComponent().lastPathComponent == "_CodeSignature",
          let data = try? Data(contentsOf: codeResources),
          let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return [] }
    let base = codeResources.deletingLastPathComponent().deletingLastPathComponent()
    var out = Set<String>()
    for key in ["files", "files2"] {
      for rel in ((plist[key] as? [String: Any]) ?? [:]).keys {
        out.insert(base.appending(path: rel).standardizedFileURL.path)
      }
    }
    return out
  }
}
