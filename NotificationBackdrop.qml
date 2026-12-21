import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import QtQuick
import qs.Commons
import qs.Commons as Commons

// Full-screen dismissal surface and native frosted-glass backdrop shown ONLY
// while the notification center panel is mounted. Uses Wayland's native
// `BackgroundEffect.blurRegion` paired with `HyprlandWindow.opacity` driven by
// `controller.backdropProgress` so Hyprland smoothly dissolves the blur itself
// in lockstep with the waterfall animation (no independent unmap timer).
PanelWindow {
  id: backdrop

  required property var bar
  required property var controller
  required property var platform
  required property string screenName

  readonly property bool onThisScreen: !!(controller && screenName !== "" && controller.screenName === screenName)
  readonly property bool mounted: !!(controller && controller.panelMounted && onThisScreen)
  readonly property bool blurActive: !!(controller && controller.backdropBlurEnabled && platform && platform.blurReady)
  readonly property real targetOpacity: controller ? Math.max(0, Math.min(1, controller.backdropProgress)) : 0

  visible: mounted
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: "dicey-bar-notification-backdrop"
  WlrLayershell.layer: WlrLayer.Top
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

  BackgroundEffect.blurRegion: blurActive ? fullRegion : null
  HyprlandWindow.opacity: targetOpacity

  Region {
    id: fullRegion
    item: backdropSurface
  }

  anchors {
    top: true
    bottom: true
    left: true
    right: true
  }

  // Airy luminous vapor wash with zero dark mud so Hyprland's vibrant high-radius
  // blur stays soft, bright, and colorful even over dark terminal/editor windows.
  Rectangle {
    id: backdropSurface
    anchors.fill: parent
    color: "transparent"
    gradient: Gradient {
      GradientStop {
        position: 0.0
        color: backdrop.blurActive && backdrop.bar
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.09)
          : "transparent"
      }
      GradientStop {
        position: 0.55
        color: backdrop.blurActive && backdrop.bar
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.035)
          : "transparent"
      }
      GradientStop {
        position: 1.0
        color: backdrop.blurActive && backdrop.bar
          ? Qt.rgba(backdrop.bar.background.r, backdrop.bar.background.g, backdrop.bar.background.b, 0.03)
          : "transparent"
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    enabled: !!(backdrop.controller && backdrop.controller.panelActive)
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onClicked: if (backdrop.controller) backdrop.controller.requestClose("outside")
  }
}
