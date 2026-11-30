import AppKit
import SweepCore
import SwiftUI

/// Quick Check: three tiles on top, two below. While scanning, the row holding the tile being scanned
/// takes 70 % of the height and that tile takes the row, its neighbours shrinking to 21 % of the width
/// (about 20 % / 60 % / 20 % of the row). Results: two even rows.
struct CareGrid: View {
  /// The bottom of the card being scanned, per child module (a colour near its lower edge).
  static let stageColour: [Module: UInt32] = [
    .cleanup: 0x4AE790, .protection: 0xFA4EBE, .performance: 0xFAA856, .applications: 0x4CADFC, .clutter: 0x5DDACA,
  ]
  @ReducedMotion private var reduceMotion
  let flow: ModuleFlow
  let scanning: Bool

  var body: some View {
    let t = flow.tiles
    let rows = [Array(t.prefix(3)), Array(t.dropFirst(3))].filter { !$0.isEmpty }
    let activeID = scanning ? t.first { $0.state == .scanning }?.id : nil
    let activeRow = rows.firstIndex { $0.contains { $0.id == activeID } }
    let gap = CardMetrics.gap
    GeometryReader { g in
      let usable = g.size.height - gap * CGFloat(rows.count - 1)
      VStack(spacing: gap) {
        ForEach(rows.indices, id: \.self) { r in
          let share: CGFloat = activeRow == nil || rows.count == 1 ? 1 / CGFloat(rows.count) : (r == activeRow ? 0.7 : 0.3)
          HStack(spacing: gap) {
            ForEach(Array(rows[r].enumerated()), id: \.element.id) { i, x in
              let w = Self.width(row: r, index: i, rows: rows.map(\.count), activeRow: activeRow,
                                 activeIndex: activeRow.flatMap { ar in rows[ar].firstIndex { $0.id == activeID } },
                                 total: g.size.width, gap: gap)
              cell(x).frame(width: w).frame(maxWidth: w == nil ? .infinity : nil)
                .entrance(r * 3 + i, enabled: !scanning)
            }
          }
          .frame(height: usable * share)
        }
      }
    }
    .animation(reduceMotion ? .easeInOut(duration: 0.2) : MotionMetrics.careSwap, value: activeID)
  }

  /// A card's width while one card takes the stage: the stage card is wide and its row-mates are 20 %
  /// of the width. The other row lines up with the stage: under a stage at the left or right edge its split
  /// meets the stage's inner edge, under the middle card it splits in half; when the stage is in the bottom
  /// row, the top row is in thirds and the stage spans two of them. nil: share the row evenly.
  static func width(row r: Int, index i: Int, rows: [Int], activeRow: Int?, activeIndex: Int?, total: CGFloat, gap: CGFloat) -> CGFloat? {
    guard let ar = activeRow, let ai = activeIndex, rows.count == 2 else { return nil }
    let narrow = total * 0.2
    let stage = { (n: Int) in total - (narrow + gap) * CGFloat(n - 1) }
    if r == ar {
      if ar == 0 { return i == ai ? stage(rows[0]) : narrow }
      // Bottom stage: two of the top row's thirds.
      let third = (total - gap * 2) / 3
      return i == ai ? third * 2 + gap : third
    }
    if ar == 0 {
      // Bottom row under a top stage.
      guard rows[1] == 2, rows[0] == 3 else { return nil }
      let lead: CGFloat? = ai == 0 ? stage(3) : ai == 2 ? narrow * 2 + gap : nil
      guard let lead else { return nil }
      return i == 0 ? lead : total - lead - gap
    }
    // Top row over a bottom stage: thirds.
    return rows[0] == 3 ? (total - gap * 2) / 3 : nil
  }

  /// The stage card's wash: the card's colour mixed with a lavender grey that fades out toward the
  /// bottom, over an opacity that climbs from about 8 % at the top to full 94 % of the way down.
  static func stageWash(_ stage: Color) -> [Gradient.Stop] {
    let lavender = Color(hex: 0xA0A0C0)
    return [(0.0, 0.08), (0.13, 0.17), (0.33, 0.45), (0.43, 0.6), (0.635, 0.8), (0.94, 1.0), (1.0, 1.0)].map { f, a in
      Gradient.Stop(color: stage.mix(with: lavender, by: max(0, 1 - f / 0.94)).opacity(a), location: f)
    }
  }

  @ViewBuilder func cell(_ tile: Tile) -> some View {
    let child = Module.allCases.first { $0.title == tile.title } ?? flow.module
    if scanning && tile.state == .scanning {
      // The stage: the child module's verb, its emblem breathing, and the live path, over a vertical wash
      // from the card's glass into the child's colour.
      // A 40 pt medium verb, the emblem about 216 pt across, the line 33 pt above
      // the card's bottom in black at 60 %, over a wash that runs down to the child's vivid colour.
      let stage = Self.stageColour[child].map { Color(hex: $0) } ?? child.theme.glow.mix(with: .white, by: 0.12)
      VStack(spacing: 0) {
        Text(child.scanningTitle).font(.system(size: 40, weight: .medium)).foregroundStyle(.primary)
          .lineLimit(1).minimumScaleFactor(0.6).padding(.top, 24)
        Spacer(minLength: 0)
        Emblem(module: child, size: 167, active: true).frame(height: 220)
        Spacer(minLength: 0)
        // Black at 60 % over the card's wash, the same on every channel.
        LivePath(prefix: child.scanningSubtitle, color: .black.opacity(0.6), style: TypeStyle(size: 15, weight: .regular, lineHeight: 20, letterSpacing: 0)).padding(.bottom, 26)
      }
      .padding(.horizontal, 18)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(LinearGradient(stops: Self.stageWash(stage), startPoint: .top, endPoint: .bottom),
                  in: RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous).strokeBorder(Color.ink(0.18), lineWidth: 1))
      .transition(.opacity)
    } else if flow.skipped.contains(tile.id) {
      VStack(alignment: .leading, spacing: 6) {
        Text(tile.title).font(.system(size: CardMetrics.label, weight: .medium)).softWhite(0.85)
        Spacer()
        Text("Off in Settings").font(.system(size: 20, weight: .medium)).softWhite(0.7)
      }
      .padding(CardMetrics.padding).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .careSurface(child)
    } else {
      CareCard(tile: tile, flow: flow, child: child, scanning: scanning)
    }
  }
}

/// One Quick Check card: checkbox and category at the top left, the child module's emblem
/// bleeding off the top-right corner, the result large at the bottom left with a short caption under it,
/// and a small Review chip at the bottom right. Tiles still waiting show their emblem sunk at the bottom.
struct CareCard: View {
  let tile: Tile
  let flow: ModuleFlow
  let child: Module
  var scanning = false

  var body: some View {
    let stopped = tile.stopped && !scanning
    let ready = tile.state == .ready || isDone || stopped
    GeometryReader { g in
      let art = min(g.size.height * CardMetrics.artScale, g.size.width * 0.75, CardMetrics.artMax)
      ZStack(alignment: .topLeading) {
        if ready {
          // A stopped tool's art turns a light grey at ≈70 % over the card, so the card's purple shows through
          // (#877B9F mid-tones, #C3C6BD highlights on Performance). Checked against
          // the card behind it: the art's body sits ≈105 levels above its card.
          Emblem(module: child, size: art * 0.75)
            .saturation(stopped ? 0 : 1).contrast(stopped ? 0.9 : 1).brightness(stopped ? 0.3 : 0).opacity(stopped ? 0.7 : 1)
            // The art's lowest point about 133 pt below the card's top (Cleanup's disc
            // centred 52 pt down, radius 75); Sweep's sat 33 pt higher.
            .position(x: g.size.width - art * 0.2, y: art * 0.2 + 33)
        } else {
          // Waiting: the art about 260 pt across, its top about 70 pt into the card,
          // centred and cut off by the card's edges.
          // Half opacity keeps the waiting art quiet.
          Emblem(module: child, size: 200).opacity(0.5)
            .position(x: g.size.width / 2, y: 200)
        }
        VStack(alignment: .leading, spacing: 4) {
          // The label sits 19 pt in and 21 pt down, 3 pt left of and above the value's
          // inset (24 pt); the checkbox 16 pt in.
          header.offset(x: -4, y: -3)
          Spacer(minLength: 0)
          if ready {
            // The card states just the result ("No threats"); items to review stay in the manager.
            // AppKit wrapping: a narrow card reads "10.1 GB of / junk", where SwiftUI
            // would balance it as "9.9 GB / of junk".
            AppKitText(text: tile.headline.components(separatedBy: " · ").first ?? tile.headline, style: .semibold32, lineLimit: 2)
              .fixedSize(horizontal: false, vertical: true)
            // The caption's top 42 pt under the value's on every card.
            Text(caption).typeStyle(.regular16).softWhite(0.72).padding(.top, 5)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .padding(.horizontal, 22).padding(.top, 21).padding(.bottom, CardMetrics.padding)
        .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        // The keys sit 12 pt in from the card's right and bottom edges on every card
        // (Review 371–444 × 350–382 on a card ending at 456 × 394), whatever the caption does.
        if ready && !scanning {
          HStack(spacing: 8) {
            if tile.canUndo { ReviewChip(title: "Undo") { flow.undo(tile) } }
            if !tile.isEmpty { ReviewChip(title: "Review") { flow.managerShowsSections = false; flow.managerTile = tile }.accessibilityIdentifier("tile.\(tile.id).review") }
          }
          .padding([.trailing, .bottom], 12)
          .frame(width: g.size.width, height: g.size.height, alignment: .bottomTrailing)
        }
      }
    }
    // A stopped tool's art is grey, so its card takes no colour from it. While a scan runs the other cards are
    // plain glass too.
    .careSurface(child, emblemGlow: (tile.stopped || scanning) ? nil : CareGrid.stageColour[child].map { Color(hex: $0) })
    .managerZoomSource(tile.id)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tile.\(tile.id)")
  }

  var isDone: Bool { tile.isDoneState }

  @ViewBuilder var header: some View {
    if !scanning && tile.hasQuickAction && tile.state == .ready {
      Toggle(isOn: Binding(get: { tile.included }, set: { tile.included = $0 })) {
        Text(tile.title).typeStyle(.medium16).softWhite(Palette.secondaryText).lineLimit(1)
      }
      .toggleStyle(GlassCheckStyle())
      // The 24 pt box at 16.5 pt in and 16 pt down from the card's corner (box 130.5–153.5 ×
      // 180–203 on a card at 114 × 164), the label 11 pt after it.
      .offset(x: -2.5, y: -2)
    } else {
      Text(tile.title).typeStyle(.medium16).softWhite(Palette.secondaryText).lineLimit(1)
    }
  }

  /// "to clean", "to remove", "to run", "to install": what Run would do with the value above.
  var caption: String {
    if isDone { return "done" }
    if tile.stopped { return "stopped" }
    switch tile.action {
    case .runTasks: return "to run"
    case .openApps, .uninstaller: return "to install"
    case .trash, .emptyTrash: return child == .cleanup ? "to clean" : "to remove"
    default: return "to remove"
    }
  }
}
