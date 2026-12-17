import Quickshell
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "NotificationIslandModel.js" as IslandModel

// Shared themed notification card body used by both the anchored lead card
// and the cascading waterfall cards. Every text element renders PlainText.
Item {
  id: root

  required property var bar
  property var item: null
  property double nowSeconds: 0
  property bool expandedMode: false
  property bool compact: false

  readonly property bool critical: !!(item && item.urgency === IslandModel.CRITICAL)
  readonly property color accentTone: critical ? Commons.Color.urgent : Commons.Color.accent
  readonly property int iconBoxSize: compact ? Style.space(34) : Style.space(40)
  readonly property int iconGlyphSize: compact ? Style.space(20) : Style.space(24)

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
      height: Math.max(senderText.implicitHeight, ageText.implicitHeight)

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
        anchors.right: ageText.visible ? ageText.left : parent.right
        anchors.rightMargin: ageText.visible ? Style.space(8) : 0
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

      Text {
        id: ageText
        anchors.right: parent.right
        anchors.verticalCenter: senderText.verticalCenter
        visible: text !== ""
        textFormat: Text.PlainText
        text: IslandModel.ageLabel(root.item ? root.item.ts : 0, root.nowSeconds)
        color: root.critical
          ? Commons.Color.urgent
          : Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.58)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.caption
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
