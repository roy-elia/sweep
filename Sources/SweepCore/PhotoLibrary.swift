import AppKit
import CryptoKit
import Foundation
import Photos

/// A picture in the Photos library, carried through the app as a `sweep-photo:` link:
/// `sweep-photo://library/<asset id>/<original file name>`, so the name shows like a file's.
public enum PhotoAsset {
  public static let scheme = "sweep-photo"

  public static func url(identifier: String, name: String) -> URL {
    let segment = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
    let id = identifier.addingPercentEncoding(withAllowedCharacters: segment) ?? identifier
    let file = name.addingPercentEncoding(withAllowedCharacters: segment) ?? "photo"
    return URL(string: "\(scheme)://library/\(id)/\(file)")!
  }

  /// The asset id of a `sweep-photo:` link, nil for anything else.
  public static func identifier(_ url: URL) -> String? {
    guard url.scheme == scheme else { return nil }
    let parts = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: true)
    return parts.first.flatMap { String($0).removingPercentEncoding }
  }

  /// A thumbnail for the review, nil when the picture cannot be had without the network.
  public static func thumbnail(_ url: URL, side: CGFloat) -> NSImage? {
    guard let id = identifier(url), PhotoLibraryScanner.status() == .allowed,
          let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
    return PhotoLibraryScanner.image(asset, side: side)
  }
}

/// Duplicates and similar pictures inside the Photos library, read through PhotoKit. Hidden pictures,
/// the extra shots of a burst and Recently Deleted are left out. Access is asked for only when a scan
/// that needs it runs.
public enum PhotoLibraryScanner {
  public enum Status: Sendable { case allowed, denied, unavailable }

  public static let deniedNote = "Sweep cannot see your Photos library, so it was not checked. Turn on access in System Settings > Privacy & Security > Photos."

  /// Current access, without asking.
  public static func status() -> Status {
    switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
    case .authorized, .limited: .allowed
    case .denied, .restricted: .denied
    default: .unavailable
    }
  }

  /// Asks for access the first time (only from an app that explains why it wants it) and waits.
  public static func requestAccess() -> Status {
    let now = status()
    guard now == .unavailable else { return now }
    // Without a usage description macOS would end the process instead of asking.
    guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil else { return .unavailable }
    let done = DispatchSemaphore(value: 0)
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in done.signal() }
    done.wait()
    return status()
  }

  /// Every picture that counts: no hidden ones, no burst extras, nothing in Recently Deleted.
  static func assets(limit: Int) -> [PHAsset] {
    let o = PHFetchOptions()
    o.includeHiddenAssets = false
    o.includeAllBurstAssets = false
    o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
    o.fetchLimit = limit
    let r = PHAsset.fetchAssets(with: .image, options: o)
    var out: [PHAsset] = []
    out.reserveCapacity(r.count)
    r.enumerateObjects { a, _, _ in out.append(a) }
    return out
  }

  /// True when the picture's original is stored on this Mac (not only in iCloud).
  /// The system library's original picture files by asset UUID, or empty when the folder can't be read.
  static func originals(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String: URL] {
    let root = home.appending(path: "Pictures/Photos Library.photoslibrary/originals")
    let images: Set<String> = ["heic", "heif", "jpg", "jpeg", "png", "tif", "tiff", "gif", "webp", "dng", "cr2", "nef", "arw"]
    var out: [String: URL] = [:]
    for dir in FileSizer.children(of: root) {
      for f in FileSizer.children(of: dir) where images.contains(f.pathExtension.lowercased()) {
        let id = f.deletingPathExtension().lastPathComponent.uppercased()
        // "UUID.heic" is the original; "UUID_3.mov" and similar are its companions.
        if !id.contains("_") { out[id] = f }
      }
    }
    return out
  }

  static func uuid(_ a: PHAsset) -> String {
    String(a.localIdentifier.split(separator: "/").first ?? "").uppercased()
  }

  static func isLocal(_ a: PHAsset) -> Bool {
    guard let r = resource(a), r.responds(to: NSSelectorFromString("locallyAvailable")) else { return true }
    return (r.value(forKey: "locallyAvailable") as? NSNumber)?.boolValue ?? true
  }

  static func resource(_ a: PHAsset) -> PHAssetResource? {
    let all = PHAssetResource.assetResources(for: a)
    return all.first { $0.type == .photo || $0.type == .fullSizePhoto } ?? all.first
  }

  static func item(_ a: PHAsset, size: Int64? = nil) -> ScanItem {
    let r = resource(a)
    var bytes = size ?? 0
    if bytes == 0, let r, r.responds(to: NSSelectorFromString("fileSize")) { bytes = (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0 }
    return ScanItem(url: PhotoAsset.url(identifier: a.localIdentifier, name: r?.originalFilename ?? "Photo"), size: bytes, category: "Photos",
                    modified: a.creationDate, accessed: nil, note: "Photos library")
  }

  static func imageData(_ a: PHAsset) -> Data? {
    let o = PHImageRequestOptions()
    o.isSynchronous = true
    o.isNetworkAccessAllowed = false
    o.version = .current
    o.deliveryMode = .highQualityFormat
    var data: Data?
    PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { d, _, _, _ in data = d }
    return data
  }

  static func image(_ a: PHAsset, side: CGFloat) -> NSImage? {
    let o = PHImageRequestOptions()
    o.isSynchronous = true
    o.isNetworkAccessAllowed = false
    o.deliveryMode = .highQualityFormat
    o.resizeMode = .fast
    var image: NSImage?
    PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: o) { i, _ in image = i }
    return image
  }

  /// Sets of byte-identical pictures: same pixel size first, then the same image data.
  public static func duplicates(limit: Int = 50_000, isCancelled: () -> Bool = { false }) -> (sets: [[ScanItem]], note: String?) {
    switch requestAccess() {
    case .denied: return ([], deniedNote)
    case .unavailable: return ([], nil)
    case .allowed: break
    }
    let bySize = Dictionary(grouping: assets(limit: limit)) { "\($0.pixelWidth)x\($0.pixelHeight)" }
    var sets: [[ScanItem]] = []
    for same in bySize.values where same.count > 1 {
      if isCancelled() { return ([], nil) }
      var byHash: [String: [(PHAsset, Int64)]] = [:]
      for a in same {
        guard let d = imageData(a) else { continue }
        byHash[SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined(), default: []].append((a, Int64(d.count)))
      }
      for g in byHash.values where g.count > 1 { sets.append(g.map { item($0.0, size: $0.1) }) }
    }
    return (sets.sorted { $0[0].size * Int64($0.count - 1) > $1[0].size * Int64($1.count - 1) }, nil)
  }

  /// Every library picture with its hash (same 256-bit hash as files, on 256 px Photos previews), to compare
  /// together with files.
  public static func similarCandidates(limit: Int = 20_000, isCancelled: () -> Bool = { false },
                                       cache: ImageHashCache? = nil) -> (candidates: [SimilarImageFinder.Candidate], note: String?) {
    switch requestAccess() {
    case .denied: return ([], deniedNote)
    case .unavailable: return ([], nil)
    case .allowed: break
    }
    var out: [SimilarImageFinder.Candidate] = []
    // The library's original files ("Photos Library.photoslibrary/originals/9/
    // 9C970C4D-….heic"), so pictures kept only in iCloud never count. Sweep does the same where it can read that
    // folder, and still acts on each picture through Photos.
    let files = originals()
    for a in assets(limit: limit) {
      if isCancelled() { return ([], nil) }
      guard ImageHash.isLargeEnough(width: a.pixelWidth, height: a.pixelHeight) else { continue }
      let h: ImageHash.Print?
      var original: URL?
      if !files.isEmpty {
        guard let file = files[uuid(a)] else { continue }
        h = cache?.print(file) ?? ImageHash.of(file); original = file
      } else {
        guard isLocal(a), let img = image(a, side: CGFloat(ImageHash.thumbnailSide)),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
        h = ImageHash.of(cg)
      }
      guard let h else { continue }
      let i = item(a)
      let info = "\(a.pixelWidth)x\(a.pixelHeight) sub\(a.mediaSubtypes.rawValue) burst\(a.burstIdentifier != nil ? 1 : 0) src\(a.sourceType.rawValue) fav\(a.isFavorite ? 1 : 0) \(a.creationDate.map { ISO8601DateFormatter().string(from: $0) } ?? "-")"
      var c = SimilarImageFinder.Candidate(url: i.url, size: i.size, hash: h, item: i, info: info)
      c.file = original
      out.append(c)
    }
    return (out, nil)
  }

  /// Sets of pictures that look alike, by the same 256-bit hash as files, on 256 px Photos previews.
  public static func similar(limit: Int = 20_000, isCancelled: () -> Bool = { false }) -> (sets: [[ScanItem]], note: String?) {
    switch requestAccess() {
    case .denied: return ([], deniedNote)
    case .unavailable: return ([], nil)
    case .allowed: break
    }
    var prints: [(PHAsset, ImageHash.Print)] = []
    for a in assets(limit: limit) {
      if isCancelled() { return ([], nil) }
      guard ImageHash.isLargeEnough(width: a.pixelWidth, height: a.pixelHeight),
            let img = image(a, side: CGFloat(ImageHash.thumbnailSide)), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let h = ImageHash.of(cg) else { continue }
      prints.append((a, h))
    }
    let sets = group(prints.map(\.1)).map { idx in idx.map { item(prints[$0].0) }.sorted { $0.size > $1.size } }
    return (sets.sorted { $0.reduce(0) { $0 + $1.size } > $1.reduce(0) { $0 + $1.size } }, nil)
  }

  /// Greedy sets: each picture joins the first earlier one it is similar to. Indexes of sets of 2 or more.
  static func group(_ prints: [ImageHash.Print]) -> [[Int]] {
    var used = Set<Int>()
    var out: [[Int]] = []
    for i in prints.indices where !used.contains(i) {
      var g = [i]
      for j in prints.indices where j > i && !used.contains(j) && ImageHash.isSimilar(prints[i], prints[j]) { g.append(j) }
      guard g.count > 1 else { continue }
      g.forEach { used.insert($0) }
      out.append(g)
    }
    return out
  }
}

/// Removes pictures from the Photos library. Photos asks the user to confirm and keeps them in
/// Recently Deleted, where they can be recovered.
public enum PhotoLibraryRemover {
  public static func remove(_ items: [ScanItem], into r: inout Trasher.Result) {
    let ids = items.compactMap { PhotoAsset.identifier($0.url) }
    guard !ids.isEmpty else { return }
    let found = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    do {
      try PHPhotoLibrary.shared().performChangesAndWait { PHAssetChangeRequest.deleteAssets(found) }
      for i in items where PhotoAsset.identifier(i.url) != nil {
        r.moved.append(Trasher.Moved(original: i.url, trashed: i.url))
        r.freed += i.size
      }
    } catch {
      for i in items { r.failed.append((i.url, error.localizedDescription)) }
    }
  }
}
