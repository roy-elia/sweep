import Foundation
import Security

/// Translations inside apps for languages the user does not use
/// (2026-11-11): one row per language ("Spanish (Latin America)") holding each app's folder for it, signed
/// apps included (Claude.app's es_419.lproj, 8.2 KB) and empty folders listed at 0 KB, every one ticked; a
/// language with nothing in any app is left out. SIP-protected, Apple, read-only apps and nested sealed
/// bundles are skipped, and so is any `.lproj` folder that holds anything other than strings and nib files.
public struct LanguageFiles: Sendable {
  public let apps: [URL]
  /// Language codes to keep ("en", "fr"). English and Base are always kept.
  public let keep: Set<String>

  public init(apps: [URL], keep: Set<String>) {
    self.apps = apps
    self.keep = keep.union(["en", "base"])
  }

  /// The base language codes of the user's preferred languages, e.g. ["en", "fr"].
  public static var preferredCodes: Set<String> {
    Set(Locale.preferredLanguages.compactMap { languageCode($0) })
  }

  /// Top-level apps of each folder and of its direct subfolders.
  public static func apps(in folders: [URL]) -> [URL] {
    folders.flatMap { folder in
      FileSizer.children(of: folder).flatMap { url -> [URL] in
        if url.pathExtension == "app" { return [url] }
        guard JunkScanner.isFolder(url) else { return [] }
        return FileSizer.children(of: url).filter { $0.pathExtension == "app" }
      }
    }
  }

  /// "French.lproj", "fr.lproj", "fr_CA.lproj" → "fr". nil when the name is not a language.
  static func languageCode(_ name: String) -> String? {
    var stem = name.hasSuffix(".lproj") ? String(name.dropLast(6)) : name
    stem = ["ua": "uk", "jp": "ja"][stem.lowercased()] ?? stem
    let canon = Locale.canonicalLanguageIdentifier(from: stem)
    guard let code = Locale.Language(identifier: canon).languageCode?.identifier.lowercased(), !code.isEmpty else { return nil }
    if code == "base" { return code }
    return Locale.current.localizedString(forLanguageCode: code) == nil ? nil : code
  }

  public func scan(isCancelled: @escaping () -> Bool = { false }) -> [ScanItem] {
    let found = apps.flatMap { app -> [ScanItem] in
      guard !isCancelled(), Self.isEligible(app) else { return [] }
      let name = app.lastPathComponent
      return Self.lprojFolders(in: app).compactMap { lproj -> ScanItem? in
        guard let code = Self.languageCode(lproj.lastPathComponent), !keep.contains(code), Self.holdsOnlyStrings(lproj) else { return nil }
        // The note groups the review by language; the info names the app ("Claude.app").
        return ScanItem(url: lproj, size: FileSizer.size(of: lproj), category: "Language Files",
                        note: Self.languageName(lproj.lastPathComponent), info: name)
      }
    }
    var totals: [String: Int64] = [:]
    for i in found { totals[i.note ?? "", default: 0] += i.size }
    return found.filter { (totals[$0.note ?? ""] ?? 0) > 0 }
  }

  /// "es_419.lproj" → "Spanish (Latin America)", "pt_BR.lproj" → "Portuguese (Brazil)", "French.lproj" → "French".
  static func languageName(_ folder: String) -> String {
    let stem = folder.hasSuffix(".lproj") ? String(folder.dropLast(6)) : folder
    let canon = Locale.canonicalLanguageIdentifier(from: stem)
    return Locale(identifier: "en").localizedString(forIdentifier: canon) ?? stem
  }

  /// Every language folder is ticked it lists ("Select: All").
  static func ticks(_ items: [ScanItem]) -> Set<URL> { Set(items.map(\.url)) }

  // MARK: Rules

  static func isEligible(_ app: URL) -> Bool {
    let path = app.standardizedFileURL.path
    if path.hasPrefix("/System/") { return false }
    if AppInventory.appleAppNames.contains(app.deletingPathExtension().lastPathComponent) { return false }
    let info = app.appending(path: "Contents/Info.plist")
    guard let id = JunkScanner.plist(info)?["CFBundleIdentifier"] as? String, !id.hasPrefix("com.apple.") else { return false }
    if isRestricted(app) { return false }
    // The app and its Info.plist must be the user's to change; otherwise a removal would need a password.
    let fm = FileManager.default
    return fm.isWritableFile(atPath: info.path) && fm.isWritableFile(atPath: app.appending(path: "Contents").path)
      && !((try? fm.attributesOfItem(atPath: app.path)[.immutable] as? Bool) ?? false)
  }

  /// SIP-protected (the restricted flag).
  static func isRestricted(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0 && (st.st_flags & UInt32(SF_RESTRICTED)) != 0
  }

  /// True for a sealed bundle (_CodeSignature) or an executable with a real (non ad-hoc) signature.
  /// Linker ad-hoc signatures on Apple silicon seal no resources and do not count.
  public static func isSigned(_ app: URL) -> Bool {
    if FileManager.default.fileExists(atPath: app.appending(path: "Contents/_CodeSignature").path) { return true }
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let d = info as? [String: Any], d[kSecCodeInfoIdentifier as String] != nil else { return false }
    let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
    return flags & 0x2 == 0  // kSecCodeSignatureAdhoc
  }

  /// The app's own `Contents/Resources/*.lproj` folders. nothing from nested is listed
  /// bundles or frameworks, and passes over a folder that localizes the app's name (`InfoPlist.strings`:
  /// Google Chrome's 4 KB folders are not listed) (2026-11-11).
  static func lprojFolders(in app: URL) -> [URL] {
    FileSizer.children(of: app.appending(path: "Contents/Resources")).filter { url in
      let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      return url.pathExtension == "lproj" && v?.isDirectory == true && v?.isSymbolicLink != true
        && !FileManager.default.fileExists(atPath: url.appending(path: "InfoPlist.strings").path)
    }
  }

  /// Only .strings, .stringsdict and .nib (file or compiled folder), no links.
  static func holdsOnlyStrings(_ lproj: URL) -> Bool {
    let allowed: Set<String> = ["strings", "stringsdict", "nib"]
    for child in FileSizer.children(of: lproj) {
      let v = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      if v?.isSymbolicLink == true { return false }
      if child.lastPathComponent == ".DS_Store" { continue }
      if !allowed.contains(child.pathExtension.lowercased()) { return false }
      if v?.isDirectory == true, child.pathExtension.lowercased() != "nib" { return false }
    }
    return true
  }

  static func owningApp(_ url: URL) -> URL? {
    var u = url
    while u.pathComponents.count > 1 {
      if u.pathExtension == "app" { return u }
      u = u.deletingLastPathComponent()
    }
    return nil
  }
}
