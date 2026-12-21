import Quickshell
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "notifications" as Notifications
import "NotificationIslandModel.js" as IslandModel

// Overlay PanelWindow for Dicey Bar's notification center.
// Pure presentation shell driven by NotificationController's 7-state machine
// and single reversible linear master timeline (`controller.progress`):
// - Passive toasts render inside `pill` + `peekCard`s (never grabbing keyboard).
// - Expanding a stacked toast or summoning the panel enters the unified
//   notification center (`NotificationWaterfall` + shared `NotificationDock`),
//   where Esc always closes the entire panel in one reverse cascade.
PanelWindow {
  id: island

  required property var bar
  required property var controller
  required property var platform
  required property Rectangle anchorItem
  required property string screenName
  property real screenHeight: 0

  readonly property bool onThisScreen: !!(controller && screenName !== "" && controller.screenName === screenName)
  readonly property bool mapped: !!(controller && controller.mapped && onThisScreen)
  readonly property bool toastMode: !!(controller && controller.toastMode && onThisScreen)
  readonly property bool panelMounted: !!(controller && controller.panelMounted && onThisScreen)
  readonly property bool panelActive: !!(controller && controller.panelActive && onThisScreen)
  readonly property bool emptyPanel: !!(controller && controller.emptyPanel && onThisScreen)
  readonly property bool blurActive: !!(controller && controller.backdropBlurEnabled && platform && platform.blurReady)
  readonly property bool bottomBar: !!(bar && bar.position === "bottom")

  readonly property string mode: onThisScreen && controller ? controller.mode : "closed"
  readonly property int stackCount: onThisScreen && controller ? controller.stackCount : 0
  readonly property int moreCount: onThisScreen && controller ? controller.moreCount : 0
  readonly property int entryCount: onThisScreen && controller ? controller.entryCount : 0
  readonly property var displayEntries: onThisScreen && controller ? controller.displayEntries : []
  readonly property var leadItem: onThisScreen && controller ? controller.leadItem : null

  property bool focusPrimed: false
  property double nowSeconds: Date.now() / 1000

  readonly property real collapsedWidth: Math.max(1, anchorItem.width)
  readonly property real collapsedHeight: Math.max(1, anchorItem.height)
  readonly property real availableWidth: anchorItem && anchorItem.parent
    ? anchorItem.parent.width
    : Style.space(IslandModel.EXPANDED_WIDTH + IslandModel.SCREEN_MARGIN)
  readonly property real singleWidth: IslandModel.targetWidth(
    "single", collapsedWidth, availableWidth, Style.effectiveSpacingScale)
  readonly property real stackWidth: IslandModel.targetWidth(
    "stack", collapsedWidth, availableWidth, Style.effectiveSpacingScale)
  readonly property real expandedWidth: IslandModel.targetWidth(
    "open", collapsedWidth, availableWidth, Style.effectiveSpacingScale)
  readonly property real emptyWidth: IslandModel.targetWidth(
    "empty", collapsedWidth, availableWidth, Style.effectiveSpacingScale)
  readonly property real swipeMargin: Math.min(
    Style.space(72),
    Math.max(0, Math.floor((availableWidth - expandedWidth) / 2)))

  readonly property real layoutWidth: mode === "empty"
    ? emptyWidth
    : (panelMounted ? expandedWidth : (mode === "stack" ? stackWidth : singleWidth))
  readonly property bool compactLayout: layoutWidth < Style.space(440)
  readonly property real anchorOffset: Math.max(0, (bar.barSize - collapsedHeight) / 2)

  readonly property real cardPadX: compactLayout ? Style.space(12) : Style.space(16)
  readonly property real cardPadY: compactLayout ? Style.space(12) : Style.space(14)
  readonly property real cardRadius: Style.space(14)
  readonly property real minCardHeight: compactLayout ? Style.space(74) : Style.space(82)
  readonly property real compactRailHeight: Style.space(32)
  readonly property bool showCompactRail: toastMode && stackCount > 1
  readonly property real leadCardContentHeight: Math.max(
    minCardHeight,
    Math.ceil(toastCard.implicitHeight + cardPadY * 2))
  readonly property real leadCardExpandedHeight: Math.max(
    collapsedHeight,
    leadCardContentHeight + (showCompactRail ? compactRailHeight : 0))

  // Starting geometry for card #0's morph (either the resting clock or the
  // stacked toast pill when expanding directly from a toast).
  readonly property real anchorStartWidth: controller && controller.originWidth > 0
    ? controller.originWidth
    : collapsedWidth
  readonly property real anchorStartHeight: controller && controller.originHeight > 0
    ? controller.originHeight
    : collapsedHeight
  readonly property real anchorStartRadius: controller && controller.originRadius > 0
    ? controller.originRadius
    : anchorItem.radius

  // Up to MAX_PEEK earlier notifications peek out behind the pill in compact stack.
  readonly property int maxPeek: IslandModel.MAX_PEEK
  readonly property int behind: toastMode && stackCount > 1
    ? Math.max(0, Math.min(maxPeek, stackCount - 1))
    : 0
  readonly property real peekStep: pointerInside ? Style.space(10) : Style.space(7)
  readonly property real stackInset: compactLayout ? Style.space(10) : Style.space(14)

  // Bounded vertical budget inside the monitor height.
  readonly property real intraGroupGap: Style.space(4)
  readonly property real interGroupGap: Style.space(18)
  readonly property real groupPeekRoom: Style.space(10)
  readonly property real dockHeight: Style.space(40)
  readonly property real dockGap: Style.space(10)
  readonly property real topMargin: bottomBar ? 0 : bar.topIslandMargin
  readonly property real effectiveScreenHeight: screenHeight > 0 ? screenHeight : Style.space(900)
  readonly property real maxWaterfallBudget: Math.max(
    Style.space(220),
    effectiveScreenHeight - topMargin - anchorOffset - Style.space(48))
  readonly property real maxWaterfallViewportHeight: Math.max(
    Style.space(120),
    maxWaterfallBudget - dockGap - dockHeight)

  readonly property real toastP: controller ? controller.anchorProgress : 0
  readonly property bool waterfallScrollable: waterfall.scrollable
  readonly property int delegateCreateCount: waterfall.delegateCreateCount

  readonly property bool pointerInside: leadPointer.containsMouse
    || peekPointer.containsMouse
    || waterfall.hovered
    || sharedDock.hovered

  onPointerInsideChanged: {
    if (!controller || !mapped) return
    if (pointerInside) {
      hoverLeaveGrace.stop()
      controller.setHovered(island, true)
    } else {
      hoverLeaveGrace.restart()
    }
  }

  Timer {
    id: hoverLeaveGrace
    interval: 80
    onTriggered: if (island.controller && !island.pointerInside) island.controller.setHovered(island, false)
  }

  // Only tick relative timestamps while mapped on this screen.
  Timer {
    id: ageTick
    interval: 30000
    repeat: true
    running: island.mapped
    onTriggered: island.nowSeconds = Date.now() / 1000
  }

  // Brief Exclusive -> OnDemand focus prime matching Omarchy's KeyboardPanel.qml,
  // wired consistently for BOTH populated and empty panels when visible & active.
  function _syncFocusPrime() {
    if (visible && panelActive) {
      focusPrimed = false
      focusPrimeTimer.restart()
      Qt.callLater(function() {
        if (island.visible && island.panelActive) keyScope.forceActiveFocus()
      })
    } else {
      focusPrimeTimer.stop()
      focusPrimed = false
    }
  }

  onPanelActiveChanged: _syncFocusPrime()
  onVisibleChanged: {
    if (visible) nowSeconds = Date.now() / 1000
    _syncFocusPrime()
  }

  Timer {
    id: focusPrimeTimer
    interval: 75
    onTriggered: if (island.visible && island.panelActive) island.focusPrimed = true
  }

  Connections {
    target: island.controller
    function onArrivalSerialChanged() {
      if (island.toastMode && island.controller && !island.controller.closing && island.toastP > 0.8) {
        arrivalAnimation.restart()
      }
    }
  }

  Component.onDestruction: {
    hoverLeaveGrace.stop()
    focusPrimeTimer.stop()
    if (controller) controller.setHovered(island, false)
  }

  visible: mapped
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: "dicey-bar-island"
  // Strictly above NotificationBackdrop (WlrLayer.Top) so the backdrop never
  // intercepts clicks or blurs the cards.
  WlrLayershell.layer: WlrLayer.Overlay
  // Passive toasts NEVER grab keyboard focus; empty and populated panels both
  // prime Exclusive -> OnDemand immediately.
  WlrLayershell.keyboardFocus: island.panelActive
    ? (island.focusPrimed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive)
    : WlrKeyboardFocus.None

  anchors.top: !bottomBar
  anchors.bottom: bottomBar
  margins.top: topMargin
  margins.bottom: 0
  // Stable bounded Wayland layer dimensions while mapped + exact click-through mask.
  implicitWidth: Math.ceil(expandedWidth + swipeMargin * 2)
  implicitHeight: Math.ceil(anchorOffset + maxWaterfallBudget)

  mask: Region {
    item: island.toastMode ? pill : null
    Region { item: island.toastMode && island.behind > 0 ? peekHitBand : null }
    Region { item: island.panelMounted && island.entryCount > 0 ? waterfall : null }
    Region { item: island.panelMounted ? sharedDock : null }
  }

  // Unified keyboard contract: Escape ALWAYS closes the entire panel.
  Item {
    id: keyScope
    focus: island.panelActive

    Keys.onEscapePressed: function(event) {
      event.accepted = true
      if (island.controller) island.controller.requestClose("escape")
    }

    Keys.onPressed: function(event) {
      if (!island.controller || !island.panelActive) return
      if (event.key === Qt.Key_M) {
        island.controller.toggleDnd()
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_B) {
        island.controller.toggleBackdropBlur()
        event.accepted = true
        return
      }
      if (island.emptyPanel) return
      if (event.key === Qt.Key_J || event.key === Qt.Key_Down) {
        island.controller.moveFocus(1)
        event.accepted = true
      } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up) {
        island.controller.moveFocus(-1)
        event.accepted = true
      } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        island.controller.activateFocused()
        event.accepted = true
      } else if (event.key === Qt.Key_Space) {
        island.controller.toggleFocusedGroup()
        event.accepted = true
      } else if (event.key === Qt.Key_Left) {
        island.controller.collapseFocusedGroup()
        event.accepted = true
      } else if (event.key === Qt.Key_Right) {
        island.controller.expandFocusedGroup()
        event.accepted = true
      } else if (event.key === Qt.Key_D || event.key === Qt.Key_Delete) {
        island.controller.dismissFocused()
        event.accepted = true
      }
    }
  }

  // Cards peeking behind the lead pill in passive compact stack mode.
  Repeater {
    model: island.maxPeek

    Rectangle {
      id: peekCard
      required property int index
      readonly property int depth: index + 1
      readonly property real reveal: island.toastMode && index < island.behind ? island.toastP : 0

      z: 10 - depth
      visible: reveal > 0.01
      opacity: reveal * 0.92
      width: Math.max(1, pill.width - 2 * island.stackInset * depth)
      height: pill.height
      x: Math.round((parent.width - width) / 2)
      y: pill.y + (island.bottomBar ? -1 : 1) * Math.round(reveal * island.peekStep * depth)
      radius: pill.radius
      color: pill.color
      border.width: 1
      border.color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b,
                            0.14 - 0.03 * depth)

      Behavior on y {
        NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
      }
    }
  }

  // Clickable strip covering the peeking edges so clicking them promotes to panel.
  Item {
    id: peekHitBand
    z: 11
    visible: island.toastMode && island.behind > 0
    width: Math.max(1, pill.width - 2 * island.stackInset)
    height: island.behind * island.peekStep + Style.space(2)
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar ? Math.max(0, pill.y - height) : pill.y + pill.height

    MouseArea {
      id: peekPointer
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      cursorShape: Qt.PointingHandCursor
      onClicked: function(mouse) {
        if (!island.controller || !island.controller.interactive || !island.leadItem) return
        if (mouse.button === Qt.LeftButton)
          island.controller.expandToastToPanel(pill.width, island.leadCardContentHeight, island.cardRadius)
        else
          island.controller.dismiss(island.leadItem.key, false)
      }
    }
  }

  // Passive toast pill (single or stacked). Driven solely by controller.anchorProgress
  // and hidden whenever the unified notification center waterfall is mounted.
  Rectangle {
    id: pill
    objectName: "toastPill"
    z: 20
    visible: island.toastMode
    width: Math.round(island.collapsedWidth + (island.layoutWidth - island.collapsedWidth) * island.toastP)
    height: Math.round(island.collapsedHeight + (island.leadCardExpandedHeight - island.collapsedHeight) * island.toastP)
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar ? parent.height - island.anchorOffset - height : island.anchorOffset
    radius: island.anchorItem.radius + (island.cardRadius - island.anchorItem.radius) * island.toastP
    color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 1.0)
    border.width: 1
    border.color: island.leadItem && island.leadItem.urgency === IslandModel.CRITICAL
      ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.72)
      : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.16)
    clip: true

    Rectangle {
      anchors.fill: parent
      radius: parent.radius
      color: island.leadItem && island.leadItem.urgency === IslandModel.CRITICAL
        ? Commons.Color.urgent
        : island.bar.foreground
      opacity: leadPointer.containsMouse ? 0.045 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(110) } }
    }

    MouseArea {
      id: leadPointer
      anchors.fill: parent
      enabled: island.toastMode
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      cursorShape: Qt.PointingHandCursor
      onClicked: function(mouse) {
        if (!island.controller || !island.controller.interactive || !island.leadItem) return
        if (mouse.button === Qt.LeftButton) {
          if (island.mode === "stack")
            island.controller.expandToastToPanel(pill.width, island.leadCardContentHeight, island.cardRadius)
          else
            island.controller.activate(island.leadItem.key)
        } else {
          island.controller.dismiss(island.leadItem.key, false)
        }
      }
    }

    Item {
      id: toastContent
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: island.layoutWidth
      opacity: IslandModel.easeOutCubic(IslandModel.segment(island.toastP, 0.40, 0.92))
      visible: opacity > 0.01

      Item {
        id: arrival
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: compactRail.top
        anchors.leftMargin: island.cardPadX
        anchors.rightMargin: island.cardPadX
        anchors.topMargin: island.cardPadY
        anchors.bottomMargin: island.cardPadY
        transform: Translate { id: arrivalShift }

        ParallelAnimation {
          id: arrivalAnimation
          NumberAnimation {
            target: arrivalShift; property: "y"
            from: (island.bottomBar ? 1 : -1) * Style.space(10); to: 0
            duration: Style.duration(220); easing.type: Easing.OutCubic
          }
          NumberAnimation {
            target: arrival; property: "opacity"; from: 0; to: 1
            duration: Style.duration(220); easing.type: Easing.OutCubic
          }
        }

        NotificationIslandCard {
          id: toastCard
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          bar: island.bar
          item: island.leadItem
          nowSeconds: island.nowSeconds
          expandedMode: false
          compact: island.compactLayout
        }
      }

      // Compact stack footer showing total waiting notifications across inbox.
      Item {
        id: compactRail
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: island.showCompactRail ? island.compactRailHeight : 0
        opacity: island.showCompactRail ? 1 : 0
        visible: height > 0
        clip: true

        Rectangle {
          anchors.fill: parent
          color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b,
                         leadPointer.containsMouse ? 0.08 : 0.045)
        }

        Rectangle {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          height: 1
          color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b,
                         leadPointer.containsMouse ? 0.30 : 0.16)
        }

        Item {
          anchors.fill: parent
          anchors.leftMargin: island.cardPadX
          anchors.rightMargin: island.cardPadX

          Text {
            id: moreCountLabel
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "+" + island.moreCount + " more"
            color: Commons.Color.accent
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Text {
            anchors.left: moreCountLabel.right
            anchors.leftMargin: Style.space(10)
            anchors.right: expandCta.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            visible: !island.compactLayout && text !== ""
            textFormat: Text.PlainText
            text: IslandModel.moreSendersLabel(island.controller ? island.controller.activeRows : [], 3)
            color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.62)
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
            maximumLineCount: 1
          }

          Row {
            id: expandCta
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(5)

            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: "Open center"
              color: Commons.Color.accent
              font.family: island.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: island.bottomBar ? "\u{f0143}" : "\u{f0140}"
              color: Commons.Color.accent
              font.family: island.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }
        }
      }
    }
  }

  // Unified waterfall list for the notification center.
  Notifications.NotificationWaterfall {
    id: waterfall
    z: 15
    visible: island.panelMounted && island.entryCount > 0
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar
      ? Math.max(island.dockHeight + island.dockGap, parent.height - island.anchorOffset - height)
      : island.anchorOffset
    bar: island.bar
    controller: island.controller
    expandedWidth: island.expandedWidth
    swipeMargin: island.swipeMargin
    minCardHeight: island.minCardHeight
    cardRadius: island.cardRadius
    cardPadX: island.cardPadX
    cardPadY: island.cardPadY
    compactLayout: island.compactLayout
    groupPeekRoom: island.groupPeekRoom
    intraGroupGap: island.intraGroupGap
    interGroupGap: island.interGroupGap
    maxViewportHeight: island.maxWaterfallViewportHeight
    anchorStartWidth: island.anchorStartWidth
    anchorStartHeight: island.anchorStartHeight
    anchorStartRadius: island.anchorStartRadius
    blurActive: island.blurActive
    nowSeconds: island.nowSeconds
    bottomBar: island.bottomBar
  }

  // Shared command dock reused for both populated waterfall and empty panel.
  Notifications.NotificationDock {
    id: sharedDock
    z: 16
    visible: island.panelMounted
    bar: island.bar
    controller: island.controller
    maxWidth: island.expandedWidth
    compactLayout: island.compactLayout
    blurActive: island.blurActive
    bottomBar: island.bottomBar
    dockGap: island.emptyPanel ? 0 : island.dockGap
    revealProgress: island.emptyPanel
      ? (island.controller ? island.controller.anchorProgress : 0)
      : (island.controller ? island.controller.dockProgress : 0)
    x: Math.round((parent.width - width) / 2)
    y: island.emptyPanel
      ? (island.bottomBar ? parent.height - island.anchorOffset - height : island.anchorOffset)
      : (island.bottomBar ? Math.max(0, waterfall.y - height) : waterfall.y + waterfall.height)
  }
}
