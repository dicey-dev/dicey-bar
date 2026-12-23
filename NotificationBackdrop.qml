import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import QtQuick
import qs.Commons
import qs.Commons as Commons

// Full-screen dismissal surface and top scrim shown ONLY while the notification
// center panel is mounted. The workspace stays sharp and live beneath a theme
// shade that falls from the bar edge and thins out away from it.
// `HyprlandWindow.opacity` follows `controller.backdropProgress` so the scrim
// fades in lockstep with the waterfall animation (no independent unmap timer).
PanelWindow {
  id: backdrop

  required property var bar
  required property var controller
  required property string screenName

  readonly property bool onThisScreen: !!(controller && screenName !== "" && controller.screenName === screenName)
  readonly property bool mounted: !!(controller && controller.panelMounted && onThisScreen)
  readonly property bool bottomBar: !!(bar && bar.position === "bottom")
  // Dark themes shade deeper than the cards so opaque cards stay lifted; light
  // themes use the background itself so bar-colored header text stays readable.
  readonly property color shade: {
    let base = bar ? bar.background : Commons.Color.background
    return base.hslLightness > 0.5 ? base : Qt.darker(base, 1.7)
  }
  readonly property real targetOpacity: controller ? Math.max(0, Math.min(1, controller.backdropProgress)) : 0

  visible: mounted
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: "dicey-bar-notification-backdrop"
  WlrLayershell.layer: WlrLayer.Top
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

  HyprlandWindow.opacity: targetOpacity

  anchors {
    top: true
    bottom: true
    left: true
    right: true
  }

  function shadeAt(alpha) { return Qt.rgba(shade.r, shade.g, shade.b, alpha) }

  Rectangle {
    objectName: "notificationScrim"
    anchors.fill: parent
    rotation: backdrop.bottomBar ? 180 : 0
    gradient: Gradient {
      GradientStop { position: 0.0; color: backdrop.shadeAt(0.86) }
      GradientStop { position: 0.30; color: backdrop.shadeAt(0.66) }
      GradientStop { position: 0.65; color: backdrop.shadeAt(0.36) }
      GradientStop { position: 1.0; color: backdrop.shadeAt(0.14) }
    }
  }

  MouseArea {
    anchors.fill: parent
    enabled: !!(backdrop.controller && backdrop.controller.panelActive)
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onClicked: if (backdrop.controller) backdrop.controller.requestClose("outside")
  }
}
