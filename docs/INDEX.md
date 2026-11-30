---
owner: roy-elia
status: active
last_updated: 2026-11-30
source_of_truth: local
tags: [index]
---
# docs index

Purpose: shared, durable context for sweep. Read this before placing or finding a file.

| File | Summary (one line) | Read when | Owner |
|---|---|---|---|
| `docs/asset-pack.md` | How to replace Sweep's art and sounds with a manifest-driven asset pack | Touching `AssetPack.swift` or custom art/sound slots | roy-elia |
| `docs/ui-architecture.md` | Sweep's single-shell UI: rail, status bar, module canvas | Changing the shell or navigation | roy-elia |
| `docs/architecture.md` | Components, data flow, state and invariants | Changing structure or tracing how parts connect | roy-elia |

## Where does X go
| I am producing | Put it in | Owning skill | Tracked |
|---|---|---|---|
| Swift app code | `Sources/Sweep/` (UI), `Sources/SweepCore/` (logic), `Sources/SweepHelper/`, `Sources/SweepBrowserHost/` | manual | Yes |
| Vendored libyara | `Sources/CYara/` (unmodified; see `Sources/CYara/README.sweep`) | manual | Yes |
| Unit tests | `Tests/SweepCoreTests/` | manual | Yes |
| Browser extension files | `Resources/BrowserExtension/` | manual | Yes |
| Sounds and optional owner-supplied art pack | `Resources/Sounds/`, `Resources/Licensed/` | manual | Yes |
| App icon and brand art | `Assets/Sweep.icns`, `Assets/SweepIcon.png` (written by `scripts/make-icon.swift`) | manual | Yes |
| Build, install, helper scripts | `scripts/` | manual | Yes |
| A reference doc or study | `docs/<topic>[-YYYY-MM-DD].md` | manual | Yes |
| A decision and its reasoning | `docs/decisions/YYYY-MM-DD-<topic>.md` | manual | Yes |
| Exploratory draft | `output/` (created on first use) | any | No |
| Scratch or pulled copy of an external page | `temp/` (created on first use) | any | No |

## Sources of truth
| Content | System of record | Role of this repo | Link recorded in |
|---|---|---|---|
| Code, docs, decisions | This repository | Owner record | none |
| Product and design direction | `PRODUCT.md`, `DESIGN.md` in this repository | Owner record | none |
| Tickets and bugs | GitHub issues on this repository | Owner record | none |

## Rules for this folder
- Every Markdown file here starts with front matter (`templates/front-matter.md` in ai-standards).
- Summaries come before raw sources; raw files go in a `sources/` folder beside their summary.
