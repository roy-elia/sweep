import SweepCore
import SwiftUI

/// Floating glass bar at the bottom of a review list.
struct ActionBar<Trailing: View>: View {
  let summary: String
  @ViewBuilder var trailing: Trailing
  var body: some View {
    HStack(spacing: 12) {
      Text(summary).font(.callout.monospacedDigit()).foregroundStyle(.primary).lineLimit(1)
      Spacer(minLength: 8)
      trailing
    }
    .padding(.leading, 18).padding(.trailing, 8).frame(height: 44)
    .glassEffect(.regular, in: .capsule)
    .padding(.horizontal, 20).padding(.bottom, 14)
  }
}

/// Result line after moving things to the Trash, with Undo.
struct DoneBanner: View {
  let text: String
  var undo: (() -> Void)?
  var again: (() -> Void)?
  var body: some View {
    VStack(spacing: 14) {
      Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(Palette.accentInk).accessibilityHidden(true)
      Text(text).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
      Text("Removed files stay in the Trash until you empty it.").foregroundStyle(.secondary)
      HStack(spacing: 10) {
        if let undo { Button("Undo", action: undo).accessibilityIdentifier("done.undo") }
        Button("Show Trash") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")) }
        if let again { Button("Scan Again", action: again).accessibilityIdentifier("done.again") }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct SizeText: View {
  let bytes: Int64
  var body: some View { Text(ByteFormat.string(bytes)).monospacedDigit().foregroundStyle(.secondary) }
}

struct FileIcon: View {
  let url: URL
  var size: CGFloat = 20
  var body: some View {
    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: size, height: size).accessibilityHidden(true)
  }
}

/// A reusable item row: checkbox, icon, name, location, size, reveal.
struct ItemRow: View {
  let item: ScanItem
  let isOn: Bool
  var locked = false
  let toggle: () -> Void
  var body: some View {
    HStack(spacing: 10) {
      Toggle("", isOn: Binding(get: { isOn }, set: { _ in toggle() })).labelsHidden().disabled(locked)
        .accessibilityLabel("Select \(item.name)")
      FileIcon(url: item.url)
      VStack(alignment: .leading, spacing: 1) {
        Text(item.name).lineLimit(1).truncationMode(.middle)
        Text(item.note.map { "\($0) · " + item.url.deletingLastPathComponent().path(percentEncoded: false).abbreviatingHome } ?? item.url.deletingLastPathComponent().path(percentEncoded: false).abbreviatingHome)
          .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      }
      Spacer()
      SizeText(bytes: item.size)
      Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: { Image(systemName: "magnifyingglass") }
        .buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show \(item.name) in Finder")
    }
    .contentShape(Rectangle())
  }
}

extension String {
  var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
