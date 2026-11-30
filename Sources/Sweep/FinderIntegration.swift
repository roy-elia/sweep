import AppKit
import SweepCore

/// The Finder integration ("Remove with Sweep"), without a Finder Sync extension (that needs an
/// Xcode target): a Services menu item for selected applications, "Remove with Sweep", and the URL
/// `sweep://uninstall?path=/Applications/Foo.app`. Both open the Uninstaller on that app, ticked.
extension AppModel {
  /// Opens Applications with the Uninstaller showing `app` expanded and ticked.
  func openUninstaller(on app: AppRecord) {
    navigate(to: .applications); MainWindow.show(model: self)
    if uninstaller.apps.contains(where: { $0.url == app.url }) { uninstaller.focusApp = app.url } else { uninstaller.addTrashed(app) }
    let flow = flow(.applications)
    flow.managerShowsSections = true
    flow.managerTile = flow.tiles.first { $0.id == "uninstaller" }
  }

  /// Opens the Uninstaller on the first application bundle among `urls`; false when there is none.
  @discardableResult
  func openUninstaller(urls: [URL]) -> Bool {
    let apps = urls.filter { $0.pathExtension == "app" }
    guard let app = AppInventory.scan(folders: [], extra: apps, systemApps: true).first else { return false }
    // An app already listed keeps its record (sizes, store); otherwise the bundle's own is used.
    openUninstaller(on: uninstaller.apps.first { $0.url.standardizedFileURL == app.url.standardizedFileURL } ?? app)
    return true
  }

  /// `sweep://uninstall?path=<app path>`.
  static func uninstallPath(_ url: URL) -> URL? {
    guard url.scheme == "sweep", url.host() == "uninstall",
          let p = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value,
          p.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: p)
  }
}

/// The Services provider behind "Remove with Sweep" (NSServices in the bundle's Info.plist).
final class SweepServices: NSObject {
  @MainActor static let shared = SweepServices()

  @objc func uninstallWithSweep(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    MainActor.assumeIsolated {
      if !SweepApp.sharedModel.openUninstaller(urls: urls) { error.pointee = "Pick the app to uninstall." as NSString }
    }
  }
}
