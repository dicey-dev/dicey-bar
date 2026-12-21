import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../NotificationIslandModel.js" as IslandModel

// Keyed ListView waterfall container with uniform-thickness cards, tighter
// intra-group spacing, stationary phase-aware horizontal swipe-to-dismiss, and
// smooth displacement on add, dismiss, and group expand/collapse.
Item {
  id: waterfallRoot
  objectName: "waterfallHitArea"

  required property var bar
  required property var controller
  required property real expandedWidth
  required property real swipeMargin
  required property real minCardHeight
  required property real cardRadius
  required property real cardPadX
  required property real cardPadY
  required property bool compactLayout
  required property real groupPeekRoom
  required property real intraGroupGap
  required property real interGroupGap
  required property real maxViewportHeight
  required property real anchorStartWidth
  required property real anchorStartHeight
  required property real anchorStartRadius
  required property bool blurActive
  required property double nowSeconds
  required property bool bottomBar

  property int delegateCreateCount: 0
  property var activeSwipeDelegate: null
  property bool swipeGestureLocked: false
  property var entryMap: ({})

  readonly property bool hovered: waterfallHover.hovered

  readonly property real contentHeightAnalytical: {
    let entries = controller ? controller.displayEntries : []
    if (!entries || entries.length === 0) return 0
    let total = 0
    for (let i = 0; i < entries.length; i++) {
      let e = entries[i]
      let next = i + 1 < entries.length ? entries[i + 1] : null
      total += minCardHeight
        + (e.kind === "group" ? groupPeekRoom : 0)
        + IslandModel.gapAfter(e, next, intraGroupGap, interGroupGap)
    }
    return total
  }
  readonly property real effectiveContentHeight: waterfallFlick.contentHeight > 0
    ? waterfallFlick.contentHeight
    : contentHeightAnalytical
  readonly property real viewportHeight: controller && controller.entryCount > 0
    ? Math.min(effectiveContentHeight, maxViewportHeight)
    : 0
  readonly property bool scrollable: effectiveContentHeight > maxViewportHeight + 1

  width: expandedWidth
  height: viewportHeight

  ListModel { id: entryModel }

  function entryRevision(e, next) {
    let it = e.item
    let gap = IslandModel.gapAfter(e, next, intraGroupGap, interGroupGap)
    let base = e.kind + "|" + e.groupId + "|" + e.groupCount + "|"
      + (e.groupExpanded ? "1" : "0") + "|" + (e.isGroupLead ? "1" : "0") + "|"
      + (e.groupMemberIndex || 0) + "|" + gap
    if (!it) return base
    return base + "|" + it.key + "|" + it.ts + "|" + it.summary + "|" + it.body
      + "|" + it.urgency + "|" + it.app + "|" + it.source
  }

  function syncEntryModel() {
    let list = controller ? (controller.displayEntries || []) : []
    let nextMap = {}
    let nextIds = {}
    for (let i = 0; i < list.length; i++) {
      let e = list[i]
      nextMap[e.id] = e
      nextIds[e.id] = true
    }
    entryMap = nextMap

    for (let r = entryModel.count - 1; r >= 0; r--) {
      if (!nextIds[entryModel.get(r).entryId]) entryModel.remove(r, 1)
    }

    for (let i = 0; i < list.length; i++) {
      let e = list[i]
      let next = i + 1 < list.length ? list[i + 1] : null
      let gap = IslandModel.gapAfter(e, next, intraGroupGap, interGroupGap)
      let rev = entryRevision(e, next)
      let found = -1
      for (let j = i; j < entryModel.count; j++) {
        if (entryModel.get(j).entryId === e.id) {
          found = j
          break
        }
      }
      if (found === -1) {
        entryModel.insert(i, {
          entryId: e.id,
          kind: e.kind,
          groupId: e.groupId || "",
          groupCount: e.groupCount || 1,
          groupExpanded: !!e.groupExpanded,
          isGroupLead: !!e.isGroupLead,
          groupMemberIndex: e.groupMemberIndex || 0,
          gapAfter: gap,
          revision: rev
        })
      } else {
        if (found !== i) entryModel.move(found, i, 1)
        let cur = entryModel.get(i)
        if (cur.revision !== rev) {
          entryModel.setProperty(i, "kind", e.kind)
          entryModel.setProperty(i, "groupId", e.groupId || "")
          entryModel.setProperty(i, "groupCount", e.groupCount || 1)
          entryModel.setProperty(i, "groupExpanded", !!e.groupExpanded)
          entryModel.setProperty(i, "isGroupLead", !!e.isGroupLead)
          entryModel.setProperty(i, "groupMemberIndex", e.groupMemberIndex || 0)
          entryModel.setProperty(i, "gapAfter", gap)
          entryModel.setProperty(i, "revision", rev)
        }
      }
    }
  }

  function resetSwipeState() {
    swipeIdleTimer.stop()
    if (activeSwipeDelegate && !activeSwipeDelegate.swipeDismissing)
      activeSwipeDelegate.cancelSwipe()
    activeSwipeDelegate = null
    swipeGestureLocked = false
  }

  function positionToAnchorEdge() {
    if (bottomBar) waterfallFlick.positionViewAtEnd()
    else waterfallFlick.positionViewAtBeginning()
  }

  function ensureIndexVisible(idx) {
    if (idx >= 0 && idx < entryModel.count)
      waterfallFlick.positionViewAtIndex(idx, ListView.Contain)
  }

  // Stationary phase-aware horizontal swipe router: receives zero-delta
  // Qt.ScrollBegin/Qt.ScrollEnd boundaries, retains initial card target across
  // horizontal translation, and locks out kinetic momentum until horizontal
  // events stop or a fresh Qt.ScrollBegin starts a new gesture.
  function handleWaterfallWheel(wheel) {
    if (!controller || !controller.panelActive) {
      wheel.accepted = false
      return
    }
    let phase = wheel.phase
    let dx = wheel.pixelDelta && wheel.pixelDelta.x !== 0
      ? wheel.pixelDelta.x
      : (wheel.angleDelta ? wheel.angleDelta.x * 0.45 : 0)
    let dy = wheel.pixelDelta && wheel.pixelDelta.y !== 0
      ? wheel.pixelDelta.y
      : (wheel.angleDelta ? wheel.angleDelta.y * 0.45 : 0)

    if (phase === Qt.ScrollBegin) {
      swipeIdleTimer.stop()
      if (activeSwipeDelegate && !activeSwipeDelegate.swipeDismissing)
        activeSwipeDelegate.cancelSwipe()
      activeSwipeDelegate = null
      swipeGestureLocked = false
      wheel.accepted = false
      return
    }

    if (phase === Qt.ScrollEnd) {
      if (activeSwipeDelegate && !activeSwipeDelegate.swipeDismissing) {
        activeSwipeDelegate.cancelSwipe()
        activeSwipeDelegate = null
      }
      if (swipeGestureLocked) swipeIdleTimer.restart()
      wheel.accepted = false
      return
    }

    if (Math.abs(dx) <= Math.abs(dy) || Math.abs(dx) < 0.5) {
      wheel.accepted = false
      return
    }

    wheel.accepted = true
    swipeIdleTimer.restart()
    if (swipeGestureLocked) return
    if (phase === Qt.ScrollMomentum && !activeSwipeDelegate) return

    let target = activeSwipeDelegate
    if (!target || target.swipeDismissing) {
      target = waterfallFlick.itemAt(waterfallFlick.width / 2, wheel.y + waterfallFlick.contentY)
      if (!target || target.swipeDismissing) return
      activeSwipeDelegate = target
    }
    if (target.applySwipeDelta(dx)) {
      swipeGestureLocked = true
      activeSwipeDelegate = null
    }
  }

  Timer {
    id: swipeIdleTimer
    interval: 260
    onTriggered: {
      waterfallRoot.swipeGestureLocked = false
      if (waterfallRoot.activeSwipeDelegate && !waterfallRoot.activeSwipeDelegate.swipeDismissing) {
        waterfallRoot.activeSwipeDelegate.cancelSwipe()
        waterfallRoot.activeSwipeDelegate = null
      }
    }
  }

  Connections {
    target: waterfallRoot.controller
    function onDisplayEntriesChanged() { waterfallRoot.syncEntryModel() }
    function onPhaseChanged() {
      if (!waterfallRoot.controller) return
      if (waterfallRoot.controller.phase === NotificationController.PanelOpening) {
        let shouldResetScroll = !waterfallRoot.controller.reversedFromClose
        waterfallRoot.syncEntryModel()
        if (shouldResetScroll) {
          Qt.callLater(function() {
            if (waterfallRoot.controller && waterfallRoot.controller.panelActive
                && !waterfallRoot.controller.reversedFromClose)
              waterfallRoot.positionToAnchorEdge()
          })
        }
      } else if (waterfallRoot.controller.closing || !waterfallRoot.controller.panelMounted) {
        waterfallRoot.resetSwipeState()
      }
    }
    function onFocusedIndexChanged() {
      if (waterfallRoot.scrollable && waterfallRoot.controller && waterfallRoot.controller.focusedIndex >= 0)
        waterfallRoot.ensureIndexVisible(waterfallRoot.controller.focusedIndex)
    }
    function onGroupCollapsed(groupId) {
      // Keep the collapsed group lead inside the viewport without resetting
      // scroll to the top of a long inbox.
      let leadId = "group:" + groupId
      for (let i = 0; i < entryModel.count; i++) {
        if (entryModel.get(i).entryId === leadId) {
          waterfallRoot.ensureIndexVisible(i)
          break
        }
      }
    }
  }

  Component.onCompleted: syncEntryModel()
  Component.onDestruction: resetSwipeState()

  HoverHandler {
    id: waterfallHover
    enabled: !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
  }

  ListView {
    id: waterfallFlick
    objectName: "waterfallFlick"
    readonly property var entryMap: waterfallRoot.entryMap
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.leftMargin: -waterfallRoot.swipeMargin
    anchors.rightMargin: -waterfallRoot.swipeMargin
    spacing: 0
    model: entryModel
    boundsBehavior: Flickable.StopAtBounds
    interactive: waterfallRoot.scrollable && !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
    clip: true
    cacheBuffer: Style.space(2000)

    displaced: Transition {
      NumberAnimation {
        properties: "y"
        duration: Style.duration(200)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    WheelScroll {
      flickable: waterfallFlick
      stepHeight: Style.space(56)
    }

    delegate: NotificationDelegate {
      bar: waterfallRoot.bar
      controller: waterfallRoot.controller
      listView: waterfallFlick
      expandedWidth: waterfallRoot.expandedWidth
      swipeMargin: waterfallRoot.swipeMargin
      minCardHeight: waterfallRoot.minCardHeight
      cardRadius: waterfallRoot.cardRadius
      cardPadX: waterfallRoot.cardPadX
      cardPadY: waterfallRoot.cardPadY
      compactLayout: waterfallRoot.compactLayout
      groupPeekRoom: waterfallRoot.groupPeekRoom
      anchorStartWidth: waterfallRoot.anchorStartWidth
      anchorStartHeight: waterfallRoot.anchorStartHeight
      anchorStartRadius: waterfallRoot.anchorStartRadius
      blurActive: waterfallRoot.blurActive
      nowSeconds: waterfallRoot.nowSeconds
      bottomBar: waterfallRoot.bottomBar
      onDelegateCreated: waterfallRoot.delegateCreateCount += 1
      onDelegateDestroyed: function(ref) {
        if (waterfallRoot.activeSwipeDelegate === ref)
          waterfallRoot.activeSwipeDelegate = null
      }
      onSwipeCommitted: function(keys) {
        if (!waterfallRoot.controller) return
        waterfallRoot.controller.commitDismissedKeys(keys)
      }
    }
  }

  // Stationary MouseArea (acceptedButtons: Qt.NoButton, hoverEnabled: false)
  // routes horizontal swipes & zero-delta phase boundaries while letting
  // clicks, hover, and vertical scroll pass straight through.
  MouseArea {
    id: waterfallSwipeArea
    objectName: "waterfallSwipeArea"
    anchors.fill: parent
    z: 50
    enabled: !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
    acceptedButtons: Qt.NoButton
    hoverEnabled: false
    onWheel: function(wheel) { waterfallRoot.handleWaterfallWheel(wheel) }
  }

  // Fixed viewport scrollbar floating cleanly in the right gutter outside the
  // card column so it never overlaps notification card borders or timestamps.
  Rectangle {
    id: scrollbarTrack
    objectName: "waterfallScrollbar"
    readonly property real gutterInset: Style.space(10)
    readonly property real scrollRange: Math.max(1, waterfallFlick.contentHeight - waterfallFlick.height)
    readonly property real scrollFraction: Math.max(0, Math.min(1, waterfallFlick.contentY / scrollRange))

    visible: waterfallRoot.scrollable && !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
    width: Style.space(3)
    radius: width / 2
    x: waterfallRoot.swipeMargin >= Style.space(14)
      ? (waterfallRoot.width + gutterInset)
      : (waterfallRoot.width - width - Style.space(2))
    y: Style.space(6)
    height: Math.max(0, waterfallFlick.height - Style.space(12))
    color: Qt.rgba(waterfallRoot.bar.foreground.r, waterfallRoot.bar.foreground.g, waterfallRoot.bar.foreground.b, 0.10)

    Rectangle {
      width: parent.width
      radius: parent.radius
      height: Math.min(
        parent.height,
        Math.max(Style.space(28), parent.height * waterfallFlick.height / Math.max(1, waterfallFlick.contentHeight)))
      y: Math.round((parent.height - height) * scrollbarTrack.scrollFraction)
      color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.62)
    }
  }
}
