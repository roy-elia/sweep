---
owner: roy-elia
status: active
last_updated: 2026-11-29
source_of_truth: local
tags: []
---
# Sweep UI architecture

Sweep is a native macOS utility. Its UI uses a single shell: a source-list
sidebar, a slim toolbar strip and a module canvas on the system background. Each module keeps its own
scanners, permissions and cleanup rules behind that shared frame.

## Shell

- `MainView` composes the `Sidebar`, the title strip (module name, Start Over and the
  prominent action) and the module canvas.
- `AppModel` owns cross-module navigation history. The shell only navigates
  between modules; it never discards module work.
- A module's `ModuleTheme` owns its icon tint; the window itself is neutral.
- Native Settings remain a separate macOS Settings scene, reached with the
  standard `SettingsLink` in the shell.

## Shared module lifecycle

`ModuleFlow` is the common coordinator for Cleanup, Protection, Performance,
Applications, Duplicates & Clutter, Cloud Files, Mail Files, Quick Check, and Toolkit:

```text
Intro → Scanning → Results ⇄ Review → Working → Completion
                         ↑                     │
                         └──── Review remaining ┘
Completion → Done → Intro
```

- Intro, scanning, results, working, and review are rendered by the shared
  flow views in `FlowViews.swift` and its `FlowViews+*.swift` companions (sidebar, intro, scanning, results, Quick Check grid, controls, tile card, working, Disk Map, malware card).
- `CompletionSummary` is the explicit clean-result state. It reports a
  successful or partial run and gives people two safe exits: review remaining
  findings or return to the module start.
- Module-specific review UIs remain separate because they need different data
  controls: `ProtectionManager`, `AppsReview`, `ClutterReview`, and
  `ModuleReview`.

## Intentional overrides

- `Quick Check` uses its coordinated card grid.
- `Disk Map` owns its folder-map flow in `DiskMapModel`.
- `Toolkit` is a launcher with individual tool scans.
- `Activity` is a health and history surface, not a scan/clean module.
- `Cloud Files` uses the cloud-file review manager. Removing a local copy and
  moving an item to Trash are separate actions, with the latter confirmed.
- `Mail Files` only reviews local Mail attachments, Mail Trash, and mail
  downloads already present on the Mac; it has no account or provider access.

## Sidebar, landing pages and motion

- The `Sidebar` groups modules as Care, Files and Tools and always shows icon and label. Each row carries a
  `RailBadge` for its module's `RailStatus`: a pie while scanning or working, the number of tools with findings
  when results wait, and a check after a clean or run.
- A screen declares its one prominent button with `PrimaryAction` (Scan, Stop, Run); `ActionHost` relays it
  to the toolbar strip, which draws it at the trailing edge. Return still triggers Scan and Stop.
- `ModuleLanding` is the start and scanning page for every module: title and description, a card per check
  (icon, name, detail, status), and a summary row. Scanning keeps the same page, with each card reporting its
  own progress and the summary row showing the file being read.
- Working steps use `PieProgress` instead of a system spinner.
- Module changes cross-fade; screen changes inside a module read in about 0.3 s (`Motion.screenChange`);
  review and completion panels use `Motion.panel`.
- Reduce Motion stops every loop and turns transitions into short fades.

## Non-goals

Sweep has no activation, purchase, account or telemetry system. Cloud Files and
Mail Files work only on files already on the Mac; neither signs in to a cloud or
mail provider. The privileged helper's scope is limited and described in
`Sources/SweepCore/PrivilegedHelper.swift`.
