import AppKit
import Quartz

/// One Quick Look panel for the managers and Disk Map: shows one file or several (arrow keys page through
/// them). Only files with their contents on this Mac are passed in, so a preview never starts a download.
@MainActor
final class QuickLookPanel: NSObject, @preconcurrency QLPreviewPanelDataSource {
  static let shared = QuickLookPanel()
  private(set) var urls: [URL] = []

  /// Opens the panel on `urls`; a second call with the same files while it is open closes it, as the space bar
  /// does in Finder.
  func toggle(_ urls: [URL]) {
    let files = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    guard let panel = QLPreviewPanel.shared() else { return }
    if panel.isVisible, files == self.urls { panel.orderOut(nil); return }
    show(files)
  }

  func show(_ urls: [URL]) {
    guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
    self.urls = urls
    panel.dataSource = self
    panel.reloadData()
    panel.currentPreviewItemIndex = 0
    panel.makeKeyAndOrderFront(nil)
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
    urls.indices.contains(index) ? urls[index] as NSURL : nil
  }

  /// Finder's Get Info window for a file (asks for permission to control Finder the first time).
  static func getInfo(_ url: URL) {
    let path = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let script = "tell application \"Finder\"\nactivate\nopen information window of (POSIX file \"\(path)\" as alias)\nend tell"
    var error: NSDictionary?
    NSAppleScript(source: script)?.executeAndReturnError(&error)
  }
}
