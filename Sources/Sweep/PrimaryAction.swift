import SwiftUI

/// The one prominent action of the screen on view (Scan, Stop, Run, Clean). A screen declares it with
/// `PrimaryAction`, an empty view in its layout; `ActionHost` relays it to the toolbar strip at the top
/// right of the window, which draws it as a standard prominent button.
@MainActor @Observable
final class ActionHost {
  static let shared = ActionHost()

  struct Slot: Equatable {
    var token: UUID
    var title: String
    var progress: Double?
    var spinning: Bool
    var module: Module?
    var hidden: Bool
    var identifier: String?
  }

  private(set) var slot: Slot?
  /// Something covers the whole window (the first-run pages): no action shows.
  var covered = false
  @ObservationIgnored private(set) var action: () -> Void = {}

  func show(_ s: Slot, action: @escaping () -> Void) { slot = s; self.action = action }
  func update(_ s: Slot, action: @escaping () -> Void) {
    guard slot?.token == s.token else { return }
    slot = s; self.action = action
  }
  func remove(_ token: UUID) { if slot?.token == token { slot = nil } }
}

/// Declares the screen's prominent action. Occupies no space; Return triggers it when `returnKey` is set
/// (only Scan and a scan's Stop, which asks first: a stray Return must never start a clean).
struct PrimaryAction: View {
  let title: String
  var progress: Double?
  var spinning = false
  var returnKey = false
  /// The module whose tint the progress ring takes.
  var module: Module? = nil
  /// Declared but not shown (under an open manager).
  var hidden = false
  var identifier: String? = nil
  let action: () -> Void
  @State private var token = UUID()

  private var config: ActionHost.Slot {
    ActionHost.Slot(token: token, title: title, progress: progress, spinning: spinning, module: module, hidden: hidden, identifier: identifier)
  }

  var body: some View {
    ZStack {
      if returnKey && !hidden {
        Button("", action: action).keyboardShortcut(.defaultAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
      }
    }
    .frame(width: 0, height: 0)
    .onAppear { ActionHost.shared.show(config, action: action) }
    .onChange(of: config) { _, c in ActionHost.shared.update(c, action: action) }
    .onDisappear { ActionHost.shared.remove(token) }
    .accessibilityHidden(true)
  }
}

/// The toolbar strip's button: `.borderedProminent` in the Sweep accent; a running scan's Stop is a plain
/// bordered button with a small progress ring beside it.
struct PrimaryActionButton: View {
  let host: ActionHost

  var body: some View {
    if let s = host.slot, !s.hidden, !host.covered {
      HStack(spacing: 10) {
        if s.spinning {
          if let p = s.progress {
            ProgressView(value: min(max(p, 0), 1)).progressViewStyle(.circular).controlSize(.small)
          } else {
            ProgressView().controlSize(.small)
          }
        }
        if s.spinning {
          Button(s.title) { host.action() }.buttonStyle(.bordered).controlSize(.large)
            .accessibilityIdentifier(s.identifier ?? "flow.stop")
        } else {
          Button(s.title) { host.action() }.buttonStyle(ProminentCapsuleStyle())
            .accessibilityIdentifier(s.identifier ?? "flow.run")
        }
      }
      .id(s.token)
      .transition(.opacity)
    }
  }
}

/// The prominent button: accent fill, capsule, keeps its colour when the window is in the background.
struct ProminentCapsuleStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(Palette.onAccent)
      .padding(.horizontal, 20).frame(minWidth: 72, minHeight: 32)
      .background(Palette.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
      .opacity(enabled ? 1 : 0.45)
      .contentShape(Capsule())
  }
}
