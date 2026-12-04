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

// Borderless pills: a frosted accent fill for the workspace the monitor shows,
// a soft matte well for occupied ones, and nothing for empty ones. Clear
// states keep the foreground's hue at zero alpha so fades never dip through
// black.
function tileStyle(fg, ac, shown, occupied, hovered) {
  if (shown) {
    return {
      fill: Qt.rgba(ac.r, ac.g, ac.b, hovered ? 0.42 : 0.34),
      textColor: fg,
      bold: true
    }
  }

  if (occupied) {
    return {
      fill: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.17 : 0.11),
      textColor: fg,
      bold: false
    }
  }

  return {
    fill: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.06 : 0),
    textColor: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.65 : 0.28),
    bold: false
  }
}
