import AppKit
import SweepCore
import SwiftUI

// MARK: Disk Map

/// Disk Map and Duplicates & Clutter: one 253 × 44 pt pop-up with the target's 22 pt icon and 15 pt
/// name, 13 pt in from each side; its menu lists the places and "Choose Folder...".
struct ScanTargetMenu: View {
  let url: URL
  let places: [URL]
  let choose: (URL) -> Void

  var body: some View {
    Menu {
      ForEach(places, id: \.self) { v in
        Button(FileManager.default.displayName(atPath: v.path)) { choose(v) }
      }
      Divider()
      Button("Choose Folder...") {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
        if p.runModal() == .OK, let u = p.url { choose(u) }
      }
    } label: {
      HStack(spacing: 11) {
        FileIcon(url: url, size: 22)
        Text(FileManager.default.displayName(atPath: url.path)).font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 4)
        Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).softWhite(Palette.secondaryText)
      }
      .padding(.horizontal, 13).frame(width: 253, height: 44)
      .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.ink(0.14), lineWidth: 1))
      .help(url.path(percentEncoded: false))
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .accessibilityLabel("Scan target")
  }
}

/// Duplicates & Clutter's start screen ends with the folder it will sort through (the home folder).
struct ClutterTargetMenu: View {
  let flow: ModuleFlow
  @Bindable var model: AppModel

  var body: some View {
    ScanTargetMenu(url: model.settings.scope(flow.locations), places: [flow.locations.home]) { u in
      model.settings.scopePath = u.standardizedFileURL == flow.locations.home.standardizedFileURL ? nil : u.path
      model.applySettings()
    }
  }
}

struct DiskMapModule: View {
  @Bindable var model: DiskMapModel
  var scheme: ColorScheme = .light

  var body: some View {
    if model.loading {
      CenteredScan(module: .diskMap) {
        PrimaryAction(title: "Stop", progress: model.progress, spinning: true, module: .diskMap, identifier: "space.stop") { model.confirmStop = true }
      }
      // DiskMapModule's stop question; Stop is the default key.
      .alert("Stop the scan before it completes?", isPresented: $model.confirmStop) {
        Button("Stop") { model.stop() }.keyboardShortcut(.defaultAction)
        Button("Continue Scanning", role: .cancel) {}
      } message: {
        Text("Stopping now leaves the results incomplete.")
      }
    } else if model.stopped {
      DiskMapStopped(model: model)
    } else if model.current != nil {
      DiskMapResults(model: model)
    } else {
      // The start screen: the same page as the other modules, with the folder choice under the checks.
      DiskMapLanding(model: model)
    }
  }
}

/// Disk Map's start page: title, description, the three things the map shows, and the folder to chart.
private struct DiskMapLanding: View {
  @Bindable var model: DiskMapModel

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack(spacing: 14) {
          GlassPebble(symbol: Module.diskMap.symbol, theme: Module.diskMap.theme, size: 48)
          VStack(alignment: .leading, spacing: 3) {
            Text(Module.diskMap.title).font(.system(size: 26, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(Module.diskMap.tagline).font(.system(size: 14)).foregroundStyle(.secondary)
          }
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 460), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
          ForEach(Module.diskMap.introFeatures, id: \.title) { f in
            HStack(alignment: .top, spacing: 12) {
              SymbolBadge(symbol: f.symbol, theme: Module.diskMap.theme, size: 36)
              VStack(alignment: .leading, spacing: 4) {
                Text(f.title).font(.system(size: 14, weight: .semibold))
                Text(ModuleLanding.fallbackDetail[f.title] ?? "").font(.system(size: 12)).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 0)
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading).careSurface(.diskMap)
          }
        }
        HStack(spacing: 10) {
          Text("Folder to map").font(.system(size: 13)).foregroundStyle(.secondary)
          ScanTargetMenu(url: model.root, places: Volumes.mounted()) { model.root = $0 }
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Palette.well, in: RoundedRectangle(cornerRadius: Shell.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Shell.cardRadius, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
      }
      .padding(.horizontal, Shell.margin).padding(.top, 8).padding(.bottom, Shell.margin)
      .frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }
    .background { PrimaryAction(title: "Scan", returnKey: true, module: .diskMap, identifier: "space.scan") { model.scan() } }
  }
}

/// The Start Over key's label: the counter-clockwise arrow turned a quarter left,
/// 7 pt before a 14 pt medium label, both white at ≈72 %.
struct StartOverLabel: View {
  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: "arrow.counterclockwise").font(.system(size: 13.5, weight: .medium)).rotationEffect(.degrees(-90))
      Text("Start Over").font(.system(size: 14, weight: .medium))
    }
    .foregroundStyle(.primary.opacity(0.72))
  }
}


/// Disk Map after Stop: the emblem, "Not enough to chart", a line
/// of advice and Start over; Start Over also sits in the title strip.
struct DiskMapStopped: View {
  @Bindable var model: DiskMapModel

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      Emblem(module: .diskMap, size: 170)
      Text("Not enough to chart").font(.system(size: 30, weight: .regular)).foregroundStyle(.primary)
        .padding(.top, 28).accessibilityAddTraits(.isHeader)
      Text("Scan a bigger folder to see a map.").typeStyle(.regular16).softWhite(0.75)
        .padding(.top, 10)
      BorderedGlassButton(title: "Start over") { model.startOver() }
        .accessibilityIdentifier("space.stoppedStartOver").padding(.top, 22)
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
