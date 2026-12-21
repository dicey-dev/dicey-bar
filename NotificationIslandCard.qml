import Quickshell
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "NotificationIslandModel.js" as IslandModel

// Shared themed notification card body used by both the morphing lead card
// and the equi-width cascading waterfall cards. Every text element renders PlainText.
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
  property bool showDismiss: false

  signal groupToggleClicked()
  signal dismissClicked()

  readonly property bool critical: !!(item && item.urgency === IslandModel.CRITICAL)
  readonly property color accentTone: critical ? Commons.Color.urgent : Commons.Color.accent
  readonly property int iconBoxSize: compact ? Style.space(34) : Style.space(40)
  readonly property int iconGlyphSize: compact ? Style.space(20) : Style.space(24)
  readonly property bool showGroupPill: groupCount >= IslandModel.GROUP_THRESHOLD && isGroupLead

  implicitHeight: Math.max(iconWell.height, textColumn.implicitHeight)

  Rectangle {
    id: iconWell
    width: root.iconBoxSize
    height: width
    radius: Style.space(10)
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.topMargin: Style.space(1)
    color: Qt.rgba(root.accentTone.r, root.accentTone.g, root.accentTone.b, root.critical ? 0.16 : 0.10)
    border.width: 1
    border.color: Qt.rgba(root.accentTone.r, root.accentTone.g, root.accentTone.b, root.critical ? 0.42 : 0.24)

    readonly property string source: {
      var names = IslandModel.iconNames(root.item)
      for (var i = 0; i < names.length; i++) {
        var path = Quickshell.iconPath(names[i], true)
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
      color: root.critical ? Commons.Color.urgent : root.bar.foreground
      font.family: root.bar.fontFamily
      font.pixelSize: root.compact ? Style.font.subtitle : Style.font.title
    }
  }

  Column {
    id: textColumn
    anchors.left: iconWell.right
    anchors.leftMargin: root.compact ? Style.space(10) : Style.space(14)
    anchors.right: parent.right
    anchors.top: parent.top
    spacing: Style.space(2)

    Item {
      width: parent.width
      height: Math.max(senderText.implicitHeight, rightMetaRow.implicitHeight)

      Rectangle {
        id: senderDot
        width: Style.space(5)
        height: width
        radius: width / 2
        anchors.left: parent.left
        anchors.verticalCenter: senderText.verticalCenter
        color: root.accentTone
      }

      Text {
        id: senderText
        anchors.left: senderDot.right
        anchors.leftMargin: Style.space(6)
        anchors.right: rightMetaRow.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: IslandModel.senderLabel(root.item)
        color: root.critical
          ? Commons.Color.urgent
          : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.72)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        elide: Text.ElideRight
        maximumLineCount: 1
      }

      Row {
        id: rightMetaRow
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(6)

        // Minimal inline group expand/fold toggle on the group's lead card only.
        Rectangle {
          id: groupPill
          visible: root.showGroupPill
          anchors.verticalCenter: parent.verticalCenter
          width: groupPillRow.implicitWidth + Style.space(12)
          height: Math.max(Style.space(18), groupPillRow.implicitHeight + Style.space(4))
          radius: height / 2
          color: groupPillHover.containsMouse
            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.24)
            : Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.12)
          border.width: 1
          border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.36)

          Row {
            id: groupPillRow
            anchors.centerIn: parent
            spacing: Style.space(3)

            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: String(root.groupCount)
              color: Commons.Color.accent
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: root.groupExpanded ? "\u{f0143}" : "\u{f0140}"
              color: Commons.Color.accent
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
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
            : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.58)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
        }

        Rectangle {
          id: dismissBtn
          visible: root.expandedMode && root.showDismiss
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(18)
          height: Style.space(18)
          radius: Style.space(4)
          color: dismissHover.containsMouse
            ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.22)
            : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.08)

          Text {
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "\u00d7"
            color: dismissHover.containsMouse
              ? Commons.Color.urgent
              : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.72)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }

          MouseArea {
            id: dismissHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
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
      wrapMode: Text.Wrap
      maximumLineCount: root.expandedMode ? 3 : 2
      elide: Text.ElideRight
      lineHeight: 1.25
    }

    Text {
      width: parent.width
      visible: text !== ""
      textFormat: Text.PlainText
      text: IslandModel.detail(root.item)
      color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.84)
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.body
      wrapMode: Text.Wrap
      maximumLineCount: root.expandedMode ? 4 : 2
      elide: Text.ElideRight
      lineHeight: 1.32
    }
  }
}
