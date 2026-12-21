import Quickshell
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../NotificationIslandModel.js" as IslandModel

// Slim frosted-glass header for an expanded notification group. Shared verbatim
// between the inline top-of-group header inside NotificationDelegate and the
// VS Code-style sticky overlay in NotificationWaterfall so handoff on scroll
// is pixel-identical.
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

  implicitHeight: Style.space(34)

  // Soft downward veil strictly when pinned so scrolling cards pass underneath
  // cleanly without competing with the header text.
  Rectangle {
    visible: headerRoot.pinned
    anchors.left: surface.left
    anchors.right: surface.right
    anchors.top: surface.bottom
    height: Style.space(12)
    gradient: Gradient {
      GradientStop {
        position: 0.0
        color: Qt.rgba(headerRoot.bar.background.r, headerRoot.bar.background.g, headerRoot.bar.background.b, 0.34)
      }
      GradientStop { position: 1.0; color: "transparent" }
    }
  }

  Rectangle {
    id: surface
    anchors.fill: parent
    radius: Math.min(headerRoot.cardRadius, height / 2)
    color: Qt.rgba(headerRoot.bar.background.r, headerRoot.bar.background.g, headerRoot.bar.background.b,
                   headerRoot.pinned ? 0.96 : (headerRoot.blurActive ? 0.64 : 0.96))
    border.width: 1
    border.color: headerHover.hovered
      ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.44)
      : (headerRoot.pinned
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.32)
          : Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b,
                    headerRoot.blurActive ? 0.24 : 0.14))
    clip: true

    Behavior on border.color { ColorAnimation { duration: Style.duration(110) } }

    // Upper frosted glass sheen.
    Rectangle {
      anchors.fill: parent
      radius: parent.radius
      visible: headerRoot.blurActive
      gradient: Gradient {
        GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, headerRoot.pinned ? 0.07 : 0.085) }
        GradientStop { position: 0.65; color: "transparent" }
      }
    }

    // Accent-tinted top specular hairline anchoring the group cluster.
    Rectangle {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.leftMargin: parent.radius
      anchors.rightMargin: parent.radius
      height: 1
      color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b,
                     headerRoot.pinned ? 0.68 : 0.48)
    }

    // Subtle hover lift across the header pill.
    Rectangle {
      anchors.fill: parent
      radius: parent.radius
      color: Commons.Color.accent
      opacity: headerMouse.pressed ? 0.12 : (headerHover.hovered ? 0.06 : 0)
      Behavior on opacity { NumberAnimation { duration: Style.duration(90) } }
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
      anchors.leftMargin: headerRoot.padX
      anchors.rightMargin: Math.max(Style.space(8), headerRoot.padX - Style.space(6))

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
          color: Commons.Color.accent
          font.family: headerRoot.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }

      Text {
        id: titleText
        anchors.left: iconSlot.right
        anchors.leftMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, Math.max(0, collapseBtn.x - x - countBadge.width - Style.space(14)))
        textFormat: Text.PlainText
        text: headerRoot.appTitle
        color: headerRoot.bar.foreground
        font.family: headerRoot.bar.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        elide: Text.ElideRight
        maximumLineCount: 1
      }

      Rectangle {
        id: countBadge
        visible: headerRoot.groupCount > 0
        anchors.left: titleText.right
        anchors.leftMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        width: countText.implicitWidth + Style.space(10)
        height: Math.max(Style.space(18), countText.implicitHeight + Style.space(2))
        radius: height / 2
        color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)

        Text {
          id: countText
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: String(headerRoot.groupCount)
          color: Commons.Color.accent
          font.family: headerRoot.bar.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }

      // Single crisp collapse icon button on the right (entire header also clicks to collapse).
      Rectangle {
        id: collapseBtn
        objectName: "groupHeaderCollapseBtn"
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(24)
        height: width
        radius: width / 2
        color: headerHover.hovered
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
          : Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.08)

        Text {
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: "\u{f0143}"
          color: headerHover.hovered
            ? Commons.Color.accent
            : Qt.rgba(headerRoot.bar.foreground.r, headerRoot.bar.foreground.g, headerRoot.bar.foreground.b, 0.78)
          font.family: headerRoot.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }
    }
  }
}
