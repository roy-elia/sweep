import SweepCore
import SwiftUI

/// The first-run pages: the name at the top,
/// art on the left, a 44 pt title and a few lines on the right, Quit at the bottom left and the way on at the
/// bottom right. The content is Sweep's own: it has no account and no terms to accept, so the privacy page says
/// what Sweep does with your data instead of asking for a tick, and the second page deals with Full Disk Access.
struct OnboardingView: View {
  @Bindable var model: AppModel
  /// The page shown first (snapshots render each page).
  var start = Page.privacy
  let done: () -> Void
  @State private var page: Page?
  @ReducedMotion private var reduceMotion

  enum Page { case privacy, access }
  static let doneKey = "onboardingDone"

  private var current: Page { page ?? start }

  var body: some View {
    ZStack {
      // Near-black neutral with a faint teal light at the corners.
      Color(hex: 0x1C1C1E)
      RadialGradient(colors: [Color(hex: 0x0FA58C).opacity(0.22), .clear], center: .topTrailing, startRadius: 0, endRadius: 700)
      RadialGradient(colors: [Color(hex: 0x2CC5AB).opacity(0.10), .clear], center: .bottomLeading, startRadius: 0, endRadius: 600)
      GeometryReader { g in
        let w = g.size.width, h = g.size.height
        Text("Sweep").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
          .position(x: w / 2, y: 46)
        art.frame(width: 320, height: 380).position(x: w * 0.26, y: h * 0.5)
        VStack(alignment: .leading, spacing: 26) {
          Text(title).typeStyle(.regular44).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
          Text(text).font(.system(size: 14)).lineSpacing(5).foregroundStyle(.white.opacity(0.8))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 420, alignment: .leading)
        .position(x: w * 0.5 + 210, y: h * 0.47)
        Button("Quit") { NSApp.terminate(nil) }
          .buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
          .position(x: 52, y: h - 49)
        HStack(spacing: 12) {
          if current == .access, !model.fullDiskAccess {
            Button("Not Now") { finish() }
              .buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
              .padding(.trailing, 6).accessibilityIdentifier("onboarding.skip")
          }
          Button(action: next) {
            Text(nextTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
              .padding(.horizontal, 16).frame(height: 40)
              .background(ManagerColor.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          }
          .buttonStyle(.plain).keyboardShortcut(.defaultAction).accessibilityIdentifier("onboarding.next")
        }
        .frame(width: 400, alignment: .trailing)
        .position(x: w - 30 - 200, y: h - 49)
      }
    }
        .onAppear { model.refreshFullDiskAccess() }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: current)
  }

  private var title: String {
    switch current {
    case .privacy: "About Your Privacy"
    case .access: model.fullDiskAccess ? "Full Disk Access\nGranted!" : "Allow Full Disk\nAccess"
    }
  }

  private var text: String {
    switch current {
    case .privacy:
      "Sweep works on this Mac only. It has no account, shows no ads and sends nothing about you or your files anywhere. Malware signature lists are downloaded from their publishers; nothing is uploaded. Everything Sweep removes goes to the Trash first, so you can put it back."
    case .access:
      model.fullDiskAccess
        ? "Full Disk Access lets Sweep clean deeper and report storage more accurately."
        : "Without it, Sweep cannot read other apps’ data, Mail, Safari or the Trash, so scans find less. Turn Sweep on under Privacy & Security → Full Disk Access, then come back."
    }
  }

  private var nextTitle: String {
    switch current {
    case .privacy: "Next"
    case .access: model.fullDiskAccess ? "Begin" : "Open System Settings"
    }
  }

  private func next() {
    switch current {
    case .privacy: page = .access
    case .access:
      if model.fullDiskAccess { finish() } else {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
      }
    }
  }

  private func finish() {
    UserDefaults.standard.set(true, forKey: Self.doneKey)
    done()
  }

  /// Sweep's own art: a glass tile with a symbol and a check, in the pages' violet.
  @ViewBuilder private var art: some View {
    let symbol = current == .privacy ? "doc.text.fill" : "externaldrive.fill"
    ZStack {
      if current == .access {
        VStack(spacing: 10) {
          chip("Turn on full protection")
          HStack(spacing: 12) { chip("Find more junk"); chip("Find large and duplicate files") }
        }
        .offset(y: -150)
      }
      RoundedRectangle(cornerRadius: 44, style: .continuous)
        .fill(LinearGradient(colors: [Color(hex: 0x3FD1B7), Color(hex: 0x0FA58C), Color(hex: 0x087C69)], startPoint: .top, endPoint: .bottom))
        .overlay(RoundedRectangle(cornerRadius: 44, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 1.5))
        .frame(width: 210, height: current == .privacy ? 260 : 190)
        .shadow(color: Color(hex: 0x0FA58C).opacity(0.35), radius: 40)
        .overlay { Image(systemName: symbol).font(.system(size: 84, weight: .regular)).foregroundStyle(.white.opacity(0.9)) }
        .offset(y: current == .access ? 40 : 0)
      Image(systemName: "checkmark.circle.fill").font(.system(size: 78))
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, current == .access && model.fullDiskAccess ? Color(hex: 0x4CC96B) : Color(hex: 0x0FA58C))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .offset(x: 84, y: current == .access ? -30 : 96)
        .opacity(current == .access && !model.fullDiskAccess ? 0 : 1)
    }
    .accessibilityHidden(true)
  }

  private func chip(_ t: String) -> some View {
    Text(t).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
      .padding(.horizontal, 13).frame(height: 33)
      .background(.white.opacity(0.14), in: Capsule())
      .overlay(Capsule().strokeBorder(.white.opacity(0.4), lineWidth: 1))
  }
}
