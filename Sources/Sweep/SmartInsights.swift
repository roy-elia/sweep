import Foundation
import FoundationModels
import SweepCore
import SwiftUI

/// Item Notes: the sparkle on a manager row asks Apple Intelligence,
/// on device, what the item is, why it is there and whether it is needed. Nothing leaves the Mac.
struct InsightSubject: Equatable {
  let name: String
  let url: URL
  var size: Int64 = 0
  /// What the row sits under ("User Cache Files", "Login Items" ...), to give the model context.
  var context: String = ""
}

@MainActor
enum SmartInsights {
  // Copy for the Item Notes tips.
  static let title = "Item Notes"
  /// Settings → General → Turn on Item Notes: off hides the sparkle key on every row.
  static let enabledKey = "smartInsights"
  static let tooltip = "Explain this item"
  static let unavailable = "Item Notes needs Apple Intelligence turned on in Settings, plus its downloaded components."
  static let installing = "Item Notes is still downloading its components. Try again later."

  private static var cache: [URL: String] = [:]

  static func explain(_ s: InsightSubject) async -> String {
    if let hit = cache[s.url] { return hit }
    switch SystemLanguageModel.default.availability {
    case .available: break
    case .unavailable(.modelNotReady): return installing
    case .unavailable: return unavailable
    }
    let session = LanguageModelSession(instructions: """
      You explain macOS files and folders to a person cleaning up their Mac. In three short sentences: say what \
      the item is, why it exists, and whether removing it is safe. Plain words, no lists, no markdown. If you are \
      not sure what it is, say so.
      """)
    let prompt = """
      Item: \(s.name)
      Path: \(s.url.path(percentEncoded: false))
      Size: \(ByteFormat.string(s.size))
      Shown under: \(s.context)
      """
    do {
      let answer = try await session.respond(to: prompt).content.trimmingCharacters(in: .whitespacesAndNewlines)
      cache[s.url] = answer
      return answer
    } catch {
      return "Item Notes could not describe this item right now."
    }
  }
}

/// The sparkle key on a manager row (`smart-tip-default`, `-hover`, `-selected` while its popover is open).
struct SmartTipMark: View {
  let subject: InsightSubject
  @State private var hovered = false
  @State private var open = false
  @State private var answer: String?
  @AppStorage(SmartInsights.enabledKey) private var enabled = true

  var body: some View {
    if enabled { key }
  }

  private var key: some View {
    Button { open = true } label: {
      PackArt(key: open ? "ui.smartTipSelected" : hovered ? "ui.smartTipHover" : "ui.smartTip", size: 24) {
        Image(systemName: "sparkle").font(.system(size: 12, weight: .semibold)).foregroundStyle(ManagerColor.accent)
          .frame(width: 24, height: 24)
      }
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(SmartInsights.tooltip)
    .accessibilityLabel(SmartInsights.tooltip)
    .popover(isPresented: $open, arrowEdge: .leading) {
      VStack(alignment: .leading, spacing: 8) {
        Label(SmartInsights.title, systemImage: "sparkle").font(.headline).foregroundStyle(ManagerColor.accent)
        Text(subject.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
        if let answer {
          Text(answer).font(.callout).fixedSize(horizontal: false, vertical: true)
        } else {
          HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").font(.callout).foregroundStyle(.secondary) }
        }
      }
      .padding(14).frame(width: 300)
      .task { answer = await SmartInsights.explain(subject) }
    }
  }
}
