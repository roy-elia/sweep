# Sweep

![CI](https://github.com/roy-elia/sweep/actions/workflows/ci.yml/badge.svg)

A native SwiftUI app for macOS 26 that finds reclaimable space, checks for malware and tidies a Mac, and shows you every item before it changes anything.

**[Try the demo](https://roy-elia.github.io/?demo=sweep)** · Simulated, runs in the browser; the app itself needs macOS. More projects: [roy-elia.github.io](https://roy-elia.github.io)

![Quick Check start screen](docs/screenshots/quick-check.png)

| Cleanup results | Disk Map |
|---|---|
| ![Cleanup results](docs/screenshots/cleanup-results.png) | ![Disk Map](docs/screenshots/disk-map.png) |

The screenshots come from the app's own snapshot mode (`.build/debug/Sweep --snapshot <dir>`), which renders every screen against a generated test home folder.

## Features

- **Quick Check**: one scan that runs the most useful parts of the other modules and lists the results as cards.
- **Cleanup**: system junk (caches, logs, developer leftovers, broken preferences), AI app caches, Mail attachments, Trash bins and extra binaries (apps carrying code for both Apple silicon and Intel).
- **Protection**: a malware scan using YARA rules (Apple's XProtect rules, plus macOS signatures taken from a local ClamAV database when ClamAV is installed), a malware monitor for new files, app permissions, startup and browser items, and browser privacy data.
- **Performance**: maintenance tasks (DNS cache, purgeable space, Spotlight, Mail), login items and background items.
- **Applications**: uninstaller with leftover files, unused apps, 32-bit apps, app updates and macOS updates, and installer disk images.
- **Duplicates & Clutter**: byte-identical duplicates (size, then a head hash, then SHA-256), similar images (perceptual hash), large files, downloads and duplicate downloads.
- **Disk Map**: a bubble map of folder sizes that you can walk into and remove items from.
- **Cloud Files**: finds files kept by cloud sync services on this Mac, and can remove the local copy or move files to the Trash. It never signs in to a provider.
- **Mail Files**: local Mail attachments, Mail Trash and mail downloads.
- **Toolkit** and **Activity**: every tool on one page, and a history of what was cleaned with a health score.
- **Menu bar panel**: health grade, protection status, disk, memory, CPU, battery, network and connected devices.
- **Browser extension** for Chromium browsers: closes duplicate and old tabs and pauses heavy ones, talking only to Sweep on the same Mac.
- **Insights**: on review rows, asks the on-device Apple Intelligence model what an item is. Nothing leaves the Mac.

## Architecture

```mermaid
flowchart LR
  UI["Sweep (SwiftUI app)"] --> Core["SweepCore (scanners, rules, actions)"]
  Core --> CYara["CYara (vendored libyara 4.5.8)"]
  Core -. reads signatures .-> ClamAV[("installed ClamAV database")]
  UI -- XPC --> Helper["SweepHelper (optional root helper)"]
  Ext["Browser extension"] -- native messaging --> Host["SweepBrowserHost"] --> UI
```

| Target | Role |
|---|---|
| `Sweep` | The app: window shell, modules, review screens, menu bar panel, Settings |
| `SweepCore` | Scanners, malware rules, removal, health score, the helper's policy; everything the tests cover |
| `CYara` | libyara 4.5.8, vendored unmodified (`Sources/CYara/README.sweep`) |
| `SweepHelper` | Optional privileged helper, installed only when you ask in Settings |
| `SweepBrowserHost` | Native messaging host for the browser extension in `Resources/BrowserExtension` |

ClamAV is not bundled or linked. If Homebrew's `clamav` is installed, Sweep runs its `freshclam` updater and reads the macOS signatures from its database, converting them to YARA rules.

## Safety model

- **Review first.** Scans only list items. Nothing changes until you press Clean, Remove or Run, and tools such as Duplicates and Similar Images start with nothing selected.
- **Trash, not delete.** Files are moved to the Trash, and the last clean of a tool can be undone. Browser privacy cleaning keeps a copy of each changed file for Undo.
- **Permanent actions ask first.** Emptying the Trash and starting over ask for confirmation; deleting a local Time Machine snapshot is permanent.
- **Limited helper.** `SweepHelper` accepts connections only from Sweep signed with its own certificate. It measures only direct children of `/Library/Caches`, `/System/Library/Caches`, `/Library/Logs` and `/private/var/log`, and runs a fixed list of operations (`Sources/SweepCore/RootOps.swift`): moving items into your Trash, stopping system launch jobs, forgetting package receipts, removing saved Wi-Fi networks, deleting local snapshots and the built-in maintenance tasks.
- **Local only.** No account, telemetry or purchase system. Cloud Files and Mail Files work on files already on the Mac.

## Requirements

- macOS 26
- Swift 6.2 toolchain (Xcode or the Command Line Tools)
- Optional: Homebrew `clamav` for the extra malware signatures

## Build, run and test

```bash
swift build                       # debug build
.build/debug/Sweep                # run the app
scripts/test.sh                   # unit tests (swift-testing; works with the Command Line Tools alone)
.build/debug/Sweep --selftest /tmp/sweep-selftest   # end-to-end checks against a generated home folder
scripts/bundle.sh                 # release build wrapped in dist/Sweep.app
scripts/install.sh                # install dist/Sweep.app to ~/Applications (from a checkout containing main)
```

The test target has 315 `@Test` cases in `Tests/SweepCoreTests`.

More documentation: `docs/ui-architecture.md` (shell and module flow), `docs/asset-pack.md` (optional art and sound overrides), `DESIGN.md`, `PRODUCT.md`.

## Credits

- [YARA](https://github.com/VirusTotal/yara) (libyara 4.5.8), BSD 3-Clause; its licence is in `Sources/CYara/LICENSE`.
- Uses an installed [ClamAV](https://www.clamav.net) and its signature database when present; neither is distributed with Sweep.
- Icons are SF Symbols. Sound effects are synthesised by `scripts/make_sounds.py`.

## Licence

MIT. See `LICENSE`. The vendored libyara keeps its own BSD 3-Clause licence.
