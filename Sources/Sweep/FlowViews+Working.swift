import AppKit
import SweepCore
import SwiftUI

// MARK: Working

/// The large frosted panel the cleaning and finished states share: a light sheen over the module colour.
struct ActionPanel: ViewModifier {
  let module: Module
  /// Insets of the panel (see below), shared with the controls laid over its corners.
  static let inset = EdgeInsets(top: 40, leading: 96, bottom: 78, trailing: 96)
  /// Footer controls (View Log, Done, Stop) sit this far inside the panel's corners.
  static let controlInset: CGFloat = 22
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        shape.fill(LinearGradient(colors: [Color.ink(0.34), Color.ink(0.14), Color.ink(0.08)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing))
          .background(shape.fill(module.theme.glow.opacity(0.18)))
      }
      .overlay(shape.strokeBorder(Color.ink(0.16), lineWidth: 1))
      .shadow(color: .black.opacity(0.22), radius: 30, y: 12)
      // 96 pt in from the rail and from the right, 40 pt under the title line, 78 pt above the body's
      // bottom edge.
      .padding(Self.inset)
  }
}

extension View {
  func actionPanel(_ module: Module) -> some View { modifier(ActionPanel(module: module)) }
}

struct WorkingView: View {
  let flow: ModuleFlow
  var body: some View {
    HStack(spacing: 48) {
      // Emblem ≈230 pt; title 26 pt regular; rows on a 64 pt pitch (34 pt badge + 30 pt gap).
      Emblem(module: flow.module, size: 220).symbolEffect(.bounce, options: .repeating)
      VStack(alignment: .leading, spacing: 30) {
        // `regular32` title, `semibold14` step names and `medium14` sizes; the rows run 460 pt wide.
        Text(flow.workingTitle).typeStyle(.regular32).foregroundStyle(.primary)
          .lineLimit(1).minimumScaleFactor(0.6).padding(.bottom, 2)
        ForEach(flow.steps) { s in
          HStack(spacing: 14) {
            PackArt(key: "group.\(s.title)", size: 34) { SymbolBadge(symbol: flow.module.symbol, theme: flow.module.theme, size: 34) }
            Text(s.title).typeStyle(.semibold14).foregroundStyle(.primary)
            Spacer(minLength: 24)
            Text(s.detail).typeStyle(.medium14).monospacedDigit().softWhite(Palette.secondaryText)
            Group {
              switch s.state {
              // A waiting step is a small grey dot.
              // The pack's `CleanupIndicator*` art (20 pt) when the pack has it.
              case .waiting: PackArt(key: "ui.indicatorWaiting", size: 20) { Circle().fill(Color.ink(0.35)).frame(width: 10, height: 10) }
              case .running: PieProgress(fraction: nil, size: 14)
              case .done: PackArt(key: "ui.indicatorDone", size: 20) { Image(systemName: "checkmark").foregroundStyle(.primary) }
              case .failed: PackArt(key: "ui.indicatorFailed", size: 20) { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
              }
            }
            .frame(width: 20)
          }
          .frame(width: 466)
        }
      }
    }
    .padding(40)
    .actionPanel(flow.module)
    // Stop at the panel's bottom-right while cleaning. It ends after the current group.
    .overlay(alignment: .bottomTrailing) {
      PanelButton(title: flow.stopping ? "Stopping…" : "Stop") { flow.requestStop() }
        .disabled(flow.stopping)
        .accessibilityIdentifier("flow.stopWork")
        .padding(.trailing, ActionPanel.inset.trailing + ActionPanel.controlInset)
        .padding(.bottom, ActionPanel.inset.bottom + ActionPanel.controlInset)
    }
  }
}

/// The action panel's footer keys (Stop, Done, Review Remaining): 38 pt tall, 16 pt side padding, 10 pt
/// corners and a `bold14` label (14 pt Semibold). Done is the white prominent key; the others are ghost keys.
struct PanelButton: View {
  let title: String
  var prominent = false
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).typeStyle(.bold14).foregroundStyle(prominent ? Palette.onAccent : Color.primary)
        .padding(.horizontal, 16).frame(height: 38)
    }
    .buttonStyle(GhostKeyStyle(prominent: prominent, radius: 10))
  }
}

/// The quit step before a clean (the same ApplicationsTerminator as the Uninstaller): each running app
/// with its own Quit button, which turns into Force Quit when the app is still there 5 s after being asked, then
/// Ignore (clean the rest, leave that app's files; also Esc) or Quit All (also Return). There is no Cancel.
struct QuitSheet: View {
  let prompt: QuitPrompt
  let flow: ModuleFlow
  @State private var now = Date()
  /// The live prompt: `prompt` is the copy the sheet was opened with and does not see later quit requests.
  private var live: QuitPrompt { flow.quitPrompt ?? prompt }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(AppTerminator.title).font(.system(size: 15, weight: .semibold))
      Text(AppTerminator.subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      VStack(spacing: 0) {
        ForEach(live.apps, id: \.processIdentifier) { a in
          let asked = live.asked[a.processIdentifier], stuck = live.stuck.contains(a.processIdentifier)
          HStack(spacing: 10) {
            Image(nsImage: a.icon ?? NSImage()).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
              Text(a.localizedName ?? "App").font(.system(size: 13, weight: .semibold)).lineLimit(1)
              if stuck { Text(AppTerminator.cannotQuit).font(.system(size: 11)).foregroundStyle(.red) }
            }
            Spacer()
            if stuck {
              EmptyView()
            } else if let asked, now.timeIntervalSince(asked) >= AppTerminator.grace {
              Button("Force Quit") { flow.forceQuit(a) }
            } else {
              Button("Quit") { flow.quitOne(a) }.disabled(asked != nil)
            }
          }
          .padding(.vertical, 6)
        }
      }
      HStack {
        Spacer()
        Button("Ignore") { flow.ignoreAndContinue() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("quit.ignore")
        Button("Quit All") { flow.quitAndContinue() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 440)
    // Apps quit from elsewhere (the Dock, the app itself) leave the list; the last one carries on.
    .task {
      while !Task.isCancelled && flow.quitPrompt != nil {
        try? await Task.sleep(for: .milliseconds(250))
        flow.dropQuitApps()
        now = Date()
      }
    }
  }
}
