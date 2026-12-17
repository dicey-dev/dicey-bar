"""Run the notification island model and headless daemon helpers through Qt's JS engine."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / "NotificationIslandModel.js"
ISLAND = ROOT / "NotificationIsland.qml"
SERVICE = ROOT / "notifications" / "NotificationService.qml"
DAEMON = ROOT / "notifications" / "NotificationDaemon.qml"
DND = ROOT / "indicators" / "Dnd.qml"
DELIVERY = ROOT / "notifications" / "Delivery.js"
STORE = ROOT / "notifications" / "Store.js"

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

    function test_stack_puts_newest_on_top_and_is_bounded() {
        function keys(stack) { return stack.map(function(r) { return r.key }) }
        var rows = IslandModel.parseLive(JSON.stringify([entry("n1", 1), entry("n2", 2), entry("n3", 3),
                                                         entry("n4", 4)]))
        var stack = IslandModel.stacked([], [rows[0]])
        compare(keys(stack), ["n1"])
        stack = IslandModel.stacked(stack, [rows[1], rows[2]])
        compare(keys(stack), ["n3", "n2", "n1"])
        // Bounded: the oldest card drops off the bottom.
        stack = IslandModel.stacked(stack, [rows[3]])
        compare(keys(stack), ["n4", "n3", "n2"])
        compare(stack.length, IslandModel.MAX_STACK)
        // A key already in the stack is not shown twice.
        compare(keys(IslandModel.stacked(stack, [rows[3]])), ["n4", "n3", "n2"])
        compare(IslandModel.stacked(null, null).length, 0)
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
        // A newer row, or a toast the snapshot does not hold (transient), or a
        // held/leaving row the host does not count: the click only closes.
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

    def test_every_island_text_is_plain(self):
        source = ISLAND.read_text()
        blocks = re.findall(r"\bText \{(.*?)\n\s*\}", source, re.S)
        self.assertGreater(len(blocks), 0)
        for block in blocks:
            self.assertIn("textFormat: Text.PlainText", block)

    def test_headless_daemon_has_no_toast_window_and_is_gated_on_disabled_host(self):
        daemon = DAEMON.read_text()
        service = SERVICE.read_text()
        self.assertNotIn("PanelWindow", daemon)
        self.assertIn("NotificationServer", daemon)
        self.assertIn("hostNotificationsDisabled", service)
        self.assertIn("applyingShellConfig", service)
        self.assertIn("bar.notificationService", DND.read_text())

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
