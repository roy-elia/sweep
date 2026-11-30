import SweepCore
import SwiftUI

/// Activity: Mac health, what to do next, and what Sweep has done so far.
struct ActivityView: View {
  @Bindable var model: AppModel
  /// The log to read; the harness points this at its own file.
  var log: CleanupLog { model.flow(.cleanup).log }

  @State private var showAllRecommendations = false

  var body: some View {
    let report = model.health
    let summary = ActivitySummary.from(log.entries())
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        // 40 pt regular title, "From <date>" at 12 pt / 0.7 on the right, no refresh control.
        HStack(alignment: .firstTextBaseline) {
          Text("Activity").typeStyle(.regular44).foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          if let since = summary.since {
            Text("From \(since.formatted(date: .long, time: .omitted))").font(.system(size: 12)).softWhite(0.7)
          }
        }
        .padding(.top, 4)
        // Grid: 388 | 24 | 292 | 12 | 292; rows 304 and 220 pt.
        VStack(spacing: 16) {
          HStack(alignment: .top, spacing: 24) {
            HealthCard(report: report, stats: model.stats, battery: model.battery).frame(width: 388, height: 304)
            HStack(alignment: .top, spacing: 12) {
              FreedCard(summary: summary).frame(height: 304)
              CountsCard(summary: summary).frame(height: 304)
            }
          }
          HStack(alignment: .top, spacing: 24) {
            RecommendationsCard(report: report, expanded: $showAllRecommendations, skip: { model.skip($0) }) { model.perform($0) }
              .frame(width: 388).frame(minHeight: 220, alignment: .top)
            HStack(alignment: .top, spacing: 12) {
              LastChecksCard(lastScans: model.lastScans) { model.navigate(to: $0) }.frame(height: 220)
              CloudActivityCard { model.navigate(to: .cloudFiles) }.frame(height: 220)
            }
            // While all recommendations show, the rest of the page steps back.
            .opacity(showAllRecommendations ? 0.35 : 1)
          }
        }
        Color.clear.frame(height: 16)
      }
      // The 1008 pt grid starts at x 140, as Toolkit does.
      .padding(.leading, 56).padding(.trailing, 52)
      .animation(.easeOut(duration: 0.2), value: showAllRecommendations)
    }
    .onAppear { model.refreshActivity(); HealthState.shared.refresh(home: model.locations.home) }
  }
}

/// A Activity card: 14 pt corners, 22 pt padding, a 14 pt / 0.8 title, and an optional
/// "i" in the top-right corner that shows an explanation.
struct ActivityCard<Content: View>: View {
  let title: String
  var info: String? = nil
  @ViewBuilder var content: Content
  @State private var showInfo = false
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top) {
        if !title.isEmpty { Text(title).font(.system(size: 14)).softWhite(Palette.secondaryText) }
        Spacer(minLength: 4)
        if let info {
          Button { showInfo.toggle() } label: {
            Image(systemName: "info").font(.system(size: 9, weight: .bold)).foregroundStyle(.primary.opacity(0.85))
              .frame(width: 16, height: 16).background(Color.ink(0.15), in: Circle())
          }
          .buttonStyle(.plain).accessibilityLabel("About \(title)")
          .popover(isPresented: $showInfo, arrowEdge: .bottom) {
            Text(info).font(.system(size: 13)).multilineTextAlignment(.center).frame(width: 240).padding(14)
          }
        }
      }
      content
    }
    .padding(22)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .cardSurface(0.24, radius: 14)
    .accessibilityElement(children: .contain)
  }
}

/// Health: "Health:" and the grade in its colour, the model, a glowing ring cut by the
/// card's right edge, and the startup disk on one thin bar. Memory and battery sit behind the "i".
struct HealthCard: View {
  let report: HealthReport
  let stats: SystemStats
  let battery: BatteryInfo?

  var gradeColor: Color {
    switch report.level {
    case .excellent: Palette.good; case .good: Palette.accentInk; case .fair: Palette.warn
    case .requiresAttention: Palette.warn; case .critical: Palette.danger
    }
  }
  /// How much of the ring is lit: a full-looking arc when good, less as the grade drops.
  var ringFill: Double { 0.15 + 0.5 * Double(report.score) / 100 }

  var details: String {
    var lines = ["Memory: \(ByteFormat.string(stats.memoryUsed)) of \(ByteFormat.string(stats.memoryTotal)) in use."]
    if let b = battery { lines.append("Battery condition: \(b.healthPercent)%, \(b.cycles) cycles.") }
    lines.append("Score \(report.score) of 100. It counts threats, the malware monitor, free disk space, the Trash, battery and drive condition, time since restart and how recently you ran each check. The menu bar shows the same grade.")
    return lines.joined(separator: "\n")
  }

  var body: some View {
    ActivityCard(title: "Health:", info: details) {
      VStack(alignment: .leading, spacing: 2) {
        Text(report.level.title).font(.system(size: 24, weight: .semibold)).foregroundStyle(gradeColor)
        Text(Host.current().localizedName ?? "This Mac").font(.system(size: 12)).softWhite(0.7)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel("Mac health: \(report.level.title)")
      Spacer(minLength: 0)
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline) {
          Text("Macintosh HD").font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
          Spacer()
          Text("\(ByteFormat.string(stats.diskTotal - stats.diskFree)) of \(ByteFormat.string(stats.diskTotal)) used")
            .font(.system(size: 13)).softWhite(0.85).monospacedDigit()
        }
        GeometryReader { g in
          Capsule().fill(Color.ink(0.18)).overlay(alignment: .leading) {
            Capsule().fill(Palette.accent).frame(width: max(4, g.size.width * min(1, max(0, stats.diskUsedFraction))))
          }
        }
        .frame(height: 4).accessibilityHidden(true)
      }
      .accessibilityElement(children: .combine)
    }
    .overlay(alignment: .topTrailing) {
      // The Mac's own picture sits inside the ring.
      Image(nsImage: NSImage(named: NSImage.computerName) ?? NSImage()).resizable().interpolation(.high)
        .aspectRatio(contentMode: .fit).frame(width: 96, height: 96)
        .shadow(color: gradeColor.opacity(0.35), radius: 10)
        .offset(x: -14, y: 22).accessibilityHidden(true)
    }
    .background(alignment: .topTrailing) {
      // The glowing ring, centred past the card's right edge so the card cuts it.
      // A ~300 pt ring centred near the right edge, lit from the bottom round the left to the top.
      Circle().trim(from: 0.5 - ringFill / 2, to: 0.5 + ringFill / 2)
        .stroke(gradeColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
        .frame(width: 250, height: 250)
        .shadow(color: gradeColor.opacity(0.8), radius: 12)
        .offset(x: 84, y: -12)
        .accessibilityHidden(true)
    }
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

struct Bar: View {
  let label: String
  let value: Double
  let detail: String
  var lowIsBad = false
  var warns = true
  var warn: Bool { warns && (lowIsBad ? value < 0.8 : value > 0.9) }
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(label).font(.caption.weight(.semibold)).foregroundStyle(.primary)
        Spacer()
        Text(detail).font(.caption.monospacedDigit()).softWhite(0.85)
      }
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.ink(0.18))
          Capsule().fill(warn ? Palette.warn : Palette.accent).frame(width: max(4, g.size.width * min(1, max(0, value))))
        }
      }
      .frame(height: 6)
      .accessibilityHidden(true)
    }
    .accessibilityElement(children: .combine)
  }
}

/// Recommendations: the count and View All / Hide All above, the first recommendation as a
/// card with its action, the next ones peeking out underneath; View All lists them all.
struct RecommendationsCard: View {
  let report: HealthReport
  @Binding var expanded: Bool
  var skip: (Recommendation) -> Void = { _ in }
  let act: (Recommendation) -> Void

  var body: some View {
    let recs = report.recommendations
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(recs.isEmpty ? "Recommendations" : "\(recs.count) Recommendation\(recs.count == 1 ? "" : "s")")
          .font(.system(size: 13)).softWhite(Palette.secondaryText)
        Spacer()
        if recs.count > 1 {
          Button(expanded ? "Hide All" : "View All") { expanded.toggle() }
            .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
            .accessibilityIdentifier("activity.viewAll")
        }
      }
      if recs.isEmpty {
        card { Text("Nothing needs your attention. Quick Check is ready whenever you want a fresh check.").font(.system(size: 13)).softWhite(0.85) }
      } else if expanded {
        ForEach(recs, id: \.self) { r in card { row(r) } }
      } else {
        // The first recommendation on a solid card; the next two peek out 8 and 16 pt below it.
        let peeks = min(recs.count, 3) - 1
        card { row(recs[0]) }
          .background(Palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
          .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
              ForEach((1...max(peeks, 1)).reversed(), id: \.self) { i in
                if i <= peeks {
                  RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.well.opacity(1 - Double(i) * 0.3))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.ink(0.1), lineWidth: 1))
                    .frame(height: 40).padding(.horizontal, CGFloat(i) * 12).offset(y: CGFloat(i) * 8)
                }
              }
            }
            .accessibilityHidden(true)
          }
          .padding(.bottom, CGFloat(peeks) * 8)
      }
    }
  }

  private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
    c().padding(18).frame(maxWidth: .infinity, alignment: .topLeading).cardSurface(0.3, radius: 14)
  }

  private func row(_ r: Recommendation) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: r.grade == .critical ? "exclamationmark.triangle.fill" : (r.grade == .fair ? "exclamationmark.circle.fill" : "lightbulb.fill"))
        .font(.system(size: 18)).foregroundStyle(r.grade == .critical ? Palette.warn : Color.primary)
        .frame(width: 36, height: 36).background(Color.ink(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(r.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
        Text(r.detail).font(.system(size: 13)).softWhite(Palette.secondaryText).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 12) {
          Button { act(r) } label: {
            Text(r.action).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.onAccent)
              .padding(.horizontal, 10).frame(height: 24)
              .background(Palette.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("activity.open.\(r.target.rawValue)")
          Button("Skip") { skip(r) }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).softWhite(0.7)
            .accessibilityIdentifier("activity.skip.\(r.id)")
        }
        .padding(.top, 6)
      }
      Spacer(minLength: 0)
    }
  }
}

/// The cloud card, pointed at Sweep's local Cloud Files (no account needed).
struct CloudActivityCard: View {
  let open: () -> Void
  var body: some View {
    // No header, the dashboard's `cloudsIcon` beside the line.
    ActivityCard(title: "") {
      HStack(spacing: 12) {
        PackArt(key: "ui.activityCloud", size: 44) {
          Image(systemName: "icloud.fill").font(.system(size: 22)).foregroundStyle(.primary)
            .frame(width: 40, height: 40).background(Color.ink(0.12), in: Circle())
        }
        .accessibilityHidden(true)
        Text("Free space taken by local copies of your cloud files.").font(.system(size: 13)).softWhite(0.85)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      BorderedGlassButton(title: "Go to Cloud Files", stretch: true, action: open)
        .accessibilityIdentifier("activity.cloud")
    }
  }
}

/// Space Freed on This Mac: the total, one 26 pt segmented bar by tool, and a dot legend.
struct FreedCard: View {
  let summary: ActivitySummary
  static let colors: [Color] = [Palette.good, Palette.accent, Module.protection.theme.accent, Module.performance.theme.accent, Module.diskMap.theme.accent]
  var body: some View {
    // System Junk, Personal Files and Applications, as the three parts of what was cleaned.
    let top = summary.byGroup.map { (tool: $0.group, bytes: $0.bytes) }
    let total = max(1, top.reduce(0) { $0 + $1.bytes })
    ActivityCard(title: "Space Freed on This Mac", info: "Everything Sweep has moved to the Trash or freed, split into system junk, personal files and applications. The green figure is this month's. Items you restored with Undo are still counted.") {
      Text(ByteFormat.string(summary.bytesFreed)).font(.system(size: 24, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
      // The change over the period in green under the total, with the dashboard's `Icon Up` arrow.
      if summary.thisMonth > 0 {
        HStack(spacing: 4) {
          PackArt(key: "ui.activityUp", size: 8) { Image(systemName: "arrowtriangle.up.fill").font(.system(size: 7)) }
          Text("\(ByteFormat.string(summary.thisMonth)) this month").font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
        .foregroundStyle(Palette.good).padding(.top, -6)
      }
      // The bar and its legend sit at the card's foot; the bar lies 5 pt inside a
      // glass track with a bright rim.
      Spacer(minLength: 0)
      GeometryReader { g in
        HStack(spacing: 1) {
          if top.isEmpty { Rectangle().fill(Color.ink(0.15)) }
          ForEach(Array(top.enumerated()), id: \.element.tool) { i, t in
            Rectangle().fill(Self.colors[i % Self.colors.count])
              .frame(width: max(3, (g.size.width - CGFloat(top.count - 1)) * CGFloat(t.bytes) / CGFloat(total)))
          }
        }
        .clipShape(Capsule())
      }
      .frame(height: 20).padding(5)
      .background(Color.ink(0.08), in: Capsule())
      .overlay(Capsule().strokeBorder(Color.ink(0.4), lineWidth: 1.5))
      .padding(.bottom, 8)
      .accessibilityHidden(true)
      if top.isEmpty { Text("Clean something to see it here.").font(.system(size: 13)).softWhite(Palette.secondaryText) }
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(top.enumerated()), id: \.element.tool) { i, t in
          HStack(spacing: 8) {
            Circle().fill(Self.colors[i % Self.colors.count]).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(t.tool).font(.system(size: 13)).softWhite(Palette.secondaryText).lineLimit(1)
            Spacer(minLength: 4)
            Text(ByteFormat.string(t.bytes)).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
          }
          .accessibilityElement(children: .combine)
        }
      }
    }
  }
}

struct CountsCard: View {
  let summary: ActivitySummary
  var malware = ActivityRecords.malware
  var body: some View {
    ActivityCard(title: "Finished", info: "Counted from Sweep's own log on this Mac. Files scanned for malware are counted from the first scan after Sweep started keeping that number.") {
      stat("\(summary.itemsRemoved)", "items moved to the Trash")
      stat("\(summary.tasksRun)", "tasks and fixes run")
      if malware.scans > 0 {
        stat(malware.files.formatted(), "files scanned for malware" + (malware.thisMonth() > 0 ? ", \(malware.thisMonth().formatted()) this month" : "")
             + (malware.threatsFound > 0 ? " (\(malware.threatsFound) flagged)" : ""))
      }
    }
  }
  func stat(_ n: String, _ label: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(n).font(.system(size: 24, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
      Text(label).font(.system(size: 13)).softWhite(Palette.secondaryText)
    }
    .accessibilityElement(children: .combine)
  }
}

struct LastChecksCard: View {
  let lastScans: [String: Date]
  let open: (Module) -> Void
  let modules: [Module] = [.quickCheck, .cleanup, .protection, .performance]
  var body: some View {
    ActivityCard(title: "Last Checked") {
      LazyVGrid(columns: [GridItem(.flexible())], alignment: .leading, spacing: 8) {
        ForEach(modules) { m in
          Button { open(m) } label: {
            HStack(spacing: 8) {
              Image(systemName: m.symbol).foregroundStyle(.primary).frame(width: 20).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 1) {
                Text(m.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
              }
              Spacer()
              Text(lastScans[m.rawValue].map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                .font(.system(size: 12)).softWhite(Palette.secondaryText)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("activity.last.\(m.rawValue)")
        }
      }
    }
  }
}
