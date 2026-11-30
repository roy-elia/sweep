# Sweep design direction

## Direction

Sweep is a calm, light-first macOS utility built with SwiftUI and SF Symbols. The window is neutral, one
Sweep accent (a fresh teal-green) carries the primary action and the current selection, and each module has a
restrained tint that appears only on its icons and small highlights. The tokens live in
`Sources/Sweep/DesignTokens.swift` (`Palette`, type scale, `Shell` metrics) and `Sources/Sweep/Theme.swift`
(`Module.theme`).

## Form

- A standard source-list sidebar at the left on the system sidebar material: every module has its icon, its name
  and, trailing, a small status badge (progress while it scans, a count of tools with findings, a check once
  cleaned). Modules are grouped as Care, Files and Tools.
- A slim toolbar strip above the content carries the module name, Start Over once results exist, and the one
  prominent button (Scan, Stop, Run) at its trailing edge. Screens declare that button with `PrimaryAction`;
  the strip draws it.
- Each module opens on a content-first landing page: a title and one-line description, a grid of cards for the
  checks the module runs (icon, name, what it looks at, status), and a summary row (check count and last scan,
  or the file being read while it scans). There is no hero artwork.
- Results use the same cards with their own Review and Clean keys; review states are a raised sheet with native
  lists, search, sorting, a clear selection count and a deliberate action footer.

## Colour and material

- Window and content use the system background; cards are a single flat surface with a hairline and a very soft
  shadow. There are no full-window colour washes or gradients.
- Accent: `#0FA58C` light, `#2CC5AB` dark (`Palette.accent`), with a darker text variant for contrast on light.
  Per-module tints (`Module.theme`) are used on icons and badges only.
- Dark mode is neutral dark grey. Every colour is a light and dark pair; views use `.primary`, `.secondary` and
  the `Palette` pairs rather than fixed white or black.

## Typography and iconography

Use Sweep's type scale (`DesignTokens.swift`): a 26-28 pt semibold title, 13-15 pt body, 11-12 pt captions.
Icons are SF Symbols; an optional owner-supplied asset pack can replace them (`docs/asset-pack.md`).
Titles are semibold and copy is concise; there are no decorative eyebrows or generic dashboard metrics.

## Interaction

Native buttons, lists, menus, checkboxes, text fields, and keyboard shortcuts
remain standard macOS controls. Module changes cross-fade and scan state is shown on the cards;
Reduce Motion removes the animation and keeps the state visible. Consequential actions remain separate from review and clearly
named.

## Coverage

The direction applies to the sidebar, module start/scan/result/working states,
Toolkit, Activity, every review manager, Disk Map, and Settings.
