import AppKit
import SweepCore
import SwiftUI

/// The window: a native-style sidebar at the left (icon, label and a small trailing status for every module),
/// and the module's screen beside it under a slim toolbar strip that carries the title, Start Over and the
/// one prominent action. The background is the system's own, light or dark.
struct MainView: View {
  @Bindable var model: AppModel
  @ReducedMotion private var reduceMotion
  var systemScheme: ColorScheme = .light

  static let minWidth: CGFloat = 900
  static let minHeight: CGFloat = 620
  /// The title strip's height, for views that reach up into it (sticky headers, sheets).
  static var titleStripHeight: CGFloat { Shell.titleHeight }

  var body: some View {
    HStack(spacing: 0) {
      if !model.sidebarHidden {
        Sidebar(model: model).frame(width: Shell.sidebarWidth)
        Divider()
      }
      // The screen gets exactly its column's size: a review panel with a long list scrolls inside itself
      // instead of making the window taller.
      VStack(spacing: 0) {
        WindowTitleStrip(model: model)
        if !model.fullDiskAccess && !model.accessNoticeDismissed { FullDiskAccessNotice(model: model) }
        GeometryReader { g in
          Group {
            if model.selection == .diskMap { DiskMapModule(model: model.diskMap, scheme: systemScheme) }
            else if model.selection == .myActivity { ActivityView(model: model) }
            else if let flow = model.flows[model.selection] { FlowView(flow: flow, model: model, scheme: systemScheme) }
          }
          .frame(width: g.size.width, height: g.size.height)
          .id(model.selection)
          .transition(.opacity)
        }
      }
      .background(Color(nsColor: .windowBackgroundColor))
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.selection)
    .background(Color(nsColor: .windowBackgroundColor))
    .ignoresSafeArea()
    .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
    .modifier(StopQuestionAlert(flow: model.flows[model.selection]))
  }
}

/// Shown under the title while Sweep has no Full Disk Access: without it macOS hides other apps' containers,
/// the Trash, Mail and Safari, so every scan finds less than it should.
struct FullDiskAccessNotice: View {
  @Bindable var model: AppModel
  static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "lock.shield.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text("Full Disk Access is needed for a complete scan").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Text("Without access, macOS hides app caches, the Trash, and Mail and Safari data, so totals read low. Allow Sweep in System Settings and scan again.")
          .font(.system(size: 12)).softWhite(0.85).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 12)
      ReviewChip(title: "Not Now") { model.accessNoticeDismissed = true }
      ReviewChip(title: "Open Settings", prominent: true) { NSWorkspace.shared.open(Self.settingsURL) }
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .cardSurface(0.3, radius: 14)
    .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 6)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("fullDiskAccessNotice")
  }
}

/// The strip across the top of the content column, level with the traffic lights. Start screens leave the title
/// to the landing's own header; later states show the module's name here, with "Start Over" next to it once
/// results are on screen, and the module's one prominent action (Scan, Stop, Clean) at the trailing edge.
private struct WindowTitleStrip: View {
  @Bindable var model: AppModel
  /// Throwing scan results away asks first.
  @State private var confirmStartOver = false
  private var host = ActionHost.shared

  init(model: AppModel) { self.model = model }

  var body: some View {
    let flow = model.flows[model.selection]
    HStack(spacing: 12) {
      if model.selectionPastStart {
        Text(model.selection.title).font(.system(size: 15, weight: .semibold))
          .accessibilityAddTraits(.isHeader).transition(.opacity)
      }
      if let flow, flow.phase == .results, flow.completion == nil, flow.managerTile == nil, flow.module != .toolkit {
        if flow.cloudMap != nil {
          // Cloud Files' map has Back here, which returns to the cards.
          Button { flow.cloudMap = nil } label: { Label("Back", systemImage: "chevron.left") }
            .buttonStyle(.bordered).controlSize(.regular).accessibilityIdentifier("cloud.back")
        } else {
          Button { confirmStartOver = true } label: { StartOverLabel() }
            .buttonStyle(.bordered).controlSize(.regular).accessibilityIdentifier("flow.startOver")
            .alert("Discard these results and scan again?", isPresented: $confirmStartOver) {
              Button("Cancel", role: .cancel) {}
              Button("Start Over") { flow.startOver() }
            } message: { Text("The current results will be discarded. Scan again to find these items.") }
        }
      }
      if model.selection == .diskMap, model.diskMap.loading == false, model.diskMap.current != nil || model.diskMap.stopped {
        Button { model.diskMap.startOver() } label: { StartOverLabel() }
          .buttonStyle(.bordered).controlSize(.regular).accessibilityIdentifier("space.startOver")
      }
      Spacer(minLength: 12)
      PrimaryActionButton(host: host)
    }
    .padding(.leading, Shell.margin).padding(.trailing, Shell.margin - 4)
    .frame(maxWidth: .infinity).frame(height: Shell.titleHeight)
    .animation(.easeInOut(duration: 0.2), value: model.selectionPastStart)
  }
}

/// Moves a screen vertically by `offset`, fading and blurring it in proportion (blur up to 10 at full offset).
struct BlurSlide: ViewModifier {
  let offset: CGFloat
  func body(content: Content) -> some View {
    let amount = min(abs(offset) / Motion.moduleSlide, 1)
    content.offset(y: offset).opacity(1 - amount).blur(radius: Motion.moduleBlur * amount)
      .environment(\.switchTravel, offset / Motion.moduleSlide)
  }
}

/// How far through a module switch this screen is: 1 as it waits below, −1 once it has left upwards, 0 at rest.
private struct SwitchTravelKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
  var switchTravel: CGFloat {
    get { self[SwitchTravelKey.self] }
    set { self[SwitchTravelKey.self] = newValue }
  }
}

/// A start screen's art and copy travel further than the screen itself during a module switch, and by different
/// amounts (`ModuleIconScreenAnimator`: farOffset 300, nearOffset 240 against the screen's 200): arriving, the art
/// comes 300 pt and the copy 240; leaving, the art goes 240 and the copy 300.
struct SwitchParallax: ViewModifier {
  enum Part { case art, copy }
  let part: Part
  @Environment(\.switchTravel) private var travel
  func body(content: Content) -> some View {
    let far = Motion.iconFarOffset - Motion.moduleSlide, near = Motion.iconNearOffset - Motion.moduleSlide
    let extra = (travel > 0) == (part == .art) ? far : near
    content.offset(y: travel * extra)
  }
}

extension Module {
  /// Toolkit and Activity: about the person's own setup and history, grouped apart from the cleaning modules.
  var isPersonal: Bool { self == .toolkit || self == .myActivity }
}

struct FlowView: View {
  @ReducedMotion private var reduceMotion
  @Bindable var flow: ModuleFlow
  let model: AppModel
  var scheme: ColorScheme = .light

  var body: some View {
    ZStack {
      Group {
      if (flow.phase == .intro || flow.phase == .scanning) && flow.module != .toolkit {
        // One page for start and scan: the cards report their own progress.
        ModuleLanding(flow: flow, model: model).transition(Motion.screenChange)
      } else {
      switch flow.phase {
      case .intro:
        ToolkitView(flow: flow, model: model)
      case .scanning: ScanningStage(flow: flow).transition(Motion.screenChange)
      case .results:
        if flow.module == .toolkit { ToolkitView(flow: flow, model: model).transition(Motion.screenChange) }
        else if flow.interrupted { ScanInterruptedView(flow: flow).transition(Motion.screenChange) }
        else if flow.completion == nil {
          ResultsView(flow: flow, stats: model.stats)
            .transition(reduceMotion ? Motion.screenChange : Motion.resultsRise)
        }
      case .working: WorkingView(flow: flow).transition(Motion.screenChange)
      }
      }
      }
      // The screen under the manager (or a completion) is covered: VoiceOver and other accessibility clients
      // must not reach its cards and buttons, as a pointer cannot. `accessibilityHidden` alone left every button
      // in the tree (`Sweep --ax-probe`, 2026-11-20), so the covered screen collapses to one ignored element.
      .accessibilityElement(children: flow.managerTile != nil || flow.completion != nil ? .ignore : .contain)
      .accessibilityHidden(flow.managerTile != nil || flow.completion != nil)
      .allowsHitTesting(flow.managerTile == nil && flow.completion == nil)
      if let t = flow.managerTile {
        GeometryReader { g in
          // The sheet covers the title line too and stops just short of the body's right and bottom edges.
          let sheet = CGRect(x: 0, y: ManagerMetrics.insetTop - Shell.titleHeight,
                             width: g.size.width - ManagerMetrics.insetTrailing,
                             height: g.size.height + Shell.titleHeight - ManagerMetrics.screenBelowWindow - ManagerMetrics.insetTop - ManagerMetrics.insetBottom)
          let from = ManagerZoom.frames[t.id] ?? sheet.insetBy(dx: sheet.width * 0.3, dy: sheet.height * 0.3)
          Group {
            if ProtectionManagerView.handles(t) { ProtectionManagerView(flow: flow, tile: t, scheme: scheme) }
            else if ClutterReviewView.handles(t) { ClutterReviewView(flow: flow, tile: t, scheme: scheme) }
            else if AppsReviewView.handles(t) { AppsReviewView(flow: flow, tile: t, uninstaller: model.uninstaller, scheme: scheme) }
            else { ModuleReviewView(flow: flow, tile: t, scheme: scheme) }
          }
          .frame(width: sheet.width, height: sheet.height)
          .offset(x: sheet.minX, y: sheet.minY)
          // Grows out of the card that was tapped, its white fading up as it grows (≈0.17 s).
          .transition(reduceMotion ? .opacity : .modifier(active: ZoomFrom(from: from, to: sheet, done: false),
                                                          identity: ZoomFrom(from: from, to: sheet, done: true)))
        }
      }
      if let completion = flow.completion {
        CompletionView(flow: flow, completion: completion)
          .transition(Motion.screenChange)
          // The results screen (and its log sheet) is not on screen behind a completion, so View Log opens here.
          .sheet(isPresented: Binding(get: { flow.showLog }, set: { flow.showLog = $0 })) { LogSheet(module: flow.module, log: flow.log) }
      }
    }
    .animation(reduceMotion ? .easeInOut(duration: 0.2) : Motion.phase, value: flow.phase)
    .animation(reduceMotion ? .easeInOut(duration: 0.2) : MotionMetrics.managerZoom, value: flow.managerTile?.id)
    .coordinateSpace(.named(ManagerZoom.space))
    .animation(Motion.panel(reduced: reduceMotion), value: flow.completion?.id)
    .sheet(item: $flow.quitPrompt) { p in QuitSheet(prompt: p, flow: flow) }
    .alert("Empty the Trash?", isPresented: Binding(get: { flow.confirmEmpty != nil }, set: { if !$0 { flow.confirmEmpty = nil } })) {
      Button("Empty Trash", role: .destructive) { flow.confirmedEmpty() }
      Button("Cancel", role: .cancel) { flow.confirmEmpty = nil }
    } message: { Text("The selected Trash items are deleted for good. Items you left unselected stay. This cannot be undone.") }
  }
}

/// The scan or clean carries on until Stop. Attached to
/// the window's root, so it stays up while the screen under it changes (Quick Check's next card).
struct StopQuestionAlert: ViewModifier {
  let flow: ModuleFlow?
  func body(content: Content) -> some View {
    content
      .onChange(of: flow?.confirmStop) { _, q in
        if let q, let flow { StopQuestionSheet.present(q, flow: flow) }
      }
      // The work ended while the question was up: nothing is left to stop, so it goes.
      .onChange(of: flow?.canStop) { _, can in if can != true { StopQuestionSheet.dismiss() } }
  }
}

/// The stop question as an AppKit sheet: Stop is the default (blue while the
/// window is active), Continue answers Escape.
@MainActor enum StopQuestionSheet {
  private static var shown: NSAlert?

  static func present(_ q: ModuleFlow.StopQuestion, flow: ModuleFlow) {
    guard shown == nil, let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return }
    let work = q == .work
    let a = NSAlert()
    a.messageText = work ? "Stop every task that is running?" : "Stop the scan before it completes?"
    a.informativeText = work ? "Stopping now leaves some items uncleaned and some tasks unfinished."
                             : "Stopping now leaves the results incomplete."
    a.addButton(withTitle: "Stop")
    // Stop is the default key and Continue has no Escape.
    a.addButton(withTitle: work ? "Continue Running" : "Continue Scanning")
    shown = a
    a.beginSheetModal(for: window) { r in
      shown = nil
      if r == .alertFirstButtonReturn { work ? flow.stopWork() : flow.stop() } else { flow.confirmStop = nil }
    }
  }

  static func dismiss() {
    guard let a = shown, let parent = a.window.sheetParent else { return }
    parent.endSheet(a.window, returnCode: .alertSecondButtonReturn)
  }
}

/// Starting a module's scan while another module's runs, as a sheet over Cancel. The words
/// depend on who is scanning:
/// - starting Quick Check: "A scan is already in progress in another
///   module." / "Stop it and run Quick Check?" / Stop That Scan;
/// - while Quick Check scans: "A scan is running in Quick
///   Check." / "Would you like to abort Quick Check scan and continue with <module>." / Abort Quick Check Scan;
/// - starting Mail Files: "...continue with <module>?";
/// - otherwise: "...in another module." / "Stop it?".
@MainActor enum ScanBusySheet {
  static func text(starting: Module, running: Module) -> (message: String, info: String, confirm: String) {
    if running == .quickCheck && starting != .quickCheck {
      return ("A scan is running in Quick Check.",
              "Stop the Quick Check scan and switch to \(starting.title)?", "Abort Quick Check Scan")
    }
    let info = starting == .quickCheck || starting == .emailCleanup
      ? "Stop it and run \(starting.title) instead?" : "Stop it?"
    return ("Another section is already scanning.", info, "Stop That Scan")
  }

  static func present(starting: Module, running: Module, abort: @escaping () -> Void, otherwise: () -> Void) {
    guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }),
          window.attachedSheet == nil else { otherwise(); return }
    let t = text(starting: starting, running: running)
    let a = NSAlert()
    a.messageText = t.message
    a.informativeText = t.info
    a.addButton(withTitle: t.confirm)
    a.addButton(withTitle: "Cancel")
    a.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { abort() } }
  }
}

/// A module scan stopped before any tool found anything: the
/// module's emblem, "Scan stopped", "No results yet." and the main action button as Scan Again.
struct ScanInterruptedView: View {
  let flow: ModuleFlow

  var body: some View {
    CenteredScan(module: flow.module, title: "Scan stopped", subtitle: "No results yet.") {
      PrimaryAction(title: "Scan Again", returnKey: true, module: flow.module, identifier: "flow.scanAgain") { flow.scan() }
    }
  }
}

/// Where each result card sits, so a manager sheet can grow out of the card that opened it. Not observed:
/// it is read only when the sheet appears.
@MainActor enum ManagerZoom {
  nonisolated static let space = "flow"
  static var frames: [String: CGRect] = [:]
}

extension View {
  /// Records this card's frame for the manager's zoom.
  func managerZoomSource(_ id: String) -> some View {
    onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ManagerZoom.space)) } action: { ManagerZoom.frames[id] = $0 }
  }
}

/// Opens a sheet out of a card (`ModuleUI` animates a mask layer's `path`, corner 12):
/// the sheet stays at its own size and place, and a rounded window grows from the card's frame (`from`) to the
/// sheet's (`to`), so the content is uncovered rather than stretched. Both rects are in the flow's zoom space.
struct ZoomFrom: ViewModifier {
  let from: CGRect
  let to: CGRect
  let done: Bool
  func body(content: Content) -> some View {
    content
      // Open, the window is wider than the sheet so its shadow is not cut.
      .mask(RevealRect(rect: done ? to.insetBy(dx: -60, dy: -60) : from, radius: done ? ManagerMetrics.radius + 60 : 12))
      .opacity(done ? 1 : 0)
  }
}

/// A rounded rectangle whose frame and corner animate.
struct RevealRect: Shape {
  var rect: CGRect
  var radius: CGFloat
  var animatableData: AnimatablePair<AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>, CGFloat> {
    get { AnimatablePair(AnimatablePair(AnimatablePair(rect.minX, rect.minY), AnimatablePair(rect.width, rect.height)), radius) }
    set {
      rect = CGRect(x: newValue.first.first.first, y: newValue.first.first.second,
                    width: max(0, newValue.first.second.first), height: max(0, newValue.first.second.second))
      radius = newValue.second
    }
  }
  func path(in _: CGRect) -> Path {
    Path(roundedRect: rect, cornerRadius: min(radius, rect.width / 2, rect.height / 2), style: .continuous)
  }
}

/// The common end screen keeps completion distinct from the result grid: people
/// can inspect remaining items before starting another run, or deliberately leave.
private struct CompletionView: View {
  let flow: ModuleFlow
  let completion: CompletionSummary

  /// The cleaned category's own art beside the amount (System Junk's for Cleanup).
  @ViewBuilder private var completionBadge: some View {
    if let t = flow.tiles.first(where: { $0.isDoneState }) ?? flow.tiles.first {
      TileIcon(tile: t, size: 48) { SymbolBadge(symbol: "trash.fill", theme: flow.module.theme, size: 48) }
    } else {
      SymbolBadge(symbol: "trash.fill", theme: flow.module.theme, size: 48)
    }
  }

  /// The finished-screen wording for the tool that ran (
  /// `*_complete_failure_title`, `*_complete_success_description` and the counted subtitles).
  private var copy: (title: String, failed: String, line: String?, subtitle: String) {
    let n = completion.itemsCleaned
    func count(_ one: String, _ many: String) -> String { n == 1 ? one : "\(n) \(many)" }
    switch completion.toolID ?? "" {
    case "maintenance": return ("Tasks finished", "Tasks did not run", count("1 maintenance task", "maintenance tasks"), "completed successfully")
    case "login": return ("Finished", "Removal did not finish", count("1 login item", "login items"), "successfully removed")
    case "background": return ("Removal finished", "Removal did not finish", count("1 background item", "background items"), "successfully removed")
    case "threats": return ("Removal finished", "Removal did not finish", count("1 malware item", "malware items"), "successfully removed")
    case "permissions": return ("Revoke finished", "Revoke did not finish", count("1 app permission", "application permissions"), "successfully revoked")
    case let id where id.hasPrefix("privacy."): return ("Removal finished", "Removal did not finish", count("1 privacy item", "privacy items"), "successfully removed")
    case "uninstaller", "unused": return ("Finished", "Removal did not finish", n == 1 ? "1 application" : "\(n) applications", "successfully uninstalled")
    case "updates": return ("Everything is current", "Updates did not install", n == 1 ? "1 app update" : "\(n) application updates", "successfully installed")
    case "leftovers": return ("Cleanup finished", "Removal did not finish", n == 1 ? "1 application leftover" : "\(n) application leftovers", "successfully removed")
    default:
      switch flow.module {
      case .cleanup, .quickCheck: return ("Cleanup finished", "Cleanup did not finish", nil, "successfully cleaned")
      case .cloudFiles where !flow.cloudTrashed: return ("Unsync finished", "Unsync did not finish", count("1 cloud item", "cloud items"), "successfully unsynced")
      case .cloudFiles: return ("Removal finished", "Removal did not finish", count("1 cloud item", "cloud items"), "successfully removed")
      default: return ("Removal finished", "Removal did not finish", count("One item", "items"), "successfully removed")
      }
    }
  }

  private var title: String {
    if completion.outcome != .success { return completion.skippedSteps > 0 ? completion.title : copy.failed }
    if flow.module == .quickCheck { return "All clear. Your Mac looks good." }
    return copy.title
  }

  /// The amount line: bytes for cleaning ("1.9 GB of Junk"), a count for everything else.
  private var amountLine: String? {
    if completion.bytesCleaned > 0, flow.module == .cleanup || flow.module == .quickCheck {
      return "\(ByteFormat.string(completion.bytesCleaned)) junk removed"
    }
    if completion.itemsCleaned > 0, let line = copy.line { return line }
    if completion.bytesCleaned > 0 { return "\(ByteFormat.string(completion.bytesCleaned)) of Files" }
    // Ignore left everything chosen: it still says "0 KB of Junk successfully cleaned".
    if completion.leftBehind > 0 {
      return flow.module == .cleanup || flow.module == .quickCheck ? "\(ByteFormat.string(0)) junk removed" : copy.line ?? "0 items"
    }
    return nil
  }

  var body: some View {
    HStack(spacing: 48) {
      // Same columns as the working panel, so the copy does not jump when the run finishes.
      Emblem(module: flow.module, size: 220)
      VStack(alignment: .leading, spacing: 18) {
        // `semibold40` (40 pt Medium).
        Text(title).typeStyle(.semibold40).foregroundStyle(.primary)
          .accessibilityAddTraits(.isHeader)
        if completion.outcome == .success, let amountLine {
          // A 48 pt badge, the amount in `semibold24` and "successfully cleaned" in `semibold16`
          // at secondary white.
          HStack(spacing: 14) {
            completionBadge
            VStack(alignment: .leading, spacing: 2) {
              Text(amountLine).typeStyle(.semibold24).foregroundStyle(.primary)
              Text(copy.subtitle).typeStyle(.semibold16).softWhite(Palette.secondaryText)
            }
          }
        } else {
          HStack(spacing: 14) {
            if completion.outcome == .success {
              Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(.primary)
            } else {
              PackArt(key: "ui.completeFailed", size: 48) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 26)).foregroundStyle(.yellow)
              }
            }
            Text(completion.detail).typeStyle(.semibold16).foregroundStyle(.primary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: 420, alignment: .leading)
        }
      }
      .frame(width: 466, alignment: .leading)
    }
    .padding(40)
    .actionPanel(flow.module)
    .overlay(alignment: .bottom) {
      HStack {
        // "View Log" is bare `semibold14` text; the warning glyph only when something failed or Ignore
        // left files behind.
        Button { flow.showLog = true } label: {
          HStack(spacing: 6) {
            if completion.outcome != .success || completion.leftBehind > 0 { PackArt(key: "ui.viewLogFailed", size: 16) { Image(systemName: "exclamationmark.triangle") } }
            Text("View Log").typeStyle(.semibold14)
          }
          .foregroundStyle(.primary)
        }
          .buttonStyle(.plain).accessibilityIdentifier("flow.viewLog")
        Spacer()
        // Offered whenever findings are left (other tools or unticked items), not only after a failure, so a
        // partial clean keeps the rest of the scan. Performance words it its own way.
        let manageMore = flow.module == .performance && flow.hasRemaining
        if completion.outcome != .success || flow.hasRemaining {
          PanelButton(title: manageMore ? "See More Items" : "Review Remaining") { flow.reviewRemaining() }
        }
        PanelButton(title: "Done", prominent: true) { flow.completeRun() }
      }
      .padding(.leading, 126).padding(.trailing, 124).padding(.bottom, 104)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("flow.completion")
  }
}
