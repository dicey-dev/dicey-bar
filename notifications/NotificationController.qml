import QtQuick
import Quickshell
import qs.Commons
import "../NotificationIslandModel.js" as IslandModel

// Sole presentation lifecycle owner for Dicey Bar's notification center.
// Drives both passive toasts and the full waterfall panel from one 7-state
// machine and one reversible linear master timeline (`progress` in [0, 1]).
Item {
  id: ctrl

  required property var bar
  required property var inbox

  enum Phase {
    Hidden,
    ToastOpening,
    ToastVisible,
    ToastClosing,
    PanelOpening,
    PanelVisible,
    PanelClosing
  }

  // Single writable lifecycle phase + master linear progress [0..1].
  property int phase: NotificationController.Hidden
  property real progress: 0.0
  property string screenName: ""
  property var toastItems: []
  property var frozenEntries: null
  property var expandedGroups: ({})
  property string lastExpandedGroupId: ""
  property string focusedId: ""
  property bool keyboardActive: false
  property bool clearConfirm: false
  property bool toastClickable: false
  property int arrivalSerial: 0
  property var hoveredWindows: []

  // Optional starting geometry when promoting a stacked toast into the panel
  // (0 means grow directly from the resting clock island).
  property real originWidth: 0
  property real originHeight: 0
  property real originRadius: 0
  property bool reversedFromClose: false

  signal groupCollapsed(string groupId)

  readonly property bool mapped: phase !== NotificationController.Hidden
  readonly property bool toastMode: phase === NotificationController.ToastOpening
    || phase === NotificationController.ToastVisible
    || phase === NotificationController.ToastClosing
  readonly property bool panelActive: phase === NotificationController.PanelOpening
    || phase === NotificationController.PanelVisible
  readonly property bool panelMounted: panelActive || phase === NotificationController.PanelClosing
  readonly property bool closing: phase === NotificationController.ToastClosing
    || phase === NotificationController.PanelClosing
  readonly property bool presentationEnabled: !!(bar && bar.islandEnabled && !bar.barHidden && !bar.vertical)
  readonly property bool bottomBar: !!(bar && bar.position === "bottom")
  readonly property bool dnd: !!(inbox && inbox.doNotDisturb)
  readonly property bool backdropBlurEnabled: !!(bar && bar.notificationBackdropBlur)

  // Continuous master-timeline tracks derived purely from `progress`.
  readonly property real anchorProgress: IslandModel.anchorProgress(progress)
  readonly property real backdropProgress: panelMounted ? IslandModel.backdropProgress(progress) : 0
  readonly property real dockProgress: panelMounted ? IslandModel.dockProgress(progress) : 0
  readonly property real clockContentOpacity: mapped ? IslandModel.clockContentOpacity(progress) : 1
  readonly property real meniscusOpacity: mapped ? IslandModel.meniscusOpacity(progress) : 1

  readonly property var activeRows: toastMode ? toastItems : (inbox ? inbox.rows : [])
  readonly property var leadItem: activeRows.length > 0 ? activeRows[0] : null
  readonly property int stackCount: activeRows.length
  readonly property int moreCount: IslandModel.moreCount(activeRows)

  readonly property var displayEntries: panelMounted
    ? (frozenEntries !== null
        ? frozenEntries
        : IslandModel.displayEntries(inbox ? inbox.rows : [], expandedGroups, bottomBar))
    : []
  readonly property int entryCount: displayEntries.length
  readonly property bool emptyPanel: panelMounted && entryCount === 0

  readonly property int focusedIndex: {
    if (!focusedId || displayEntries.length === 0) return -1
    for (let i = 0; i < displayEntries.length; i++) {
      if (displayEntries[i].id === focusedId) return i
    }
    return -1
  }

  readonly property string mode: {
    if (!mapped) return "closed"
    if (panelMounted) return entryCount === 0 ? "empty" : "open"
    if (stackCount <= 0) return "closed"
    return stackCount === 1 ? "single" : "stack"
  }

  readonly property bool interactive: panelActive || (toastMode && !closing && toastClickable)

  onPresentationEnabledChanged: {
    if (!presentationEnabled) cancelImmediately()
  }

  onDisplayEntriesChanged: {
    if (keyboardActive && panelActive) {
      focusedId = IslandModel.resolveFocusId(displayEntries, focusedId, Math.max(0, focusedIndex), "")
    }
  }

  function _resolveScreen(targetScreen) {
    if (targetScreen && targetScreen.name) return String(targetScreen.name)
    if (bar && typeof bar.focusedScreenName === "function") {
      let focused = bar.focusedScreenName()
      if (focused) return String(focused)
    }
    if (Quickshell.screens && Quickshell.screens.length > 0)
      return String(Quickshell.screens[0].name || "")
    return ""
  }

  function _syncPause() {
    if (inbox && typeof inbox.setPaused === "function") {
      inbox.setPaused(hoveredWindows.length > 0 || panelActive)
    }
  }

  function _animateTo(targetProgress, baseMs) {
    timeline.stop()
    let dur = Style.duration(baseMs)
    if (dur <= 0 || Math.abs(progress - targetProgress) < 0.0001) {
      progress = targetProgress
      onTransitionFinished()
      return
    }
    timeline.from = progress
    timeline.to = targetProgress
    timeline.duration = Math.max(1, Math.round(dur))
    timeline.start()
  }

  NumberAnimation {
    id: timeline
    target: ctrl
    property: "progress"
    easing.type: Easing.Linear
    onFinished: ctrl.onTransitionFinished()
  }

  function onTransitionFinished() {
    if (phase === NotificationController.ToastOpening) {
      phase = NotificationController.ToastVisible
      if (hoveredWindows.length === 0 && leadItem) {
        toastHold.interval = IslandModel.holdMs(leadItem.urgency)
        toastHold.restart()
      }
    } else if (phase === NotificationController.ToastClosing) {
      _finalizeHidden()
    } else if (phase === NotificationController.PanelOpening) {
      phase = NotificationController.PanelVisible
    } else if (phase === NotificationController.PanelClosing) {
      _finalizeHidden()
    }
  }

  function _finalizeHidden() {
    timeline.stop()
    toastHold.stop()
    toastClickArm.stop()
    clearConfirmTimer.stop()
    phase = NotificationController.Hidden
    progress = 0.0
    toastItems = []
    frozenEntries = null
    expandedGroups = ({})
    lastExpandedGroupId = ""
    focusedId = ""
    keyboardActive = false
    clearConfirm = false
    toastClickable = false
    originWidth = 0
    originHeight = 0
    originRadius = 0
    reversedFromClose = false
    hoveredWindows = []
    _syncPause()
    if (bar && typeof bar.releasePopout === "function")
      bar.releasePopout(ctrl)
  }

  function cancelImmediately() {
    if (phase === NotificationController.Hidden && progress === 0) return
    _finalizeHidden()
  }

  // Incoming fresh notifications from daemon or snapshot.
  function receiveNotifications(fresh) {
    if (!presentationEnabled || !Array.isArray(fresh) || fresh.length === 0) return
    // Do not interrupt a deliberate panel close; inbox + unseen indicator stay updated.
    if (phase === NotificationController.PanelClosing) return
    if (panelActive) {
      // Inbox already updated; mark seen only if currently viewing the panel.
      if (inbox) inbox.markSeen(fresh)
      return
    }

    let base = inbox && inbox.rows.length > 0 ? inbox.rows : toastItems
    let nextToast = IslandModel.stacked(base, fresh)
    if (nextToast.length === 0) return

    let alreadyOpen = toastMode && !closing
    if (!alreadyOpen) {
      let scr = _resolveScreen(null)
      if (!scr) return
      screenName = scr
      originWidth = 0
      originHeight = 0
      originRadius = 0
    }
    toastItems = nextToast
    arrivalSerial += 1
    toastClickable = false
    toastClickArm.restart()
    toastHold.stop()

    if (alreadyOpen && phase === NotificationController.ToastVisible) {
      if (hoveredWindows.length === 0) {
        toastHold.interval = IslandModel.holdMs(leadItem.urgency)
        toastHold.restart()
      }
    } else {
      phase = NotificationController.ToastOpening
      _animateTo(1.0, Math.round(250 * (1.0 - progress)))
    }
  }

  function onRowClosed(key) {
    if (!key) return
    if (toastMode && !closing) {
      let kept = IslandModel.removeKey(toastItems, key)
      if (kept.length === 0) {
        requestClose("empty")
      } else {
        toastItems = kept
      }
    }
  }

  function onRowParked(key) {
    if (!key) return
    if (panelMounted || hoveredWindows.length > 0) return
    if (phase === NotificationController.ToastVisible && leadItem && leadItem.key === key && !toastHold.running) {
      requestClose("timeout")
    }
  }

  function onSnapshotReconciled(liveRows) {
    if (toastMode && !closing) {
      let kept = IslandModel.reconcileStack(toastItems, liveRows)
      if (kept.length === 0) requestClose("empty")
      else toastItems = kept
    }
  }

  // Open the unified notification center from clock, shortcut, gesture, or toast.
  function openPanel(source, targetScreen, fromW, fromH, fromR) {
    if (!presentationEnabled) return
    let scr = _resolveScreen(targetScreen)
    if (!scr) return

    toastHold.stop()
    toastClickArm.stop()
    clearConfirm = false
    clearConfirmTimer.stop()

    if (bar && typeof bar.requestPopout === "function")
      bar.requestPopout(ctrl)

    // Reopening mid-close reverses smoothly from the current progress
    // without resetting the user's scroll position.
    if (phase === NotificationController.PanelClosing && screenName === scr) {
      frozenEntries = null
      reversedFromClose = true
      phase = NotificationController.PanelOpening
      if (inbox) inbox.markSeen(inbox.rows)
      _syncPause()
      _animateTo(1.0, Math.round(380 * (1.0 - progress)))
      return
    }

    reversedFromClose = false
    screenName = scr
    toastItems = []
    frozenEntries = null
    if (fromW && fromW > 0) {
      originWidth = fromW
      originHeight = fromH || 0
      originRadius = fromR || 0
      progress = 0.0
    } else {
      originWidth = 0
      originHeight = 0
      originRadius = 0
      if (!panelActive) progress = 0.0
    }

    if (inbox) inbox.markSeen(inbox.rows)
    phase = NotificationController.PanelOpening
    _syncPause()
    let baseMs = originWidth > 0 ? 320 : 390
    _animateTo(1.0, Math.round(baseMs * (1.0 - progress)))
  }

  // Every deliberate expansion of a stacked toast enters the exact same
  // notification center (unified backdrop, dock, and Escape contract).
  function expandToastToPanel(w, h, r) {
    if (!toastMode || closing || stackCount <= 1) return
    openPanel("toast", { name: screenName }, w, h, r)
  }

  function togglePanel(source, targetScreen) {
    if (!presentationEnabled) return
    if (panelActive) {
      requestClose(source || "toggle")
      return
    }
    openPanel(source, targetScreen, 0, 0, 0)
  }

  // Single unified close operation for Esc, outside click, dock Close, toggle,
  // and popout switch. Preserves expanded groups & scroll position until hidden.
  function requestClose(reason) {
    if (phase === NotificationController.Hidden || closing) return
    toastHold.stop()
    toastClickArm.stop()
    clearConfirm = false
    clearConfirmTimer.stop()
    keyboardActive = false
    focusedId = ""

    if (toastMode) {
      phase = NotificationController.ToastClosing
      _syncPause()
      _animateTo(0.0, Math.round(220 * progress))
      return
    }

    // Freeze current entries so expanded cards cascade back in place without
    // collapsing groups first or snapping scroll back to top.
    frozenEntries = displayEntries.slice()
    phase = NotificationController.PanelClosing
    _syncPause()
    _animateTo(0.0, Math.round(320 * progress))
  }

  // Compatibility hooks for Bar.qml's requestPopout() manager.
  function closeForPopoutSwitch() { requestClose("popout") }
  function close() { requestClose("popout") }

  function toggleGroup(groupId) {
    if (!groupId || !panelActive) return
    if (expandedGroups[groupId]) collapseGroup(groupId)
    else expandGroup(groupId)
  }

  function expandGroup(groupId) {
    if (!groupId || !panelActive || expandedGroups[groupId]) return
    let next = {}
    for (let k in expandedGroups) next[k] = expandedGroups[k]
    next[groupId] = true
    lastExpandedGroupId = groupId
    expandedGroups = next
  }

  function collapseGroup(groupId) {
    if (!groupId || !panelActive || !expandedGroups[groupId]) return
    let prevIdx = focusedIndex
    let next = {}
    for (let k in expandedGroups) {
      if (k !== groupId) next[k] = expandedGroups[k]
    }
    if (lastExpandedGroupId === groupId) lastExpandedGroupId = ""
    expandedGroups = next
    if (keyboardActive) {
      focusedId = IslandModel.resolveFocusId(displayEntries, focusedId, prevIdx, groupId)
    }
    groupCollapsed(groupId)
  }

  function activateEntry(entry) {
    if (!entry || closing) return
    if (entry.kind === "group") {
      expandGroup(entry.groupId)
      return
    }
    if (entry.item && entry.item.key) activate(entry.item.key)
  }

  function activate(key) {
    if (!key || closing) return
    if (inbox) inbox.activate(key)
    requestClose("activate")
  }

  function dismissEntry(entry) {
    if (!entry || closing) return
    if (entry.kind === "group" && entry.items && entry.items.length > 0) {
      let keys = entry.items.map(function(m) { return m.key })
      dismissGroup(keys)
      return
    }
    if (entry.item && entry.item.key) dismiss(entry.item.key, panelActive)
  }

  function dismiss(key, keepOpen) {
    if (!key || closing) return
    let prevIdx = focusedIndex
    if (!keepOpen) {
      if (inbox) inbox.dismiss(key)
      requestClose("dismiss")
      return
    }
    if (inbox) inbox.dismiss(key)
    if (keyboardActive && panelActive) {
      focusedId = IslandModel.resolveFocusId(displayEntries, focusedId, prevIdx, "")
    }
  }

  function dismissGroup(keys) {
    if (!Array.isArray(keys) || keys.length === 0 || closing) return
    let prevIdx = focusedIndex
    if (inbox) inbox.dismissKeys(keys)
    if (keyboardActive && panelActive) {
      focusedId = IslandModel.resolveFocusId(displayEntries, focusedId, prevIdx, "")
    }
  }

  // Finalize an already-committed swipe dismissal even if the panel started
  // closing mid-animation (keeps frozenEntries intact while updating inbox).
  function commitDismissedKeys(keys) {
    if (!Array.isArray(keys) || keys.length === 0) return
    let prevIdx = focusedIndex
    if (inbox) {
      if (keys.length === 1) inbox.dismiss(keys[0])
      else inbox.dismissKeys(keys)
    }
    if (keyboardActive && panelActive) {
      focusedId = IslandModel.resolveFocusId(displayEntries, focusedId, prevIdx, "")
    }
  }

  function handleClearAllClick() {
    if (!panelActive) return
    if (!clearConfirm) {
      clearConfirm = true
      clearConfirmTimer.restart()
      return
    }
    clearConfirm = false
    clearConfirmTimer.stop()
    // Freeze the populated waterfall for the reverse cascade BEFORE emptying inbox.
    requestClose("clearAll")
    if (inbox) inbox.clearAll()
  }

  function toggleDnd() {
    if (inbox) inbox.toggleDnd()
  }

  function toggleBackdropBlur() {
    if (bar && typeof bar.toggleNotificationBackdropBlur === "function")
      bar.toggleNotificationBackdropBlur()
  }

  // Keyboard navigation by stable entry identity.
  function moveFocus(delta) {
    if (!panelActive || entryCount <= 0) return
    keyboardActive = true
    let cur = focusedIndex
    let next = cur < 0
      ? (delta > 0 ? 0 : entryCount - 1)
      : Math.max(0, Math.min(entryCount - 1, cur + delta))
    focusedId = displayEntries[next].id
  }

  function focusedEntry() {
    let idx = focusedIndex
    return idx >= 0 && idx < entryCount ? displayEntries[idx] : null
  }

  function activateFocused() {
    let entry = focusedEntry()
    if (entry) activateEntry(entry)
  }

  function dismissFocused() {
    let entry = focusedEntry()
    if (entry) dismissEntry(entry)
  }

  function toggleFocusedGroup() {
    let entry = focusedEntry()
    if (entry && entry.groupCount >= IslandModel.GROUP_THRESHOLD)
      toggleGroup(entry.groupId)
  }

  function collapseFocusedGroup() {
    let entry = focusedEntry()
    if (entry && entry.groupExpanded) collapseGroup(entry.groupId)
  }

  function expandFocusedGroup() {
    let entry = focusedEntry()
    if (entry && entry.kind === "group") expandGroup(entry.groupId)
  }

  function setHovered(win, hovered) {
    let next = hoveredWindows.filter(function(other) { return other !== win })
    if (hovered) next.push(win)
    hoveredWindows = next
    _syncPause()
    if (!hovered && next.length === 0 && phase === NotificationController.ToastVisible && !toastHold.running) {
      toastHold.interval = 1500
      toastHold.restart()
    }
  }

  Timer {
    id: toastHold
    onTriggered: {
      if (ctrl.hoveredWindows.length === 0 && ctrl.phase === NotificationController.ToastVisible)
        ctrl.requestClose("timeout")
    }
  }

  // Accidental-click protection strictly scoped to unsolicited passive toasts.
  Timer {
    id: toastClickArm
    interval: 400
    onTriggered: if (ctrl.toastMode && !ctrl.closing) ctrl.toastClickable = true
  }

  Timer {
    id: clearConfirmTimer
    interval: 3200
    onTriggered: ctrl.clearConfirm = false
  }
}
