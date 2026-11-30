# Sweep product brief

## Platform

macOS native application

## Users

People who want to inspect, clean, protect, and maintain their own Macs without
losing control over what changes.

## Product purpose

Sweep helps a person discover reclaimable storage and maintenance opportunities,
review the underlying items, and take a deliberate action such as removing,
trashing, or retaining them. It also presents protection, performance, tool, and
activity surfaces in the same application.

## Operating context

Sweep is used on a personal Mac in a desktop window, often while the user is
waiting for a scan or deciding whether a proposed cleanup is safe. The product
must keep status, progress, scope, and recovery actions legible at a glance.

## Capabilities and constraints

- Cleanup, protection, performance, applications, files, and other maintenance
  modules already implemented in the app remain functional.
- Users retain review and choice before consequential file actions; the redesign
  must not imply that a cleanup has happened before it has.
- Native macOS behaviors, keyboard navigation, focus, accessibility labels, and
  reduce-motion behavior remain first-class.
- The interface's neutral surfaces, accent colour, module tints and iconography
  are presentation only. They do not change what Sweep
  claims to do or grant new permissions.

## Visual direction

A focused, light-first macOS utility: a standard sidebar with icon, label and a
small status badge per module, a content-first page for each module (title, one
line of description, a grid of the checks it runs), a single prominent next
action in the toolbar, and SF Symbols and simple SwiftUI shapes that support the
task rather than decorate it. One Sweep accent marks the action and the
selection; module tints stay on icons. Dark mode is neutral grey. Controls
should feel tangible and calm, not like a generic admin dashboard.

## Product principles

1. Tell the user what Sweep found and what will happen next.
2. Make review and recovery more obvious than destructive action.
3. Give each module a recognisable icon tint while keeping one calm, coherent app.
4. Prefer native clarity and real task state to ornamental interface chrome.

## Accessibility and inclusion

Maintain readable contrast in light and dark, honor Reduce Motion, expose
meaningful VoiceOver labels and keyboard focus, and do not rely on color alone
to express state.

## Evidence on hand

- Existing SwiftUI app: `Sources/Sweep`.
