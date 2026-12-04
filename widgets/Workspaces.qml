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
// with hairline-outlined occupied workspaces and a frosted accent tile for the
// one the monitor shows. Keeps Omarchy's per-monitor blocks and visiting
// workspaces from unplugged monitors.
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

  function workspaceById(id) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].id === id) return values[i]
    }

    return null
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
    if (root.bar) root.bar.run("hyprctl dispatch " + Util.shellQuote(expression))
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
    if (target !== ids[index]) root.focusWorkspace(target)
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
      var switched = name === "workspacev2" && root.monitor !== null && root.monitor.focused
      if (switched || name === "moveworkspacev2" || name === "changeworkspaceid") {
        Hyprland.refreshMonitors()
        Hyprland.refreshWorkspaces()
      }
    }
  }

  readonly property color fg: root.bar ? root.bar.barForeground : Commons.Color.bar.text
  readonly property color ac: Commons.Color.accent
  readonly property bool colorAnimationEnabled: !root.bar || root.bar.foregroundAnimationEnabled
  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : root.ids.length
    columnSpacing: root.vertical ? 0 : Style.space(2)
    rowSpacing: root.vertical ? Style.space(2) : 0

    Repeater {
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
        readonly property var tileStyle: Model.tileStyle(root.fg, root.ac, shown, occupied, tooltipHovered)

        Layout.leftMargin: firstGuest && !root.vertical ? Style.space(6) : 0
        Layout.topMargin: firstGuest && root.vertical ? Style.space(6) : 0

        bar: root.bar
        text: Model.label(workspaceId, root.slots)
        labelVisible: false
        fixedWidth: root.vertical ? root.barSize : Style.space(20)
        fixedHeight: root.vertical ? Style.space(20) : root.barSize
        onPressed: function() {
          if (shown) root.cycleLayout()
          else if (workspaceId > 0) root.focusWorkspace(workspaceId)
        }
        onWheelMoved: function(delta) { root.scrollWorkspaces(delta) }

        Rectangle {
          id: tile
          anchors.centerIn: parent
          width: root.vertical ? Math.min(root.barSize - Style.space(4), Style.space(20)) : Style.space(20)
          height: root.vertical ? Style.space(20) : Math.min(root.barSize - Style.space(4), Style.space(20))
          radius: Style.space(4)
          color: tileButton.tileStyle.fill
          border.width: 1
          border.color: tileButton.tileStyle.borderColor
          scale: tileButton.pressScale

          Behavior on color {
            enabled: root.colorAnimationEnabled
            ColorAnimation { duration: Style.duration(140); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }
          Behavior on border.color {
            enabled: root.colorAnimationEnabled
            ColorAnimation { duration: Style.duration(140); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }

          // Inner top highlight on the focused tile, kept clear of the corners.
          Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: tile.radius
            anchors.rightMargin: tile.radius
            height: 1
            color: Qt.rgba(1, 1, 1, 0.10)
            opacity: tileButton.tileStyle.highlight ? 1 : 0

            Behavior on opacity {
              enabled: root.colorAnimationEnabled
              NumberAnimation { duration: Style.duration(140); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
          }

          Text {
            id: numeral
            textFormat: Text.PlainText
            anchors.centerIn: parent
            // Center the figure height rather than the line box, which keeps
            // room for descenders and would sit the digit high in the tile.
            anchors.verticalCenterOffset: (numeralMetrics.descent - numeralMetrics.ascent + numeralMetrics.tightBoundingRect("0").height) / 2
            text: tileButton.text
            color: tileButton.tileStyle.textColor
            font.family: tileButton.fontFamily
            font.pixelSize: tileButton.fontSize
            font.weight: tileButton.tileStyle.bold ? Font.Bold : Font.Medium
            renderType: Text.NativeRendering
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter

            Behavior on color {
              enabled: root.colorAnimationEnabled
              ColorAnimation { duration: Style.duration(140); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
          }

          FontMetrics {
            id: numeralMetrics
            font: numeral.font
          }
        }
      }
    }
  }
}
