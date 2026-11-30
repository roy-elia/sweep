import CoreGraphics
import Foundation
import ImageIO

/// How good a picture looks, for Similar Images: how sharp it is (the spread of a Laplacian over a grey
/// 512 px thumbnail; a blurred picture has little edge energy), how noisy it is (a fast estimate of the
/// noise's standard deviation from a second-difference mask, which cancels smooth shading and edges along
/// the axes), and its pixel count. The score ranks pictures within one set; the flags drive the "Visual
/// Flaws" badge.
public struct ImageQuality: Equatable, Sendable {
  /// Variance of the Laplacian on the 0–255 grey thumbnail.
  public let sharpness: Double
  /// Estimated noise standard deviation on the 0–255 scale.
  public let noise: Double
  public let width: Int
  public let height: Int

  public enum Flaw: String, CaseIterable, Sendable { case blur = "Blur", noise = "Noise" }

  /// Below this Laplacian variance a picture reads as blurred.
  public static let blurBelow = 40.0
  /// Above this noise level a picture reads as noisy.
  public static let noiseAbove = 6.0
  static let side = 512
  /// Sobel response (|gx| + |gy|) above which a pixel sits on an edge and is left out of the noise estimate.
  static let edgeAbove = 160.0

  public var flaws: [Flaw] {
    var f: [Flaw] = []
    if sharpness < Self.blurBelow { f.append(.blur) }
    if noise > Self.noiseAbove { f.append(.noise) }
    return f
  }

  /// 0–1, higher is better: sharpness counts most, then low noise, then size.
  public var score: Double {
    let sharp = min(1, log1p(sharpness) / log1p(2000))
    let clean = 1 - min(1, noise / 20)
    let pixels = min(1, Double(width * height) / 12_000_000)
    return 0.6 * sharp + 0.3 * clean + 0.1 * pixels
  }

  public static func of(_ url: URL) -> ImageQuality? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
    guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceCreateThumbnailWithTransform: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
    let w = (props?[kCGImagePropertyPixelWidth] as? Int) ?? thumb.width
    let h = (props?[kCGImagePropertyPixelHeight] as? Int) ?? thumb.height
    return of(thumb, width: w, height: h)
  }

  public static func of(_ image: CGImage, width: Int? = nil, height: Int? = nil) -> ImageQuality? {
    let w = image.width, h = image.height
    guard w >= 16, h >= 16 else { return nil }
    var px = [UInt8](repeating: 0, count: w * h)
    let ok = px.withUnsafeMutableBytes { buf -> Bool in
      guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard ok else { return nil }
    return of(grey: px.map(Double.init), width: w, height: h, pixels: (width ?? w, height ?? h))
  }

  /// Measures a grey picture given row by row (split out so tests can feed exact pixels).
  static func of(grey p: [Double], width w: Int, height h: Int, pixels: (Int, Int)) -> ImageQuality {
    var sum = 0.0, sumSq = 0.0, noiseSum = 0.0
    var n = 0, flat = 0
    for y in 1..<(h - 1) {
      for x in 1..<(w - 1) {
        let i = y * w + x
        let c = p[i], l = p[i - 1], r = p[i + 1], u = p[i - w], d = p[i + w]
        let lap = l + r + u + d - 4 * c
        sum += lap; sumSq += lap * lap
        n += 1
        // Noise is read on flat areas only: edges (a strong Sobel gradient) would read as noise.
        let gx = p[i - w + 1] + 2 * r + p[i + w + 1] - p[i - w - 1] - 2 * l - p[i + w - 1]
        let gy = p[i + w - 1] + 2 * d + p[i + w + 1] - p[i - w - 1] - 2 * u - p[i - w + 1]
        guard abs(gx) + abs(gy) < Self.edgeAbove else { continue }
        // Second differences in both directions: [1 -2 1; -2 4 -2; 1 -2 1].
        let m = p[i - w - 1] - 2 * u + p[i - w + 1] - 2 * l + 4 * c - 2 * r + p[i + w - 1] - 2 * d + p[i + w + 1]
        noiseSum += abs(m)
        flat += 1
      }
    }
    let mean = sum / Double(max(n, 1))
    let variance = sumSq / Double(max(n, 1)) - mean * mean
    let sigma = (Double.pi / 2).squareRoot() * noiseSum / (6 * Double(max(flat, 1)))
    return ImageQuality(sharpness: max(0, variance), noise: sigma, width: pixels.0, height: pixels.1)
  }
}

/// Image qualities measured once per file version, shared by the review list.
public final class ImageQualityCache: @unchecked Sendable {
  public static let shared = ImageQualityCache()
  private let lock = NSLock()
  private var store: [String: ImageQuality?] = [:]

  public init() {}

  private static func key(_ url: URL) -> String {
    let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
    return url.path + "#\(m)"
  }

  /// The quality when it has been measured already (never measures).
  public func cached(_ url: URL) -> ImageQuality? {
    lock.lock(); defer { lock.unlock() }
    return store[Self.key(url)] ?? nil
  }

  /// Measures (or recalls) a picture.
  public func quality(_ url: URL) -> ImageQuality? {
    let k = Self.key(url)
    lock.lock()
    if let hit = store[k] { lock.unlock(); return hit }
    lock.unlock()
    let q = ImageQuality.of(url)
    lock.lock(); store[k] = q; lock.unlock()
    return q
  }
}
