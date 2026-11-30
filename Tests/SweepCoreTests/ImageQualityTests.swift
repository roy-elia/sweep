import Foundation
import Testing
@testable import SweepCore

private let side = 64

private func measure(_ f: (Int, Int) -> Double) -> ImageQuality {
  var p: [Double] = []
  for y in 0..<side { for x in 0..<side { p.append(f(x, y)) } }
  return ImageQuality.of(grey: p, width: side, height: side, pixels: (4000, 3000))
}

@Test func sharpEdgesScoreAboveASmoothBlur() {
  let sharp = measure { x, y in ((x / 8 + y / 8) % 2 == 0) ? 30 : 220 }
  let blurred = measure { x, _ in 60 + Double(x) }
  #expect(!sharp.flaws.contains(.blur))
  #expect(blurred.flaws.contains(.blur))
  #expect(sharp.score > blurred.score)
}

@Test func grainOnFlatAreasReadsAsNoise() {
  var rng = SystemRandomNumberGenerator()
  let noisy = measure { _, _ in 128 + Double(Int.random(in: -25...25, using: &rng)) }
  let clean = measure { _, _ in 128 }
  #expect(noisy.flaws.contains(.noise))
  #expect(clean.noise < 0.01)
  #expect(!clean.flaws.contains(.noise))
}

@Test func edgesAreNotCountedAsNoise() {
  // Large clean blocks: strong edges, no grain.
  let blocks = measure { x, _ in x < side / 2 ? 20 : 235 }
  #expect(!blocks.flaws.contains(.noise))
}
