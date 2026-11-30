import AppKit
import SwiftUI

/// The ApplicationsTerminator: before apps are uninstalled or reset, the ones still running are
/// listed so the person can quit them (or force quit one that will not quit) or go on without quitting.
/// When every listed app has quit, by any means, the action carries on by itself.
@MainActor @Observable
final class AppTerminator {
  // Copy for the ApplicationsTerminator prompt.
  static let title = "Some apps need to be quit first."
  static let subtitle = "Quit these apps so their files can be cleaned:"
  static let cannotQuit = "Won't quit"
  /// How long an app gets to quit politely before its row offers Force Quit (5.0 s).
  static let grace: TimeInterval = 5

  struct Entry: Identifiable {
    let bundleID: String
    let name: String
    let url: URL?
    var instances: [NSRunningApplication]
    /// Asked to quit and still running after the grace period: offer Force Quit.
    var refused = false
    /// Asked to quit, within the grace period: the row waits.
    var quitting = false
    /// Force Quit was tried and failed: "Won't quit", with nothing more offered.
    var stuck = false
    var id: String { bundleID }
    var running: Bool { instances.contains { !$0.isTerminated } }
  }

  var entries: [Entry] = []
  /// Apps left running when the person chose Ignore: they are not uninstalled or reset (the task fails).
  private(set) var skipped: Set<String> = []
  private var proceed: (() -> Void)?

  var isPresented: Bool { !entries.isEmpty }

  /// Running instances of `bundleIDs`, grouped per app (`MultiInstancesRunningApplication`).
  static func running(_ bundleIDs: [String], lookup: (String) -> [NSRunningApplication] = NSRunningApplication.runningApplications(withBundleIdentifier:)) -> [Entry] {
    var seen = Set<String>()
    return bundleIDs.compactMap { id in
      guard !id.isEmpty, seen.insert(id).inserted else { return nil }
      let live = lookup(id).filter { !$0.isTerminated }
      guard let first = live.first else { return nil }
      return Entry(bundleID: id, name: first.localizedName ?? id, url: first.bundleURL, instances: live)
    }
  }

  /// Runs `action` at once when none of the apps is running; otherwise lists them and runs it once they
  /// have all quit, or when the person chooses Ignore and Continue.
  func gate(_ bundleIDs: [String], then action: @escaping () -> Void) {
    let list = Self.running(bundleIDs)
    skipped = []
    guard !list.isEmpty else { action(); return }
    entries = list
    proceed = action
  }

  private func isRunning(_ id: String) -> Bool { entries.first { $0.id == id }?.running ?? false }

  func quit(_ id: String) async { await quit([id]) }

  func quitAll() async { await quit(entries.filter { !$0.refused && !$0.quitting && !$0.stuck }.map(\.id)) }

  /// A polite quit. An app still running after the grace period gets Force Quit on its row; nothing is forced
  /// without the person's click, and there is no overall time limit.
  private func quit(_ ids: [String]) async {
    for j in entries.indices where ids.contains(entries[j].id) { entries[j].quitting = true; entries[j].instances.forEach { $0.terminate() } }
    let until = Date().addingTimeInterval(Self.grace)
    while Date() < until && ids.contains(where: isRunning) { try? await Task.sleep(for: .milliseconds(100)) }
    for j in entries.indices where ids.contains(entries[j].id) { entries[j].quitting = false; if entries[j].running { entries[j].refused = true } }
    refresh()
  }

  func forceQuit(_ id: String) async {
    let forced = entries.first { $0.id == id }?.instances.filter { !$0.isTerminated }.allSatisfy { $0.forceTerminate() } ?? true
    for _ in 0..<20 where isRunning(id) { try? await Task.sleep(for: .milliseconds(100)) }
    if !forced, let j = entries.firstIndex(where: { $0.id == id }), entries[j].running { entries[j].stuck = true }
    refresh()
  }

  /// Drops apps that have quit; when none is left, carries on.
  func refresh() {
    entries.removeAll { !$0.running }
    if entries.isEmpty { finish(go: true) }
  }

  /// Ignore (also Esc): the action goes on for the apps that did quit; the ones still running are left alone.
  func ignoreAndContinue() { skipped = Set(entries.filter(\.running).map(\.id)); finish(go: true) }
  func cancel() { finish(go: false) }

  private func finish(go: Bool) {
    let action = proceed
    proceed = nil
    entries = []
    if go { action?() }
  }
}

struct AppTerminatorSheet: View {
  @Bindable var terminator: AppTerminator

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(AppTerminator.title).font(.system(size: 15, weight: .semibold))
      Text(AppTerminator.subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      VStack(spacing: 0) {
        ForEach(terminator.entries) { e in
          HStack(spacing: 10) {
            if let url = e.url { FileIcon(url: url, size: 32) }
            VStack(alignment: .leading, spacing: 2) {
              Text(e.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
              if e.stuck { Text(AppTerminator.cannotQuit).font(.system(size: 11)).foregroundStyle(.red) }
            }
            Spacer()
            if e.stuck {
              EmptyView()
            } else if e.refused {
              Button("Force Quit") { Task { await terminator.forceQuit(e.id) } }
            } else {
              Button("Quit") { Task { await terminator.quit(e.id) } }.disabled(e.quitting)
            }
          }
          .padding(.vertical, 6)
        }
      }
      HStack {
        Spacer()
        Button("Ignore") { terminator.ignoreAndContinue() }.keyboardShortcut(.cancelAction)
        Button("Quit All") { Task { await terminator.quitAll() } }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 440)
    // Apps quit from elsewhere (the Dock, the app itself) leave the list; the last one carries on.
    .task {
      while !Task.isCancelled && terminator.isPresented {
        try? await Task.sleep(for: .milliseconds(500))
        terminator.refresh()
      }
    }
  }
}
