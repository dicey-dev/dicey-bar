import Quickshell
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "NotificationIslandModel.js" as IslandModel

// The center island's expanded state: morphs out of the clock island for live
// notifications (showing total waiting count when >1 exist in the inbox), and
// opens into an equi-width, unpinned scrollable waterfall menu with groupable
// cards that unfold into individual cards and close with a reversed waterfall
// cascade back into the clock.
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

  // `open` drives the clock morph; `mapped` keeps the surface up until the
  // reversed waterfall and pill shrink back onto the clock island complete.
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
  property bool focusPrimed: false
  property bool pendingBottomScroll: false
  property double nowSeconds: Date.now() / 1000
  readonly property bool bottomBar: bar.position === "bottom"

  readonly property int stackCount: IslandModel.activeCount(displayStack)
  readonly property int moreCount: IslandModel.moreCount(displayStack)
  readonly property string mode: IslandModel.modeFor(open, stackCount, expanded, panelMode)
  readonly property var displayEntries: waterfallVisible
    ? IslandModel.displayEntries(displayStack, expandedGroups, bottomBar)
    : []
  readonly property int entryCount: displayEntries.length
  // Legacy aliases kept for compatibility with existing callers/tests.
  readonly property var tailItems: waterfallVisible ? IslandModel.tailForDisplay(displayStack, bottomBar) : []
  readonly property int tailCount: Math.max(0, entryCount - 1)
  readonly property bool tailScrollable: waterfallScrollable
  property bool openingFromClock: false
  readonly property var anchorEntry: entryCount > 0
    ? displayEntries[bottomBar ? entryCount - 1 : 0]
    : null
  readonly property var leadItem: anchorEntry ? anchorEntry.item : item
  // Once settled, the unified Flickable renders every card including index 0
  // so scrolling naturally moves card #0 out of view (unpinned).
  readonly property bool useUnifiedScroll: expanded && waterfallSettled && !closingWaterfall && entryCount > 0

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
  readonly property real cardPadY: compactLayout ? Style.space(11) : Style.space(14)
  readonly property real cardRadius: Style.space(14)
  readonly property real compactRailHeight: Style.space(32)
  readonly property bool showCompactRail: open && stackCount > 1 && !expanded && !waterfallVisible && !panelMode
  readonly property real emptyHeight: Math.max(collapsedHeight, Style.space(52))
  readonly property real leadCardExpandedHeight: emptyPanel
    ? emptyHeight
    : Math.max(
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
  readonly property real maxPeekRoom: maxPeek * Style.space(10) + Style.space(4)
  readonly property real stackInset: compactLayout ? Style.space(10) : Style.space(14)

  // Cascading waterfall geometry, bounded inside the monitor height with unified scroll.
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
  readonly property real waterfallViewportHeight: entryCount > 0
    ? Math.min(Math.max(leadCardExpandedHeight, waterfallColumn.implicitHeight), maxWaterfallViewportHeight)
    : 0
  readonly property bool waterfallScrollable: waterfallColumn.implicitHeight > maxWaterfallViewportHeight + 1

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
      var stacking = island.open && island.item !== null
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

  function show() {
    let wasClosed = !open
    closingWaterfall = false
    reverseCollapseTimer.stop()
    collapseDone.stop()
    waterfallCollapseTimer.stop()
    clearConfirm = false
    clearConfirmTimer.stop()
    panelMode = barPanelMode
    openingFromClock = wasClosed && bar.islandExpanded
    item = bar.islandItem
    displayStack = (bar.islandStack || []).slice()
    nowSeconds = Date.now() / 1000
    mapped = true
    if (bar.islandExpanded && (displayStack.length > 1 || (panelMode && displayStack.length >= 1))) {
      ownsExpanded = true
      waterfallVisible = true
      waterfallSettled = Style.duration(1) === 0
      if (!waterfallSettled) waterfallSettleTimer.restart()
      pendingBottomScroll = bottomBar
      focusPrimed = false
      focusPrimeTimer.restart()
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
    var hadExpanded = ownsExpanded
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
    waterfallVisible = false
    pendingBottomScroll = false
    if (hadExpanded) bar.setIslandExpanded(false)
    bar.setIslandHovered(island, false)
    collapseDone.restart()
  }

  // Reversed waterfall closing sequence for the notification panel:
  // 1) Dock fades out -> 2) Cards fold back upward furthest-first into the
  // anchor card -> 3) Anchor pill morphs cleanly back into the clock island.
  function beginReverseWaterfallClose() {
    if (closingWaterfall) return
    clearConfirm = false
    clearConfirmTimer.stop()
    focusPrimeTimer.stop()
    focusPrimed = false
    waterfallSettleTimer.stop()
    waterfallCollapseTimer.stop()
    clickable = false
    keyboardActive = false
    focusedIndex = -1

    let hasCascade = waterfallVisible && entryCount > 1 && Style.duration(1) > 0
    closingWaterfall = true
    waterfallSettled = false
    // Reset scroll to the anchor edge so every card pours straight back into
    // the anchor card before the pill morphs into the clock island.
    if (waterfallVisible) {
      waterfallFlick.contentY = bottomBar
        ? Math.max(0, waterfallFlick.contentHeight - waterfallFlick.height)
        : 0
    }

    if (hasCascade) {
      let cascadeCount = Math.min(entryCount - 1, IslandModel.MAX_STAGGER_CARDS)
      let reverseMs = Math.max(0, cascadeCount - 1) * IslandModel.STAGGER_OUT_MS + 150
      reverseCollapseTimer.interval = Style.duration(reverseMs)
      reverseCollapseTimer.restart()
    } else {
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
    if (!waterfallScrollable || focusedIndex < 0 || focusedIndex >= waterfallRepeater.count) return
    let delegate = waterfallRepeater.itemAt(focusedIndex)
    if (!delegate) return
    let top = delegate.y
    let bottom = top + delegate.height
    let maxScroll = Math.max(0, waterfallFlick.contentHeight - waterfallFlick.height)
    if (top < waterfallFlick.contentY) {
      waterfallFlick.contentY = Math.max(0, top)
    } else if (bottom > waterfallFlick.contentY + waterfallFlick.height) {
      waterfallFlick.contentY = Math.min(maxScroll, bottom - waterfallFlick.height)
    }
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
      waterfallCollapseTimer.stop()
      reverseCollapseTimer.stop()
      waterfallVisible = true
      waterfallSettled = Style.duration(1) === 0
      if (!waterfallSettled) waterfallSettleTimer.restart()
      pendingBottomScroll = bottomBar
      focusPrimed = false
      focusPrimeTimer.restart()
      Qt.callLater(function() {
        if (island.open && island.expanded) {
          keyScope.forceActiveFocus()
          if (!island.bottomBar) waterfallFlick.contentY = 0
          else if (waterfallFlick.contentHeight > 0) {
            waterfallFlick.contentY = Math.max(0, waterfallFlick.contentHeight - waterfallFlick.height)
            island.pendingBottomScroll = false
          }
        }
      })
    } else if (!closingWaterfall) {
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
    id: reverseCollapseTimer
    onTriggered: {
      island.waterfallVisible = false
      island.open = false
      collapseDone.restart()
    }
  }

  Timer {
    id: collapseDone
    interval: Style.duration(160) + 40
    onTriggered: if (!island.open) {
      var wasClosingPanel = island.closingWaterfall
      island.closingWaterfall = false
      island.panelMode = false
      island.ownsExpanded = false
      island.expandedGroups = ({})
      island.lastExpandedGroupId = ""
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
    interval: Style.duration(island.openingFromClock ? 420 : 340) + 30
    onTriggered: if (island.expanded && !island.closingWaterfall) {
      island.openingFromClock = false
      island.waterfallSettled = true
    }
  }

  Timer {
    id: waterfallCollapseTimer
    interval: Style.duration(280) + 40
    onTriggered: if (!island.expanded && !island.closingWaterfall) island.waterfallVisible = false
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
    interval: Style.duration(340)
    onTriggered: if (!clickArm.running) island.clickable = island.open
  }

  Component.onDestruction: {
    hoverLeaveGrace.stop()
    focusPrimeTimer.stop()
    clearConfirmTimer.stop()
    reverseCollapseTimer.stop()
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
  // Keep a stable surface height bounded to the monitor budget while mapped
  // (transparent + exact `mask` click-through everywhere outside visible cards)
  // so live transitions — single->stack rail, toast->waterfall, and expanding
  // a group into individual cards — never clip against a stale Wayland layer
  // surface height or trigger mid-animation configure roundtrips.
  implicitWidth: Math.ceil(expandedWidth)
  implicitHeight: Math.ceil(anchorOffset + maxWaterfallBudget)

  // Click-through everywhere outside the visible card(s) and collapse capsule.
  mask: Region {
    item: island.open && !island.useUnifiedScroll ? pill : null
    Region { item: island.open && island.behind > 0 ? peekHitBand : null }
    Region { item: island.open && island.waterfallVisible && island.entryCount > 0 ? waterfallHitArea : null }
    Region { item: island.open && island.expanded && island.entryCount > 0 ? collapseHitArea : null }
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

  // Morphing clock pill: drives the smooth morph from/to the center clock
  // island for single/stack toasts, empty state, and waterfall open/close
  // transitions. Hands off seamlessly to the unified Flickable once settled so
  // card #0 is never pinned during scrolling.
  Rectangle {
    id: pill
    z: 20
    visible: !island.useUnifiedScroll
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
      critical: !!island.leadItem && island.leadItem.urgency === IslandModel.CRITICAL
      hovered: leadPointer.containsMouse
      marked: island.expanded && hovered
      bottomInset: compactRail.height
      opacity: island.open ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
    }

    MouseArea {
      id: leadPointer
      anchors.fill: parent
      enabled: !island.emptyPanel
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      cursorShape: island.emptyPanel ? Qt.ArrowCursor : Qt.PointingHandCursor
      onClicked: function(mouse) {
        if (island.emptyPanel || !island.leadItem || !island.clickable) return
        if (mouse.button === Qt.LeftButton) {
          if (island.mode === "stack") island.expandWaterfall()
          else if (island.expanded && island.anchorEntry && island.anchorEntry.kind === "group")
            island.toggleGroup(island.anchorEntry.groupId)
          else island.bar.activateIsland(island.leadItem.key)
        } else {
          if (island.expanded && island.anchorEntry && island.anchorEntry.kind === "group")
            island.dismissEntry(island.anchorEntry)
          else island.bar.dismissIsland(island.leadItem.key, island.expanded)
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
        NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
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
          item: island.leadItem
          nowSeconds: island.nowSeconds
          expandedMode: island.expanded || island.waterfallVisible
          compact: island.compactLayout
          groupCount: island.anchorEntry ? island.anchorEntry.groupCount : 1
          groupExpanded: island.anchorEntry ? island.anchorEntry.groupExpanded : false
          isGroupLead: island.anchorEntry ? island.anchorEntry.isGroupLead : false
          onGroupToggleClicked: {
            if (island.expanded && island.anchorEntry && island.anchorEntry.groupCount >= IslandModel.GROUP_THRESHOLD)
              island.toggleGroup(island.anchorEntry.groupId)
          }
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

  // Unified equi-width scrollable waterfall container. Every card (including
  // index 0, collapsed group stacks, and unfolded group cards) lives here so
  // card #0 scrolls naturally with the stream instead of staying pinned.
  Item {
    id: waterfallHitArea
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

    Flickable {
      id: waterfallFlick
      objectName: "waterfallFlick"
      anchors.fill: parent
      contentWidth: width
      contentHeight: waterfallColumn.implicitHeight
      boundsBehavior: Flickable.StopAtBounds
      interactive: island.waterfallScrollable && island.useUnifiedScroll
      clip: true

      onContentHeightChanged: {
        if (island.pendingBottomScroll && contentHeight > 0) {
          contentY = Math.max(0, contentHeight - height)
          island.pendingBottomScroll = false
        }
      }

      WheelScroll {
        flickable: waterfallFlick
        stepHeight: Style.space(56)
      }

      Column {
        id: waterfallColumn
        objectName: "waterfallColumn"
        width: waterfallFlick.width
        spacing: island.cardGap

        Repeater {
          id: waterfallRepeater
          model: island.displayEntries

          Item {
            id: cardDelegate
            required property var modelData
            required property int index

            readonly property int distFromAnchor: island.bottomBar
              ? Math.max(0, island.entryCount - 1 - index)
              : index
            readonly property bool isAnchorCard: distFromAnchor === 0
            readonly property bool isCollapsedGroup: !!(modelData && modelData.kind === "group")
            readonly property bool isExpandedGroupMember: !!(modelData && modelData.groupExpanded && modelData.groupMemberIndex > 0)
            readonly property bool critical: !!(modelData && modelData.item && modelData.item.urgency === IslandModel.CRITICAL)
            readonly property bool kbFocused: island.keyboardActive && island.focusedIndex === index
            property bool cardShown: false

            // Distance back to the anchor card so cards emerge directly from
            // behind card #0 on open and pour directly back into it on close.
            readonly property real travel: Math.max(0, Math.min(waterfallFlick.height, island.bottomBar
              ? Math.max(0, waterfallColumn.implicitHeight - (y + cardHeight))
              : Math.max(0, y)))
            readonly property real cardHeight: Math.max(
              Style.space(62),
              Math.ceil(entryCardBody.implicitHeight + island.cardPadY * 2))

            z: -distFromAnchor
            // 100% equi-width across every card, collapsed group, and unfolded item.
            width: waterfallColumn.width
            height: cardHeight + (isCollapsedGroup ? island.groupPeekRoom : 0)

            function syncReveal() {
              let want = island.expanded && !island.closingWaterfall
              if (isAnchorCard) {
                staggerTimer.stop()
                cardShown = want
                return
              }
              let staggerCount = Math.max(1, island.entryCount - 1)
              let staggerPos = Math.max(0, distFromAnchor - 1)
              let baseDelay = IslandModel.staggerDelay(staggerPos, staggerCount, want)
              // When summoning directly from the resting clock, give the clock
              // pill an 80ms head-start to widen before cards pour out beneath it.
              let leadIn = want && island.openingFromClock ? 80 : 0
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
              if (isAnchorCard) {
                cardShown = island.expanded && !island.closingWaterfall
                return
              }
              if (island.expanded && !island.closingWaterfall) {
                if (Style.duration(1) === 0) {
                  cardShown = true
                } else if (island.waterfallSettled && isExpandedGroupMember
                           && modelData.groupId === island.lastExpandedGroupId) {
                  // Newly unfolded individual cards cascade out cleanly.
                  staggerTimer.interval = Style.duration(
                    Math.min(modelData.groupMemberIndex, 5) * IslandModel.GROUP_STAGGER_IN_MS)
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

            // Subtle physical stacked peek edges behind collapsed group cards.
            Repeater {
              model: cardDelegate.isCollapsedGroup ? 2 : 0

              BorderSurface {
                required property int index
                readonly property int depth: index + 1
                z: -depth
                visible: cardDelegate.cardShown && (!cardDelegate.isAnchorCard || island.useUnifiedScroll)
                opacity: cardDelegate.cardShown ? 0.92 : 0
                width: Math.max(1, cardSurface.width - 2 * Style.space(10) * depth)
                height: cardSurface.height
                x: Math.round((parent.width - width) / 2)
                y: cardSurface.y + (island.bottomBar ? -1 : 1) * Style.space(5) * depth
                radius: island.cardRadius
                color: cardSurface.color
                borderSpec: island.stackBorderSpec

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
              width: parent.width
              height: cardDelegate.cardHeight
              y: cardDelegate.isCollapsedGroup && island.bottomBar ? island.groupPeekRoom : 0
              radius: island.cardRadius
              color: Qt.rgba(island.bar.background.r, island.bar.background.g, island.bar.background.b, 1)
              clip: true
              // Anchor card swaps invisibly with `pill` when settled so scrolling
              // moves index 0 with zero jump and morphing uses `pill`.
              visible: !cardDelegate.isAnchorCard || island.useUnifiedScroll
              opacity: cardDelegate.isAnchorCard
                ? (island.useUnifiedScroll ? 1 : 0)
                : (cardDelegate.cardShown ? 1 : 0)
              scale: cardDelegate.isAnchorCard ? 1 : (cardDelegate.cardShown ? 1 : 0.96)
              transform: Translate {
                y: cardDelegate.isAnchorCard
                  ? 0
                  : (cardDelegate.cardShown ? 0 : (island.bottomBar ? 1 : -1) * cardDelegate.travel)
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
                hovered: cardPointer.containsMouse || cardDelegate.kbFocused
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
                    island.activateEntry(cardDelegate.modelData)
                  else
                    island.dismissEntry(cardDelegate.modelData)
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
                item: cardDelegate.modelData ? cardDelegate.modelData.item : null
                nowSeconds: island.nowSeconds
                expandedMode: true
                compact: island.compactLayout
                groupCount: cardDelegate.modelData ? cardDelegate.modelData.groupCount : 1
                groupExpanded: cardDelegate.modelData ? cardDelegate.modelData.groupExpanded : false
                isGroupLead: cardDelegate.modelData ? cardDelegate.modelData.isGroupLead : false
                showDismiss: cardPointer.containsMouse || cardDelegate.kbFocused
                onGroupToggleClicked: {
                  if (island.clickable && cardDelegate.modelData)
                    island.toggleGroup(cardDelegate.modelData.groupId)
                }
                onDismissClicked: {
                  if (island.clickable && cardDelegate.modelData)
                    island.dismissEntry(cardDelegate.modelData)
                }
              }

              BorderSurface {
                anchors.fill: parent
                color: "transparent"
                radius: cardSurface.radius
                borderSpec: cardDelegate.kbFocused
                  ? Border.flat(Commons.Color.accent, island.borderWidth)
                  : island.borderSpecFor(cardDelegate.modelData ? cardDelegate.modelData.item : null)
              }
            }
          }
        }
      }
    }

    // Keep the scroll thumb fixed to the viewport, outside the moving content.
    Rectangle {
      visible: island.waterfallScrollable && island.useUnifiedScroll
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
        y: island.expanded && !island.closingWaterfall ? 0 : (island.bottomBar ? 1 : -1) * Style.space(10)
        Behavior on y {
          NumberAnimation {
            duration: island.expanded ? Style.duration(220) : Style.duration(110)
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
