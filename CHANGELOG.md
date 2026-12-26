# Changelog

Versions follow [Semantic Versioning](https://semver.org/), with **0.x alpha**
versions while the project is under development. `manifest.json` is the version
source of truth; GitHub releases use matching `vX.Y.Z` tags.

## [0.3.0] - 2026-12-26

- Add clock-island notifications and full-height notification waterfall center with grouped app stacks, sticky headers, unread count, DND, keyboard navigation, swipe/right-click dismissal, runtime shortcuts (`SUPER+N`, 4-finger swipe up), theme-aware scrim with opaque cards, and automatic `omarchy.notifications` handoff/restore.
- Overhaul workspaces switcher with fixed 10-slot layout, font-scaled contrast-aware focus pills, spatial app-icon hover previews, sliding caret, and scroll tracking.
- Polish bar interactions with smooth per-monitor hover expansion, docked menu styling, persistent center widgets around `centerAnchor`, draggable empty center/tray pockets, and Omarchy 4.6 indicator support.
- Harden Displays and dev-mode reliability: preserve brightness on reconnect, fix rotated/scaled tile overlap, retire idle polling workers independently, keep rollback plans and show a retry overlay when display revert fails, prevent held Enter from auto-confirming display changes, and refuse to unload `dicey.bar.dev` or drop its journal if display wake fails.

## [0.2.1] - 2026-11-30

- Harden Displays auto-pause (HDMI SCDC 2 s polling, HDCP power-off, VCP 0x60 echo guard, HPD-bounce/reload park persistence), preserve monitor position and settings on re-enable, isolate dev-mode display state, and polish bar brightness scroll and snap guides.

## [0.2.0] - 2026-11-24

- Add built-in multi-monitor Displays panel replacing omarchy.monitor, with drag-and-drop layout, Extend/Mirror toggle, per-monitor controls, DDC/CI input automation, and automatic setup restore.

## [0.1.1] - 2026-11-17

- Render every bar text item as plain text, refuse a shared or symlinked development state directory, and keep release test fixtures on 0.x.

## [0.1.0] - 2026-11-04

- Make independent development and production lifecycles explicit.
- Add upstream MIT notices, release tooling and marketplace preparation docs.
- Correct plugin ownership/description metadata without changing the plugin ID.

## Pre-release development

- Floating-island bar with monitor-scale-safe remapping and local widgets.
