import AppKit
import CoreWLAN
import SweepCore
import SwiftUI

// The menu-bar dropdown, laid out as the Mac health menu: a 428 × 697 pt panel on the Quick Check background, the health line, a protection card, a
// two-column grid of live readings, today's recommendation and a footer.

enum PanelMetrics {
  static let width: CGFloat = 428
  static let inset: CGFloat = 9.5
  static let gap: CGFloat = 11
  static let column: CGFloat = (width - inset * 2 - gap) / 2   // 199 pt
  static let radius: CGFloat = 12
  static let textInset: CGFloat = 12
  static let titleX: CGFloat = 42
}

enum PanelColor {
  static let good = Color(hex: 0x5EDCC4)
  static let fair = Color(hex: 0xFCC64A)
  static let critical = Color(hex: 0xF07070)
  static let action = Color(hex: 0x5EDCC4)
  static let secondary = Color(hex: 0xD0D3D6)
  static let subtitle = Color(hex: 0xB5B9BE)
  static let heading = Color(hex: 0xC4C7CB)
  static let body = Color(hex: 0xD0D3D6)
  static let shield = Color(hex: 0x18C202)
}

/// Live readings refreshed every two seconds while the panel is open.
@MainActor @Observable
final class PanelReadings {
  var pressure: Int?
  var cpu: Int?
  var temperature: Double?
  /// Filled only while a detail page is open (they cost a `ps` and a few system calls each).
  var detailed = false
  var memory = LiveStats.Memory()
  var split: (user: Int, system: Int)?
  var topCPU: [LiveStats.Process] = []
  var topMemory: [LiveStats.Process] = []
  /// Apps drawing the most power, from two energy readings a refresh apart.
  var topEnergy: [LiveStats.Process] = []
  @ObservationIgnored private var lastEnergy: (readings: [Int32: UInt64], at: Date)?
  /// Rows already asked to quit: their key becomes Force Quit.
  var quitAsked: Set<String> = []
  var batteryDetail: LiveStats.BatteryDetail?
  var network = LiveStats.Network()
  var uptime: TimeInterval?
  @ObservationIgnored private var lastSplit: (user: UInt64, system: UInt64, total: UInt64)?
  var up: Double?
  var down: Double?
  var power: LiveStats.Power?
  var devices: [LiveStats.Device] = []
  var lastFile: String?
  var speed: String?
  var testingSpeed = false
  let model = LiveStats.modelName()
  @ObservationIgnored private let sampler = LiveSampler()
  @ObservationIgnored private var timer: Timer?

  func start() {
    network = LiveStats.network()
    refresh()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
  }

  func stop() { timer?.invalidate(); timer = nil; LastScanned.shared.persist() }

  func refresh() {
    pressure = LiveStats.memoryPressure()
    if let c = sampler.cpuLoad() { cpu = c }
    temperature = LiveStats.cpuTemperature()
    if detailed {
      memory = LiveStats.memory()
      if let now = LiveStats.cpuTicksSplit() {
        if let last = lastSplit { split = LiveStats.cpuSplit(from: last, to: now) }
        lastSplit = now
      }
      let ps = LiveStats.psOutput()
      topCPU = LiveStats.parseTop(ps, byMemory: false, limit: 5, withPID: true)
      topMemory = LiveStats.parseTop(ps, byMemory: true, limit: 5, withPID: true)
      let names = LiveStats.names(ps), energyNow = LiveStats.energyByPID(Array(names.keys)), at = Date()
      if let last = lastEnergy {
        topEnergy = LiveStats.energyRank(before: last.readings, after: energyNow, seconds: at.timeIntervalSince(last.at), names: names, limit: 5)
      }
      lastEnergy = (energyNow, at)
      batteryDetail = LiveStats.batteryDetail()
      network = LiveStats.network()
      readWiFi()
      uptime = LiveStats.uptime()
    }
    if let n = sampler.network() { up = n.up; down = n.down }
    power = LiveStats.power()
    devices = LiveStats.devices()
    lastFile = LastScanned.shared.value
  }

  /// The Storage page's split by category, measured once per opening.
  var storageParts: [StorageBreakdown.Part]?
  @ObservationIgnored private var measuringStorage = false

  func measureStorage(home: URL, applications: [URL], used: Int64) {
    guard storageParts == nil, !measuringStorage else { return }
    measuringStorage = true
    Task.detached(priority: .utility) {
      let parts = StorageBreakdown.measure(home: home, applications: applications, used: used)
      await MainActor.run { self.storageParts = parts; self.measuringStorage = false }
    }
  }

  /// The Wi-Fi network's name (macOS gives it only to apps allowed Location) and its security rating.
  var wifiName: String?
  var wifiSecurity: WiFiSecurity?

  func readWiFi() {
    guard network.kind == "Wi-Fi", let i = CWWiFiClient.shared().interface() else { wifiName = nil; wifiSecurity = nil; return }
    wifiName = i.ssid()
    wifiSecurity = WiFiSecurity(coreWLAN: i.security().rawValue)
  }

  /// Bytes received and sent on the active interface since the Mac started.
  var totals: (received: UInt64, sent: UInt64) {
    network.interface.isEmpty ? (0, 0) : LiveStats.networkBytes(interface: network.interface)
  }

  /// Junk found on each external drive (its Trash and system leftovers), measured off the main thread.
  var driveJunk: [URL: Int64] = [:]

  func measureJunk(_ drives: [Drive]) {
    for d in drives {
      Task.detached(priority: .utility) {
        let bytes = DriveJunk.scan(d.url).reduce(Int64(0)) { $0 + $1.size }
        await MainActor.run { self.driveJunk[d.url] = bytes }
      }
    }
  }

  /// The app pids behind a Top Consumers row that may be quit (nil hides the row's key).
  static func quitTargets(_ p: LiveStats.Process) -> [Int32]? {
    let apps = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
    let t = LiveStats.quittable(pids: p.pids, apps: apps)
    return t.isEmpty ? nil : t
  }

  /// First press asks the app to quit; a second press on the same row force quits it.
  func quit(_ p: LiveStats.Process) {
    guard let pids = Self.quitTargets(p) else { return }
    let force = quitAsked.contains(p.name)
    for pid in pids {
      guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
      if force { app.forceTerminate() } else { app.terminate() }
    }
    quitAsked.insert(p.name)
  }

  /// Runs macOS's own `networkQuality` and shows its download and upload speeds in place of "Test Speed".
  func testSpeed() {
    guard !testingSpeed else { return }
    testingSpeed = true; speed = nil
    Task.detached {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
      p.arguments = ["-c", "-s"]
      let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
      var text: String?
      if (try? p.run()) != nil {
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
          let dl = (j["dl_throughput"] as? Double ?? 0) / 1_000_000, ul = (j["ul_throughput"] as? Double ?? 0) / 1_000_000
          text = String(format: "↓ %.0f  ↑ %.0f Mbps", dl, ul)
        }
      }
      let result = text ?? "Test failed"
      await MainActor.run { self.speed = result; self.testingSpeed = false }
    }
  }

  static func rate(_ bytes: Double?) -> String {
    guard let b = bytes else { return "– KB/sec" }
    if b >= 1_000_000 { return String(format: "%.1f MB/sec", b / 1_000_000) }
    return "\(Int((b / 1000).rounded())) KB/sec"
  }
}

/// Opens the menu-bar panel on one of its pages (an alert's "Show All Devices").
@MainActor enum PanelRouter {
  static var pending: PanelDetail?

  static func open(_ d: PanelDetail) {
    pending = d
    // The panel is a MenuBarExtra window: clicking its status item opens it, and it then shows `pending`.
    for w in NSApp.windows where String(describing: type(of: w)).contains("StatusBar") {
      if let b = button(in: w.contentView) { b.performClick(nil); return }
    }
  }

  /// Sweep's menu-bar icon, when it is in the menu bar.
  static func statusButton() -> NSStatusBarButton? {
    for w in NSApp.windows where String(describing: type(of: w)).contains("StatusBar") {
      if let b = button(in: w.contentView) { return b }
    }
    return nil
  }

  private static func button(in v: NSView?) -> NSStatusBarButton? {
    guard let v else { return nil }
    if let b = v as? NSStatusBarButton { return b }
    for s in v.subviews { if let b = button(in: s) { return b } }
    return nil
  }
}

/// The five Mac health levels.
enum PanelGrade: Int, Comparable {
  case excellent, good, fair, requiresAttention, critical
  static func < (a: PanelGrade, b: PanelGrade) -> Bool { a.rawValue < b.rawValue }
  var title: String {
    switch self { case .excellent: "Excellent"; case .good: "Good"; case .fair: "Fair"; case .requiresAttention: "Requires Attention"; case .critical: "Critical" }
  }
  var color: Color {
    switch self {
    case .excellent: Color(hex: 0x5CCB82)
    case .good: Color(hex: 0x5EDCC4)
    case .fair: Color(hex: 0xFCC64A)
    case .requiresAttention: Color(hex: 0xFF9F5A)
    case .critical: Color(hex: 0xF07070)
    }
  }

  /// Health weighs disk space, threats, battery condition, load and the last Quick Check. Each problem
  /// counts as one step down from Excellent (a low disk alone gives Good, e.g. with 13.57 GB free);
  /// found threats are Critical.
  static func of(threats: Int, monitorOn: Bool, diskFreeFraction: Double, pressure: Int?, temperature: Double?,
                 batteryHealth: Int?, quickCheckAge: TimeInterval?) -> PanelGrade {
    if threats > 0 { return .critical }
    var steps = 0
    if diskFreeFraction < 0.10 { steps += 1 }
    if diskFreeFraction < 0.03 { steps += 1 }
    if (pressure ?? 0) >= 80 { steps += 1 }
    if (temperature ?? 0) >= 95 { steps += 1 }
    // A battery that has lost some capacity "in good condition"; only a badly worn one
    // ("Battery health is poor") counts against the Mac.
    if let b = batteryHealth, b < 60 { steps += 2 }
    if !monitorOn { steps += 1 }
    if quickCheckAge.map({ $0 > 30 * 86_400 }) ?? false { steps += 1 }
    return PanelGrade(rawValue: min(steps, PanelGrade.critical.rawValue)) ?? .critical
  }
}

/// One of the menu recommendations.
struct PanelRecommendation {
  let icon: String
  let title: String
  let subtitle: String
  let action: String
  let run: @MainActor () -> Void
}

/// A menu-bar panel icon: an SF Symbol sized to the given box.
struct Art: View {
  let symbol: String
  let size: CGSize
  var body: some View {
    Image(systemName: symbol).font(.system(size: size.height * 0.8)).frame(width: size.width, height: size.height)
  }
}

struct MenuBarPanel: View {
  @Bindable var model: AppModel
  @State private var live = PanelReadings()
  @AppStorage(MenuSettings.recommendationsKey) private var recommendationsOn = true
  @State private var phones = MobileDevices.shared
  @Environment(\.dismiss) private var dismiss

  @State private var detail: PanelDetail?
  /// Opens on a detail page (snapshots).
  var startDetail: PanelDetail? = nil

  var body: some View {
    Group {
      if let detail {
        PanelDetailView(detail: detail, model: model, live: live, back: { show(nil) }, open: { open($0) }, devices: deviceRows)
      } else {
        main
      }
    }
    .frame(width: PanelMetrics.width)
    .background { PanelBackground() }
    .environment(\.colorScheme, .dark)
    .onAppear {
      model.refreshActivity(); live.start(); phones.start(); phones.refresh(); HealthState.shared.refresh(home: model.locations.home)
      if let startDetail { show(startDetail) }
      if let p = PanelRouter.pending { PanelRouter.pending = nil; show(p) }
    }
    .onDisappear { live.stop(); detail = nil; live.detailed = false }
  }

  private func show(_ d: PanelDetail?) {
    live.detailed = d != nil
    if d != nil { live.refresh() }
    withAnimation(.easeInOut(duration: 0.2)) { detail = d }
  }

  private var main: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      VStack(spacing: PanelMetrics.gap) {
        protection
        HStack(alignment: .top, spacing: PanelMetrics.gap) {
          VStack(spacing: PanelMetrics.gap) { disk; battery; wifi }
          VStack(spacing: PanelMetrics.gap) { memory; cpu; devices }
        }
      }
      .padding(.horizontal, PanelMetrics.inset)
      if recommendationsOn { recommendationSection }
      footer
    }
  }

  // MARK: Header

  /// The shared Mac health score (`HealthScore`), the same one Activity shows.
  private var grade: PanelGrade { PanelGrade(rawValue: model.health.level.rawValue) ?? .good }

  private var family: String {
    let m = live.model
    if m.contains("MacBook") { return "MacBook" }
    if m.contains("iMac") { return "iMac" }
    if m.contains("mini") { return "MacMini" }
    if m.contains("Studio") { return "MacStudio" }
    if m.contains("Mac Pro") { return "MacPro" }
    return "Generic"
  }

  private var header: some View {
    let g = grade
    return HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Health: \(Text(g.title).foregroundStyle(g.color))")
          .font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
        Text(live.model).font(.system(size: 11)).foregroundStyle(PanelColor.subtitle)
      }
      Spacer()
      Art(symbol: family.contains("Book") ? "laptopcomputer" : "desktopcomputer", size: CGSize(width: 54, height: 54)).foregroundStyle(g.color)
        .padding(.top, -10).padding(.trailing, -3)
    }
    .padding(.leading, 21.5).padding(.trailing, 23).padding(.top, 21).frame(height: 79, alignment: .top)
  }

  // MARK: Protection

  private var protection: some View {
    let on = model.settings.malwareMonitor
    let flagged = MalwareWatch.shared.flagged.count
    return PanelCard(height: 91, label: "Protection", action: { show(.protection) }) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 0) {
          Art(symbol: flagged > 0 ? "exclamationmark.shield.fill" : on ? "checkmark.shield.fill" : "shield.slash.fill",
              size: CGSize(width: 22, height: 22))
            .frame(width: 30, alignment: .leading)
          Text("Protection").font(.system(size: 13, weight: .semibold))
          Spacer()
          if flagged > 0 {
            Text(flagged == 1 ? "Threat Detected" : "Threats Detected").font(.system(size: 11, weight: .medium)).foregroundStyle(PanelColor.critical)
          } else if on {
            Label("Protected", systemImage: "checkmark").labelStyle(.titleAndIcon).font(.system(size: 11, weight: .medium))
          } else {
            Text("Needs attention").font(.system(size: 11, weight: .medium)).foregroundStyle(PanelColor.fair)
          }
        }
        .frame(height: 43)
        Text(on ? "Malware monitor is on" : "Malware monitor is off").font(.system(size: 13, weight: .medium)).frame(height: 22)
        Text("Last scanned file: \(live.lastFile ?? "–")").font(.system(size: 11)).foregroundStyle(.white.opacity(0.9))
          .lineLimit(1).truncationMode(.middle).frame(height: 22)
      }
      .padding(.leading, PanelMetrics.textInset).padding(.trailing, 14)
    }
  }

  // MARK: Grid

  private var diskLow: Bool {
    let s = model.stats
    return s.diskTotal > 0 && Double(s.diskFree) / Double(s.diskTotal) < 0.10
  }

  private var disk: some View {
    PanelCard(height: 75, label: volumeName, action: { show(.storage) }) {
      StatTile(art: "internaldrive.fill", title: volumeName, subtitle: "Available: \(ByteFormat.string(model.stats.diskFree))",
               subtitleColor: diskLow ? PanelColor.critical : PanelColor.secondary, actionTitle: "Free Up") { open(.cleanup) }
    }
  }

  private var volumeName: String {
    (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
  }

  private var memory: some View {
    let p = live.pressure ?? 0
    return PanelCard(height: 75, label: "Memory", action: { show(.memory) }) {
      StatTile(art: "memorychip.fill", title: "Memory", subtitle: "Pressure: \(live.pressure.map { "\($0)%" } ?? "–")",
               subtitleColor: p >= 80 ? PanelColor.critical : p >= 50 ? PanelColor.fair : PanelColor.secondary, actionTitle: "Free Up") {
        Task.detached { _ = MaintenanceRunner.run([.freeRAM]) }
      }
    }
  }

  @ViewBuilder private var battery: some View {
    if let b = live.power {
      PanelCard(height: 56, label: "Battery", action: { show(.battery) }) {
        StatTile(art: nil, title: "Battery", subtitle: b.charging ? "Charging" : b.onAC ? "Not charging" : "On battery",
                 subtitleColor: PanelColor.secondary, corner: "\(b.percent)%", cornerColor: b.percent <= 20 ? PanelColor.critical : .white,
                 icon: AnyView(BatteryMark(percent: b.percent, charging: b.charging)))
      }
    }
  }

  private var cpu: some View {
    let t = live.temperature
    return PanelCard(height: 56, label: "CPU", action: { show(.cpu) }) {
      StatTile(art: "cpu.fill", title: "CPU", subtitle: "Load: \(live.cpu.map { "\($0)%" } ?? "–")", subtitleColor: PanelColor.secondary,
               corner: t.map { "\(Int($0.rounded()))°C" }, cornerColor: (t ?? 0) >= 80 ? PanelColor.critical : (t ?? 0) >= 70 ? PanelColor.fair : .white)
    }
  }

  /// "Wi-Fi", "Ethernet" or "VPN" after the connection carrying traffic; "Network" before the first reading.
  private var networkTitle: String {
    let k = live.network.kind
    return k.isEmpty ? "Network" : k == "Not connected" ? "No Connection" : k
  }

  private var wifi: some View {
    PanelCard(height: 121, label: networkTitle, action: { show(.network) }) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 0) {
          Art(symbol: "wifi", size: CGSize(width: 20, height: 20)).frame(width: 28, alignment: .leading)
          Text(networkTitle).font(.system(size: 13, weight: .semibold))
        }
        .frame(height: 41)
        rateRow("arrow.up", PanelReadings.rate(live.up))
        rateRow("arrow.down", PanelReadings.rate(live.down))
        HStack {
          Spacer()
          Button { live.testSpeed() } label: {
            Text(live.testingSpeed ? "Testing…" : live.speed ?? "Test Speed")
              .font(.system(size: 13, weight: .semibold)).foregroundStyle(PanelColor.action)
          }
          .buttonStyle(.plain).disabled(live.testingSpeed)
        }
        .frame(height: 34)
      }
      .padding(.leading, PanelMetrics.textInset).padding(.trailing, 11.5)
    }
  }

  private func rateRow(_ symbol: String, _ text: String) -> some View {
    HStack(spacing: 0) {
      Art(symbol: symbol, size: CGSize(width: 9, height: 11)).frame(width: 21, alignment: .leading)
      Text(text).font(.system(size: 11))
    }
    .frame(height: 23)
  }

  struct DeviceRow: Identifiable { let id: String; let name: String; let percent: Int?; let symbol: String }

  private var deviceRows: [DeviceRow] {
    let mobile = phones.phones.sorted { $0.key < $1.key }.map { id, p in
      DeviceRow(id: id, name: p.name, percent: p.percent, symbol: p.kind == "iPad" ? "ipad" : "iphone")
    }
    let bt = live.devices.map { d in
      DeviceRow(id: d.name, name: d.name, percent: d.percent, symbol: [
        "keyboard": "keyboard", "mouse": "computermouse", "trackpad": "rectangle.and.hand.point.up.left",
        "headphones": d.name.lowercased().contains("airpods") ? "airpods" : "headphones",
      ][d.kind] ?? "dot.radiowaves.left.and.right")
    }
    return mobile + bt
  }

  private var devices: some View {
    let list = deviceRows
    return PanelCard(height: list.isEmpty ? 69 : 69 + CGFloat(list.count - 1) * 28, label: "Connected Devices", action: { show(.devices) }) {
      VStack(alignment: .leading, spacing: 0) {
        Text("Connected Devices").font(.system(size: 13, weight: .semibold)).frame(height: 41)
        if list.isEmpty {
          Text("No devices attached").font(.system(size: 11)).foregroundStyle(PanelColor.secondary).frame(height: 28)
        }
        ForEach(list) { d in
          HStack(spacing: 0) {
            Art(symbol: d.symbol, size: CGSize(width: 20, height: 20)).frame(width: 26, alignment: .leading)
            Text(d.name).font(.system(size: 13)).foregroundStyle(PanelColor.secondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Text(d.percent.map { "\($0)%" } ?? "No battery information").font(.system(size: d.percent == nil ? 11 : 13, weight: .semibold))
          }
          .frame(height: 28)
        }
      }
      .padding(.leading, PanelMetrics.textInset).padding(.trailing, 12)
    }
  }

  // MARK: Recommendation

  /// The most urgent item of the shared recommendation list (the same list Activity shows); Screen
  /// Cleaning when nothing else applies.
  private var current: Recommendation? { model.health.recommendations.first }

  private var recommendation: PanelRecommendation {
    guard let r = current else {
      return PanelRecommendation(icon: "display", title: "Time to wipe the screen",
                                 subtitle: "Wipe the screen safely with Screen Wipe Mode.",
                                 action: "Try Screen Wipe Mode") { dismiss(); ScreenCleaning.start() }
    }
    let icon: String = switch r.target {
    case .protection, .monitor: "shield.lefthalf.filled"
    case .diskAccess: "lock.open.fill"
    case .screenCleaning: "display"
    case .cleanup, .trash: "trash.fill"
    case .performance: "gauge.with.dots.needle.67percent"
    case .applications: "square.grid.2x2.fill"
    case .clutter: "doc.on.doc.fill"
    default: r.id == "lowDisk" ? "internaldrive.fill" : "sparkles"
    }
    return PanelRecommendation(icon: icon, title: r.title, subtitle: r.detail, action: r.action) {
      if r.target != .monitor { dismiss() }
      model.perform(r)
    }
  }

  private var recommendationSection: some View {
    let r = recommendation
    return VStack(alignment: .leading, spacing: 0) {
      Text("Suggested for Today").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(PanelColor.heading)
        .padding(.leading, 8).frame(height: 24).padding(.top, 23).padding(.bottom, 9)
      PanelCard(height: 126, action: nil) {
        HStack(alignment: .top, spacing: 0) {
          Art(symbol: r.icon, size: CGSize(width: 32, height: 32)).padding(.top, 16).padding(.leading, 15.5)
          VStack(alignment: .leading, spacing: 6) {
            Text(r.title).font(.system(size: 13, weight: .semibold))
            Text(r.subtitle).font(.system(size: 13.5)).foregroundStyle(PanelColor.body).lineSpacing(1)
              .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
              Spacer()
              if let c = current {
                Button("Skip") { model.skip(c) }.buttonStyle(.plain)
                  .font(.system(size: 13.5, weight: .medium)).foregroundStyle(PanelColor.secondary).padding(.trailing, 10)
              }
              Button(action: r.run) {
                Text(r.action).font(.system(size: 13.5, weight: .medium)).padding(.horizontal, 12).frame(height: 27)
                  .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.15)))
                  .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 1))
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.leading, 18.5).padding(.top, 12).padding(.trailing, 16.5).padding(.bottom, 16)
        }
      }
    }
    .padding(.horizontal, PanelMetrics.inset)
  }

  // MARK: Footer

  private var footer: some View {
    VStack(spacing: 0) {
      Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.top, 17)
      ZStack {
        Button { dismiss(); MainWindow.show(model: model) } label: {
          Text("Show Sweep").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.9))
        }
        .buttonStyle(.plain)
        HStack(spacing: 4) {
          FooterKey(art: "sparkles", help: "Open Sweep") { dismiss(); MainWindow.show(model: model) }
          Spacer()
          FooterKey(art: "display", help: "Screen Wipe Mode") { dismiss(); ScreenCleaning.start() }
          Menu {
            Button("About Sweep") { dismiss(); AboutWindow.show() }
            SettingsLink { Text("Settings...") }
            if !model.drives.isEmpty {
              Section("External Drives") {
                ForEach(model.drives) { d in
                  Menu("\(d.name) — \(ByteFormat.string(d.free)) free") {
                    Button("Clean Junk…") { model.cleanDrive(d) }
                    Button("Eject\(model.settings.cleanOnEject ? " (cleans junk first)" : "")") { model.eject(d) }
                    Button("Show in Finder") { NSWorkspace.shared.open(d.url) }
                  }
                }
              }
            }
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
          } label: {
            FooterKeyLabel(art: "gearshape.fill", hovered: false)
          }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
          .help("Settings").accessibilityLabel("Settings")
        }
      }
      .padding(.horizontal, 8.5).frame(height: 26).padding(.top, 13).padding(.bottom, 9.5)
    }
  }

  private func open(_ m: Module) {
    dismiss()
    model.navigate(to: m)
    MainWindow.show(model: model)
  }

  private func scan(_ m: Module) { open(m); model.flow(m).scan() }
  private func scanQuickCheck() { scan(.quickCheck) }
}

/// The battery mark: the outline, a fill as long as the charge, and the bolt while charging.
private struct BatteryMark: View {
  let percent: Int
  let charging: Bool
  var body: some View {
    ZStack {
      Art(symbol: "battery.0percent", size: CGSize(width: 20, height: 20))
      Art(symbol: "battery.100percent", size: CGSize(width: 20, height: 20))
        .mask(alignment: .leading) { Rectangle().frame(width: 3 + 14 * CGFloat(min(max(percent, 0), 100)) / 100) }
      if charging { Art(symbol: "bolt.fill", size: CGSize(width: 20, height: 20)) }
    }
    .frame(width: 20, height: 20)
  }
}

/// A grid card: white 7 % on the background with a faint rim, lighter under the pointer.
struct PanelCard<Content: View>: View {
  let height: CGFloat
  var label: String = ""
  let action: (() -> Void)?
  @ViewBuilder let content: () -> Content
  @State private var hovered = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous)
    content()
      .foregroundStyle(.white)
      .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
      .background(shape.fill(.white.opacity(hovered && action != nil ? 0.14 : 0.07)))
      .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
      .contentShape(shape)
      .onHover { hovered = $0 }
      .onTapGesture { action?() }
      // VoiceOver and other assistive tools can open the card's page too; its own buttons stay reachable inside it.
      .accessibilityElement(children: .contain)
      .accessibilityAddTraits(action != nil ? .isButton : [])
      .accessibilityLabel(label)
      .accessibilityAction { action?() }
      .animation(.easeOut(duration: 0.15), value: hovered)
  }
}

/// Icon, title and coloured subtitle, with an optional corner figure ("80%") or action link ("Free Up").
private struct StatTile: View {
  let art: String?
  let title: String
  let subtitle: String
  let subtitleColor: Color
  var corner: String? = nil
  var cornerColor: Color = .white
  var actionTitle: String? = nil
  var icon: AnyView? = nil
  var action: (() -> Void)? = nil

  init(art: String?, title: String, subtitle: String, subtitleColor: Color, corner: String? = nil, cornerColor: Color = .white,
       icon: AnyView? = nil, actionTitle: String? = nil, action: (() -> Void)? = nil) {
    self.art = art; self.title = title; self.subtitle = subtitle; self.subtitleColor = subtitleColor
    self.corner = corner; self.cornerColor = cornerColor; self.icon = icon; self.actionTitle = actionTitle; self.action = action
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 0) {
        Group {
          if let icon { icon } else if let art { Art(symbol: art, size: CGSize(width: 20, height: 20)) }
        }
        .frame(width: 30, height: 40, alignment: .leading)
        VStack(alignment: .leading, spacing: 0) {
          Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).frame(height: 40 - 10, alignment: .bottom)
          Text(subtitle).font(.system(size: 11)).foregroundStyle(subtitleColor).lineLimit(1).frame(height: 19)
        }
        Spacer(minLength: 4)
        if let corner { Text(corner).font(.system(size: 11, weight: .medium)).foregroundStyle(cornerColor).padding(.top, 13) }
      }
      if let actionTitle, let action {
        HStack {
          Spacer()
          Button(action: action) { Text(actionTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(PanelColor.action) }
            .buttonStyle(.plain)
        }
        .frame(height: 20)
      }
    }
    .padding(.leading, PanelMetrics.textInset).padding(.trailing, 11.5)
  }
}

private struct FooterKeyLabel: View {
  let art: String
  let hovered: Bool
  var body: some View {
    Art(symbol: art, size: CGSize(width: 18, height: 18)).frame(width: 26, height: 26)
      .foregroundStyle(.white.opacity(hovered ? 1 : 0.75))
      .background(Circle().fill(.white.opacity(hovered ? 0.16 : 0.08)))
  }
}

private struct FooterKey: View {
  let art: String
  let help: String
  let action: () -> Void
  @State private var hovered = false
  var body: some View {
    Button(action: action) { FooterKeyLabel(art: art, hovered: hovered) }.buttonStyle(.plain)
      .onHover { hovered = $0 }.help(help).accessibilityLabel(help)
  }
}
/// The panel's paint, purple at the top (#402487) fading to night blue at the
/// bottom (#17083B), darker down the left edge (#1E0E52 → #0F053C) and a violet glow on the right (#432893).
private struct PanelBackground: View {
  var body: some View {
    ZStack {
      LinearGradient(colors: [Color(hex: 0x2C2C2F), Color(hex: 0x232326), Color(hex: 0x1A1A1C)], startPoint: .top, endPoint: .bottom)
      RadialGradient(colors: [Color(hex: 0x0B1A17).opacity(0.6), .clear], center: UnitPoint(x: 0, y: 0.68), startRadius: 0, endRadius: 300)
      RadialGradient(colors: [Color(hex: 0x0FA58C).opacity(0.18), .clear], center: UnitPoint(x: 1, y: 0.55), startRadius: 0, endRadius: 280)
    }
    .ignoresSafeArea()
  }
}
