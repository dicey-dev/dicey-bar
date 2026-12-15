pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "WorkspacesModel.js" as Model

// A headerless spatial map: evenly spaced glass tiles at each window's layout
// position over the dimmed wallpaper, with a centered app icon and a quiet
// footer that inspects the focused or hovered window.
PopupCard {
  id: root

  required property var workspace
  required property string number
  signal chosen()

  triggerMode: "hover"
  padding: 0
  contentWidth: fittedContentWidth(Style.space(360))
  contentHeight: fittedContentHeight(column.implicitHeight)
  BackgroundEffect.blurRegion: Region {
    item: column
    radius: root.bar ? root.bar.dockedPopupRadius : Style.cornerRadius
  }

  readonly property var bounds: Model.previewBounds(workspace ? workspace.monitor : null, Quickshell.screens, popupScreen)
  readonly property real aspect: bounds && bounds.width > 0 && bounds.height > 0 ? bounds.width / bounds.height : 1
  readonly property var frames: workspace && workspace.monitor ? Model.previewFrames(workspace.toplevels.values, bounds) : []
  // Most recently focused window on this workspace; the topmost frame otherwise.
  readonly property var primary: {
    if (!frames.length) return null
    return frames.reduce((best, frame) => frame.rank <= best.rank ? frame : best).window
  }
  property var hoveredWindow: null
  readonly property var activeWindow: hoveredWindow || primary
  readonly property var activeApp: activeWindow ? resolve(activeWindow) : null
  readonly property string activeTitle: {
    if (!activeWindow) return ""
    const title = String(activeWindow.title || "").trim()
    return title && activeApp && title !== activeApp.name ? title : ""
  }
  readonly property bool current: !!workspace && workspace.active
  readonly property color ink: Commons.Color.bar.text
  readonly property color tint: Commons.Color.bar.background
  // Keep captions legible even when the compositor has blur switched off.
  readonly property color glassSurface: Qt.rgba(tint.r, tint.g, tint.b, 0.84)

  onWorkspaceChanged: hoveredWindow = null
  onVisibleChanged: if (!visible) hoveredWindow = null

  // Use the same theme index and fallback as the Omarchy dock.
  function resolve(win) {
    const ids = Model.appCandidates(win)
    let entry = null
    for (let i = 0; !entry && i < ids.length; ++i)
      entry = DesktopEntries.heuristicLookup(ids[i])
    const icons = entry && entry.icon ? [entry.icon, ...ids] : ids
    const library = root.bar?.shell?.appLibrary
    const icon = library ? library.iconSource(icons) : Quickshell.iconPath(icons[0] || "", "application-x-executable")
    return {icon: icon, name: entry?.name || ids[0] || ""}
  }

  component Caption: Text {
    textFormat: Text.PlainText
    color: root.ink
    font.family: Style.font.family
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
    maximumLineCount: 1
  }

  Column {
    id: column
    width: parent.width
    topPadding: Style.space(8)

    Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

    ClippingRectangle {
      id: desktop
      anchors.horizontalCenter: parent.horizontalCenter
      readonly property real maxHeight: Util.clamp(root.availableCardHeight - root.verticalContentInset
        - column.topPadding - footer.height, 0, Style.space(270))
      readonly property var rects: Model.tileRects(root.frames, width, height, Style.space(6))
      width: Math.min(parent.width - Style.space(16), Math.floor(maxHeight * root.aspect))
      height: Math.round(width / root.aspect)
      radius: Style.space(10)
      color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.06)
      LayoutMirroring.enabled: false

      Image {
        anchors.fill: parent
        source: root.visible && root.bar ? "file://" + root.bar.stateHome + "/omarchy/current/background" : ""
        sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
        asynchronous: true
        cache: false
        fillMode: Image.PreserveAspectCrop
      }

      Rectangle {
        anchors.fill: parent
        color: Qt.rgba(root.tint.r, root.tint.g, root.tint.b, 0.50)
      }

      Rectangle {
        anchors.centerIn: parent
        visible: !root.frames.length
        width: Style.space(40)
        height: width
        radius: Style.space(10)
        color: Qt.tint(Qt.rgba(root.tint.r, root.tint.g, root.tint.b, 0.72),
          Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.08))

        Caption {
          anchors.centerIn: parent
          text: root.number
          font.pixelSize: Style.font.title
          font.weight: Font.DemiBold
          opacity: 0.84
        }
      }

      Repeater {
        model: root.frames

        Rectangle {
          id: frame
          required property var modelData
          required property int index
          readonly property var rect: desktop.rects[index] || ({x: 0, y: 0, width: 0, height: 0})
          readonly property var app: root.resolve(modelData.window)
          readonly property bool focused: modelData.window === root.primary
          readonly property bool hovered: tileHover.hovered
          readonly property bool labeled: app.name !== "" && width >= Style.space(52) && height >= Style.space(52)
          readonly property real labelHeight: labeled ? caption.implicitHeight + Style.space(4) : 0
          readonly property real iconPad: labeled ? Style.space(14) : Style.space(8)
          readonly property real iconSize: Math.floor(Util.clamp(Math.min(width, height - labelHeight) - iconPad, 0, Style.space(44)))
          readonly property color baseSurface: Qt.rgba(root.tint.r, root.tint.g, root.tint.b,
            modelData.layer === 1 ? 0.86 : focused ? 0.78 : 0.72)

          x: rect.x
          y: rect.y
          width: rect.width
          height: rect.height
          radius: Math.min(Style.space(8), Math.max(Style.space(3), Math.floor(Math.min(width, height) / 4)))
          color: focused
            ? Qt.tint(baseSurface, Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, hovered ? 0.40 : 0.30))
            : Qt.tint(baseSurface, Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                hovered ? (modelData.layer === 1 ? 0.24 : 0.18) : (modelData.layer === 1 ? 0.15 : 0.08)))

          Behavior on color {
            enabled: !Style.reduceMotion
            ColorAnimation { duration: Style.duration(120); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }

          HoverHandler {
            id: tileHover
            onHoveredChanged: {
              if (hovered) root.hoveredWindow = frame.modelData.window
              else if (root.hoveredWindow === frame.modelData.window) root.hoveredWindow = null
            }
          }

          Column {
            anchors.centerIn: parent
            width: Math.max(0, parent.width - Style.space(8))
            spacing: Style.space(4)

            Image {
              anchors.horizontalCenter: parent.horizontalCenter
              visible: frame.iconSize >= Style.space(12)
              source: frame.app.icon
              width: frame.iconSize
              height: width
              sourceSize: Qt.size(Math.max(1, width * 2), Math.max(1, height * 2))
              fillMode: Image.PreserveAspectFit
              smooth: true
              opacity: frame.focused || frame.hovered ? 1 : 0.9
            }

            Caption {
              id: caption
              width: parent.width
              visible: frame.labeled
              horizontalAlignment: Text.AlignHCenter
              text: frame.app.name
              font.pixelSize: frame.width < Style.space(100) ? Style.font.bodySmall : Style.font.body
              font.weight: frame.focused ? Font.DemiBold : Font.Normal
              opacity: frame.focused || frame.hovered ? 1 : 0.9
            }
          }
        }
      }
    }

    RowLayout {
      id: footer
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width - Style.space(16)
      height: implicitHeight + Style.space(14)
      spacing: Style.space(6)

      Image {
        visible: !!root.activeApp
        source: root.activeApp ? root.activeApp.icon : ""
        Layout.preferredWidth: Style.space(14)
        Layout.preferredHeight: Style.space(14)
        sourceSize: Qt.size(Style.space(28), Style.space(28))
        fillMode: Image.PreserveAspectFit
        smooth: true
      }

      Caption {
        visible: !!root.activeApp && root.activeApp.name !== ""
        Layout.fillWidth: root.activeTitle === ""
        Layout.maximumWidth: root.activeTitle === "" ? Number.POSITIVE_INFINITY : footer.width * 0.45
        text: root.activeApp ? root.activeApp.name : ""
        font.pixelSize: Style.font.caption
        font.weight: Font.DemiBold
      }

      Caption {
        visible: root.activeTitle !== "" || !root.activeApp || root.activeApp.name === ""
        Layout.fillWidth: true
        text: root.activeWindow ? (root.activeTitle || String(root.activeWindow.title || "")) : strings.t("preview.empty")
        opacity: 0.72
        font.pixelSize: Style.font.caption
      }

      Caption {
        text: root.current ? strings.t("preview.current") : strings.t("preview.switch")
        opacity: 0.72
        font.pixelSize: Style.font.caption
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: root.chosen()
  }
}
