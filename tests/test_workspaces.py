"""Verify the B3 workspace switcher: bar wiring, slot ids, tile styles and sizing."""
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

    function test_preview_follows_workspace_to_wider_screen() {
        var home = {name: "eDP-1", width: 1920, height: 1080}
        var wide = {name: "HDMI-A-1", width: 2560, height: 1080}
        var monitor = {name: wide.name, x: -2560, y: 0}
        var bounds = Model.previewBounds(monitor, [home, wide], home)
        compare(bounds, {x: -2560, y: 0, width: 2560, height: 1080})
        compare(Model.previewBounds(null, [home, wide], home), home)

        var reserved = {name: wide.name, x: 0, y: 0, lastIpcObject: {reserved: [0, 31, 0, 0]}}
        compare(Model.previewBounds(reserved, [home, wide], home), {x: 0, y: 31, width: 2560, height: 1049})
        var badReserved = {name: wide.name, x: 0, y: 0, lastIpcObject: {reserved: [0, 2000, 0, 0]}}
        compare(Model.previewBounds(badReserved, [home, wide], home), {x: 0, y: 0, width: 2560, height: 1080})
    }

    function test_tile_rects_keep_exact_uniform_gaps_across_dwindle_and_columns() {
        // Real 3-column ultrawide layout with top bar reserved=31, gaps_out=6, gaps_in=8.
        var bounds = {x: 0, y: 31, width: 2560, height: 1049}
        function client(x, y, w, h, floating, fullscreen) {
            return {lastIpcObject: {at: [x, y], size: [w, h], floating: !!floating, fullscreen: !!fullscreen}}
        }
        var cols = Model.previewFrames([
            client(6, 37, 1270, 1037),
            client(1284, 37, 630, 1037),
            client(1922, 37, 632, 1037)
        ], bounds)
        var rects = Model.tileRects(cols, 344, 141, 6)
        compare(rects.length, 3)
        compare(rects[0].x, 6)
        compare(rects[0].y, 6)
        compare(rects[0].y + rects[0].height, 141 - 6)
        compare(rects[1].x - (rects[0].x + rects[0].width), 6)
        compare(rects[2].x - (rects[1].x + rects[1].width), 6)
        compare(rects[2].x + rects[2].width, 344 - 6)
        compare(rects[1].y, 6)
        compare(rects[2].y, 6)

        // 4-window dwindle layout (50% left, 50%x50% top-right, 25%x50% bottom-mid & bottom-right).
        var screen = {x: 0, y: 0, width: 1600, height: 1000}
        var dwindle = Model.previewFrames([
            client(10, 10, 785, 980),
            client(805, 10, 785, 485),
            client(805, 505, 387, 485),
            client(1202, 505, 388, 485)
        ], screen)
        var dRects = Model.tileRects(dwindle, 344, 215, 6)
        compare(dRects[0].x, 6)
        compare(dRects[0].y, 6)
        compare(dRects[0].y + dRects[0].height, 215 - 6)
        compare(dRects[1].x - (dRects[0].x + dRects[0].width), 6)
        compare(dRects[2].x - (dRects[0].x + dRects[0].width), 6)
        compare(dRects[2].y - (dRects[1].y + dRects[1].height), 6)
        compare(dRects[3].y - (dRects[1].y + dRects[1].height), 6)
        compare(dRects[3].x - (dRects[2].x + dRects[2].width), 6)
        compare(dRects[1].x + dRects[1].width, 344 - 6)
        compare(dRects[3].x + dRects[3].width, 344 - 6)
        compare(dRects[2].y + dRects[2].height, 215 - 6)
        compare(dRects[3].y + dRects[3].height, 215 - 6)

        // Zero-gap touching tiled windows still render with exact uniform miniature gaps.
        var flush = Model.previewFrames([client(0, 0, 800, 1000), client(800, 0, 800, 1000)], screen)
        var fRects = Model.tileRects(flush, 344, 215, 6)
        compare(fRects[0].x, 6)
        compare(fRects[1].x - (fRects[0].x + fRects[0].width), 6)
        compare(fRects[1].x + fRects[1].width, 344 - 6)

        // Floating overhangs keep negative coordinates; fullscreen fills inside the outer margin.
        var mixed = Model.previewFrames([
            client(-100, 100, 400, 300, true, false),
            client(0, 0, 1600, 1000, false, true)
        ], screen)
        var mRects = Model.tileRects(mixed, 344, 215, 6)
        verify(mRects[0].x < 0)
        compare(mRects[1], {x: 6, y: 6, width: 332, height: 203})
    }

    function test_caret_offset_tracks_tile_and_clamps_inside_card_corners() {
        // Left-clamped popup: anchor at x=36 width=200, popup width=360, screen=2560, margin=4 -> popup at x=4.
        compare(Model.caretOffset(36, 200, 10, 360, 2560, 4, 8, 24), 42)
        compare(Model.caretOffset(36, 200, 110, 360, 2560, 4, 8, 24), 142)
        // Clamps safely inside the card's corner radius when a tile is near the screen edge.
        compare(Model.caretOffset(4, 200, 0, 360, 2560, 4, 8, 24), 22)
        compare(Model.caretOffset(2356, 200, 200, 360, 2560, 4, 8, 24), 338)
        // Centered popup far from screen edges: anchor at x=900 width=200 -> popup at x=820.
        compare(Model.caretOffset(900, 200, 100, 360, 2560, 4, 8, 24), 180)
        // Narrow card where corners meet falls back to center.
        compare(Model.caretOffset(0, 20, 10, 30, 2560, 4, 8, 24), 15)
    }

    function test_preview_uses_logical_monitor_coordinates_and_stacks_floaters() {
        var monitor = {x: -1280, y: 80, width: 1280, height: 720}
        function window(x, floating, hidden) {
            return {lastIpcObject: {at: [x, 116], size: [640, 360], floating: floating, hidden: hidden}}
        }
        var left = window(-1280), right = window(-640), dialog = window(-1320, true)
        var frames = Model.previewFrames([dialog, left, right, window(-1280, false, true), window(10)], monitor)
        compare(frames.length, 3)
        compare(frames[0].window, left)
        compare(frames[1].x, 0.5)
        compare(frames[1].y, 0.05)
        compare(frames[1].width, 0.5)
        compare(frames[1].height, 0.5)
        compare(frames[2].window, dialog)
        verify(frames[2].x < 0) // clip the overhang, don't squash the image
        compare(Model.previewFrames([], monitor), [])

        left.lastIpcObject.focusHistoryID = 0
        right.lastIpcObject.focusHistoryID = -1
        frames = Model.previewFrames([left, right], monitor)
        compare(frames[1].window, left)
    }

    function test_app_candidates_prefer_wayland_then_hyprland_class() {
        var win = {wayland: {appId: "org.gnome.Nautilus"},
            lastIpcObject: {class: "org.gnome.Nautilus", initialClass: "nautilus"}}
        compare(Model.appCandidates(win), ["org.gnome.Nautilus", "org.gnome.nautilus", "nautilus"])
        compare(Model.appCandidates({wayland: {appId: "firefox"}, lastIpcObject: {class: "firefox"}}), ["firefox"])
    }

    function test_app_candidates_fall_back_without_a_wayland_handle() {
        var ipc = {class: "Alacritty", initialClass: "Alacritty-scratch"}
        compare(Model.appCandidates({wayland: null, lastIpcObject: ipc}),
            ["Alacritty", "alacritty", "Alacritty-scratch", "alacritty-scratch"])
        compare(Model.appCandidates({lastIpcObject: {class: "", initialClass: "  steam_app_123 "}}), ["steam_app_123"])
        compare(Model.appCandidates({wayland: {appId: ""}, lastIpcObject: {class: "kitty"}}), ["kitty"])
        compare(Model.appCandidates({wayland: {appId: "org.omarchy.nvim"}}), ["org.omarchy.nvim", "nvim"])
    }

    function test_app_candidates_are_empty_when_nothing_usable() {
        compare(Model.appCandidates(null), [])
        compare(Model.appCandidates(undefined), [])
        compare(Model.appCandidates({}), [])
        compare(Model.appCandidates({wayland: {}, lastIpcObject: {class: "", initialClass: ""}}), [])
        compare(Model.appCandidates({wayland: {appId: 5}, lastIpcObject: {class: null, initialClass: {}}}), [])
    }

    function test_app_candidates_are_safe_icon_names() {
        var bad = ["/usr/bin/vim", "file:///tmp/x.png", "https://example.com/a", "../../etc/passwd",
            "a b", "x;rm -rf ~", "$(id)", "icon\nname", ".hidden", "a".repeat(200)]
        for (var i = 0; i < bad.length; i++)
            compare(Model.appCandidates({wayland: {appId: bad[i]}, lastIpcObject: {class: bad[i]}}), [], bad[i])
        compare(Model.appCandidates({wayland: {appId: "/opt/x"}, lastIpcObject: {class: "code-oss"}}), ["code-oss"])
    }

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
    readonly property color bg: "#191724"
    readonly property color ac: "#c4a7e7"

    function rgba(base, alpha) { return Qt.rgba(base.r, base.g, base.b, alpha) }

    function sameColor(actual, expected, what) {
        var a = Qt.color(actual), e = Qt.color(expected)
        verify(Math.abs(a.r - e.r) < 0.002 && Math.abs(a.g - e.g) < 0.002
            && Math.abs(a.b - e.b) < 0.002 && Math.abs(a.a - e.a) < 0.002,
            what + ": " + a + " != " + e)
    }

    function mix(from, to, t) {
        return Qt.rgba(from.r + (to.r - from.r) * t, from.g + (to.g - from.g) * t,
            from.b + (to.b - from.b) * t, 1)
    }

    function test_focused_is_solid_accent_with_contrast_numeral() {
        var rest = Model.tileStyle(fg, bg, ac, true, false, false)
        sameColor(rest.fill, rgba(ac, 1), "focused fill")
        sameColor(rest.textColor, Model.contrastText(rest.fill, bg, fg), "focused numeral")
        sameColor(rest.textColor, rgba(bg, 1), "focused numeral inverts to bar background")
        compare(rest.bold, true)

        var hover = Model.tileStyle(fg, bg, ac, true, true, true)
        sameColor(hover.fill, mix(ac, fg, 0.10), "focused hover fill")
        sameColor(hover.textColor, Model.contrastText(hover.fill, bg, fg), "focused hover numeral")
        compare(hover.bold, true)
    }

    function test_occupied_is_matte_well() {
        var rest = Model.tileStyle(fg, bg, ac, false, true, false)
        sameColor(rest.fill, rgba(fg, 0.10), "occupied fill")
        sameColor(rest.textColor, rgba(fg, 0.88), "occupied numeral")
        compare(rest.bold, false)

        var hover = Model.tileStyle(fg, bg, ac, false, true, true)
        sameColor(hover.fill, rgba(fg, 0.18), "occupied hover fill")
        sameColor(hover.textColor, rgba(fg, 1.0), "occupied hover numeral")
        compare(hover.bold, false)
    }

    function test_empty_is_clear_with_whisper_hover() {
        var rest = Model.tileStyle(fg, bg, ac, false, false, false)
        compare(Qt.color(rest.fill).a, 0)
        sameColor(rest.textColor, rgba(fg, 0.28), "empty numeral")
        compare(rest.bold, false)

        var hover = Model.tileStyle(fg, bg, ac, false, false, true)
        sameColor(hover.fill, rgba(fg, 0.06), "empty hover fill")
        sameColor(hover.textColor, rgba(fg, 0.65), "empty hover numeral")
    }

    function test_clear_states_keep_the_foreground_hue() {
        // Fading to transparent black would dip the pill through grey.
        sameColor(Model.tileStyle(fg, bg, ac, false, false, false).fill, rgba(fg, 0), "empty fill hue")
    }

    function test_tiles_are_borderless() {
        var states = [
            Model.tileStyle(fg, bg, ac, true, true, false),
            Model.tileStyle(fg, bg, ac, false, true, true),
            Model.tileStyle(fg, bg, ac, false, false, false)
        ]
        for (var i = 0; i < states.length; i++) {
            compare(states[i].borderColor, undefined)
            compare(states[i].borderWidth, undefined)
            compare(states[i].highlight, undefined)
        }
    }
}
"""

CONTRAST_QML = r"""
import QtQuick
import QtTest
import "MODEL" as Model

TestCase {
    name: "WorkspaceContrast"

    function sameColor(actual, expected, what) {
        var a = Qt.color(actual), e = Qt.color(expected)
        verify(Math.abs(a.r - e.r) < 0.002 && Math.abs(a.g - e.g) < 0.002
            && Math.abs(a.b - e.b) < 0.002 && Math.abs(a.a - e.a) < 0.002,
            what + ": " + a + " != " + e)
    }

    function check(bgHex, fgHex, acHex, expected, what) {
        var bg = Qt.color(bgHex), fg = Qt.color(fgHex), ac = Qt.color(acHex)
        var focused = Model.tileStyle(fg, bg, ac, true, true, false)
        var text = focused.textColor
        sameColor(text, expected === "bg" ? bg : expected === "fg" ? fg : expected, what)
        verify(Model.contrastRatio(focused.fill, text) >= 4.5,
            what + " ratio " + Model.contrastRatio(focused.fill, text))
        return Model.contrastRatio(focused.fill, text)
    }

    function test_luminance_and_ratio_follow_wcag() {
        compare(Model.relativeLuminance(Qt.color("#000000")), 0)
        fuzzyCompare(Model.relativeLuminance(Qt.color("#ffffff")), 1, 1e-9)
        fuzzyCompare(Model.contrastRatio(Qt.color("#000000"), Qt.color("#ffffff")), 21, 1e-9)
        fuzzyCompare(Model.contrastRatio(Qt.color("#ffffff"), Qt.color("#000000")), 21, 1e-9)
    }

    function test_muted_dark_theme_uses_bar_background() {
        var ratio = check("#0c0b0c", "#FAFCFB", "#b59790", "bg", "muted dark")
        verify(ratio > 7, "muted dark ratio " + ratio)
    }

    function test_saturated_dark_theme_uses_bar_background() {
        check("#1a1b26", "#c0caf5", "#7aa2f7", "bg", "saturated dark")
    }

    function test_light_pastel_theme_falls_back_to_dark_ink() {
        var bg = Qt.color("#faf4ed"), fg = Qt.color("#575279"), ac = Qt.color("#d7827e")
        verify(Model.contrastRatio(ac, bg) < 4.5 && Model.contrastRatio(ac, fg) < 4.5,
            "neither theme color reaches AA on the pastel accent")
        check("#faf4ed", "#575279", "#d7827e", Qt.rgba(0.07, 0.07, 0.08, 1), "light pastel")
    }

    function test_dark_accent_on_light_theme_uses_bar_background() {
        check("#faf4ed", "#2e3440", "#2e3440", "bg", "dark accent on light")
    }
}
"""

METRICS_QML = r"""
import QtQuick
import QtTest
import "MODEL" as Model

TestCase {
    name: "WorkspaceTileMetrics"

    // Mirrors Style.qml: bar tokens and spacing scale by base/12 by default.
    function tokens(base, barPinned) {
        var scale = base / 12
        function bar(px) { return Math.max(1, Math.round(px * (barPinned ? 1 : scale))) }
        function space(px) { return Math.max(1, Math.round(px * scale)) }
        return {
            barSize: bar(26), barSizeVertical: bar(28), iconCanvas: bar(16), fontBody: base,
            space2: space(2), space4: space(4), space6: space(6), space18: space(18)
        }
    }

    function metrics(t, vertical, barSize) {
        return Model.tileMetrics(barSize !== undefined ? barSize : (vertical ? t.barSizeVertical : t.barSize),
            t.space2, t.iconCanvas, t.fontBody, t.space2, t.space4, t.space6, t.space18, vertical)
    }

    function test_default_font_matches_the_icon_canvas() {
        var m = metrics(tokens(12, false), false)
        compare(m.islandHeight, 24)
        compare(m.tileHeight, 16)
        compare(m.tileWidth, 18)
        compare(m.slotWidth, 18)
        compare(m.slotHeight, 26)
        compare(m.radius, 4)
        compare((m.islandHeight - m.tileHeight) / 2, 4)
    }

    function test_tiles_scale_with_system_font_size() {
        var expected = { 10: [13, 15], 12: [16, 18], 14: [19, 21], 16: [21, 24] }
        var sizes = [10, 12, 14, 16]
        for (var i = 0; i < sizes.length; i++) {
            var t = tokens(sizes[i], false)
            var m = metrics(t, false)
            compare([m.tileHeight, m.tileWidth], expected[sizes[i]], "font " + sizes[i])
            verify(m.tileHeight >= t.fontBody, "font " + sizes[i] + " clips")
            verify((m.islandHeight - m.tileHeight) / 2 >= 3, "font " + sizes[i] + " padding")
            compare(m.slotHeight, t.barSize)
        }
    }

    function test_pinned_bar_with_larger_font_never_clips() {
        var t = tokens(14, true)
        var m = metrics(t, false, 26)
        compare(m.islandHeight, 24)
        compare(m.tileHeight, 17)
        verify(m.tileHeight >= t.fontBody)
        verify((m.islandHeight - m.tileHeight) / 2 >= 3)
    }

    function test_tiny_bar_keeps_the_numeral() {
        var m = Model.tileMetrics(14, 2, 16, 12, 2, 4, 6, 18, false)
        compare(m.islandHeight, 12)
        compare(m.tileHeight, 12)
        verify(m.radius <= Math.floor(Math.min(m.tileWidth, m.tileHeight) / 2))
    }

    function test_vertical_bar_swaps_axes() {
        var m = metrics(tokens(12, false), true)
        compare(m.tileWidth, 16)
        compare(m.tileHeight, 18)
        compare(m.slotWidth, 28)
        compare(m.slotHeight, 18)
    }
}
"""


class WorkspacesWiringTest(unittest.TestCase):
    def test_hover_preview_uses_contrasting_surface_and_sliding_caret(self):
        chrome = BAR.read_text()
        self.assertIn("panel instanceof Widgets.WorkspacePreview", chrome)
        self.assertIn("!chrome.preview ? chrome.barRef.dockedPopupBorderSpec : Border.none()", chrome)
        preview = WIDGET.with_name("WorkspacePreview.qml").read_text()
        self.assertIn('readonly property color glassSurface: "transparent"', preview)
        self.assertIn("BorderSurface {", preview)
        self.assertIn("Border.flat(root.cardBorderColor, 1)", preview)
        self.assertIn("Model.caretOffset(", preview)
        self.assertIn("PathCubic {", preview)
        self.assertNotIn("border.width", preview)
        self.assertNotIn("border.color", preview)
        self.assertNotIn("anchors.margins", preview)

    def test_scroll_workspaces_keeps_preview_open(self):
        source = WIDGET.read_text()
        scroll = source[source.index("function scrollWorkspaces(delta)"):]
        scroll = scroll[: scroll.index("function cycleLayout()")]
        self.assertNotIn("close()", scroll)
        self.assertIn("showPreview(target)", scroll)

    def test_hover_preview_shows_app_icons_not_window_capture(self):
        preview = WIDGET.with_name("WorkspacePreview.qml").read_text()
        for capture in ("ScreencopyView", "captureSource", "ScreencopyManager", "hasContent"):
            self.assertNotIn(capture, preview)
        self.assertNotIn("id: header", preview)
        self.assertIn("Model.appCandidates(", preview)
        self.assertIn("Model.tileRects(", preview)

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
        self.assertIn("Model.tileStyle(root.fg, root.bg, root.ac, shown, occupied, tooltipHovered)", source)
        for binding in (
            "color: tileButton.tileStyle.fill",
            "width: root.metrics.tileWidth",
            "height: root.metrics.tileHeight",
            "radius: root.metrics.radius",
            "fixedWidth: root.metrics.slotWidth",
            "fixedHeight: root.metrics.slotHeight",
            "fontSize: Style.font.body",
            "font.pixelSize: Style.font.body",
            "color: tileButton.tileStyle.textColor",
            "font.weight: tileButton.tileStyle.bold ? Font.Bold : Font.Medium",
            "scale: tileButton.pressScale",
        ):
            self.assertIn(binding, source)
        self.assertIn("root.bar ? root.bar.barForeground : Commons.Color.bar.text", source)
        self.assertIn("readonly property color ac: Commons.Color.accent", source)
        self.assertIn("readonly property color bg: root.bar ? root.bar.background : Commons.Color.bar.background", source)
        self.assertIn("Model.tileMetrics(root.barSize, Style.space(2), Style.bar.iconCanvas, Style.font.body", source)
        # Borderless pills: no frame or inner highlight to animate.
        for gone in ("border.width", "border.color", "borderColor", "tileStyle.highlight"):
            self.assertNotIn(gone, source)
        self.assertEqual(len(re.findall(r"enabled: root\.colorAnimationEnabled", source)), 2)
        self.assertIn("!root.bar || root.bar.foregroundAnimationEnabled", source)


class WorkspacesModelTest(unittest.TestCase):
    def test_workspace_ids(self):
        result = run_qml_test(IDS_QML, "workspace_ids")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_tile_styles(self):
        result = run_qml_test(STYLE_QML, "tile_styles")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_contrast_text(self):
        result = run_qml_test(CONTRAST_QML, "contrast_text")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_tile_metrics(self):
        result = run_qml_test(METRICS_QML, "tile_metrics")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_preview_caret_tracks_ancestor_and_tile_layout_movement(self):
        stub_modules = {
            "Quickshell": {
                "singleton Quickshell": """QtObject {
                    readonly property var screens: [{name: "HDMI-A-1", width: 2560, height: 1440}]
                    function iconPath(name, fallback) { return "" }
                }""",
                "singleton DesktopEntries": """QtObject {
                    function heuristicLookup(id) { return null }
                }""",
                "Region": "QtObject { property var item: null; property real radius: 0 }",
            },
            "Quickshell.Wayland": {
                "BackgroundEffect": "QtObject { property var blurRegion: null }",
            },
            "Quickshell.Widgets": {
                "ClippingRectangle": "Rectangle { clip: true }",
            },
            "qs.Commons": {
                "singleton Color": """QtObject {
                    readonly property color accent: "#7aa2f7"
                    readonly property var bar: ({ text: "#c0caf5", background: "#15161f" })
                }""",
                "singleton Style": """QtObject {
                    readonly property int cornerRadius: 8
                    readonly property bool reduceMotion: true
                    readonly property var easeOut: [0.22, 1, 0.36, 1, 1, 1]
                    readonly property var font: ({ family: "monospace", caption: 10, bodySmall: 11, body: 12, title: 14 })
                    function space(n) { return n }
                    function duration(ms) { return ms }
                }""",
                "singleton I18n": "QtObject { property bool rightToLeft: false }",
                "singleton Util": """QtObject {
                    function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)) }
                }""",
                "singleton Border": """QtObject {
                    function none() { return {width: 0, color: "transparent"} }
                    function flat(color, width) { return {width: width, color: color} }
                    function top(spec) { return spec ? spec.width : 0 }
                    function bottom(spec) { return spec ? spec.width : 0 }
                }""",
                "Translations": """QtObject {
                    property url directory
                    function t(key) { return key }
                }""",
            },
            "qs.Ui": {
                "BorderSurface": """Rectangle {
                    property var borderSpec: null
                    readonly property real contentTopInset: borderSpec ? borderSpec.width : 0
                    readonly property real contentRightInset: borderSpec ? borderSpec.width : 0
                    readonly property real contentBottomInset: borderSpec ? borderSpec.width : 0
                    readonly property real contentLeftInset: borderSpec ? borderSpec.width : 0
                }""",
                "PopupCard": """Item {
                    id: card
                    property Item anchorItem: null
                    property QtObject bar: null
                    property var owner: null
                    property string triggerMode: "hover"
                    property int padding: 0
                    property int margin: 6
                    property int contentWidth: 360
                    property int contentHeight: 200
                    property bool open: false
                    property var anchorWindow: null
                    property var popupScreen: ({name: "HDMI-A-1", width: 2560, height: 1440})
                    readonly property real availableCardHeight: 1400
                    readonly property real verticalContentInset: 0
                    function fittedContentWidth(w) { return Math.round(w) }
                    function fittedContentHeight(h) { return Math.round(h) }
                    width: contentWidth
                    height: contentHeight
                }""",
            },
        }
        test_qml = """
import QtQuick
import QtTest
import "widgets" as Widgets
import qs.Commons as Commons

TestCase {
    name: "WorkspacePreviewCaret"
    width: 2560
    height: 1440
    when: windowShown

    Item {
        id: barWindow
        width: 2560
        height: 30
        readonly property Item contentItem: barWindow

        Item {
            id: island
            x: 36
            y: 0
            width: 220
            height: 30

            Item {
                id: workspaces
                x: 0
                y: 0
                width: 200
                height: 30

                Item {
                    id: tile
                    x: 1
                    y: 0
                    width: 18
                    height: 30
                }
            }
        }
    }

    QtObject {
        id: fakeBar
        property string position: "top"
        property int dockedPopupRadius: 8
        property string stateHome: "/tmp"
        property int backgroundRevision: 0
        property var shell: null
    }

    Widgets.WorkspacePreview {
        id: preview
        bar: fakeBar
        anchorItem: workspaces
        anchorWindow: barWindow
        targetTile: tile
        workspace: null
        number: "1"
        open: true
        visible: true
    }

    function test_caret_updates_when_ancestor_or_tile_moves_without_changing_target_tile() {
        // island.x=36, tile center=10 -> anchor+tile=46; popup clamped to margin=4 -> caret=42.
        compare(preview.targetCaret, 42)

        // Move ancestor island within clamped zone (x=36 -> x=56) without changing targetTile.
        island.x = 56
        compare(preview.targetCaret, 62)

        // Move ancestor island past clamp threshold (x=100 -> ideal popup x=20, tile at 110 -> caret=90).
        island.x = 100
        compare(preview.targetCaret, 90)

        // Move targetTile directly (e.g. RTL reflow) without changing targetTile reference.
        tile.x = 101
        compare(preview.targetCaret, 190)

        // Closing pauses tracking; reopening picks up movement that occurred while closed.
        preview.open = false
        preview.visible = false
        island.x = 50
        preview.open = true
        preview.visible = true
        compare(preview.targetCaret, 156)
    }

    function test_wallpaper_reloads_when_background_revision_changes() {
        var img = findChild(preview, "workspacePreviewWallpaper")
        verify(img !== null)
        compare(img.cache, false)
        compare(String(img.source), "file:///tmp/omarchy/current/background")
        fakeBar.backgroundRevision += 1
        compare(String(img.source), "")
        wait(0)
        compare(String(img.source), "file:///tmp/omarchy/current/background")
    }
}
"""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for mod, types in stub_modules.items():
                mod_dir = root.joinpath(*mod.split("."))
                mod_dir.mkdir(parents=True)
                lines = [f"module {mod}"]
                for decl, body in types.items():
                    singleton = decl.startswith("singleton ")
                    name = decl.split()[-1]
                    header = "import QtQuick\n"
                    if singleton:
                        header = "pragma Singleton\n" + header
                    (mod_dir / f"{name}.qml").write_text(header + body + "\n")
                    prefix = "singleton " if singleton else ""
                    lines.append(f"{prefix}{name} 1.0 {name}.qml")
                (mod_dir / "qmldir").write_text("\n".join(lines) + "\n")

            widgets_copy = root / "widgets"
            widgets_copy.mkdir()
            # BackgroundEffect is a Quickshell C++ attached type unavailable to bare qmltestrunner.
            preview_src = re.sub(
                r"BackgroundEffect\.blurRegion:\s*Region\s*\{[^}]*\}",
                "",
                WIDGET.with_name("WorkspacePreview.qml").read_text(),
            )
            (widgets_copy / "WorkspacePreview.qml").write_text(preview_src)
            (widgets_copy / "WorkspacesModel.js").write_text(MODEL.read_text())

            fixture = root / "tst_preview_caret.qml"
            fixture.write_text(test_qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-import", str(root), "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
