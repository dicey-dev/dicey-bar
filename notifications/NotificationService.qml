// Lifecycle wrapper for the temporary built-in headless notification daemon.
// Watches ~/.config/omarchy/shell.json and starts NotificationDaemon.qml ONLY
// when `omarchy.notifications` is disabled (and the notification island is
// enabled), guaranteeing Dicey Bar never races the host daemon for
// org.freedesktop.Notifications.
//
// While Dicey Bar is the active bar with the island enabled, it automatically
// disables `omarchy.notifications` (recording a private marker file) and
// re-enables it when the island is turned off, another bar is selected, or
// Dicey Bar is removed — without bouncing on normal shell restarts.

import QtQuick
import Quickshell.Io
import qs.Commons
import "../NotificationIslandModel.js" as IslandModel

Item {
  id: service

  required property var bar

  // Rewritten automatically to "dicey.bar.dev" by scripts/dev.py.
  readonly property string pluginId: "dicey.bar"
  readonly property string shellConfigPath: bar ? bar.omarchyConfigDir + "/shell.json" : ""
  readonly property string managedMarkerPath: bar ? bar.stateHome + "/omarchy/" + pluginId + "-managed-notifications" : ""

  property bool shellConfigLoaded: false
  property bool applyingShellConfig: false
  property bool barSelectedInConfig: false
  property bool hostNotificationsDisabled: false
  property bool daemonReadyToStart: false
  property bool paused: false
  property bool manageInFlight: false
  readonly property bool wanted: !!(bar && bar.islandEnabled && hostNotificationsDisabled)
  readonly property bool serverActive: daemonLoader.status === Loader.Ready && daemonLoader.item !== null
  readonly property bool doNotDisturb: serverActive ? daemonLoader.item.doNotDisturb === true : false

  onWantedChanged: {
    if (wanted) {
      // Wait briefly so omarchy.notifications finishes releasing
      // org.freedesktop.Notifications on D-Bus when toggled off live.
      startDelay.restart()
    } else {
      startDelay.stop()
      daemonReadyToStart = false
    }
    syncHostNotifications()
  }

  onBarSelectedInConfigChanged: syncHostNotifications()
  onHostNotificationsDisabledChanged: syncHostNotifications()

  Connections {
    target: service.bar
    function onIslandEnabledChanged() { service.syncHostNotifications() }
  }

  Timer {
    id: startDelay
    interval: 150
    onTriggered: if (service.wanted) service.daemonReadyToStart = true
  }

  // Reconcile omarchy.notifications with the island's enabled state.
  // Dev mode (`scripts/dev.py`) disables omarchy.notifications before loading
  // dicey.bar.dev and restores it via its own journal, so we only write our
  // marker when we are the ones disabling it.
  function syncHostNotifications() {
    if (!shellConfigLoaded || applyingShellConfig || !bar || manageInFlight || !managedMarkerPath) return
    if (bar.islandEnabled && barSelectedInConfig && !hostNotificationsDisabled) {
      manageInFlight = true
      Util.execArgv(["bash", "-c",
        "umask 077\n" +
        "marker=$1\n" +
        "mkdir -p -- \"$(dirname -- \"$marker\")\" || exit 1\n" +
        "if omarchy-shell -q shell setPluginEnabled omarchy.notifications false; then\n" +
        "  printf '1\\n' >\"$marker\"\n" +
        "fi\n",
        "dicey-notifications-claim", managedMarkerPath])
      manageCooldown.restart()
    } else if (!bar.islandEnabled && hostNotificationsDisabled) {
      manageInFlight = true
      Util.execArgv(["bash", "-c",
        "marker=$1\n" +
        "[[ -f $marker && ! -L $marker ]] || exit 0\n" +
        "rm -f -- \"$marker\"\n" +
        "omarchy-shell -q shell setPluginEnabled omarchy.notifications true || true\n",
        "dicey-notifications-release", managedMarkerPath])
      manageCooldown.restart()
    }
  }

  Timer {
    id: manageCooldown
    interval: 600
    onTriggered: {
      service.manageInFlight = false
      service.syncHostNotifications()
    }
  }

  // On bar teardown, restore omarchy.notifications only if we disabled it AND
  // shell.json no longer selects this bar (bar switch / plugin remove) or turns
  // off the island. A normal shell restart keeps bar.id === pluginId so it does
  // not bounce omarchy.notifications back on.
  Component.onDestruction: {
    if (!managedMarkerPath || !shellConfigPath) return
    Util.execArgv(["bash", "-c",
      "marker=$1; cfg=$2; pid=$3\n" +
      "[[ -f $marker && ! -L $marker ]] || exit 0\n" +
      "sleep 0.2\n" +
      "active=$(python3 -c 'import json,sys\n" +
      "try:\n" +
      "  c=json.load(open(sys.argv[1]))\n" +
      "  b=c.get(\"bar\") if isinstance(c,dict) else {}\n" +
      "  ok=isinstance(b,dict) and b.get(\"id\")==sys.argv[2] and b.get(\"notificationIsland\") is not False\n" +
      "  print(\"yes\" if ok else \"no\")\n" +
      "except Exception:\n" +
      "  print(\"no\")\n" +
      "' \"$cfg\" \"$pid\" 2>/dev/null || echo no)\n" +
      "if [[ $active != yes ]]; then\n" +
      "  rm -f -- \"$marker\"\n" +
      "  omarchy-shell -q shell setPluginEnabled omarchy.notifications true || true\n" +
      "fi\n",
      "dicey-notifications-cleanup", managedMarkerPath, shellConfigPath, pluginId])
  }

  signal arrived(var row)
  signal silentArrived(var row)
  signal parked(string key)
  signal closed(string key)
  signal toggleWaterfallRequested(string source)

  function setDoNotDisturb(value) {
    if (serverActive) daemonLoader.item.setDoNotDisturb(value)
  }

  function setPaused(value) {
    paused = !!value
    if (serverActive) daemonLoader.item.paused = paused
  }

  function activate(key) {
    if (serverActive) daemonLoader.item.activate(String(key || ""))
  }

  function dismiss(key) {
    if (serverActive) daemonLoader.item.closeToast(String(key || ""), "dismissed")
  }

  function dismissKeys(keys) {
    if (serverActive) daemonLoader.item.dismissKeys(keys)
  }

  function clearAll() {
    if (serverActive) daemonLoader.item.clearAll("dismissed")
  }

  function copyCode(code, key) {
    if (serverActive) daemonLoader.item.copyCode(String(code || ""), String(key || ""))
  }

  function liveRows() {
    return serverActive ? daemonLoader.item.liveRows() : []
  }

  function applyShellConfig(raw) {
    applyingShellConfig = true
    barSelectedInConfig = IslandModel.barSelected(raw, pluginId)
    hostNotificationsDisabled = IslandModel.hostNotificationsDisabled(raw)
    shellConfigLoaded = true
    applyingShellConfig = false
    syncHostNotifications()
  }

  FileView {
    id: shellConfigFile
    path: service.shellConfigPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: service.applyShellConfig(text())
    onLoadFailed: {
      service.applyingShellConfig = true
      service.barSelectedInConfig = false
      service.hostNotificationsDisabled = false
      service.shellConfigLoaded = true
      service.applyingShellConfig = false
    }
  }

  Loader {
    id: daemonLoader
    active: service.wanted && service.daemonReadyToStart
    source: active ? "NotificationDaemon.qml" : ""
    onLoaded: if (item) item.paused = service.paused
  }

  Connections {
    target: daemonLoader.item
    function onArrived(row) { service.arrived(row) }
    function onSilentArrived(row) { service.silentArrived(row) }
    function onParked(key) { service.parked(key) }
    function onClosed(key) { service.closed(key) }
    function onToggleWaterfallRequested(source) { service.toggleWaterfallRequested(source) }
  }
}
