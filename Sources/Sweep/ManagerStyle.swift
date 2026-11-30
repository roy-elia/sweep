import SwiftUI

/// The "Manager" look, shared by every review panel: a raised sheet on the neutral window, a centred title,
/// and the Sweep accent for values, selection and the one primary action. Colours follow light and dark.
enum ManagerColor {
  /// The accent as a solid fill, and as text, chevrons and checkboxes on the sheet.
  static let pink = Palette.accent
  static let magenta = Palette.accent
  static let accent = Palette.accentInk
  static let ink = Color.primary
  static let secondary = Color.primary.opacity(0.62)
  static let panel = Palette.card
  /// Light grey of the footer bar and quiet controls.
  static let well = Palette.well
  static let separator = Palette.hairline
  static let checkOff = Color.primary.opacity(0.28)
  /// Wash behind the selected category row.
  static let selection = LinearGradient(colors: [Palette.accentWash, Palette.accentWash], startPoint: .leading, endPoint: .trailing)
  static let gradient = LinearGradient(colors: [Palette.accent, Palette.accent], startPoint: .top, endPoint: .bottom)
  /// Footer bar grey.
  static let footer = Palette.well
  /// Live managers: the selected category or set row's flat wash, and the grey of unselected labels and descriptions.
  static let wash = Palette.accentWash
  static let quiet = Color.primary.opacity(0.6)
}

/// The manager sheet: 12 pt corners, a soft shadow, the accent tint.
struct ManagerChrome: ViewModifier {
  let module: Module

  func body(content: Content) -> some View {
    content
      .foregroundStyle(ManagerColor.ink)
      .background(ManagerColor.panel)
      .clipShape(RoundedRectangle(cornerRadius: ManagerMetrics.radius, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: ManagerMetrics.radius, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
      .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
      .tint(Palette.accent)
  }
}

extension View {
  /// The light manager sheet. Visual only: data, keyboard and actions are unchanged.
  func sweepManagerChrome(module: Module) -> some View { modifier(ManagerChrome(module: module)) }

  /// The selected category row: lilac-pink rounded wash; unselected rows stay clear.
  func managerRowBackground(_ selected: Bool) -> some View {
    background {
      if selected { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ManagerColor.selection) }
    }
  }

  /// A full-width, clickable category row with the manager selection look.
  func managerSelectableRow(_ selected: Bool, action: @escaping () -> Void) -> some View {
    // 38 pt icon + 2 × 13 pt: the 64 pt category rows.
    padding(.horizontal, 14).padding(.vertical, 13)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .managerRowBackground(selected)
      .onTapGesture(perform: action)
      .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction(.default, action)
  }

  /// Arrow keys move through a custom selection column, as they did in the native list it replaces.
  func managerArrowKeys<ID: Equatable>(_ ids: [ID], current: ID?, select: @escaping (ID) -> Void) -> some View {
    focusable()
      .focusEffectDisabled()
      .onMoveCommand { dir in
        guard !ids.isEmpty else { return }
        let i = current.flatMap { ids.firstIndex(of: $0) } ?? -1
        switch dir {
        case .up: select(ids[max(0, i - 1)])
        case .down: select(ids[min(ids.count - 1, i + 1)])
        default: break
        }
      }
  }

  /// Thin row separator inset past the checkbox and icon.
  func managerSeparator(leading: CGFloat = 0) -> some View {
    overlay(alignment: .bottom) { ManagerColor.separator.frame(height: 1).padding(.leading, leading) }
  }
}

/// "‹ Back" on a light grey rounded key.
struct ManagerBackButton: View {
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      // Plain: a pink chevron and "Back" in 15 pt, no key behind them.
      HStack(spacing: 8) {
        Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold)).foregroundStyle(ManagerColor.accent)
        Text("Back").font(.system(size: ManagerMetrics.backSize, weight: .regular)).foregroundStyle(ManagerColor.ink)
      }
      .padding(.horizontal, 6).frame(height: 30)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Back")
  }
}

/// Header row: Back on the left, the bold title centred, search and sort on the right.
struct ManagerHeader<Trailing: View>: View {
  let title: String
  let back: () -> Void
  @ViewBuilder var trailing: Trailing

  var body: some View {
    ZStack {
      // Centred on the sheet itself, not on what is left between the uneven side paddings.
      Text(title).font(.system(size: ManagerMetrics.title, weight: .medium)).foregroundStyle(ManagerColor.ink)
        .accessibilityAddTraits(.isHeader)
      HStack(spacing: 27) {
        ManagerBackButton(action: back)
          .keyboardShortcut(.cancelAction).accessibilityIdentifier("manager.back")
        Spacer()
        trailing
      }
      // Live: the Sort menu's chevron ends 30 pt from the sheet's right edge; search sits 31 pt before "Sort by:".
      .padding(.leading, 22).padding(.trailing, 30)
    }
    .frame(height: ManagerMetrics.header)
    .overlay(alignment: .bottom) { Color.black.opacity(0.06).frame(height: 1).shadow(color: .black.opacity(0.06), radius: 2, y: 1) }
  }
}

/// Search: a pink magnifier alone until clicked (or ⌘F), then a field that folds
/// back to the icon when it loses focus empty.
struct ManagerSearchField: View {
  @Binding var text: String
  var width: CGFloat = 150
  @State private var open = false
  @FocusState private var focused: Bool
  var body: some View {
    let expanded = open || !text.isEmpty
    HStack(spacing: 5) {
      Button {
        open = true; focused = true
      } label: {
        Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(ManagerColor.accent)
          .frame(width: 22, height: 26).contentShape(Rectangle())
      }
      .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
      .accessibilityLabel("Search")
      if expanded {
        TextField("Search", text: $text).textFieldStyle(.plain).font(.system(size: 13))
          .focused($focused)
          .onSubmit { if text.isEmpty { open = false } }
          .onChange(of: focused) { _, f in if !f && text.isEmpty { open = false } }
          .onExitCommand { text = ""; open = false }
          .accessibilityIdentifier("manager.search")
          .transition(.opacity)
      }
    }
    .padding(.horizontal, expanded ? 6 : 0).frame(width: expanded ? width : 22, height: 26)
    .background(ManagerColor.well.opacity(expanded ? 1 : 0), in: Capsule())
    .animation(.easeOut(duration: 0.18), value: expanded)
  }
}

/// "Sort by: Size ⌄" with the value in pink.
struct ManagerSortMenu<S: Hashable & CaseIterable & RawRepresentable>: View where S.RawValue == String, S.AllCases: RandomAccessCollection {
  @Binding var selection: S
  var title: (S) -> String = { $0.rawValue }
  var body: some View {
    Menu {
      Picker("Sort by", selection: $selection) { ForEach(Array(S.allCases), id: \.self) { Text(title($0)).tag($0) } }
        .pickerStyle(.inline).labelsHidden()
    } label: {
      ManagerValueLabel(name: "Sort by:", value: title(selection))
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .accessibilityLabel("Sort by")
    .accessibilityValue(title(selection))
  }
}

/// "Name: Value ⌄", name dark and value pink.
struct ManagerValueLabel: View {
  let name: String
  let value: String
  var body: some View {
    HStack(spacing: 4) {
      Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(ManagerColor.ink)
      Text(value).font(.system(size: 14, weight: .medium)).foregroundStyle(ManagerColor.accent)
      Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(ManagerColor.accent)
    }
    .contentShape(Rectangle())
  }
}

/// "Select: All ⌄": the menu shows the current state and offers All / None (and any extra choices).
struct ManagerSelectMenu<Content: View>: View {
  var value: String = "All"
  @ViewBuilder var content: Content
  var body: some View {
    Menu { content } label: { ManagerValueLabel(name: "Select:", value: value) }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Select")
      .accessibilityValue(value)
  }
}

extension CheckBox.State {
  /// The word the Select menu shows for this state.
  var selectWord: String { self == .on ? "All" : self == .mixed ? "Some" : "None" }
}

/// Managers' category column: 258 pt wide, text rows 40 pt tall on a 46 pt pitch, 11 pt in,
/// the first centred 45 pt under the header, the selected one on a flat #E6E3EE wash.
struct ManagerCategoryList<ID: Hashable>: View {
  static var width: CGFloat { 258 }
  let rows: [(id: ID, title: String)]
  let current: ID?
  let pick: (ID) -> Void
  var help: (ID) -> String? = { _ in nil }
  var identifier: (ID) -> String = { "manager.section.\($0)" }

  var body: some View {
    ScrollView {
      VStack(spacing: 6) {
        ForEach(rows, id: \.id) { r in
          let on = r.id == current
          Text(r.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
            .foregroundStyle(on ? ManagerColor.ink : ManagerColor.quiet)
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(on ? ManagerColor.wash : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { pick(r.id) }
            .help(help(r.id) ?? r.title)
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default) { pick(r.id) }
            .accessibilityIdentifier(identifier(r.id))
        }
      }
      .padding(.horizontal, 11).padding(.top, 25)
    }
    .managerArrowKeys(rows.map(\.id), current: current, select: pick)
  }
}

/// A column's title (17 pt semibold) over its 14 pt grey description, 26 pt in and 29 pt down.
struct ManagerColumnIntro: View {
  let title: String
  let text: String
  var width: CGFloat? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(ManagerColor.ink).accessibilityAddTraits(.isHeader)
      Text(text).font(.system(size: 14)).foregroundStyle(ManagerColor.quiet).lineSpacing(3)
        .frame(maxWidth: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
    }
    .padding(.horizontal, 26).padding(.top, 29)
  }
}

/// Section title and grey description at the top of a column.
struct ManagerIntro: View {
  let title: String
  let text: String
  var note: String? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      // Title and description for this category or group, where it has one.
      Text(title).font(.system(size: ManagerMetrics.sectionTitle, weight: .bold)).foregroundStyle(ManagerColor.ink)
      Text(SweepCopy.description(title, fallback: text)).font(.system(size: ManagerMetrics.sectionText)).foregroundStyle(ManagerColor.secondary).lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
      if let note { Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The pink size pill on category rows.
struct ManagerBadge: View {
  let text: String
  var body: some View {
    Text(text).font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(.primary)
      .padding(.horizontal, 7).frame(height: ManagerMetrics.badgeHeight)
      .background(ManagerColor.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .fixedSize()
  }
}

/// Pink filled capsule: the one primary action, pale while nothing is selected.
struct ManagerPrimaryStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      // "Clean Up" is 92 × 40 pt (14 pt semibold, 15.5 pt each side); disabled it is the plain gradient
      // at about 30 % (#F2BCEF → #EBB9E5 on white), with no rim or shadow.
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(Palette.onAccent)
      .padding(.horizontal, 15.5)
      .frame(minWidth: 91, minHeight: ManagerMetrics.primaryHeight)
      .background(ManagerColor.gradient, in: RoundedRectangle(cornerRadius: ManagerMetrics.primaryRadius, style: .continuous))
      .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.30)
  }
}

/// Quiet secondary footer button (Undo, Ignore, Move to Trash…).
struct ManagerSecondaryStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 15, weight: .medium))
      .foregroundStyle(ManagerColor.ink)
      .padding(.horizontal, 14)
      .frame(minHeight: ManagerMetrics.primaryHeight)
      .background(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .opacity(enabled ? 1 : 0.45)
  }
}

extension View {
  func managerPrimary() -> some View { buttonStyle(ManagerPrimaryStyle()) }
  func managerSecondary() -> some View { buttonStyle(ManagerSecondaryStyle()) }
}

/// Footer bar: the selection summary centred ("N Items Selected | size"), buttons on the right.
struct ManagerFooter<Leading: View, Trailing: View>: View {
  let summary: String
  @ViewBuilder var leading: Leading
  @ViewBuilder var trailing: Trailing

  var parts: (String, String?) {
    for sep in [" | ", " · "] {
      if let r = summary.range(of: sep) { return (String(summary[..<r.lowerBound]), String(summary[r.upperBound...])) }
    }
    return (summary, nil)
  }

  var body: some View {
    ZStack {
      HStack(spacing: 8) {
        Text(parts.0.capitalized).font(.system(size: ManagerMetrics.summary, weight: .semibold)).foregroundStyle(ManagerColor.ink)
        if let size = parts.1 {
          ManagerColor.checkOff.frame(width: 1, height: 18)
          Text(size).font(.system(size: ManagerMetrics.summary, weight: .regular)).foregroundStyle(ManagerColor.secondary)
        }
      }
      .monospacedDigit()
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(summary)
      .accessibilityIdentifier("manager.selection")
      HStack(spacing: 10) {
        leading
        Spacer()
        trailing
      }
    }
    .padding(.horizontal, 16)
    .frame(height: ManagerMetrics.footer)
    .background(ManagerColor.footer)
  }
}

extension ManagerFooter where Leading == EmptyView {
  init(summary: String, @ViewBuilder trailing: () -> Trailing) {
    self.summary = summary
    self.leading = EmptyView()
    self.trailing = trailing()
  }
}
