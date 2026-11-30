import SwiftUI
import SweepCore

/// Settings > Ignore List > Uninstaller: Sweep's "Ignore system applications" checkbox. Turned off,
/// the Uninstaller also lists Apple's apps; their bundles stay, their files can be removed to reset them.
struct IgnoreSystemAppsRow: View {
  @AppStorage(AppInventory.systemAppsKey) private var shown = false

  var body: some View {
    Toggle(isOn: Binding(get: { !shown }, set: { shown = !$0 })) {
      Text("Ignore system applications").font(.system(size: 13))
    }
    .toggleStyle(.checkbox)
    .accessibilityIdentifier("settings.ignoreSystemApps")
    .padding(.horizontal, 14).padding(.bottom, 10)
  }
}
