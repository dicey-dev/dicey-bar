import Quickshell
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../NotificationIslandModel.js" as IslandModel

// Clean, borderless typographic header for an expanded notification group.
// Inline state is completely pill-free (just app icon, name, quiet count, and
// a minimal collapse chevron); pinned sticky state adds a sleek flat frosted
// veil with a subtle bottom hairline (VS Code sticky-scroll style) so cards
// scrolling underneath stay cleanly masked without heavy pill chrome.
Item {
  id: headerRoot
  objectName: pinned ? "stickyGroupHeader" : "inlineGroupHeader"

  required property var bar
  property var item: null
  property string groupId: ""
  property int groupCount: 0
  property bool pinned: false
  property bool blurActive: true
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

  // Flat, pill-free backing strictly when pinned at top of viewport during scroll.
  Rectangle {
    id: stickyVeil
    visible: headerRoot.pinned
    anchors.fill: parent
    color: Qt.rgba(headerRoot.bar.background.r, headerRoot.bar.background.g, headerRoot.bar.background.b, 0.94)

    // Subtle hairline separator along the bottom edge of the pinned strip.
    Rectangle {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      height: 1
      color: Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.10)
    }
  }

  // Soft downward gradient feather strictly beneath the pinned strip.
  Rectangle {
    visible: headerRoot.pinned
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.bottom
    height: Style.space(12)
    gradient: Gradient {
      GradientStop {
        position: 0.0
        color: Qt.rgba(headerRoot.bar.background.r, headerRoot.bar.background.g, headerRoot.bar.background.b, 0.30)
      }
      GradientStop { position: 1.0; color: "transparent" }
    }
  }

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
