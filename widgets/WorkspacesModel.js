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
// Use the destination screen's logical size, excluding reserved bar strips.
function previewBounds(monitor, screens, fallback) {
  if (!monitor) return fallback
  var screen = screens.find(function(s) { return s.name === monitor.name })
  if (!screen) return null
  var reserved = monitor.lastIpcObject && monitor.lastIpcObject.reserved
  var left = 0, top = 0, right = 0, bottom = 0
  if (Array.isArray(reserved) && reserved.length >= 4) {
    var l = Number(reserved[0]), t = Number(reserved[1]), r = Number(reserved[2]), b = Number(reserved[3])
    if (l >= 0 && t >= 0 && r >= 0 && b >= 0 && screen.width - l - r > 0 && screen.height - t - b > 0) {
      left = l; top = t; right = r; bottom = b
    }
  }
  return {
    x: monitor.x + left,
    y: monitor.y + top,
    width: screen.width - left - right,
    height: screen.height - top - bottom
  }
}

// Snap Hyprland's scaled tiled gaps onto shared normalized seams so adjacent
// miniature tiles keep an exact uniform pixel gap on every edge.
function _snapAxis(boxes, axis, tol) {
  var sKey = axis === "x" ? "x0" : "y0"
  var eKey = axis === "x" ? "x1" : "y1"
  var csKey = axis === "x" ? "y0" : "x0"
  var ceKey = axis === "x" ? "y1" : "x1"
  var n = boxes.length
  if (n === 0) return

  var edgeCount = n * 2
  var parent = []
  for (var i = 0; i < edgeCount; i++) parent.push(i)
  function find(v) {
    while (parent[v] !== v) { parent[v] = parent[parent[v]]; v = parent[v] }
    return v
  }
  function unite(a, b) {
    var ra = find(a), rb = find(b)
    if (ra !== rb) parent[rb] = ra
  }

  for (var i = 0; i < n; i++) {
    var a = boxes[i]
    for (var j = 0; j < n; j++) {
      if (i === j) continue
      var b = boxes[j]
      var cStart = Math.max(a[csKey], b[csKey])
      var cEnd = Math.min(a[ceKey], b[ceKey])
      if (cEnd - cStart <= 0.002) continue
      var dist = b[sKey] - a[eKey]
      if (dist < -0.005 || dist > tol) continue

      var blocked = false
      for (var k = 0; k < n; k++) {
        if (k === i || k === j) continue
        var c = boxes[k]
        if (Math.min(c[ceKey], cEnd) - Math.max(c[csKey], cStart) <= 0.002) continue
        if (c[sKey] >= a[eKey] - 0.002 && c[eKey] <= b[sKey] + 0.002) {
          blocked = true
          break
        }
      }
      if (!blocked) unite(i * 2 + 1, j * 2)
    }
  }

  var groups = {}
  for (var e = 0; e < edgeCount; e++) {
    var root = find(e)
    var g = groups[root]
    if (!g) {
      g = {edges: [], hasStart: false, hasEnd: false, minStart: Infinity, maxEnd: -Infinity, minPos: Infinity, maxPos: -Infinity}
      groups[root] = g
    }
    var box = boxes[Math.floor(e / 2)]
    var isEnd = (e % 2) === 1
    var pos = isEnd ? box[eKey] : box[sKey]
    g.edges.push(e)
    if (isEnd) { g.hasEnd = true; if (pos > g.maxEnd) g.maxEnd = pos }
    else { g.hasStart = true; if (pos < g.minStart) g.minStart = pos }
    if (pos < g.minPos) g.minPos = pos
    if (pos > g.maxPos) g.maxPos = pos
  }

  var roots = Object.keys(groups)
  for (var r = 0; r < roots.length; r++) {
    var grp = groups[roots[r]]
    var target = null
    if (grp.hasStart && grp.hasEnd) {
      target = Math.max(0, Math.min(1, (grp.maxEnd + grp.minStart) / 2))
    } else if (grp.hasStart && !grp.hasEnd && grp.minPos >= -0.005 && grp.minPos <= tol) {
      target = 0
    } else if (grp.hasEnd && !grp.hasStart && grp.maxPos >= 1 - tol && grp.maxPos <= 1.005) {
      target = 1
    }
    if (target === null) continue
    for (var m = 0; m < grp.edges.length; m++) {
      var edge = grp.edges[m]
      var targetBox = boxes[Math.floor(edge / 2)]
      if ((edge % 2) === 1) targetBox[eKey] = target
      else targetBox[sKey] = target
    }
  }
}

// Convert normalized frames into pixel rectangles inside a (width x height)
// preview canvas so every outer margin and adjacent tiled gap equals `gap`.
function tileRects(frames, width, height, gap) {
  var list = frames || []
  var w = Math.max(0, Math.round(width || 0))
  var h = Math.max(0, Math.round(height || 0))
  var g = Math.max(0, Math.round(gap || 0))
  var tiledIndices = []
  var tiledBoxes = []

  for (var i = 0; i < list.length; i++) {
    if (list[i].layer === 0) {
      tiledIndices.push(i)
      tiledBoxes.push({
        x0: list[i].x,
        y0: list[i].y,
        x1: list[i].x + list[i].width,
        y1: list[i].y + list[i].height
      })
    }
  }

  _snapAxis(tiledBoxes, "x", 0.06)
  _snapAxis(tiledBoxes, "y", 0.06)

  var tiledMap = {}
  for (var t = 0; t < tiledIndices.length; t++) tiledMap[tiledIndices[t]] = tiledBoxes[t]

  var spanW = Math.max(0, w - g)
  var spanH = Math.max(0, h - g)
  var innerW = Math.max(0, w - 2 * g)
  var innerH = Math.max(0, h - 2 * g)
  var rects = []

  for (var i = 0; i < list.length; i++) {
    var frame = list[i]
    if (frame.layer === 2) {
      rects.push({x: g, y: g, width: innerW, height: innerH})
    } else if (frame.layer === 0) {
      var box = tiledMap[i]
      var x0 = box.x1 > box.x0 ? box.x0 : frame.x
      var x1 = box.x1 > box.x0 ? box.x1 : frame.x + frame.width
      var y0 = box.y1 > box.y0 ? box.y0 : frame.y
      var y1 = box.y1 > box.y0 ? box.y1 : frame.y + frame.height
      var px0 = Math.round(x0 * spanW) + g
      var px1 = Math.round(x1 * spanW)
      var py0 = Math.round(y0 * spanH) + g
      var py1 = Math.round(y1 * spanH)
      rects.push({x: px0, y: py0, width: Math.max(0, px1 - px0), height: Math.max(0, py1 - py0)})
    } else {
      var fx0 = g + Math.round(frame.x * innerW)
      var fx1 = g + Math.round((frame.x + frame.width) * innerW)
      var fy0 = g + Math.round(frame.y * innerH)
      var fy1 = g + Math.round((frame.y + frame.height) * innerH)
      rects.push({x: fx0, y: fy0, width: Math.max(0, fx1 - fx0), height: Math.max(0, fy1 - fy0)})
    }
  }
  return rects
}

// Position of the preview card's bar-facing caret along the card's edge,
// matching PopupCard's centering and screen-edge clamping.
function caretOffset(anchorOrigin, anchorSpan, tileCenter, popupSpan, screenSpan, margin, radius, caretSpan) {
  if (!(popupSpan > 0)) return 0
  var ideal = anchorOrigin + anchorSpan / 2 - popupSpan / 2
  var popupPos = screenSpan > 0
    ? Math.max(margin, Math.min(ideal, screenSpan - popupSpan - margin))
    : ideal
  var raw = (anchorOrigin + tileCenter) - Math.round(popupPos)
  var minCenter = radius + caretSpan / 2 + 2
  var maxCenter = popupSpan - radius - caretSpan / 2 - 2
  if (maxCenter < minCenter) return popupSpan / 2
  return Math.max(minCenter, Math.min(maxCenter, raw))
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

// Prefer the Wayland app ID, then Hyprland classes. Only pass plain icon
// names to the shell's icon index, which also accepts paths and URLs.
function appCandidates(win) {
  var data = win && win.lastIpcObject
  var sources = [win && win.wayland && win.wayland.appId, data && data.class, data && data.initialClass]
  var ids = []
  for (var i = 0; i < sources.length; i++) {
    if (typeof sources[i] !== "string") continue
    var id = sources[i].trim()
    var forms = [id, id.toLowerCase()]
    // Omarchy's TUI launcher gives terminals IDs such as org.omarchy.nvim.
    if (id.startsWith("org.omarchy.")) forms.push(id.slice("org.omarchy.".length))
    for (var j = 0; j < forms.length; j++) {
      if (/^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$/.test(forms[j]) && ids.indexOf(forms[j]) === -1)
        ids.push(forms[j])
    }
  }
  return ids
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
