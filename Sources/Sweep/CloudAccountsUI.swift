import AppKit
import SweepCore
import SwiftUI

// Cloud Files' start screen: one row per account (radio
// button, the service's icon and name, the account's email, "on this Mac" and "on the web" marks and a "…"
// menu), "Add a Cloud Service" under them, and "Secure connection" under the emblem. Sweep reaches accounts only
// through their folders on this Mac, so the web mark is always off and the web setup is not offered.

struct CloudAccountList: View {
  let home: URL
  @State private var accounts: [CloudAccount] = []
  @State private var selected: String?
  @State private var setup: CloudProvider?
  @State private var problem: CloudProvider?
  /// The problem is that the service's desktop app is installed but not running.
  @State private var notRunning = false
  @State private var loaded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(accounts) { a in row(a) }
      if loaded && accounts.isEmpty {
        // All disconnected, or none found: Add a Cloud Service brings them back or says what is missing.
        Text("No cloud accounts connected.").font(.system(size: 13)).softWhite(Palette.secondaryText)
      }
      addMenu.padding(.top, 22)
    }
    .task { await reload() }
    .sheet(item: $setup) { p in
      CloudSetupSheet(provider: p) { setup = nil; Task { await connect(p) } } cancel: { setup = nil }
    }
    .alert(problem.map { Self.problemTitle($0, notRunning: notRunning) } ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
      if notRunning, let p = problem, let app = Self.installedApp(p) {
        Button("Open \(p.shortTitle)") {
          problem = nil
          NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        }
      }
      Button("Try Again") { if let p = problem { problem = nil; Task { await connect(p) } } }
      Button("Cancel", role: .cancel) { problem = nil }
    } message: {
      Text(problem.map { Self.problemText($0, notRunning: notRunning) } ?? "")
    }
  }

  private func reload() async {
    let h = home
    let found = await Task.detached { CloudAccounts.visible(home: h) }.value
    accounts = found
    selected = CloudAccounts.selected(in: found)?.id
    // Keep the default choice too, so the scan's headline can name the service ("Scanning iCloud storage…").
    if let id = selected { CloudAccounts.select(id) }
    loaded = true
  }

  // MARK: Rows

  private func row(_ a: CloudAccount) -> some View {
    let on = selected == a.id
    return HStack(spacing: 14) {
      Button { pick(a) } label: {
        ZStack {
          Circle().strokeBorder(Color.ink(on ? 0.9 : 0.55), lineWidth: 1.5)
          if on { Circle().fill(.white).padding(4) }
        }
        .frame(width: 16, height: 16)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Scan \(a.provider.shortTitle), \(a.name)")
      .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 5) {
          PackArt(key: "provider.\(a.provider.title)", size: 14) {
            Image(systemName: a.provider == .iCloud ? "icloud.fill" : a.provider.symbol).font(.system(size: 11))
              .foregroundStyle(a.provider == .iCloud ? Color(hex: 0x4A9FD8) : Color.primary)
          }
          Text(a.provider.shortTitle).font(.system(size: 12, weight: .medium)).softWhite(0.75)
        }
        Text(a.name).typeStyle(.semibold14).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: 6)
      mark("laptopcomputer", on: true, a.provider == .iCloud ? "Account is connected through macOS" : "Account is connected through its desktop app")
      mark("cloud.fill", on: false, a.provider == .iCloud ? "Apple does not allow web access to this account" : "Not linked to a web account")
      Menu {
        Button(a.provider == .iCloud ? "Disconnect macOS Account" : "Disconnect Desktop App") { disconnect(a) }
      } label: {
        Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
          .frame(width: 24, height: 24).contentShape(Rectangle())
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("More for \(a.name)")
    }
    .padding(.leading, 14).padding(.trailing, 8)
    .frame(width: 400, height: 56)
    .background(Color.ink(on ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.ink(0.14), lineWidth: 1))
    .contentShape(Rectangle())
    .onTapGesture { pick(a) }
  }

  private func mark(_ symbol: String, on: Bool, _ help: String) -> some View {
    Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.primary.opacity(on ? 0.75 : 0.25))
      .frame(width: 18, height: 18).help(help).accessibilityLabel(help)
  }

  private func pick(_ a: CloudAccount) {
    selected = a.id
    CloudAccounts.select(a.id)
  }

  private func disconnect(_ a: CloudAccount) {
    CloudAccounts.setHidden(a.id, true)
    Task { await reload() }
  }

  // MARK: Add a Cloud Service

  private var addMenu: some View {
    Menu {
      ForEach([CloudProvider.iCloud, .googleDrive, .oneDrive, .dropbox], id: \.self) { p in
        Button(p.shortTitle) { add(p) }
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "plus.circle.fill").font(.system(size: 13))
        Text("Add a Cloud Service").font(.system(size: 13, weight: .semibold))
      }
      .foregroundStyle(.primary)
      .padding(.horizontal, 12).frame(height: 32)
      .background(Color.ink(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.ink(0.14), lineWidth: 1))
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .accessibilityIdentifier("cloud.add")
  }

  /// iCloud connects through Apple; the others first ask which setup ("Select Google Drive Setup").
  private func add(_ p: CloudProvider) {
    if p == .iCloud { Task { await connect(p) } } else { setup = p }
  }

  /// Brings back the service's accounts found on this Mac, or says what is missing.
  private func connect(_ p: CloudProvider) async {
    let h = home
    let all = await Task.detached { CloudLocator(home: h).accounts() }.value
    let mine = all.filter { $0.provider == p }
    guard let first = mine.first else { notRunning = false; problem = p; return }
    // Without its desktop app running the service's folder is not kept in sync ("DriveFS app not
    // running", "OneDrive application is not running."). Only checked on the real home (not the self-test's).
    if h == FileManager.default.homeDirectoryForCurrentUser, Self.installedApp(p) != nil, !Self.isRunning(p) {
      notRunning = true; problem = p; return
    }
    for a in mine { CloudAccounts.setHidden(a.id, false) }
    CloudAccounts.select(first.id)
    await reload()
  }

  static func problemTitle(_ p: CloudProvider, notRunning: Bool = false) -> String {
    if notRunning { return "\(p.shortTitle) desktop app isn't running" }
    return p == .iCloud ? "iCloud Drive is switched off" : "\(p.shortTitle) app not found"
  }

  static func problemText(_ p: CloudProvider, notRunning: Bool = false) -> String {
    if notRunning { return "\(p.shortTitle) must be running. Start its desktop app and retry." }
    return p == .iCloud ? "iCloud Drive must be switched on under System Settings. Retry afterwards."
      : "\(p.shortTitle) needs its desktop app installed and signed in. Retry afterwards."
  }

  /// The desktop apps that keep each service's folder in sync (direct-download and App Store builds).
  static func desktopAppIDs(_ p: CloudProvider) -> [String] {
    switch p {
    case .googleDrive: ["com.google.drivefs"]
    case .oneDrive: ["com.microsoft.OneDrive", "com.microsoft.OneDrive-mac"]
    case .dropbox: ["com.getdropbox.dropbox"]
    case .box: ["com.box.desktop"]
    case .iCloud, .other: []
    }
  }

  static func installedApp(_ p: CloudProvider) -> URL? {
    desktopAppIDs(p).lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
  }

  static func isRunning(_ p: CloudProvider) -> Bool {
    let ids = Set(desktopAppIDs(p))
    return NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier.map(ids.contains) ?? false }
  }
}

extension CloudProvider: Identifiable {
  public var id: String { rawValue }
}

/// "Select Google Drive Setup": through the desktop app (what Sweep can do) or the web (not offered).
struct CloudSetupSheet: View {
  let provider: CloudProvider
  let proceed: () -> Void
  let cancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Select \(provider.shortTitle) Setup").font(.system(size: 18, weight: .semibold))
      option("\(provider.shortTitle) via desktop app",
             "Choose this if you manage this service's files with its desktop app.", on: true)
      option("\(provider.shortTitle) via web app",
             "Sweep only handles cloud files already on this Mac and never signs in to web accounts.", on: false)
        .opacity(0.45)
      HStack {
        Spacer()
        Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
        Button("Continue", action: proceed).keyboardShortcut(.defaultAction)
      }
    }
    .padding(24)
    .frame(width: 440)
  }

  private func option(_ title: String, _ text: String, on: Bool) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.system(size: 15)).foregroundStyle(on ? Color.accentColor : .secondary)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.system(size: 14, weight: .semibold))
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(on ? 1 : 0.4)))
  }
}

/// "Secure connection ⓘ" under Cloud Files' emblem.
struct CloudSecureNote: View {
  @State private var info = false
  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "checkmark.shield.fill").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.8))
      Text("Secure connection").font(.system(size: 13, weight: .medium)).softWhite(0.75)
      Button { info.toggle() } label: {
        Image(systemName: "info.circle.fill").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.55))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("About the secure connection")
      .popover(isPresented: $info, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Secure connection").font(.system(size: 13, weight: .semibold))
          Text("Sweep reads only the names and sizes of the cloud files on this Mac. It never opens your files and sends nothing anywhere.")
            .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(width: 260)
      }
    }
    .fixedSize()
  }
}
