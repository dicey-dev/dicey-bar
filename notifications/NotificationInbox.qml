import QtQuick
import Quickshell.Io
import qs.Commons
import "../NotificationIslandModel.js" as IslandModel

// Authoritative notification data store and feed router. Owns either Dicey Bar's
// headless NotificationService (when omarchy.notifications is disabled) or the
// read-only live.json host snapshot, exposing one normalized inbox + seen state.
Item {
  id: inboxRoot

  required property var bar

  property var rows: []
  property var seenKeys: ({})
  property var snapshotSeen: null
  property string activateKey: ""
  property int hostCount: -1

  readonly property int count: IslandModel.activeCount(rows)
  readonly property int unseenCount: IslandModel.unseenCount(rows, seenKeys)
  readonly property bool hasCriticalUnseen: IslandModel.hasCriticalUnseen(rows, seenKeys)
  readonly property bool serverActive: service.serverActive
  readonly property var activeService: service.serverActive
    ? service
    : (bar && bar.shell ? bar.shell.firstPartyServiceFor("omarchy.notifications") : null)
  readonly property bool doNotDisturb: !!(activeService && activeService.doNotDisturb)

  signal freshArrived(var items)
  signal silentArrived(var entry)
  signal parked(string key)
  signal rowClosed(string key)
  signal snapshotReconciled(var liveRows)
  signal toggleRequested(string source)
  signal feedReset()

  NotificationService {
    id: service
    bar: inboxRoot.bar
    onArrived: function(entry) { inboxRoot.onLocalArrived(entry) }
    onSilentArrived: function(entry) { inboxRoot.onLocalSilentArrived(entry) }
    onParked: function(key) { inboxRoot.parked(key) }
    onClosed: function(key) { inboxRoot.onLocalClosed(key) }
    onToggleWaterfallRequested: function(source) { inboxRoot.toggleRequested(source) }
    onServerActiveChanged: {
      inboxRoot.reset()
      inboxRoot.feedReset()
    }
  }

  function reset() {
    snapshotSeen = null
    activateKey = ""
    hostCount = -1
    rows = []
    seenKeys = ({})
  }

  function markSeen(list) {
    let next = {}
    for (let k in seenKeys) next[k] = seenKeys[k]
    let target = list || rows || []
    for (let i = 0; i < target.length; i++) {
      if (target[i] && target[i].key) next[target[i].key] = true
    }
    seenKeys = next
  }

  function markUnseen(key) {
    if (!key || !seenKeys[key]) return
    let next = {}
    for (let k in seenKeys) {
      if (k !== key) next[k] = seenKeys[k]
    }
    seenKeys = next
  }

  function setPaused(paused) {
    service.setPaused(!!paused)
  }

  function onLocalArrived(entry) {
    if (!bar || !bar.islandEnabled) return
    let parsed = IslandModel.row(entry)
    if (!parsed) return
    markUnseen(parsed.key)
    if (!IslandModel.isEphemeral(parsed)) {
      rows = IslandModel.stacked(rows, [parsed])
    }
    freshArrived([parsed])
  }

  function onLocalSilentArrived(entry) {
    if (!bar || !bar.islandEnabled) return
    let parsed = IslandModel.row(entry)
    if (!parsed || IslandModel.isEphemeral(parsed)) return
    rows = IslandModel.stacked(rows, [parsed])
    // Restored rows older than MAX_AGE_SECONDS start seen (quiet meniscus);
    // fresh DND/silenced arrivals start unseen (vivid meniscus).
    let now = Date.now() / 1000
    if (parsed.ts > 0 && now - parsed.ts > IslandModel.MAX_AGE_SECONDS) {
      markSeen([parsed])
    } else {
      markUnseen(parsed.key)
    }
    silentArrived(parsed)
  }

  function onLocalClosed(key) {
    if (!key) return
    let next = IslandModel.removeKey(rows, key)
    if (next.length !== rows.length) rows = next
    rowClosed(key)
  }

  function dismiss(key) {
    if (!key) return
    if (service.serverActive) {
      service.dismiss(key)
    } else {
      onLocalClosed(key)
    }
  }

  function dismissKeys(keys) {
    if (!Array.isArray(keys) || keys.length === 0) return
    if (service.serverActive) {
      service.dismissKeys(keys)
    } else {
      let next = IslandModel.removeKeys(rows, keys)
      if (next.length !== rows.length) rows = next
      for (let i = 0; i < keys.length; i++) rowClosed(keys[i])
    }
  }

  function clearAll() {
    rows = []
    seenKeys = ({})
    if (service.serverActive) service.clearAll()
  }

  function activate(key) {
    if (!key) return
    rows = IslandModel.removeKey(rows, key)
    if (service.serverActive) {
      service.activate(key)
      return
    }
    if (hostCountProc.running) return
    activateKey = key
    hostCount = -1
    hostCountProc.running = true
  }

  function toggleDnd() {
    if (activeService && typeof activeService.setDoNotDisturb === "function") {
      activeService.setDoNotDisturb(!activeService.doNotDisturb)
    }
  }

  // `text` is null when the snapshot could not be read: preserve seen tracking
  // so the next good read does not replay old rows as fresh arrivals.
  function readSnapshot(text) {
    let activateTarget = activateKey
    let countSnapshot = hostCount
    activateKey = ""
    hostCount = -1
    if (text === null || service.serverActive) return
    let parsedRows = IslandModel.parseLive(text)
    if (IslandModel.mayActivate(parsedRows, activateTarget, countSnapshot))
      Util.execArgv(["omarchy-shell", "notifications", "invokeLast"])
    let result = IslandModel.arrivals(snapshotSeen, parsedRows, Date.now() / 1000)
    snapshotSeen = result.seen
    rows = parsedRows.slice().reverse()
    if (result.show) freshArrived(result.fresh)
    else snapshotReconciled(parsedRows)
  }

  Process {
    id: hostCountProc
    command: ["omarchy-shell", "notifications", "count"]
    stdout: StdioCollector { id: hostCountOutput }
    onExited: function(code) {
      let out = String(hostCountOutput.text || "").trim()
      inboxRoot.hostCount = code === 0 && /^[0-9]{1,4}$/.test(out) ? Number(out) : -1
      snapshotView.reload()
    }
  }

  FileView {
    id: snapshotView
    path: inboxRoot.bar && inboxRoot.bar.islandEnabled && !service.serverActive
      ? inboxRoot.bar.stateHome + "/omarchy/notifications/live.json" : ""
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: inboxRoot.readSnapshot(text())
    onLoadFailed: inboxRoot.readSnapshot(null)
  }
}
