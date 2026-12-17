# Dicey Bar

`dicey.bar` is a clone of Omarchy's first-party `omarchy.bar` plugin.
It is deliberately user-owned so Omarchy package updates do not overwrite its
floating-island presentation.

Omarchy rejects symlinked plugin directories. The project copy is the source of
truth; follow [the native development workflow](development.md) to validate and reload
the live plugin safely.

## What changed

- The top/bottom bar surface is transparent; left, center, and right sections
  paint their own themed rounded islands.
- Islands use `Color.bar.background` and `Style` tokens, so theme and font
  changes continue to apply.
- The bar has a 5px top offset and 6px island corners.
- `ScaleSafeRemap.qml` remaps layer surfaces after monitor geometry changes.
- Widget loaders preserve their instances while monitor changes remap the
  bar surface; monitor changes do not restart the shell.
- Island visibility follows configured entries, not child effective visibility,
  so remapping cannot latch all three islands permanently hidden.

## Kept in step with the stock bar

- The center island keeps all `center` widgets visible at rest (using
  `centerAnchor`, when set, as the centering reference within `center`) and
  reveals `centerBegin` and `centerEnd` as hover flanks on either side. Dragging
  a widget opens both flank tray pockets automatically so widgets can be dropped
  into or out of `centerBegin` and `centerEnd` without editing `shell.json`.
  Widgets in the `tray` section are drawn in the tray's drawer. Each widget
  keeps its own section, so drags and settings write back where it lives.
- Under a fullscreen window the bar takes no input, so a bar Hyprland lifts
  back above fullscreen cannot steal clicks from it.
- `omarchy-toggle-bar` can nudge the bar to re-read its hidden flag through
  the `omarchy.bar` `syncHidden` IPC target.
- Panels switching within one section morph their card from the last one
  (`notePopoutCard` / `popoutCardFor`).

The tray-section drawer, card morph, and `ShellIpc`-backed Displays panel
(`omarchy.monitor`) require **Omarchy 4.5.0+** (Qt 6.12 / Quickshell 0.3.2);
earlier releases such as 4.0.6 do not export `ShellIpc` and are not supported
by `v0.2.0+`.

## Displays panel

`displays/` holds an optional monitor manager, used through the
`dicey.displays` layout ID. Bar.qml resolves that ID itself because a
third-party bar only sees a read-only snapshot of the widget registry.

- `DisplayModel.js` is pure layout logic: monitor identity (EDID
  make/model/serial, connector name for internal panels), remembered
  per-monitor profiles and per-combination layouts, snapping and gap closing.
- `display_ctl.py` is the only code that runs commands or writes files. It
  validates every plan, writes Lua strings with byte escapes, applies rules
  with `hyprctl eval`, and owns the `-- BEGIN dicey.bar displays` block in
  `monitors.lua`.
- `DisplayService.qml` runs once per bar. It reapplies remembered settings
  when monitors are added or removed, polls DDC/CI input for watched
  monitors, and shows the identify and keep/revert overlays.
- `DisplaysWidget.qml` is the panel.

## Notification island

When a desktop notification arrives, the center island grows into a themed pill
showing the app icon and sender, the summary and a one-line body, then shrinks
back to the clock. It opens on the focused monitor's bar, stays about 5.5
seconds (4 for low urgency, 8 for critical), and stays open while hovered.

- **Border and stacking.** The pill uses the theme's notification border
  (`[notifications] border`, or the theme's urgent color for critical
  notifications). Arrivals while the island is open stack: the newest drops in
  on top, up to two earlier ones peek out behind it, and `+N more` counts
  additional arrivals.
- **Click actions.** Left click activates the notification's default action (or
  focuses its app/window). Right or middle click closes the island (and
  dismisses the live notification when Dicey Bar's built-in server is active).
- **Disable the island:** set `"notificationIsland": false` in the `bar`
  section of `~/.config/omarchy/shell.json`.

### Replacing Omarchy's default toasts (temporary built-in `NotificationServer`)

Omarchy does not yet provide a setting or plugin API to suppress its own
top-right toasts while keeping `omarchy.notifications` running. To avoid double
pop-ups today, `notifications/` ships a temporary headless `NotificationServer`
adapted from `omarchy.notifications` (same `~/.local/state/omarchy/notifications/`
format and `notifications` `ShellIpc` target, no `PanelWindow` toast deck).

- **Automatic handoff:** When `dicey.bar` is the active bar with the island
  enabled, `NotificationService.qml` automatically disables
  `omarchy.notifications` (recording a private marker under
  `~/.local/state/omarchy/`) and starts the headless server after a short D-Bus
  release delay: zero duplicate toasts, instant delivery (including transient
  notifications), direct keyed click/dismiss, and full `history.json` / DND /
  shortcut compatibility (including independent plugins such as `dicey-home`).
- **Automatic restore:** Turning `"notificationIsland": false` in `shell.json`,
  switching back to `omarchy.bar`, or running `omarchy plugin remove dicey.bar`
  automatically re-enables `omarchy.notifications` (normal shell restarts leave
  it untouched). `scripts/dev.py` likewise journals and disables
  `omarchy.notifications` on `start` and re-enables it on Ctrl+C / `restore`.
- **Manual fallback:** If `omarchy.notifications` was left disabled after an
  uncatchable crash, restore stock toasts anytime with
  `omarchy plugin enable omarchy.notifications`. This temporary server will be
  removed once Omarchy adds a supported way to hide default toasts (tracked in
  #28).

## Activation

```bash
omarchy bar use dicey.bar
omarchy restart shell
```

To return to the packaged bar (wake any input-paused external monitors first and confirm they are back):

```bash
omarchy-shell omarchy.monitor wakeDisplays
omarchy bar use omarchy.bar
omarchy restart shell
```
