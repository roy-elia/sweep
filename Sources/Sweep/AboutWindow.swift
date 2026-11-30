import AppKit
import SweepCore
import SwiftUI

/// The About window, 681 × 448 pt:
/// the app's icon, name and version on the left, credits that drift upwards on the right. The name and credits
/// are Sweep's own.
@MainActor enum AboutWindow {
  private static var window: NSWindow?

  static func show() {
    if window == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 681, height: 448),
                       styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
      w.titlebarAppearsTransparent = true
      w.titleVisibility = .hidden
      w.isMovableByWindowBackground = true
      w.isReleasedWhenClosed = false
      w.appearance = NSAppearance(named: .darkAqua)
      w.backgroundColor = NSColor(calibratedWhite: 0.23, alpha: 1)
      w.contentView = NSHostingView(rootView: AboutView())
      // The content runs under the title bar, so the frame itself is 681 × 448.
      w.setFrame(NSRect(x: 0, y: 0, width: 681, height: 448), display: false)
      w.center()
      window = w
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }
}

struct AboutView: View {
  @ReducedMotion private var reduceMotion
  @State private var copied = false

  static var version: String {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
    let build = info?["CFBundleVersion"] as? String
    return build.map { "Version \(short) - (\($0))" } ?? "Version \(short)"
  }

  /// Who and what Sweep is built from: its maker and the sources of its malware signatures.
  static var credits: [(heading: String, names: [String])] {
    [("Made by", [NSFullUserName()]),
     ("Malware signatures", MalwareSource.allCases.map(\.title)),
     ("Built with", ["Swift", "SwiftUI", "Metal"])]
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        // Sweep has no app icon of its own yet: the Quick Check emblem stands in, as on the start screen.
        ModuleListIcon(module: .quickCheck, size: 170)
        Text("Sweep").font(.system(size: 28, weight: .medium)).foregroundStyle(.white).padding(.top, 14)
        HStack(spacing: 8) {
          Text(Self.version).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).textSelection(.enabled)
          Button {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.version, forType: .string)
            copied = true
          } label: { Image(systemName: copied ? "checkmark" : "doc.on.clipboard").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)) }
            .buttonStyle(.plain).help("Copy the version").accessibilityLabel("Copy the version")
        }
        .padding(.top, 34)
      }
      .frame(width: 420)
      Rectangle().fill(.white.opacity(0.12)).frame(width: 1).padding(.vertical, 20)
      CreditsRoll(still: reduceMotion).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(width: 681, height: 448)
  }
}

/// Credits that rise slowly and start again; still when motion is reduced.
private struct CreditsRoll: View {
  let still: Bool
  @State private var start = Date()

  var body: some View {
    GeometryReader { g in
      TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { t in
        let column = VStack(alignment: .leading, spacing: 22) {
          ForEach(AboutView.credits, id: \.heading) { c in
            VStack(alignment: .leading, spacing: 14) {
              Text(c.heading.uppercased()).font(.system(size: 12, weight: .semibold)).tracking(0.8).foregroundStyle(.white.opacity(0.5))
              ForEach(c.names, id: \.self) { Text($0).font(.system(size: 14)).foregroundStyle(.white) }
            }
          }
        }
        // 18 pt a second, from just under the window's middle, wrapping once everything has left the top.
        let travel = g.size.height + 420
        let y = still ? 60 : g.size.height * 0.45 - CGFloat((t.date.timeIntervalSince(start) * 18).truncatingRemainder(dividingBy: Double(travel)))
        column.fixedSize().frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 34).offset(y: y)
      }
    }
    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                 .init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    .accessibilityElement(children: .combine)
  }
}
