.pragma library

// Slot and tile-style math for the workspace switcher, kept free of Hyprland
// and theme objects so it can be tested under qmltestrunner.

// Every monitor owns a block of ten workspaces (1-10, 11-20, ...), numbered on
// the bar 1-9 and 0.
function blockOf(id, slots) {
  return Math.floor((id - 1) / slots)
}

function slotOf(id, slots) {
  return (id - 1) % slots + 1
}

function label(id, slots) {
  if (!(id > 0)) return ""
  var slot = slotOf(id, slots)
  return slot === slots ? "0" : String(slot)
}

// A number can still be shown on its home bar after the workspace moves.
// Use the destination screen's logical size, including scale and rotation.
function previewBounds(monitor, screens, fallback) {
  if (!monitor) return fallback
  var screen = screens.find(function(s) { return s.name === monitor.name })
  if (!screen) return null
  return {x: monitor.x, y: monitor.y, width: screen.width, height: screen.height}
}

// Hyprland reports global logical coordinates, including negative origins.
// Keep partially visible windows intact and let the miniature clip the edges.
function previewFrames(windows, monitor) {
  var frames = []
  if (!monitor || !(monitor.width > 0 && monitor.height > 0)) return frames
  for (var i = 0; i < windows.length; i++) {
    var data = windows[i].lastIpcObject
    if (!data || data.hidden || data.mapped === false || !data.at || !data.size) continue
    var x = (data.at[0] - monitor.x) / monitor.width
    var y = (data.at[1] - monitor.y) / monitor.height
    var w = data.size[0] / monitor.width
    var h = data.size[1] / monitor.height
    if (w <= 0 || h <= 0 || x + w <= 0 || y + h <= 0 || x >= 1 || y >= 1) continue
    // Paint back to front. An unranked client has never received focus.
    frames.push({window: windows[i], x: x, y: y, width: w, height: h,
      layer: data.fullscreen ? 2 : data.floating ? 1 : 0,
      rank: data.focusHistoryID >= 0 ? data.focusHistoryID : Number.MAX_VALUE, index: i})
  }
  return frames.sort(function(a, b) { return a.layer - b.layer || b.rank - a.rank || a.index - b.index })
}

// All of the monitor's own slots, empty or not, then any workspaces visiting
// from an unplugged monitor's block. `workspaces` is a list of
// { id, monitor } with the monitor's connector name.
function workspaceIds(block, slots, workspaces, monitorName) {
  var ids = []
  for (var slot = 1; slot <= slots; slot++) ids.push(block * slots + slot)

  var guests = []
  var list = workspaces || []
  for (var i = 0; i < list.length; i++) {
    var id = list[i].id
    if (id <= 0 || blockOf(id, slots) === block || guests.indexOf(id) !== -1) continue
    if (monitorName !== "" && list[i].monitor === monitorName) guests.push(id)
  }

  guests.sort(function(left, right) { return left - right })
  return ids.concat(guests)
}

// Tile geometry from the shell's own tokens, so the tiles sit in the island
// with the same top and bottom padding as the bar's icon canvas and follow the
// system font size. `islandInset` is what Bar.qml takes off the bar for each
// island (Style.space(2)); the space* arguments are Style.space(n) values.
function tileMetrics(barSize, islandInset, iconCanvas, fontBody, space2, space4, space6, space18, vertical) {
  var island = Math.max(1, barSize - islandInset)
  // As tall as an icon canvas or the numeral plus breathing room, whichever is
  // larger, keeping at least space6 of padding in the island, and never
  // shorter than the numeral itself when the bar is pinned below the font.
  var across = Math.min(island - space6, Math.max(iconCanvas, fontBody + space4))
  across = Math.max(Math.min(island, fontBody), across)
  var along = Math.max(across + space2, space18)

  var tileWidth = vertical ? across : along
  var tileHeight = vertical ? along : across
  return {
    islandHeight: island,
    tileWidth: tileWidth,
    tileHeight: tileHeight,
    slotWidth: vertical ? barSize : tileWidth,
    slotHeight: vertical ? tileHeight : barSize,
    radius: Math.min(space4, Math.floor(Math.min(tileWidth, tileHeight) / 2))
  }
}

// WCAG 2.x relative luminance of an sRGB color (alpha ignored).
function relativeLuminance(c) {
  function channel(v) {
    return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)
  }
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
}

function contrastRatio(a, b) {
  var la = relativeLuminance(a), lb = relativeLuminance(b)
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05)
}

// The numeral color for a solid `fill`: whichever theme color (bar background
// or foreground) reads better on it, as long as that meets WCAG AA (4.5:1);
// otherwise near-black ink or near-white, whichever contrasts more.
function contrastText(fill, bg, fg) {
  var onBg = contrastRatio(fill, bg), onFg = contrastRatio(fill, fg)
  var theme = onBg >= onFg ? bg : fg
  if (Math.max(onBg, onFg) >= 4.5) return Qt.rgba(theme.r, theme.g, theme.b, 1)

  var ink = Qt.rgba(0.07, 0.07, 0.08, 1)
  var white = Qt.rgba(0.98, 0.98, 0.98, 1)
  return contrastRatio(fill, ink) >= contrastRatio(fill, white) ? ink : white
}

// Borderless pills: a solid accent pill with an auto-contrast bold numeral for
// the workspace the monitor shows, a quiet matte well for occupied ones, and
// nothing for empty ones. Clear states keep the foreground's hue at zero alpha
// so fades never dip through black.
function tileStyle(fg, bg, ac, shown, occupied, hovered) {
  if (shown) {
    // Hover lifts the pill 10% toward the foreground, which reads as a lift on
    // dark themes and a deepen on light ones.
    var lift = hovered ? 0.10 : 0
    var fill = Qt.rgba(ac.r + (fg.r - ac.r) * lift, ac.g + (fg.g - ac.g) * lift,
      ac.b + (fg.b - ac.b) * lift, 1)
    return {
      fill: fill,
      textColor: contrastText(fill, bg, fg),
      bold: true
    }
  }

  if (occupied) {
    return {
      fill: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.18 : 0.10),
      textColor: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 1.0 : 0.88),
      bold: false
    }
  }

  return {
    fill: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.06 : 0),
    textColor: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.65 : 0.28),
    bold: false
  }
}
