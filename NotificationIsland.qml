import Quickshell
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "NotificationIslandModel.js" as IslandModel

// The center island's expanded state: a pill that morphs out of the clock
// island, shows the newest notification, stacks multiple arrivals with a
// compact summary rail, and expands on click into separate
// cascading themed cards with staggered descent and reverse collapse. It is a
// separate, click-through-outside-the-cards layer surface so the bar's own
// surface (and its exclusive zone) never changes size.
PanelWindow {
  id: island

  // Bar.qml root, which owns the shared notification feed.
  required property var bar
  // The in-bar center island the pill grows from and returns to.
  required property Rectangle anchorItem

  // The bar window's output. Reading this window's own `screen` here loops:
  // mapping the window re-announces it.
  required property string screenName
  property real screenHeight: 0

  readonly property bool onThisScreen: bar.islandItem !== null && screenName !== ""
    && bar.islandScreen === screenName
  readonly property bool wanted: onThisScreen && bar.islandEnabled && !bar.barHidden && !bar.vertical
    && anchorItem.visible

  // `open` drives the clock morph; `mapped` keeps the surface up until the pill
  // has shrunk back onto the clock island.
  property bool open: false
  property bool mapped: false
  property var item: null
  property var displayStack: []
  property bool ownsExpanded: false
  readonly property bool expanded: open && onThisScreen && bar.islandExpanded && displayStack.length > 1
  property bool waterfallVisible: false
  property bool waterfallSettled: false
  property bool focusPrimed: false
  property bool pendingBottomScroll: false
  property double nowSeconds: Date.now() / 1000
  readonly property bool bottomBar: bar.position === "bottom"

  readonly property int stackCount: IslandModel.activeCount(displayStack)
  readonly property int moreCount: IslandModel.moreCount(displayStack)
  readonly property string mode: IslandModel.modeFor(open, stackCount, expanded)
  readonly property var tailItems: waterfallVisible ? IslandModel.tailForDisplay(displayStack, bottomBar) : []
  readonly property int tailCount: tailItems.length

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
  // Target card width while open (kept at expanded scale during close morph so
  // the inner text layout never reflows at the narrow clock width).
  readonly property real layoutWidth: mode === "open"
    ? expandedWidth
    : (mode === "stack" ? stackWidth : singleWidth)
  readonly property bool compactLayout: layoutWidth < Style.space(440)
  // Where the clock island sits inside the bar surface.
  readonly property real anchorOffset: Math.max(0, (bar.barSize - collapsedHeight) / 2)

  readonly property real cardPadX: compactLayout ? Style.space(12) : Style.space(16)
  readonly property real cardPadY: compactLayout ? Style.space(11) : Style.space(14)
  readonly property real cardRadius: Style.space(14)
  readonly property real compactRailHeight: Style.space(32)
  readonly property bool showCompactRail: open && stackCount > 1 && !expanded
  readonly property real leadCardExpandedHeight: Math.max(
    collapsedHeight,
    Style.space(66),
    Math.ceil(leadCardBody.implicitHeight + cardPadY * 2 + (showCompactRail ? compactRailHeight : 0)))

  // The theme's notification border, as on Omarchy's own toasts; critical
  // notifications use the theme's urgent color instead.
  readonly property real borderWidth: Math.max(1, Style.space(2))
  readonly property var stackBorderSpec: Border.surfaceSpec(
    "notifications", "border", Commons.Color.notifications.border, borderWidth)
  readonly property var collapseBorderSpec: Border.surfaceSpec(
    "notifications", "border", Commons.Color.notifications.border, Math.max(1, Style.space(1)))
  readonly property var borderSpec: borderSpecFor(item)

  function borderSpecFor(entry) {
    return entry && entry.urgency === IslandModel.CRITICAL
      ? Border.flat(Commons.Color.urgent, borderWidth)
      : stackBorderSpec
  }

  // Up to MAX_PEEK earlier notifications peek out behind the pill in compact stack.
  readonly property int maxPeek: IslandModel.MAX_PEEK
  readonly property int behind: open && !expanded
    ? Math.max(0, Math.min(maxPeek, stackCount - 1))
    : 0
  readonly property real peekStep: pointerInside ? Style.space(10) : Style.space(7)
  readonly property real maxPeekRoom: maxPeek * Style.space(10) + Style.space(4)
  readonly property real stackInset: compactLayout ? Style.space(10) : Style.space(14)

  // Cascading waterfall geometry, bounded inside the monitor height with scroll.
  readonly property real cardGap: Style.space(8)
  readonly property real collapseBarHeight: Style.space(32)
  readonly property real topMargin: bottomBar ? 0 : bar.topIslandMargin
  readonly property real effectiveScreenHeight: screenHeight > 0 ? screenHeight : Style.space(900)
  readonly property real maxWaterfallBudget: Math.max(
    Style.space(220),
    effectiveScreenHeight - topMargin - anchorOffset - Style.space(48))
  readonly property real maxTailViewportHeight: Math.max(
    Style.space(96),
    maxWaterfallBudget - leadCardExpandedHeight - cardGap * 2 - collapseBarHeight)
  readonly property real tailViewportHeight: tailCount > 0
    ? Math.min(tailColumn.implicitHeight, maxTailViewportHeight)
    : 0
  readonly property bool tailScrollable: tailColumn.implicitHeight > maxTailViewportHeight + 1

  readonly property bool pointerInside: leadPointer.containsMouse
    || peekPointer.containsMouse
    || tailHover.hovered
    || collapseHover.hovered

  onPointerInsideChanged: {
    if (!open) return
    if (pointerInside) {
      hoverLeaveGrace.stop()
      bar.setIslandHovered(island, true)
    } else {
      hoverLeaveGrace.restart()
    }
  }

  Timer {
    id: hoverLeaveGrace
    interval: 80
    onTriggered: if (!island.pointerInside) island.bar.setIslandHovered(island, false)
  }

  // Only tick relative timestamps while the island is actually open.
  Timer {
    id: ageTick
    interval: 30000
    repeat: true
    running: island.open
    onTriggered: island.nowSeconds = Date.now() / 1000
  }

  onWantedChanged: wanted ? show() : hide()

  Connections {
    target: island.bar
    function onIslandSerialChanged() {
      if (!island.wanted) return
      var stacking = island.open && island.item !== null
      // New content in an open pill: a click aimed at the old one must not land.
      island.clickable = false
      expandClickArm.stop()
      clickArm.restart()
      island.show()
      if (stacking) arrivalAnimation.restart()
    }
    function onIslandStackChanged() {
      if (!island.wanted) return
      island.displayStack = (island.bar.islandStack || []).slice()
      if (island.bar.islandItem) island.item = island.bar.islandItem
    }
  }

  function show() {
    item = bar.islandItem
    displayStack = (bar.islandStack || []).slice()
    nowSeconds = Date.now() / 1000
    mapped = true
    collapseDone.stop()
    // Let the surface map at the clock island's size before growing.
    Qt.callLater(function() { if (island.wanted) island.open = true })
  }

  function hide() {
    var hadExpanded = ownsExpanded
    ownsExpanded = false
    open = false
    clickable = false
    clickArm.stop()
    expandClickArm.stop()
    hoverLeaveGrace.stop()
    focusPrimeTimer.stop()
    focusPrimed = false
    waterfallSettleTimer.stop()
    waterfallCollapseTimer.stop()
    waterfallSettled = false
    waterfallVisible = false
    pendingBottomScroll = false
    if (hadExpanded) bar.setIslandExpanded(false)
    bar.setIslandHovered(island, false)
    collapseDone.restart()
  }

  function expandWaterfall() {
    if (!open || !wanted || stackCount <= 1) return
    ownsExpanded = true
    clickable = false
    expandClickArm.restart()
    bar.setIslandExpanded(true)
  }

  function collapseWaterfall() {
    focusPrimeTimer.stop()
    focusPrimed = false
    if (ownsExpanded) {
      ownsExpanded = false
      bar.setIslandExpanded(false)
    } else if (onThisScreen && bar.islandExpanded) {
      bar.setIslandExpanded(false)
    }
  }

  onExpandedChanged: {
    if (expanded) {
      waterfallCollapseTimer.stop()
      waterfallVisible = true
      waterfallSettled = false
      waterfallSettleTimer.restart()
      pendingBottomScroll = bottomBar
      focusPrimed = false
      focusPrimeTimer.restart()
      Qt.callLater(function() {
        if (island.open && island.expanded) {
          keyScope.forceActiveFocus()
          if (!island.bottomBar) tailFlick.contentY = 0
          else if (tailFlick.contentHeight > 0) {
            tailFlick.contentY = Math.max(0, tailFlick.contentHeight - tailFlick.height)
            island.pendingBottomScroll = false
          }
        }
      })
    } else {
      if (!bar.islandExpanded) ownsExpanded = false
      pendingBottomScroll = false
      focusPrimeTimer.stop()
      focusPrimed = false
      waterfallSettleTimer.stop()
      waterfallSettled = false
      if (waterfallVisible) {
        if (Style.duration(1) === 0) waterfallVisible = false
        else waterfallCollapseTimer.restart()
      }
    }
  }

  Timer {
    id: collapseDone
    interval: Style.duration(160) + 40
    onTriggered: if (!island.open) {
      // An unmapped surface may never send a pointer leave.
      island.bar.setIslandHovered(island, false)
      island.mapped = false
      island.item = null
      island.displayStack = []
    }
  }

  Timer {
    id: waterfallSettleTimer
    interval: Style.duration(340) + 30
    onTriggered: if (island.expanded) island.waterfallSettled = true
  }

  Timer {
    id: waterfallCollapseTimer
    interval: Style.duration(280) + 40
    onTriggered: if (!island.expanded) island.waterfallVisible = false
  }

  // Brief Exclusive prime -> OnDemand when expanded, matching Omarchy's
  // KeyboardPanel so Escape works immediately without ever grabbing the
  // keyboard when closed, single, or compact-stacked.
  Timer {
    id: focusPrimeTimer
    interval: 75
    onTriggered: if (island.open && island.expanded) island.focusPrimed = true
  }

  // A pill that appears under the pointer must not take a click meant for
  // whatever was there a moment ago.
  property bool clickable: false
  onOpenChanged: {
    clickable = false
    expandClickArm.stop()
    if (open) clickArm.restart()
    else clickArm.stop()
  }
  Timer {
    id: clickArm
    interval: 400
    onTriggered: island.clickable = island.open
  }
  Timer {
    id: expandClickArm
    interval: Style.duration(340)
    onTriggered: if (!clickArm.running) island.clickable = island.open
  }

  Component.onDestruction: {
    hoverLeaveGrace.stop()
    focusPrimeTimer.stop()
    if (ownsExpanded) {
      ownsExpanded = false
      bar.setIslandExpanded(false)
    }
    bar.setIslandHovered(island, false)
  }

  visible: mapped
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: "dicey-bar-island"
  WlrLayershell.layer: WlrLayer.Top
  // Never grab keyboard focus when closed, single, or compact stack.
  WlrLayershell.keyboardFocus: island.open && island.expanded
    ? (island.focusPrimed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive)
    : WlrKeyboardFocus.None

  // Anchored to one edge only, so the compositor centers it horizontally,
  // exactly like the full-width bar centers its clock island.
  anchors.top: !bottomBar
  anchors.bottom: bottomBar
  margins.top: topMargin
  margins.bottom: 0
  implicitWidth: Math.ceil(expandedWidth)
  implicitHeight: waterfallVisible && tailCount > 0
    ? Math.ceil(anchorOffset + leadCardExpandedHeight + cardGap + tailViewportHeight
                + cardGap + collapseBarHeight + Style.space(6))
    : Math.ceil(anchorOffset + leadCardExpandedHeight + maxPeekRoom)

  // Click-through everywhere outside the visible card(s) and collapse capsule.
  mask: Region {
    item: island.open ? pill : null
    Region { item: island.open && island.behind > 0 ? peekHitBand : null }
    Region { item: island.open && island.expanded && island.tailCount > 0 ? tailHitArea : null }
    Region { item: island.open && island.expanded && island.tailCount > 0 ? collapseHitArea : null }
  }

  Item {
    id: keyScope
    focus: island.open && island.expanded
    Keys.onEscapePressed: function(event) {
      island.collapseWaterfall()
      event.accepted = true
    }
  }

  // Cards peeking behind the lead pill in compact stack mode, nearest first.
  Repeater {
    model: island.maxPeek

    BorderSurface {
      id: peekCard
      required property int index
      readonly property int depth: index + 1
      property real reveal: island.open && !island.expanded && index < island.behind ? 1 : 0
      Behavior on reveal {
        NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
      }

      z: 10 - depth
      visible: reveal > 0
      opacity: reveal
      width: Math.max(1, pill.width - 2 * island.stackInset * depth)
      height: pill.height
      x: Math.round((parent.width - width) / 2)
      y: pill.y + (island.bottomBar ? -1 : 1) * Math.round(reveal * island.peekStep * depth)
      radius: pill.radius
      color: pill.color
      borderSpec: island.stackBorderSpec

      Behavior on y {
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
      }

      Rectangle {
        anchors.fill: parent
        radius: parent.radius
        color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b,
                       0.26 * peekCard.depth)
      }
    }
  }

  // Clickable strip covering the peeking edges so clicking them expands too.
  Item {
    id: peekHitBand
    z: 11
    visible: island.open && island.behind > 0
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
        if (!island.item || !island.clickable) return
        if (mouse.button === Qt.LeftButton) island.expandWaterfall()
        else island.bar.dismissIsland(island.item.key, false)
      }
    }
  }

  component CardTint: Rectangle {
    id: tint
    required property bool critical
    required property bool hovered
    required property bool marked
    property real bottomInset: 0
    readonly property color tone: critical ? Commons.Color.urgent : Commons.Color.accent

    anchors.fill: parent
    radius: parent.radius
    gradient: Gradient {
      GradientStop { position: 0; color: Qt.rgba(tint.tone.r, tint.tone.g, tint.tone.b, 0.06) }
      GradientStop { position: 0.55; color: "transparent" }
    }
    Rectangle {
      anchors.fill: parent
      radius: parent.radius
      color: Commons.Color.accent
      opacity: tint.hovered ? 0.06 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
    }
    Rectangle {
      width: Style.space(3)
      radius: width / 2
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      anchors.topMargin: Style.space(10)
      anchors.bottomMargin: tint.bottomInset + Style.space(10)
      color: tint.tone
      opacity: tint.critical || tint.marked ? 0.9 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
    }
  }

  // Anchored lead card (newest notification). Morphs directly from/to the
  // center clock island and stays anchored at index 0 when expanded.
  Rectangle {
    id: pill
    z: 20
    width: island.open ? island.layoutWidth : island.collapsedWidth
    height: island.open ? island.leadCardExpandedHeight : island.collapsedHeight
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar ? parent.height - island.anchorOffset - height : island.anchorOffset
    radius: island.open ? island.cardRadius : island.anchorItem.radius
    color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 1)
    clip: true

    Behavior on width {
      NumberAnimation {
        duration: island.open ? Style.duration(240) : Style.duration(160)
        easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
      }
    }
    Behavior on height {
      NumberAnimation {
        duration: island.open ? Style.duration(240) : Style.duration(160)
        easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
      }
    }
    Behavior on radius {
      NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
    }

    CardTint {
      critical: !!island.item && island.item.urgency === IslandModel.CRITICAL
      hovered: leadPointer.containsMouse
      marked: island.expanded && hovered
      bottomInset: compactRail.height
      opacity: island.open ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
    }

    MouseArea {
      id: leadPointer
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      cursorShape: Qt.PointingHandCursor
      onClicked: function(mouse) {
        if (!island.item || !island.clickable) return
        if (mouse.button === Qt.LeftButton) {
          if (island.mode === "stack") island.expandWaterfall()
          else island.bar.activateIsland(island.item.key)
        } else {
          island.bar.dismissIsland(island.item.key, island.expanded)
        }
      }
    }

    Item {
      id: content
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: island.layoutWidth
      opacity: island.open && pill.width >= island.layoutWidth * 0.86 ? 1 : 0
      visible: opacity > 0
      Behavior on opacity {
        NumberAnimation {
          duration: island.open ? Style.duration(140) : Style.duration(80)
          easing.type: Easing.OutCubic
        }
      }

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
          id: leadCardBody
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          bar: island.bar
          item: island.item
          nowSeconds: island.nowSeconds
          expandedMode: island.expanded
          compact: island.compactLayout
        }
      }

      // Compact stack footer with +N more and Expand all.
      Item {
        id: compactRail
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: island.showCompactRail ? island.compactRailHeight : 0
        opacity: island.showCompactRail ? 1 : 0
        visible: height > 0
        clip: true

        Behavior on height {
          NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
        }
        Behavior on opacity {
          NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
        }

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
            id: queuedSenders
            anchors.left: moreCountLabel.right
            anchors.leftMargin: Style.space(10)
            anchors.right: expandCta.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            visible: !island.compactLayout && text !== ""
            textFormat: Text.PlainText
            text: IslandModel.moreSendersLabel(island.displayStack, 3)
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
              text: "Expand all"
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

    // Drawn over the content so the border sits on the pill's edge; it fades
    // in with the morph and out before the pill becomes the clock island.
    BorderSurface {
      anchors.fill: parent
      color: "transparent"
      radius: pill.radius
      borderSpec: island.borderSpec
      opacity: island.open ? 1 : 0
      Behavior on opacity {
        NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
      }
    }
  }

  // Hover & input bridge covering the gap between leadCard and the cascading
  // tail cards so pointer movement never drops hover between cards.
  Item {
    id: tailHitArea
    z: 15
    visible: island.waterfallVisible && island.tailCount > 0
    width: island.expandedWidth
    height: island.tailViewportHeight + island.cardGap
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar
      ? Math.max(island.collapseBarHeight + island.cardGap, pill.y - height)
      : pill.y + pill.height

    HoverHandler {
      id: tailHover
      enabled: island.open && island.expanded
    }

    Flickable {
      id: tailFlick
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: island.bottomBar ? parent.top : undefined
      anchors.bottom: island.bottomBar ? undefined : parent.bottom
      height: island.tailViewportHeight
      contentWidth: width
      contentHeight: tailColumn.implicitHeight
      boundsBehavior: Flickable.StopAtBounds
      interactive: island.tailScrollable
      clip: true

      onContentHeightChanged: {
        if (island.pendingBottomScroll && contentHeight > 0) {
          contentY = Math.max(0, contentHeight - height)
          island.pendingBottomScroll = false
        }
      }

      WheelScroll {
        flickable: tailFlick
        stepHeight: Style.space(56)
      }

      Column {
        id: tailColumn
        width: tailFlick.width
        spacing: island.cardGap

        Repeater {
          id: tailRepeater
          model: island.tailItems

          Item {
            id: cardDelegate
            required property var modelData
            required property int index

            readonly property int distFromAnchor: island.bottomBar
              ? Math.max(0, island.tailCount - 1 - index)
              : index
            readonly property bool critical: !!(modelData && modelData.urgency === IslandModel.CRITICAL)
            property bool cardShown: false
            // Each card starts behind the one above it. Mirror the travel
            // for a bottom bar and never move more than a viewport.
            readonly property real travel: Math.min(tailFlick.height, island.bottomBar
              ? tailColumn.implicitHeight - y : y + height)
            z: -distFromAnchor

            width: tailColumn.width
            height: Math.max(Style.space(62), Math.ceil(tailCardBody.implicitHeight + island.cardPadY * 2))

            function syncReveal() {
              var want = island.expanded
              var delay = Style.duration(IslandModel.staggerDelay(
                cardDelegate.distFromAnchor, island.tailCount, want))
              if (delay <= 0 || (want && island.waterfallSettled)) {
                staggerTimer.stop()
                cardShown = want
              } else {
                staggerTimer.interval = delay
                staggerTimer.restart()
              }
            }

            Component.onCompleted: {
              if (island.expanded) {
                if (island.waterfallSettled || Style.duration(1) === 0) {
                  cardShown = true
                } else {
                  Qt.callLater(syncReveal)
                }
              }
            }

            Connections {
              target: island
              function onExpandedChanged() { cardDelegate.syncReveal() }
            }

            Timer {
              id: staggerTimer
              repeat: false
              onTriggered: cardDelegate.cardShown = island.expanded
            }

            Rectangle {
              id: cardSurface
              anchors.fill: parent
              radius: island.cardRadius
              color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 1)
              clip: true
              opacity: cardDelegate.cardShown ? 1 : 0
              scale: cardDelegate.cardShown ? 1 : 0.96
              transform: Translate {
                y: cardDelegate.cardShown ? 0 : (island.bottomBar ? 1 : -1) * cardDelegate.travel
                Behavior on y {
                  NumberAnimation {
                    duration: cardDelegate.cardShown ? Style.duration(240) : Style.duration(140)
                    easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
                  }
                }
              }

              Behavior on opacity {
                NumberAnimation {
                  duration: cardDelegate.cardShown ? Style.duration(75) : Style.duration(130)
                  easing.type: Easing.OutCubic
                }
              }
              Behavior on scale {
                NumberAnimation {
                  duration: cardDelegate.cardShown ? Style.duration(220) : Style.duration(130)
                  easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
                }
              }

              CardTint {
                critical: cardDelegate.critical
                hovered: cardPointer.containsMouse
                marked: hovered
              }

              MouseArea {
                id: cardPointer
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                cursorShape: Qt.PointingHandCursor
                onClicked: function(mouse) {
                  if (!island.clickable || !island.expanded || !cardDelegate.cardShown) return
                  if (mouse.button === Qt.LeftButton)
                    island.bar.activateIsland(cardDelegate.modelData.key)
                  else
                    island.bar.dismissIsland(cardDelegate.modelData.key, true)
                }
              }

              NotificationIslandCard {
                id: tailCardBody
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: island.cardPadX
                anchors.rightMargin: island.cardPadX
                bar: island.bar
                item: cardDelegate.modelData
                nowSeconds: island.nowSeconds
                expandedMode: true
                compact: island.compactLayout
              }

              BorderSurface {
                anchors.fill: parent
                color: "transparent"
                radius: cardSurface.radius
                borderSpec: island.borderSpecFor(cardDelegate.modelData)
              }
            }
          }
        }
      }
    }

    // Keep the thumb fixed to the viewport, outside the moving content.
    Rectangle {
      visible: island.tailScrollable && island.expanded
      width: Style.space(3)
      radius: width / 2
      anchors.right: parent.right
      anchors.rightMargin: Style.space(3)
      y: tailFlick.y + (tailFlick.height - height) * tailFlick.contentY
        / Math.max(1, tailFlick.contentHeight - tailFlick.height)
      height: Math.max(Style.space(24), tailFlick.height * tailFlick.height / Math.max(1, tailFlick.contentHeight))
      color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
    }
  }

  // Separate themed collapse capsule at the far end of the waterfall.
  Item {
    id: collapseHitArea
    z: 16
    visible: island.waterfallVisible && island.tailCount > 0
    width: collapseBar.width
    height: island.collapseBarHeight + island.cardGap
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar
      ? Math.max(0, tailHitArea.y - height)
      : tailHitArea.y + tailHitArea.height

    HoverHandler {
      id: collapseHover
      enabled: island.open && island.expanded
    }

    BorderSurface {
      id: collapseBar
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: island.bottomBar ? parent.top : undefined
      anchors.bottom: island.bottomBar ? undefined : parent.bottom
      width: Math.min(island.expandedWidth, collapseRow.implicitWidth + Style.space(28))
      height: island.collapseBarHeight
      radius: height / 2
      color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 0.98)
      borderSpec: island.collapseBorderSpec
      opacity: island.expanded && (island.waterfallSettled || Style.reduceMotion) ? 1 : 0
      scale: island.expanded ? 1 : 0.96
      transform: Translate {
        y: island.expanded ? 0 : (island.bottomBar ? 1 : -1) * Style.space(10)
        Behavior on y {
          NumberAnimation {
            duration: island.expanded ? Style.duration(220) : Style.duration(120)
            easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
          }
        }
      }

      Behavior on opacity {
        NumberAnimation {
          duration: island.expanded ? Style.duration(200) : Style.duration(100)
          easing.type: Easing.OutCubic
        }
      }
      Behavior on scale {
        NumberAnimation {
          duration: island.expanded ? Style.duration(200) : Style.duration(100)
          easing.type: Easing.OutCubic
        }
      }

      Rectangle {
        anchors.fill: parent
        radius: parent.radius
        color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.10)
        opacity: collapsePointer.containsMouse ? 1 : 0
        Behavior on opacity {
          NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
        }
      }

      Row {
        id: collapseRow
        anchors.centerIn: parent
        spacing: Style.space(10)

        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: island.stackCount + " notifications"
          color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.86)
          font.family: island.bar.fontFamily
          font.pixelSize: Style.font.caption
        }

        Rectangle {
          visible: !island.compactLayout
          anchors.verticalCenter: parent.verticalCenter
          width: escText.implicitWidth + Style.space(10)
          height: escText.implicitHeight + Style.space(4)
          radius: Style.space(4)
          color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.08)
          border.width: 1
          border.color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.18)

          Text {
            id: escText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "Esc"
            color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.72)
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        Row {
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(4)

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "Collapse"
            color: Commons.Color.accent
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: island.bottomBar ? "\u{f0140}" : "\u{f0143}"
            color: Commons.Color.accent
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }
      }

      MouseArea {
        id: collapsePointer
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        cursorShape: Qt.PointingHandCursor
        onClicked: if (island.clickable) island.collapseWaterfall()
      }
    }
  }
}
