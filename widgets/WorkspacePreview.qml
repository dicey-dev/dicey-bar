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

// Keep the surface still as the pointer scrubs across the row. Only the
// selected workspace owns capture views, and each asks for a single frame.
PopupCard {
  id: root

  required property var workspace
  required property string number
  signal chosen()

  triggerMode: "hover"
  padding: 0
  contentWidth: fittedContentWidth(Style.space(720))
  contentHeight: fittedContentHeight(column.implicitHeight)
  BackgroundEffect.blurRegion: Region {
    item: column
    radius: root.bar ? root.bar.dockedPopupRadius : Style.cornerRadius
  }

  readonly property var bounds: Model.previewBounds(workspace ? workspace.monitor : null, Quickshell.screens, popupScreen)
  readonly property real aspect: bounds && bounds.width > 0 && bounds.height > 0 ? bounds.width / bounds.height : 1
  readonly property var frames: workspace && workspace.monitor ? Model.previewFrames(workspace.toplevels.values, bounds) : []
  readonly property var primary: frames.length ? frames[frames.length - 1].window : null
  readonly property var apps: {
    var ids = []
    for (let i = frames.length - 1; i >= 0 && ids.length < 5; --i) {
      const id = appId(frames[i].window)
      if (ids.indexOf(id) < 0) ids.push(id)
    }
    return ids
  }
  readonly property bool current: !!workspace && workspace.active
  readonly property color ink: Commons.Color.bar.text
  readonly property color tint: Commons.Color.bar.background
  // Keep captions legible even when the compositor has blur switched off.
  readonly property color glassSurface: Qt.rgba(tint.r, tint.g, tint.b, 0.84)

  function appId(win) {
    return win && win.wayland ? win.wayland.appId : ""
  }

  function icon(id) {
    var entry = DesktopEntries.heuristicLookup(id)
    return Quickshell.iconPath(entry ? entry.icon : "", "application-x-executable")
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

    Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

    RowLayout {
      id: header
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width - Style.space(16)
      height: implicitHeight + Style.space(12)
      spacing: Style.space(6)

      Rectangle {
        implicitWidth: Style.space(20)
        implicitHeight: Style.space(18)
        radius: Style.space(4)
        color: Commons.Color.accent

        Caption {
          anchors.centerIn: parent
          text: root.number
          font.weight: Font.Bold
          color: Model.contrastText(Commons.Color.accent, Commons.Color.bar.background, root.ink)
        }
      }

      Caption {
        Layout.fillWidth: true
        text: root.primary ? root.primary.title || root.appId(root.primary) : strings.t("preview.empty")
        font.weight: Font.DemiBold
      }

      Caption {
        text: root.current ? strings.t("preview.current")
          : root.frames.length ? strings.tn("preview.windows", root.frames.length).arg(Commons.I18n.formatNumber(root.frames.length)) : ""
        opacity: 0.86
        font.pixelSize: Style.font.caption
      }
    }

    Item {
      id: desktop
      anchors.horizontalCenter: parent.horizontalCenter
      readonly property real maxHeight: Util.clamp(root.availableCardHeight - root.verticalContentInset
        - header.height - footer.height, 0, Style.space(540))
      width: Math.min(parent.width, Math.floor(maxHeight * root.aspect))
      height: Math.round(width / root.aspect)
      clip: true
      LayoutMirroring.enabled: false

      Image {
        anchors.fill: parent
        source: root.visible && root.bar ? "file://" + root.bar.stateHome + "/omarchy/current/background" : ""
        sourceSize: Qt.size(width, height)
        asynchronous: true
        opacity: root.primary ? 0.55 : 1
        cache: false
        fillMode: Image.PreserveAspectCrop
      }

      Repeater {
        model: root.frames

        ClippingRectangle {
          id: frame
          required property var modelData
          readonly property var win: modelData.window
          x: Math.round(modelData.x * desktop.width)
          y: Math.round(modelData.y * desktop.height)
          width: Math.round(modelData.width * desktop.width)
          height: Math.round(modelData.height * desktop.height)
          color: root.tint
          radius: Style.space(3)

          Image {
            anchors.centerIn: parent
            visible: !still.hasContent
            source: root.icon(root.appId(frame.win))
            width: Math.min(Style.space(24), parent.width, parent.height)
            height: width
            sourceSize: Qt.size(width, height)
          }

          ScreencopyView {
            id: still
            anchors.fill: parent
            captureSource: frame.win ? frame.win.wayland : null
            live: false
          }
        }
      }
    }

    RowLayout {
      id: footer
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width - Style.space(16)
      height: implicitHeight + Style.space(12)
      spacing: Style.space(4)

      Repeater {
        model: root.apps
        Image {
          required property var modelData
          source: root.icon(modelData)
          sourceSize: Qt.size(Style.space(14), Style.space(14))
          Layout.preferredWidth: Style.space(14)
          Layout.preferredHeight: Style.space(14)
        }
      }

      Caption {
        Layout.fillWidth: true
        text: {
          if (!root.primary) return ""
          var id = root.appId(root.primary)
          var entry = DesktopEntries.heuristicLookup(id)
          return entry ? entry.name : id
        }
      }

      Caption {
        text: root.workspace && root.frames.length ? root.workspace.lastIpcObject.tiledLayout || ""
          : root.current ? "" : strings.t("preview.switch")
        opacity: 0.86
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
