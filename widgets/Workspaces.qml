pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "WorkspacesModel.js" as Model

// Dicey Bar's workspace switcher: a fixed row of ten tiles per monitor (1-9, 0)
// of borderless pills: a matte well for occupied workspaces and a solid accent
// pill with an auto-contrast numeral for the one the monitor shows. Keeps
// Omarchy's per-monitor blocks and visiting workspaces from unplugged monitors.
BarWidget {
  id: root
  moduleName: "omarchy.workspaces"

  // Every monitor has workspaces 1-10 of its own, which Hyprland numbers in a
  // block of ten per monitor: 1-10, 11-20, and so on (see
  // default/hypr/monitor-workspaces.lua). Each bar shows its own monitor's block.
  readonly property int slots: 10

  readonly property var monitor: {
    var window = root.QsWindow.window
    var screen = window ? window.screen : null
    return screen ? Hyprland.monitorFor(screen) : Hyprland.focusedMonitor
  }
  readonly property string monitorName: root.monitor ? root.monitor.name : ""

  // Connector -> block, from the file Hyprland keeps them in.
  property var blocks: ({})

  function readBlocks(text) {
    var next = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var fields = lines[i].split("\t")
      if (fields.length < 3 || fields[1] === "") continue
      var parsed = parseInt(fields[0], 10)
      if (isFinite(parsed)) next[fields[1]] = parsed
    }
    root.blocks = next
  }

  FileView {
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/monitor-workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readBlocks(text())
    onLoadFailed: root.readBlocks("")
  }

  function blockOf(id) {
    return Model.blockOf(id, root.slots)
  }

  function slotOf(id) {
    return Model.slotOf(id, root.slots)
  }

  function activeWorkspaceId() {
    return root.monitor && root.monitor.activeWorkspace ? root.monitor.activeWorkspace.id : -1
  }

  // Until Hyprland has written the file, the workspace a monitor shows is in
  // its own block.
  readonly property int block: {
    var block = root.blocks[root.monitorName]
    if (block !== undefined) return block
    var active = root.activeWorkspaceId()
    return active > 0 ? root.blockOf(active) : 0
  }

  readonly property var workspaceMap: {
    var values = Hyprland.workspaces.values
    var map = {}
    for (var i = 0; i < values.length; i++) {
      var ws = values[i]
      if (ws) map[ws.id] = ws
    }
    return map
  }

  function workspaceById(id) {
    return root.workspaceMap[id] || null
  }

  // The monitor's ten own workspaces, then any visiting from an unplugged
  // monitor's block, which had no room to join this one's.
  function workspaceIds() {
    var values = Hyprland.workspaces.values
    var list = []
    for (var i = 0; i < values.length; i++) {
      list.push({ id: values[i].id, monitor: values[i].monitor ? values[i].monitor.name : "" })
    }
    return Model.workspaceIds(root.block, root.slots, list, root.monitorName)
  }

  readonly property var ids: workspaceIds()

  function dispatch(expression) {
    if (typeof Hyprland.dispatch === "function") Hyprland.dispatch(expression)
    else if (root.bar) root.bar.run("hyprctl dispatch " + Util.shellQuote(expression))
  }

  function focusWorkspace(id) {
    if (root.blockOf(id) === root.block) {
      root.dispatch("o.workspaces.focus(" + root.slotOf(id) + ", \"" + root.monitorName + "\")")
    } else {
      root.dispatch("hl.dsp.focus({ workspace = \"" + id + "\" })")
    }
  }

  // A wheel notch moves one entry along the row, and a touchpad adds up its
  // smaller deltas until they make a notch's worth.
  property real wheelAccumulator: 0

  function scrollWorkspaces(delta) {
    var wheel = Util.wheelSteps(root.wheelAccumulator, delta)
    root.wheelAccumulator = wheel.remainder
    if (wheel.steps === 0) return

    // Holds at either end rather than wrapping, so a touchpad swipe that runs
    // long stops on the last workspace.
    var ids = root.ids
    var index = ids.indexOf(root.activeWorkspaceId())
    if (index === -1) return
    var target = ids[Util.clamp(index - wheel.steps, 0, ids.length - 1)]
    if (target !== ids[index]) {
      root.focusWorkspace(target)
      if (root.canPreview) {
        if (root.previewOpen) Hyprland.refreshToplevels()
        showPreview(target)
      }
    } else if (root.previewOpen && root.canPreview) {
      showPreview(target)
    }
  }

  // Clicking the workspace a monitor shows cycles its layout, as Super + L
  // does. The layout commands act on the focused workspace, so a click on
  // another monitor's bar focuses that monitor first.
  function cycleLayout() {
    if (!root.bar) return
    var command = "omarchy-hyprland-workspace-layout-toggle"
    if (root.monitor && !root.monitor.focused) {
      command = "hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ monitor = \"" + root.monitorName + "\" })") + " >/dev/null && " + command
    }
    root.bar.run(command)
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      // Quickshell credits every workspace switch to the focused monitor, as
      // the event doesn't say which one switched, and misses the workspace a
      // monitor falls back to when its own is moved away. Moving workspaces
      // between monitors switches the others, so ask Hyprland for the truth.
      // A workspace that changes number is only learned by asking too. Every
      // bar shares what Hyprland answers, so one asks after a plain switch.
      var isFocused = root.monitor !== null && root.monitor.focused
      var switched = name === "workspacev2" && isFocused
      if (switched || (isFocused && (name === "moveworkspacev2" || name === "changeworkspaceid"))) {
        Hyprland.refreshMonitors()
        Hyprland.refreshWorkspaces()
      }
    }
  }

  readonly property color fg: root.bar ? root.bar.barForeground : Commons.Color.bar.text
  readonly property color bg: root.bar ? root.bar.background : Commons.Color.bar.background
  readonly property color ac: Commons.Color.accent
  readonly property bool colorAnimationEnabled: !root.bar || root.bar.foregroundAnimationEnabled
  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)
  readonly property var metrics: Model.tileMetrics(root.barSize, Style.space(2), Style.bar.iconCanvas, Style.font.body,
    Style.space(2), Style.space(4), Style.space(6), Style.space(18), root.vertical)

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  // Share one passive popup across the row, lazy-loaded on first preview so
  // monitors where workspaces are never hovered allocate zero popup chrome.
  property Item hoveredTile: null
  property int previewId: 0
  property bool previewOpen: false
  property bool previewRequested: false
  readonly property int openPanelIndicatorWidth: metrics.tileWidth
  readonly property int openPanelIndicatorHeight: metrics.tileHeight
  readonly property real openPanelIndicatorOffset: {
    var tile = tiles.itemAt(ids.indexOf(previewId))
    if (!tile) return 0
    return vertical ? tile.y + (tile.height - height) / 2 : tile.x + (tile.width - width) / 2
  }
  readonly property bool canPreview: visible && !underFullscreen && setting("preview", true) !== false
    && !!bar && !bar.barHidden && !bar.barDragSource && (!bar.activePopout || bar.activePopout === root)

  // Shared font metrics across all tiles (2 objects instead of 10 per monitor),
  // avoiding per-switch glyph bounding-box recalculations.
  readonly property string tileFontFamily: root.bar ? root.bar.fontFamily : Style.font.family
  FontMetrics {
    id: numeralMetricsMedium
    font.family: root.tileFontFamily
    font.pixelSize: Style.font.body
    font.weight: Font.Medium
  }
  FontMetrics {
    id: numeralMetricsBold
    font.family: root.tileFontFamily
    font.pixelSize: Style.font.body
    font.weight: Font.Bold
  }
  readonly property real numeralOffsetMedium: (numeralMetricsMedium.descent - numeralMetricsMedium.ascent + numeralMetricsMedium.tightBoundingRect("0").height) / 2
  readonly property real numeralOffsetBold: (numeralMetricsBold.descent - numeralMetricsBold.ascent + numeralMetricsBold.tightBoundingRect("0").height) / 2

  function close() {
    dwell.stop()
    previewOpen = false
  }

  function showPreview(id) {
    if (!(id > 0) || !canPreview) return
    dwell.stop()
    if (!previewOpen) {
      // Resize and layout changes don't always send updated geometry.
      Hyprland.refreshToplevels()
      Hyprland.refreshWorkspaces()
    }
    previewId = id
    previewRequested = true
    previewOpen = true
  }

  function previewTile(tile) {
    if (!tile || !tile.tooltipHovered) return
    showPreview(tile.workspaceId)
  }

  onCanPreviewChanged: if (!canPreview) close()
  onIdsChanged: if (previewId && ids.indexOf(previewId) < 0) close()
  onHoveredTileChanged: {
    dwell.stop()
    if (!hoveredTile) return
    if (previewOpen) previewTile(hoveredTile)
    else dwell.start()
  }

  Timer {
    id: dwell
    interval: 220
    onTriggered: root.previewTile(root.hoveredTile)
  }

  Timer {
    interval: 180
    running: root.previewOpen && !root.hoveredTile && !(previewLoader.item && previewLoader.item.containsMouse)
    onTriggered: root.close()
  }

  Loader {
    id: previewLoader
    active: root.previewRequested
    sourceComponent: Component {
      WorkspacePreview {
        id: preview
        open: root.previewOpen
        anchorItem: root
        targetTile: tiles.itemAt(root.ids.indexOf(root.previewId))
        bar: root.bar
        owner: root
        workspace: visible ? root.workspaceById(root.previewId) : null
        number: Model.label(root.previewId, root.slots)
        onChosen: {
          if (root.previewId > 0 && root.previewId !== root.activeWorkspaceId()) root.focusWorkspace(root.previewId)
          root.close()
        }
      }
    }
  }

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : root.ids.length
    columnSpacing: root.vertical ? 0 : Style.space(2)
    rowSpacing: root.vertical ? Style.space(2) : 0

    Repeater {
      id: tiles
      // A count, not the id list, so tiles survive workspaces coming and going
      // and their colors fade instead of being rebuilt.
      model: root.ids.length

      WidgetButton {
        id: tileButton

        required property int index
        readonly property int workspaceId: root.ids[index] || 0
        readonly property var workspace: root.workspaceById(workspaceId)
        readonly property bool occupied: workspace !== null && workspace.toplevels.values.length > 0
        readonly property bool shown: root.monitor !== null && root.monitor.activeWorkspace !== null && root.monitor.activeWorkspace.id === workspaceId
        // A gap sets visiting workspaces apart from the monitor's own.
        readonly property bool firstGuest: index === root.slots
        readonly property var tileStyle: Model.tileStyle(root.fg, root.bg, root.ac, shown, occupied, tooltipHovered)

        Layout.leftMargin: firstGuest && !root.vertical ? Style.space(6) : 0
        Layout.topMargin: firstGuest && root.vertical ? Style.space(6) : 0

        bar: root.bar
        text: Model.label(workspaceId, root.slots)
        labelVisible: false
        fontSize: Style.font.body
        fixedWidth: root.metrics.slotWidth
        fixedHeight: root.metrics.slotHeight
        onTooltipHoveredChanged: {
          if (tooltipHovered) root.hoveredTile = tileButton
          else if (root.hoveredTile === tileButton) root.hoveredTile = null
        }
        onPressed: function() {
          root.close()
          if (shown) root.cycleLayout()
          else if (workspaceId > 0) root.focusWorkspace(workspaceId)
        }
        onWheelMoved: function(delta) { root.scrollWorkspaces(delta) }

        Rectangle {
          id: tile
          anchors.centerIn: parent
          width: root.metrics.tileWidth
          height: root.metrics.tileHeight
          radius: root.metrics.radius
          color: tileButton.tileStyle.fill
          scale: tileButton.pressScale

          Behavior on color {
            enabled: root.colorAnimationEnabled
            ColorAnimation { duration: Style.duration(140); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }
          Text {
            id: numeral
            textFormat: Text.PlainText
            anchors.centerIn: parent
            // Center the figure height rather than the line box, which keeps
            // room for descenders and would sit the digit high in the tile.
            anchors.verticalCenterOffset: tileButton.tileStyle.bold ? root.numeralOffsetBold : root.numeralOffsetMedium
            text: tileButton.text
            color: tileButton.tileStyle.textColor
            font.family: tileButton.fontFamily
            font.pixelSize: Style.font.body
            font.weight: tileButton.tileStyle.bold ? Font.Bold : Font.Medium
            renderType: Text.NativeRendering
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter

            Behavior on color {
              enabled: root.colorAnimationEnabled
              ColorAnimation { duration: Style.duration(140); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
          }
        }
      }
    }
  }
}
