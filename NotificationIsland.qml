import Quickshell
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "NotificationIslandModel.js" as IslandModel

// The center island's expanded state: morphs out of the clock island for live
// notifications (showing total waiting count when >1 exist in the inbox), and
// opens into an equi-width, uniform-thickness scrollable waterfall menu backed
// by a keyed ListModel/ListView so removing or unfolding cards glides cleanly
// without recreating surviving delegates or swapping card #0.
PanelWindow {
  id: island

  // Bar.qml root, which owns the shared notification feed and inbox.
  required property var bar
  // The in-bar center island the pill grows from and returns to.
  required property Rectangle anchorItem

  // The bar window's output. Reading this window's own `screen` here loops:
  // mapping the window re-announces it.
  required property string screenName
  property real screenHeight: 0

  readonly property bool barPanelMode: !!(bar && bar.islandPanelMode)
  readonly property bool barDnd: !!(bar && bar.islandDnd)
  readonly property bool barBackdropBlur: !!(bar && bar.notificationBackdropBlur)
  readonly property bool onThisScreen: bar && (bar.islandItem !== null || barPanelMode)
    && screenName !== "" && bar.islandScreen === screenName
  readonly property bool wanted: onThisScreen && bar.islandEnabled && !bar.barHidden && !bar.vertical
    && anchorItem.visible

  // `open` drives the active state; `mapped` keeps the surface up until the
  // reversed waterfall and anchor shrink back onto the clock island complete.
  property bool open: false
  property bool mapped: false
  property var item: null
  property var displayStack: []
  property bool ownsExpanded: false
  property bool panelMode: false
  property bool closingWaterfall: false
  property var expandedGroups: ({})
  property string lastExpandedGroupId: ""
  property int focusedIndex: -1
  property bool keyboardActive: false
  property bool clearConfirm: false

  readonly property bool expanded: open && onThisScreen && !closingWaterfall
    && bar.islandExpanded && (displayStack.length > 1 || (panelMode && displayStack.length >= 1))
  readonly property bool emptyPanel: open && onThisScreen && !closingWaterfall
    && panelMode && displayStack.length === 0
  property bool waterfallVisible: false
  property bool waterfallSettled: false
  property bool anchorMorphOpen: false
  property real anchorStartWidth: collapsedWidth
  property real anchorStartHeight: collapsedHeight
  property real anchorStartRadius: anchorItem ? anchorItem.radius : Style.space(6)
  property bool focusPrimed: false
  property double nowSeconds: Date.now() / 1000
  property var activeSwipeDelegate: null
  property bool swipeGestureLocked: false
  property int delegateCreateCount: 0
  readonly property bool bottomBar: bar.position === "bottom"

  readonly property int stackCount: IslandModel.activeCount(displayStack)
  readonly property int moreCount: IslandModel.moreCount(displayStack)
  readonly property string mode: IslandModel.modeFor(open, stackCount, expanded, panelMode)
  readonly property var displayEntries: waterfallVisible
    ? IslandModel.displayEntries(displayStack, expandedGroups, bottomBar)
    : []
  readonly property int entryCount: displayEntries.length
  // Legacy aliases kept for compatibility with callers and tests.
  readonly property var tailItems: waterfallVisible ? IslandModel.tailForDisplay(displayStack, bottomBar) : []
  readonly property int tailCount: Math.max(0, entryCount - 1)
  readonly property bool tailScrollable: waterfallScrollable
  readonly property bool useUnifiedScroll: expanded && waterfallVisible && !closingWaterfall && entryCount > 0
  property bool openingFromClock: false
  readonly property var anchorEntry: entryCount > 0
    ? displayEntries[bottomBar ? entryCount - 1 : 0]
    : null
  readonly property var leadItem: anchorEntry ? anchorEntry.item : item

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
  // Extra transparent horizontal runway outside the card column so two-finger
  // swipe-to-dismiss cards glide smoothly off the edge without hard clipping.
  readonly property real swipeMargin: Math.min(
    Style.space(72),
    Math.max(0, Math.floor((availableWidth - expandedWidth) / 2)))

  // Target card width while open (kept at expanded scale during close morph so
  // the inner text layout never reflows at the narrow clock width).
  readonly property real layoutWidth: mode === "empty"
    ? emptyWidth
    : (mode === "open" || waterfallVisible
        ? expandedWidth
        : (mode === "stack" ? stackWidth : singleWidth))
  readonly property bool compactLayout: layoutWidth < Style.space(440)
  // Where the clock island sits inside the bar surface.
  readonly property real anchorOffset: Math.max(0, (bar.barSize - collapsedHeight) / 2)

  readonly property real cardPadX: compactLayout ? Style.space(12) : Style.space(16)
  readonly property real cardPadY: compactLayout ? Style.space(10) : Style.space(12)
  readonly property real cardRadius: Style.space(14)
  // Uniform thickness for every notification card (and collapsed group front card).
  readonly property real uniformCardHeight: compactLayout ? Style.space(80) : Style.space(92)
  readonly property real compactRailHeight: Style.space(32)
  readonly property bool showCompactRail: open && stackCount > 1 && !expanded && !waterfallVisible && !panelMode
  readonly property real emptyHeight: Math.max(collapsedHeight, Style.space(52))
  readonly property real leadCardExpandedHeight: emptyPanel
    ? emptyHeight
    : Math.max(collapsedHeight, uniformCardHeight + (showCompactRail ? compactRailHeight : 0))

  // The theme's notification border, as on Omarchy's own toasts; critical
  // notifications use the theme's urgent color instead.
  readonly property real borderWidth: Math.max(1, Style.space(2))
  readonly property var stackBorderSpec: Border.surfaceSpec(
    "notifications", "border", Commons.Color.notifications.border, borderWidth)
  readonly property var collapseBorderSpec: Border.surfaceSpec(
    "notifications", "border", Commons.Color.notifications.border, Math.max(1, Style.space(1)))
  readonly property var borderSpec: borderSpecFor(leadItem)

  function borderSpecFor(entry) {
    return entry && entry.urgency === IslandModel.CRITICAL
      ? Border.flat(Commons.Color.urgent, borderWidth)
      : stackBorderSpec
  }

  // Up to MAX_PEEK earlier notifications peek out behind the pill in compact stack.
  readonly property int maxPeek: IslandModel.MAX_PEEK
  readonly property int behind: open && !expanded && !waterfallVisible && !panelMode
    ? Math.max(0, Math.min(maxPeek, stackCount - 1))
    : 0
  readonly property real peekStep: pointerInside ? Style.space(10) : Style.space(7)
  readonly property real stackInset: compactLayout ? Style.space(10) : Style.space(14)

  // Analytical waterfall geometry, bounded inside the monitor height.
  readonly property real cardGap: Style.space(8)
  readonly property real groupPeekRoom: Style.space(10)
  readonly property real collapseBarHeight: Style.space(34)
  readonly property real topMargin: bottomBar ? 0 : bar.topIslandMargin
  readonly property real effectiveScreenHeight: screenHeight > 0 ? screenHeight : Style.space(900)
  readonly property real maxWaterfallBudget: Math.max(
    Style.space(220),
    effectiveScreenHeight - topMargin - anchorOffset - Style.space(48))
  readonly property real maxWaterfallViewportHeight: Math.max(
    Style.space(120),
    maxWaterfallBudget - cardGap - collapseBarHeight)
  readonly property real waterfallContentHeight: {
    let entries = displayEntries
    if (!entries || entries.length === 0) return 0
    let total = 0
    for (let i = 0; i < entries.length; i++) {
      total += uniformCardHeight + (entries[i].kind === "group" ? groupPeekRoom : 0)
    }
    total += Math.max(0, entries.length - 1) * cardGap
    return total
  }
  readonly property real waterfallViewportHeight: entryCount > 0
    ? Math.min(waterfallContentHeight, maxWaterfallViewportHeight)
    : 0
  readonly property bool waterfallScrollable: waterfallContentHeight > maxWaterfallViewportHeight + 1

  // Persistent keyed ListModel backing ListView so removing one card never
  // recreates surviving delegates. Full JS objects live in `entryMap`.
  ListModel { id: entryModel }
  property var entryMap: ({})

  function entryRevision(e) {
    let it = e.item
    let base = e.kind + "|" + e.groupId + "|" + e.groupCount + "|"
      + (e.groupExpanded ? "1" : "0") + "|" + (e.isGroupLead ? "1" : "0") + "|"
      + (e.groupMemberIndex || 0)
    if (!it) return base
    return base + "|" + it.key + "|" + it.ts + "|" + it.summary + "|" + it.body
      + "|" + it.urgency + "|" + it.app + "|" + it.source
  }

  function syncEntryModel() {
    let list = displayEntries || []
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
      let rev = entryRevision(e)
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
          entryModel.setProperty(i, "revision", rev)
        }
      }
    }
    if (focusedIndex >= list.length) focusedIndex = list.length - 1
  }

  onDisplayEntriesChanged: syncEntryModel()

  readonly property bool pointerInside: leadPointer.containsMouse
    || peekPointer.containsMouse
    || waterfallHover.hovered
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

  onWantedChanged: {
    if (wanted) {
      show()
    } else if (mapped && (waterfallVisible || open) && !closingWaterfall) {
      hide()
    }
  }

  Connections {
    target: island.bar
    ignoreUnknownSignals: true
    function onIslandSerialChanged() {
      if (!island.wanted) return
      let stacking = island.open && island.item !== null
      island.clickable = false
      expandClickArm.stop()
      clickArm.restart()
      island.show()
      if (stacking && !island.expanded) arrivalAnimation.restart()
    }
    function onIslandStackChanged() {
      if (!island.wanted && !island.closingWaterfall) return
      if (island.closingWaterfall) return
      island.displayStack = (island.bar.islandStack || []).slice()
      if (island.bar.islandItem) island.item = island.bar.islandItem
      else if (island.displayStack.length === 0) island.item = null
    }
    function onIslandPanelModeChanged() {
      if (island.barPanelMode && island.wanted) {
        island.panelMode = true
        island.show()
      }
    }
    function onIslandCloseSerialChanged() {
      if (island.mapped && (island.open || island.waterfallVisible) && !island.closingWaterfall) {
        island.beginReverseWaterfallClose()
      }
    }
  }

  function startWaterfallTransition(fromClock) {
    waterfallCollapseTimer.stop()
    reverseCollapseTimer.stop()
    openingFromClock = fromClock
    if (fromClock) {
      anchorStartWidth = collapsedWidth
      anchorStartHeight = collapsedHeight
      anchorStartRadius = anchorItem.radius
    } else {
      anchorStartWidth = Math.max(collapsedWidth, pill.width)
      anchorStartHeight = Math.max(collapsedHeight, Math.min(pill.height, uniformCardHeight))
      anchorStartRadius = pill.radius
    }
    let instant = Style.duration(1) === 0
    anchorMorphOpen = instant
    waterfallSettled = instant
    waterfallVisible = true
    syncEntryModel()
    if (!instant) waterfallSettleTimer.restart()
    focusPrimed = false
    focusPrimeTimer.restart()
    Qt.callLater(function() {
      if (island.wanted && !island.closingWaterfall && island.waterfallVisible) {
        island.anchorMorphOpen = true
        if (island.bottomBar) waterfallFlick.positionViewAtEnd()
        else waterfallFlick.positionViewAtBeginning()
        if (island.expanded) keyScope.forceActiveFocus()
      }
    })
  }

  function show() {
    let wasClosed = !open && !waterfallVisible
    closingWaterfall = false
    reverseCollapseTimer.stop()
    collapseDone.stop()
    waterfallCollapseTimer.stop()
    clearConfirm = false
    clearConfirmTimer.stop()
    panelMode = barPanelMode
    item = bar.islandItem
    displayStack = (bar.islandStack || []).slice()
    nowSeconds = Date.now() / 1000
    mapped = true
    let wantWaterfall = bar.islandExpanded
      && (displayStack.length > 1 || (panelMode && displayStack.length >= 1))
    if (wantWaterfall) {
      ownsExpanded = true
      if (!waterfallVisible) {
        startWaterfallTransition(wasClosed)
      } else {
        syncEntryModel()
      }
    }
    // Let the surface map at the clock island's size before growing.
    Qt.callLater(function() {
      if (island.wanted && !island.closingWaterfall) {
        island.open = true
        if (island.expanded || island.emptyPanel) keyScope.forceActiveFocus()
      }
    })
  }

  function hide() {
    resetSwipeState()
    let hadExpanded = ownsExpanded
    ownsExpanded = false
    panelMode = false
    closingWaterfall = false
    expandedGroups = ({})
    lastExpandedGroupId = ""
    focusedIndex = -1
    keyboardActive = false
    clearConfirm = false
    clearConfirmTimer.stop()
    open = false
    clickable = false
    clickArm.stop()
    expandClickArm.stop()
    hoverLeaveGrace.stop()
    focusPrimeTimer.stop()
    focusPrimed = false
    waterfallSettleTimer.stop()
    waterfallCollapseTimer.stop()
    reverseCollapseTimer.stop()
    waterfallSettled = false
    anchorMorphOpen = false
    waterfallVisible = false
    entryModel.clear()
    entryMap = ({})
    if (hadExpanded) bar.setIslandExpanded(false)
    bar.setIslandHovered(island, false)
    collapseDone.restart()
  }

  // Reversed waterfall closing sequence for the notification panel:
  // 1) Dock fades out -> 2) Tail cards fold back upward furthest-first behind
  // card #0 -> 3) Card #0 morphs smoothly back into the clock island.
  function beginReverseWaterfallClose() {
    if (closingWaterfall) return
    resetSwipeState()
    clearConfirm = false
    clearConfirmTimer.stop()
    focusPrimeTimer.stop()
    focusPrimed = false
    waterfallSettleTimer.stop()
    waterfallCollapseTimer.stop()
    clickable = false
    keyboardActive = false
    focusedIndex = -1

    let hasWaterfall = waterfallVisible && entryCount > 0
    let hasCascade = hasWaterfall && entryCount > 1 && Style.duration(1) > 0
    closingWaterfall = true
    waterfallSettled = false
    if (hasWaterfall) {
      if (bottomBar) waterfallFlick.positionViewAtEnd()
      else waterfallFlick.positionViewAtBeginning()
    }

    if (hasCascade) {
      let cascadeCount = Math.min(entryCount - 1, IslandModel.MAX_STAGGER_CARDS)
      let reverseMs = Math.max(0, cascadeCount - 1) * IslandModel.STAGGER_OUT_MS + 290
      reverseCollapseTimer.interval = Style.duration(reverseMs)
      reverseCollapseTimer.restart()
    } else if (hasWaterfall && Style.duration(1) > 0) {
      anchorStartWidth = collapsedWidth
      anchorStartHeight = collapsedHeight
      anchorStartRadius = anchorItem.radius
      anchorMorphOpen = false
      open = false
      collapseDone.restart()
    } else {
      anchorMorphOpen = false
      waterfallVisible = false
      open = false
      collapseDone.restart()
    }
  }

  function toggleGroup(groupId) {
    if (!groupId) return
    let next = {}
    for (let k in expandedGroups) next[k] = expandedGroups[k]
    let opening = !next[groupId]
    if (opening) {
      next[groupId] = true
      lastExpandedGroupId = groupId
    } else {
      delete next[groupId]
      if (lastExpandedGroupId === groupId) lastExpandedGroupId = ""
    }
    expandedGroups = next
  }

  function hasAnyExpandedGroup() {
    for (let k in expandedGroups) {
      if (expandedGroups[k]) return true
    }
    return false
  }

  function collapseAllGroups() {
    expandedGroups = ({})
    lastExpandedGroupId = ""
  }

  function expandWaterfall() {
    if (!open || !wanted || (stackCount <= 1 && !panelMode)) return
    ownsExpanded = true
    clickable = false
    expandClickArm.restart()
    bar.setIslandExpanded(true)
  }

  function collapseWaterfall() {
    if (panelMode) {
      beginReverseWaterfallClose()
      return
    }
    focusPrimeTimer.stop()
    focusPrimed = false
    clearConfirm = false
    clearConfirmTimer.stop()
    collapseAllGroups()
    if (ownsExpanded) {
      ownsExpanded = false
      bar.setIslandExpanded(false)
    } else if (onThisScreen && bar.islandExpanded) {
      bar.setIslandExpanded(false)
    }
  }

  function handleClearAllClick() {
    if (!clearConfirm) {
      clearConfirm = true
      clearConfirmTimer.restart()
      return
    }
    clearConfirm = false
    clearConfirmTimer.stop()
    if (typeof bar.clearAllNotifications === "function") {
      bar.clearAllNotifications()
    } else {
      beginReverseWaterfallClose()
    }
  }

  function dismissEntry(entry) {
    if (!entry) return
    if (entry.kind === "group" && entry.items && entry.items.length > 0) {
      let keys = entry.items.map(function(m) { return m.key })
      if (typeof bar.dismissGroup === "function") {
        bar.dismissGroup(keys)
      } else {
        for (let i = 0; i < keys.length; i++) bar.dismissIsland(keys[i], true)
      }
      return
    }
    if (entry.item && entry.item.key) {
      bar.dismissIsland(entry.item.key, true)
    }
  }

  function ensureFocusedVisible() {
    if (!waterfallScrollable || focusedIndex < 0 || focusedIndex >= entryModel.count) return
    waterfallFlick.positionViewAtIndex(focusedIndex, ListView.Contain)
  }

  onFocusedIndexChanged: ensureFocusedVisible()

  function activateEntry(entry) {
    if (!entry) return
    if (entry.kind === "group") {
      toggleGroup(entry.groupId)
      return
    }
    if (entry.item && entry.item.key) {
      bar.activateIsland(entry.item.key)
    }
  }

  onExpandedChanged: {
    if (expanded) {
      if (!waterfallVisible) {
        startWaterfallTransition(false)
      } else {
        waterfallCollapseTimer.stop()
        reverseCollapseTimer.stop()
        anchorMorphOpen = true
        focusPrimed = false
        focusPrimeTimer.restart()
        Qt.callLater(function() {
          if (island.open && island.expanded) keyScope.forceActiveFocus()
        })
      }
    } else if (!closingWaterfall) {
      if (!bar.islandExpanded) ownsExpanded = false
      focusPrimeTimer.stop()
      focusPrimed = false
      waterfallSettleTimer.stop()
      waterfallSettled = false
      if (waterfallVisible) {
        if (Style.duration(1) === 0) {
          anchorMorphOpen = false
          waterfallVisible = false
        } else {
          let cascadeCount = Math.min(Math.max(1, entryCount - 1), IslandModel.MAX_STAGGER_CARDS)
          let collapseMs = Math.max(0, cascadeCount - 1) * IslandModel.STAGGER_OUT_MS + 290
          waterfallCollapseTimer.interval = Style.duration(collapseMs)
          waterfallCollapseTimer.restart()
        }
      }
    }
  }

  Timer {
    id: reverseCollapseTimer
    onTriggered: {
      // Phase 2 of reversed waterfall: all tail cards have tucked behind card #0;
      // now morph card #0 itself back into the resting clock pill.
      island.anchorStartWidth = island.collapsedWidth
      island.anchorStartHeight = island.collapsedHeight
      island.anchorStartRadius = island.anchorItem.radius
      island.anchorMorphOpen = false
      island.open = false
      collapseDone.restart()
    }
  }

  Timer {
    id: collapseDone
    interval: Style.duration(260) + 40
    onTriggered: if (!island.open) {
      let wasClosingPanel = island.closingWaterfall
      island.closingWaterfall = false
      island.panelMode = false
      island.ownsExpanded = false
      island.waterfallVisible = false
      island.anchorMorphOpen = false
      island.expandedGroups = ({})
      island.lastExpandedGroupId = ""
      entryModel.clear()
      island.entryMap = ({})
      island.bar.setIslandHovered(island, false)
      island.mapped = false
      island.item = null
      island.displayStack = []
      if (wasClosingPanel && typeof island.bar.finishClosePanel === "function") {
        island.bar.finishClosePanel()
      }
    }
  }

  Timer {
    id: waterfallSettleTimer
    interval: Style.duration(island.openingFromClock ? 360 : 280) + 20
    onTriggered: if (island.expanded && !island.closingWaterfall) {
      island.openingFromClock = false
      island.waterfallSettled = true
    }
  }

  Timer {
    id: waterfallCollapseTimer
    interval: Style.duration(340) + 40
    onTriggered: if (!island.expanded && !island.closingWaterfall) {
      island.anchorMorphOpen = false
      island.waterfallVisible = false
    }
  }

  function resetSwipeState() {
    swipeIdleTimer.stop()
    if (activeSwipeDelegate && !activeSwipeDelegate.swipeDismissing)
      activeSwipeDelegate.cancelSwipe()
    activeSwipeDelegate = null
    swipeGestureLocked = false
  }

  // Stationary phase-aware horizontal swipe-to-dismiss router for waterfallHitArea.
  // Receives zero-delta Qt.ScrollBegin/Qt.ScrollEnd boundaries (which
  // WheelHandler with orientation: Qt.Horizontal would filter out), retains the
  // initial card target as it translates, and locks out continuing kinetic
  // momentum until horizontal events stop or a fresh Qt.ScrollBegin arrives.
  function handleWaterfallWheel(wheel) {
    if (!open || !expanded || closingWaterfall) {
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
      island.swipeGestureLocked = false
      if (island.activeSwipeDelegate && !island.activeSwipeDelegate.swipeDismissing) {
        island.activeSwipeDelegate.cancelSwipe()
        island.activeSwipeDelegate = null
      }
    }
  }

  Timer {
    id: clearConfirmTimer
    interval: 3200
    onTriggered: island.clearConfirm = false
  }

  // Brief Exclusive prime -> OnDemand when expanded or emptyPanel, matching
  // Omarchy's KeyboardPanel so Escape and j/k work immediately without ever
  // grabbing the keyboard when closed, single, or compact-stacked.
  Timer {
    id: focusPrimeTimer
    interval: 75
    onTriggered: if (island.open && (island.expanded || island.emptyPanel)) island.focusPrimed = true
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
    interval: Style.duration(360)
    onTriggered: if (!clickArm.running) island.clickable = island.open
  }

  Component.onDestruction: {
    resetSwipeState()
    hoverLeaveGrace.stop()
    focusPrimeTimer.stop()
    clearConfirmTimer.stop()
    reverseCollapseTimer.stop()
    waterfallSettleTimer.stop()
    waterfallCollapseTimer.stop()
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
  // Keep the island strictly above NotificationBackdrop (WlrLayer.Top) so the
  // backdrop never steals clicks from cards/dock buttons or blurs the island.
  WlrLayershell.layer: WlrLayer.Overlay
  // Never grab keyboard focus when closed, single, or compact stack.
  WlrLayershell.keyboardFocus: island.open && !island.closingWaterfall && (island.expanded || island.emptyPanel)
    ? (island.focusPrimed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive)
    : WlrKeyboardFocus.None

  // Anchored to one edge only, so the compositor centers it horizontally,
  // exactly like the full-width bar centers its clock island.
  anchors.top: !bottomBar
  anchors.bottom: bottomBar
  margins.top: topMargin
  margins.bottom: 0
  // Stable bounded surface dimensions while mapped (transparent + exact `mask`
  // click-through outside visible cards) so live transitions never clip against
  // a stale Wayland layer surface size or trigger mid-animation configure trips.
  implicitWidth: Math.ceil(expandedWidth + swipeMargin * 2)
  implicitHeight: Math.ceil(anchorOffset + maxWaterfallBudget)

  // Click-through everywhere outside the visible card(s) and control dock.
  mask: Region {
    item: island.open && !island.waterfallVisible ? pill : null
    Region { item: island.open && island.behind > 0 ? peekHitBand : null }
    Region { item: island.waterfallVisible && island.entryCount > 0 ? waterfallHitArea : null }
    Region { item: island.open && island.expanded && !island.closingWaterfall && island.entryCount > 0 ? collapseHitArea : null }
  }

  Item {
    id: keyScope
    focus: island.open && !island.closingWaterfall && (island.expanded || island.emptyPanel)

    Keys.onEscapePressed: function(event) {
      if (island.hasAnyExpandedGroup()) {
        island.collapseAllGroups()
      } else if (island.emptyPanel || island.panelMode) {
        island.beginReverseWaterfallClose()
      } else {
        island.collapseWaterfall()
      }
      event.accepted = true
    }

    Keys.onPressed: function(event) {
      if (island.emptyPanel) {
        if (event.key === Qt.Key_M && typeof island.bar.toggleDnd === "function") {
          island.bar.toggleDnd()
          event.accepted = true
        } else if (event.key === Qt.Key_B && typeof island.bar.toggleNotificationBackdropBlur === "function") {
          island.bar.toggleNotificationBackdropBlur()
          event.accepted = true
        }
        return
      }
      if (!island.expanded || island.entryCount <= 0) return
      if (event.key === Qt.Key_J || event.key === Qt.Key_Down) {
        island.keyboardActive = true
        island.focusedIndex = Math.min(island.entryCount - 1, island.focusedIndex + 1)
        event.accepted = true
      } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up) {
        island.keyboardActive = true
        island.focusedIndex = Math.max(0, island.focusedIndex <= 0 ? 0 : island.focusedIndex - 1)
        event.accepted = true
      } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                 && island.focusedIndex >= 0 && island.focusedIndex < island.entryCount) {
        island.activateEntry(island.displayEntries[island.focusedIndex])
        event.accepted = true
      } else if (event.key === Qt.Key_Space
                 && island.focusedIndex >= 0 && island.focusedIndex < island.entryCount) {
        let spEntry = island.displayEntries[island.focusedIndex]
        if (spEntry && spEntry.groupCount >= IslandModel.GROUP_THRESHOLD) {
          island.toggleGroup(spEntry.groupId)
          event.accepted = true
        }
      } else if ((event.key === Qt.Key_D || event.key === Qt.Key_Delete)
                 && island.focusedIndex >= 0 && island.focusedIndex < island.entryCount) {
        island.dismissEntry(island.displayEntries[island.focusedIndex])
        event.accepted = true
      } else if (event.key === Qt.Key_M && typeof island.bar.toggleDnd === "function") {
        island.bar.toggleDnd()
        event.accepted = true
      } else if (event.key === Qt.Key_B && typeof island.bar.toggleNotificationBackdropBlur === "function") {
        island.bar.toggleNotificationBackdropBlur()
        event.accepted = true
      }
    }
  }

  // Cards peeking behind the lead pill in compact stack mode, nearest first.
  Repeater {
    model: island.maxPeek

    BorderSurface {
      id: peekCard
      required property int index
      readonly property int depth: index + 1
      property real reveal: island.open && !island.expanded && !island.waterfallVisible && index < island.behind ? 1 : 0
      Behavior on reveal {
        NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic }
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
        NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic }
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
      Behavior on opacity { NumberAnimation { duration: Style.duration(140) } }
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
      Behavior on opacity { NumberAnimation { duration: Style.duration(140) } }
    }
  }

  // Passive toast / empty panel pill. Hidden whenever the waterfall ListView
  // is active so card #0 has a single rendering with zero handoff glitch.
  Rectangle {
    id: pill
    z: 20
    visible: !island.waterfallVisible
    width: island.open ? island.layoutWidth : island.collapsedWidth
    height: island.open ? island.leadCardExpandedHeight : island.collapsedHeight
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar ? parent.height - island.anchorOffset - height : island.anchorOffset
    radius: island.open ? island.cardRadius : island.anchorItem.radius
    color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 1)
    clip: true

    Behavior on width {
      NumberAnimation {
        duration: island.open ? Style.duration(280) : Style.duration(220)
        easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
      }
    }
    Behavior on height {
      NumberAnimation {
        duration: island.open ? Style.duration(280) : Style.duration(220)
        easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
      }
    }
    Behavior on radius {
      NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic }
    }

    CardTint {
      critical: !!island.leadItem && island.leadItem.urgency === IslandModel.CRITICAL
      hovered: leadPointer.containsMouse
      marked: false
      bottomInset: compactRail.height
      opacity: island.open ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(180) } }
    }

    MouseArea {
      id: leadPointer
      anchors.fill: parent
      enabled: !island.emptyPanel && !island.waterfallVisible
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      cursorShape: island.emptyPanel ? Qt.ArrowCursor : Qt.PointingHandCursor
      onClicked: function(mouse) {
        if (island.emptyPanel || !island.leadItem || !island.clickable) return
        if (mouse.button === Qt.LeftButton) {
          if (island.mode === "stack") island.expandWaterfall()
          else island.bar.activateIsland(island.leadItem.key)
        } else {
          island.bar.dismissIsland(island.leadItem.key, false)
        }
      }
    }

    // Empty notification panel content (when summoned with 0 notifications).
    Item {
      id: emptyContent
      anchors.fill: parent
      visible: island.emptyPanel
      opacity: island.open && pill.width >= island.emptyWidth * 0.85 ? 1 : 0
      Behavior on opacity {
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
      }

      Row {
        anchors.left: parent.left
        anchors.leftMargin: Style.space(16)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)

        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "\u{f009a}"
          color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.56)
          font.family: island.bar.fontFamily
          font.pixelSize: Style.font.subtitle
        }

        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "No notifications"
          color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.78)
          font.family: island.bar.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
        }
      }

      Row {
        anchors.right: parent.right
        anchors.rightMargin: Style.space(14)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)

        Rectangle {
          objectName: "emptyDndBtn"
          anchors.verticalCenter: parent.verticalCenter
          width: emptyDndText.implicitWidth + Style.space(14)
          height: Style.space(24)
          radius: Style.space(6)
          color: island.barDnd
            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.2)
            : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.08)

          Text {
            id: emptyDndText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: island.barDnd ? "\u{f009b} DND On" : "\u{f009b} DND"
            color: island.barDnd ? Commons.Color.accent : island.bar.foreground
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: if (typeof island.bar.toggleDnd === "function") island.bar.toggleDnd()
          }
        }

        Rectangle {
          objectName: "emptyBlurBtn"
          visible: typeof island.bar.toggleNotificationBackdropBlur === "function"
          anchors.verticalCenter: parent.verticalCenter
          width: emptyBlurText.implicitWidth + Style.space(14)
          height: Style.space(24)
          radius: Style.space(6)
          color: island.barBackdropBlur
            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.2)
            : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.08)

          Text {
            id: emptyBlurText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "Blur"
            color: island.barBackdropBlur ? Commons.Color.accent : island.bar.foreground
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: island.barBackdropBlur
          }

          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: if (typeof island.bar.toggleNotificationBackdropBlur === "function") island.bar.toggleNotificationBackdropBlur()
          }
        }

        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: emptyEscText.implicitWidth + Style.space(12)
          height: Style.space(24)
          radius: Style.space(6)
          color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.08)
          border.width: 1
          border.color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.18)

          Text {
            id: emptyEscText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "Esc"
            color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.72)
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
          }

          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: island.beginReverseWaterfallClose()
          }
        }
      }
    }

    Item {
      id: content
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: island.layoutWidth
      opacity: !island.emptyPanel && island.open && pill.width >= island.layoutWidth * 0.86 ? 1 : 0
      visible: opacity > 0
      Behavior on opacity {
        NumberAnimation {
          duration: island.open ? Style.duration(180) : Style.duration(100)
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
            duration: Style.duration(260); easing.type: Easing.OutCubic
          }
          NumberAnimation {
            target: arrival; property: "opacity"; from: 0; to: 1
            duration: Style.duration(260); easing.type: Easing.OutCubic
          }
        }

        NotificationIslandCard {
          id: leadCardBody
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

        Behavior on height {
          NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
        }
        Behavior on opacity {
          NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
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

    BorderSurface {
      anchors.fill: parent
      color: "transparent"
      radius: pill.radius
      borderSpec: island.borderSpec
      opacity: island.open ? 1 : 0
      Behavior on opacity {
        NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic }
      }
    }
  }

  // Single-source-of-truth waterfall container backed by a keyed ListModel +
  // ListView. Card #0 morphs directly in place (zero pill handoff) and
  // dismissing any card glides remaining cards cleanly via `displaced`.
  Item {
    id: waterfallHitArea
    objectName: "waterfallHitArea"
    z: 15
    visible: island.waterfallVisible && island.entryCount > 0
    width: island.expandedWidth
    height: island.waterfallViewportHeight
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar
      ? Math.max(island.collapseBarHeight + island.cardGap, parent.height - island.anchorOffset - height)
      : island.anchorOffset

    HoverHandler {
      id: waterfallHover
      enabled: island.open && island.expanded
    }

    ListView {
      id: waterfallFlick
      objectName: "waterfallFlick"
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: -island.swipeMargin
      anchors.rightMargin: -island.swipeMargin
      spacing: island.cardGap
      model: entryModel
      boundsBehavior: Flickable.StopAtBounds
      interactive: island.waterfallScrollable && island.expanded && !island.closingWaterfall
      clip: true
      cacheBuffer: Style.space(2000)

      displaced: Transition {
        NumberAnimation {
          properties: "y"
          duration: Style.duration(300)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      WheelScroll {
        flickable: waterfallFlick
        stepHeight: Style.space(56)
      }

      delegate: Item {
        id: cardDelegate
        objectName: "waterfallCardDelegate"

        required property int index
        required property string entryId
        required property string kind
        required property string groupId
        required property int groupCount
        required property bool groupExpanded
        required property bool isGroupLead
        required property int groupMemberIndex
        required property string revision

        readonly property var entry: {
          let _rev = revision
          return island.entryMap[entryId] || null
        }
        readonly property int distFromAnchor: island.bottomBar
          ? Math.max(0, entryModel.count - 1 - index)
          : index
        readonly property bool isAnchorCard: distFromAnchor === 0
        readonly property bool isCollapsedGroup: kind === "group"
        readonly property bool isExpandedGroupMember: groupExpanded && groupMemberIndex > 0
        readonly property bool critical: !!(entry && entry.item && entry.item.urgency === IslandModel.CRITICAL)
        readonly property bool kbFocused: island.keyboardActive && island.focusedIndex === index
        property bool cardShown: false

        // Two-finger horizontal swipe-to-dismiss state (left or right).
        property real swipeX: 0
        property bool swipeDragging: false
        property bool swipeDismissing: false
        property int swipeDir: 0
        readonly property real swipeThreshold: Math.min(Style.space(110), island.expandedWidth * 0.22)
        readonly property real swipeFade: swipeDismissing
          ? 0
          : Math.max(0.25, 1 - Math.abs(swipeX) / (island.expandedWidth * 0.65))

        function applySwipeDelta(dx) {
          if (swipeDismissing || !island.expanded || island.closingWaterfall) return false
          swipeSnapTimer.stop()
          swipeDragging = true
          let maxSlide = island.expandedWidth + Style.space(64)
          swipeX = Math.max(-maxSlide, Math.min(maxSlide, swipeX + dx))
          if (Math.abs(swipeX) >= swipeThreshold) {
            commitSwipeDismiss(swipeX >= 0 ? 1 : -1)
            return true
          }
          swipeSnapTimer.restart()
          return false
        }

        function cancelSwipe() {
          swipeSnapTimer.stop()
          if (!swipeDismissing) {
            swipeDragging = false
            swipeX = 0
          }
        }

        function commitSwipeDismiss(dir) {
          if (swipeDismissing) return
          swipeSnapTimer.stop()
          swipeDragging = false
          swipeDir = dir >= 0 ? 1 : -1
          swipeDismissing = true
          swipeX = swipeDir * (island.expandedWidth + Style.space(56))
          if (Style.duration(1) === 0) {
            island.dismissEntry(cardDelegate.entry)
          } else {
            swipeCommitTimer.restart()
          }
        }

        Component.onDestruction: {
          if (island.activeSwipeDelegate === cardDelegate)
            island.activeSwipeDelegate = null
        }

        Behavior on swipeX {
          enabled: !cardDelegate.swipeDragging
          NumberAnimation {
            duration: Style.duration(220)
            easing.type: Easing.Bezier
            easing.bezierCurve: Style.easeOut
          }
        }

        Timer {
          id: swipeSnapTimer
          interval: 260
          onTriggered: cardDelegate.cancelSwipe()
        }

        Timer {
          id: swipeCommitTimer
          interval: Style.duration(220) + 15
          onTriggered: island.dismissEntry(cardDelegate.entry)
        }

        readonly property real slotStep: island.uniformCardHeight + island.cardGap
        readonly property real travel: isAnchorCard
          ? 0
          : (island.waterfallSettled && isExpandedGroupMember && groupId === island.lastExpandedGroupId
              ? Math.min(Style.space(140), Math.max(1, groupMemberIndex) * Style.space(32))
              : Math.min(island.waterfallViewportHeight, distFromAnchor * slotStep))

        z: -distFromAnchor
        width: waterfallFlick.width
        height: island.uniformCardHeight + (isCollapsedGroup ? island.groupPeekRoom : 0)

        function syncReveal() {
          let want = island.expanded && !island.closingWaterfall
          if (isAnchorCard) {
            staggerTimer.stop()
            cardShown = true
            return
          }
          let staggerCount = Math.max(1, entryModel.count - 1)
          let staggerPos = Math.max(0, distFromAnchor - 1)
          let baseDelay = IslandModel.staggerDelay(staggerPos, staggerCount, want)
          let leadIn = want && island.openingFromClock ? 90 : 0
          let delay = Style.duration(baseDelay + leadIn)
          if (delay <= 0 || (want && island.waterfallSettled)) {
            staggerTimer.stop()
            cardShown = want
          } else {
            staggerTimer.interval = delay
            staggerTimer.restart()
          }
        }

        Component.onCompleted: {
          island.delegateCreateCount += 1
          if (isAnchorCard) {
            cardShown = true
            return
          }
          if (island.expanded && !island.closingWaterfall) {
            if (Style.duration(1) === 0) {
              cardShown = true
            } else if (island.waterfallSettled && isExpandedGroupMember
                       && groupId === island.lastExpandedGroupId) {
              staggerTimer.interval = Style.duration(
                Math.min(groupMemberIndex, 5) * IslandModel.GROUP_STAGGER_IN_MS)
              staggerTimer.restart()
            } else if (island.waterfallSettled) {
              cardShown = true
            } else {
              Qt.callLater(syncReveal)
            }
          }
        }

        Connections {
          target: island
          function onExpandedChanged() { cardDelegate.syncReveal() }
          function onClosingWaterfallChanged() { cardDelegate.syncReveal() }
        }

        Timer {
          id: staggerTimer
          repeat: false
          onTriggered: cardDelegate.cardShown = island.expanded && !island.closingWaterfall
        }

        // Unified motion wrapper moves both the card surface and any collapsed
        // group peek layers together through waterfall cascade and swipe-out.
        Item {
          id: cardMotionLayer
          width: island.expandedWidth
          height: parent.height
          x: Math.round((parent.width - width) / 2)
          opacity: (cardDelegate.isAnchorCard ? 1 : (cardDelegate.cardShown ? 1 : 0))
            * cardDelegate.swipeFade
          scale: cardDelegate.isAnchorCard ? 1 : (cardDelegate.cardShown ? 1 : 0.95)
          transform: [
            Translate { x: cardDelegate.swipeX },
            Translate {
              y: cardDelegate.isAnchorCard
                ? 0
                : (cardDelegate.cardShown ? 0 : (island.bottomBar ? 1 : -1) * cardDelegate.travel)
              Behavior on y {
                NumberAnimation {
                  duration: cardDelegate.cardShown ? Style.duration(380) : Style.duration(280)
                  easing.type: Easing.Bezier
                  easing.bezierCurve: Style.easeOut
                }
              }
            }
          ]

          Behavior on opacity {
            NumberAnimation {
              duration: cardDelegate.swipeDismissing
                ? Style.duration(200)
                : (cardDelegate.cardShown ? Style.duration(200) : Style.duration(240))
              easing.type: Easing.OutCubic
            }
          }
          Behavior on scale {
            NumberAnimation {
              duration: cardDelegate.cardShown ? Style.duration(360) : Style.duration(240)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          // Subtle physical stacked peek edges behind collapsed group cards.
          Repeater {
            model: cardDelegate.isCollapsedGroup ? 2 : 0

            BorderSurface {
              required property int index
              readonly property int depth: index + 1
              z: -depth
              visible: cardDelegate.isAnchorCard ? island.anchorMorphOpen : cardDelegate.cardShown
              opacity: visible ? 0.92 : 0
              width: Math.max(1, cardSurface.width - 2 * Style.space(10) * depth)
              height: cardSurface.height
              x: Math.round((parent.width - width) / 2)
              y: cardSurface.y + (island.bottomBar ? -1 : 1) * Style.space(5) * depth
              radius: cardSurface.radius
              color: cardSurface.color
              borderSpec: island.stackBorderSpec

              Behavior on opacity {
                NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic }
              }

              Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b,
                               0.28 * depth)
              }
            }
          }

          Rectangle {
            id: cardSurface
            objectName: "waterfallCardSurface"
            readonly property real targetWidth: cardDelegate.isAnchorCard
              ? (!island.anchorMorphOpen
                  ? island.anchorStartWidth
                  : (!island.expanded && !island.closingWaterfall && !island.panelMode
                      ? island.stackWidth
                      : island.expandedWidth))
              : island.expandedWidth
            readonly property real targetHeight: cardDelegate.isAnchorCard && !island.anchorMorphOpen
              ? island.anchorStartHeight
              : island.uniformCardHeight
            width: targetWidth
            height: targetHeight
            x: Math.round((parent.width - width) / 2)
            y: cardDelegate.isAnchorCard && !island.anchorMorphOpen && island.bottomBar
              ? (parent.height - height)
              : (cardDelegate.isCollapsedGroup && island.bottomBar ? island.groupPeekRoom : 0)
            radius: cardDelegate.isAnchorCard && !island.anchorMorphOpen
              ? island.anchorStartRadius
              : island.cardRadius
            color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 1)
            clip: true

            Behavior on width {
              enabled: cardDelegate.isAnchorCard
              NumberAnimation {
                duration: island.anchorMorphOpen ? Style.duration(340) : Style.duration(260)
                easing.type: Easing.Bezier
                easing.bezierCurve: Style.easeOut
              }
            }
            Behavior on height {
              enabled: cardDelegate.isAnchorCard
              NumberAnimation {
                duration: island.anchorMorphOpen ? Style.duration(340) : Style.duration(260)
                easing.type: Easing.Bezier
                easing.bezierCurve: Style.easeOut
              }
            }
            Behavior on radius {
              enabled: cardDelegate.isAnchorCard
              NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic }
            }

            CardTint {
              critical: cardDelegate.critical
              hovered: cardPointer.containsMouse || cardDelegate.kbFocused
              marked: hovered
              opacity: !cardDelegate.isAnchorCard || island.anchorMorphOpen ? 1 : 0
              Behavior on opacity { NumberAnimation { duration: Style.duration(180) } }
            }

            MouseArea {
              id: cardPointer
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
              cursorShape: Qt.PointingHandCursor
              onClicked: function(mouse) {
                if (!island.clickable || !island.expanded || !cardDelegate.cardShown || cardDelegate.swipeDismissing)
                  return
                if (mouse.button === Qt.LeftButton)
                  island.activateEntry(cardDelegate.entry)
                else
                  island.dismissEntry(cardDelegate.entry)
              }
            }

            // Inner layout box keeps fixed expandedWidth so text never reflows
            // while card #0 morphs out from or back into the clock pill.
            Item {
              anchors.horizontalCenter: parent.horizontalCenter
              anchors.verticalCenter: parent.verticalCenter
              width: island.expandedWidth
              height: island.uniformCardHeight
              opacity: !cardDelegate.isAnchorCard
                ? 1
                : (island.anchorMorphOpen && cardSurface.width >= island.expandedWidth * 0.72 ? 1 : 0)
              Behavior on opacity {
                NumberAnimation {
                  duration: island.anchorMorphOpen ? Style.duration(180) : Style.duration(100)
                  easing.type: Easing.OutCubic
                }
              }

              NotificationIslandCard {
                id: entryCardBody
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: island.cardPadX
                anchors.rightMargin: island.cardPadX
                bar: island.bar
                item: cardDelegate.entry ? cardDelegate.entry.item : null
                nowSeconds: island.nowSeconds
                expandedMode: true
                compact: island.compactLayout
                groupCount: cardDelegate.groupCount
                groupExpanded: cardDelegate.groupExpanded
                isGroupLead: cardDelegate.isGroupLead
                showDismiss: cardPointer.containsMouse || cardDelegate.kbFocused
                onGroupToggleClicked: {
                  if (island.clickable && cardDelegate.entry)
                    island.toggleGroup(cardDelegate.groupId)
                }
                onDismissClicked: {
                  if (island.clickable && cardDelegate.entry)
                    island.dismissEntry(cardDelegate.entry)
                }
              }
            }

            BorderSurface {
              anchors.fill: parent
              color: "transparent"
              radius: cardSurface.radius
              borderSpec: cardDelegate.kbFocused
                ? Border.flat(Commons.Color.accent, island.borderWidth)
                : island.borderSpecFor(cardDelegate.entry ? cardDelegate.entry.item : null)
              opacity: !cardDelegate.isAnchorCard || island.anchorMorphOpen ? 1 : 0
              Behavior on opacity {
                NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic }
              }
            }
          }
        }
      }
    }

    // Stationary MouseArea (acceptedButtons: Qt.NoButton, hoverEnabled: false)
    // receives all wheel events including purely horizontal swipes and
    // zero-delta Qt.ScrollBegin/Qt.ScrollEnd boundaries while letting clicks,
    // hover, and vertical scroll pass straight through to cards and ListView.
    MouseArea {
      id: waterfallSwipeArea
      objectName: "waterfallSwipeArea"
      anchors.fill: parent
      z: 50
      enabled: island.open && island.expanded && !island.closingWaterfall
      acceptedButtons: Qt.NoButton
      hoverEnabled: false
      onWheel: function(wheel) { island.handleWaterfallWheel(wheel) }
    }

    // Keep the scroll thumb fixed to the viewport, outside the moving content.
    Rectangle {
      visible: island.waterfallScrollable && island.expanded && !island.closingWaterfall
      width: Style.space(3)
      radius: width / 2
      anchors.right: parent.right
      anchors.rightMargin: Style.space(3)
      y: (waterfallFlick.height - height) * waterfallFlick.contentY
        / Math.max(1, waterfallFlick.contentHeight - waterfallFlick.height)
      height: Math.max(Style.space(24), waterfallFlick.height * waterfallFlick.height / Math.max(1, waterfallFlick.contentHeight))
      color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
    }
  }

  // Separate themed control dock at the far end of the waterfall.
  Item {
    id: collapseHitArea
    z: 16
    visible: island.waterfallVisible && island.entryCount > 0
    width: collapseBar.width
    height: island.collapseBarHeight + island.cardGap
    x: Math.round((parent.width - width) / 2)
    y: island.bottomBar
      ? Math.max(0, waterfallHitArea.y - height)
      : waterfallHitArea.y + waterfallHitArea.height

    HoverHandler {
      id: collapseHover
      enabled: island.open && island.expanded
    }

    BorderSurface {
      id: collapseBar
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: island.bottomBar ? parent.top : undefined
      anchors.bottom: island.bottomBar ? undefined : parent.bottom
      width: Math.min(island.expandedWidth, collapseRow.implicitWidth + Style.space(24))
      height: island.collapseBarHeight
      radius: height / 2
      color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 0.98)
      borderSpec: island.collapseBorderSpec
      opacity: island.expanded && !island.closingWaterfall && (island.waterfallSettled || Style.reduceMotion) ? 1 : 0
      scale: island.expanded && !island.closingWaterfall ? 1 : 0.96
      transform: Translate {
        y: island.expanded && !island.closingWaterfall ? 0 : (island.bottomBar ? 1 : -1) * Style.space(12)
        Behavior on y {
          NumberAnimation {
            duration: island.expanded ? Style.duration(320) : Style.duration(160)
            easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut
          }
        }
      }

      Behavior on opacity {
        NumberAnimation {
          duration: island.expanded ? Style.duration(280) : Style.duration(160)
          easing.type: Easing.OutCubic
        }
      }
      Behavior on scale {
        NumberAnimation {
          duration: island.expanded ? Style.duration(280) : Style.duration(160)
          easing.type: Easing.OutCubic
        }
      }

      Row {
        id: collapseRow
        anchors.centerIn: parent
        spacing: Style.space(8)

        // DND toggle pill
        Rectangle {
          objectName: "dockDndBtn"
          visible: typeof island.bar.toggleDnd === "function"
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(24)
          height: Style.space(22)
          radius: height / 2
          color: island.barDnd
            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
            : (dndHover.containsMouse
                ? Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.12)
                : "transparent")

          Text {
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "\u{f009b}"
            color: island.barDnd
              ? Commons.Color.accent
              : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.72)
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          MouseArea {
            id: dndHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (island.expanded && !island.closingWaterfall && typeof island.bar.toggleDnd === "function") island.bar.toggleDnd()
          }
        }

        // One-click backdrop blur toggle persisted to shell.json
        Rectangle {
          objectName: "dockBlurBtn"
          visible: typeof island.bar.toggleNotificationBackdropBlur === "function"
          anchors.verticalCenter: parent.verticalCenter
          width: blurDockText.implicitWidth + Style.space(12)
          height: Style.space(22)
          radius: height / 2
          color: island.barBackdropBlur
            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
            : (blurDockHover.containsMouse
                ? Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.12)
                : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.06))

          Text {
            id: blurDockText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "Blur"
            color: island.barBackdropBlur
              ? Commons.Color.accent
              : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.78)
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: island.barBackdropBlur
          }

          MouseArea {
            id: blurDockHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (island.expanded && !island.closingWaterfall && typeof island.bar.toggleNotificationBackdropBlur === "function") island.bar.toggleNotificationBackdropBlur()
          }
        }

        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: island.stackCount + (island.stackCount === 1 ? " notification" : " notifications")
          color: Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.86)
          font.family: island.bar.fontFamily
          font.pixelSize: Style.font.caption
        }

        // Two-step Clear all button
        Rectangle {
          visible: typeof island.bar.clearAllNotifications === "function"
          anchors.verticalCenter: parent.verticalCenter
          width: clearAllText.implicitWidth + Style.space(12)
          height: Style.space(22)
          radius: height / 2
          color: island.clearConfirm
            ? Commons.Color.urgent
            : (clearAllHover.containsMouse
                ? Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.12)
                : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.06))

          Text {
            id: clearAllText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: island.clearConfirm ? ("Clear " + island.stackCount + "?") : "Clear all"
            color: island.clearConfirm
              ? island.bar.background
              : Qt.rgba(island.bar.foreground.r, island.bar.foreground.g, island.bar.foreground.b, 0.86)
            font.family: island.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: island.clearConfirm
          }

          MouseArea {
            id: clearAllHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (island.expanded && !island.closingWaterfall) island.handleClearAllClick()
          }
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

        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: collapseCtaRow.implicitWidth + Style.space(12)
          height: Style.space(22)
          radius: height / 2
          color: collapsePointer.containsMouse
            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
            : "transparent"

          Row {
            id: collapseCtaRow
            anchors.centerIn: parent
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

          MouseArea {
            id: collapsePointer
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            cursorShape: Qt.PointingHandCursor
            onClicked: if (island.expanded && !island.closingWaterfall) island.collapseWaterfall()
          }
        }
      }
    }
  }
}
