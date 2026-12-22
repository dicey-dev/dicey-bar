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
  property bool dockHovered: false

  // VS Code-style sticky expanded group header state (recomputed on scroll/layout).
  property string stickyGroupId: ""
  property var stickyGroupItem: null
  property int stickyGroupCount: 0
  property real stickyOffsetY: 0

  readonly property real headerBarHeight: Style.space(30)
  readonly property real headerGap: Style.space(8)
  readonly property real stickyClipTop: (stickyGroupId !== ""
      && !!(controller && controller.panelMounted))
    ? Math.max(0, headerBarHeight + stickyOffsetY)
    : 0
  readonly property real dockHeight: Style.space(40)
  readonly property real dockTopGap: Style.space(14)
  readonly property real dockBottomPad: Style.space(20)
  readonly property real dockFooterHeight: dockHeight + dockTopGap + dockBottomPad

  readonly property bool hovered: waterfallHover.hovered || dockHovered || stickyHeaderHover.hovered

  readonly property real contentHeightAnalytical: {
    let entries = controller ? controller.displayEntries : []
    if (!entries || entries.length === 0) return 0
    let total = 0
    for (let i = 0; i < entries.length; i++) {
      let e = entries[i]
      let next = i + 1 < entries.length ? entries[i + 1] : null
      let peekH = 0
      if (e.kind === "group") {
        let count = e.groupCount || 2
        peekH = Math.min(2, Math.max(0, count - 1)) * Style.space(5)
          + (count > 3 ? Style.space(10) : 0)
      }
      let isTopVisual = !!(e.groupExpanded && (bottomBar ? (e.groupMemberIndex >= (e.groupCount || 1) - 1) : (e.groupMemberIndex === 0)))
      let hdrH = isTopVisual ? (headerBarHeight + headerGap) : 0
      total += hdrH + minCardHeight
        + peekH
        + IslandModel.gapAfter(e, next, intraGroupGap, interGroupGap)
    }
    return total + dockFooterHeight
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
    Qt.callLater(updateStickyHeader)
  }

  // Recompute which expanded group (if any) overflows past the top edge of the
  // scrollable viewport, pinning its header at y=0 and pushing it smoothly out
  // as the group's final card scrolls past the top edge.
  function updateStickyHeader() {
    if (!controller || !controller.panelMounted || entryModel.count === 0) {
      stickyGroupId = ""
      stickyGroupItem = null
      stickyGroupCount = 0
      stickyOffsetY = 0
      return
    }
    let viewTop = waterfallFlick.contentY
    let probeX = waterfallFlick.width / 2
    let topIdx = waterfallFlick.indexAt(probeX, viewTop + 1)
    if (topIdx < 0) topIdx = waterfallFlick.indexAt(probeX, viewTop + Math.max(2, interGroupGap + 2))
    if (topIdx < 0 || topIdx >= entryModel.count) {
      stickyGroupId = ""
      stickyGroupItem = null
      stickyGroupCount = 0
      stickyOffsetY = 0
      return
    }
    let row = entryModel.get(topIdx)
    if (!row || !row.groupExpanded || !row.groupId) {
      stickyGroupId = ""
      stickyGroupItem = null
      stickyGroupCount = 0
      stickyOffsetY = 0
      return
    }

    let gid = row.groupId
    let firstIdx = topIdx
    while (firstIdx > 0) {
      let prev = entryModel.get(firstIdx - 1)
      if (!prev || !prev.groupExpanded || prev.groupId !== gid) break
      firstIdx -= 1
    }
    let firstDel = waterfallFlick.itemAtIndex(firstIdx)
    // If the group's inline header is still on-screen at or below viewTop, let
    // the inline header render naturally with zero sticky overlay.
    if (firstDel && firstDel.y >= viewTop - 0.5) {
      stickyGroupId = ""
      stickyGroupItem = null
      stickyGroupCount = 0
      stickyOffsetY = 0
      return
    }

    let lastIdx = topIdx
    while (lastIdx + 1 < entryModel.count) {
      let nxt = entryModel.get(lastIdx + 1)
      if (!nxt || !nxt.groupExpanded || nxt.groupId !== gid) break
      lastIdx += 1
    }
    let offset = 0
    let lastDel = waterfallFlick.itemAtIndex(lastIdx)
    if (lastDel) {
      let groupBottom = lastDel.y + lastDel.inlineHeaderRoom + lastDel.surfaceSlotHeight
      let remaining = groupBottom - viewTop
      if (remaining <= 0) {
        stickyGroupId = ""
        stickyGroupItem = null
        stickyGroupCount = 0
        stickyOffsetY = 0
        return
      }
      if (remaining < headerBarHeight) {
        offset = remaining - headerBarHeight
      }
    }

    let leadEntry = entryMap["group:" + gid] || entryMap[row.entryId] || null
    stickyGroupId = gid
    stickyGroupItem = leadEntry ? leadEntry.item : null
    stickyGroupCount = row.groupCount || (leadEntry ? leadEntry.groupCount : 0)
    stickyOffsetY = offset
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
    // Do not start a swipe-to-dismiss gesture through the pinned sticky header.
    if (!activeSwipeDelegate && stickyGroupId !== "" && wheel.y < headerBarHeight + stickyOffsetY) {
      wheel.accepted = false
      return
    }

    let target = activeSwipeDelegate
    if (!target || target.swipeDismissing) {
      let listY = wheel.y + waterfallFlick.contentY
      target = waterfallFlick.itemAt(waterfallFlick.width / 2, listY)
      if (!target || target.swipeDismissing) return
      // Ignore horizontal swipes over a card's inline group header bar.
      if (target.inlineHeaderRoom > 0 && listY < target.y + target.inlineHeaderRoom) {
        wheel.accepted = false
        return
      }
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
        if (!waterfallRoot.controller.panelMounted) waterfallRoot.updateStickyHeader()
      }
    }
    function onFocusedIndexChanged() {
      if (waterfallRoot.scrollable && waterfallRoot.controller && waterfallRoot.controller.focusedIndex >= 0)
        waterfallRoot.ensureIndexVisible(waterfallRoot.controller.focusedIndex)
    }
    function onGroupCollapsed(groupId) {
      // Keep the collapsed group lead cleanly inside the viewport (if the user
      // collapsed from a pinned sticky header mid-group, land right at the lead).
      let wasSticky = (waterfallRoot.stickyGroupId === groupId)
      let leadId = "group:" + groupId
      for (let i = 0; i < entryModel.count; i++) {
        if (entryModel.get(i).entryId === leadId) {
          if (wasSticky) waterfallFlick.positionViewAtIndex(i, ListView.Beginning)
          else waterfallRoot.ensureIndexVisible(i)
          break
        }
      }
      Qt.callLater(waterfallRoot.updateStickyHeader)
    }
  }

  Component.onCompleted: syncEntryModel()
  Component.onDestruction: resetSwipeState()

  HoverHandler {
    id: waterfallHover
    enabled: !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
  }

  // Clips scrolling cards cleanly at the bottom edge of the transparent sticky
  // header (without shifting ListView geometry or contentY) so the blurred
  // wallpaper shines right through the header with no dark backing strip.
  Item {
    id: waterfallClipBox
    x: -waterfallRoot.swipeMargin
    width: parent.width + waterfallRoot.swipeMargin * 2
    y: waterfallRoot.stickyClipTop
    height: Math.max(0, parent.height - waterfallRoot.stickyClipTop)
    clip: true

    ListView {
      id: waterfallFlick
      objectName: "waterfallFlick"
      readonly property var entryMap: waterfallRoot.entryMap
      x: 0
      width: parent.width
      y: -waterfallRoot.stickyClipTop
      height: waterfallRoot.height
      spacing: 0
      model: entryModel
      boundsBehavior: Flickable.StopAtBounds
      interactive: waterfallRoot.scrollable && !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
      clip: false
      cacheBuffer: Style.space(2000)

      onContentYChanged: waterfallRoot.updateStickyHeader()
      onContentHeightChanged: Qt.callLater(waterfallRoot.updateStickyHeader)
      onHeightChanged: Qt.callLater(waterfallRoot.updateStickyHeader)

      header: waterfallRoot.bottomBar ? scrollableDockComponent : null
      footer: waterfallRoot.bottomBar ? null : scrollableDockComponent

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
        stickyGroupId: waterfallRoot.stickyGroupId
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
  }

  // Non-sticky command dock rendered as the last scrollable item in ListView
  // (footer on top bar, header on bottom bar), scrolling cleanly out of view
  // when notifications exceed the screen height.
  Component {
    id: scrollableDockComponent

    Item {
      id: dockSlot
      objectName: "scrollableDockFooter"
      width: waterfallFlick.width
      height: waterfallRoot.dockFooterHeight

      // Clicking empty space beside the centered dock pill closes the panel.
      MouseArea {
        anchors.fill: parent
        enabled: !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        onClicked: if (waterfallRoot.controller) waterfallRoot.controller.requestClose("outside")
      }

      NotificationDock {
        id: inlineDock
        z: 2
        anchors.horizontalCenter: parent.horizontalCenter
        y: waterfallRoot.bottomBar ? waterfallRoot.dockBottomPad : waterfallRoot.dockTopGap
        bar: waterfallRoot.bar
        controller: waterfallRoot.controller
        maxWidth: waterfallRoot.expandedWidth
        compactLayout: waterfallRoot.compactLayout
        blurActive: waterfallRoot.blurActive
        bottomBar: waterfallRoot.bottomBar
        dockGap: 0
        revealProgress: waterfallRoot.controller ? waterfallRoot.controller.dockProgress : 0
        onHoveredChanged: waterfallRoot.dockHovered = hovered
        Component.onDestruction: waterfallRoot.dockHovered = false
      }
    }
  }

  // VS Code-style sticky expanded group header pinned to the top edge of the
  // waterfall while earlier members of an expanded group overflow above.
  Item {
    id: stickyHeaderClip
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    height: waterfallRoot.headerBarHeight
    z: 40
    clip: true
    visible: waterfallRoot.stickyGroupId !== ""
      && !!(waterfallRoot.controller && waterfallRoot.controller.panelMounted)

    HoverHandler {
      id: stickyHeaderHover
      enabled: stickyHeaderClip.visible && !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
    }

    NotificationGroupHeader {
      id: stickyGroupHeader
      width: waterfallRoot.expandedWidth
      height: waterfallRoot.headerBarHeight
      x: 0
      y: waterfallRoot.stickyOffsetY
      opacity: waterfallRoot.controller ? waterfallRoot.controller.anchorProgress : 1
      bar: waterfallRoot.bar
      item: waterfallRoot.stickyGroupItem
      groupId: waterfallRoot.stickyGroupId
      groupCount: waterfallRoot.stickyGroupCount
      pinned: true
      blurActive: waterfallRoot.blurActive
      interactive: !!(waterfallRoot.controller && waterfallRoot.controller.panelActive)
      cardRadius: waterfallRoot.cardRadius
      padX: waterfallRoot.cardPadX
      onCollapseClicked: {
        if (waterfallRoot.controller && waterfallRoot.controller.panelActive && waterfallRoot.stickyGroupId !== "")
          waterfallRoot.controller.collapseGroup(waterfallRoot.stickyGroupId)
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
