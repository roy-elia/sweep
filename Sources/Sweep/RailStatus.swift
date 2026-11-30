import SwiftUI

// Shell behaviour while a module is busy, from the motion study (docs/ui-architecture.md, "Focus rail"):
// the sidebar narrows to symbols once a module leaves its start screen, and every sidebar row shows where
// that module's run stands. Filled shapes only (no strokes on glass); still under Reduce Motion.

/// Where a module's run stands, as shown on its sidebar row.
enum RailStatus: Equatable {
  case none
  /// Scanning or working. `fraction` is the scan's progress, or nil when it is unknown.
  case working(fraction: Double?)
  /// Findings are waiting to be reviewed.
  case ready
  /// A clean or run has just finished.
  case done

  @MainActor static func of(_ flow: ModuleFlow?) -> RailStatus {
    guard let flow else { return .none }
    if flow.completion != nil { return .done }
    switch flow.phase {
    case .intro: return .none
    case .scanning: return .working(fraction: flow.tiles.isEmpty ? nil : flow.scanFraction)
    case .working: return .working(fraction: nil)
    // Protection's malware check still running behind its results keeps the pie going .
    case .results: return flow.backgroundTile != nil ? .working(fraction: flow.scanFraction) : .ready
    }
  }

  /// Read by VoiceOver after the module's name.
  var accessibilityValue: String {
    switch self {
    case .none: ""
    case .working: "Scanning"
    case .ready: "Results ready"
    case .done: "Finished"
    }
  }
}

extension AppModel {
  /// The selected module is scanning, showing results, reviewing, working or showing its completion.
  var selectionPastStart: Bool {
    if selection == .diskMap { return diskMap.loading || diskMap.stopped || !diskMap.path.isEmpty }
    guard let flow = flows[selection], selection != .toolkit else { return false }
    return flow.phase != .intro || flow.managerTile != nil || flow.completion != nil
  }
}

/// A filled pie that grows with `fraction`; with no fraction a quarter wedge turns once a second.
struct PieProgress: View {
  var fraction: Double?
  var color: Color = Palette.accent
  var size: CGFloat = 12
  @ReducedMotion private var reduceMotion

  var body: some View {
    TimelineView(.animation(paused: fraction != nil || reduceMotion || Entrance.settled)) { ctx in
      let turn = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
      let start = fraction == nil && !reduceMotion && !Entrance.settled ? turn * 360 : 0
      let sweep = fraction.map { max(min($0, 1), 0.06) * 360 } ?? 90
      ZStack {
        Circle().fill(color.opacity(0.25))
        PieSlice(start: .degrees(start - 90), sweep: .degrees(sweep)).fill(color)
      }
    }
    .frame(width: size, height: size)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: fraction)
    .accessibilityHidden(true)
  }
}

struct PieSlice: Shape {
  var start: Angle
  var sweep: Angle
  var animatableData: AnimatablePair<Double, Double> {
    get { .init(start.degrees, sweep.degrees) }
    set { start = .degrees(newValue.first); sweep = .degrees(newValue.second) }
  }
  func path(in rect: CGRect) -> Path {
    let c = CGPoint(x: rect.midX, y: rect.midY), r = min(rect.width, rect.height) / 2
    var p = Path()
    p.move(to: c)
    p.addArc(center: c, radius: r, startAngle: start, endAngle: start + sweep, clockwise: false)
    p.closeSubpath()
    return p
  }
}

/// The small trailing badge on a sidebar row: a pie that fills while the module scans, the number of tools with
/// findings when results wait, and a check when its run has finished.
struct RailBadge: View {
  let status: RailStatus
  let module: Module
  var count = 0
  @ReducedMotion private var reduceMotion

  var body: some View {
    Group {
      switch status {
      case .none: EmptyView()
      case .working(let f):
        PieProgress(fraction: f, color: module.theme.accent, size: 14)
      case .ready:
        if count > 0 {
          Text("\(count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
            .foregroundStyle(Palette.accentInk)
            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 18)
            .background(Palette.accentWash, in: Capsule())
        }
      case .done:
        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.good)
      }
    }
    .transition(.opacity)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: status)
    .accessibilityHidden(true)
  }
}
