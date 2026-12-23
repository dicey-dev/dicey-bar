import Quickshell
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../NotificationIslandModel.js" as IslandModel

// Clean, borderless typographic header for an expanded notification group.
// Identical transparent appearance whether inline or pinned sticky at the top
// of the viewport (NotificationWaterfall clips scrolling cards cleanly at the
// header's bottom edge so the scrim shows through unchanged). Text carries a thin
// background-colored outline because the scrim thins out away from the bar.
Item {
  id: headerRoot
  objectName: pinned ? "stickyGroupHeader" : "inlineGroupHeader"

  required property var bar
  property var item: null
  property string groupId: ""
  property int groupCount: 0
  property bool pinned: false
  property bool interactive: true
  property real cardRadius: Style.space(12)
  property real padX: Style.space(14)

  signal collapseClicked()

  readonly property string appTitle: IslandModel.senderLabel(item)
  readonly property int iconSize: Style.space(16)
  readonly property string iconSource: {
    let names = IslandModel.iconNames(item)
    for (let i = 0; i < names.length; i++) {
      let path = Quickshell.iconPath(names[i], true)
      if (path) return path
    }
    return ""
  }

  implicitHeight: Style.space(30)

  HoverHandler {
    id: headerHover
    enabled: headerRoot.interactive
  }

  MouseArea {
    id: headerMouse
    anchors.fill: parent
    enabled: headerRoot.interactive
    cursorShape: Qt.PointingHandCursor
    onClicked: function(mouse) {
      mouse.accepted = true
      headerRoot.collapseClicked()
    }
  }

  Item {
    anchors.fill: parent
    anchors.leftMargin: Style.space(4)
    anchors.rightMargin: Style.space(4)

    Item {
      id: iconSlot
      width: headerRoot.iconSize
      height: width
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter

      Image {
        id: appIcon
        anchors.fill: parent
        source: headerRoot.iconSource
        sourceSize.width: width * 2
        sourceSize.height: height * 2
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        visible: status === Image.Ready
      }

      Text {
        anchors.centerIn: parent
        visible: !appIcon.visible
        textFormat: Text.PlainText
        style: Text.Outline
        styleColor: headerRoot.bar.background
        text: "\u{f009a}"
        color: Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.72)
        font.family: headerRoot.bar.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }

    Text {
      id: titleText
      anchors.left: iconSlot.right
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      width: Math.min(implicitWidth, Math.max(0, collapseBtn.x - x - countText.implicitWidth - Style.space(14)))
      textFormat: Text.PlainText
      style: Text.Outline
      styleColor: headerRoot.bar.background
      text: headerRoot.appTitle
      color: headerHover.hovered
        ? headerRoot.bar.foreground
        : Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.90)
      font.family: headerRoot.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
      elide: Text.ElideRight
      maximumLineCount: 1
    }

    Text {
      id: countText
      visible: headerRoot.groupCount > 0
      anchors.left: titleText.right
      anchors.leftMargin: Style.space(7)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      style: Text.Outline
      styleColor: headerRoot.bar.background
      text: "\u00b7 " + headerRoot.groupCount
      color: Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.48)
      font.family: headerRoot.bar.fontFamily
      font.pixelSize: Style.font.caption
    }

    // Minimal, borderless collapse chevron on the right; subtle hover tint only.
    Rectangle {
      id: collapseBtn
      objectName: "groupHeaderCollapseBtn"
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(26)
      height: Style.space(22)
      radius: Style.space(6)
      color: headerMouse.pressed
        ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.18)
        : (headerHover.hovered
            ? Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.08)
            : "transparent")

      Behavior on color { ColorAnimation { duration: Style.duration(100) } }

      Text {
        anchors.centerIn: parent
        textFormat: Text.PlainText
        style: Text.Outline
        styleColor: headerRoot.bar.background
        text: "\u{f0143}"
        color: headerHover.hovered
          ? Commons.Color.accent
          : Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.62)
        font.family: headerRoot.bar.fontFamily
        font.pixelSize: Style.font.bodySmall

        Behavior on color { ColorAnimation { duration: Style.duration(100) } }
      }
    }
  }
}
