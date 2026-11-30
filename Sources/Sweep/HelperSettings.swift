import SweepCore
import SwiftUI

/// Settings section that installs, updates or removes Sweep's read-only system helper.
struct HelperSettings: View {
  @State private var state = SweepHelper.state(appBundle: Bundle.main.bundleURL)
  @State private var busy = false
  @State private var message = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(statusText).font(SettingsMetrics.row).accessibilityIdentifier("settings.helper.status")
      SettingsCaption("Lets Sweep measure and clean system caches and logs, run maintenance tasks and stop system launch jobs without asking for your password each time. It only moves files to your Trash, never deletes them. Installing asks for your password once; Sweep also installs it the first time a task needs it.")
      HStack {
        if state != .notInstalled {
          Button("Remove") { run(remove: true) }.disabled(busy).accessibilityIdentifier("settings.helper.remove")
        }
        if state != .installed {
          Button(state == .outdated ? "Update Helper" : "Install Helper") { run(remove: false) }
            .disabled(busy || bundledHelper == nil).accessibilityIdentifier("settings.helper.install")
        }
        if !message.isEmpty { SettingsCaption(message) }
      }
    }
  }

  var bundledHelper: String? {
    let p = Bundle.main.bundleURL.appending(path: SweepHelper.bundledPath).path
    return FileManager.default.isExecutableFile(atPath: p) ? p : nil
  }

  var statusText: String {
    switch state {
    case .notInstalled: "Not installed"
    case .outdated: "Installed (older version)"
    case .installed: "Installed"
    }
  }

  func run(remove: Bool) {
    busy = true
    let trash = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash").path
    let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
    let script = remove ? SweepHelper.removeScript(trash: trash, stamp: stamp) : bundledHelper.map(SweepHelper.installScript) ?? ""
    Task.detached {
      let err = MaintenanceRunner.admin(script)
      await MainActor.run {
        busy = false
        state = SweepHelper.state(appBundle: Bundle.main.bundleURL)
        message = err.map { $0.contains("-128") ? "Cancelled." : $0 } ?? (remove ? "Removed; its files are in the Trash." : "Installed. Scan again to measure system caches.")
      }
    }
  }
}
