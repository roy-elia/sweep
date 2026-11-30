import ServiceManagement
import SweepCore
import SwiftUI

// Settings: a 720 pt toolbar window whose title names the tab and whose height follows the tab.
// A setting with no effect in Sweep is left out rather than shown.

enum SettingsTab: String, CaseIterable, Identifiable {
  case general, scanning, notifications, menu, protection, ignoreList
  var id: String { rawValue }
  var title: String {
    switch self {
    case .general: "General"
    case .scanning: "Scanning"
    case .notifications: "Notifications"
    case .menu: "Menu"
    case .protection: "Protection"
    case .ignoreList: "Ignore List"
    }
  }
  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .scanning: "desktopcomputer"
    case .notifications: "bell"
    case .menu: "uiwindow.split.2x1"
    case .protection: "hand.raised"
    case .ignoreList: "nosign"
    }
  }
  /// The tab Settings opens on next (the Protection start screen's "Configure Scan" sets it).
  static let selectionKey = "settingsTab"
}

enum SettingsMetrics {
  static let width: CGFloat = 720
  /// Left edge of the bold section names and of the controls beside them (General 38 / 194, Notifications 40 / 204).
  static let labelX: CGFloat = 38
  static let controlX: CGFloat = 194
  /// Checkbox rows sit 38 pt apart; sections 50 pt.
  static let rowGap: CGFloat = 20
  static let sectionGap: CGFloat = 32
  /// Menu and Protection: the 193 pt icon column and the 32 pt insets of the column beside it.
  static let sideColumn: CGFloat = 193
  static let sideInset: CGFloat = 32
  /// Scanning and Ignore List: the two bordered panes.
  static let listWidth: CGFloat = 219
  static let listRow: CGFloat = 44
  static let row = Font.system(size: 14)
  static let name = Font.system(size: 15, weight: .semibold)
  static let caption = Font.system(size: 12, weight: .medium)
}

struct SettingsView: View {
  @Bindable var model: AppModel
  @AppStorage(SettingsTab.selectionKey) private var tab = SettingsTab.general.rawValue

  var body: some View {
    TabView(selection: $tab) {
      ForEach(SettingsTab.allCases) { t in
        SettingsPane(tab: t, model: model)
          .tabItem { Label(t.title, systemImage: t.symbol) }
          .tag(t.rawValue)
      }
    }
    .onChange(of: model.settings) { _, _ in model.applySettings() }
  }
}

/// One tab's content at the window's width, also rendered on its own by `--snapshot`.
struct SettingsPane: View {
  let tab: SettingsTab
  @Bindable var model: AppModel

  var body: some View {
    Group {
      switch tab {
      case .general: GeneralPane(model: model)
      case .scanning: ScanningPane(model: model)
      case .notifications: NotificationsPane(model: model)
      case .menu: MenuPane(model: model)
      case .protection: ProtectionPane(model: model)
      case .ignoreList: IgnoreListPane(model: model)
      }
    }
    .toggleStyle(.checkbox)
    .frame(width: SettingsMetrics.width)
    .fixedSize(horizontal: false, vertical: true)
  }
}

// MARK: Building blocks

/// A bold name in the left column with its rows beside it (General, Notifications).
struct SettingsSection<Content: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(title).font(SettingsMetrics.name)
        .frame(width: SettingsMetrics.controlX - SettingsMetrics.labelX, alignment: .leading)
      VStack(alignment: .leading, spacing: SettingsMetrics.rowGap) { content() }
      Spacer(minLength: 0)
    }
  }
}

/// A titled block with a grey description (Menu, Protection).
struct SettingsBlock<Content: View>: View {
  let title: String
  var blurb: String?
  @ViewBuilder var content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 5) {
        Text(title).font(SettingsMetrics.name)
        if let blurb { SettingsCaption(blurb) }
      }
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct SettingsCaption: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(SettingsMetrics.caption).foregroundStyle(.secondary).lineSpacing(3)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// A checkbox row in 14 pt type.
struct SettingsCheck: View {
  let title: String
  @Binding var isOn: Bool
  init(_ title: String, isOn: Binding<Bool>) { self.title = title; _isOn = isOn }
  var body: some View {
    Toggle(isOn: $isOn) { Text(title).font(SettingsMetrics.row).padding(.leading, 5) }
  }
}

/// A blue text link ("Learn More...").
struct SettingsTextLink: View {
  let title: String
  let action: () -> Void
  var body: some View {
    Button(action: action) { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor) }
      .buttonStyle(.plain)
  }
}

/// The small "i" key after a row; its popover explains the row.
struct SettingsInfo: View {
  let text: String
  @State private var open = false
  var body: some View {
    Button { open.toggle() } label: {
      Text("i").font(.system(size: 11, weight: .bold, design: .serif)).frame(width: 16, height: 16)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.14)))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("More information")
    .popover(isPresented: $open, arrowEdge: .bottom) {
      Text(text).font(.system(size: 12)).frame(width: 260, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(12)
    }
  }
}

/// The two bordered panes of Scanning and Ignore List.
struct SettingsBox<Content: View>: View {
  @ViewBuilder var content: () -> Content
  var body: some View {
    content()
      .background(Color.black.opacity(0.12))
      .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
  }
}

/// One row of a pane's left list: icon and name, blue when it is the one shown.
struct SettingsListRow<Icon: View>: View {
  let title: String
  let selected: Bool
  let action: () -> Void
  @ViewBuilder var icon: () -> Icon
  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        icon().frame(width: 30, height: 30)
        Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 16)
      .frame(height: SettingsMetrics.listRow)
      .foregroundStyle(selected ? Color.white : Color.primary)
      .background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// A module's emblem at list size, from the pack; its symbol otherwise.
struct ModuleListIcon: View {
  let module: Module
  var size: CGFloat = 30
  var body: some View {
    if let img = Pack.image(Pack.assets(module)?.emblem) {
      Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: size, height: size)
        .accessibilityHidden(true)
    } else {
      Image(systemName: module.symbol).font(.system(size: size * 0.6)).frame(width: size, height: size).accessibilityHidden(true)
    }
  }
}

// MARK: General

struct GeneralPane: View {
  @Bindable var model: AppModel
  @AppStorage(Sounds.enabledKey) private var playSounds = true
  @AppStorage(SmartInsights.enabledKey) private var insights = true
  @AppStorage(ReducedMotion.key) private var motion = ReducedMotion.Mode.system.rawValue

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsMetrics.sectionGap) {
      SettingsSection(title: "General") {
        SettingsCheck("Play a sound when Sweep finishes a task", isOn: $playSounds).accessibilityIdentifier("settings.sounds")
        SettingsCheck("Turn on Item Notes", isOn: $insights).accessibilityIdentifier("settings.insights")
        HStack(spacing: 14) {
          Text("Reduce Motion:").font(SettingsMetrics.row)
          Picker("Reduce Motion", selection: $motion) {
            Text("System").tag(ReducedMotion.Mode.system.rawValue)
            Text("Enabled").tag(ReducedMotion.Mode.enabled.rawValue)
            Text("Disabled").tag(ReducedMotion.Mode.disabled.rawValue)
          }
          .labelsHidden().fixedSize().accessibilityIdentifier("settings.reduceMotion")
        }
      }
      SettingsSection(title: "System Helper") { HelperSettings() }
      SettingsSection(title: "Full Disk Access") {
        VStack(alignment: .leading, spacing: 8) {
          Text(model.fullDiskAccess ? "Sweep has Full Disk Access" : "Sweep no longer has Full Disk Access")
            .font(SettingsMetrics.row)
          if !model.fullDiskAccess {
            SettingsCaption("Without it Sweep cannot read other apps' data, Mail, Safari or the Trash, so scans find less.")
          }
          SettingsTextLink(title: model.fullDiskAccess ? "Open Privacy Settings..." : "Enable...") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
          }
        }
      }
    }
    .padding(.leading, SettingsMetrics.labelX).padding(.trailing, 40)
    .padding(.top, 43).padding(.bottom, 40)
    .onAppear { model.refreshFullDiskAccess() }
  }
}

// MARK: Scanning

struct ScanningPane: View {
  @Bindable var model: AppModel
  @State private var page = "quickCheck"
  @State private var expanded: Set<String> = []

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Choose what scans include:").font(.system(size: 14, weight: .semibold))
      HStack(alignment: .top, spacing: 13) {
        SettingsBox {
          VStack(alignment: .leading, spacing: 0) {
            SettingsListRow(title: "Quick Check", selected: page == "quickCheck", action: { page = "quickCheck" }) {
              ModuleListIcon(module: .quickCheck)
            }
            .padding(.top, 8)
            Text("Modules").font(.system(size: 14)).padding(.leading, 16).frame(height: 36)
            SettingsListRow(title: "Cleanup", selected: page == "cleanup", action: { page = "cleanup" }) {
              ModuleListIcon(module: .cleanup)
            }
            SettingsListRow(title: "Duplicates & Clutter", selected: page == "clutter", action: { page = "clutter" }) {
              ModuleListIcon(module: .clutter)
            }
            Spacer(minLength: 0)
          }
          .frame(width: SettingsMetrics.listWidth, height: 394)
        }
        SettingsBox {
          ScrollView {
            VStack(alignment: .leading, spacing: 0) { detail }
              .padding(.horizontal, 20).padding(.vertical, 18)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(height: 394)
        }
      }
    }
    .padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 25)
  }

  @ViewBuilder private var detail: some View {
    switch page {
    case "cleanup":
      Text("Cleanup checks these categories:").font(SettingsMetrics.row).padding(.bottom, 12)
      ForEach(model.flow(.cleanup).tiles) { t in
        scanRow(title: t.title, blurb: t.blurb, on: off($model.settings.scanOff, t.id), id: "settings.scan.\(t.id)") {
          TileIcon(tile: t, size: 29) { Image(systemName: t.symbol).font(.system(size: 16)) }
        }
      }
    case "clutter":
      Text("Options for Duplicates & Clutter:").font(SettingsMetrics.row).padding(.bottom, 18)
      VStack(alignment: .leading, spacing: SettingsMetrics.rowGap) {
        Stepper(value: $model.settings.largeFileMB, in: 10...10_000, step: 50) {
          Text("List files over \(model.settings.largeFileMB) MB").font(SettingsMetrics.row)
        }
        HStack(spacing: 10) {
          Text("Ignore duplicates under").font(SettingsMetrics.row)
          Picker("Ignore duplicates under", selection: $model.settings.duplicateMinKB) {
            Text("100 KB").tag(Int64(100)); Text("1 MB").tag(Int64(1000)); Text("10 MB").tag(Int64(10_000))
          }
          .labelsHidden().fixedSize()
        }
        VStack(alignment: .leading, spacing: 8) {
          Text("Scan folder: \(model.settings.scopePath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Home folder")")
            .font(SettingsMetrics.row).lineLimit(1).truncationMode(.middle)
          HStack {
            Button("Choose…") {
              let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
              if p.runModal() == .OK, let u = p.url { model.settings.scopePath = u.path }
            }
            if model.settings.scopePath != nil { Button("Use Home") { model.settings.scopePath = nil } }
          }
        }
      }
    default:
      Text("Quick Check scans these sections:").font(SettingsMetrics.row).padding(.bottom, 12)
      ForEach(model.flow(.quickCheck).tiles) { t in
        scanRow(title: t.title, blurb: t.blurb, on: off($model.settings.careOff, t.id), id: "settings.care.\(t.id)") {
          if let m = Module(rawValue: String(t.id.dropFirst("care.".count))) { ModuleListIcon(module: m, size: 29) }
          else { TileIcon(tile: t, size: 29) { Image(systemName: t.symbol).font(.system(size: 16)) } }
        }
      }
    }
  }

  /// Disclosure triangle, checkbox, icon and name; the triangle opens what the row covers.
  private func scanRow<Icon: View>(title: String, blurb: String, on: Binding<Bool>, id: String, @ViewBuilder icon: () -> Icon) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 14) {
        Button { if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) } } label: {
          Image(systemName: "arrowtriangle.right.fill").font(.system(size: 9)).foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded.contains(id) ? 90 : 0)).frame(width: 14, height: 20)
        }
        .buttonStyle(.plain).accessibilityLabel(expanded.contains(id) ? "Hide details" : "Show details")
        Toggle(title, isOn: on).labelsHidden().accessibilityLabel(title).accessibilityIdentifier(id)
        icon().frame(width: 29, height: 29)
        Text(title).font(.system(size: 14, weight: .medium))
      }
      .frame(height: SettingsMetrics.listRow)
      if expanded.contains(id) { SettingsCaption(blurb).padding(.leading, 91).padding(.bottom, 10) }
    }
  }

  /// A checkbox that is on while `id` is not in the off list.
  private func off(_ list: Binding<[String]>, _ id: String) -> Binding<Bool> {
    Binding(get: { !list.wrappedValue.contains(id) },
            set: { on in list.wrappedValue.removeAll { $0 == id }; if !on { list.wrappedValue.append(id) } })
  }
}

// MARK: Notifications

struct NotificationsPane: View {
  @Bindable var model: AppModel
  @State private var status = ""

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsMetrics.sectionGap) {
      SettingsSection(title: "General") {
        SettingsCheck("Send notifications", isOn: Binding(get: { model.settings.alerts.enabled }, set: { on in
          model.settings.alerts.enabled = on
          if on { Notifier.shared.requestPermission { _ in refresh() } }
        }))
        .accessibilityIdentifier("settings.notifications")
        HStack(spacing: 18) {
          SettingsCheck("Remind me to run Quick Check", isOn: kind(.scanOverdue))
          Picker("Quick Check reminder", selection: $model.settings.alerts.careEveryDays) {
            Text("Every 3 Days").tag(3); Text("Weekly").tag(7); Text("Fortnightly").tag(14); Text("Monthly").tag(30)
          }
          .labelsHidden().fixedSize().accessibilityIdentifier("settings.careEvery")
        }
        HStack(spacing: 18) {
          SettingsCheck("Alert me when the Trash exceeds", isOn: kind(.trash))
          Picker("Trash size", selection: $model.settings.alerts.trashGB) {
            ForEach(sizes([1, 2, 5, 10, 20], model.settings.alerts.trashGB), id: \.self) { Text("\($0) GB").tag($0) }
          }
          .labelsHidden().fixedSize()
        }
        SettingsCheck("Warn about the battery's condition", isOn: kind(.battery))
        SettingsCheck("Alert me when free memory runs low", isOn: kind(.memory))
        SettingsCheck("Notify when Quick Check finishes in the background", isOn: kind(.quickCheckDone))
        SettingsCheck("Notify when apps stop responding", isOn: kind(.hungApps))
        SettingsCheck("Alert me when a connected device's battery is low", isOn: kind(.deviceBattery))
        SettingsCheck("Alert me about newly attached drives", isOn: kind(.driveConnected))
        SettingsCheck("Warn when an external drive is almost full", isOn: kind(.driveFull))
        SettingsCheck("Offer to uninstall apps moved to the Trash", isOn: kind(.trashedApp))
        SettingsCheck("Remind to clean the screen every 2 weeks", isOn: $model.settings.alerts.screenReminder)
      }
      SettingsSection(title: "Disk Space") {
        HStack(spacing: 18) {
          SettingsCheck("Warn me when free space drops below", isOn: kind(.lowDisk))
          Picker("Free space", selection: $model.settings.alerts.lowDiskGB) {
            ForEach(sizes([5, 10, 20, 50, 100], model.settings.alerts.lowDiskGB), id: \.self) { Text("\($0) GB").tag($0) }
          }
          .labelsHidden().fixedSize()
        }
      }
      SettingsSection(title: "Applications") {
        SettingsCheck("Notify about application updates", isOn: kind(.updates))
      }
      SettingsSection(title: "Protection") {
        SettingsCheck("Notify when threats are found", isOn: kind(.threats))
        VStack(alignment: .leading, spacing: 8) {
          SettingsCheck("Notify about suspicious activity", isOn: kind(.behaviour))
          SettingsCaption("Sweep checks every 30 minutes while it runs and repeats an alert only after a quiet period.")
        }
        HStack(spacing: 12) {
          Button("Send Test Notification") { Notifier.shared.requestPermission { _ in Notifier.shared.sendSample(); refresh() } }
            .accessibilityIdentifier("settings.testNotification")
          SettingsCaption(status)
        }
      }
    }
    .disabled(false)
    .padding(.leading, SettingsMetrics.labelX + 2).padding(.trailing, 40)
    .padding(.top, 43).padding(.bottom, 40)
    .onAppear { refresh() }
  }

  /// The pop-up's sizes, with the saved one added when it is not a preset.
  private func sizes(_ presets: [Int], _ current: Int) -> [Int] { (presets.contains(current) ? presets : presets + [current]).sorted() }

  private func kind(_ k: SweepCore.Alert.Kind) -> Binding<Bool> {
    Binding(get: { !model.settings.alerts.off.contains(k) },
            set: { on in
              model.settings.alerts.off.removeAll { $0 == k }
              if on { Notifier.shared.clearIgnore(k) } else { model.settings.alerts.off.append(k) }
            })
  }

  private func refresh() {
    Notifier.shared.permissionStatus { s in
      switch s {
      case .authorized, .provisional: status = "Allowed in System Settings"
      case .denied: status = Bundle.main.bundleIdentifier == nil ? "" : "Turned off in System Settings → Notifications → Sweep"
      default: status = "macOS will ask the first time"
      }
    }
  }
}

// MARK: Menu

/// The icon column of Menu and Protection, with a hairline to its right.
struct SettingsSideColumn<Side: View, Content: View>: View {
  /// A fixed height makes the column beside the icon scroll (Protection, whose sources list is long).
  var height: CGFloat?
  @ViewBuilder var side: () -> Side
  @ViewBuilder var content: () -> Content
  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      VStack(spacing: 22) { side() }
        .frame(width: SettingsMetrics.sideColumn).padding(.top, 52)
      Rectangle().fill(Color.primary.opacity(0.16)).frame(width: 1)
      if let height {
        ScrollView { column }.frame(height: height)
      } else {
        column
      }
    }
  }

  private var column: some View {
    VStack(alignment: .leading, spacing: 26) { content() }
      .padding(.horizontal, SettingsMetrics.sideInset).padding(.top, 38).padding(.bottom, 34)
  }
}

struct MenuPane: View {
  @Bindable var model: AppModel
  @AppStorage(MenuSettings.enabledKey) private var menuEnabled = true
  @AppStorage(MenuSettings.recommendationsKey) private var recommendations = true
  @State private var openAtLogin = SMAppService.mainApp.status == .enabled
  @State private var problem = ""

  var body: some View {
    SettingsSideColumn {
      ModuleListIcon(module: .quickCheck, size: 96)
      Toggle(isOn: $menuEnabled) { Text("Enable Menu").font(.system(size: 13)) }
        .toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("settings.menuEnabled")
    } content: {
      SettingsBlock(title: "Sweep Menu",
                    blurb: "Shows key system readings in the menu bar and gives you quick access to maintenance. It also warns you about hardware and software problems.") {
        SettingsCheck("Start at Login", isOn: Binding(get: { openAtLogin }, set: { on in
          do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            problem = ""
          } catch { problem = "macOS did not allow this: \(error.localizedDescription)" }
          openAtLogin = SMAppService.mainApp.status == .enabled
        }))
        .accessibilityIdentifier("settings.openAtLogin")
        .disabled(Bundle.main.bundleIdentifier == nil)
        if !problem.isEmpty { SettingsCaption(problem) }
      }
      Divider()
      SettingsBlock(title: "Recommendations", blurb: "Lists quick actions for keeping your Mac in good shape.") {
        SettingsCheck("Enable recommendations", isOn: $recommendations).accessibilityIdentifier("settings.recommendations")
      }
      Divider()
      SettingsBlock(title: "External Drives",
                    blurb: "External drives are listed in the menu. Clear a drive's junk from there, or automatically on eject.") {
        VStack(alignment: .leading, spacing: 8) {
          SettingsCheck("Remove junk on eject", isOn: $model.settings.cleanOnEject)
            .accessibilityIdentifier("settings.cleanOnEject")
          SettingsCaption("Deletes the drive's Trash and \"._\" metadata files for good. Your own files are never touched.")
        }
      }
    }
  }
}

enum MenuSettings {
  static let enabledKey = "menuBarEnabled"
  static let recommendationsKey = "menuRecommendations"
}

// MARK: Protection

struct ProtectionPane: View {
  @Bindable var model: AppModel

  var body: some View {
    SettingsSideColumn(height: 690) {
      ModuleListIcon(module: .protection, size: 96)
    } content: {
      SettingsBlock(title: "Malware monitor",
                    blurb: "Watches for new threats and runs scans in the background, so protection continues between manual scans.") {
        HStack(spacing: 12) {
          SettingsCheck("Turn on Malware Monitor", isOn: $model.settings.malwareMonitor).accessibilityIdentifier("settings.malwareMonitor")
          SettingsInfo(text: "Sweep checks new apps, downloads and startup items as they appear and tells you about threats, so you can remove them at once. Nothing is removed until you review it.")
        }
        HStack(spacing: 12) {
          SettingsCheck("Look for malware in the background", isOn: $model.settings.backgroundScan).accessibilityIdentifier("settings.backgroundScan")
          if model.settings.backgroundScan {
            Picker("Background scan", selection: $model.settings.backgroundScanDays) {
              Text("Every 3 Days").tag(3); Text("Weekly").tag(7); Text("Fortnightly").tag(14); Text("Monthly").tag(30)
            }
            .labelsHidden().fixedSize()
          }
          SettingsInfo(text: "A Quick scan runs by itself on this schedule while Sweep or its menu bar item is running. It only notifies you.")
        }
      }
      Divider()
      SettingsBlock(title: "Scan options") {
        HStack(spacing: 12) {
          SettingsCheck("Include USB drives", isOn: Binding(get: { model.settings.malwareDepth == .deep || model.settings.scanExternalDrives },
                                                       set: { model.settings.scanExternalDrives = $0 }))
            .disabled(model.settings.malwareDepth == .deep).accessibilityIdentifier("settings.scanExternalDrives")
          SettingsInfo(text: "Connected external drives are walked in Quick and Balanced scans too. A Deep scan always includes them.")
        }
        HStack(spacing: 12) {
          SettingsCheck("Scan DMG files", isOn: $model.settings.scanDiskImages).accessibilityIdentifier("settings.scanDiskImages")
          SettingsInfo(text: "Disk images are attached read-only, without showing in the Finder, and the apps inside are checked.")
        }
        HStack(spacing: 12) {
          SettingsCheck("Scan archives", isOn: $model.settings.scanArchives).accessibilityIdentifier("settings.scanArchives")
          SettingsInfo(text: "Sweep opens zip archives and installer packages and checks what is inside. A Deep scan opens them in every folder under Home.")
        }
        HStack(spacing: 12) {
          SettingsCheck("Include mail attachments", isOn: $model.settings.scanMailAttachments).accessibilityIdentifier("settings.scanMailAttachments")
          SettingsInfo(text: "Attachments saved by Mail are checked. Requires Full Disk Access.")
        }
        HStack(spacing: 12) {
          SettingsCheck("Exclude iCloud files", isOn: $model.settings.excludeCloudFiles).accessibilityIdentifier("settings.excludeCloudFiles")
          SettingsInfo(text: "iCloud Drive and other cloud folders are left out. When they are included, only files already on this Mac are read; nothing is downloaded.")
        }
      }
      Divider()
      VStack(alignment: .leading, spacing: 18) {
        HStack(spacing: 14) {
          Text("Scan mode:").font(SettingsMetrics.row)
          Picker("Scan mode", selection: $model.settings.malwareDepth) {
            ForEach(MalwareScanDepth.allCases, id: \.self) { Text("\($0.title) Scan").tag($0) }
          }
          .labelsHidden().fixedSize().accessibilityIdentifier("settings.malwareDepth")
        }
        Grid(alignment: .topLeading, horizontalSpacing: 24, verticalSpacing: 12) {
          GridRow { fact("Speed:"); value(model.settings.malwareDepth.speed) }
          GridRow { fact("Depth:"); value(model.settings.malwareDepth.coverage) }
          GridRow { fact("Purpose:"); value(model.settings.malwareDepth.blurb) }
        }
      }
      Divider()
      MalwareSourceSettings()
    }
  }

  private func fact(_ t: String) -> some View { Text(t).font(.system(size: 12, weight: .bold)) }
  private func value(_ t: String) -> some View { SettingsCaption(t).frame(maxWidth: .infinity, alignment: .leading) }
}

extension MalwareScanDepth {
  /// Scan speed and scan depth settings.
  var speed: String {
    switch self {
    case .quick: "Fastest"
    case .balanced: "Moderate"
    case .deep: "Slowest"
    }
  }
  var coverage: String {
    switch self {
    case .quick: "Surface-level"
    case .balanced: "Intermediate"
    case .deep: "Comprehensive"
    }
  }
}

// MARK: Ignore List

struct IgnoreListPane: View {
  @Bindable var model: AppModel
  @State private var category = "System Junk"
  @State private var picked: Set<String> = []
  @State private var confirm: Reset?

  enum Reset: Identifiable { case selected, all; var id: Self { self } }

  /// The tools whose results can be ignored, in this order; anything else is listed under Other.
  static let order = ["System Junk", "Mail Attachments", "Threat Removal", "Uninstaller", "Updater", "Large Files",
                      "Downloads", "Similar", "Duplicates", "AI App Leftovers"]
  static let other = "Other"

  private var tools: [(title: String, tile: Tile?)] {
    let tiles = Module.allCases.compactMap { model.flows[$0] }.flatMap(\.tiles)
    // The Updater's tile is titled "Updates".
    return Self.order.compactMap { name in tiles.first { $0.title == name || (name == "Updater" && $0.id == "updates") }.map { (name, $0) } } + [(Self.other, nil)]
  }

  private func entries(_ name: String) -> [IgnoreList.Entry] {
    model.ignoreEntries.filter { e in name == Self.other ? !Self.order.contains(e.tool) || !tools.contains { $0.title == e.tool } : e.tool == name }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Items you chose to leave out of scan results:").font(.system(size: 14, weight: .semibold))
      HStack(alignment: .top, spacing: 13) {
        SettingsBox {
          VStack(spacing: 0) {
            ScrollView {
              VStack(spacing: 8) {
                ForEach(tools, id: \.title) { t in
                  SettingsListRow(title: t.title, selected: category == t.title, action: { category = t.title; picked = [] }) {
                    if let tile = t.tile { TileIcon(tile: tile, size: 30) { Image(systemName: tile.symbol).font(.system(size: 16)) } }
                    else { Image(systemName: "ellipsis.circle").font(.system(size: 18)) }
                  }
                }
              }
              .padding(.vertical, 8)
            }
            bar {
              Spacer()
              Menu {
                Button("Clear Selected Ignore List") { confirm = .selected }.disabled(entries(category).isEmpty)
                Button("Clear All Ignore Lists") { confirm = .all }.disabled(model.ignoreEntries.isEmpty)
              } label: { Image(systemName: "chevron.down") }
              .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Reset")
            }
          }
          .frame(width: SettingsMetrics.listWidth, height: 512)
        }
        SettingsBox {
          VStack(spacing: 0) {
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                let list = entries(category)
                if category == "Uninstaller" { IgnoreSystemAppsRow() }
                if list.isEmpty {
                  Text("Use the Ignore button in a scan's detailed\nresults to add items here.").font(.system(size: 13)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 190)
                }
                ForEach(list, id: \.key) { e in row(e) }
              }
              .padding(.vertical, 10)
            }
            bar {
              Spacer()
              ControlGroup {
                Button { add() } label: { Image(systemName: "plus") }.accessibilityLabel("Add").accessibilityIdentifier("settings.ignoreAdd")
                Button { model.unignore(picked); picked = [] } label: { Image(systemName: "minus") }
                  .disabled(picked.isEmpty).accessibilityLabel("Remove")
              }
              .fixedSize()
            }
          }
          .frame(height: 512)
        }
      }
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).font(.system(size: 14))
        Text("Changes apply from the next scan").font(.system(size: 13))
      }
    }
    .padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 24)
    .alert(confirm == .all ? "Clear every entry from the Ignore List?"
                           : "Clear the entries in the selected Ignore List category?",
           isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
      Button("Clear Ignore List", role: .destructive) {
        model.unignore(Set((confirm == .all ? model.ignoreEntries : entries(category)).map(\.key)))
        picked = []; confirm = nil
      }
      Button("Cancel", role: .cancel) { confirm = nil }
    } message: {
      Text(confirm == .all ? "Sweep will scan the items you had added to this list again."
                           : "Sweep will scan the items you had added again.")
    }
  }

  private func bar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    HStack(spacing: 0) { content() }
      .padding(.horizontal, 10).frame(height: 36)
      .background(Color.primary.opacity(0.10))
  }

  private func row(_ e: IgnoreList.Entry) -> some View {
    let isPath = e.key.hasPrefix("/")
    let team = e.key.hasPrefix(AppModel.teamKeyPrefix) ? String(e.key.dropFirst(AppModel.teamKeyPrefix.count)) : nil
    let update = e.key.hasPrefix(AppModel.updaterKeyPrefix) ? AppModel.updaterAppName(e.key) : nil
    return Button { if picked.contains(e.key) { picked.remove(e.key) } else { picked.insert(e.key) } } label: {
      HStack(spacing: 12) {
        if isPath { FileIcon(url: URL(fileURLWithPath: e.key), size: 30) } else { Image(systemName: "app.badge").font(.system(size: 20)).frame(width: 30, height: 30) }
        VStack(alignment: .leading, spacing: 2) {
          Text(isPath ? URL(fileURLWithPath: e.key).lastPathComponent : team.map { "Everything from developer \($0)" } ?? update ?? (URL(string: e.key)?.lastPathComponent ?? e.key))
            .font(.system(size: 14)).foregroundStyle(picked.contains(e.key) ? Color.white : Color.secondary).lineLimit(1)
          Text(isPath ? ((e.key as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath : "Ignored in \(e.tool)")
            .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 20).frame(height: SettingsMetrics.listRow)
      .foregroundStyle(picked.contains(e.key) ? Color.white : Color.primary)
      .background(picked.contains(e.key) ? Color(nsColor: .selectedContentBackgroundColor) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(picked.contains(e.key) ? .isSelected : [])
  }

  private func add() {
    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = true
    p.message = "Choose items for the Ignore List:"; p.prompt = "Add"
    if p.runModal() == .OK, let u = p.url { model.ignoreFolder(u, tool: category == Self.other ? "Settings" : category) }
  }
}

// MARK: Reduce Motion

/// Whether motion is reduced: the system's setting unless Settings → General says otherwise.
@propertyWrapper struct ReducedMotion: DynamicProperty {
  enum Mode: String { case system, enabled, disabled }
  static let key = "reduceMotionMode"
  @Environment(\.accessibilityReduceMotion) private var system
  @AppStorage(ReducedMotion.key) private var mode = Mode.system.rawValue
  var wrappedValue: Bool { mode == Mode.enabled.rawValue ? true : mode == Mode.disabled.rawValue ? false : system }
}
