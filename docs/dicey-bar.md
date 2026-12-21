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
Hover to keep the island open. Otherwise the transient toast returns to the
clock after about 5.5 seconds (4 for low urgency, 8 for critical) while
keeping non-ephemeral notifications parked in the inbox so their actions remain
usable.

- **Meniscus + count indicator.** While parked or silenced notifications wait,
  the center clock island shows a luminous 2px bottom edge highlight (top edge
  on bottom bars) whose width scales with volume, paired with an inline count
  chip inside the bar height (zero overlap with window tabs). Opening the
  waterfall marks items seen—softening the highlight to a quiet outline while
  keeping the honest count until dismissed or activated.
- **New arrivals when >1 total.** Whenever a fresh notification arrives while
  others are parked in the inbox, the popup indicates the full waiting count
  (`+N more`) and peeking cards. Click the stack to unfold the waterfall.
- **Open & close the waterfall on demand (zero config, collision-free).**
  - **Keybinds:** `SUPER + CTRL + ,` (Omarchy's built-in `notifications.keyboard`)
    and **`SUPER + N`** (registered live at runtime without editing
    `~/.config/hypr/bindings.lua`, shown in Omarchy's `SUPER + K` keybindings
    menu, never overwriting an existing user binding, and removed cleanly on
    unload). Inside the waterfall: `j`/`k` or arrows, `Enter`, `Space` to
    expand/fold a group, `d` to dismiss, `m` to toggle DND, `Esc` to close.
  - **Trackpad gestures:** two-finger scroll down on the center clock island,
    plus **`4-finger swipe UP`** registered live at runtime (the unused
    4-finger cardinal swipe in Omarchy's defaults; never overwrites a user
    gesture and removed cleanly on unload). Set `"notificationShortcuts": false`
    under `bar` in `shell.json` to opt out of runtime shortcut registration.
  - **Click:** click the inline count beside the clock.
  - **Animations & layout:** opening smoothly morphs the center island while
    cards pour out in staggered waterfall order; every card shares equal width
    (`680 px` at default scale) and grows naturally for multi-line messages
    inside one keyed scrollable list reaching all the way to the bottom edge
    of the screen, with the scrollbar floating cleanly in the right gutter and
    the command dock pill (`N notifications · DND · Clear all · Close Esc`)
    living as the last scrollable item at the end of the list (non-sticky).
    Dismissing a card glides remaining cards up cleanly via FLIP visual
    offsets, and closing runs a reversed waterfall cascade before morphing the
    anchor card back into the clock island.
- **Groupable cards with sticky headers.** Two or more notifications from the
  same sender collapse into a stacked card (`N messages ⌄`) whose visual stack
  reflects real depth (2 cards for 2 items, 3 cards for 3 items, and 3 cards
  plus a centered three-dot overflow indicator for 4+), unfolding smoothly in
  staggered waterfall order into clean, full-width individual cards linked by a
  continuous left accent rail with airy `10 px` intra-group spacing and clear
  `26 px` separation between groups. Each expanded group renders a clean,
  borderless typographic header (app icon, name, muted count, and minimal
  collapse chevron) that pins smoothly to the top edge with a flat frosted veil
  while earlier cards scroll past (and pushes away as the group's final card
  leaves), while `Esc` always closes the entire notification panel in one
  reverse cascade.
- **Native frosted-glass backdrop (Soft Vapor Blur):** opening the notification
  center always activates a native `BackgroundEffect.blurRegion` +
  `HyprlandWindow.opacity` bright, vibrant high-radius vapor blur (`size >= 14`,
  `passes >= 4`, `vibrancy >= 0.72`, `brightness >= 1.06`, airy accent-tinted
  wash) paired with translucent frosted glass cards, sticky headers, and dock
  (`56–64%` surface opacity, luminous upper sheen, and top specular hairline)
  that dissolve smoothly with the waterfall (passive toasts stay unblurred, and
  Hyprland's original blur settings are restored when the panel closes without
  overwriting concurrent manual edits).
- **Act on a notification.** Click a single notification or a card in the
  expanded waterfall to invoke its default action or focus its app. With Dicey
  Bar's built-in server, hover any card or collapsed group and two-finger swipe
  left or right on a touchpad to slide it away in that direction, or right/middle
  click (or press `d`/`Delete`) to dismiss it; **Clear all** clears the inbox
  with a two-step safeguard.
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
