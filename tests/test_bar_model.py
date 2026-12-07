"""Run BarModel's layout helpers through Qt's own JavaScript engine."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

MODEL = Path(os.environ.get("DICEY_BAR_MODEL", Path(__file__).resolve().parents[1] / "BarModel.js"))

QML = """
import QtQuick
import QtTest
import "MODEL" as BarModel

TestCase {
    name: "BarModelSections"

    function test_center_island_from_current_sections() {
        var island = BarModel.centerIsland({
            centerBegin: [{ id: "omarchy.indicators" }],
            center: [{ id: "omarchy.clock" }],
            centerEnd: [{ id: "omarchy.weather" }, { id: "omarchy.elsewhen" }]
        }, "")
        compare(island.centerBefore, [])
        compare(island.anchor.map(BarModel.entryId), ["omarchy.clock"])
        compare(island.centerAfter, [])
        compare(island.before.entries.map(BarModel.entryId), ["omarchy.indicators"])
        compare(island.before.regions, ["centerBegin"])
        compare(island.after.entries.map(BarModel.entryId), ["omarchy.weather", "omarchy.elsewhen"])
        compare(island.after.regions, ["centerEnd", "centerEnd"])
    }

    function test_center_anchor_splits_resting_center_without_moving_items_to_hover_flanks() {
        var island = BarModel.centerIsland({
            center: [{ id: "omarchy.indicators" }, { id: "omarchy.clock" }, { id: "omarchy.weather" }]
        }, "omarchy.clock")
        compare(island.centerBefore.map(BarModel.entryId), ["omarchy.indicators"])
        compare(island.anchor.map(BarModel.entryId), ["omarchy.clock"])
        compare(island.centerAfter.map(BarModel.entryId), ["omarchy.weather"])
        compare(island.before.entries, [])
        compare(island.after.entries, [])
    }

    function test_center_anchor_and_hover_flanks_stay_distinct() {
        var island = BarModel.centerIsland({
            centerBegin: ["a"], center: ["b", "clock", "c"], centerEnd: ["d"]
        }, "clock")
        compare(island.before.entries, ["a"])
        compare(island.before.regions, ["centerBegin"])
        compare(island.centerBefore, ["b"])
        compare(island.anchor, ["clock"])
        compare(island.centerAfter, ["c"])
        compare(island.after.entries, ["d"])
        compare(island.after.regions, ["centerEnd"])
    }

    function test_missing_anchor_shows_the_whole_center_section() {
        var island = BarModel.centerIsland({ center: ["a", "b"] }, "omarchy.clock")
        compare(island.centerBefore, [])
        compare(island.anchor, ["a", "b"])
        compare(island.centerAfter, [])
        compare(island.before.entries, [])
        compare(island.after.entries, [])
    }

    function test_resolve_drop_target_supports_empty_hover_trays_and_center() {
        var leftSlot = { region: "left", moduleName: "omarchy.workspaces" }
        var clockSlot = { region: "center", moduleName: "omarchy.clock" }
        var rightSlot = { region: "right", moduleName: "omarchy.audio" }
        var candidates = [
            { slot: leftSlot, region: "left", x: 10, y: 0, width: 60, height: 26 },
            { slot: clockSlot, region: "center", x: 450, y: 0, width: 100, height: 26 },
            { slot: rightSlot, region: "right", x: 900, y: 0, width: 60, height: 26 }
        ]
        var zones = {
            begin: { x: 418, y: 0, width: 28, height: 26 },
            center: { x: 450, y: 0, width: 100, height: 26 },
            end: { x: 554, y: 0, width: 28, height: 26 }
        }

        // Inside empty left tray pocket -> centerBegin
        var beginHit = BarModel.resolveDropTarget(candidates, zones, { x: 430, y: 12 }, false)
        compare(beginHit.slot, null)
        compare(beginHit.region, "centerBegin")
        compare(beginHit.zone, "begin")
        compare(beginHit.after, true)

        // Inside empty right tray pocket -> centerEnd
        var endHit = BarModel.resolveDropTarget(candidates, zones, { x: 568, y: 12 }, false)
        compare(endHit.slot, null)
        compare(endHit.region, "centerEnd")
        compare(endHit.zone, "end")
        compare(endHit.after, false)

        // Inside center box -> left/right edge of clock in center
        var beforeClock = BarModel.resolveDropTarget(candidates, zones, { x: 465, y: 12 }, false)
        compare(beforeClock.slot, clockSlot)
        compare(beforeClock.region, "center")
        compare(beforeClock.after, false)

        var afterClock = BarModel.resolveDropTarget(candidates, zones, { x: 535, y: 12 }, false)
        compare(afterClock.slot, clockSlot)
        compare(afterClock.region, "center")
        compare(afterClock.after, true)

        // Approaching center island from right gap snaps into empty centerEnd first
        var approachEnd = BarModel.resolveDropTarget(candidates, zones, { x: 640, y: 12 }, false)
        compare(approachEnd.slot, null)
        compare(approachEnd.region, "centerEnd")

        // Closer to right island snaps to rightSlot
        var nearRight = BarModel.resolveDropTarget(candidates, zones, { x: 860, y: 12 }, false)
        compare(nearRight.slot, rightSlot)
        compare(nearRight.region, "right")
        compare(nearRight.after, false)
    }

    function test_resolve_drop_target_inside_populated_hover_tray_picks_slot_edge() {
        var indSlot = { region: "centerBegin", moduleName: "omarchy.indicators" }
        var clockSlot = { region: "center", moduleName: "omarchy.clock" }
        var candidates = [
            { slot: indSlot, region: "centerBegin", x: 418, y: 0, width: 28, height: 26 },
            { slot: clockSlot, region: "center", x: 450, y: 0, width: 100, height: 26 }
        ]
        var zones = {
            begin: { x: 418, y: 0, width: 28, height: 26 },
            center: { x: 450, y: 0, width: 100, height: 26 },
            end: { x: 554, y: 0, width: 28, height: 26 }
        }

        var beforeInd = BarModel.resolveDropTarget(candidates, zones, { x: 422, y: 12 }, false)
        compare(beforeInd.slot, indSlot)
        compare(beforeInd.region, "centerBegin")
        compare(beforeInd.after, false)

        var afterInd = BarModel.resolveDropTarget(candidates, zones, { x: 444, y: 12 }, false)
        compare(afterInd.slot, indSlot)
        compare(afterInd.region, "centerBegin")
        compare(afterInd.after, true)
    }

    function test_resolve_drop_target_vertical_empty_center_pocket() {
        var topSlot = { region: "left", moduleName: "omarchy.workspaces" }
        var candidates = [
            { slot: topSlot, region: "left", x: 0, y: 10, width: 28, height: 40 }
        ]
        var zones = {
            begin: { x: 0, y: 260, width: 28, height: 28 },
            center: { x: 0, y: 292, width: 28, height: 28 },
            end: { x: 0, y: 324, width: 28, height: 28 }
        }

        var centerHit = BarModel.resolveDropTarget(candidates, zones, { x: 14, y: 305 }, true)
        compare(centerHit.slot, null)
        compare(centerHit.region, "center")
        compare(centerHit.zone, "center")
    }

    function test_structural_change_in_a_new_section_is_not_a_settings_delta() {
        var current = { left: [], centerBegin: [], center: ["clock"], centerEnd: [], right: [], tray: [] }
        var next = { left: [], centerBegin: ["omarchy.indicators"], center: ["clock"], centerEnd: [], right: [], tray: [] }
        compare(BarModel.inlineSettingsDelta(current, next), null)
        var moved = { left: [], centerBegin: [], center: ["clock"], centerEnd: [], right: [], tray: ["omarchy.weather"] }
        compare(BarModel.inlineSettingsDelta(current, moved), null)
    }

    function test_settings_change_in_a_new_section_is_a_delta() {
        var current = { left: [], centerBegin: [], center: [], centerEnd: [{ id: "omarchy.weather", unit: "c" }], right: [], tray: [] }
        var next = { left: [], centerBegin: [], center: [], centerEnd: [{ id: "omarchy.weather", unit: "f" }], right: [], tray: [] }
        var delta = BarModel.inlineSettingsDelta(current, next)
        compare(delta.length, 1)
        compare(delta[0].region, "centerEnd")
        compare(delta[0].index, 0)
    }

    function test_center_sections_navigate_as_one() {
        compare(BarModel.navigationRegions("centerEnd"), ["centerBegin", "center", "centerEnd"])
        compare(BarModel.navigationRegions("center"), ["centerBegin", "center", "centerEnd"])
        compare(BarModel.navigationRegions("right"), ["right"])
        compare(BarModel.navigationRegions("tray"), ["tray"])
    }

    function test_fullscreen_only_counts_real_fullscreen_on_that_workspace() {
        var toplevels = [
            { workspace: { id: 1 }, lastIpcObject: { fullscreen: 1 } },
            { workspace: { id: 2 }, lastIpcObject: { fullscreen: 2 } },
            { workspace: null, lastIpcObject: { fullscreen: 2 } }
        ]
        compare(BarModel.fullscreenOn(toplevels, 1), false)
        compare(BarModel.fullscreenOn(toplevels, 2), true)
        compare(BarModel.fullscreenOn(toplevels, 3), false)
        compare(BarModel.fullscreenOn(null, 2), false)
    }

    function test_merge_display_entries_deduplicates_when_both_exist() {
        var both = BarModel.mergeDisplayEntries({
            left: [], centerBegin: [], center: [], centerEnd: [],
            right: [{ id: "omarchy.audio" }, { id: "omarchy.monitor" }, { id: "dicey.displays" }, { id: "omarchy.power" }],
            tray: []
        })
        compare(both.right.map(BarModel.entryId), ["omarchy.audio", "omarchy.monitor", "omarchy.power"])

        var across = BarModel.mergeDisplayEntries({
            left: [{ id: "dicey.displays" }], centerBegin: [], center: [], centerEnd: [],
            right: [{ id: "omarchy.monitor" }], tray: []
        })
        compare(across.left.map(BarModel.entryId), [])
        compare(across.right.map(BarModel.entryId), ["omarchy.monitor"])

        var onlyDicey = BarModel.mergeDisplayEntries({
            left: [], centerBegin: [], center: [], centerEnd: [],
            right: [{ id: "dicey.displays" }], tray: []
        })
        compare(onlyDicey.right.map(BarModel.entryId), ["dicey.displays"])
    }
}
"""


class BarModelTest(unittest.TestCase):
    def test_layout_helpers(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_bar_model.qml"
            fixture.write_text(QML.replace("MODEL", MODEL.as_uri()))
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
