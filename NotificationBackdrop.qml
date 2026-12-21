import Quickshell
import Quickshell.Wayland
import QtQuick
import qs.Commons

// Full-screen click-outside catcher and optional lush frosted-glass backdrop
// shown ONLY while the notification waterfall panel is open (never for passive
// toasts). While mapped with `bar.notificationBackdropBlur` enabled, Bar.qml
// elevates Hyprland's blur for `dicey-bar-notification-backdrop` and restores
// the user's exact blur settings as soon as the backdrop unmaps.
PanelWindow {
  id: backdrop

  required property var bar
  required property string screenName
  property bool active: false
  signal dismissed()

  readonly property bool blurred: !!(bar && bar.notificationBackdropBlur)

  property bool mapped: false
  readonly property bool wantsLiveBlur: mapped && blurred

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

  onWantsLiveBlurChanged: {
    if (bar && typeof bar.setBackdropBlurActive === "function")
      bar.setBackdropBlurActive(backdrop, wantsLiveBlur)
  }

  Component.onDestruction: {
    unmapTimer.stop()
    if (bar && typeof bar.setBackdropBlurActive === "function")
      bar.setBackdropBlurActive(backdrop, false)
  }

  Timer {
    id: unmapTimer
    interval: Style.duration(240) + 30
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

  // Subtle vertical frosted tint over Hyprland's 3-pass Gaussian blur.
  Rectangle {
    anchors.fill: parent
    visible: backdrop.blurred && !!backdrop.bar
    opacity: backdrop.active ? 1 : 0
    gradient: Gradient {
      GradientStop {
        position: 0.0
        color: backdrop.bar
          ? Qt.rgba(backdrop.bar.background.r, backdrop.bar.background.g, backdrop.bar.background.b, 0.24)
          : "transparent"
      }
      GradientStop {
        position: 1.0
        color: backdrop.bar
          ? Qt.rgba(backdrop.bar.background.r, backdrop.bar.background.g, backdrop.bar.background.b, 0.14)
          : "transparent"
      }
    }
    Behavior on opacity {
      NumberAnimation {
        duration: backdrop.active ? Style.duration(300) : Style.duration(220)
        easing.type: backdrop.active ? Easing.Bezier : Easing.OutCubic
        easing.bezierCurve: Style.easeOut
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onClicked: backdrop.dismissed()
  }
}
