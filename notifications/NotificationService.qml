// Lifecycle wrapper for the temporary built-in headless notification daemon.
// Watches ~/.config/omarchy/shell.json and starts NotificationDaemon.qml ONLY
// when the user has disabled `omarchy.notifications` (and the notification
// island is enabled), guaranteeing Dicey Bar never races the host daemon for
// org.freedesktop.Notifications.

import QtQuick
import Quickshell.Io
import "../NotificationIslandModel.js" as IslandModel

Item {
  id: service

  required property var bar

  property bool hostNotificationsDisabled: false
  property bool daemonReadyToStart: false
  property bool paused: false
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
  }

  Timer {
    id: startDelay
    interval: 150
    onTriggered: if (service.wanted) service.daemonReadyToStart = true
  }

  signal arrived(var row)
  signal closed(string key)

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

  FileView {
    id: shellConfigFile
    path: service.bar ? service.bar.omarchyConfigDir + "/shell.json" : ""
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: service.hostNotificationsDisabled = IslandModel.hostNotificationsDisabled(text())
    onLoadFailed: service.hostNotificationsDisabled = false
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
    function onClosed(key) { service.closed(key) }
  }
}
