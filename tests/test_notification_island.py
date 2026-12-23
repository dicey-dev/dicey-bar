"""Run the notification center model, controller FSM, QML presentation, platform scripts, and daemon helpers through Qt."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / "NotificationIslandModel.js"
ISLAND = ROOT / "NotificationIsland.qml"
CARD = ROOT / "NotificationIslandCard.qml"
BACKDROP = ROOT / "NotificationBackdrop.qml"
BAR = ROOT / "Bar.qml"
NOTIF_DIR = ROOT / "notifications"
CONTROLLER = NOTIF_DIR / "NotificationController.qml"
INBOX = NOTIF_DIR / "NotificationInbox.qml"
PLATFORM = NOTIF_DIR / "NotificationPlatform.qml"
WATERFALL = NOTIF_DIR / "NotificationWaterfall.qml"
DELEGATE = NOTIF_DIR / "NotificationDelegate.qml"
DOCK = NOTIF_DIR / "NotificationDock.qml"
GROUP_HEADER = NOTIF_DIR / "NotificationGroupHeader.qml"
SERVICE = NOTIF_DIR / "NotificationService.qml"
DAEMON = NOTIF_DIR / "NotificationDaemon.qml"
DND = ROOT / "indicators" / "Dnd.qml"
DELIVERY = NOTIF_DIR / "Delivery.js"
STORE = NOTIF_DIR / "Store.js"


def extract_qml_function(source: str, signature: str) -> str:
    """Extract a complete top-level QML function block by its signature."""
    start = source.index(signature)
    brace = source.index("{", start)
    depth = 0
    for idx in range(brace, len(source)):
        ch = source[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return source[start : idx + 1]
    raise AssertionError(f"Unbalanced braces while extracting {signature}")


FIXTURE = r"""
import QtQuick
import QtTest
import "MODEL_URL" as IslandModel
import "DELIVERY_URL" as Delivery
import "STORE_URL" as Store

TestCase {
    name: "NotificationIslandModel"

    function entry(key, ts, extra) {
        var out = { key: key, app: "App", appIcon: "", summary: "Summary " + key, body: "Body", urgency: 1, ts: ts }
        for (var k in (extra || {})) out[k] = extra[k]
        return out
    }

    function test_parse_rejects_garbage() {
        compare(IslandModel.parseLive("").length, 0)
        compare(IslandModel.parseLive("not json").length, 0)
        compare(IslandModel.parseLive("{\"key\":\"n1\"}").length, 0)
        compare(IslandModel.parseLive(JSON.stringify([null, 3, [], { key: "../x", summary: "s" },
                                                      { key: "n1" }])).length, 0)
        compare(IslandModel.parseLive(" ".repeat(IslandModel.MAX_FILE_CHARS + 1)).length, 0)
    }

    function test_parse_bounds_and_neutralises_text() {
        var rows = IslandModel.parseLive(JSON.stringify([entry("n1", 10, {
            app: "A\u202eB\u0007C",
            appIcon: "/etc/passwd",
            summary: "<img src=\"https://example.invalid/t\">  two\nlines",
            body: "<b>bold</b> &amp; &lt;tag&gt; " + "x".repeat(1000),
            urgency: 9
        })]))
        compare(rows.length, 1)
        compare(rows[0].app, "A B C")
        compare(rows[0].appIcon, "")
        compare(rows[0].summary, "<img src=\"https://example.invalid/t\"> two lines")
        verify(rows[0].body.indexOf("bold & <tag> x") === 0)
        verify(rows[0].body.length <= IslandModel.MAX_BODY)
        compare(rows[0].urgency, 2)
    }

    function test_host_notifications_disabled_detection() {
        verify(!IslandModel.hostNotificationsDisabled(""))
        verify(!IslandModel.hostNotificationsDisabled("not json"))
        verify(!IslandModel.hostNotificationsDisabled("[]"))
        verify(!IslandModel.hostNotificationsDisabled("{}"))
        verify(!IslandModel.hostNotificationsDisabled(JSON.stringify({ disabledPlugins: "omarchy.notifications" })))
        verify(!IslandModel.hostNotificationsDisabled(JSON.stringify({ disabledPlugins: ["omarchy.dock"] })))
        verify(IslandModel.hostNotificationsDisabled(JSON.stringify({ disabledPlugins: ["omarchy.dock", "omarchy.notifications"] })))
        verify(!IslandModel.hostNotificationsDisabled(" ".repeat(IslandModel.MAX_CONFIG_CHARS + 1)))
        verify(!IslandModel.barSelected("", "dicey.bar"))
        verify(!IslandModel.barSelected("{}", "dicey.bar"))
        verify(!IslandModel.barSelected(JSON.stringify({ bar: { id: "omarchy.bar" } }), "dicey.bar"))
        verify(IslandModel.barSelected(JSON.stringify({ bar: { id: "dicey.bar" } }), "dicey.bar"))
    }

    function test_first_read_seeds_without_showing() {
        var rows = IslandModel.parseLive(JSON.stringify([entry("n1", 100)]))
        var result = IslandModel.arrivals(null, rows, 100)
        compare(result.show, null)
        verify(result.seen.n1)
    }

    function test_new_recent_row_shows_newest_unseen() {
        var initial = IslandModel.arrivals(null, IslandModel.parseLive(JSON.stringify([entry("n1", 100)])), 100)
        var rows = IslandModel.parseLive(JSON.stringify([entry("n1", 100), entry("n2", 101), entry("n3", 102)]))
        var result = IslandModel.arrivals(initial.seen, rows, 103)
        compare(result.show.key, "n3")
        compare(result.fresh.map(function(r) { return r.key }), ["n2", "n3"])
        verify(result.seen.n2 && result.seen.n3)
        var again = IslandModel.arrivals(result.seen, rows, 103)
        compare(again.show, null)
        compare(again.fresh.length, 0)
    }

    function test_replaced_row_under_same_key_refreshes_island() {
        var rows1 = IslandModel.parseLive(JSON.stringify([entry("n1", 100, { summary: "Downloading 10%" })]))
        var seeded = IslandModel.arrivals(null, rows1, 100)
        compare(seeded.show, null)
        var rows2 = IslandModel.parseLive(JSON.stringify([entry("n1", 101, { summary: "Downloading 90%" })]))
        var updated = IslandModel.arrivals(seeded.seen, rows2, 102)
        compare(updated.fresh.length, 1)
        compare(updated.show.key, "n1")
        compare(updated.show.summary, "Downloading 90%")
        compare(IslandModel.arrivals(updated.seen, rows2, 102).show, null)
    }

    function test_stack_retains_cards_past_three_dedupes_and_bounds_at_max() {
        function keys(stack) { return stack.map(function(r) { return r.key }) }
        var rows = IslandModel.parseLive(JSON.stringify([
            entry("n1", 1), entry("n2", 2), entry("n3", 3), entry("n4", 4), entry("n5", 5)
        ]))
        var stack = IslandModel.stacked([], [rows[0]])
        compare(keys(stack), ["n1"])
        stack = IslandModel.stacked(stack, [rows[1], rows[2], rows[3], rows[4]])
        compare(keys(stack), ["n5", "n4", "n3", "n2", "n1"])
        compare(IslandModel.activeCount(stack), 5)
        compare(IslandModel.moreCount(stack), 4)
        var replaced = IslandModel.row(entry("n2", 6, { summary: "Updated n2" }))
        stack = IslandModel.stacked(stack, [replaced])
        compare(keys(stack), ["n2", "n5", "n4", "n3", "n1"])
        compare(stack[0].summary, "Updated n2")
        stack = IslandModel.removeKey(stack, "n4")
        compare(keys(stack), ["n2", "n5", "n3", "n1"])
        verify(IslandModel.hasKey(stack, "n3"))
        verify(!IslandModel.hasKey(stack, "n4"))
        var flood = []
        for (var i = 0; i < IslandModel.MAX_STACK + 15; i++)
            flood.push(IslandModel.row(entry("f" + i, i + 1)))
        var bounded = IslandModel.stacked([], flood)
        compare(bounded.length, IslandModel.MAX_STACK)
        compare(bounded[0].key, "f" + (IslandModel.MAX_STACK + 14))
    }

    function test_reconcile_stack_drops_closed_rows_and_updates_kept() {
        var r1 = IslandModel.row(entry("n1", 1, { summary: "One" }))
        var r2 = IslandModel.row(entry("n2", 2, { summary: "Two" }))
        var r3 = IslandModel.row(entry("n3", 3, { summary: "Three" }))
        var stack = IslandModel.stacked([], [r1, r2, r3])
        var live = [
            IslandModel.row(entry("n1", 1, { summary: "One" })),
            IslandModel.row(entry("n3", 4, { summary: "Three updated" }))
        ]
        var kept = IslandModel.reconcileStack(stack, live)
        compare(kept.map(function(r) { return r.key }), ["n3", "n1"])
        compare(kept[0].summary, "Three updated")
        compare(IslandModel.reconcileStack(stack, []).length, 0)
    }

    function test_stable_group_lead_id_gaps_timeline_and_focus() {
        var groupedStack = [
            IslandModel.row(entry("a1", 100, { app: "Signal" })),
            IslandModel.row(entry("s3", 95, { app: "Slack", groupKey: "slack" })),
            IslandModel.row(entry("s2", 90, { app: "Slack", groupKey: "slack" })),
            IslandModel.row(entry("s1", 85, { app: "Slack", groupKey: "slack" })),
            IslandModel.row(entry("b1", 80, { app: "Calendar" }))
        ]
        var collapsed = IslandModel.displayEntries(groupedStack, {}, false)
        compare(collapsed.length, 3)
        compare(collapsed[0].id, "card:a1")
        compare(collapsed[1].id, "group:slack")
        compare(collapsed[1].kind, "group")
        compare(collapsed[1].groupCount, 3)

        // Expanded group lead preserves exact `"group:slack"` slot identity!
        var unfolded = IslandModel.displayEntries(groupedStack, { slack: true }, false)
        compare(unfolded.length, 5)
        compare(unfolded[1].id, "group:slack")
        compare(unfolded[1].kind, "card")
        verify(unfolded[1].groupExpanded)
        verify(unfolded[1].isGroupLead)
        compare(unfolded[2].id, "card:s2")
        verify(unfolded[2].groupExpanded)
        verify(!unfolded[2].isGroupLead)
        compare(unfolded[3].id, "card:s1")

        // Tighter intra-group gap vs inter-group gap.
        compare(IslandModel.gapAfter(unfolded[0], unfolded[1], 4, 10), 10)
        compare(IslandModel.gapAfter(unfolded[1], unfolded[2], 4, 10), 4)
        compare(IslandModel.gapAfter(unfolded[2], unfolded[3], 4, 10), 4)
        compare(IslandModel.gapAfter(unfolded[3], unfolded[4], 4, 10), 10)
        compare(IslandModel.gapAfter(unfolded[4], null, 4, 10), 0)

        // Bottom bar preserves intra-group gap adjacency too.
        var bottomUnfolded = IslandModel.displayEntries(groupedStack, { slack: true }, true)
        compare(bottomUnfolded[bottomUnfolded.length - 1].item.key, "a1")
        compare(IslandModel.gapAfter(bottomUnfolded[1], bottomUnfolded[2], 4, 10), 4)

        // Master timeline tracks.
        compare(IslandModel.anchorProgress(0), 0)
        compare(IslandModel.anchorProgress(1), 1)
        compare(IslandModel.backdropProgress(0), 0)
        compare(IslandModel.backdropProgress(1), 1)
        compare(IslandModel.dockProgress(0), 0)
        compare(IslandModel.dockProgress(0.5), 0)
        compare(IslandModel.dockProgress(1), 1)
        compare(IslandModel.clockContentOpacity(0), 1)
        compare(IslandModel.clockContentOpacity(1), 0)
        compare(IslandModel.meniscusOpacity(0), 1)
        compare(IslandModel.meniscusOpacity(1), 0)
        verify(IslandModel.cardProgress(0.4, 0) > IslandModel.cardProgress(0.4, 3))

        // Focus identity falls back to surviving group lead on collapse.
        compare(IslandModel.resolveFocusId(collapsed, "card:s2", 2, "slack"), "group:slack")
        compare(IslandModel.resolveFocusId(collapsed, "card:a1", 0, ""), "card:a1")
        compare(IslandModel.resolveFocusId([], "card:a1", 0, ""), "")
    }

    function test_modes_widths_age_stagger_and_daemon() {
        compare(IslandModel.targetWidth("single", 120, 1920, 1.0), 620)
        compare(IslandModel.targetWidth("stack", 120, 1920, 1.0), 640)
        compare(IslandModel.targetWidth("open", 120, 1920, 1.0), 680)
        compare(IslandModel.targetWidth("empty", 120, 1920, 1.0), 420)
        compare(IslandModel.targetWidth("open", 120, 520, 1.0), 480)
        compare(IslandModel.ageLabel(1000, 1059), "now")
        compare(IslandModel.ageLabel(1000, 1180), "3m")
        compare(IslandModel.ageLabel(1000, 8200), "2h")
        compare(IslandModel.meniscusFraction(0), 0)
        compare(IslandModel.meniscusFraction(3), 0.5)
        compare(IslandModel.meniscusFraction(9), 1)
        compare(Delivery.quietReason({ app: "Slack", urgency: 1 }, true, false), "silenced")
        compare(Delivery.quietReason({ app: "omarchy-action", urgency: 0 }, true, false), "")
        var stored = Store.persistable(Store.normalise({ key: "n1", app: "Slack", summary: "Hi", body: "Hello", ts: 10 }))
        compare(stored.key, "n1")
        compare(Store.parseQuiet(Store.serialiseQuiet({ dnd: true })).dnd, true)
    }
}
"""


def write_qml_stubs(base: Path) -> None:
    """Create minimal offscreen stubs for Quickshell, Wayland, Hyprland, and qs.*."""
    qs = base / "Quickshell"
    qs.mkdir(parents=True)
    (qs / "qmldir").write_text(
        "module Quickshell\n"
        "singleton Quickshell 1.0 QuickshellSingleton.qml\n"
        "singleton ExclusionMode 1.0 ExclusionMode.qml\n"
        "PanelWindow 1.0 PanelWindow.qml\n"
        "Region 1.0 Region.qml\n"
    )
    (qs / "QuickshellSingleton.qml").write_text(
        "pragma Singleton\nimport QtQuick\n"
        "QtObject {\n"
        "  property var screens: [{ name: 'DP-1' }]\n"
        "  function iconPath(name, fb) { return '' }\n"
        "  function env(name) { return '' }\n"
        "}\n"
    )
    (qs / "ExclusionMode.qml").write_text(
        "pragma Singleton\nimport QtQuick\nQtObject { enum Mode { Ignore } }\n"
    )
    (qs / "Region.qml").write_text(
        "import QtQuick\nQtObject { property var item: null; default property list<QtObject> regions }\n"
    )
    (qs / "PanelWindow.qml").write_text(
        "import QtQuick\n"
        "Item {\n"
        "  component SurfaceFmt: QtObject { property bool opaque: false }\n"
        "  component PanelEdges: QtObject { property bool top: false; property bool bottom: false; property bool left: false; property bool right: false }\n"
        "  component PanelMargins: QtObject { property real top: 0; property real bottom: 0 }\n"
        "  component LayerShellProps: QtObject { property string namespace: ''; property int layer: 0; property int keyboardFocus: 0 }\n"
        "  component BgEffectProps: QtObject { property var blurRegion: null }\n"
        "  component HyprWinProps: QtObject { property real opacity: 1.0 }\n"
        "  property var screen: null\n"
        "  property color color: 'transparent'\n"
        "  property SurfaceFmt surfaceFormat: SurfaceFmt {}\n"
        "  property int exclusionMode: 0\n"
        "  property PanelEdges panelAnchors: PanelEdges {}\n"
        "  property PanelMargins margins: PanelMargins {}\n"
        "  property LayerShellProps layerShell: LayerShellProps {}\n"
        "  property BgEffectProps bgEffect: BgEffectProps {}\n"
        "  property HyprWinProps hyprWindow: HyprWinProps {}\n"
        "  property var mask: null\n"
        "  width: implicitWidth\n"
        "  height: implicitHeight\n"
        "}\n"
    )

    wl = qs / "Wayland"
    wl.mkdir(parents=True)
    (wl / "qmldir").write_text(
        "module Quickshell.Wayland\n"
        "singleton WlrLayer 1.0 WlrLayer.qml\n"
        "singleton WlrKeyboardFocus 1.0 WlrKeyboardFocus.qml\n"
    )
    (wl / "WlrLayer.qml").write_text(
        "pragma Singleton\nimport QtQuick\nQtObject { enum Layer { Background, Bottom, Top, Overlay } }\n"
    )
    (wl / "WlrKeyboardFocus.qml").write_text(
        "pragma Singleton\nimport QtQuick\n"
        "QtObject { enum Focus { None, Exclusive, OnDemand } }\n"
    )

    hypr = qs / "Hyprland"
    hypr.mkdir(parents=True)
    (hypr / "qmldir").write_text(
        "module Quickshell.Hyprland\n"
        "singleton HyprlandStub 1.0 HyprlandStub.qml\n"
    )
    (hypr / "HyprlandStub.qml").write_text("pragma Singleton\nimport QtQuick\nQtObject {}\n")

    commons = base / "qs" / "Commons"
    commons.mkdir(parents=True)
    (commons / "qmldir").write_text(
        "module qs.Commons\n"
        "singleton Style 1.0 Style.qml\n"
        "singleton Color 1.0 Color.qml\n"
        "singleton Border 1.0 Border.qml\n"
    )
    (commons / "Style.qml").write_text(
        "pragma Singleton\nimport QtQuick\n"
        "QtObject {\n"
        "  property real effectiveSpacingScale: 1.0\n"
        "  property bool reduceMotion: true\n"
        "  function space(px) { return Math.max(1, Math.round(px * effectiveSpacingScale)) }\n"
        "  function duration(ms) { return reduceMotion ? 0 : ms }\n"
        "  readonly property var easeOut: [0.23, 1.0, 0.32, 1.0, 1.0, 1.0]\n"
        "  readonly property QtObject font: QtObject {\n"
        "    readonly property int caption: 10\n"
        "    readonly property int bodySmall: 11\n"
        "    readonly property int body: 12\n"
        "    readonly property int subtitle: 13\n"
        "    readonly property int title: 14\n"
        "  }\n"
        "}\n"
    )
    (commons / "Color.qml").write_text(
        "pragma Singleton\nimport QtQuick\n"
        "QtObject {\n"
        "  property color foreground: '#c0caf5'\n"
        "  property color background: '#1a1b26'\n"
        "  property color accent: '#7aa2f7'\n"
        "  property color urgent: '#f7768e'\n"
        "  readonly property QtObject notifications: QtObject { property color border: '#7aa2f7' }\n"
        "}\n"
    )
    (commons / "Border.qml").write_text(
        "pragma Singleton\nimport QtQuick\n"
        "QtObject {\n"
        "  function flat(c, w) { return { color: c, width: w } }\n"
        "  function surfaceSpec(s, k, c, w) { return { color: c, width: w } }\n"
        "  function none() { return { color: 'transparent', width: 0 } }\n"
        "}\n"
    )

    ui = base / "qs" / "Ui"
    ui.mkdir(parents=True)
    (ui / "qmldir").write_text(
        "module qs.Ui\n"
        "BorderSurface 1.0 BorderSurface.qml\n"
        "WheelScroll 1.0 WheelScroll.qml\n"
    )
    (ui / "BorderSurface.qml").write_text(
        "import QtQuick\nRectangle { property var borderSpec: null }\n"
    )
    (ui / "WheelScroll.qml").write_text(
        "import QtQuick\nItem { property var flickable: null; property real stepHeight: 28 }\n"
    )


def copy_notification_tree(tmp: Path) -> None:
    """Copy notification QML/JS files into tmp adapting C++-attached PanelWindow props."""
    shutil.copy2(MODEL, tmp / "NotificationIslandModel.js")
    shutil.copy2(CARD, tmp / "NotificationIslandCard.qml")

    notif_dst = tmp / "notifications"
    notif_dst.mkdir()
    for name in ("NotificationController.qml", "NotificationWaterfall.qml", "NotificationDelegate.qml", "NotificationDock.qml", "NotificationGroupHeader.qml"):
        shutil.copy2(NOTIF_DIR / name, notif_dst / name)

    island_src = (
        ISLAND.read_text()
        .replace("WlrLayershell.", "layerShell.")
        .replace("\n  anchors.top: !bottomBar", "\n  panelAnchors.top: !bottomBar")
        .replace("\n  anchors.bottom: bottomBar", "\n  panelAnchors.bottom: bottomBar")
    )
    (tmp / "NotificationIsland.qml").write_text(island_src)

    backdrop_src = (
        BACKDROP.read_text()
        .replace("WlrLayershell.", "layerShell.")
        .replace("BackgroundEffect.", "bgEffect.")
        .replace("HyprlandWindow.", "hyprWindow.")
        .replace("\n  anchors {\n    top: true\n    bottom: true\n    left: true\n    right: true\n  }", "")
    )
    (tmp / "NotificationBackdrop.qml").write_text(backdrop_src)


class NotificationIslandTest(unittest.TestCase):
    def test_model(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_notification_island.qml"
            fixture.write_text(
                FIXTURE
                .replace("MODEL_URL", MODEL.as_uri())
                .replace("DELIVERY_URL", DELIVERY.as_uri())
                .replace("STORE_URL", STORE.as_uri())
            )
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_controller_fsm_and_full_presentation_ui(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            stubs = tmp / "stubs"
            write_qml_stubs(stubs)
            copy_notification_tree(tmp)

            fixture = tmp / "tst_notification_center.qml"
            fixture.write_text(
                r"""
import QtQuick
import QtTest
import Quickshell.Wayland
import qs.Commons
import "notifications" as Notifications
import "NotificationIslandModel.js" as IslandModel

Item {
    id: host
    width: 1920
    height: 1080

    Rectangle {
        id: barParent
        width: 1920
        height: 30
        Rectangle {
            id: anchorPill
            width: 120
            height: 24
            radius: 6
        }
    }

    QtObject {
        id: mockBar
        property bool islandEnabled: true
        property bool barHidden: false
        property bool vertical: false
        property string position: "top"
        property real barSize: 26
        property real topIslandMargin: 5
        property color background: "#1a1b26"
        property color foreground: "#c0caf5"
        property string fontFamily: "monospace"
        property var popoutRequests: []
        property var popoutReleases: []

        function focusedScreenName() { return "DP-1" }
        function requestPopout(owner) { popoutRequests.push(owner) }
        function releasePopout(owner) { popoutReleases.push(owner) }
    }

    QtObject {
        id: mockInbox
        property var rows: []
        property var seenKeys: ({})
        property bool doNotDisturb: false
        property bool paused: false
        property var activated: []
        property var dismissed: []
        property int clearedCount: 0

        function markSeen(list) {
            var next = {}
            for (var k in seenKeys) next[k] = seenKeys[k]
            var arr = list || rows
            for (var i = 0; i < arr.length; i++) if (arr[i] && arr[i].key) next[arr[i].key] = true
            seenKeys = next
        }
        function setPaused(v) { paused = !!v }
        function dismiss(key) {
            dismissed.push(key)
            rows = IslandModel.removeKey(rows, key)
            ctrl.onRowClosed(key)
        }
        function dismissKeys(keys) {
            for (var i = 0; i < keys.length; i++) dismiss(keys[i])
        }
        function clearAll() {
            clearedCount++
            rows = []
            seenKeys = ({})
        }
        function activate(key) {
            activated.push(key)
            rows = IslandModel.removeKey(rows, key)
        }
        function toggleDnd() { doNotDisturb = !doNotDisturb }
    }

    QtObject {
        id: mockPlatform
        property bool blurReady: false
    }

    Notifications.NotificationController {
        id: ctrl
        bar: mockBar
        inbox: mockInbox
    }

    NotificationBackdrop {
        id: backdrop
        bar: mockBar
        controller: ctrl
        platform: mockPlatform
        screenName: "DP-1"
    }

    NotificationIsland {
        id: island
        bar: mockBar
        controller: ctrl
        platform: mockPlatform
        anchorItem: anchorPill
        screenName: "DP-1"
        screenHeight: 900
    }

    NotificationIsland {
        id: otherScreenIsland
        bar: mockBar
        controller: ctrl
        platform: mockPlatform
        anchorItem: anchorPill
        screenName: "HDMI-A-1"
        screenHeight: 900
    }

    TestCase {
        name: "NotificationCenterArchitecture"
        when: windowShown

        function item(key, app, summary, body, urgency, extra) {
            var out = {
                key: key, app: app, source: "", groupKey: "", appIcon: "",
                summary: summary, body: body, urgency: urgency || 1,
                ts: Date.now() / 1000, sticky: false, transient: false
            }
            for (var k in (extra || {})) out[k] = extra[k]
            return out
        }

        function findChildByProp(node, prop, val) {
            if (!node) return null
            if (node[prop] === val) return node
            var kids = node.children || []
            for (var i = 0; i < kids.length; i++) {
                var found = findChildByProp(kids[i], prop, val)
                if (found) return found
            }
            return null
        }

        function findAllByProp(node, prop, val, out) {
            if (!node) return out
            if (node[prop] === val) out.push(node)
            var kids = node.children || []
            for (var i = 0; i < kids.length; i++) findAllByProp(kids[i], prop, val, out)
            return out
        }

        function test_01_toast_to_unified_panel_escape_and_interruption() {
            // Hidden: never grabs keyboard, backdrop unmounted.
            compare(ctrl.phase, Notifications.NotificationController.Hidden)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)
            verify(!backdrop.visible)
            compare(ctrl.clockContentOpacity, 1)

            // Single passive toast: never grabs keyboard, 400ms click guard applies.
            var n1 = item("k1", "Signal", "Maya", "Meet at east gate?", 1)
            mockInbox.rows = [n1]
            ctrl.receiveNotifications([n1])
            wait(20)
            compare(ctrl.phase, Notifications.NotificationController.ToastVisible)
            compare(island.mode, "single")
            compare(island.layoutWidth, 620)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)
            verify(!backdrop.visible)

            // Before 400ms arm delay, click is ignored.
            mouseClick(island, island.width / 2, 30, Qt.LeftButton)
            compare(mockInbox.activated.length, 0)
            wait(420)
            mouseClick(island, island.width / 2, 30, Qt.LeftButton)
            compare(mockInbox.activated, ["k1"])
            compare(ctrl.phase, Notifications.NotificationController.Hidden)
            mockInbox.activated = []

            // Stacked toast (5 items) -> clicking promotes directly into unified PanelVisible!
            var stack5 = [
                item("k5", "Calendar", "Launch briefing", "21:00 in Studio B", 2),
                item("k4", "Spotify", "Space Oddity", "David Bowie", 1),
                item("k3", "Discord", "Window moved", "Delayed 25m", 1),
                item("k2", "GitHub", "PR approved", "Ready to merge", 1),
                n1
            ]
            mockInbox.rows = stack5
            ctrl.receiveNotifications([stack5[0]])
            wait(440)
            compare(island.mode, "stack")
            compare(island.behind, 2)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)

            mouseClick(island, island.width / 2, 30, Qt.LeftButton)
            wait(40)
            // Promoted to unified panel with backdrop, popout coordination, and focus!
            compare(ctrl.phase, Notifications.NotificationController.PanelVisible)
            compare(island.mode, "open")
            verify(backdrop.visible)
            verify(mockBar.popoutRequests.length >= 1)
            verify(island.layerShell.keyboardFocus !== WlrKeyboardFocus.None)
            verify(!otherScreenIsland.mapped)
            wait(100)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.OnDemand)

            // Escape closes entire panel directly (never reverting to compact toast).
            keyClick(Qt.Key_Escape)
            wait(20)
            compare(ctrl.phase, Notifications.NotificationController.Hidden)
            verify(!backdrop.visible)
            verify(mockBar.popoutReleases.length >= 1)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)
        }

        function test_02_grouping_collapse_every_member_stable_lead_and_unconditional_escape() {
            var grouped = [
                item("g0", "Signal", "Maya", "Top card", 1),
                item("g1", "Slack", "#design", "First Slack", 1, { groupKey: "slack" }),
                item("g2", "Slack", "#design", "Second Slack", 1, { groupKey: "slack" }),
                item("g3", "Slack", "#eng", "Third Slack", 1, { groupKey: "slack" }),
                item("g4", "Calendar", "Sync", "Meeting soon", 1)
            ]
            mockInbox.rows = grouped
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(40)
            compare(ctrl.phase, Notifications.NotificationController.PanelVisible)
            compare(ctrl.entryCount, 3)

            var wfFlick = findChildByProp(island, "objectName", "waterfallFlick")
            verify(wfFlick !== null)
            // Track delegate creations: expanding Slack creates ONLY 2 new delegates (g2, g3);
            // the lead `"group:slack"` retains its exact delegate without recreating!
            var beforeExpandCreates = island.delegateCreateCount
            ctrl.expandGroup("slack")
            wait(30)
            compare(ctrl.entryCount, 5)
            compare(island.delegateCreateCount, beforeExpandCreates + 2)

            // Expanded group renders a single inline group header (app name + collapse)
            // instead of repeating collapse buttons on every expanded card!
            var groupBtns = findAllByProp(wfFlick, "objectName", "groupToggleBtn", [])
            var visibleGroupBtns = []
            for (var b = 0; b < groupBtns.length; b++) {
                if (groupBtns[b].visible) visibleGroupBtns.push(groupBtns[b])
            }
            compare(visibleGroupBtns.length, 0)

            var inlineHdrs = findAllByProp(wfFlick, "objectName", "inlineGroupHeader", [])
            var visibleInlineHdrs = []
            for (var ih = 0; ih < inlineHdrs.length; ih++) {
                if (inlineHdrs[ih].visible) visibleInlineHdrs.push(inlineHdrs[ih])
            }
            compare(visibleInlineHdrs.length, 1)
            compare(visibleInlineHdrs[0].appTitle, "Slack")
            compare(visibleInlineHdrs[0].groupCount, 3)

            // Clicking the expanded group header collapses the whole Slack group!
            mouseClick(visibleInlineHdrs[0], visibleInlineHdrs[0].width / 2, visibleInlineHdrs[0].height / 2, Qt.LeftButton)
            wait(30)
            compare(ctrl.entryCount, 3)
            compare(ctrl.displayEntries[1].kind, "group")

            // Keyboard Right expands focused group, Left collapses it.
            ctrl.moveFocus(1) // index 0 (Signal)
            ctrl.moveFocus(1) // index 1 (group:slack)
            compare(ctrl.focusedId, "group:slack")
            keyClick(Qt.Key_Right)
            wait(20)
            compare(ctrl.entryCount, 5)
            keyClick(Qt.Key_Left)
            wait(20)
            compare(ctrl.entryCount, 3)
            compare(ctrl.focusedId, "group:slack")

            // Re-expand Slack + trigger pending Clear All confirmation, then press Escape ONCE:
            // Escape MUST close the entire panel unconditionally WITHOUT collapsing groups first
            // and WITHOUT clearing the inbox!
            ctrl.expandGroup("slack")
            wait(20)
            compare(ctrl.entryCount, 5)
            ctrl.handleClearAllClick()
            verify(ctrl.clearConfirm)
            var clearedBefore = mockInbox.clearedCount

            keyClick(Qt.Key_Escape)
            wait(30)
            compare(ctrl.phase, Notifications.NotificationController.Hidden)
            compare(mockInbox.clearedCount, clearedBefore)
            compare(mockInbox.rows.length, 5)
            // Group expansion state cleared cleanly only after reaching Hidden.
            compare(Object.keys(ctrl.expandedGroups).length, 0)
        }

        function test_03_content_driven_height_scrollbar_group_rail_and_swipe() {
            var varied = [
                item("v0", "Signal", "No body title", "", 1),
                item("v1", "GitHub", "Short body", "One line", 1),
                item("v2", "Email", "Long multi-line notification with generous detail",
                     "Line one of a detailed notification.\nLine two explaining what changed across the workspace.\nLine three with extra context so this card grows naturally taller than short siblings.\nLine four without feeling cramped against the top or bottom glass border.", 1),
                item("v3", "Calendar", "Standup", "Starts in 5 minutes", 1)
            ]
            mockInbox.rows = varied
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(40)
            var wfFlick = findChildByProp(island, "objectName", "waterfallFlick")
            var wfHit = findChildByProp(island, "objectName", "waterfallHitArea")
            verify(wfFlick !== null && wfHit !== null)

            var surfaces = findAllByProp(wfFlick, "objectName", "waterfallCardSurface", [])
            compare(surfaces.length, 4)
            var minH = 99999
            var maxH = 0
            for (var i = 0; i < surfaces.length; i++) {
                compare(Math.round(surfaces[i].width), Math.round(island.expandedWidth))
                verify(surfaces[i].height >= island.minCardHeight)
                if (surfaces[i].height < minH) minH = surfaces[i].height
                if (surfaces[i].height > maxH) maxH = surfaces[i].height
            }
            // Long multi-line card grows naturally taller than short cards instead of cramping.
            verify(maxH > minH + 20)

            // Airy intra-group spacing (10px) with clear chapter break between groups (26px).
            verify(island.intraGroupGap >= 10)
            verify(island.interGroupGap >= island.intraGroupGap * 2.4)

            // Dismissing one card never recreates surviving delegates.
            var beforeRemoveCreates = island.delegateCreateCount
            ctrl.dismiss("v1", true)
            wait(20)
            compare(ctrl.entryCount, 3)
            compare(island.delegateCreateCount, beforeRemoveCreates)

            // Balanced swipe sweet spot (~202px raw): a casual wiggle (~135px raw)
            // must NOT dismiss, while a comfortable ~216px flick commits cleanly!
            mouseWheel(wfHit, wfHit.width / 2, 40, 300, 0)
            wait(20)
            compare(ctrl.entryCount, 3)
            wait(300)
            compare(ctrl.entryCount, 3)

            // Trailing-edge incremental swipe right (4 * 120 angleDelta = 216px raw) dismisses v0.
            for (var sw = 0; sw < 4; sw++)
                mouseWheel(wfHit, 12, 40, 120, 0)
            wait(20)
            compare(ctrl.entryCount, 2)

            // Sustained momentum >500ms cannot dismiss v2.
            for (var km = 0; km < 6; km++) {
                wait(100)
                mouseWheel(wfHit, wfHit.width / 2, 40, 900, 0)
            }
            compare(ctrl.entryCount, 2)

            // Explicit zero-delta ScrollBegin unlocks immediately (<20ms) for a fresh gesture!
            var b1 = { phase: Qt.ScrollBegin, x: 20, y: 40, pixelDelta: Qt.point(0, 0), angleDelta: Qt.point(0, 0), accepted: false }
            wfHit.handleWaterfallWheel(b1)
            verify(!b1.accepted)
            var u1 = { phase: Qt.ScrollUpdate, x: 20, y: 40, pixelDelta: Qt.point(-115, 0), angleDelta: Qt.point(0, 0), accepted: false }
            var u2 = { phase: Qt.ScrollUpdate, x: 20, y: 40, pixelDelta: Qt.point(-115, 0), angleDelta: Qt.point(0, 0), accepted: false }
            wfHit.handleWaterfallWheel(u1)
            wfHit.handleWaterfallWheel(u2)
            verify(u1.accepted && u2.accepted)
            compare(ctrl.entryCount, 1)

            // Full-screen bottom boundary: waterfall viewport reaches monitor edge
            // with zero artificial bottom cutoff, and the dock lives as a non-sticky
            // scrollable footer inside ListView.
            compare(Math.round(island.maxWaterfallViewportHeight),
                    Math.round(island.effectiveScreenHeight - island.topMargin - island.anchorOffset))
            var footerDock = findChildByProp(wfFlick, "objectName", "scrollableDockFooter")
            verify(footerDock !== null)

            // Scrollbar floats cleanly outside the card column on long lists,
            // no left group accent rails are drawn, AND scrolling down into an
            // expanded group pins a transparent sticky header at top (clipping
            // cards below it cleanly) that collapses the group when clicked!
            var many = []
            for (var mi = 0; mi < 22; mi++) {
                many.push(item("m" + mi, mi < 10 ? "T3 Code" : (mi < 14 ? "Zen" : "App" + mi),
                               "Title " + mi, "Message body " + mi, 1,
                               mi < 10 ? { groupKey: "t3" } : (mi < 14 ? { groupKey: "zen" } : {})))
            }
            mockInbox.rows = many
            wait(20)
            ctrl.expandGroup("t3")
            ctrl.expandGroup("zen")
            wait(40)
            verify(island.waterfallScrollable)
            var sb = findChildByProp(wfHit, "objectName", "waterfallScrollbar")
            verify(sb !== null && sb.visible)
            verify(sb.x >= wfHit.width)
            compare(findAllByProp(wfFlick, "objectName", "expandedGroupRail", []).length, 0)

            // At top of list (contentY == 0), sticky header is NOT active (inline header shows).
            compare(wfHit.stickyGroupId, "")
            compare(wfHit.stickyClipTop, 0)
            // Scroll partway down into the 10-item T3 Code group: sticky header pins and clips list below it!
            wfFlick.contentY = 260
            wait(20)
            compare(wfHit.stickyGroupId, "t3")
            compare(wfHit.stickyGroupCount, 10)
            compare(Math.round(wfHit.stickyOffsetY), 0)
            compare(Math.round(wfHit.stickyClipTop), Math.round(wfHit.headerBarHeight))
            var stickyHdr = findChildByProp(wfHit, "objectName", "stickyGroupHeader")
            verify(stickyHdr !== null && stickyHdr.visible)
            // Swiping horizontally on the pinned sticky header must NOT dismiss any card.
            var countBeforeHdrSwipe = ctrl.entryCount
            mouseWheel(wfHit, wfHit.width / 2, 14, 900, 0)
            wait(30)
            compare(ctrl.entryCount, countBeforeHdrSwipe)
            // Clicking the sticky header collapses the T3 Code group and clears sticky state!
            // First verify smooth VS Code-style push-up when the last card of t3 nears viewTop.
            var t3Last = wfFlick.itemAtIndex(9)
            verify(t3Last !== null)
            wfFlick.contentY = Math.round(t3Last.y + t3Last.inlineHeaderRoom + t3Last.surfaceSlotHeight - 14)
            wait(20)
            compare(wfHit.stickyGroupId, "t3")
            verify(wfHit.stickyOffsetY < 0 && wfHit.stickyOffsetY > -wfHit.headerBarHeight)
            // Scroll back inside t3 and click the pinned sticky header to collapse cleanly.
            wfFlick.contentY = 260
            wait(20)
            compare(Math.round(wfHit.stickyOffsetY), 0)
            mouseClick(stickyHdr, stickyHdr.width / 2, stickyHdr.height / 2, Qt.LeftButton)
            wait(30)
            compare(wfHit.stickyGroupId, "")
            compare(ctrl.displayEntries[0].kind, "group")

            // Clear back to a single item and dismiss it into empty panel.
            ctrl.collapseGroup("zen")
            mockInbox.rows = [item("v3", "Calendar", "Standup", "Starts in 5 minutes", 1)]
            wait(20)
            ctrl.dismiss("v3", true)
            wait(20)
            verify(ctrl.emptyPanel)
            compare(island.mode, "empty")
            verify(island.layerShell.keyboardFocus !== WlrKeyboardFocus.None)

            // Shared dock buttons (DND, Close — no opt-in Blur toggle) work in empty panel.
            var emptyDock = findChildByProp(island, "objectName", "emptyPanelDock")
            verify(emptyDock !== null && emptyDock.visible)
            var dockDnd = findChildByProp(emptyDock, "objectName", "dockDndBtn")
            var dockBlur = findChildByProp(emptyDock, "objectName", "dockBlurBtn")
            var dockClose = findChildByProp(emptyDock, "objectName", "dockCloseBtn")
            verify(dockDnd !== null && dockBlur === null && dockClose !== null)
            mouseClick(dockDnd, dockDnd.width / 2, dockDnd.height / 2, Qt.LeftButton)
            verify(mockInbox.doNotDisturb)

            // Native backdrop blur is always enabled (activates as soon as platform.blurReady is true).
            verify(backdrop.bgEffect.blurRegion === null) // blurReady is still false
            mockPlatform.blurReady = true
            verify(backdrop.bgEffect.blurRegion !== null)
            compare(backdrop.hyprWindow.opacity, 1.0)

            mouseClick(dockClose, dockClose.width / 2, dockClose.height / 2, Qt.LeftButton)
            wait(20)
            compare(ctrl.phase, Notifications.NotificationController.Hidden)
            verify(!backdrop.visible)

            // Reversible timeline + incoming notification during PanelClosing does NOT interrupt close,
            // while explicit reopen during PanelClosing reverses smoothly back to PanelVisible!
            Style.reduceMotion = false
            mockInbox.rows = varied
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(460)
            compare(ctrl.phase, Notifications.NotificationController.PanelVisible)
            compare(ctrl.progress, 1.0)

            // Start closing; halfway through, an incoming notification must NOT cancel close!
            ctrl.requestClose("escape")
            compare(ctrl.phase, Notifications.NotificationController.PanelClosing)
            wait(80)
            verify(ctrl.progress > 0 && ctrl.progress < 1)
            var late = item("late1", "Signal", "Late", "Arrived during close", 1)
            mockInbox.rows = [late].concat(varied)
            ctrl.receiveNotifications([late])
            compare(ctrl.phase, Notifications.NotificationController.PanelClosing)

            // Explicit reopen during PanelClosing reverses smoothly back to PanelOpening -> PanelVisible!
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            compare(ctrl.phase, Notifications.NotificationController.PanelOpening)
            wait(420)
            compare(ctrl.phase, Notifications.NotificationController.PanelVisible)
            compare(ctrl.progress, 1.0)

            // Clean close to Hidden.
            ctrl.requestClose("escape")
            wait(420)
            compare(ctrl.phase, Notifications.NotificationController.Hidden)
            compare(ctrl.progress, 0.0)

            // S1: swipe committed right before Esc must still dismiss from inbox
            // (never dropped by closing guard or stranded on reopen).
            var twoItems = [
                item("sw0", "Signal", "First", "Swipe me", 1),
                item("sw1", "GitHub", "Second", "Keep me", 1)
            ]
            mockInbox.rows = twoItems
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(440)
            var swHit = findChildByProp(island, "objectName", "waterfallHitArea")
            mouseWheel(swHit, swHit.width / 2, 40, 480, 0)
            mouseWheel(swHit, swHit.width / 2, 40, 480, 0)
            // Press Escape immediately while the 210ms swipe fly-out is in flight!
            keyClick(Qt.Key_Escape)
            compare(ctrl.phase, Notifications.NotificationController.PanelClosing)
            wait(420)
            compare(ctrl.phase, Notifications.NotificationController.Hidden)
            compare(mockInbox.rows.length, 1)
            compare(mockInbox.rows[0].key, "sw1")

            // S3: Reopening during PanelClosing preserves scrolled contentY!
            island.screenHeight = 360
            var longList = []
            for (var li = 0; li < 12; li++)
                longList.push(item("sc" + li, "App" + li, "Title " + li, "Body " + li, 1))
            mockInbox.rows = longList
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(440)
            verify(island.waterfallScrollable)
            wfFlick.contentY = 360
            compare(Math.round(wfFlick.contentY), 360)
            ctrl.requestClose("escape")
            wait(80)
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(440)
            compare(ctrl.phase, Notifications.NotificationController.PanelVisible)
            compare(Math.round(wfFlick.contentY), 360)
            ctrl.requestClose("escape")
            wait(420)
            island.screenHeight = 900

            // S4: Clear all captures the populated waterfall BEFORE emptying inbox
            // so the closing reverse cascade renders populated cards (not empty dock).
            mockInbox.rows = twoItems
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(440)
            ctrl.handleClearAllClick()
            verify(ctrl.clearConfirm)
            ctrl.handleClearAllClick()
            compare(ctrl.phase, Notifications.NotificationController.PanelClosing)
            compare(mockInbox.rows.length, 0)
            compare(ctrl.entryCount, 2)
            verify(!ctrl.emptyPanel)
            wait(420)
            compare(ctrl.phase, Notifications.NotificationController.Hidden)

            // R2 regression: swiping the lead card of a 3-item expanded group
            // promotes the 2nd item into the retained `"group:slack"` delegate
            // and resets swipe state so the surviving lead stays visible & clickable.
            var grp3 = [
                item("gl1", "Slack", "First", "Swipe lead", 1, { groupKey: "slack" }),
                item("gl2", "Slack", "Second", "Surviving lead", 1, { groupKey: "slack" }),
                item("gl3", "Slack", "Third", "Tail member", 1, { groupKey: "slack" })
            ]
            mockInbox.rows = grp3
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(440)
            ctrl.expandGroup("slack")
            wait(40)
            compare(ctrl.entryCount, 3)
            var grpHit = findChildByProp(island, "objectName", "waterfallHitArea")
            // Swipe on card #0 below its inline group header (y = 72).
            mouseWheel(grpHit, grpHit.width / 2, 72, 480, 0)
            mouseWheel(grpHit, grpHit.width / 2, 72, 480, 0)
            wait(320)
            compare(mockInbox.rows.length, 2)
            compare(ctrl.entryCount, 2)
            var survivingDelegates = findAllByProp(wfFlick, "objectName", "waterfallCardDelegate", [])
            var leadDel = null
            for (var sd = 0; sd < survivingDelegates.length; sd++) {
                if (survivingDelegates[sd].entryId === "group:slack") leadDel = survivingDelegates[sd]
            }
            verify(leadDel !== null)
            compare(leadDel.itemKey, "gl2")
            verify(!leadDel.swipeDismissing)
            compare(leadDel.swipeX, 0)

            // R3 regression: a new group lead arriving mid-swipe (40ms into the
            // 210ms fly-out) flushes the committed dismissal of gl2 and resets
            // the retained delegate cleanly for gl0 (3 items -> 2, not 3).
            wait(300)
            mouseWheel(grpHit, grpHit.width / 2, 72, 480, 0)
            mouseWheel(grpHit, grpHit.width / 2, 72, 480, 0)
            wait(40)
            var gl0 = item("gl0", "Slack", "Newest", "Arrived mid-swipe", 1, { groupKey: "slack" })
            mockInbox.rows = [gl0].concat(mockInbox.rows)
            wait(260)
            compare(mockInbox.rows.length, 2)
            compare(ctrl.entryCount, 2)
            compare(wfFlick.count, 2)
            compare(mockInbox.rows[0].key, "gl0")
            compare(mockInbox.rows[1].key, "gl3")
            compare(leadDel.itemKey, "gl0")
            verify(!leadDel.swipeDismissing)
            compare(leadDel.swipeX, 0)

            // R5 regression: swiping a non-lead member of an expanded 3-item group
            // then collapsing the group 40ms later defers dismissal through the
            // surviving controller so inbox and collapsed groupCount both become 2.
            wait(300)
            var grp3b = [
                item("gc1", "Slack", "One", "Lead", 1, { groupKey: "slack" }),
                item("gc2", "Slack", "Two", "Middle", 1, { groupKey: "slack" }),
                item("gc3", "Slack", "Three", "Tail", 1, { groupKey: "slack" })
            ]
            mockInbox.rows = grp3b
            wait(40)
            compare(ctrl.entryCount, 3)
            var member2Y = Math.round(leadDel.height + 34)
            mouseWheel(grpHit, grpHit.width / 2, member2Y, 480, 0)
            mouseWheel(grpHit, grpHit.width / 2, member2Y, 480, 0)
            wait(40)
            ctrl.collapseGroup("slack")
            wait(260)
            compare(mockInbox.rows.length, 2)
            compare(ctrl.entryCount, 1)
            compare(ctrl.displayEntries[0].groupCount, 2)
            // Honest collapsed stack depth: 2 items -> 1 peek lip (2 cards),
            // 3 items -> 2 peek lips (3 cards), 4+ items -> 2 lips + overflow dots;
            // AND expanding a group above a multi-line card keeps exact inter-group gap!
            Style.reduceMotion = false
            var stackTestRows = [
                item("st2a", "Zen", "Two A", "Confirm access", 1, { groupKey: "zen2" }),
                item("st2b", "Zen", "Two B", "Confirm access", 1, { groupKey: "zen2" }),
                item("st3a", "Slack", "Three A", "Ping 1", 1, { groupKey: "slack3" }),
                item("st3b", "Slack", "Three B", "Ping 2", 1, { groupKey: "slack3" }),
                item("st3c", "Slack", "Three C", "Ping 3", 1, { groupKey: "slack3" }),
                item("st5a", "T3 Code", "Five A", "Done 1", 1, { groupKey: "t3five" }),
                item("st5b", "T3 Code", "Five B", "Done 2", 1, { groupKey: "t3five" }),
                item("st5c", "T3 Code", "Five C", "Done 3", 1, { groupKey: "t3five" }),
                item("st5d", "T3 Code", "Five D", "Done 4", 1, { groupKey: "t3five" }),
                item("st5e", "T3 Code", "Five E", "Done 5", 1, { groupKey: "t3five" }),
                item("stLongA", "Chrome", "Long group", "Line one.\nLine two.\nLine three.\nLine four.", 1, { groupKey: "chromeLong" }),
                item("stLongB", "Chrome", "Long group 2", "Second item", 1, { groupKey: "chromeLong" })
            ]
            mockInbox.rows = stackTestRows
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(460)
            var stFlick = findChildByProp(island, "objectName", "waterfallFlick")
            var stDels = findAllByProp(stFlick, "objectName", "waterfallCardDelegate", [])
            stDels.sort(function(a, b) { return a.index - b.index })
            compare(stDels.length, 4)
            // 2-item group: 1 peek lip (2 cards total), no overflow dots.
            compare(stDels[0].peekLipCount, 1)
            verify(!stDels[0].hasGroupOverflow)
            // 3-item group: 2 peek lips (3 cards total), no overflow dots.
            compare(stDels[1].peekLipCount, 2)
            verify(!stDels[1].hasGroupOverflow)
            // 5-item group: 2 peek lips (3 cards total) + overflow dots.
            compare(stDels[2].peekLipCount, 2)
            verify(stDels[2].hasGroupOverflow)
            var ovDots = findChildByProp(stDels[2], "objectName", "groupOverflowIndicator")
            verify(ovDots !== null && ovDots.visible)

            // Expand 2-item group above remaining groups: newly unfolded sibling
            // animates smoothly (`_unfoldP < 1` mid-flight), FLIP visualContent
            // glides cards below, and ListView seams stay exact with zero overlap!
            ctrl.expandGroup("zen2")
            wait(30)
            var midDels = findAllByProp(stFlick, "objectName", "waterfallCardDelegate", [])
            midDels.sort(function(a, b) { return a.index - b.index })
            compare(midDels.length, 5)
            verify(midDels[1]._unfoldP < 0.99)
            verify(Math.abs(midDels[2]._glideOffsetY) > 1)
            wait(340)
            var expDels = findAllByProp(stFlick, "objectName", "waterfallCardDelegate", [])
            expDels.sort(function(a, b) { return a.index - b.index })
            compare(expDels.length, 5)
            compare(Math.round(expDels[1]._unfoldP * 100), 100)
            for (var si = 0; si + 1 < expDels.length; si++) {
                compare(Math.round(expDels[si + 1].y), Math.round(expDels[si].y + expDels[si].height))
                compare(Math.round(expDels[si]._glideOffsetY), 0)
            }
            compare(Math.round(expDels[expDels.length - 1]._glideOffsetY), 0)

            // Large 15-item group expansion + scroll to bottom: zero overlap across all 18 rows.
            ctrl.requestClose("escape")
            wait(420)
            var largeRows = []
            for (var t15 = 0; t15 < 15; t15++)
                largeRows.push(item("lt" + t15, "T3 Code Nightly", "Thread completed", "Task " + t15, 1, { groupKey: "t3big" }))
            for (var s7 = 0; s7 < 7; s7++)
                largeRows.push(item("ls" + s7, "Screenshot", "Screenshot saved", "696 x 133", 1, { groupKey: "shot7" }))
            for (var z2 = 0; z2 < 2; z2++)
                largeRows.push(item("lz" + z2, "Zen", "Account access", "Confirm attempt", 1, { groupKey: "zenbig" }))
            largeRows.push(item("lc0", "Chrome", "Security monitor", "Line 1\nLine 2\nLine 3\nLine 4", 1, { groupKey: "chromebig" }))
            mockInbox.rows = largeRows
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(460)
            ctrl.expandGroup("t3big")
            wait(320)
            stFlick.contentY = Math.max(0, stFlick.contentHeight - stFlick.height)
            wait(60)
            var bigDels = findAllByProp(stFlick, "objectName", "waterfallCardDelegate", [])
            bigDels.sort(function(a, b) { return a.index - b.index })
            compare(bigDels.length, 18)
            for (var bi = 0; bi + 1 < bigDels.length; bi++) {
                compare(Math.round(bigDels[bi + 1].y), Math.round(bigDels[bi].y + bigDels[bi].height))
                compare(Math.round(bigDels[bi]._glideOffsetY), 0)
            }
            // Right-click dismissal plays the slide-out animation to the right
            // (instead of popping out instantaneously) for both single cards and groups.
            var rcRows = [
                item("rc0", "Signal", "Right click single", "Slides right cleanly", 1),
                item("rc1", "Slack", "Group A", "First in group", 1, { groupKey: "rcgrp" }),
                item("rc2", "Slack", "Group B", "Second in group", 1, { groupKey: "rcgrp" })
            ]
            mockInbox.rows = rcRows
            ctrl.openPanel("shortcut", null, 0, 0, 0)
            wait(460)
            var rcDels = findAllByProp(stFlick, "objectName", "waterfallCardDelegate", [])
            rcDels.sort(function(a, b) { return a.index - b.index })
            compare(rcDels.length, 2)
            var rcSurf0 = findChildByProp(rcDels[0], "objectName", "waterfallCardSurface")
            verify(rcSurf0 !== null)
            mouseClick(rcSurf0, rcSurf0.width / 2, rcSurf0.height / 2, Qt.RightButton)
            wait(40)
            // Mid-flight: delegate is animating smoothly out to the right, not dropped yet!
            verify(rcDels[0].swipeDismissing)
            compare(rcDels[0].swipeDir, 1)
            verify(rcDels[0].swipeX > 20)
            compare(mockInbox.rows.length, 3)
            wait(260)
            compare(mockInbox.rows.length, 2)
            compare(ctrl.entryCount, 1)
            // Right-clicking the collapsed group also animates out to the right and dismisses all members.
            var rcGrpSurf = findChildByProp(rcDels[1], "objectName", "waterfallCardSurface")
            verify(rcGrpSurf !== null)
            mouseClick(rcGrpSurf, rcGrpSurf.width / 2, rcGrpSurf.height / 2, Qt.RightButton)
            wait(40)
            verify(rcDels[1].swipeDismissing)
            compare(rcDels[1].swipeDir, 1)
            verify(rcDels[1].swipeX > 20)
            wait(260)
            compare(mockInbox.rows.length, 0)
            verify(ctrl.emptyPanel)

            // S1 (sol-loop): silent DND arrival while panel is open marks seen; while hidden stays unseen.
            var silentOpen = item("sil1", "Signal", "Silent open", "Seen right away", 1)
            ctrl.receiveSilentNotification(silentOpen)
            verify(!!mockInbox.seenKeys["sil1"])
            ctrl.requestClose("escape")
            wait(420)
            var silentClosed = item("sil2", "Signal", "Silent closed", "Stays unseen", 1)
            ctrl.receiveSilentNotification(silentClosed)
            verify(!mockInbox.seenKeys["sil2"])
            Style.reduceMotion = true
        }
    }
}
"""
            )
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-import", str(stubs), "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_every_notification_text_is_plain(self):
        for path in (ISLAND, CARD, DELEGATE, DOCK, WATERFALL, GROUP_HEADER):
            source = path.read_text()
            blocks = re.findall(r"\bText \{(.*?)\n\s*\}", source, re.S)
            if path in (ISLAND, CARD, DELEGATE, DOCK, GROUP_HEADER):
                self.assertGreater(len(blocks), 0, path.name)
            for block in blocks:
                self.assertIn("textFormat: Text.PlainText", block, path.name)

    def test_platform_layers_daemon_and_native_blur_invariants(self):
        daemon = DAEMON.read_text()
        service = SERVICE.read_text()
        backdrop = BACKDROP.read_text()
        platform = PLATFORM.read_text()
        island_src = ISLAND.read_text()
        self.assertNotIn("PanelWindow", daemon)
        self.assertIn("NotificationServer", daemon)
        self.assertIn("function keyboard(): string", daemon)
        self.assertIn("function toggle(): string", daemon)
        # Native Wayland blur region + HyprlandWindow.opacity on Top, island strictly Overlay.
        self.assertIn("dicey-bar-notification-backdrop", backdrop)
        self.assertIn("WlrLayershell.layer: WlrLayer.Top", backdrop)
        self.assertIn("BackgroundEffect.blurRegion:", backdrop)
        self.assertIn("HyprlandWindow.opacity:", backdrop)
        self.assertIn("WlrLayershell.layer: WlrLayer.Overlay", island_src)
        # Eager static no_anim layer rules for both namespaces.
        self.assertIn("dicey-bar-island|dicey-bar-notification-backdrop", platform)
        self.assertIn("no_anim = true", platform)
        # S2: blurAcquireProc reconciles desired state after stale off/on invalidation.
        self.assertIn("platform._pendingAcquireGen !== platform._blurAcquireGen", platform)
        self.assertIn("platform.syncBlurLease()", platform)
        # Shortcut registration invariants.
        self.assertIn("Toggle notification waterfall", platform)
        self.assertIn("releaseNotificationShortcuts", platform)
        self.assertIn(r'[[ $gesture_out == \"ok\" ]]', platform)
        self.assertNotIn("local ok = pcall(function() hl.gesture", platform)
        sync_block = extract_qml_function(platform, "function syncNotificationShortcuts()")
        run_block = extract_qml_function(platform, "function _runNotificationShortcutSync(want)")
        self.assertIn("if (!hostReady) return", sync_block)
        self.assertIn("flock -x 9", run_block)
        self.assertIn("Util.execArgv", run_block)
        self.assertIn("hostNotificationsDisabled", service)
        self.assertIn("applyingShellConfig", service)
        self.assertIn("bar.notificationService", DND.read_text())
        self.assertIn("onSilentArrived:", BAR.read_text())
        self.assertIn("notificationController.receiveSilentNotification", BAR.read_text())

    def test_runtime_shortcuts_flock_serializes_unload_during_registration(self):
        platform_src = PLATFORM.read_text()
        idx = platform_src.index('"dicey-notif-shortcuts-sync"')
        start = platform_src.rindex('"bash", "-c",', 0, idx)
        chunk = platform_src[start:idx]
        parts = re.findall(r'"((?:[^"\\]|\\.)*)"', chunk)[2:]
        sync_script = "".join(bytes(p, "utf-8").decode("unicode_escape") for p in parts)

        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            state_file = tmp / "hypr_state.json"
            lock_file = tmp / "shortcuts.lock"
            seq_file = tmp / "shortcuts.seq"
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            fake_hyprctl = fake_bin / "hyprctl"
            fake_hyprctl.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys, time\n"
                "sf = os.environ['FAKE_HYPR_STATE']\n"
                "st = json.load(open(sf))\n"
                "if sys.argv[1] == 'binds':\n"
                "    if st.get('bind_super_n'):\n"
                "        print('bind\\n\\tmodmask: 64\\n\\tkey: N\\n')\n"
                "    sys.exit(0)\n"
                "expr = sys.argv[2] if len(sys.argv) > 2 else ''\n"
                "if 'hl.bind(' in expr:\n"
                "    if not st['own_bind']:\n"
                "        st['bind_super_n'] = True\n"
                "        json.dump(st, open(sf, 'w'))\n"
                "        time.sleep(float(os.environ.get('FAKE_BIND_DELAY', '0')))\n"
                "    print('ok')\n"
                "elif '_G._dicey_notif_bind = true' in expr:\n"
                "    st['own_bind'] = True\n"
                "    json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
                "elif 'hl.gesture(' in expr and 'unset' not in expr:\n"
                "    if st.get('gesture_up') and not st['own_gesture']:\n"
                "        print('error: hl.gesture: Gesture will be overshadowed')\n"
                "        sys.exit(0)\n"
                "    st['gesture_up'] = True\n"
                "    json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
                "elif '_G._dicey_notif_gesture = true' in expr:\n"
                "    st['own_gesture'] = True\n"
                "    json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
                "elif 'hl.unbind' in expr:\n"
                "    if st['own_bind']:\n"
                "        st['own_bind'] = False\n"
                "        st['bind_super_n'] = False\n"
                "    if st['own_gesture']:\n"
                "        st['own_gesture'] = False\n"
                "        st['gesture_up'] = False\n"
                "    json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
            )
            fake_hyprctl.chmod(0o755)
            env = {
                **os.environ,
                "PATH": f"{fake_bin}:{os.environ.get('PATH', '')}",
                "FAKE_HYPR_STATE": str(state_file),
                "FAKE_BIND_DELAY": "0.15",
            }

            state_file.write_text('{"bind_super_n":false,"own_bind":false,"gesture_up":false,"own_gesture":false}')
            p_on = subprocess.Popen(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100001", "1"], env=env)
            time.sleep(0.05)
            p_off = subprocess.Popen(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100002", "0"], env=env)
            self.assertEqual(p_on.wait(timeout=5), 0)
            self.assertEqual(p_off.wait(timeout=5), 0)
            final = json.loads(state_file.read_text())
            self.assertFalse(final["bind_super_n"])
            self.assertFalse(final["gesture_up"])

            state_file.write_text('{"bind_super_n":false,"own_bind":false,"gesture_up":false,"own_gesture":false}')
            env["FAKE_BIND_DELAY"] = "0"
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200002", "0"], env=env, check=True)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200001", "1"], env=env, check=True)
            final_ooo = json.loads(state_file.read_text())
            self.assertFalse(final_ooo["bind_super_n"])
            self.assertFalse(final_ooo["gesture_up"])

            state_file.write_text('{"bind_super_n":false,"own_bind":false,"gesture_up":true,"own_gesture":false}')
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300001", "1"], env=env, check=True)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300002", "0"], env=env, check=True)
            final2 = json.loads(state_file.read_text())
            self.assertTrue(final2["gesture_up"])
            self.assertFalse(final2["bind_super_n"])

    def test_backdrop_blur_flock_saves_elevates_preserves_concurrent_edits_and_restores(self):
        platform_src = PLATFORM.read_text()
        start = platform_src.index("readonly property string _blurSyncScript:")
        end = platform_src.index("function _nextBlurSeq()", start)
        chunk = platform_src[start:end]
        parts = re.findall(r'"((?:[^"\\]|\\.)*)"', chunk)
        sync_script = "".join(bytes(p, "utf-8").decode("unicode_escape") for p in parts)

        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            state_file = tmp / "blur_state.json"
            lock_file = tmp / "blur.lock"
            seq_file = tmp / "blur.seq"
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            fake_hyprctl = fake_bin / "hyprctl"
            fake_hyprctl.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "sf = os.environ['FAKE_BLUR_STATE']\n"
                "st = json.load(open(sf))\n"
                "expr = sys.argv[2] if len(sys.argv) > 2 else ''\n"
                "if '_G._dicey_applied_blur = applied' in expr:\n"
                "    if not st['saved']:\n"
                "        st['saved'] = dict(st['blur'])\n"
                "    s = st['saved']\n"
                "    applied = {\n"
                "        'enabled': True,\n"
                "        'size': max(s['size'], 14),\n"
                "        'passes': max(s['passes'], 4),\n"
                "        'contrast': max(s['contrast'], 1.04),\n"
                "        'brightness': max(s['brightness'], 1.06),\n"
                "        'vibrancy': max(s['vibrancy'], 0.72),\n"
                "        'vibrancy_darkness': max(s['vibrancy_darkness'], 0.45),\n"
                "        'noise': max(s['noise'], 0.008),\n"
                "        'new_optimizations': True,\n"
                "        'xray': False,\n"
                "    }\n"
                "    st['applied'] = applied\n"
                "    st['blur'] = dict(applied)\n"
                "    json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
                "elif '_G._dicey_saved_blur = nil' in expr:\n"
                "    if st['saved']:\n"
                "        s = st['saved']\n"
                "        a = st['applied']\n"
                "        st['saved'] = None\n"
                "        st['applied'] = None\n"
                "        for k, v in s.items():\n"
                "            cur = st['blur'].get(k)\n"
                "            app = a.get(k) if a is not None else None\n"
                "            same = (a is None) or (isinstance(cur, (int, float)) and isinstance(app, (int, float)) and not isinstance(cur, bool) and abs(cur - app) < 0.0005) or (cur == app)\n"
                "            if same:\n"
                "                st['blur'][k] = v\n"
                "        json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
            )
            fake_hyprctl.chmod(0o755)
            env = {
                **os.environ,
                "PATH": f"{fake_bin}:{os.environ.get('PATH', '')}",
                "FAKE_BLUR_STATE": str(state_file),
            }

            default_blur = {
                "enabled": False, "size": 8, "passes": 1, "contrast": 0.89,
                "brightness": 1.0, "vibrancy": 0.17, "vibrancy_darkness": 0.0,
                "noise": 0.0117, "new_optimizations": True, "xray": False,
            }
            # Case 1: Disabled default elevates to Soft Vapor Glass profile and restores cleanly.
            state_file.write_text(json.dumps({"blur": default_blur, "saved": None, "applied": None}))
            r = subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100001", "1"], env=env, capture_output=True, text=True, check=True)
            self.assertEqual(r.stdout.strip(), "ok")
            mid = json.loads(state_file.read_text())
            self.assertTrue(mid["blur"]["enabled"])
            self.assertEqual(mid["blur"]["passes"], 4)
            self.assertEqual(mid["blur"]["size"], 14)
            self.assertEqual(mid["blur"]["brightness"], 1.06)
            self.assertEqual(mid["blur"]["vibrancy"], 0.72)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100002", "0"], env=env, check=True)
            self.assertEqual(json.loads(state_file.read_text())["blur"], default_blur)

            # Case 2: Concurrent manual edit to `size` while open is preserved on release!
            state_file.write_text(json.dumps({"blur": default_blur, "saved": None, "applied": None}))
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200001", "1"], env=env, check=True)
            st = json.loads(state_file.read_text())
            st["blur"]["size"] = 18  # User manually tweaked blur size while panel was open.
            state_file.write_text(json.dumps(st))
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200002", "0"], env=env, check=True)
            after = json.loads(state_file.read_text())["blur"]
            self.assertEqual(after["size"], 18, "Concurrent user blur size edit was overwritten")
            self.assertFalse(after["enabled"], "Untouched enabled flag was not restored")
            self.assertEqual(after["passes"], 1, "Untouched passes flag was not restored")

            # Case 3: Stale enable arriving after newer close is dropped.
            state_file.write_text(json.dumps({"blur": default_blur, "saved": None, "applied": None}))
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300002", "0"], env=env, check=True)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300001", "1"], env=env, check=True)
            self.assertEqual(json.loads(state_file.read_text())["blur"], default_blur)

    def test_service_applies_full_config_before_reconciling_and_reconciles_after_cooldown(self):
        service = SERVICE.read_text()
        apply_block = re.search(r"function applyShellConfig\(raw\) \{.*?\n  \}", service, re.S)
        self.assertIsNotNone(apply_block)
        body = apply_block.group(0)
        self.assertLess(body.index("applyingShellConfig = true"), body.index("barSelectedInConfig ="))
        self.assertLess(body.index("hostNotificationsDisabled ="), body.index("applyingShellConfig = false"))
        self.assertLess(body.index("applyingShellConfig = false"), body.index("syncHostNotifications()"))
        cooldown_block = re.search(r"id: manageCooldown.*?\n  \}", service, re.S)
        self.assertIsNotNone(cooldown_block)
        self.assertIn("service.syncHostNotifications()", cooldown_block.group(0))


if __name__ == "__main__":
    unittest.main()
