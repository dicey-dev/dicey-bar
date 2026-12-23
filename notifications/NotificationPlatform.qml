import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.Commons

// Hyprland platform adapter for the notification center:
// 1. Eagerly registers `no_anim` layer rules for Dicey's notification surfaces
//    before either window maps so compositor layer animations never fight QML.
// 2. Registers collision-free SUPER+N (shown in SUPER+K) and 4-finger swipe UP
//    serialized via flock + monotonic sequence, cleaning up cleanly on unload.
Item {
  id: platform

  required property var bar

  signal toggleRequested(string source)

  property bool _noAnimApplied: false
  property bool _shortcutsEverSynced: false
  property int _shortcutSeq: 0

  readonly property bool hostReady: !!(bar && bar.hostReady)
  readonly property bool shortcutsEnabled: !!(bar && bar.notificationShortcutsEnabled)
  readonly property bool islandEnabled: !!(bar && bar.islandEnabled)

  readonly property string _runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
  readonly property string _shortcutLockPath: _runtimeDir + "/dicey-bar-notif-shortcuts.lock"
  readonly property string _shortcutSeqPath: _runtimeDir + "/dicey-bar-notif-shortcuts.seq"

  function _nextShortcutSeq() {
    _shortcutSeq += 1
    return String(Date.now()) + String(10000 + (_shortcutSeq % 90000))
  }

  function syncStaticLayerRules() {
    if (!hostReady || !islandEnabled || _noAnimApplied) return
    _noAnimApplied = true
    Util.execArgv(["hyprctl", "eval",
      'if not _G._dicey_notif_noanim then _G._dicey_notif_noanim = true; ' +
      'hl.layer_rule({ match = { namespace = "^(dicey-bar-island|dicey-bar-notification-backdrop)$" }, no_anim = true, animation = "none" }) end'])
  }

  function _runNotificationShortcutSync(want) {
    Util.execArgv(["bash", "-c",
      "lock=$1; seqfile=$2; seq=$3; want=$4\n" +
      "exec 9>\"$lock\" 2>/dev/null && flock -x 9 || true\n" +
      "prev=$(cat \"$seqfile\" 2>/dev/null || echo 0)\n" +
      "if [[ $prev =~ ^[0-9]+$ && $seq =~ ^[0-9]+$ ]] && (( 10#$seq < 10#$prev )); then exit 0; fi\n" +
      "printf '%s\\n' \"$seq\" >\"$seqfile\"\n" +
      "if [[ $want == 1 ]]; then\n" +
      "  has_super_n=$(hyprctl binds 2>/dev/null | awk '\n" +
      "    /^bind/ { if (m == 64 && tolower(k) == \"n\") found=1; m=\"\"; k=\"\"; next }\n" +
      "    /^\\tmodmask: / { m=$2 }\n" +
      "    /^\\tkey: / { k=$NF }\n" +
      "    END { if (m == 64 && tolower(k) == \"n\") found=1; print found ? 1 : 0 }\n" +
      "  ')\n" +
      "  if [[ $has_super_n == 0 ]]; then\n" +
      "    bind_out=$(hyprctl eval 'if not _G._dicey_notif_bind then hl.bind(\"SUPER + N\", hl.dsp.global(\"dicey:notifications.toggle\"), { description = \"Toggle notification waterfall\" }) end' 2>&1 || true)\n" +
      "    if [[ $bind_out == \"ok\" ]]; then\n" +
      "      hyprctl eval '_G._dicey_notif_bind = true' >/dev/null 2>&1 || true\n" +
      "    fi\n" +
      "  fi\n" +
      "  gesture_out=$(hyprctl eval 'if not _G._dicey_notif_gesture then hl.gesture({ fingers = 4, direction = \"up\", action = function() hl.dispatch(hl.dsp.global(\"dicey:notifications.toggle\")) end }) end' 2>&1 || true)\n" +
      "  if [[ $gesture_out == \"ok\" ]]; then\n" +
      "    hyprctl eval '_G._dicey_notif_gesture = true' >/dev/null 2>&1 || true\n" +
      "  fi\n" +
      "else\n" +
      "  hyprctl eval 'if _G._dicey_notif_bind then _G._dicey_notif_bind = nil; pcall(hl.unbind, \"SUPER + N\") end; if _G._dicey_notif_gesture then _G._dicey_notif_gesture = nil; pcall(hl.gesture, { fingers = 4, direction = \"up\", action = \"unset\" }) end' >/dev/null 2>&1 || true\n" +
      "fi\n",
      "dicey-notif-shortcuts-sync",
      _shortcutLockPath,
      _shortcutSeqPath,
      _nextShortcutSeq(),
      want ? "1" : "0"])
  }

  function syncNotificationShortcuts() {
    if (!hostReady) return
    if (shortcutsEnabled) {
      _shortcutsEverSynced = true
      _runNotificationShortcutSync(true)
    } else if (_shortcutsEverSynced) {
      _shortcutsEverSynced = false
      _runNotificationShortcutSync(false)
    }
  }

  function releaseNotificationShortcuts() {
    if (!_shortcutsEverSynced) return
    _shortcutsEverSynced = false
    _runNotificationShortcutSync(false)
  }

  onHostReadyChanged: {
    if (!hostReady) return
    syncStaticLayerRules()
    syncNotificationShortcuts()
  }
  onIslandEnabledChanged: if (islandEnabled) syncStaticLayerRules()
  onShortcutsEnabledChanged: syncNotificationShortcuts()

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event && event.name === "configreloaded") {
        platform._noAnimApplied = false
        platform.syncStaticLayerRules()
        platform.syncNotificationShortcuts()
      }
    }
  }

  // Collision-free Hyprland GlobalShortcut for 4-finger swipe UP or SUPER+N.
  // qmllint disable unresolved-type required
  GlobalShortcut {
    appid: "dicey"
    name: "notifications.toggle"
    description: "Toggle Dicey Bar notification waterfall"
    onPressed: platform.toggleRequested("gesture")
  }
  // qmllint enable unresolved-type required

  Component.onDestruction: {
    releaseNotificationShortcuts()
  }
}
