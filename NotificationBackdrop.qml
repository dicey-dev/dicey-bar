import Quickshell
import Quickshell.Wayland
import QtQuick
import qs.Commons

// Full-screen click-outside catcher and optional frosted blur backdrop shown
// ONLY while the notification waterfall panel is open (never for passive
// toasts). When `bar.notificationBackdropBlur` is enabled, Hyprland blurs
// behind this namespace (`dicey-bar-notification-backdrop`) over a soft tint.
PanelWindow {
  id: backdrop

  required property var bar
  required property string screenName
  property bool active: false
  signal dismissed()

  readonly property bool blurred: !!(bar && bar.notificationBackdropBlur)

  property bool mapped: false
  onActiveChanged: {
    if (active) {
      unmapTimer.stop()
      mapped = true
    } else if (Style.duration(1) === 0) {
      mapped = false
    } else {
      unmapTimer.restart()
    }
  }

  Timer {
    id: unmapTimer
    interval: Style.duration(200) + 30
    onTriggered: if (!backdrop.active) backdrop.mapped = false
  }

  visible: mapped
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: "dicey-bar-notification-backdrop"
  WlrLayershell.layer: WlrLayer.Top
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

  anchors {
    top: true
    bottom: true
    left: true
    right: true
  }

  Rectangle {
    anchors.fill: parent
    color: backdrop.blurred && backdrop.bar
      ? Qt.rgba(backdrop.bar.background.r, backdrop.bar.background.g, backdrop.bar.background.b, 0.34)
      : "transparent"
    opacity: backdrop.active ? 1 : 0
    Behavior on opacity {
      NumberAnimation {
        duration: backdrop.active ? Style.duration(200) : Style.duration(160)
        easing.type: Easing.OutCubic
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onClicked: backdrop.dismissed()
  }
}
