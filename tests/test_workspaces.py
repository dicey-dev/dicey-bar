"""Verify the B3 workspace switcher: bar wiring, slot ids and tile styles."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BAR = ROOT / "Bar.qml"
WIDGET = ROOT / "widgets" / "Workspaces.qml"
MODEL = ROOT / "widgets" / "WorkspacesModel.js"


def run_qml_test(qml: str, name: str):
    with tempfile.TemporaryDirectory() as directory:
        fixture = Path(directory) / f"tst_{name}.qml"
        fixture.write_text(qml.replace("MODEL", MODEL.as_uri()))
        return subprocess.run(
            ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
            env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
            capture_output=True, text=True,
        )


IDS_QML = r"""
import QtQuick
import QtTest
import "MODEL" as Model

TestCase {
    name: "WorkspaceIds"

    function test_empty_monitor_still_shows_all_ten_slots() {
        compare(Model.workspaceIds(0, 10, [], "eDP-1"), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
        compare(Model.workspaceIds(1, 10, [], "HDMI-A-1"), [11, 12, 13, 14, 15, 16, 17, 18, 19, 20])
        compare(Model.workspaceIds(4, 10, [], "HDMI-A-1").length, 10)
    }

    function test_own_workspaces_never_add_or_reorder_slots() {
        var list = [{ id: 7, monitor: "eDP-1" }, { id: 2, monitor: "eDP-1" }, { id: 10, monitor: "eDP-1" }]
        compare(Model.workspaceIds(0, 10, list, "eDP-1"), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    }

    function test_guests_follow_own_slots_sorted() {
        var list = [
            { id: 3, monitor: "eDP-1" },
            { id: 23, monitor: "eDP-1" },
            { id: 12, monitor: "eDP-1" },
            { id: 15, monitor: "DP-3" },
            { id: 23, monitor: "eDP-1" },
            { id: -98, monitor: "eDP-1" }
        ]
        compare(Model.workspaceIds(0, 10, list, "eDP-1"), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 23])
    }

    function test_workspaces_on_other_monitors_are_not_guests() {
        var list = [{ id: 1, monitor: "eDP-1" }, { id: 21, monitor: "DP-3" }]
        compare(Model.workspaceIds(1, 10, list, "HDMI-A-1"), [11, 12, 13, 14, 15, 16, 17, 18, 19, 20])
        compare(Model.workspaceIds(0, 10, [{ id: 21, monitor: "" }], ""), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    }

    function test_slot_labels_are_one_to_nine_then_zero() {
        var labels = []
        for (var id = 1; id <= 10; id++) labels.push(Model.label(id, 10))
        compare(labels, ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
        compare(Model.label(11, 10), "1")
        compare(Model.label(20, 10), "0")
        compare(Model.label(40, 10), "0")
        compare(Model.blockOf(20, 10), 1)
        compare(Model.blockOf(21, 10), 2)
        compare(Model.slotOf(37, 10), 7)
    }

    function test_invalid_ids_have_no_label() {
        compare(Model.label(0, 10), "")
        compare(Model.label(-1, 10), "")
    }
}
"""

STYLE_QML = r"""
import QtQuick
import QtTest
import "MODEL" as Model

TestCase {
    name: "WorkspaceTileStyle"

    readonly property color fg: "#e0def4"
    readonly property color ac: "#c4a7e7"

    function rgba(base, alpha) { return Qt.rgba(base.r, base.g, base.b, alpha) }

    function sameColor(actual, expected, what) {
        var a = Qt.color(actual), e = Qt.color(expected)
        verify(Math.abs(a.r - e.r) < 0.002 && Math.abs(a.g - e.g) < 0.002
            && Math.abs(a.b - e.b) < 0.002 && Math.abs(a.a - e.a) < 0.002,
            what + ": " + a + " != " + e)
    }

    function test_focused_is_frosted_accent_with_crisp_frame() {
        var rest = Model.tileStyle(fg, ac, true, false, false)
        sameColor(rest.fill, rgba(ac, 0.26), "focused fill")
        sameColor(rest.borderColor, ac, "focused border")
        sameColor(rest.textColor, fg, "focused numeral")
        compare(rest.bold, true)
        compare(rest.highlight, true)

        var hover = Model.tileStyle(fg, ac, true, true, true)
        sameColor(hover.fill, rgba(ac, 0.33), "focused hover fill")
        sameColor(hover.borderColor, ac, "focused hover border")
        compare(hover.bold, true)
    }

    function test_occupied_is_hairline_wash() {
        var rest = Model.tileStyle(fg, ac, false, true, false)
        sameColor(rest.fill, rgba(fg, 0.035), "occupied fill")
        sameColor(rest.borderColor, rgba(fg, 0.24), "occupied border")
        sameColor(rest.textColor, fg, "occupied numeral")
        compare(rest.bold, false)
        compare(rest.highlight, false)

        var hover = Model.tileStyle(fg, ac, false, true, true)
        sameColor(hover.fill, rgba(fg, 0.07), "occupied hover fill")
        sameColor(hover.borderColor, rgba(fg, 0.42), "occupied hover border")
    }

    function test_empty_is_clear_with_dim_numeral() {
        var rest = Model.tileStyle(fg, ac, false, false, false)
        compare(Qt.color(rest.fill).a, 0)
        compare(Qt.color(rest.borderColor).a, 0)
        sameColor(rest.textColor, rgba(fg, 0.25), "empty numeral")
        compare(rest.bold, false)
        compare(rest.highlight, false)

        var hover = Model.tileStyle(fg, ac, false, false, true)
        compare(Qt.color(hover.fill).a, 0)
        sameColor(hover.borderColor, rgba(fg, 0.14), "empty hover border")
        sameColor(hover.textColor, rgba(fg, 0.62), "empty hover numeral")
    }

    function test_clear_states_keep_the_foreground_hue() {
        // Fading to transparent black would dip the frame through grey.
        var empty = Model.tileStyle(fg, ac, false, false, false)
        sameColor(empty.fill, rgba(fg, 0), "empty fill hue")
        sameColor(empty.borderColor, rgba(fg, 0), "empty border hue")
    }

    function test_style_leaves_border_width_to_the_tile() {
        verify(Model.tileStyle(fg, ac, true, false, false).borderWidth === undefined)
        verify(Model.tileStyle(fg, ac, false, false, true).borderWidth === undefined)
    }
}
"""


class WorkspacesWiringTest(unittest.TestCase):
    def test_bar_overrides_stock_workspaces_with_own_widget(self):
        source = BAR.read_text()
        self.assertIn('import "widgets" as Widgets', source)
        self.assertRegex(source, r"Component\s*\{\s*id:\s*workspacesWidgetComponent;\s*Widgets\.Workspaces\s*\{\s*\}\s*\}")
        registry = source[source.index("readonly property var registryComponent:"):]
        registry = registry[: registry.index("readonly property bool qmlCustom")]
        override = registry.index('if (registryName === "omarchy.workspaces") return workspacesWidgetComponent')
        self.assertLess(override, registry.index("return w[registryName]"))

    def test_widget_keeps_upstream_contract(self):
        source = WIDGET.read_text()
        self.assertIn('moduleName: "omarchy.workspaces"', source)
        self.assertIn("/omarchy/monitor-workspaces", source)
        self.assertIn("o.workspaces.focus(", source)
        self.assertIn("hl.dsp.focus({ workspace =", source)
        self.assertIn("Util.wheelSteps(root.wheelAccumulator, delta)", source)
        self.assertIn("onWheelMoved: function(delta) { root.scrollWorkspaces(delta) }", source)
        self.assertRegex(source, r"if \(shown\) root\.cycleLayout\(\)\s*else if \(workspaceId > 0\) root\.focusWorkspace\(workspaceId\)")
        for event in ("workspacev2", "moveworkspacev2", "changeworkspaceid"):
            self.assertIn(f'"{event}"', source)
        self.assertIn("firstGuest && !root.vertical ? Style.space(6) : 0", source)
        # No layout glyph, so no per-switch subprocess or glyph polling.
        for gone in ("modeProc", "modeGlyph", "Process {", "ShellIpc"):
            self.assertNotIn(gone, source)

    def test_widget_draws_tiles_from_the_model(self):
        source = WIDGET.read_text()
        self.assertIn('import "WorkspacesModel.js" as Model', source)
        self.assertIn("labelVisible: false", source)
        self.assertIn("text: Model.label(workspaceId, root.slots)", source)
        self.assertIn("Model.tileStyle(root.fg, root.ac, shown, occupied, tooltipHovered)", source)
        for binding in (
            "color: tileButton.tileStyle.fill",
            "border.width: 1",
            "border.color: tileButton.tileStyle.borderColor",
            "color: tileButton.tileStyle.textColor",
            "font.weight: tileButton.tileStyle.bold ? Font.Bold : Font.Medium",
            "scale: tileButton.pressScale",
        ):
            self.assertIn(binding, source)
        self.assertIn("root.bar ? root.bar.barForeground : Commons.Color.bar.text", source)
        self.assertIn("readonly property color ac: Commons.Color.accent", source)
        self.assertEqual(len(re.findall(r"enabled: root\.colorAnimationEnabled", source)), 4)
        self.assertIn("!root.bar || root.bar.foregroundAnimationEnabled", source)


class WorkspacesModelTest(unittest.TestCase):
    def test_workspace_ids(self):
        result = run_qml_test(IDS_QML, "workspace_ids")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_tile_styles(self):
        result = run_qml_test(STYLE_QML, "tile_styles")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
