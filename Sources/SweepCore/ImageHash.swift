import CoreGraphics
import Foundation
import ImageIO

/// 256-bit perceptual hash for Similar Images. The picture is cut down to a 256 px thumbnail, drawn
/// as a 64 x 64 grey square, and run through a 2-D cosine transform; the lowest 16 x 16 frequencies
/// each give one bit: set when the coefficient is clearly above the median of the 255 non-constant ones.
/// Two pictures count as similar when at most 17 of the 256 bits differ (an Aug 17 Live
/// Photo pair that is 17 bits apart and nothing nearer that 15 left out, 2026-11-13). Pictures smaller than
/// 128 px on the long side or 32 px on the short side are too small to judge and get no hash.
public enum ImageHash {
  public struct Print: Hashable, Sendable {
    public let words: [UInt64]  // 4 words, 256 bits
    public init(words: [UInt64]) { self.words = words }
  }

  /// Bits that may differ for two pictures to count as similar.
  public static let similarBits = 17
  /// Thumbnail edge the hash is taken from.
  public static let thumbnailSide = 256
  static let grid = 64, freqs = 16

  /// Hash of an image file, from its 256 px thumbnail. nil when it cannot be read or is too small.
  public static func of(_ url: URL) -> Print? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                    kCGImageSourceThumbnailMaxPixelSize: thumbnailSide] as CFDictionary) else { return nil }
    return of(thumb)
  }

  /// True when an image of this pixel size can be hashed.
  public static func isLargeEnough(width: Int, height: Int) -> Bool { max(width, height) >= 128 && min(width, height) >= 32 }

  /// Hash of an image that is already a thumbnail (a Photos preview, say).
  public static func of(_ image: CGImage) -> Print? {
    guard isLargeEnough(width: image.width, height: image.height) else { return nil }
    let n = grid
    var px = [UInt8](repeating: 0, count: n * n)
    let ok = px.withUnsafeMutableBytes { buf -> Bool in
      guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
      ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
      ctx.interpolationQuality = .high
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
      return true
    }
    guard ok else { return nil }
    return of(grey: px.map(Double.init))
  }

  /// Hash of a 64 x 64 grey picture, row by row. Split out so tests can feed exact pixels.
  static func of(grey px: [Double]) -> Print {
    let n = grid, k = freqs
    let cosines = (0..<k).map { u in (0..<n).map { x in cos(Double((2 * x + 1) * u) * .pi / Double(2 * n)) } }
    // Separable transform: rows first (64 x 16), then columns (16 x 16).
    var rows = [Double](repeating: 0, count: n * k)
    for y in 0..<n { for u in 0..<k {
      var sum = 0.0
      for x in 0..<n { sum += px[y * n + x] * cosines[u][x] }
      rows[y * k + u] = sum
    } }
    var coef = [Double](repeating: 0, count: k * k)
    for v in 0..<k { for u in 0..<k {
      var sum = 0.0
      for y in 0..<n { sum += rows[y * k + u] * cosines[v][y] }
      coef[v * k + u] = sum
    } }
    let ac = coef.dropFirst()
    let median = ac.sorted()[(k * k - 1) / 2]
    // Plain or simple pictures have many coefficients that are almost exactly the median; a bit is only
    // set when the coefficient clears it by a small margin, so resampling noise does not flip those bits.
    let cut = median + 0.05 * ac.reduce(0) { $0 + abs($1 - median) } / Double(ac.count)
    var words = [UInt64](repeating: 0, count: 4)
    for (i, c) in coef.enumerated() where c > cut { words[i / 64] |= 1 << UInt64(i % 64) }
    return Print(words: words)
  }

  /// How many of the 256 bits differ.
  public static func distance(_ a: Print, _ b: Print) -> Int {
    zip(a.words, b.words).reduce(0) { $0 + ($1.0 ^ $1.1).nonzeroBitCount }
  }

  public static func isSimilar(_ a: Print, _ b: Print) -> Bool { distance(a, b) <= similarBits }
}

/// Fingerprints from earlier scans, by file (path, size, modification time), so a repeat Similar Images scan only
/// decodes pictures that are new or changed. Kept in ~/Library/Caches/local.sweep/image-prints.plist; files that
/// were not seen in a scan drop out when it is saved. A failed decode is remembered too (empty words).
public final class ImageHashCache: @unchecked Sendable {
  struct Entry: Codable { var s: Int64; var m: Double; var w: [UInt64] }
  public static let version = 1
  struct Store: Codable { var v: Int; var entries: [String: Entry] }

  public let file: URL
  private var old: [String: Entry]
  private var fresh: [String: Entry] = [:]
  private let lock = NSLock()
  public private(set) var hits = 0
  public private(set) var misses = 0

  public static var standard: URL {
    FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/local.sweep/image-prints.plist")
  }

  public init(file: URL = ImageHashCache.standard) {
    self.file = file
    let store = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode(Store.self, from: $0) }
    old = store?.v == Self.version ? store?.entries ?? [:] : [:]
  }

  /// The picture's fingerprint, from the cache when the file is unchanged.
  public func print(_ url: URL, size: Int64? = nil) -> ImageHash.Print? {
    // One key whatever the spelling (/var and /private/var are the same folder).
    let path = url.resolvingSymlinksInPath().path
    var st = stat()
    guard stat(path, &st) == 0 else { return nil }
    let s = size ?? Int64(st.st_size), m = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    if let e = lock.withLock({ old[path] }), e.s == s, e.m == m {
      lock.withLock { fresh[path] = e; hits += 1 }
      return e.w.isEmpty ? nil : ImageHash.Print(words: e.w)
    }
    let p = ImageHash.of(url)
    lock.withLock { fresh[path] = Entry(s: s, m: m, w: p?.words ?? []); misses += 1 }
    return p
  }

  public func save() {
    let store = lock.withLock { Store(v: Self.version, entries: fresh) }
    let enc = PropertyListEncoder(); enc.outputFormat = .binary
    guard let data = try? enc.encode(store) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }
}
