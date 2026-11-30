import Foundation
import SweepCore

/// Installs or updates Sweep's helper when an action first needs root, with the one administrator prompt.
/// After that, cleaning, maintenance and removals run through the helper without asking again.
enum HelperInstaller {
  enum Outcome: Equatable { case ready, cancelled, unavailable, failed(String) }

  private static let lock = NSLock()

  static var bundled: String? {
    let p = Bundle.main.bundleURL.appending(path: SweepHelper.bundledPath).path
    return FileManager.default.isExecutableFile(atPath: p) ? p : nil
  }

  static func ensure() -> Outcome {
    lock.lock(); defer { lock.unlock() }
    if SweepHelper.state(appBundle: Bundle.main.bundleURL) == .installed { return .ready }
    guard let bundled else { return .unavailable }
    // An installed helper that can update itself does so from this Sweep's signed copy: no password.
    if SweepHelper.state(appBundle: Bundle.main.bundleURL) == .outdated, SweepHelperClient.update(from: bundled) == nil {
      for _ in 0..<30 where SweepHelper.state(appBundle: Bundle.main.bundleURL) != .installed { usleep(100_000) }
      if SweepHelper.state(appBundle: Bundle.main.bundleURL) == .installed { return .ready }
    }
    if let e = MaintenanceRunner.admin(SweepHelper.installScript(bundled: bundled)) {
      return e.contains("-128") || e.contains("Cancelled") ? .cancelled : .failed(e)
    }
    // launchd starts the new copy on the first message; give it a moment to register.
    for _ in 0..<20 where SweepHelper.state(appBundle: Bundle.main.bundleURL) != .installed { usleep(100_000) }
    let now = SweepHelper.state(appBundle: Bundle.main.bundleURL)
    return now == .installed ? .ready : .failed("The helper was installed but reports \(now) (version \(SweepHelper.installedVersionText ?? "none")).")
  }
}
