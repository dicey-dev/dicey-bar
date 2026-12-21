import Quickshell
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "NotificationIslandModel.js" as IslandModel

// Shared themed notification card content used by both passive toasts and the
// uniform-thickness waterfall center. Every text element renders Text.PlainText.
Item {
  id: root

  required property var bar
  property var item: null
  property double nowSeconds: 0
  property bool expandedMode: false
  property bool compact: false
  property int groupCount: 1
  property bool groupExpanded: false
  property bool isGroupLead: false
  property int groupMemberIndex: 0
  property bool showDismiss: false

  signal groupToggleClicked()
  signal dismissClicked()

  readonly property bool critical: !!(item && item.urgency === IslandModel.CRITICAL)
  readonly property color accentTone: critical ? Commons.Color.urgent : Commons.Color.accent
  readonly property int iconBoxSize: compact ? Style.space(34) : Style.space(38)
  readonly property int iconGlyphSize: compact ? Style.space(20) : Style.space(22)
  // Every member of a multi-item group carries an explicit expand/collapse pill
  // so an expanded group can always be collapsed even when the lead scrolled away.
  readonly property bool showGroupPill: expandedMode && groupCount >= IslandModel.GROUP_THRESHOLD
  readonly property string groupPillLabel: {
    if (!showGroupPill) return ""
    if (!groupExpanded) return compact ? String(groupCount) : (groupCount + " messages")
    if (isGroupLead) return compact ? "Collapse" : ("Collapse " + groupCount)
    return (groupMemberIndex + 1) + " of " + groupCount
  }

  implicitHeight: Math.max(iconWell.height, textColumn.implicitHeight)

  Rectangle {
    id: iconWell
    width: root.iconBoxSize
    height: width
    radius: Style.space(10)
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    color: root.critical
      ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.14)
      : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.06)
    border.width: root.critical ? 1 : 0
    border.color: root.critical
      ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.36)
      : "transparent"

    readonly property string source: {
      let names = IslandModel.iconNames(root.item)
      for (let i = 0; i < names.length; i++) {
        let path = Quickshell.iconPath(names[i], true)
        if (path) return path
      }
      return ""
    }

    Image {
      id: appIcon
      width: root.iconGlyphSize
      height: width
      anchors.centerIn: parent
      source: iconWell.source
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
      // Nerd Font bell; the bar font is the Omarchy monospace Nerd Font.
      text: "\u{f009a}"
      color: root.critical
        ? Commons.Color.urgent
        : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.78)
      font.family: root.bar.fontFamily
      font.pixelSize: root.compact ? Style.font.subtitle : Style.font.title
    }
  }

  Column {
    id: textColumn
    anchors.left: iconWell.right
    anchors.leftMargin: root.compact ? Style.space(10) : Style.space(14)
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(2)

    Item {
      width: parent.width
      height: Math.max(senderText.implicitHeight, rightMetaRow.implicitHeight)

      // Reserve vivid dot strictly for urgent notifications so ordinary cards stay calm.
      Rectangle {
        id: senderDot
        visible: root.critical
        width: visible ? Style.space(5) : 0
        height: Style.space(5)
        radius: height / 2
        anchors.left: parent.left
        anchors.verticalCenter: senderText.verticalCenter
        color: Commons.Color.urgent
      }

      Text {
        id: senderText
        anchors.left: root.critical ? senderDot.right : parent.left
        anchors.leftMargin: root.critical ? Style.space(6) : 0
        anchors.right: rightMetaRow.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: IslandModel.senderLabel(root.item)
        color: root.critical
          ? Commons.Color.urgent
          : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.62)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: root.critical
        elide: Text.ElideRight
        maximumLineCount: 1
      }

      Row {
        id: rightMetaRow
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(6)

        // Explicit group expand / collapse control on every group member.
        Item {
          id: groupPillHit
          objectName: "groupToggleBtn"
          visible: root.showGroupPill
          anchors.verticalCenter: parent.verticalCenter
          width: groupPill.width
          height: Math.max(Style.space(28), groupPill.height)

          Rectangle {
            id: groupPill
            anchors.centerIn: parent
            width: groupPillRow.implicitWidth + Style.space(12)
            height: Math.max(Style.space(20), groupPillRow.implicitHeight + Style.space(4))
            radius: height / 2
            readonly property bool strong: !root.groupExpanded || root.isGroupLead
            color: groupPillHover.containsMouse
              ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.24)
              : (strong
                  ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.13)
                  : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.08))
            border.width: 1
            border.color: groupPillHover.containsMouse || strong
              ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.34)
              : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.14)

            Behavior on color { ColorAnimation { duration: Style.duration(110) } }

            Row {
              id: groupPillRow
              anchors.centerIn: parent
              spacing: Style.space(4)

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.groupPillLabel
                color: groupPill.strong || groupPillHover.containsMouse
                  ? Commons.Color.accent
                  : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.72)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: groupPill.strong
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "\u{f0140}"
                color: groupPill.strong || groupPillHover.containsMouse
                  ? Commons.Color.accent
                  : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.68)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                rotation: root.groupExpanded ? 180 : 0
                Behavior on rotation {
                  NumberAnimation {
                    duration: Style.duration(180)
                    easing.type: Easing.Bezier
                    easing.bezierCurve: Style.easeOut
                  }
                }
              }
            }
          }

          MouseArea {
            id: groupPillHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: function(mouse) {
              mouse.accepted = true
              root.groupToggleClicked()
            }
          }
        }

        Text {
          id: ageText
          anchors.verticalCenter: parent.verticalCenter
          visible: text !== ""
          textFormat: Text.PlainText
          text: IslandModel.ageLabel(root.item ? root.item.ts : 0, root.nowSeconds)
          color: root.critical
            ? Commons.Color.urgent
            : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.54)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
        }

        // Reserved dismiss slot: stays in layout in expandedMode so hovering a
        // card never shifts the timestamp or group pill horizontally.
        Item {
          id: dismissSlot
          visible: root.expandedMode
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(22)
          height: Style.space(28)

          Rectangle {
            id: dismissBtn
            objectName: "cardDismissBtn"
            anchors.centerIn: parent
            width: Style.space(20)
            height: Style.space(20)
            radius: Style.space(5)
            opacity: root.showDismiss ? 1 : 0
            color: dismissHover.containsMouse
              ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.22)
              : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.08)
            Behavior on opacity { NumberAnimation { duration: Style.duration(110) } }

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: "\u00d7"
              color: dismissHover.containsMouse
                ? Commons.Color.urgent
                : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.78)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              font.bold: true
            }
          }

          MouseArea {
            id: dismissHover
            anchors.fill: parent
            enabled: root.expandedMode && root.showDismiss
            hoverEnabled: true
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: function(mouse) {
              mouse.accepted = true
              root.dismissClicked()
            }
          }
        }
      }
    }

    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: IslandModel.headline(root.item)
      color: root.bar.foreground
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.subtitle
      font.bold: true
      wrapMode: Text.NoWrap
      maximumLineCount: 1
      elide: Text.ElideRight
      lineHeight: 1.2
    }

    Text {
      width: parent.width
      visible: text !== ""
      textFormat: Text.PlainText
      text: IslandModel.detail(root.item)
      color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.78)
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.body
      wrapMode: Text.Wrap
      maximumLineCount: root.compact ? 1 : 2
      elide: Text.ElideRight
      lineHeight: 1.28
    }
  }
}
