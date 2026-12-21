import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons

// Hyprland platform adapter for the notification center:
// 1. Eagerly registers `no_anim` layer rules for Dicey's notification surfaces
//    before either window maps so compositor layer animations never fight QML.
// 2. Manages an acknowledged, reversible Hyprland blur lease while the panel
//    backdrop is mounted with blur enabled, preserving concurrent user edits.
// 3. Registers collision-free SUPER+N (shown in SUPER+K) and 4-finger swipe UP
//    serialized via flock + monotonic sequence, cleaning up cleanly on unload.
Item {
  id: platform

  required property var bar
  property bool blurLeaseWanted: false

  signal toggleRequested(string source)

  property bool blurReady: false
  property bool _noAnimApplied: false
  property bool _blurLeaseEverRequested: false
  property int _blurSeq: 0
  property int _blurAcquireGen: 0
  property int _pendingAcquireGen: 0
  property bool _shortcutsEverSynced: false
  property int _shortcutSeq: 0

  readonly property bool hostReady: !!(bar && bar.hostReady)
  readonly property bool shortcutsEnabled: !!(bar && bar.notificationShortcutsEnabled)
  readonly property bool islandEnabled: !!(bar && bar.islandEnabled)

  readonly property string _runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
  readonly property string _blurLockPath: _runtimeDir + "/dicey-bar-notif-blur.lock"
  readonly property string _blurSeqPath: _runtimeDir + "/dicey-bar-notif-blur.seq"
  readonly property string _shortcutLockPath: _runtimeDir + "/dicey-bar-notif-shortcuts.lock"
  readonly property string _shortcutSeqPath: _runtimeDir + "/dicey-bar-notif-shortcuts.seq"

  // Serialized shell helper shared by acknowledged acquire (Process) and
  // fire-and-forget teardown release (Util.execArgv) so unload can never race
  // with an in-flight blur acquisition or leave modified Hyprland blur behind.
  readonly property string _blurSyncScript:
    "lock=$1; seqfile=$2; seq=$3; want=$4\n" +
    "exec 9>\"$lock\" 2>/dev/null && flock -x 9 || true\n" +
    "prev=$(cat \"$seqfile\" 2>/dev/null || echo 0)\n" +
    "if [[ $prev =~ ^[0-9]+$ && $seq =~ ^[0-9]+$ ]] && (( 10#$seq < 10#$prev )); then exit 0; fi\n" +
    "printf '%s\\n' \"$seq\" >\"$seqfile\"\n" +
    "if [[ $want == 1 ]]; then\n" +
    "  out=$(hyprctl eval '" +
    "local keys = {\"enabled\",\"size\",\"passes\",\"contrast\",\"brightness\",\"vibrancy\",\"vibrancy_darkness\",\"noise\",\"new_optimizations\",\"xray\"}; " +
    "if not _G._dicey_saved_blur then " +
    "  local s = {}; for _, k in ipairs(keys) do s[k] = hl.get_config(\"decoration:blur:\" .. k) end; _G._dicey_saved_blur = s " +
    "end; " +
    "local s = _G._dicey_saved_blur; " +
    "local applied = { " +
    "  enabled = true, " +
    "  size = math.max(s.size or 0, 12), " +
    "  passes = math.max(s.passes or 0, 4), " +
    "  contrast = math.max(s.contrast or 0, 1.0), " +
    "  brightness = math.min(s.brightness or 1.0, 0.92), " +
    "  vibrancy = math.max(s.vibrancy or 0, 0.45), " +
    "  vibrancy_darkness = math.max(s.vibrancy_darkness or 0, 0.25), " +
    "  noise = math.max(s.noise or 0, 0.008), " +
    "  new_optimizations = true, " +
    "  xray = false " +
    "}; " +
    "_G._dicey_applied_blur = applied; " +
    "hl.config({ decoration = { blur = applied } })' 2>&1 || true)\n" +
    "  printf '%s\\n' \"$out\"\n" +
    "else\n" +
    "  hyprctl eval '" +
    "local s = _G._dicey_saved_blur; local a = _G._dicey_applied_blur; " +
    "if s then " +
    "  _G._dicey_saved_blur = nil; _G._dicey_applied_blur = nil; " +
    "  local restore = {}; " +
    "  for k, v in pairs(s) do " +
    "    local cur = hl.get_config(\"decoration:blur:\" .. k); " +
    "    local same = (a == nil) or ((type(cur) == \"number\" and type(a[k]) == \"number\") and math.abs(cur - a[k]) < 0.0005 or cur == a[k]); " +
    "    if same then restore[k] = v end " +
    "  end; " +
    "  if next(restore) ~= nil then hl.config({ decoration = { blur = restore } }) end " +
    "end' >/dev/null 2>&1 || true\n" +
    "fi\n"

  function _nextBlurSeq() {
    _blurSeq += 1
    return String(Date.now()) + String(10000 + (_blurSeq % 90000))
  }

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

  function syncBlurLease() {
    if (!hostReady) return
    if (blurLeaseWanted && islandEnabled) {
      if (blurReady || blurAcquireProc.running) return
      _blurLeaseEverRequested = true
      _blurAcquireGen += 1
      _pendingAcquireGen = _blurAcquireGen
      blurAcquireProc.command = [
        "bash", "-c", _blurSyncScript,
        "dicey-notif-blur-sync",
        _blurLockPath, _blurSeqPath, _nextBlurSeq(), "1"
      ]
      blurAcquireProc.running = true
    } else {
      _blurAcquireGen += 1
      blurReady = false
      if (_blurLeaseEverRequested) {
        _blurLeaseEverRequested = false
        Util.execArgv([
          "bash", "-c", _blurSyncScript,
          "dicey-notif-blur-sync",
          _blurLockPath, _blurSeqPath, _nextBlurSeq(), "0"
        ])
      }
    }
  }

  function releaseBlurLease() {
    _blurAcquireGen += 1
    blurReady = false
    if (!_blurLeaseEverRequested) return
    _blurLeaseEverRequested = false
    Util.execArgv([
      "bash", "-c", _blurSyncScript,
      "dicey-notif-blur-sync",
      _blurLockPath, _blurSeqPath, _nextBlurSeq(), "0"
    ])
  }

  Process {
    id: blurAcquireProc
    stdout: StdioCollector { id: blurAcquireOut }
    onExited: function(code) {
      let ok = code === 0 && String(blurAcquireOut.text || "").trim() === "ok"
      if (platform.blurLeaseWanted && platform.islandEnabled) {
        if (ok && platform._pendingAcquireGen === platform._blurAcquireGen) {
          platform.blurReady = true
        } else if (platform._pendingAcquireGen !== platform._blurAcquireGen) {
          // Off/on toggle invalidated this in-flight run; reconcile desired state now.
          platform.blurReady = false
          platform.syncBlurLease()
        } else {
          platform.blurReady = false
        }
      } else {
        platform.blurReady = false
        if (ok) platform.releaseBlurLease()
      }
    }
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
    syncBlurLease()
  }
  onIslandEnabledChanged: {
    if (islandEnabled) syncStaticLayerRules()
    else releaseBlurLease()
  }
  onShortcutsEnabledChanged: syncNotificationShortcuts()
  onBlurLeaseWantedChanged: syncBlurLease()

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event && event.name === "configreloaded") {
        platform._noAnimApplied = false
        platform.blurReady = false
        platform._blurLeaseEverRequested = false
        platform.syncStaticLayerRules()
        platform.syncNotificationShortcuts()
        platform.syncBlurLease()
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
    releaseBlurLease()
  }
}
