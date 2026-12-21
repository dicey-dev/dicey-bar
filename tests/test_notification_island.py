"""Run the notification island model, Bar state machine, QML layout, and daemon helpers through Qt."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / "NotificationIslandModel.js"
ISLAND = ROOT / "NotificationIsland.qml"
CARD = ROOT / "NotificationIslandCard.qml"
BACKDROP = ROOT / "NotificationBackdrop.qml"
BAR = ROOT / "Bar.qml"
SERVICE = ROOT / "notifications" / "NotificationService.qml"
DAEMON = ROOT / "notifications" / "NotificationDaemon.qml"
DND = ROOT / "indicators" / "Dnd.qml"
DELIVERY = ROOT / "notifications" / "Delivery.js"
STORE = ROOT / "notifications" / "Store.js"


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
        // The summary is plain text by spec: markup stays literal.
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
        // Replacement moves key to top without duplicating or inflating count.
        var replaced = IslandModel.row(entry("n2", 6, { summary: "Updated n2" }))
        stack = IslandModel.stacked(stack, [replaced])
        compare(keys(stack), ["n2", "n5", "n4", "n3", "n1"])
        compare(stack[0].summary, "Updated n2")
        compare(IslandModel.activeCount(stack), 5)
        compare(IslandModel.moreCount(stack), 4)
        // Removal drops only that key and keeps order.
        stack = IslandModel.removeKey(stack, "n4")
        compare(keys(stack), ["n2", "n5", "n3", "n1"])
        compare(IslandModel.activeCount(stack), 4)
        verify(IslandModel.hasKey(stack, "n3"))
        verify(!IslandModel.hasKey(stack, "n4"))
        compare(IslandModel.stacked(null, null).length, 0)
        // Still bounded at MAX_STACK (MAX_ROWS) for pathological floods.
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

    function test_modes_widths_tail_order_senders_age_and_stagger() {
        compare(IslandModel.modeFor(false, 3, false), "closed")
        compare(IslandModel.modeFor(true, 0, false), "closed")
        compare(IslandModel.modeFor(true, 1, false), "single")
        compare(IslandModel.modeFor(true, 1, true), "single")
        compare(IslandModel.modeFor(true, 4, false), "stack")
        compare(IslandModel.modeFor(true, 4, true), "open")

        // Popup widths on wide screen (scale 1.0): 620 / 640 / 680.
        compare(IslandModel.targetWidth("single", 120, 1920, 1.0), 620)
        compare(IslandModel.targetWidth("stack", 120, 1920, 1.0), 640)
        compare(IslandModel.targetWidth("open", 120, 1920, 1.0), 680)
        compare(IslandModel.targetWidth("closed", 120, 1920, 1.0), 120)
        // Scales down to narrow monitor with margin, never smaller than clock.
        compare(IslandModel.targetWidth("open", 120, 520, 1.0), 480)
        compare(IslandModel.targetWidth("single", 180, 160, 1.0), 180)

        var s = [
            IslandModel.row(entry("n4", 100, { app: "Signal" })),
            IslandModel.row(entry("n3", 90, { app: "Discord" })),
            IslandModel.row(entry("n2", 80, { app: "Spotify" })),
            IslandModel.row(entry("n1", 70, { app: "Calendar" }))
        ]
        compare(IslandModel.tailForDisplay(s, false).map(function(r) { return r.key }), ["n3", "n2", "n1"])
        compare(IslandModel.tailForDisplay(s, true).map(function(r) { return r.key }), ["n1", "n2", "n3"])
        compare(IslandModel.moreSendersLabel(s, 3), "Discord · Spotify · Calendar")

        compare(IslandModel.ageLabel(1000, 1059), "now")
        compare(IslandModel.ageLabel(1000, 1180), "3m")
        compare(IslandModel.ageLabel(1000, 8200), "2h")
        compare(IslandModel.ageLabel(0, 1000), "")

        // Expand staggers outward (0 -> 1 -> 2), collapse reverses (2 -> 1 -> 0).
        compare(IslandModel.staggerDelay(0, 3, true), 0)
        compare(IslandModel.staggerDelay(1, 3, true), IslandModel.STAGGER_IN_MS)
        compare(IslandModel.staggerDelay(2, 3, true), 2 * IslandModel.STAGGER_IN_MS)
        compare(IslandModel.staggerDelay(2, 3, false), 0)
        compare(IslandModel.staggerDelay(1, 3, false), IslandModel.STAGGER_OUT_MS)
        compare(IslandModel.staggerDelay(0, 3, false), 2 * IslandModel.STAGGER_OUT_MS)

        // Panel mode empty and single-item waterfall modes.
        compare(IslandModel.modeFor(true, 0, false, true), "empty")
        compare(IslandModel.modeFor(true, 1, true, true), "open")
        compare(IslandModel.targetWidth("empty", 120, 1920, 1.0), 420)

        // Meniscus fraction + unseen tracking.
        compare(IslandModel.meniscusFraction(0), 0)
        compare(IslandModel.meniscusFraction(3), 0.5)
        compare(IslandModel.meniscusFraction(9), 1)
        compare(IslandModel.unseenCount(s, { n4: true, n3: true }), 2)
        verify(!IslandModel.hasCriticalUnseen(s, {}))
        var critStack = [IslandModel.row(entry("c1", 200, { app: "Battery", urgency: 2 }))]
        verify(IslandModel.hasCriticalUnseen(critStack, {}))
        verify(!IslandModel.hasCriticalUnseen(critStack, { c1: true }))

        // Groupable displayEntries: 2+ from same sender collapse into a stack
        // card and unfold into individual full-width cards with fold only on lead.
        var groupedStack = [
            IslandModel.row(entry("a1", 100, { app: "Signal" })),
            IslandModel.row(entry("s3", 95, { app: "Slack", groupKey: "slack" })),
            IslandModel.row(entry("s2", 90, { app: "Slack", groupKey: "slack" })),
            IslandModel.row(entry("s1", 85, { app: "Slack", groupKey: "slack" })),
            IslandModel.row(entry("b1", 80, { app: "Calendar" }))
        ]
        var collapsed = IslandModel.displayEntries(groupedStack, {}, false)
        compare(collapsed.length, 3)
        compare(collapsed[0].kind, "card")
        compare(collapsed[1].kind, "group")
        compare(collapsed[1].groupCount, 3)
        compare(collapsed[1].item.key, "s3")
        compare(collapsed[2].kind, "card")

        var unfolded = IslandModel.displayEntries(groupedStack, { slack: true }, false)
        compare(unfolded.length, 5)
        compare(unfolded[1].kind, "card")
        compare(unfolded[1].item.key, "s3")
        verify(unfolded[1].groupExpanded)
        verify(unfolded[1].isGroupLead)
        compare(unfolded[2].kind, "card")
        compare(unfolded[2].item.key, "s2")
        verify(unfolded[2].groupExpanded)
        verify(!unfolded[2].isGroupLead)
        compare(unfolded[3].item.key, "s1")
        verify(!unfolded[3].isGroupLead)

        // Bottom bar reverses unified displayEntries so newest sits at bottom anchor.
        var bottomEntries = IslandModel.displayEntries(groupedStack, {}, true)
        compare(bottomEntries[bottomEntries.length - 1].item.key, "a1")
        compare(bottomEntries[0].item.key, "b1")
    }

    function test_old_rows_are_not_news() {
        var rows = IslandModel.parseLive(JSON.stringify([entry("n1", 100)]))
        compare(IslandModel.arrivals({}, rows, 100 + IslandModel.MAX_AGE_SECONDS + 1).show, null)
    }

    function test_removed_rows_leave_seen() {
        var rows = IslandModel.parseLive(JSON.stringify([entry("n2", 100)]))
        var result = IslandModel.arrivals({ n1: true, n2: true }, rows, 100)
        verify(!result.seen.n1)
        verify(result.seen.n2)
    }

    function test_newest_key_and_lines() {
        var rows = IslandModel.parseLive(JSON.stringify([
            entry("n1", 1, { source: "app.slack.com" }),
            entry("n2", 2, { summary: "", app: "" })
        ]))
        compare(IslandModel.newestKey(rows), "n2")
        compare(IslandModel.newestKey([]), "")
        compare(IslandModel.senderLabel(rows[0]), "app.slack.com")
        compare(IslandModel.senderLabel(rows[1]), "Notification")
        compare(IslandModel.headline(rows[1]), "Body")
        compare(IslandModel.detail(rows[1]), "")
        compare(IslandModel.detail(rows[0]), "Body")
    }

    function test_activation_needs_newest_row_and_matching_host_count() {
        var rows = IslandModel.parseLive(JSON.stringify([entry("n1", 1), entry("n2", 2)]))
        verify(IslandModel.mayActivate(rows, "n2", 2))
        verify(!IslandModel.mayActivate(rows, "n1", 2))
        verify(!IslandModel.mayActivate(rows, "n2", 3))
        verify(!IslandModel.mayActivate(rows, "n2", 1))
        verify(!IslandModel.mayActivate(rows, "n2", -1))
        verify(!IslandModel.mayActivate(rows, "", 2))
    }

    function test_hold_and_icons() {
        verify(IslandModel.holdMs(2) > IslandModel.holdMs(1))
        verify(IslandModel.holdMs(1) > IslandModel.holdMs(0))
        compare(IslandModel.iconNames({ appIcon: "firefox", app: "Google Chrome" }),
                ["firefox", "google-chrome"])
        compare(IslandModel.iconNames({ appIcon: "", app: "../../x" }), ["x"])
    }

    function test_daemon_delivery_and_store_modules_work() {
        compare(Delivery.quietReason({ app: "Slack", urgency: 1 }, true, false), "silenced")
        compare(Delivery.quietReason({ app: "omarchy-action", urgency: 0 }, true, false), "")
        compare(Delivery.quietReason({ app: "Slack", urgency: 1 }, false, true), "fullscreen")
        var stored = Store.persistable(Store.normalise({ key: "n1", app: "Slack", summary: "Hi", body: "Hello", ts: 10 }))
        compare(stored.key, "n1")
        compare(Store.parseQuiet(Store.serialiseQuiet({ dnd: true })).dnd, true)
    }
}
"""


def write_qml_stubs(base: Path) -> None:
    """Create minimal offscreen stubs for Quickshell and qs.* modules."""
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
        "pragma Singleton\nimport QtQuick\nQtObject { function iconPath(name, fb) { return '' } }\n"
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
        "  component PanelEdges: QtObject { property bool top: false; property bool bottom: false }\n"
        "  component PanelMargins: QtObject { property real top: 0; property real bottom: 0 }\n"
        "  component LayerShellProps: QtObject { property string namespace: ''; property int layer: 0; property int keyboardFocus: 0 }\n"
        "  property var screen: null\n"
        "  property color color: 'transparent'\n"
        "  property SurfaceFmt surfaceFormat: SurfaceFmt {}\n"
        "  property int exclusionMode: 0\n"
        "  property PanelEdges panelAnchors: PanelEdges {}\n"
        "  property PanelMargins margins: PanelMargins {}\n"
        "  property LayerShellProps layerShell: LayerShellProps {}\n"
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

    def test_bar_island_state_machine(self):
        bar_src = BAR.read_text()
        fns = "\n\n".join(
            extract_qml_function(bar_src, sig)
            for sig in (
                "function markInboxSeen(rows)",
                "function markKeyUnseen(key)",
                "function syncIslandPause()",
                "function setIslandExpanded(expanded)",
                "function onLocalNotificationArrived(entry)",
                "function onLocalNotificationSilentArrived(entry)",
                "function onLocalNotificationParked(key)",
                "function onLocalNotificationClosed(key)",
                "function readNotificationSnapshot(text)",
                "function openIsland(fresh, kept)",
                "function openNotificationPanel(source, targetScreen)",
                "function toggleNotificationPanel(source, targetScreen)",
                "function finishClosePanel()",
                "function updateIslandStack(rows)",
                "function closeIsland()",
                "function dismissIsland(key, keepOpen)",
                "function dismissGroup(keys)",
                "function clearAllNotifications()",
                "function setNotificationBackdropBlur(enabled)",
                "function toggleNotificationBackdropBlur()",
                "function activateIsland(key)",
                "function setIslandHovered(window, hovered)",
            )
        )
        qml = f"""
import QtQuick
import QtTest
import "{MODEL.as_uri()}" as IslandModel

Item {{
    id: root
    property bool islandEnabled: true
    property bool barHidden: false
    property bool vertical: false
    property var barConfig: ({{}})
    property var _backdropBlurOverride: undefined
    readonly property bool notificationBackdropBlur: _backdropBlurOverride !== undefined
        ? !!_backdropBlurOverride
        : !!(barConfig && barConfig.notificationBackdropBlur === true)
    property bool _backdropBlurRuleApplied: false
    property var mutatedConfigs: []
    property var shell: QtObject {{
        function mutateShellConfig(fn) {{
            var cfg = {{ bar: {{}} }}
            fn(cfg)
            root.mutatedConfigs.push(cfg)
        }}
    }}
    function syncBackdropBlurRule() {{ _backdropBlurRuleApplied = true }}
    property var islandInbox: []
    property var islandSeenKeys: ({{}})
    property var islandItem: null
    property var islandStack: []
    property bool islandExpanded: false
    property bool islandPanelMode: false
    property int islandCloseSerial: 0
    property string islandScreen: ""
    property int islandSerial: 0
    property var islandSeen: null
    property string islandActivateKey: ""
    property int islandHostCount: -1
    property var islandHovered: []
    property var invokedArgs: []
    property var dismissedKeys: []
    property var activatedKeys: []
    property int clearedCount: 0
    property bool pausedState: false

    QtObject {{
        id: notificationServiceItem
        property bool serverActive: true
        function setPaused(v) {{ root.pausedState = !!v }}
        function dismiss(key) {{
            root.dismissedKeys.push(key)
            root.onLocalNotificationClosed(key)
        }}
        function dismissKeys(keys) {{
            for (var i = 0; i < keys.length; i++) dismiss(keys[i])
        }}
        function clearAll() {{ root.clearedCount++ }}
        function activate(key) {{ root.activatedKeys.push(key) }}
    }}

    QtObject {{
        id: islandHold
        property int interval: 0
        property bool running: false
        function restart() {{ running = true }}
        function stop() {{ running = false }}
    }}

    QtObject {{
        id: islandCount
        property bool running: false
    }}

    QtObject {{
        id: utilMock
        function execArgv(argv) {{ root.invokedArgs.push(argv) }}
        function isPlainObject(v) {{ return !!v && typeof v === "object" && !Array.isArray(v) }}
    }}

    QtObject {{
        id: qsMock
        property var screens: [{{ name: "DP-1" }}]
    }}

    function focusedScreenName() {{ return "DP-1" }}

    {fns.replace("Util.", "utilMock.").replace("Quickshell.screens", "qsMock.screens")}

    TestCase {{
        name: "BarIslandStateMachine"

        function row(key, ts, summary) {{
            return {{ key: key, app: "App", source: "", appIcon: "", summary: summary || ("S " + key), body: "Body", urgency: 1, ts: ts }}
        }}

        function test_active_stack_per_key_actions_and_pause_lifecycle() {{
            notificationServiceItem.serverActive = true
            // 5 notifications arrive: none are dropped past old cap of 3.
            for (var i = 1; i <= 5; i++) root.onLocalNotificationArrived(row("k" + i, i))
            compare(root.islandStack.length, 5)
            compare(root.islandItem.key, "k5")

            // Replacing an existing key updates content and keeps unique active count at 5.
            root.onLocalNotificationArrived(row("k2", 10, "Updated k2"))
            compare(root.islandStack.length, 5)
            compare(root.islandItem.key, "k2")
            compare(root.islandItem.summary, "Updated k2")

            // Expanding pauses daemon and stops auto-dismiss timer.
            root.setIslandExpanded(true)
            verify(root.islandExpanded)
            verify(root.pausedState)
            verify(!islandHold.running)

            // Unknown key is rejected by per-key safeguard.
            root.dismissIsland("nope", true)
            compare(root.dismissedKeys.length, 0)
            root.activateIsland("nope")
            compare(root.activatedKeys.length, 0)

            // Per-card dismiss while expanded removes only that card and stays expanded.
            root.dismissIsland("k3", true)
            compare(root.dismissedKeys, ["k3"])
            compare(root.islandStack.length, 4)
            verify(root.islandExpanded)

            // Dismissing down to 1 auto-collapses expanded state (never orphaned).
            root.dismissIsland("k4", true)
            root.dismissIsland("k1", true)
            root.dismissIsland("k5", true)
            compare(root.islandStack.length, 1)
            compare(root.islandItem.key, "k2")
            verify(!root.islandExpanded)
            verify(!root.pausedState)
            verify(islandHold.running)

            // Single-card activate closes and activates exact key.
            root.activateIsland("k2")
            compare(root.activatedKeys, ["k2"])
            compare(root.islandItem, null)
            compare(root.islandStack.length, 0)
            compare(root.islandInbox.length, 0)
            verify(!root.islandExpanded)
        }}

        function test_parked_inbox_seen_vs_done_and_panel_toggle() {{
            notificationServiceItem.serverActive = true
            root.islandInbox = []
            root.islandSeenKeys = ({{}})
            root.closeIsland()
            var now = Date.now() / 1000

            // First notification arrives, then its toast times out (parked, NOT deleted).
            root.onLocalNotificationArrived(row("p1", now - 2, "First"))
            compare(root.islandInbox.length, 1)
            compare(IslandModel.unseenCount(root.islandInbox, root.islandSeenKeys), 1)
            root.closeIsland()
            // Inbox still retains p1 after transient toast closes.
            compare(root.islandInbox.length, 1)

            // Second notification arrives later -> popup immediately shows total > 1!
            root.onLocalNotificationArrived(row("p2", now, "Second"))
            compare(root.islandInbox.length, 2)
            compare(root.islandStack.length, 2)
            compare(root.islandItem.key, "p2")
            compare(IslandModel.unseenCount(root.islandInbox, root.islandSeenKeys), 2)

            // Silent DND arrival increments inbox unseen without opening a toast.
            root.closeIsland()
            root.onLocalNotificationSilentArrived(row("p3", now, "Silenced"))
            compare(root.islandInbox.length, 3)
            compare(root.islandItem, null)
            compare(IslandModel.unseenCount(root.islandInbox, root.islandSeenKeys), 3)

            // Opening waterfall panel marks items seen while keeping them in inbox.
            root.toggleNotificationPanel("keyboard", null)
            verify(root.islandPanelMode)
            verify(root.islandExpanded)
            compare(root.islandStack.length, 3)
            compare(IslandModel.unseenCount(root.islandInbox, root.islandSeenKeys), 0)

            // Toggling again requests reversed waterfall close via islandCloseSerial.
            var beforeClose = root.islandCloseSerial
            root.toggleNotificationPanel("gesture", null)
            compare(root.islandCloseSerial, beforeClose + 1)
            root.finishClosePanel()
            verify(!root.islandPanelMode)
            compare(root.islandInbox.length, 3)

            // Clear all empties inbox and notifies daemon.
            root.openNotificationPanel("badge", null)
            root.clearAllNotifications()
            compare(root.islandInbox.length, 0)
            compare(root.clearedCount, 1)
            root.finishClosePanel()

            // Summoning with 0 notifications enters empty panel mode.
            root.toggleNotificationPanel("gesture", null)
            verify(root.islandPanelMode)
            verify(!root.islandExpanded)
            compare(root.islandStack.length, 0)

            // S1: arriving into an open empty panel immediately enables
            // waterfall expansion and marks the visible arrival seen.
            root.onLocalNotificationArrived(row("p4", now + 1, "Arrived while empty open"))
            verify(root.islandPanelMode)
            verify(root.islandExpanded)
            compare(root.islandStack.length, 1)
            compare(IslandModel.unseenCount(root.islandInbox, root.islandSeenKeys), 0)

            // One-click backdrop blur toggle updates state and persists to shell.json.
            verify(!root.notificationBackdropBlur)
            root.toggleNotificationBackdropBlur()
            verify(root.notificationBackdropBlur)
            compare(root.mutatedConfigs.length, 1)
            compare(root.mutatedConfigs[0].bar.notificationBackdropBlur, true)
            root.toggleNotificationBackdropBlur()
            verify(!root.notificationBackdropBlur)
            compare(root.mutatedConfigs[1].bar.notificationBackdropBlur, false)
            root.closeIsland()
        }}

        function test_snapshot_reconciliation_and_fallback_safeguard() {{
            notificationServiceItem.serverActive = false
            root.closeIsland()
            root.islandSeen = null
            root.invokedArgs = []
            var now = Date.now() / 1000
            // First read seeds without opening.
            root.readNotificationSnapshot(JSON.stringify([row("s1", now - 1)]))
            compare(root.islandItem, null)

            // Two fresh rows arrive.
            root.readNotificationSnapshot(JSON.stringify([row("s1", now - 1), row("s2", now), row("s3", now)]))
            compare(root.islandStack.length, 2)
            compare(root.islandItem.key, "s3")
            root.setIslandExpanded(true)
            verify(root.islandExpanded)

            // Host closes s3: stack drops to [s2] and auto-collapses expanded.
            root.readNotificationSnapshot(JSON.stringify([row("s1", now - 1), row("s2", now)]))
            compare(root.islandStack.length, 1)
            compare(root.islandItem.key, "s2")
            verify(!root.islandExpanded)

            verify(islandHold.running)

            // Same snapshot both removes the old stack and delivers a new single row.
            root.readNotificationSnapshot(JSON.stringify([row("s2", now), row("s4", now)]))
            root.setIslandExpanded(true)
            root.readNotificationSnapshot(JSON.stringify([row("s5", now)]))
            compare(root.islandStack.length, 1)
            compare(root.islandItem.key, "s5")
            verify(!root.islandExpanded)
            verify(!root.pausedState)
            verify(islandHold.running)

            // Activating a non-newest key in snapshot mode does NOT invoke invokeLast.
            root.islandActivateKey = "s1"
            root.islandHostCount = 2
            root.readNotificationSnapshot(JSON.stringify([row("s1", now - 1), row("s2", now)]))
            compare(root.invokedArgs.length, 0)

            // Host closes all rows: island closes cleanly (no orphaned open state).
            root.readNotificationSnapshot(JSON.stringify([]))
            compare(root.islandItem, null)
            compare(root.islandStack.length, 0)
        }}
    }}
}}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_bar_island.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_island_qml_waterfall_layout_focus_and_bottom_bar(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            stubs = tmp / "stubs"
            write_qml_stubs(stubs)
            shutil.copy2(MODEL, tmp / "NotificationIslandModel.js")
            shutil.copy2(CARD, tmp / "NotificationIslandCard.qml")
            # Adapt C++-attached WlrLayershell properties to PanelWindow.layerShell for offscreen testing.
            island_test_src = (
                ISLAND.read_text()
                .replace("WlrLayershell.", "layerShell.")
                .replace("\n  anchors.top: !bottomBar", "\n  panelAnchors.top: !bottomBar")
                .replace("\n  anchors.bottom: bottomBar", "\n  panelAnchors.bottom: bottomBar")
            )
            (tmp / "NotificationIsland.qml").write_text(island_test_src)

            fixture = tmp / "tst_island_ui.qml"
            fixture.write_text(
                r"""
import QtQuick
import QtTest
import Quickshell.Wayland
import qs.Commons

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
        property var islandItem: null
        property var islandStack: []
        property bool islandExpanded: false
        property bool islandPanelMode: false
        property int islandCloseSerial: 0
        property bool islandDnd: false
        property bool notificationBackdropBlur: false
        property string islandScreen: "DP-1"
        property int islandSerial: 0
        property var activated: []
        property var dismissed: []
        property var hoveredWindows: []
        property int finishCloseCalls: 0
        property int clearAllCalls: 0

        function setIslandExpanded(v) {
            islandExpanded = !!v && ((islandItem !== null && islandStack.length > 1) || (islandPanelMode && islandStack.length >= 1))
        }
        function setIslandHovered(win, h) {
            hoveredWindows = hoveredWindows.filter(function(w) { return w !== win })
            if (h) hoveredWindows.push(win)
        }
        function activateIsland(key) {
            activated.push(key)
            islandPanelMode = false
            islandExpanded = false
            islandItem = null
            islandStack = []
        }
        function dismissIsland(key, keepOpen) {
            dismissed.push({ key: key, keepOpen: !!keepOpen })
            if (!keepOpen) {
                islandPanelMode = false
                islandExpanded = false
                islandItem = null
                islandStack = []
                return
            }
            islandStack = islandStack.filter(function(e) { return e.key !== key })
            if (islandStack.length === 0) {
                islandItem = null
                islandExpanded = false
            } else {
                islandItem = islandStack[0]
                if (islandStack.length <= 1 && !islandPanelMode) islandExpanded = false
            }
        }
        function dismissGroup(keys) {
            for (var i = 0; i < keys.length; i++) dismissIsland(keys[i], true)
        }
        function clearAllNotifications() {
            clearAllCalls++
            islandStack = []
            islandItem = null
            islandCloseSerial++
        }
        function toggleDnd() { islandDnd = !islandDnd }
        function toggleNotificationBackdropBlur() { notificationBackdropBlur = !notificationBackdropBlur }
        function finishClosePanel() {
            finishCloseCalls++
            islandPanelMode = false
            islandExpanded = false
            islandItem = null
            islandStack = []
        }
    }

    NotificationIsland {
        id: island
        bar: mockBar
        anchorItem: anchorPill
        screenName: "DP-1"
        screenHeight: 900
    }

    // Second screen instance to verify no cross-monitor state clobbering.
    NotificationIsland {
        id: otherScreenIsland
        bar: mockBar
        anchorItem: anchorPill
        screenName: "HDMI-A-1"
        screenHeight: 900
    }

    TestCase {
        name: "NotificationIslandUI"
        when: windowShown

        function item(key, app, summary, body, urgency) {
            return {
                key: key, app: app, source: "", appIcon: "",
                summary: summary, body: body, urgency: urgency || 1, ts: Date.now() / 1000
            }
        }

        function test_single_stack_expand_escape_scroll_and_bottom_bar() {
            // Closed: never grabs keyboard focus.
            compare(island.mode, "closed")
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)

            // Single notification: 620px popup width, no keyboard grab.
            var n1 = item("k1", "Signal", "Maya Chen", "Meet me at the east gate?", 1)
            mockBar.islandStack = [n1]
            mockBar.islandItem = n1
            mockBar.islandSerial++
            wait(20)
            verify(island.open)
            compare(island.mode, "single")
            compare(island.layoutWidth, 620)
            compare(island.behind, 0)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)

            // Click safeguard: click before 400ms arm delay must not activate.
            mouseClick(island, island.width / 2, 30, Qt.LeftButton)
            compare(mockBar.activated.length, 0)

            // After arm delay, single-mode left click activates k1.
            wait(420)
            mouseClick(island, island.width / 2, 30, Qt.LeftButton)
            compare(mockBar.activated, ["k1"])
            mockBar.activated = []

            // Stack of 5 notifications: 640px width, 2 peeking cards, +4 more.
            var stack5 = [
                item("k5", "Calendar", "Launch briefing", "21:00-21:15 in Studio B with extra wrapping detail for readability.", 2),
                item("k4", "Spotify", "Space Oddity", "David Bowie", 1),
                item("k3", "Discord", "Launch window moved", "High winds delayed liftoff by 25 minutes.", 1),
                item("k2", "GitHub", "PR approved", "Ready to merge", 1),
                n1
            ]
            mockBar.islandStack = stack5
            mockBar.islandItem = stack5[0]
            mockBar.islandSerial++
            wait(440)
            compare(island.mode, "stack")
            compare(island.layoutWidth, 640)
            compare(island.stackCount, 5)
            compare(island.moreCount, 4)
            compare(island.behind, 2)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)

            // Left click anywhere on stacked popup expands rather than activating.
            mouseClick(island, island.width / 2, 30, Qt.LeftButton)
            wait(20)
            compare(mockBar.activated.length, 0)
            compare(island.mode, "open")
            compare(island.layoutWidth, 680)
            compare(island.tailCount, 4)
            verify(island.waterfallVisible)
            verify(island.layerShell.keyboardFocus !== WlrKeyboardFocus.None)
            // Other screen must remain closed and non-interfering.
            verify(!otherScreenIsland.open)
            compare(otherScreenIsland.layerShell.keyboardFocus, WlrKeyboardFocus.None)

            // Focus settles to OnDemand after prime interval.
            wait(100)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.OnDemand)

            // Right-clicking lead card while expanded dismisses only k5 and stays open.
            wait(200)
            mouseClick(island, island.width / 2, 30, Qt.RightButton)
            wait(20)
            compare(mockBar.dismissed.length, 1)
            compare(mockBar.dismissed[0].key, "k5")
            verify(mockBar.dismissed[0].keepOpen)
            compare(island.stackCount, 4)
            compare(island.mode, "open")

            // Escape collapses back to compact stack and releases keyboard focus.
            keyClick(Qt.Key_Escape)
            wait(20)
            compare(island.mode, "stack")
            verify(!mockBar.islandExpanded)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)

            // Narrow screen scales Popup widths down cleanly.
            barParent.width = 420
            wait(10)
            compare(island.layoutWidth, 380)
            verify(island.compactLayout)
            barParent.width = 1920
            wait(10)

            // Long stack (15 cards) on 600px screen is bounded and scrollable.
            island.screenHeight = 600
            var longStack = []
            for (var i = 15; i >= 1; i--)
                longStack.push(item("m" + i, "App" + i, "Summary " + i, "Body text for item " + i, 1))
            mockBar.islandStack = longStack
            mockBar.islandItem = longStack[0]
            mockBar.islandSerial++
            island.expandWaterfall()
            wait(30)
            compare(island.stackCount, 15)
            verify(island.tailScrollable)
            verify(island.implicitHeight <= 600)

            // Bottom bar reverses tail display so 2nd-newest stays next to bottom anchor.
            mockBar.position = "bottom"
            wait(20)
            compare(island.tailItems[island.tailItems.length - 1].key, "m14")
            compare(island.tailItems[0].key, "m1")

            // Hiding bar clears expanded and hover cleanly (no orphaned state).
            mockBar.barHidden = true
            wait(20)
            verify(!island.open)
            verify(!mockBar.islandExpanded)
            compare(mockBar.hoveredWindows.length, 0)
            compare(island.layerShell.keyboardFocus, WlrKeyboardFocus.None)

            // Reset for panel mode: grouping, equi-width, unpinned scroll,
            // empty state, and reversed waterfall closing.
            mockBar.barHidden = false
            mockBar.position = "top"
            island.screenHeight = 900
            var grouped = [
                item("g0", "Signal", "Maya", "Top card", 1),
                item("g1", "Slack", "#design", "First Slack", 1),
                item("g2", "Slack", "#design", "Second Slack", 1),
                item("g3", "Slack", "#eng", "Third Slack", 1),
                item("g4", "Calendar", "Sync", "Meeting soon", 1)
            ]
            mockBar.islandStack = grouped
            mockBar.islandItem = grouped[0]
            mockBar.islandPanelMode = true
            mockBar.islandExpanded = true
            mockBar.islandSerial++
            wait(40)
            verify(island.open)
            verify(island.expanded)
            verify(island.useUnifiedScroll)
            // Collapsed Slack group -> 3 display entries (Signal, Slack stack, Calendar).
            compare(island.entryCount, 3)
            compare(island.displayEntries[1].kind, "group")
            compare(island.displayEntries[1].groupCount, 3)

            // Verify every waterfall card (including 0-line, multi-line, and
            // collapsed group) is equi-width AND uniform-thickness, with zero
            // pill swap and zero delegate recreation when removing a card.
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
            var wfFlick = findChildByProp(island, "objectName", "waterfallFlick")
            verify(wfFlick !== null)
            var surfaces = findAllByProp(wfFlick, "objectName", "waterfallCardSurface", [])
            compare(surfaces.length, 3)
            for (var c = 0; c < surfaces.length; c++) {
                compare(Math.round(surfaces[c].width), Math.round(island.expandedWidth))
                compare(Math.round(surfaces[c].height), Math.round(island.uniformCardHeight))
            }

            // Expand Slack group -> 5 individual equi-width, uniform-thickness cards.
            island.toggleGroup(island.displayEntries[1].groupId)
            wait(20)
            compare(island.entryCount, 5)
            compare(island.displayEntries[1].kind, "card")
            compare(island.displayEntries[2].kind, "card")
            compare(island.displayEntries[3].kind, "card")
            verify(island.displayEntries[1].isGroupLead)
            verify(!island.displayEntries[2].isGroupLead)
            var expandedSurfaces = findAllByProp(wfFlick, "objectName", "waterfallCardSurface", [])
            compare(expandedSurfaces.length, 5)
            for (var e = 0; e < expandedSurfaces.length; e++) {
                compare(Math.round(expandedSurfaces[e].width), Math.round(island.expandedWidth))
                compare(Math.round(expandedSurfaces[e].height), Math.round(island.uniformCardHeight))
            }

            // Verify equal thickness even across 0-line vs very long 4-line bodies,
            // and verify dismissing one card does NOT recreate surviving delegates.
            var varied = [
                item("v0", "Signal", "No body title", "", 1),
                item("v1", "GitHub", "Short body", "One line", 1),
                item("v2", "Email", "Long body", "Line one with lots of detail that wraps across multiple lines inside the notification card and should cleanly elide without ever making this card taller than its siblings in the waterfall.", 1),
                item("v3", "Calendar", "Standup", "Starts in 5 minutes", 1)
            ]
            mockBar.islandStack = varied
            mockBar.islandItem = varied[0]
            wait(40)
            var variedSurfaces = findAllByProp(wfFlick, "objectName", "waterfallCardSurface", [])
            compare(variedSurfaces.length, 4)
            for (var v = 0; v < variedSurfaces.length; v++) {
                compare(Math.round(variedSurfaces[v].height), Math.round(island.uniformCardHeight))
                compare(Math.round(variedSurfaces[v].width), Math.round(island.expandedWidth))
            }
            var createsBeforeRemove = island.delegateCreateCount
            island.dismissEntry(island.displayEntries[1])
            wait(20)
            compare(island.entryCount, 3)
            compare(island.delegateCreateCount, createsBeforeRemove)

            // Two-finger horizontal swipe-to-dismiss tested via REAL Qt horizontal
            // wheel events (mouseWheel):
            // - S1: purely horizontal wheel events (yDelta=0) reach WheelHandler.
            // - S2: incremental swipes starting near the trailing edge (x=12)
            //   still reach the original card after it translates past the pointer.
            // - S3: sustained horizontal momentum lasting >500ms never dismisses
            //   the next card that glides up beneath the pointer; after the
            //   gesture ends (>260ms silence), a new swipe dismisses it cleanly.
            var wfHit = findChildByProp(island, "objectName", "waterfallHitArea")
            verify(wfHit !== null)
            var swipeDelegates = findAllByProp(wfFlick, "objectName", "waterfallCardDelegate", [])
            compare(swipeDelegates.length, 3)

            // Sub-threshold real horizontal wheel event does NOT dismiss and snaps back.
            mouseWheel(wfHit, wfHit.width / 2, 40, 80, 0)
            wait(20)
            compare(island.entryCount, 3)
            verify(swipeDelegates[0].swipeX > 0)
            wait(300)
            compare(swipeDelegates[0].swipeX, 0)
            compare(island.entryCount, 3)

            // S1 + S2: incremental purely horizontal swipe right starting near the
            // trailing left edge (x = 12). Each +80 angleDelta -> +36px swipeX, so
            // step 1 moves the card right past x = 12; stationary handler retains
            // the target so 4 steps (144px >= 110px) dismiss card #0 cleanly.
            mouseWheel(wfHit, 12, 40, 80, 0)
            mouseWheel(wfHit, 12, 40, 80, 0)
            mouseWheel(wfHit, 12, 40, 80, 0)
            mouseWheel(wfHit, 12, 40, 80, 0)
            wait(20)
            compare(island.entryCount, 2)

            // S3: sustained horizontal kinetic momentum every 100ms for 600ms
            // (> old 320ms cutoff) must NOT dismiss the next card under cursor.
            for (var km = 0; km < 6; km++) {
                wait(100)
                mouseWheel(wfHit, wfHit.width / 2, 40, 260, 0)
            }
            wait(20)
            compare(island.entryCount, 2)

            // Once horizontal gesture stops (>260ms silence), a fresh right-to-left
            // swipe (-dx) dismisses the next card cleanly.
            wait(300)
            mouseWheel(wfHit, wfHit.width - 12, 40, -160, 0)
            mouseWheel(wfHit, wfHit.width - 12, 40, -160, 0)
            wait(20)
            compare(island.entryCount, 1)

            // Phase-aware regression test (S3): two separate touchpad gestures
            // (zero-delta ScrollBegin -> ScrollUpdate -> zero-delta ScrollEnd)
            // started <20ms apart must dismiss BOTH cards (leaving 1, not 2),
            // while ScrollMomentum after ScrollEnd must NEVER dismiss the next.
            wait(300)
            var phasedStack = [
                item("ph0", "Signal", "One", "First", 1),
                item("ph1", "GitHub", "Two", "Second", 1),
                item("ph2", "Email", "Three", "Third", 1)
            ]
            mockBar.islandStack = phasedStack
            mockBar.islandItem = phasedStack[0]
            wait(40)
            compare(island.entryCount, 3)

            function sendPhasedWheel(phase, dx, dy, x, y) {
                var ev = {
                    phase: phase,
                    x: x, y: y,
                    pixelDelta: Qt.point(dx, dy),
                    angleDelta: Qt.point(0, 0),
                    accepted: false
                }
                island.handleWaterfallWheel(ev)
                return ev
            }
            // Gesture 1: zero-delta ScrollBegin -> ScrollUpdate dismisses ph0 -> ScrollEnd + momentum
            var b1 = sendPhasedWheel(Qt.ScrollBegin, 0, 0, 20, 40)
            verify(!b1.accepted)
            var u1 = sendPhasedWheel(Qt.ScrollUpdate, 140, 0, 20, 40)
            verify(u1.accepted)
            compare(island.entryCount, 2)
            sendPhasedWheel(Qt.ScrollEnd, 0, 0, 20, 40)
            // Momentum after Gesture 1 must NOT dismiss ph1.
            sendPhasedWheel(Qt.ScrollMomentum, 160, 0, 20, 40)
            sendPhasedWheel(Qt.ScrollMomentum, 160, 0, 20, 40)
            compare(island.entryCount, 2)
            // Immediately (<20ms later, no idle wait!) Gesture 2 begins with zero-delta ScrollBegin.
            wait(15)
            sendPhasedWheel(Qt.ScrollBegin, 0, 0, 20, 40)
            sendPhasedWheel(Qt.ScrollUpdate, 140, 0, 20, 40)
            sendPhasedWheel(Qt.ScrollEnd, 0, 0, 20, 40)
            compare(island.entryCount, 1)

            // Also verify zero-delta real QWheelEvent delivery reaches MouseArea (waterfallSwipeArea)
            // by checking that a real horizontal swipe still works immediately after vertical wheel.
            wait(300)
            mouseWheel(wfHit, wfHit.width / 2, 40, 0, -120)
            wait(10)
            compare(island.entryCount, 1)

            // Restore grouped stack and test swiping a collapsed group via real
            // horizontal wheel events dismisses the whole group cleanly.
            wait(300)
            mockBar.islandStack = grouped
            mockBar.islandItem = grouped[0]
            island.collapseAllGroups()
            wait(40)
            compare(island.entryCount, 3)
            var groupY = Math.round(island.uniformCardHeight + island.cardGap + island.uniformCardHeight / 2)
            mouseWheel(wfHit, wfHit.width / 2, groupY, -280, 0)
            wait(20)
            // All 3 Slack items removed, leaving Signal + Calendar (2 cards).
            compare(island.entryCount, 2)
            wait(300)

            // Restore grouped stack expanded for scroll + keyboard + dock checks.
            mockBar.islandStack = grouped
            mockBar.islandItem = grouped[0]
            island.collapseAllGroups()
            wait(20)
            island.toggleGroup(island.displayEntries[1].groupId)
            wait(20)
            compare(island.entryCount, 5)

            // Verify unpinned scroll: card #0 lives inside waterfallFlick and
            // scrolls up cleanly when contentY advances on a bounded screen.
            island.screenHeight = 320
            wait(20)
            verify(island.waterfallScrollable)
            wfFlick.contentY = 80
            compare(wfFlick.contentY, 80)

            // S2: keyboard j/k navigation scrolls the focused card into view.
            wfFlick.contentY = 0
            for (var step = 0; step < 5; step++) keyClick(Qt.Key_J)
            wait(20)
            compare(island.focusedIndex, 4)
            verify(wfFlick.contentY > 0)
            for (var back = 0; back < 4; back++) keyClick(Qt.Key_K)
            wait(20)
            compare(island.focusedIndex, 0)
            compare(wfFlick.contentY, 0)

            island.screenHeight = 900
            wait(20)

            // Dock DND and Blur buttons must be directly clickable when waterfall is open.
            var dockDnd = findChildByProp(island, "objectName", "dockDndBtn")
            var dockBlur = findChildByProp(island, "objectName", "dockBlurBtn")
            verify(dockDnd !== null && dockBlur !== null)
            verify(!mockBar.islandDnd)
            verify(!mockBar.notificationBackdropBlur)
            mouseClick(dockDnd, dockDnd.width / 2, dockDnd.height / 2, Qt.LeftButton)
            verify(mockBar.islandDnd)
            mouseClick(dockBlur, dockBlur.width / 2, dockBlur.height / 2, Qt.LeftButton)
            verify(mockBar.notificationBackdropBlur)
            mockBar.islandDnd = false
            mockBar.notificationBackdropBlur = false

            // First Esc folds the expanded group before closing the panel.
            keyClick(Qt.Key_Escape)
            wait(20)
            compare(island.entryCount, 3)
            verify(island.open)

            // Second Esc runs reversed waterfall close and calls finishClosePanel().
            keyClick(Qt.Key_Escape)
            wait(80)
            verify(!island.open)
            verify(mockBar.finishCloseCalls >= 1)

            // With animations enabled, reversed waterfall keeps open=true during
            // reverse cascade before morphing card #0 back into the clock island.
            Style.reduceMotion = false
            mockBar.islandStack = grouped
            mockBar.islandItem = grouped[0]
            mockBar.islandPanelMode = true
            mockBar.islandExpanded = true
            mockBar.islandSerial++
            wait(520)
            verify(island.open)
            verify(island.useUnifiedScroll)
            island.beginReverseWaterfallClose()
            verify(island.closingWaterfall)
            verify(island.open)
            verify(island.waterfallVisible)
            wait(820)
            verify(!island.open)
            verify(!island.closingWaterfall)
            verify(!island.mapped)
            Style.reduceMotion = true

            // Clicking a sole collapsed group card (e.g. 2 omasnap items) must
            // expand it into 2 individual cards.
            var soleGroup = [
                item("o2", "omasnap", "Screenshot saved", "773x150", 1),
                item("o1", "omasnap", "Screenshot saved", "459x84", 1)
            ]
            mockBar.islandStack = soleGroup
            mockBar.islandItem = soleGroup[0]
            mockBar.islandPanelMode = true
            mockBar.islandExpanded = true
            mockBar.islandSerial++
            wait(450)
            compare(island.entryCount, 1)
            compare(island.displayEntries[0].kind, "group")
            mouseClick(island, island.width / 2, 40, Qt.LeftButton)
            wait(40)
            compare(island.entryCount, 2)
            compare(island.displayEntries[0].kind, "card")
            compare(island.displayEntries[1].kind, "card")
            keyClick(Qt.Key_Escape)
            wait(20)
            keyClick(Qt.Key_Escape)
            wait(80)

            // Empty panel summon opens compact 420px pill; DND & Blur buttons clickable + 'b' key works.
            mockBar.islandStack = []
            mockBar.islandItem = null
            mockBar.islandPanelMode = true
            mockBar.islandExpanded = false
            mockBar.islandSerial++
            wait(40)
            verify(island.open)
            compare(island.mode, "empty")
            compare(island.layoutWidth, 420)
            var emptyDnd = findChildByProp(island, "objectName", "emptyDndBtn")
            var emptyBlur = findChildByProp(island, "objectName", "emptyBlurBtn")
            verify(emptyDnd !== null && emptyBlur !== null)
            verify(!mockBar.islandDnd)
            verify(!mockBar.notificationBackdropBlur)
            mouseClick(emptyDnd, emptyDnd.width / 2, emptyDnd.height / 2, Qt.LeftButton)
            verify(mockBar.islandDnd)
            mouseClick(emptyBlur, emptyBlur.width / 2, emptyBlur.height / 2, Qt.LeftButton)
            verify(mockBar.notificationBackdropBlur)
            keyClick(Qt.Key_B)
            verify(!mockBar.notificationBackdropBlur)
            keyClick(Qt.Key_Escape)
            wait(80)
            verify(!island.open)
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

    def test_every_island_text_is_plain(self):
        for path in (ISLAND, CARD):
            source = path.read_text()
            blocks = re.findall(r"\bText \{(.*?)\n\s*\}", source, re.S)
            self.assertGreater(len(blocks), 0, path.name)
            for block in blocks:
                self.assertIn("textFormat: Text.PlainText", block, path.name)

    def test_headless_daemon_has_no_toast_window_and_is_gated_on_disabled_host(self):
        daemon = DAEMON.read_text()
        service = SERVICE.read_text()
        backdrop = BACKDROP.read_text()
        bar_src = BAR.read_text()
        self.assertNotIn("PanelWindow", daemon)
        self.assertIn("NotificationServer", daemon)
        self.assertIn("function keyboard(): string", daemon)
        self.assertIn("function toggle(): string", daemon)
        self.assertIn("dicey-bar-notification-backdrop", backdrop)
        # Island must sit on Overlay above NotificationBackdrop (Top) so the
        # full-screen backdrop never steals clicks or blurs the island itself.
        self.assertIn("WlrLayershell.layer: WlrLayer.Top", backdrop)
        self.assertIn("WlrLayershell.layer: WlrLayer.Overlay", ISLAND.read_text())
        self.assertIn("Toggle notification waterfall", bar_src)
        self.assertIn("releaseNotificationShortcuts", bar_src)
        # S1: gesture ownership must verify exact "ok" reply from hyprctl eval,
        # never assuming pcall catches Hyprland's non-throwing configError.
        self.assertIn(r'[[ $gesture_out == \"ok\" ]]', bar_src)
        self.assertNotIn("local ok = pcall(function() hl.gesture", bar_src)
        # S2: shortcut registration must defer until hostReady and serialize
        # via detached flock + monotonic sequence (never killed mid-registration).
        sync_block = extract_qml_function(bar_src, "function syncNotificationShortcuts()")
        run_block = extract_qml_function(bar_src, "function _runNotificationShortcutSync(want)")
        self.assertIn("if (!hostReady) return", sync_block)
        self.assertIn("flock -x 9", run_block)
        self.assertIn("Util.execArgv", run_block)
        self.assertIn("hostNotificationsDisabled", service)
        self.assertIn("applyingShellConfig", service)
        self.assertIn("bar.notificationService", DND.read_text())

    def test_runtime_shortcuts_flock_serializes_unload_during_registration(self):
        """Running release concurrently while registration is in flight—or
        scheduled before an older registration—must never leak shortcuts or
        delete pre-existing user gestures."""
        bar_src = BAR.read_text()
        idx = bar_src.index('"dicey-notif-shortcuts-sync"')
        start = bar_src.rindex('"bash", "-c",', 0, idx)
        chunk = bar_src[start:idx]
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
            import json, time

            # Case 1: Unload starts mid-registration (after hl.bind, before own_bind=true).
            state_file.write_text('{"bind_super_n":false,"own_bind":false,"gesture_up":false,"own_gesture":false}')
            p_on = subprocess.Popen(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100001", "1"], env=env)
            time.sleep(0.05)
            p_off = subprocess.Popen(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100002", "0"], env=env)
            self.assertEqual(p_on.wait(timeout=5), 0)
            self.assertEqual(p_off.wait(timeout=5), 0)
            final = json.loads(state_file.read_text())
            self.assertFalse(final["bind_super_n"], "SUPER+N leaked after unload during registration")
            self.assertFalse(final["gesture_up"], "4-finger UP leaked after unload during registration")

            # Case 2: Out-of-order scheduling (newer release runs before stale enable).
            state_file.write_text('{"bind_super_n":false,"own_bind":false,"gesture_up":false,"own_gesture":false}')
            env["FAKE_BIND_DELAY"] = "0"
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200002", "0"], env=env, check=True)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200001", "1"], env=env, check=True)
            final_ooo = json.loads(state_file.read_text())
            self.assertFalse(final_ooo["bind_super_n"], "Stale enable recreated SUPER+N after newer release")
            self.assertFalse(final_ooo["gesture_up"], "Stale enable recreated 4-finger UP after newer release")

            # Case 3: Pre-existing user 4-finger UP gesture is never deleted on unload.
            state_file.write_text('{"bind_super_n":false,"own_bind":false,"gesture_up":true,"own_gesture":false}')
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300001", "1"], env=env, check=True)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300002", "0"], env=env, check=True)
            final2 = json.loads(state_file.read_text())
            self.assertTrue(final2["gesture_up"], "Pre-existing user 4-finger UP gesture was deleted")
            self.assertFalse(final2["bind_super_n"])

    def test_backdrop_blur_flock_saves_elevates_and_restores_hyprland_blur(self):
        """Enabling backdrop blur while the panel is open elevates Hyprland to
        3-pass frosted glass without downgrading stronger user settings, and
        closing restores exact originals even under out-of-order scheduling."""
        bar_src = BAR.read_text()
        idx = bar_src.index('"dicey-notif-blur-sync"')
        start = bar_src.rindex('"bash", "-c",', 0, idx)
        chunk = bar_src[start:idx]
        parts = re.findall(r'"((?:[^"\\]|\\.)*)"', chunk)[2:]
        sync_script = "".join(bytes(p, "utf-8").decode("unicode_escape") for p in parts)

        import json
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
                "if 'hl.layer_rule' in expr:\n"
                "    if not st['saved']:\n"
                "        st['saved'] = dict(st['blur'])\n"
                "    s = st['saved']\n"
                "    st['blur'] = {\n"
                "        'enabled': True,\n"
                "        'size': max(s['size'], 10),\n"
                "        'passes': max(s['passes'], 3),\n"
                "        'vibrancy': max(s['vibrancy'], 0.22),\n"
                "        'brightness': min(s['brightness'], 0.84),\n"
                "        'noise': max(s['noise'], 0.015),\n"
                "        'new_optimizations': True,\n"
                "        'xray': False,\n"
                "    }\n"
                "    st['rule'] = True\n"
                "    json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
                "elif '_G._dicey_saved_blur = nil' in expr:\n"
                "    if st['saved']:\n"
                "        st['blur'] = dict(st['saved'])\n"
                "        st['saved'] = None\n"
                "        json.dump(st, open(sf, 'w'))\n"
                "    print('ok')\n"
            )
            fake_hyprctl.chmod(0o755)
            env = {
                **os.environ,
                "PATH": f"{fake_bin}:{os.environ.get('PATH', '')}",
                "FAKE_BLUR_STATE": str(state_file),
            }

            # Case 1: Disabled default blur elevates to 3-pass and restores cleanly.
            default_blur = {
                "enabled": False, "size": 8, "passes": 1, "vibrancy": 0.17,
                "brightness": 1.0, "noise": 0.0117, "new_optimizations": True, "xray": False,
            }
            state_file.write_text(json.dumps({"blur": default_blur, "saved": None, "rule": False}))
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100001", "1"], env=env, check=True)
            mid = json.loads(state_file.read_text())
            self.assertTrue(mid["blur"]["enabled"])
            self.assertEqual(mid["blur"]["passes"], 3)
            self.assertEqual(mid["blur"]["size"], 10)
            self.assertTrue(mid["rule"])
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "100002", "0"], env=env, check=True)
            restored = json.loads(state_file.read_text())
            self.assertEqual(restored["blur"], default_blur)
            self.assertIsNone(restored["saved"])

            # Case 2: Stronger user blur is preserved (never downgraded) and restored.
            strong_blur = {
                "enabled": True, "size": 14, "passes": 4, "vibrancy": 0.35,
                "brightness": 0.78, "noise": 0.02, "new_optimizations": True, "xray": True,
            }
            state_file.write_text(json.dumps({"blur": strong_blur, "saved": None, "rule": False}))
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200001", "1"], env=env, check=True)
            mid2 = json.loads(state_file.read_text())
            self.assertEqual(mid2["blur"]["passes"], 4)
            self.assertEqual(mid2["blur"]["size"], 14)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "200002", "0"], env=env, check=True)
            self.assertEqual(json.loads(state_file.read_text())["blur"], strong_blur)

            # Case 3: Stale enable arriving after newer close is dropped.
            state_file.write_text(json.dumps({"blur": default_blur, "saved": None, "rule": False}))
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300002", "0"], env=env, check=True)
            subprocess.run(["bash", "-c", sync_script, "sync", str(lock_file), str(seq_file), "300001", "1"], env=env, check=True)
            self.assertEqual(json.loads(state_file.read_text())["blur"], default_blur)

    def test_service_applies_full_config_before_reconciling_and_reconciles_after_cooldown(self):
        service = SERVICE.read_text()
        # N1: shellConfigLoaded must not arm reconciliation before both flags update.
        apply_block = re.search(r"function applyShellConfig\(raw\) \{.*?\n  \}", service, re.S)
        self.assertIsNotNone(apply_block)
        body = apply_block.group(0)
        self.assertLess(body.index("applyingShellConfig = true"), body.index("barSelectedInConfig ="))
        self.assertLess(body.index("hostNotificationsDisabled ="), body.index("applyingShellConfig = false"))
        self.assertLess(body.index("applyingShellConfig = false"), body.index("syncHostNotifications()"))
        # N2: cooldown expiry must reconcile any state change queued while in flight.
        cooldown_block = re.search(r"id: manageCooldown.*?\n  \}", service, re.S)
        self.assertIsNotNone(cooldown_block)
        self.assertIn("service.syncHostNotifications()", cooldown_block.group(0))


if __name__ == "__main__":
    unittest.main()
