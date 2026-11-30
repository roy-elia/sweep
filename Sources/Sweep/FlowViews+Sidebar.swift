import AppKit
import SweepCore
import SwiftUI

/// The module list: a standard source-list sidebar on the system's sidebar material. Rows carry the module's
/// icon in its own tint, its name, and a small trailing badge (progress, a count of tools with findings, or a
/// check). Modules are grouped by what they do.
struct Sidebar: View {
  @Bindable var model: AppModel

  struct Group: Identifiable {
    let title: String
    let modules: [Module]
    var id: String { title }
  }

  static let groups: [Group] = [
    Group(title: "Care", modules: [.quickCheck, .cleanup, .protection, .performance, .applications]),
    Group(title: "Files", modules: [.clutter, .diskMap, .cloudFiles]),
    Group(title: "Tools", modules: [.toolkit, .myActivity]),
  ]
  /// Every module in sidebar order.
  static let order: [Module] = groups.flatMap(\.modules)

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        ForEach(Self.groups) { g in
          VStack(alignment: .leading, spacing: 2) {
            Text(g.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
              .padding(.horizontal, 10).padding(.bottom, 2)
            ForEach(g.modules) { row($0) }
          }
        }
      }
      .padding(.horizontal, 10).padding(.top, 52).padding(.bottom, 16)
    }
    .background(SidebarMaterial())
  }

  private func row(_ m: Module) -> some View {
    let flow = model.flows[m]
    let status: RailStatus = m == .diskMap
      ? (model.diskMap.loading ? .working(fraction: model.diskMap.progress) : model.diskMap.stopped ? .done : .none)
      : m == .myActivity || m == .toolkit ? .none : RailStatus.of(flow)
    let count = flow?.tiles.filter { !$0.isEmpty }.count ?? 0
    return SidebarRow(module: m, selected: model.selection == m, status: status, count: count) { model.navigate(to: m) }
  }
}

/// The system sidebar material behind the list.
private struct SidebarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .sidebar
    v.blendingMode = .behindWindow
    v.state = .followsWindowActiveState
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

private struct SidebarRow: View {
  let module: Module
  let selected: Bool
  let status: RailStatus
  let count: Int
  let select: () -> Void
  @State private var hovered = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Button {
      guard !selected else { return }
      select()
    } label: {
      HStack(spacing: 9) {
        Image(systemName: module.symbol).font(.system(size: 14, weight: .medium))
          .foregroundStyle(module.theme.accent).frame(width: 22)
        Text(module.title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
        Spacer(minLength: 4)
        if module == .toolkit {
          Text("New").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.accentInk)
            .padding(.horizontal, 6).frame(height: 16).background(Palette.accentWash, in: Capsule())
        }
        RailBadge(status: status, module: module, count: count)
      }
      .padding(.horizontal, 10).frame(height: 30)
      .background(selected ? Color.primary.opacity(0.10) : hovered ? Color.primary.opacity(0.05) : .clear, in: shape)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .accessibilityLabel(module.title)
    .accessibilityValue(status.accessibilityValue)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("rail.\(module.rawValue)")
  }
}
