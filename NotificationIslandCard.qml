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

  signal groupToggleClicked()

  readonly property bool critical: !!(item && item.urgency === IslandModel.CRITICAL)
  readonly property color accentTone: critical ? Commons.Color.urgent : Commons.Color.accent
  readonly property int iconBoxSize: compact ? Style.space(34) : Style.space(38)
  readonly property int iconGlyphSize: compact ? Style.space(20) : Style.space(22)
  // Only collapsed multi-item stacks carry an expand badge on the card itself;
  // expanded groups use their dedicated sticky group header instead of repeating
  // collapse controls or app names on every card.
  readonly property bool showGroupPill: expandedMode && !groupExpanded && groupCount >= IslandModel.GROUP_THRESHOLD
  readonly property bool hideSenderHeader: expandedMode && groupExpanded
  readonly property string groupPillLabel: showGroupPill
    ? (compact ? String(groupCount) : (groupCount + " messages"))
    : ""

  implicitHeight: Math.max(iconWell.height, textColumn.implicitHeight)

  Rectangle {
    id: iconWell
    width: root.iconBoxSize
    height: width
    radius: Style.space(10)
    anchors.left: parent.left
    y: textColumn.implicitHeight > height + Style.space(24)
      ? Style.space(2)
      : Math.round((root.implicitHeight - height) / 2)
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
      visible: !root.hideSenderHeader
      width: parent.width
      height: visible ? Math.max(senderText.implicitHeight, rightMetaRow.implicitHeight) : 0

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

        // Expand control on collapsed multi-item group stacks.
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
            color: groupPillHover.containsMouse
              ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.24)
              : Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.13)
            border.width: 1
            border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.34)

            Behavior on color { ColorAnimation { duration: Style.duration(110) } }

            Row {
              id: groupPillRow
              anchors.centerIn: parent
              spacing: Style.space(4)

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.groupPillLabel
                color: Commons.Color.accent
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "\u{f0140}"
                color: Commons.Color.accent
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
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
      }
    }

    Item {
      width: parent.width
      height: Math.max(headlineText.implicitHeight, root.hideSenderHeader ? inlineAgeText.implicitHeight : 0)

      Rectangle {
        id: inlineCriticalDot
        visible: root.hideSenderHeader && root.critical
        width: visible ? Style.space(5) : 0
        height: Style.space(5)
        radius: height / 2
        anchors.left: parent.left
        y: Math.round((Style.font.subtitle * 1.22 - height) / 2)
        color: Commons.Color.urgent
      }

      Text {
        id: headlineText
        anchors.left: inlineCriticalDot.visible ? inlineCriticalDot.right : parent.left
        anchors.leftMargin: inlineCriticalDot.visible ? Style.space(6) : 0
        anchors.right: root.hideSenderHeader && inlineAgeText.visible ? inlineAgeText.left : parent.right
        anchors.rightMargin: root.hideSenderHeader && inlineAgeText.visible ? Style.space(10) : 0
        textFormat: Text.PlainText
        text: IslandModel.headline(root.item)
        color: root.bar.foreground
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.subtitle
        font.bold: true
        wrapMode: root.expandedMode ? Text.Wrap : Text.NoWrap
        maximumLineCount: root.expandedMode ? 2 : 1
        elide: Text.ElideRight
        lineHeight: 1.22
      }

      Text {
        id: inlineAgeText
        visible: root.hideSenderHeader && text !== ""
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: Style.space(2)
        textFormat: Text.PlainText
        text: IslandModel.ageLabel(root.item ? root.item.ts : 0, root.nowSeconds)
        color: root.critical
          ? Commons.Color.urgent
          : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.54)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.caption
      }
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
      maximumLineCount: root.expandedMode
        ? (root.compact ? 4 : 6)
        : (root.compact ? 1 : 2)
      elide: Text.ElideRight
      lineHeight: 1.32
    }
  }
}
