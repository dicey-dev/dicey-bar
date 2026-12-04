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

// Hairline occupied + frosted focus. Clear states keep the foreground's hue at
// zero alpha so fades never dip through black. Every tile draws a constant
// 1px border; an empty tile's is fully transparent at rest so its colour can
// fade in and out instead of the width snapping.
function tileStyle(fg, ac, shown, occupied, hovered) {
  if (shown) {
    return {
      fill: Qt.rgba(ac.r, ac.g, ac.b, hovered ? 0.33 : 0.26),
      borderColor: ac,
      textColor: fg,
      bold: true,
      highlight: true
    }
  }

  if (occupied) {
    return {
      fill: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.07 : 0.035),
      borderColor: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.42 : 0.24),
      textColor: fg,
      bold: false,
      highlight: false
    }
  }

  return {
    fill: Qt.rgba(fg.r, fg.g, fg.b, 0),
    borderColor: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.14 : 0),
    textColor: Qt.rgba(fg.r, fg.g, fg.b, hovered ? 0.62 : 0.25),
    bold: false,
    highlight: false
  }
}
