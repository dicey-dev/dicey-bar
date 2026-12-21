// Temporary headless NotificationServer cloned/adapted from Omarchy's
// `omarchy.notifications` service. Loaded ONLY when the user has disabled
// `omarchy.notifications` so Dicey Bar's notification island replaces host
// toasts without starting a second D-Bus daemon.
//
// Keeps the exact ~/.local/state/omarchy/notifications/ format and the
// `notifications` ShellIpc target so DND, keybindings, and external history
// readers (such as dicey-home) continue working untouched.
//
// Adapted from Omarchy (MIT, Copyright (c) David Heinemeier Hansson) and
// Omapager (MIT, Copyright (c) 2026 Neil Jagdish Patel).

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Services.Notifications
import qs.Commons

import "Store.js" as Store
import "Security.js" as Security
import "Markup.js" as Markup
import "Delivery.js" as Delivery

Item {
  id: daemon

  property bool paused: false

  signal arrived(var row)
  signal silentArrived(var row)
  signal parked(string key)
  signal closed(string key)
  signal toggleWaterfallRequested(string source)

  // ------------------------------------------------------------- displays
  readonly property var displayNames: Quickshell.screens.map(function(screen) { return screen.name })
  readonly property string focusedDisplayName: {
    var name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
    return displayNames.indexOf(name) >= 0 ? name : (displayNames[0] || "")
  }

  // ------------------------------------------------------------- quiet
  property bool doNotDisturb: false

  function setDoNotDisturb(value) {
    var on = !!value
    if (on === doNotDisturb) return
    doNotDisturb = on
    saveQuiet()
  }

  function saveQuiet() { saveSoon("quiet") }

  // ---------------------------------------------------- fullscreen windows
  property int hyprRevision: 0

  function fullscreenOn(name) {
    var revision = hyprRevision
    if (!name) return false
    var screen = null
    for (var s = 0; s < Quickshell.screens.length; s++)
      if (String(Quickshell.screens[s].name) === name) screen = Quickshell.screens[s]
    var monitor = screen ? Hyprland.monitorFor(screen) : null
    var workspace = monitor ? monitor.activeWorkspace : null
    if (!workspace || !workspace.hasFullscreen) return false
    var windows = workspace.toplevels ? workspace.toplevels.values : []
    for (var i = 0; i < windows.length; i++) {
      var ipc = windows[i].lastIpcObject || {}
      if ((Number(ipc.fullscreen) & 2) !== 0) return true
    }
    return false
  }

  // Urgent window focus after clicking a notification: Hyprland marks a
  // background sender's raised window urgent instead of focusing it.
  property var raiseTargets: []
  property double raiseUntil: 0

  function watchUrgentWindow(row) {
    if (!row) return
    var targets = []
    var win = windowForPid(row.senderPid)
    if (win) targets.push(win.address)
    var bySource = windowsForSource(row.source)
    for (var i = 0; i < bySource.length; i++)
      if (targets.indexOf(bySource[i].address) < 0) targets.push(bySource[i].address)
    if (!targets.length) return
    raiseTargets = targets
    raiseUntil = Date.now() + 3000
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event.name === "urgent" && daemon.raiseUntil > Date.now()) {
        var addr = "0x" + String(event.data || "").trim().replace(/^0x/i, "")
        if (daemon.raiseTargets.indexOf(addr) >= 0) {
          daemon.raiseUntil = 0
          daemon.focusWindow({ address: addr })
        }
        return
      }
      switch (event.name) {
      case "fullscreen": case "openwindow": case "closewindow": case "movewindowv2":
      case "activewindowv2": case "workspacev2": case "focusedmonv2": case "changefloatingmode":
        hyprRefresh.restart()
      }
    }
  }

  Timer {
    id: hyprRefresh
    interval: 100
    onTriggered: { Hyprland.refreshToplevels(); hyprSettle.restart() }
  }
  Timer {
    id: hyprSettle
    interval: 250
    onTriggered: daemon.hyprRevision++
  }

  // ------------------------------------------------------------- lifetime
  readonly property int lowDuration: 5000
  readonly property int normalDuration: 8000
  readonly property int maxDuration: 30000

  function durationFor(urgency, requested, sticky) {
    if (urgency === NotificationUrgency.Critical || sticky === true) return 0
    var base = urgency === NotificationUrgency.Low ? lowDuration : normalDuration
    return Math.min(maxDuration, Math.max(base, requested > 0 ? requested : 0))
  }

  // ------------------------------------------------------------- state
  property var refs: ({})
  property int refsRevision: 0
  property int keySeed: 0
  property var remainingMs: ({})
  property bool hasActiveTimers: false

  ListModel { id: toasts }

  function syncActiveTimers() {
    for (var key in remainingMs) {
      if (remainingMs[key] > 0) {
        hasActiveTimers = true
        return
      }
    }
    hasActiveTimers = false
  }

  readonly property int maxLiveNotifications: 100
  property var liveKeys: Object.create(null)

  function liveCount() { return Object.keys(liveKeys).length }

  function reserveLive(key) {
    if (!key) return false
    if (liveKeys[key]) return true
    if (liveCount() >= maxLiveNotifications) return false
    liveKeys[key] = { originalId: 0, row: null, scheduled: false }
    return true
  }

  function releaseLive(key) {
    if (!liveKeys[key]) return
    delete liveKeys[key]
    delete remainingMs[key]
    syncActiveTimers()
  }

  // Single expiry clock replacing Toast.qml's per-card timer. Runs only while
  // at least one non-parked toast has a finite countdown and is not paused.
  Timer {
    id: expiryTick
    interval: 500
    repeat: true
    running: daemon.hasActiveTimers && !daemon.paused
    onTriggered: daemon.tickExpirations(interval)
  }

  function tickExpirations(elapsed) {
    var expiredKeys = []
    var parkedKeys = []
    for (var i = 0; i < toasts.count; i++) {
      var row = toasts.get(i)
      var key = String(row.key)
      var left = remainingMs[key]
      if (left === undefined || left <= 0) continue
      left -= elapsed
      remainingMs[key] = left
      if (left <= 0) {
        if (Delivery.isEphemeral(row)) expiredKeys.push(key)
        else {
          remainingMs[key] = 0
          parkedKeys.push(key)
        }
      }
    }
    syncActiveTimers()
    for (var j = 0; j < expiredKeys.length; j++)
      closeToast(expiredKeys[j], "expired")
    for (var p = 0; p < parkedKeys.length; p++)
      parked(parkedKeys[p])
  }

  function nextKey() {
    var key
    do {
      keySeed += 1
      key = "n" + Date.now().toString(36) + keySeed.toString(36)
    } while (liveKeys[key])
    return key
  }

  function rowIndexFor(key) {
    for (var i = 0; i < toasts.count; i++)
      if (toasts.get(i).key === key) return i
    return -1
  }

  function keyForOriginal(id) {
    if (!id) return ""
    for (var key in liveKeys)
      if (liveKeys[key].originalId === id && refs[key]) return key
    return ""
  }

  function keyForDuplicate(row) {
    for (var key in liveKeys) {
      var at = rowIndexFor(key)
      var shown = liveKeys[key].row || (at >= 0 ? toasts.get(at) : null)
      if (shown && Store.isDuplicate(row, shown)) return key
    }
    return ""
  }

  // ------------------------------------------------------------- arrival
  function handleNotification(notification) {
    var originalKey = keyForOriginal(notification.id)
    var probe = Store.snapshot(notification, originalKey || "probe", NotificationUrgency)
    var key = originalKey || keyForDuplicate(probe) || nextKey()

    if (!reserveLive(key)) {
      notification.tracked = false
      return
    }
    liveKeys[key].originalId = notification.id || 0
    notification.tracked = true

    var row = Store.snapshot(notification, key, NotificationUrgency)
    row.duration = durationFor(notification.urgency, row.expireTimeout, row.sticky)

    var previous = refs[key]
    refs[key] = notification
    refsRevision += 1
    if (previous !== notification) watchNotification(notification, key)
    if (previous && previous !== notification) {
      try { previous.tracked = false } catch (e) {}
    }

    var muted = Delivery.quietReason(row, doNotDisturb, fullscreenOn(focusedDisplayName))
    if (muted) {
      if (Delivery.isEphemeral(row)) {
        release(key)
        if (rowIndexFor(key) < 0) {
          releaseLive(key)
          storeDrop(key)
        } else {
          liveKeys[key].row = null
        }
        return
      }
      // Keep non-ephemeral silenced notifications parked in the inbox without
      // showing a toast popup, so DND updates the resting count cleanly.
      row.duration = 0
      storePut(row)
      admitRow(row, false)
      return
    }

    storePut(row)
    admitRow(row, true)
  }

  function watchNotification(notification, key) {
    var reservation = liveKeys[key]
    notification.closed.connect(function() {
      if (daemon.refs[key] !== notification) return
      delete daemon.refs[key]
      daemon.refsRevision += 1
      if (daemon.rowIndexFor(key) < 0) daemon.finishClose(key, "closed")
    })
    var queued = false
    var refresh = function() {
      if (!queued) return
      queued = false
      if (reservation.refresh === refresh) reservation.refresh = null
      if (daemon.liveKeys[key] !== reservation || daemon.refs[key] !== notification) return
      daemon.handleNotification(notification)
    }
    var schedule = function() {
      if (queued || daemon.liveKeys[key] !== reservation || daemon.refs[key] !== notification) return
      queued = true
      reservation.refresh = refresh
      Qt.callLater(refresh)
    }
    var signals = [notification.summaryChanged, notification.bodyChanged,
                   notification.appNameChanged, notification.appIconChanged,
                   notification.imageChanged, notification.urgencyChanged,
                   notification.expireTimeoutChanged, notification.hintsChanged,
                   notification.actionsChanged]
    for (var i = 0; i < signals.length; i++) signals[i].connect(schedule)
  }

  function admitRow(row, announce) {
    var key = String(row.key || "")
    if (!reserveLive(key)) return
    var pending = liveKeys[key]
    pending.row = row
    pending.originalId = row.originalId || 0
    pending.announce = pending.announce || !!announce
    if (pending.scheduled) return
    pending.scheduled = true
    Qt.callLater(function() {
      if (daemon.liveKeys[key] !== pending) return
      if (pending.refresh) pending.refresh()
      pending.scheduled = false
      if (daemon.liveKeys[key] !== pending || !pending.row) return
      var ready = pending.row
      var shouldAnnounce = pending.announce
      pending.row = null
      pending.announce = false
      var at = daemon.rowIndexFor(key)
      if (at >= 0) Store.applyTo(toasts, at, ready)
      else toasts.insert(0, ready)
      daemon.remainingMs[key] = shouldAnnounce ? Number(ready.duration || 0) : 0
      daemon.syncActiveTimers()
      if (shouldAnnounce) daemon.arrived(ready)
      else daemon.silentArrived(ready)
    })
  }

  function release(key, reason) {
    var ref = refs[key]
    if (!ref) return
    delete refs[key]
    refsRevision += 1
    try {
      if (reason === "expired") ref.expire()
      else if (reason) ref.dismiss()
      else ref.tracked = false
    } catch (e) {}
  }

  // ------------------------------------------------------------- departure
  function closeToast(key, reason) { finishClose(key, reason || "dismissed") }

  function finishClose(key, reason) {
    var at = rowIndexFor(key)
    if (!liveKeys[key]) return
    releaseLive(key)
    release(key, reason)
    if (at >= 0) toasts.remove(at)
    if (key.indexOf("placeholder") !== 0) storeClose(key, reason)
    closed(key)
  }

  function clearAll(reason) {
    var keys = Object.keys(liveKeys)
    for (var i = 0; i < keys.length; i++) finishClose(keys[i], reason || "dismissed")
    return keys.length
  }

  function dismissKeys(keys) {
    if (!Array.isArray(keys)) return 0
    var removed = 0
    for (var i = 0; i < keys.length; i++) {
      var k = String(keys[i] || "")
      if (k && liveKeys[k]) {
        finishClose(k, "dismissed")
        removed++
      }
    }
    return removed
  }

  function liveRows() {
    var out = []
    for (var i = 0; i < toasts.count; i++) {
      var r = toasts.get(i)
      out.push({
        key: String(r.key || ""),
        app: String(r.app || ""),
        source: String(r.source || ""),
        groupKey: String(r.groupKey || ""),
        appIcon: String(r.appIcon || ""),
        summary: String(r.summary || ""),
        body: String(r.body || ""),
        code: String(r.code || ""),
        sticky: r.sticky === true,
        transient: r.transient === true,
        urgency: Number(r.urgency || 1),
        ts: Number(r.ts || 0)
      })
    }
    return out
  }

  function newestLive() {
    return toasts.count > 0 ? String(toasts.get(0).key) : ""
  }

  function dismissNewest() {
    var key = newestLive()
    if (!key) return false
    closeToast(key, "dismissed")
    return true
  }

  function dismissBySummary(summary) {
    var needle = String(summary || "")
    if (!needle) return false
    var keys = []
    for (var i = 0; i < toasts.count; i++)
      if (String(toasts.get(i).summary || "").indexOf(needle) !== -1)
        keys.push(String(toasts.get(i).key))
    for (var k = 0; k < keys.length; k++) closeToast(keys[k], "dismissed")
    return keys.length > 0
  }

  // ------------------------------------------------------------- actions
  function actionsOf(key) {
    var out = []
    var ref = refs[key]
    if (!ref || !ref.actions) return out
    for (var i = 0; i < Math.min(ref.actions.length, Security.MAX_ACTIONS); i++) {
      var a = ref.actions[i]
      var identifier = String(a.identifier || "")
      if (identifier.length > Security.MAX_ACTION_ID || !identifier) continue
      if (identifier === "default") continue
      var label = Security.bounded(String(a.text || identifier), Security.MAX_ACTION_LABEL)
      if (/^settings$/i.test(label) || /^settings$/i.test(identifier)) continue
      out.push({ id: identifier, text: label })
    }
    return out
  }

  function deedsFor(key) {
    var at = rowIndexFor(key)
    return at < 0 ? [] : Delivery.deeds(toasts.get(at), actionsOf(key))
  }

  function runDeed(key, index) {
    var deed = deedsFor(key)[index]
    if (!deed) return false
    if (deed.kind === "code") copyCode(deed.value, key)
    else if (deed.kind === "exec") runExecAction(key, Number(deed.value))
    else invokeAction(key, String(deed.value))
    return true
  }

  function invokeAction(key, identifier) {
    if (typeof identifier !== "string" || identifier.length > Security.MAX_ACTION_ID) return
    var at = rowIndexFor(key)
    var row = at >= 0 ? toasts.get(at) : null
    if (invokeSenderAction(key, identifier)) watchUrgentWindow(row)
    closeToast(key, "activated")
  }

  function runExecAction(key, index) {
    var at = rowIndexFor(key)
    var actions = Security.parseExecActions(at >= 0 ? toasts.get(at).execActions : "")
    if (!actions || index < 0 || index >= actions.length) return
    Util.execArgv(actions[index].argv)
    closeToast(key, "activated")
  }

  function invokeSenderAction(key, identifier) {
    var ref = refs[key]
    if (!ref || !ref.actions) return false
    for (var i = 0; i < Math.min(ref.actions.length, Security.MAX_ACTIONS); i++) {
      if (String(ref.actions[i].identifier) === identifier) {
        try { ref.actions[i].invoke(); return true } catch (e) { return false }
      }
    }
    return false
  }

  // ------------------------------------------------------- source routing
  function wordIn(text, word) {
    var at = text.indexOf(word)
    while (at >= 0) {
      var before = at === 0 ? "" : text.charAt(at - 1)
      var after = text.charAt(at + word.length)
      if (!/[a-z0-9]/.test(before) && !/[a-z0-9]/.test(after)) return true
      at = text.indexOf(word, at + 1)
    }
    return false
  }

  function openWindows() {
    var list = Hyprland.toplevels ? Hyprland.toplevels.values : []
    var out = []
    for (var i = 0; i < list.length; i++) {
      var ipc = list[i].lastIpcObject
      var wmClass = String((ipc && ipc["class"]) || "")
      if (wmClass) out.push({
        wmClass: wmClass,
        title: String((ipc && ipc.title) || ""),
        address: String((ipc && ipc.address) || ""),
        pid: Number((ipc && ipc.pid) || 0),
        focusOrder: Number(ipc && ipc.focusHistoryID !== undefined ? ipc.focusHistoryID : 9999)
      })
    }
    return out
  }

  readonly property var browserClasses: /^(chrome|chromium|firefox|zen|brave|edge|vivaldi|helium)/
  readonly property var browserSuffix:
    /\s*[-–—|]\s*(google chrome|chromium|mozilla firefox|firefox|zen browser|brave origin|brave|microsoft edge|vivaldi|helium)\s*$/
  readonly property var genericLabels: ({ www: 1, app: 1, web: 1, my: 1, m: 1,
                                          mail: 1, com: 1, org: 1, net: 1,
                                          io: 1, co: 1, dev: 1, ai: 1, so: 1,
                                          site: 1, uk: 1 })

  function brandsOf(host) {
    var labels = String(host || "").toLowerCase().split(".")
    var out = []
    for (var i = 0; i < labels.length; i++) {
      if (labels[i].length >= 4 && !genericLabels[labels[i]]) { out.push(labels[i]); break }
    }
    var registered = labels.length >= 2 ? labels[labels.length - 2] : ""
    if (registered.length >= 4 && !genericLabels[registered] && out.indexOf(registered) < 0)
      out.push(registered)
    return out
  }

  function windowForPid(pid) {
    var want = Number(pid || 0)
    if (!want) return null
    var windows = openWindows()
    for (var i = 0; i < windows.length; i++)
      if (windows[i].pid === want) return windows[i]
    return null
  }

  function mostRecent(candidates) {
    if (!candidates.length) return null
    var best = candidates[0]
    for (var i = 1; i < candidates.length; i++)
      if (candidates[i].focusOrder < best.focusOrder) best = candidates[i]
    return best
  }

  function windowForSource(source) { return mostRecent(windowsForSource(source)) }

  function windowsForSource(source) {
    var name = String(source || "").toLowerCase()
    if (!name) return []
    var windows = openWindows()
    var i
    var found = []
    if (name.indexOf(".") > 0) {
      for (i = 0; i < windows.length; i++)
        if (windows[i].wmClass.toLowerCase().indexOf(name) >= 0) found.push(windows[i])
      if (found.length) return found
      var brands = brandsOf(name)
      for (var b = 0; b < brands.length; b++) {
        found = []
        for (i = 0; i < windows.length; i++) {
          if (!browserClasses.test(windows[i].wmClass.toLowerCase())) continue
          var title = windows[i].title.toLowerCase().replace(browserSuffix, "")
          if (wordIn(title, brands[b])) found.push(windows[i])
        }
        if (found.length) return found
      }
      return []
    }
    var slug = name.replace(/[^a-z0-9]+/g, "")
    if (slug.length < 4) return []
    var words = name.split(/[^a-z0-9]+/).filter(function(w) { return w })
    var tail = words.length > 1 ? "." + words.join(".") : ""
    found = []
    for (i = 0; i < windows.length; i++) {
      var lower = windows[i].wmClass.toLowerCase()
      if (lower === slug) { found.push(windows[i]); continue }
      var dotted = "." + lower.replace(/[^a-z0-9]+/g, ".")
      if (tail && dotted.slice(-tail.length) === tail) { found.push(windows[i]); continue }
      if (lower.indexOf("chrome-") !== 0) continue
      var labels = lower.substring(7).split("__")[0].split(".")
      for (var l = 0; l < labels.length; l++)
        if (labels[l] === slug) { found.push(windows[i]); break }
    }
    return found
  }

  function focusWindow(win) {
    if (!win) return
    if (!/^0x[0-9a-f]+$/i.test(String(win.address || ""))) return
    Hyprland.dispatch('hl.dsp.focus({window = hl.get_window("address:' + win.address + '")})')
  }

  function clickable(key) {
    var at = rowIndexFor(key)
    if (at < 0) return false
    var row = toasts.get(at)
    if (Security.parseExecArgv(row.execArgv)) return true
    var ref = refs[key]
    var actions = (ref && ref.actions) || []
    for (var i = 0; i < Math.min(actions.length, Security.MAX_ACTIONS); i++)
      if (String(actions[i].identifier) === "default") return true
    return !!(windowForPid(row.senderPid) || Markup.hostname(row.source) || String(row.link || ""))
  }

  function activate(key) {
    raiseUntil = 0
    var at = rowIndexFor(key)
    var row = at >= 0 ? toasts.get(at) : null
    var argv = Security.parseExecArgv(row ? row.execArgv : "")
    if (argv) {
      Util.execArgv(argv)
      closeToast(key, "activated")
      return
    }
    var handled = invokeSenderAction(key, "default")
    if (handled) {
      watchUrgentWindow(row)
    } else if (row) {
      var win = windowForPid(row.senderPid) || windowForSource(row.source)
      if (win) focusWindow(win)
      else if (Markup.hostname(row.source))
        Security.openExternalUrl("https://" + Markup.hostname(row.source) + "/")
      else if (String(row.link || "")) Security.openExternalUrl(String(row.link))
      else if (String(row.app || "")) Util.execArgv(["omarchy-hyprland-focus-app", String(row.app)])
    }
    closeToast(key, "activated")
  }

  function actOnNewest() {
    var key = newestLive()
    if (!key) return false
    if (clickable(key)) activate(key)
    else if (deedsFor(key).length > 0) runDeed(key, 0)
    else closeToast(key, "dismissed")
    return true
  }

  // -------------------------------------------------------------- codes
  Process { id: clipProc; running: false }

  function runClip(args) {
    clipProc.running = false
    clipProc.command = args
    clipProc.running = true
  }

  property string secretHeld: ""

  function copySecret(text) {
    var value = String(text || "")
    if (!value || value.length > 64) return
    runClip(["wl-copy", "--sensitive", "--", value])
    secretHeld = value
    secretLife.restart()
  }

  Timer {
    id: secretLife
    interval: 60000
    onTriggered: clipReader.running = true
  }

  Process {
    id: clipReader
    running: false
    command: ["wl-paste", "--no-newline"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (String(text) === daemon.secretHeld && daemon.secretHeld)
          daemon.runClip(["wl-copy", "--clear"])
        daemon.secretHeld = ""
      }
    }
  }

  function copyCode(value, key) {
    var at = rowIndexFor(String(key || ""))
    var codes = at >= 0 ? String(toasts.get(at).codes) : ""
    if (at < 0 || codes.split(" ").indexOf(String(value)) < 0) return
    copySecret(value)
    closeToast(String(key), "activated")
  }

  // ------------------------------------------------------------- store
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/notifications"
  property bool storeReady: false
  property bool liveLoaded: false
  property bool historyLoaded: false
  property bool quietLoaded: false
  property var liveEntries: []
  property var historyEntries: []
  property var unsaved: ({})

  function storePut(row) {
    if (row.transient) {
      storeDrop(row.key)
      return
    }
    liveEntries = Store.putLive(liveEntries, Store.persistable(row))
    saveSoon("live")
  }

  function storeClose(key, reason) {
    var entry = Store.liveEntry(liveEntries, key)
    if (!entry) return
    storeDrop(key)
    storeRecord(entry, reason)
  }

  function storeDrop(key) {
    if (!Store.liveEntry(liveEntries, key)) return
    liveEntries = Store.dropLive(liveEntries, key)
    saveSoon("live")
  }

  function storeRecord(row, reason) {
    var now = Date.now() / 1000
    historyEntries = Store.addHistory(historyEntries, Store.closedEntry(row, reason, now), now)
    saveSoon("history")
  }

  function currentHistory() {
    var kept = Store.retain(historyEntries, Date.now() / 1000)
    if (kept.length !== historyEntries.length) {
      historyEntries = kept
      saveSoon("history")
    }
    return kept
  }

  function saveSoon(file) {
    unsaved[file] = true
    if (!saveTimer.running) saveTimer.start()
  }

  Timer {
    id: saveTimer
    interval: 250
    onTriggered: daemon.flushStore()
  }

  function flushStore() {
    if (unsaved.live && liveLoaded) {
      delete unsaved.live
      liveFile.setText(Store.serialise(liveEntries))
    }
    if (unsaved.history && historyLoaded) {
      delete unsaved.history
      historyFile.setText(Store.serialise(historyEntries))
    }
    if (unsaved.quiet && quietLoaded) {
      delete unsaved.quiet
      quietFile.setText(Store.serialiseQuiet({ dnd: doNotDisturb }))
    }
  }

  function loadLive(text) {
    if (liveLoaded) return
    var stored = Store.parseLive(text)
    liveLoaded = true
    restoreRows(stored, false)
    liveEntries = Store.mergeLive(stored.filter(function(entry) { return !!daemon.liveKeys[entry.key] }), liveEntries)
    if (unsaved.live || Store.serialise(liveEntries) !== String(text)) saveSoon("live")
  }

  function loadHistory(text) {
    if (historyLoaded) return
    historyEntries = Store.retain(historyEntries.concat(Store.parseHistory(text)), Date.now() / 1000)
    historyLoaded = true
    if (unsaved.history || Store.serialise(historyEntries) !== String(text)) saveSoon("history")
  }

  function loadQuiet(text) {
    if (quietLoaded) return
    var read = Store.parseQuiet(text)
    if (read) doNotDisturb = read.dnd
    quietLoaded = true
    if (unsaved.quiet) saveSoon("quiet")
  }

  FileView {
    id: liveFile
    path: daemon.storeReady ? daemon.stateDir + "/live.json" : ""
    atomicWrites: true
    printErrors: false
    onLoaded: daemon.loadLive(text())
    onLoadFailed: daemon.loadLive("")
  }

  FileView {
    id: historyFile
    path: daemon.storeReady ? daemon.stateDir + "/history.json" : ""
    atomicWrites: true
    printErrors: false
    onLoaded: daemon.loadHistory(text())
    onLoadFailed: daemon.loadHistory("")
  }

  FileView {
    id: quietFile
    path: daemon.storeReady ? daemon.stateDir + "/quiet.json" : ""
    atomicWrites: true
    printErrors: false
    onLoaded: daemon.loadQuiet(text())
    onLoadFailed: daemon.loadQuiet("")
  }

  Process {
    id: storePrepare
    command: ["bash", "-c",
      "umask 077\n" +
      "dir=$1\n" +
      "mkdir -p -- \"$dir\" && chmod 700 -- \"$dir\" || exit 1\n" +
      "for name in live.json history.json quiet.json; do\n" +
      "  file=$dir/$name\n" +
      "  if [[ -L $file ]]; then rm -f -- \"$file\"; fi\n" +
      "  if [[ -f $file ]]; then chmod 600 -- \"$file\"; elif [[ ! -e $file ]]; then : >\"$file\"; fi\n" +
      "done\n",
      "dicey-notifications-state", daemon.stateDir]
    onExited: function(code) { daemon.storeReady = code === 0 }
  }

  Component.onCompleted: storePrepare.running = true
  Component.onDestruction: flushStore()

  function restoreRows(rows, replay) {
    for (var i = replay ? rows.length - 1 : 0;
         replay ? i >= 0 : i < rows.length; i += replay ? -1 : 1) {
      var row = Store.restored(rows[i])
      if (!row) continue
      if (liveKeys[row.key]) {
        if (!replay) continue
        row.key = nextKey()
        row.groupKey = Markup.regroup(row)
      }
      if (!reserveLive(row.key)) break
      admitRow(row, replay)
    }
  }

  // ------------------------------------------------------------- server
  NotificationServer {
    id: server
    keepOnReload: false
    imageSupported: true
    actionsSupported: true
    bodyMarkupSupported: true
    bodyHyperlinksSupported: true
    persistenceSupported: true

    onNotification: function(notification) { daemon.handleNotification(notification) }
  }

  // ------------------------------------------------------------- history replay
  readonly property int replayCount: 6

  function replayHistory() {
    var rows = currentHistory().slice(0, replayCount)
    if (rows.length === 0) showPlaceholder("No recent notifications")
    else restoreRows(rows, true)
  }

  function showPlaceholder(summary) {
    var key = "placeholder" + nextKey()
    if (!reserveLive(key)) return
    var row = Store.normalise({
      key: key, app: "omarchy-action", summary: summary, glyph: "\u{f009a}",
      urgency: NotificationUrgency.Low, ts: Date.now() / 1000
    })
    row.duration = lowDuration
    row.restored = true
    admitRow(row, true)
  }

  // ------------------------------------------------------------- IPC
  ShellIpc {
    id: ipcHandler
    target: "notifications"

    function ping(): string { return "ok" }
    function isDnd(): string { return daemon.doNotDisturb ? "on" : "off" }

    function toggleDnd(): string {
      daemon.setDoNotDisturb(!daemon.doNotDisturb)
      return isDnd()
    }

    function setDnd(value: string): string {
      var v = String(value || "").toLowerCase()
      daemon.setDoNotDisturb(v === "true" || v === "1" || v === "on" || v === "yes")
      return isDnd()
    }

    function act(): string { return daemon.actOnNewest() ? "ok" : "none" }
    function dismissOne(): string { return daemon.dismissNewest() ? "ok" : "none" }
    function dismissAll(): string { daemon.clearAll("dismissed"); return "ok" }
    function keyboard(): string { daemon.toggleWaterfallRequested("keyboard"); return "ok" }
    function toggle(): string { daemon.toggleWaterfallRequested("ipc"); return "ok" }

    function invokeLast(): string {
      var key = daemon.newestLive()
      if (!key) return "none"
      daemon.activate(key)
      return "ok"
    }

    function invokeAction(n: int): string {
      var key = daemon.newestLive()
      if (!key) return "none"
      return daemon.runDeed(key, n - 1) ? "ok" : "none"
    }

    function showHistory(): string { daemon.replayHistory(); return "ok" }

    function dismiss(summary: string): string {
      return daemon.dismissBySummary(summary) ? "ok" : "none"
    }

    function count(): string { return String(toasts.count) }

    function probe(): string {
      return JSON.stringify({
        owner: "dicey.bar",
        headless: true,
        toasts: toasts.count,
        doNotDisturb: daemon.doNotDisturb,
        displays: daemon.displayNames,
        focusedDisplay: daemon.focusedDisplayName
      })
    }
  }
}
