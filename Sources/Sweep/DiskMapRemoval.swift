import SwiftUI
import SweepCore

/// What a removal run needs besides its visible state: the Stop flag and the items, for Try Again.
struct DiskMapRemovalJob {
  var flag = CancelFlag()
  var nodes: [SizeNode] = []
  /// The map as it was before the run, so a complete Undo puts it back without rescanning the disk.
  var pathBefore: [SizeNode] = []
  /// Where runs are logged (the self-test points this at a scratch file).
  var log = CleanupLog.standard
}

extension DiskMapModel {
  /// Moves `nodes` to the Trash one at a time, with progress and Stop. Removed items leave the map and every
  /// folder above them shrinks; the run is logged; items that could not be moved stay ticked, with the reason.
  func remove(_ nodes: [SizeNode]) {
    guard !nodes.isEmpty, removal.map({ $0.finished }) ?? true else { return }
    removalJob = DiskMapRemovalJob(flag: CancelFlag(), nodes: nodes, pathBefore: path, log: removalJob.log)
    let flag = removalJob.flag, home = home, log = removalJob.log
    removal = DiskMapRemovalRun(total: nodes.count)
    Task { @MainActor in
      var moved: [Trasher.Moved] = []
      for n in nodes {
        if flag.value { removal?.stopped = true; break }
        let url = n.url
        let r = await Task.detached(priority: .userInitiated) { Trasher(home: home).trash([url]) }.value
        moved += r.moved
        removal?.freed += r.freed
        removal?.removed += r.moved.map(\.original)
        removal?.failures += r.failed.map { DiskMapRemovalRun.Failure(url: $0.0, reason: $0.1) }
        removal?.done += 1
      }
      if !moved.isEmpty { lastMoved = moved }
      let gone = Set(moved.map(\.original))
      if !gone.isEmpty {
        selection.forget(Array(gone))
        path = SizeNode.path(path, removing: gone)
        log.append(LogEntry(module: Module.diskMap.rawValue, tool: "Disk Map",
                                            bytes: removal?.freed ?? 0, items: gone.map(\.path).sorted()))
      }
      removal?.finished = true
      Sounds.play(.scanDone)
    }
  }

  func stopRemoval() { removalJob.flag.cancel() }

  /// Runs again on what failed.
  func retryRemoval() {
    guard let failed = removal?.failures.map(\.url) else { return }
    let again = removalJob.nodes.filter { failed.contains($0.url) }
    removal = nil
    remove(again)
  }

  /// Puts back what the last run moved to the Trash. When everything came back the map returns to where it was;
  /// otherwise the disk is scanned again so the map shows what is really there.
  func undoRemoval() {
    let restored = Trasher(home: home).restore(lastMoved)
    let complete = restored == lastMoved.count && !removalJob.pathBefore.isEmpty
    lastMoved = []
    removal = nil
    if complete { path = removalJob.pathBefore; removalJob.pathBefore = [] } else { scan() }
  }
}

/// "Removing files…" with Stop, then "Removal finished" with what was freed, the failures and their reasons,
/// View Log, Undo, Try Again and See More Items.
struct DiskMapRemovalPanel: View {
  let model: DiskMapModel
  let run: DiskMapRemovalRun
  @State private var showLog = false

  var body: some View {
    VStack(spacing: 16) {
      if !run.finished {
        ProgressView(value: run.fraction).progressViewStyle(.circular).controlSize(.large).tint(.white)
        Text("Removing files…").font(.system(size: 22, weight: .semibold))
        Text("\(run.done) of \(run.total)").font(.system(size: 13)).monospacedDigit().opacity(0.7)
        Button("Stop") { model.stopRemoval() }.buttonStyle(.bordered).accessibilityIdentifier("space.removal.stop")
      } else {
        Image(systemName: run.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
          .font(.system(size: 44)).foregroundStyle(run.failures.isEmpty ? Color(hex: 0x34C759) : Color(hex: 0xFF9500))
          .accessibilityHidden(true)
        Text(run.title).font(.system(size: 22, weight: .semibold)).accessibilityIdentifier("space.removal.title")
        if !run.removed.isEmpty {
          Text("\(ByteFormat.string(run.freed)) moved to the Trash, \(run.removed.count) \(run.removed.count == 1 ? "item" : "items")")
            .font(.system(size: 14)).opacity(0.8)
        }
        if !run.failures.isEmpty {
          ScrollView {
            VStack(alignment: .leading, spacing: 6) {
              ForEach(run.failures, id: \.url) { f in
                VStack(alignment: .leading, spacing: 1) {
                  Text(f.url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                  Text(f.reason).font(.system(size: 12)).opacity(0.7).lineLimit(2)
                }
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxWidth: 380, maxHeight: 140)
          .accessibilityIdentifier("space.removal.failures")
        }
        HStack(spacing: 10) {
          Button("View Log") { showLog = true }.buttonStyle(.bordered)
          if !model.lastMoved.isEmpty { Button("Undo") { model.undoRemoval() }.buttonStyle(.bordered) }
          if !run.failures.isEmpty { Button("Try Again") { model.retryRemoval() }.buttonStyle(.bordered) }
          Button("See More Items") { model.removal = nil }.buttonStyle(.borderedProminent)
            .accessibilityIdentifier("space.removal.done")
        }
      }
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black.opacity(0.55))
    .foregroundStyle(.primary)
    .sheet(isPresented: $showLog) { LogSheet(module: .diskMap, log: .standard) }
  }
}
