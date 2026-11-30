import AppKit

/// Sweep's own sound effects (synthesized by scripts/make_sounds.py). Off in tests, the harness and
/// unbundled builds; the user can turn them off in Settings.
@MainActor
enum Sounds {
  enum Effect: String, CaseIterable {
    /// Not played: there is no scan-start sound (its `Wipe.wav` belongs to the onboarding intro).
    /// Kept so an older pack that fills it still validates.
    case scanStart = "scan-start"
    case scanDone = "scan-done", cleanDone = "clean-done"
    /// A clean or run that ended with failures (a separate CleanFailed sound).
    case cleanFailed = "clean-failed"
    /// Soft taps when the main action button is pressed and released.
    case pressDown = "press-down", pressUp = "press-up"
    /// A malware alert (`MalwareNotification.m4a`).
    case malwareAlert = "malware-alert"

    /// Full volume for every effect, as `SoundPlayer` plays its files: the files carry the
    /// loudness (make_sounds.py renders them at fixed peaks, -13 dBFS for a press down,
    /// -23 for the release, about -9 for the scan and clean swells).
    var volume: Float { 1 }
  }

  static let enabledKey = "playSounds"
  static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

  private static var cache: [Effect: NSSound] = [:]

  /// The file for an effect: the asset pack's, if it supplies one, else Sweep's own.
  static func url(for e: Effect) -> URL? {
    Pack.current?.sound(e.slot) ?? Bundle.main.url(forResource: e.rawValue, withExtension: "wav", subdirectory: "Sounds")
  }

  static func resetCache() { cache.removeAll() }

  static func play(_ e: Effect) {
    guard isEnabled, Bundle.main.bundleIdentifier == "local.sweep" else { return }
    if cache[e] == nil, let url = url(for: e) {
      cache[e] = NSSound(contentsOf: url, byReference: true)
    }
    guard let s = cache[e] else { return }
    s.stop()
    s.volume = e.volume
    s.play()
  }
}
