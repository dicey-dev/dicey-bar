import QtQuick
import qs.Commons
import qs.Commons as Commons

// Shared command dock rendered at the far end of the notification waterfall
// (and reused inside the empty panel) with explicit DND, Blur, Clear all, and
// Close controls. "Collapse" is reserved strictly for notification groups.
Item {
  id: dockRoot

  required property var bar
  required property var controller
  required property real maxWidth
  required property bool compactLayout
  required property bool blurActive
  required property bool bottomBar
  property real dockGap: Style.space(10)
  property real revealProgress: controller ? controller.dockProgress : 0

  readonly property real dockHeight: Style.space(40)
  readonly property bool hovered: dockHover.hovered
  readonly property real dockP: revealProgress
  readonly property int count: controller ? controller.stackCount : 0
  readonly property bool dnd: !!(controller && controller.dnd)
  readonly property bool blurOn: !!(controller && controller.backdropBlurEnabled)
  readonly property bool clearConfirm: !!(controller && controller.clearConfirm)

  width: dockPill.width
  height: dockHeight + dockGap

  HoverHandler {
    id: dockHover
    enabled: !!(dockRoot.controller && dockRoot.controller.panelActive)
  }

  Rectangle {
    id: dockPill
    objectName: "notificationDock"
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.top: dockRoot.bottomBar ? parent.top : undefined
    anchors.bottom: dockRoot.bottomBar ? undefined : parent.bottom
    width: Math.min(dockRoot.maxWidth, dockRow.implicitWidth + Style.space(26))
    height: dockRoot.dockHeight
    radius: height / 2
    color: Qt.rgba(dockRoot.bar.background.r, dockRoot.bar.background.g, dockRoot.bar.background.b,
                   dockRoot.blurActive ? 0.80 : 0.98)
    border.width: 1
    border.color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b,
                          dockRoot.blurActive ? 0.22 : 0.16)
    clip: true
    opacity: dockRoot.dockP
    scale: 0.96 + 0.04 * dockRoot.dockP
    transform: Translate {
      y: (1 - dockRoot.dockP) * (dockRoot.bottomBar ? 1 : -1) * Style.space(10)
    }

    Rectangle {
      anchors.fill: parent
      radius: parent.radius
      visible: dockRoot.blurActive
      gradient: Gradient {
        GradientStop {
          position: 0.0
          color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.055)
        }
        GradientStop { position: 0.55; color: "transparent" }
      }
    }

    Rectangle {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.leftMargin: parent.radius
      anchors.rightMargin: parent.radius
      height: 1
      visible: dockRoot.blurActive
      color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.16)
    }

    Row {
      id: dockRow
      anchors.centerIn: parent
      spacing: Style.space(8)

      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: dockRoot.count === 0
          ? "No notifications"
          : (dockRoot.count + (dockRoot.count === 1 ? " notification" : " notifications"))
        color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.78)
        font.family: dockRoot.bar.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: dockRoot.count === 0
      }

      // DND toggle
      Rectangle {
        objectName: "dockDndBtn"
        anchors.verticalCenter: parent.verticalCenter
        width: dndRow.implicitWidth + Style.space(14)
        height: Style.space(28)
        radius: height / 2
        color: dockRoot.dnd
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
          : (dndMouse.containsMouse
              ? Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.12)
              : Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.06))
        border.width: 1
        border.color: dockRoot.dnd
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.40)
          : "transparent"

        Row {
          id: dndRow
          anchors.centerIn: parent
          spacing: Style.space(4)

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "\u{f009b}"
            color: dockRoot.dnd
              ? Commons.Color.accent
              : Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.74)
            font.family: dockRoot.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            visible: !dockRoot.compactLayout
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: dockRoot.dnd ? "DND On" : "DND"
            color: dockRoot.dnd
              ? Commons.Color.accent
              : Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.78)
            font.family: dockRoot.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: dockRoot.dnd
          }
        }

        MouseArea {
          id: dndMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (dockRoot.controller && dockRoot.controller.panelActive) dockRoot.controller.toggleDnd()
        }
      }

      // Blur toggle
      Rectangle {
        objectName: "dockBlurBtn"
        anchors.verticalCenter: parent.verticalCenter
        width: blurRow.implicitWidth + Style.space(14)
        height: Style.space(28)
        radius: height / 2
        color: dockRoot.blurOn
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
          : (blurMouse.containsMouse
              ? Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.12)
              : Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.06))
        border.width: 1
        border.color: dockRoot.blurOn
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.40)
          : "transparent"

        Row {
          id: blurRow
          anchors.centerIn: parent
          spacing: Style.space(4)

          Rectangle {
            visible: dockRoot.blurOn
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(5)
            height: width
            radius: width / 2
            color: Commons.Color.accent
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "Blur"
            color: dockRoot.blurOn
              ? Commons.Color.accent
              : Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.78)
            font.family: dockRoot.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: dockRoot.blurOn
          }
        }

        MouseArea {
          id: blurMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (dockRoot.controller && dockRoot.controller.panelActive) dockRoot.controller.toggleBackdropBlur()
        }
      }

      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: 1
        height: Style.space(14)
        color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.16)
      }

      // Two-step Clear all with reserved minimum width so confirming never shifts neighbors.
      Rectangle {
        objectName: "dockClearAllBtn"
        visible: dockRoot.count > 0
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(clearMeasure.implicitWidth, clearText.implicitWidth) + Style.space(14)
        height: Style.space(28)
        radius: height / 2
        color: dockRoot.clearConfirm
          ? Commons.Color.urgent
          : (clearMouse.containsMouse
              ? Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.12)
              : Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.06))

        Text {
          id: clearMeasure
          visible: false
          textFormat: Text.PlainText
          text: "Clear " + Math.max(99, dockRoot.count) + "?"
          font.family: dockRoot.bar.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }

        Text {
          id: clearText
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: dockRoot.clearConfirm ? ("Clear " + dockRoot.count + "?") : "Clear all"
          color: dockRoot.clearConfirm
            ? dockRoot.bar.background
            : Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.84)
          font.family: dockRoot.bar.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: dockRoot.clearConfirm
        }

        MouseArea {
          id: clearMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (dockRoot.controller && dockRoot.controller.panelActive) dockRoot.controller.handleClearAllClick()
        }
      }

      // Unified Close button with integrated Esc hint ("Collapse" stays strictly for groups).
      Rectangle {
        objectName: "dockCloseBtn"
        anchors.verticalCenter: parent.verticalCenter
        width: closeRow.implicitWidth + Style.space(14)
        height: Style.space(28)
        radius: height / 2
        color: closeMouse.containsMouse
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.18)
          : "transparent"

        Row {
          id: closeRow
          anchors.centerIn: parent
          spacing: Style.space(6)

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "Close"
            color: Commons.Color.accent
            font.family: dockRoot.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Rectangle {
            visible: !dockRoot.compactLayout
            anchors.verticalCenter: parent.verticalCenter
            width: escHint.implicitWidth + Style.space(8)
            height: escHint.implicitHeight + Style.space(2)
            radius: Style.space(4)
            color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.08)
            border.width: 1
            border.color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.16)

            Text {
              id: escHint
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: "Esc"
              color: Qt.rgba(dockRoot.bar.foreground.r, dockRoot.bar.foreground.g, dockRoot.bar.foreground.b, 0.70)
              font.family: dockRoot.bar.fontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }

        MouseArea {
          id: closeMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (dockRoot.controller && dockRoot.controller.panelActive) dockRoot.controller.requestClose("dock")
        }
      }
    }
  }
}
