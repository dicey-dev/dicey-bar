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

The clock on the focused monitor expands to show the sender, app icon,
summary and message. Critical notifications use the theme's urgent border.
Hover to keep the island open. Otherwise it returns to the clock after about
5.5 seconds (4 for low urgency, 8 for critical).

- **Open a stack.** When several notifications arrive, the newest stays on
  top. Click anywhere on the stack, including **Expand all**, to reveal the
  others as separate cards. This first click opens the stack without launching
  an app. Scroll to reach older cards if the stack is taller than the screen.
  The stack stays open while you read. Choose **Collapse** or press **Esc**
  to fold it back into the clock island.
- **Width.** At the default scale a single notification is 620 px wide, a
  stack is 640 px, and the expanded cards are 680 px. On smaller displays
  they shrink to fit the screen.
- **Act on a notification.** Click a single notification or a card in the
  expanded stack to invoke its default action or focus its app. With Dicey
  Bar's built-in server, right or middle click dismisses the notification.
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
