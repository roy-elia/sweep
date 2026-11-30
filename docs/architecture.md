---
owner: roy-elia
status: active
last_updated: 2026-11-30
source_of_truth: local
tags: [architecture]
---
# Sweep architecture

How the code fits together, written from a static reading of `main` on 2026-11-30. Nothing was built or run. The interface (shell, rail, modules) is covered by `docs/ui-architecture.md`. Update this file in place when a component, data flow or invariant changes.

## Targets
| Target | Role |
|---|---|
| `CYara` | Vendored libyara 4.5.8, BSD-3 (`Sources/CYara/README.sweep`) |
| `SweepCore` | Scanners, safety rules, removal, privileged operations, malware checks |
| `Sweep` | The app; `Engine.swift` drives each module's flow |
| `SweepHelper` | On-demand root XPC daemon |
| `SweepBrowserHost` | Native messaging host for the browser extension in `Resources/BrowserExtension/` |
| `SweepCoreTests` | Tests |

Requires macOS 26 (`Package.swift`).

## Scan to removal
1. A module's tool scanners run off the main thread, one at a time; ignored items are filtered out.
2. Before running, the flow can ask for confirmation (emptying the Trash, malware settings) and ask to quit apps.
3. Locked or skipped items are left out; each item is dispatched by its action type, and the result is logged.
4. Undo restores Trash moves and privacy backups.

## Safety
- `Safety.canTrash` (`Sources/SweepCore/Safety.swift`) resolves symlinks and refuses root, the home folder, system locations, key folders and Apple apps. `Trasher` enforces it.
- Locked items are retried after unlocking; administrator candidates must pass the same check plus an outside-link check (`LockedItemTrash.swift`).
- Removal normally goes to the Trash. Permanent actions are the exception: emptying selected Trash items, snapshots, privacy database rows (after a backup) and Photos assets.

## Privileged helper
- Installed or updated on demand. It accepts only callers that match Sweep's code signing requirement.
- It measures folders under a fixed set of roots, runs operations validated by `RootOpPolicy` (`RootOps.swift`), and can update itself from a signature-verified binary.
- There is also an `osascript` administrator fallback (`Engine.swift`, `HelperInstaller.swift`) that does not go through `RootOpPolicy`.
- The browser host socket is owner-only and checks that the peer is the same user.

## State
- `~/Library/Application Support/Sweep/`: ignore list, cleanup log, malware and Gatekeeper caches, threat data, browser bridge files.
- `~/Library/Caches/local.sweep/`: hash and size caches. Settings are in UserDefaults; the MalwareBazaar key is in the Keychain.
- Privacy backups are placed in the Trash.

## Permissions and network
- Photos, AppleEvents, Full Disk Access, notifications, optional login item; the browser extension asks for all HTTP and HTTPS hosts.
- Network: threat rules (Elastic from GitHub, YARA-Forge), MalwareBazaar, App Store lookups and app update feeds. App Store lookups send installed apps' bundle IDs to Apple, and each app's Sparkle feed (`SUFeedURL`) is contacted. ClamAV is external; its updater is run if present.

## Build and test
`scripts/test.sh`, `scripts/bundle.sh` (release build, local or ad-hoc signing), `scripts/install.sh`. CI (`.github/workflows/ci.yml`) runs the Swift build and tests; the app self-test required by `AGENTS.md` and bundling are local steps. Live tests are gated by `SWEEP_LIVE`.
