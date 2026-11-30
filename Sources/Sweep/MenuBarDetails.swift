import AppKit
import SweepCore
import SwiftUI

// The menu-bar panel's detail pages, opened when a card is clicked: a title with a
// back key, the reading in full, what it means, and an action.

enum PanelDetail: String { case protection, storage, memory, battery, cpu, network, devices }

struct PanelDetailView: View {
  let detail: PanelDetail
  @Bindable var model: AppModel
  let live: PanelReadings
  let back: () -> Void
  let open: (Module) -> Void
  var devices: [MenuBarPanel.DeviceRow] = []
  @State private var confirmEmpty = false
  @State private var emptying = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Button(action: back) {
          Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.12)))
        }
        .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Back")
        Text(title).font(.system(size: 18, weight: .semibold))
        Spacer()
      }
      .padding(.horizontal, 21.5).padding(.top, 21).padding(.bottom, 16)
      ScrollView {
        VStack(spacing: PanelMetrics.gap) { content }.padding(.horizontal, PanelMetrics.inset).padding(.bottom, 14)
      }
      .scrollIndicators(.never)
    }
    .foregroundStyle(.white)
    .frame(height: 697, alignment: .top)
  }

  private var title: String {
    switch detail {
    case .protection: "Protection"
    case .storage: (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
    case .memory: "Memory"
    case .battery: "Battery"
    case .cpu: "CPU"
    case .network: "Network"
    case .devices: "Connected Devices"
    }
  }

  @ViewBuilder private var content: some View {
    switch detail {
    case .protection: protection
    case .storage: storage
    case .memory: memory
    case .battery: battery
    case .cpu: cpu
    case .network: network
    case .devices: connectedDevices
    }
  }

  // MARK: Pages

  @ViewBuilder private var protection: some View {
    let flagged = MalwareWatch.shared.flagged
    let on = model.settings.malwareMonitor
    Section(title: flagged.isEmpty ? (on ? "Fully Protected" : "Protection is off") : flagged.count == 1 ? "Threat Detected" : "Threats Detected",
            subtitle: flagged.isEmpty
              ? (on ? "Malware monitor is on" : "Enable Malware Monitor and scheduled scans for ongoing cover.")
              : "Needs action now",
            color: flagged.isEmpty ? (on ? PanelColor.good : PanelColor.fair) : PanelColor.critical) {
      Toggle("Malware monitor", isOn: $model.settings.malwareMonitor).toggleStyle(.switch).font(.system(size: 13))
      Toggle("Background scan every \(model.settings.backgroundScanDays) days", isOn: $model.settings.backgroundScan).toggleStyle(.switch).font(.system(size: 13))
    }
    if !flagged.isEmpty {
      Section(title: "Found", subtitle: nil, color: .white) {
        ForEach(flagged.prefix(6), id: \.self) { u in Row(u.lastPathComponent, u.deletingLastPathComponent().path, valueColor: PanelColor.secondary) }
        Action("Check and Remove") { open(.protection) }
      }
    }
    Section(title: "Checks", subtitle: nil, color: .white) {
      Row("Last scanned file", live.lastFile ?? "–")
      Row("Last malware scan", date(model.lastScans["protection"]))
      Row("Last background scan", date(UserDefaults.standard.object(forKey: MalwareWatch.lastBackgroundScanKey) as? Date))
      Row("Sources", MalwareSource.allCases.filter { $0.isOn() }.map(\.shortTitle).joined(separator: ", "))
      Action("Run Threat Scan") { open(.protection); model.flow(.protection).scan() }
    }
  }

  @ViewBuilder private var storage: some View {
    let s = model.stats
    let purgeable = SystemStats.purgeableBytes()
    let used = max(0, s.diskTotal - s.diskFree - purgeable)
    let colors: [String: Color] = ["Applications": Color(hex: 0x2CC5AB), "Desktop": Color(hex: 0xF0AA4A), "Documents": Color(hex: 0xF0AA4A),
                                   "Downloads": Color(hex: 0x5CCB82), "Other": Color(hex: 0x8FA3B5)]
    Section(title: "\(ByteFormat.string(s.diskFree)) available", subtitle: "of \(ByteFormat.string(s.diskTotal))", color: .white) {
      if let parts = live.storageParts {
        UsageBar(parts.map { ($0.bytes, colors[$0.name] ?? .white) } + [(purgeable, Color(hex: 0x5AC8FA)), (s.diskFree, .white.opacity(0.18))])
        ForEach(parts, id: \.name) { p in Row(p.name, ByteFormat.string(p.bytes), valueColor: colors[p.name] ?? .white) }
        Row("Purgeable", ByteFormat.string(purgeable), valueColor: Color(hex: 0x5AC8FA))
      } else {
        UsageBar([(used, Color(hex: 0x2CC5AB)), (purgeable, Color(hex: 0x5AC8FA)), (s.diskFree, .white.opacity(0.18))])
        Legend([("Used", ByteFormat.string(used), Color(hex: 0x2CC5AB)), ("Purgeable", ByteFormat.string(purgeable), Color(hex: 0x5AC8FA)),
                ("Available", ByteFormat.string(s.diskFree), .white.opacity(0.4))])
      }
      Action("Run Quick Check") { open(.quickCheck); model.flow(.quickCheck).scan() }
    }
    .onAppear { live.measureStorage(home: model.locations.home, applications: model.locations.applicationFolders, used: used) }
    let trash = HealthState.shared.trashBytes
    Section(title: "Trash", subtitle: "Emptying the Trash deletes what is in it for good.", color: .white) {
      Row("Size", emptying ? "Freeing Up…" : trash.map { ByteFormat.string($0) } ?? "Measuring…")
      Action("Free Up") { confirmEmpty = true }.disabled(emptying || (trash ?? 0) == 0)
    }
    .alert("Empty the Trash?", isPresented: $confirmEmpty) {
      Button("Empty Trash", role: .destructive) {
        emptying = true
        Task { @MainActor in
          _ = TrashBin.empty()
          emptying = false
          HealthState.shared.refresh(home: model.locations.home)
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { Text("Items in the Trash are deleted for good. This cannot be undone.") }
    let smart = HealthState.shared.smartStatus
    Section(title: "Health", subtitle: driveHealthNote(smart),
            color: smart == "Failing" ? PanelColor.critical : smart == "Verified" ? PanelColor.good : .white) {
      Row("S.M.A.R.T. status", smart ?? "Not reported")
    }
  }

  private func driveHealthNote(_ status: String?) -> String {
    switch status {
    case "Verified": "This drive is healthy."
    case "Failing": "Back up now. This drive is failing and needs replacing."
    default: "Drive health is unavailable."
    }
  }

  @ViewBuilder private var memory: some View {
    let m = live.memory
    let p = live.pressure ?? 0
    Section(title: "\(ByteFormat.string(m.available)) available", subtitle: "of \(ByteFormat.string(m.total))", color: .white) {
      UsageBar([(m.active, Color(hex: 0x2CC5AB)), (m.wired, Color(hex: 0xF0AA4A)), (m.compressed, Color(hex: 0x5AC8FA)), (m.available, .white.opacity(0.18))])
      Legend([("Active", ByteFormat.string(m.active), Color(hex: 0x2CC5AB)), ("Wired", ByteFormat.string(m.wired), Color(hex: 0xF0AA4A)),
              ("Compressed", ByteFormat.string(m.compressed), Color(hex: 0x5AC8FA))])
    }
    Section(title: "Pressure", subtitle: p >= 50 ? "Quit a few apps you are not using to ease the pressure on memory."
                                                 : "Memory use is comfortable.",
            color: p >= 80 ? PanelColor.critical : p >= 50 ? PanelColor.fair : PanelColor.good) {
      Row("Pressure", "\(p)%")
      Row("Swap File", ByteFormat.string(m.swapUsed))
      Action("Free Up") { Task.detached { _ = MaintenanceRunner.run([.freeRAM]) } }
    }
    TopList(title: "Highest memory use", processes: live.topMemory, value: { ByteFormat.string($0.memory) }, live: live)
  }

  @ViewBuilder private var battery: some View {
    let b = live.batteryDetail
    if let power = live.power {
      Section(title: "\(power.percent)%", subtitle: power.charging ? (b?.minutesLeft.map { "\(hm($0)) until full" } ?? "Charging")
                                                  : power.onAC ? "Not Charging" : (b?.minutesLeft.map { "About \(hm($0)) until empty" } ?? "Discharging"),
              color: .white) {
        UsageBar([(Int64(power.percent), power.percent <= 20 ? PanelColor.critical : PanelColor.good), (Int64(100 - power.percent), .white.opacity(0.18))])
      }
    }
    if let h = b?.health {
      Section(title: "Health", subtitle: h >= 95 ? "Your battery is healthy." : h >= 80 ? "Your battery is healthy but has lost some capacity."
                                       : h >= 60 ? "Your battery has lost some capacity but still works." : "Your battery is worn and needs replacing soon.",
              color: h >= 80 ? PanelColor.good : h >= 60 ? PanelColor.fair : PanelColor.critical) {
        Row("Maximum capacity", "\(h)%")
        if let c = b?.cycles { Row("Cycle count", "\(c)") }
        if let t = b?.temperature { Row("Temperature", "\(Int(t.rounded()))°C") }
      }
    }
    TopList(title: "Using the most energy", processes: live.topEnergy, value: { String(format: "%.1f W", $0.energy) }, live: live)
  }

  @ViewBuilder private var cpu: some View {
    let load = live.cpu ?? 0
    Section(title: "Load: \(load)%", subtitle: nil, color: .white) {
      let user = live.split?.user ?? 0, system = live.split?.system ?? 0
      UsageBar([(Int64(user), Color(hex: 0x2CC5AB)), (Int64(system), Color(hex: 0xF0AA4A)), (Int64(max(0, 100 - user - system)), .white.opacity(0.18))])
      Legend([("User", "\(user)%", Color(hex: 0x2CC5AB)), ("System", "\(system)%", Color(hex: 0xF0AA4A)), ("Available", "\(max(0, 100 - user - system))%", .white.opacity(0.4))])
    }
    if let t = live.temperature {
      Section(title: "Temperature", subtitle: t >= 90 ? "Your Mac is running too hot. Reduce the load before it damages hardware."
                                            : t >= 75 ? "Your Mac is warm, but still within normal range." : "Temperature is normal.",
              color: t >= 90 ? PanelColor.critical : t >= 75 ? PanelColor.fair : PanelColor.good) {
        Row("CPU", "\(Int(t.rounded()))°C")
      }
    }
    if let up = live.uptime {
      Section(title: "Uptime", subtitle: up > 7 * 86_400 ? "Your Mac has run for over a week. Restart it now and then." : "Your Mac restarted recently.",
              color: up > 7 * 86_400 ? PanelColor.fair : PanelColor.good) {
        Row("Since restart", days(up))
      }
    }
    TopList(title: "Highest CPU use", processes: live.topCPU, value: { String(format: "%.0f%%", $0.cpu) }, live: live)
  }

  @ViewBuilder private var network: some View {
    let n = live.network
    Section(title: n.kind, subtitle: n.kind == "Not connected" ? "You are offline." : nil, color: .white) {
      if n.kind == "Wi-Fi" { Row("Name", live.wifiName ?? "Hidden by macOS (needs Location access)") }
      Row("Connection type", n.kind)
      Row("Interface", n.interface.isEmpty ? "–" : n.interface)
      Row("IP address", n.address ?? "–")
    }
    if let sec = live.wifiSecurity {
      Section(title: "Security: \(sec.title)", subtitle: sec.advice,
              color: sec == .open || sec == .weak ? PanelColor.critical : sec == .basic ? PanelColor.fair : PanelColor.good) { EmptyView() }
    }
    let t = live.totals
    Section(title: "Speed", subtitle: "Data totals count from when the Mac started.", color: .white) {
      Row("Upload", PanelReadings.rate(live.up))
      Row("Download", PanelReadings.rate(live.down))
      Row("Sent", ByteFormat.string(Int64(clamping: t.sent)))
      Row("Received", ByteFormat.string(Int64(clamping: t.received)))
    }
    Section(title: "Check Your Connection", subtitle: "macOS measures how fast your connection is right now (about 15 seconds).", color: .white) {
      if let s = live.speed { Row("Result", s) }
      Action(live.testingSpeed ? "Testing…" : "Test speed") { live.testSpeed() }.disabled(live.testingSpeed)
    }
  }

  @ViewBuilder private var connectedDevices: some View {
    Section(title: devices.isEmpty ? "No devices attached" : "Devices", subtitle: nil, color: .white) {
      ForEach(devices) { d in
        VStack(alignment: .leading, spacing: 5) {
          Row(d.name, d.percent.map { "\($0)%" } ?? "No battery information",
              valueColor: (d.percent ?? 100) <= BackgroundAlertDefaults.deviceLowPercent ? PanelColor.critical : .white)
          if let p = d.percent {
            UsageBar([(Int64(p), p <= BackgroundAlertDefaults.deviceLowPercent ? PanelColor.critical : PanelColor.good), (Int64(100 - p), .white.opacity(0.18))])
          }
        }
      }
    }
    Section(title: model.drives.isEmpty ? "No external drives" : "External Drives", subtitle: model.drives.isEmpty ? nil
              : "Junk is the drive's Trash and the files macOS and Windows leave on it. It is deleted for good after you confirm.",
            color: .white) {
      ForEach(model.drives) { d in
        VStack(alignment: .leading, spacing: 6) {
          Row(d.name, "Available: \(ByteFormat.string(d.free)) of \(ByteFormat.string(d.total))")
          Row("Junk", live.driveJunk[d.url].map { $0 > 0 ? ByteFormat.string($0) : "None" } ?? "Checking…")
          HStack(spacing: 16) {
            Spacer()
            Button("Clean Up…") { model.cleanDrive(d); live.measureJunk(model.drives) }.disabled((live.driveJunk[d.url] ?? 0) == 0)
            Button("Eject") { model.eject(d) }
          }
          .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(PanelColor.action)
        }
      }
      if model.drives.count > 1 { Action("Eject All") { model.ejectAll() } }
    }
    .onAppear { live.measureJunk(model.drives) }
  }

  // MARK: Pieces

  private func date(_ d: Date?) -> String { d.map { $0.formatted(.relative(presentation: .named)) } ?? "Never" }
  private func hm(_ minutes: Int) -> String { minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min" }
  private func days(_ t: TimeInterval) -> String {
    let d = Int(t / 86_400), h = Int(t.truncatingRemainder(dividingBy: 86_400) / 3600)
    return d > 0 ? "\(d) day\(d == 1 ? "" : "s"), \(h) h" : "\(h) h \(Int(t.truncatingRemainder(dividingBy: 3600) / 60)) min"
  }
}

private struct Section<Content: View>: View {
  let title: String
  let subtitle: String?
  let color: Color
  @ViewBuilder let content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(color)
        if let subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(PanelColor.secondary).fixedSize(horizontal: false, vertical: true) }
      }
      content()
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous).fill(.white.opacity(0.07)))
    .overlay(RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
  }
}

private struct Row: View {
  let label: String
  let value: String
  var valueColor: Color = .white
  init(_ label: String, _ value: String, valueColor: Color = .white) { self.label = label; self.value = value; self.valueColor = valueColor }
  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(label).font(.system(size: 12)).foregroundStyle(PanelColor.secondary)
      Spacer(minLength: 12)
      Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(valueColor).lineLimit(1).truncationMode(.middle)
    }
  }
}

private struct Action: View {
  let title: String
  let run: () -> Void
  init(_ title: String, run: @escaping () -> Void) { self.title = title; self.run = run }
  var body: some View {
    HStack {
      Spacer()
      Button(action: run) { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(PanelColor.action) }.buttonStyle(.plain)
    }
  }
}

private struct UsageBar: View {
  let parts: [(Int64, Color)]
  init(_ parts: [(Int64, Color)]) { self.parts = parts }
  var body: some View {
    GeometryReader { g in
      let total = max(1, parts.reduce(0) { $0 + max(0, $1.0) })
      HStack(spacing: 2) {
        ForEach(parts.indices, id: \.self) { i in
          Capsule().fill(parts[i].1).frame(width: max(0, (g.size.width - CGFloat(parts.count - 1) * 2) * CGFloat(max(0, parts[i].0)) / CGFloat(total)))
        }
      }
    }
    .frame(height: 8)
    .accessibilityHidden(true)
  }
}

private struct Legend: View {
  let items: [(String, String, Color)]
  init(_ items: [(String, String, Color)]) { self.items = items }
  var body: some View {
    HStack(spacing: 14) {
      ForEach(items.indices, id: \.self) { i in
        HStack(spacing: 5) {
          Circle().fill(items[i].2).frame(width: 7, height: 7)
          Text(items[i].0).font(.system(size: 11)).foregroundStyle(PanelColor.secondary)
          Text(items[i].1).font(.system(size: 11, weight: .medium))
        }
      }
    }
  }
}

/// Top Consumers: name, figure, and a Quit key on rows that are apps (Force Quit once asked).
private struct TopList: View {
  let title: String
  let processes: [LiveStats.Process]
  let value: (LiveStats.Process) -> String
  let live: PanelReadings
  var body: some View {
    if !processes.isEmpty {
      Section(title: title, subtitle: nil, color: .white) {
        ForEach(processes) { p in
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Row(p.name, value(p))
            if PanelReadings.quitTargets(p) != nil {
              let force = live.quitAsked.contains(p.name)
              Button { live.quit(p) } label: {
                Text(force ? "Force Quit" : "Quit").font(.system(size: 12, weight: .semibold))
                  .foregroundStyle(force ? PanelColor.critical : PanelColor.action)
              }
              .buttonStyle(.plain).accessibilityLabel("\(force ? "Force Quit" : "Quit") \(p.name)")
            }
          }
        }
      }
    }
  }
}

extension MalwareSource {
  /// The source's name in a list ("XProtect, ClamAV, Elastic…").
  var shortTitle: String {
    switch self {
    case .apple: "Apple"
    case .bazaar: "MalwareBazaar"
    case .elastic: "Elastic"
    case .clamav: "ClamAV"
    case .forge: "YARA-Forge"
    }
  }
}
