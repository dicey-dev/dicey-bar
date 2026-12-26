"""Run DisplaysWidget's LayoutCanvas offscreen and verify tile geometry."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


DISPLAYS = Path(__file__).resolve().parents[1] / "displays"

STUB_MODULES = {
    "Quickshell": {
        "singleton Quickshell": "QtObject { readonly property var screens: [1, 2, 3] }",
    },
    "Quickshell.Io": {
        "StdioCollector": "QtObject { property bool waitForEnd: false; property string text: ''; signal streamFinished() }",
        "Process": """QtObject {
            property var command
            property bool running: false
            property StdioCollector stdout
            property StdioCollector stderr
            signal exited(int exitCode)
        }""",
    },
    "qs.Commons": {
        "singleton Color": """QtObject {
            readonly property color foreground: "#e6e1dc"
            readonly property color background: "#1b1c24"
            readonly property color accent: "#e8e3c7"
            readonly property var popups: ({ background: "#23242e", text: "#e6e1dc" })
            readonly property var bar: ({ active: "#e06c75" })
        }""",
        "singleton Style": """QtObject {
            readonly property int cornerRadius: 8
            readonly property var font: ({ baseSize: 12, body: 12, caption: 11, heading: 14, title: 16, family: "monospace" })
            function space(n) { return n }
            function duration(ms) { return ms }
        }""",
        "singleton I18n": """QtObject {
            function formatNumber(n) {
                var r = Math.round(Number(n) * 100) / 100
                return String(r)
            }
        }""",
    },
    "qs.Ui": {
        "Panel": """Item {
            property string moduleName: ""
            property string ipcTarget: ""
            property bool manageIpc: true
            property var bar: null
            property bool opened: false
            signal close()
            function switchPanel(d) {}
        }""",
        "BarIconButton": """Item {
            property var bar
            property string text
            property string tooltipText
            property bool active
            signal clicked()
            signal pressed()
            signal wheelMoved(var wheel)
            implicitWidth: 24
            implicitHeight: 24
        }""",
        "KeyboardPanel": """Item {
            id: kp
            property var anchorItem
            property var owner
            property var bar
            property bool open: false
            property var focusTarget
            property real contentWidth: 620
            property real contentHeight: 820
            property alias content: loader.sourceComponent
            readonly property var loadedContent: loader.item
            readonly property real loadedContentHeight: loader.item ? loader.item.implicitHeight : 0
            function fittedContentWidth(w) { return w }
            function fittedContentHeight(h) { return Math.max(h, 240) }
            width: contentWidth
            height: contentHeight
            Loader {
                id: loader
                anchors.fill: parent
                active: kp.open
            }
        }""",
        "PanelKeyCatcher": """Item {
            signal closeRequested()
            signal tabRequested(int direction)
            signal moveRequested(int dx, int dy)
            signal returnRequested()
            signal textKey(string text, int modifiers)
        }""",
        "PanelSlider": """Item {
            property var bar
            property real minimum: 0
            property real maximum: 100
            property real step: 1
            property bool integer: false
            property real value: 50
            property color trackColor: "gray"
            property color fillColor: "white"
            property color knobColor: "white"
            signal moved(real v)
            signal released(real v)
            implicitHeight: 20
        }""",
        "Dropdown": """Item {
            property string label: ""
            property var options: []
            property string value: ""
            property color foreground: "white"
            property color background: "black"
            property color accent: "white"
            property string fontFamily: "monospace"
            property bool popupOpen: false
            signal changed(string val)
            function close() { popupOpen = false }
            implicitHeight: 28
        }""",
    },
}

QML = r"""
import QtQuick
import QtTest
import "DISPLAYS" as Displays
import "MODEL" as Model

Item {
    width: 640
    height: 300

    QtObject {
        id: fakeService
        property var monitors: []
        property var livePlan: Model.planFromLive(monitors, {}, {})
        property var memory: ({})
        property bool confirming: false
        property int keepCalls: 0
        property bool busy: false
        property bool identifying: false
        property bool isDevInstance: false
        property bool nightLightEnabled: false
        property int nightLightKelvin: 4000
        property int textSize: 12
        property var ddcStates: ({})
        property var autoOffReasons: ({})
        property var modeRejects: ({})
        property string lastError: ""
        function registerWidget(w) {}
        function unregisterWidget(w) {}
        function hasSavedProfile(fp) { return false }
        function ddcStatusFor(fp) { return null }
        function requestBrightnessRead(name) {}
        function refresh() {}
        function reprobe() {}
        function identify() {}
        function keep() { keepCalls++ }
        signal refreshed()
        signal brightnessStepQueued(string name, int delta)
        signal brightnessBaseline(string name, int pct)
        signal brightnessUpdated(string name, int pct)
        signal brightnessReadFailed(string name)
        signal panelApplyCommitted()
        signal panelApplyReverted()
    }

    QtObject {
        id: fakeBar
        property var displayService: fakeService
        property color foreground: "#e6e1dc"
        property string fontFamily: "monospace"
    }

    Displays.DisplaysWidget {
        id: widget
        anchors.fill: parent
        bar: fakeBar
        opened: true
    }

    TestCase {
        name: "DisplaysCanvas"
        when: windowShown

        function findBy(item, pred) {
            if (!item) return null
            if (pred(item)) return item
            var kids = item.children || []
            for (var i = 0; i < kids.length; i++) {
                var r = findBy(kids[i], pred)
                if (r) return r
            }
            return null
        }

        function collectTiles(item, out) {
            if (!item) return
            if (typeof item.shown === "boolean" && item.modelData && item.shown) out.push(item)
            var kids = item.children || []
            for (var i = 0; i < kids.length; i++) collectTiles(kids[i], out)
        }

        function tileMap(canvas) {
            var tiles = []
            collectTiles(canvas, tiles)
            var byName = {}
            for (var i = 0; i < tiles.length; i++) byName[tiles[i].modelData.name] = tiles[i]
            return { list: tiles, byName: byName }
        }

        function assertNoOverlap(tiles) {
            for (var a = 0; a < tiles.length; a++) {
                verify(tiles[a].width > 0 && tiles[a].height > 0, tiles[a].modelData.name + " must have positive size")
                for (var b = a + 1; b < tiles.length; b++) {
                    var A = tiles[a], B = tiles[b]
                    var ox = Math.min(A.x + A.width, B.x + B.width) - Math.max(A.x, B.x)
                    var oy = Math.min(A.y + A.height, B.y + B.height) - Math.max(A.y, B.y)
                    verify(!(ox > 0 && oy > 0), A.modelData.name + " overlaps " + B.modelData.name + " by " + ox + "x" + oy + "px")
                }
            }
        }

        function test_enter_never_keeps_a_pending_display_change() {
            var catcher = findBy(widget, function(o) {
                return typeof o.returnRequested === "function" && typeof o.tabRequested === "function"
            })
            verify(catcher !== null)
            fakeService.keepCalls = 0
            fakeService.confirming = true
            // The key handler forwards auto-repeat, so a held Enter arrives as many
            // returnRequested signals: none of them may confirm the change.
            for (var i = 0; i < 5; i++) catcher.returnRequested()
            compare(fakeService.keepCalls, 0)
            fakeService.confirming = false
        }

        function test_vertical_monitor_beside_stacked_monitors_never_overlaps() {
            fakeService.monitors = [
                { name: "eDP-1", make: "LG Display", model: "0x0753", serial: "", description: "LG Display 0x0753", width: 1920, height: 1080, refreshRate: 60.02, x: 1080, y: 1440, scale: 1, transform: 0, disabled: false, availableModes: ["1920x1080@60.02Hz"] },
                { name: "HDMI-A-1", make: "BNQ", model: "BenQ GW2790Q", serial: "ET97T00426087", description: "BNQ BenQ GW2790Q", width: 2560, height: 1440, refreshRate: 100.0, x: 1080, y: 0, scale: 1, transform: 0, disabled: false, availableModes: ["2560x1440@100.00Hz"] },
                { name: "DP-2", make: "DEL", model: "DELL P2425H", serial: "GZ63C74", description: "Dell Inc. DELL P2425H", width: 1920, height: 1080, refreshRate: 60.0, x: 0, y: 300, scale: 1, transform: 3, disabled: false, availableModes: ["1920x1080@60.00Hz"] }
            ]
            widget.resetDraft()
            widget.selected = 2
            wait(50)

            var canvas = findBy(widget, function(o) { return typeof o.viewForBounds === "function" })
            verify(canvas !== null)
            var found = tileMap(canvas)
            compare(found.list.length, 3)
            assertNoOverlap(found.list)

            var dp2 = found.byName["DP-2"]
            var hdmi = found.byName["HDMI-A-1"]
            var edp = found.byName["eDP-1"]
            compare(dp2.x + dp2.width, hdmi.x)
            compare(dp2.x + dp2.width, edp.x)
            compare(hdmi.y + hdmi.height, edp.y)
            verify(dp2.height > dp2.width, "rotated vertical tile keeps portrait aspect")
            verify(dp2.compactWidth, "narrow vertical tile enables compact label layout")
        }

        function test_scaled_short_tile_above_large_monitor_never_overlaps() {
            fakeService.monitors = [
                { name: "eDP-1", make: "LG Display", model: "0x0753", serial: "", description: "LG Display 0x0753", width: 1920, height: 1080, refreshRate: 60.0, x: 1440, y: 0, scale: 2, transform: 0, disabled: false, availableModes: ["1920x1080@60.00Hz"] },
                { name: "HDMI-A-1", make: "DEL", model: "U3223QE", serial: "4K123", description: "DEL U3223QE", width: 3840, height: 2160, refreshRate: 60.0, x: 0, y: 540, scale: 1, transform: 0, disabled: false, availableModes: ["3840x2160@60.00Hz"] }
            ]
            widget.resetDraft()
            wait(50)

            var canvas = findBy(widget, function(o) { return typeof o.viewForBounds === "function" })
            verify(canvas !== null)
            var found = tileMap(canvas)
            compare(found.list.length, 2)
            assertNoOverlap(found.list)
            compare(found.byName["eDP-1"].y + found.byName["eDP-1"].height, found.byName["HDMI-A-1"].y)
            verify(found.byName["eDP-1"].tightHeight, "short tile enables tightHeight vertical centering")
        }
    }
}
"""


def _write_stubs(root: Path) -> None:
    for mod, types in STUB_MODULES.items():
        mod_dir = root.joinpath(*mod.split("."))
        mod_dir.mkdir(parents=True, exist_ok=True)
        lines = [f"module {mod}"]
        for decl, body in types.items():
            singleton = decl.startswith("singleton ")
            name = decl.split()[-1]
            prefix = "pragma Singleton\n" if singleton else ""
            (mod_dir / f"{name}.qml").write_text(prefix + "import QtQuick\n" + body + "\n")
            lines.append(f"{'singleton ' if singleton else ''}{name} 1.0 {name}.qml")
        (mod_dir / "qmldir").write_text("\n".join(lines) + "\n")


class DisplaysCanvasTest(unittest.TestCase):
    def test_canvas_tiles_never_overlap(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            stubs = tmp_path / "imports"
            _write_stubs(stubs)
            fixture = tmp_path / "tst_displays_canvas.qml"
            fixture.write_text(
                QML.replace("DISPLAYS", DISPLAYS.as_uri())
                   .replace("MODEL", (DISPLAYS / "DisplayModel.js").as_uri())
            )
            env = {
                "QT_QPA_PLATFORM": "offscreen",
                "QML_IMPORT_PATH": str(stubs),
                "PATH": "/usr/bin:/bin",
            }
            if "XDG_RUNTIME_DIR" in os.environ:
                env["XDG_RUNTIME_DIR"] = os.environ["XDG_RUNTIME_DIR"]
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture), "-import", str(stubs)],
                capture_output=True, text=True, timeout=60, env=env,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
