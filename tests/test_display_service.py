"""Run DisplayService offscreen, with Quickshell and process I/O stubbed."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


DISPLAYS = Path(__file__).resolve().parents[1] / "displays"
WLR_ATTACHED_RE = re.compile(r"^[ \t]*WlrLayershell\.\w+:.*\n", re.MULTILINE)

STUB_MODULES = {
    "Quickshell": {
        "singleton Quickshell": "QtObject { readonly property var screens: [] }",
        "Variants": "QtObject { property var model; default property Component delegate }",
        "PanelWindow": """Item {
    property var screen
    property color color
    property int exclusionMode
}""",
        "ExclusionMode": "QtObject { enum Mode { Ignore } }",
        "ShellIpc": "QtObject { property string target }",
    },
    "Quickshell.Hyprland": {
        "singleton Hyprland": "QtObject { signal rawEvent(var event) }",
    },
    "Quickshell.Io": {
        "singleton FakeCommands": """QtObject {
    property var started: []
    property var state: ({})
    property var failing: ({})
}""",
        "StdioCollector": """QtObject {
    property bool waitForEnd: false
    property string text
    signal streamFinished()
}""",
        "SplitParser": """QtObject {
    signal read(string data)
}""",
        "Process": """QtObject {
    property var command
    property bool running: false
    property bool stdinEnabled: false
    property var stdout
    property var stderr
    signal started()
    signal exited(int exitCode)
    function write(input) {}

    onRunningChanged: if (running) Qt.callLater(complete)
    onCommandChanged: if (running) Qt.callLater(complete)

    function complete() {
        if (!running) return
        var launched = command
        FakeCommands.started.push(launched)
        started()
        if (launched[3] === "ddc-worker") return
        if (launched[0] !== "python3") {
            running = false
            exited(0)
            return
        }
        if (launched[3] === "nightlight") {
            FakeCommands.state.nightLight = {
                enabled: launched[4] === "on", kelvin: Number(launched[5])
            }
        }
        stdout.text = JSON.stringify(FakeCommands.state)
        // Let the helper's exit handler clear its job before notifying that it
        // stopped. The handler can synchronously submit the next command.
        exited(FakeCommands.failing[launched[3]] ? 1 : 0)
        if (command === launched) running = false
    }
}""",
    },
    "Quickshell.Wayland": {
        "WlrLayer": "QtObject { enum Layer { Overlay } }",
        "WlrKeyboardFocus": "QtObject { enum Focus { None } }",
    },
    "qs.Commons": {
        "singleton Color": 'QtObject { readonly property var popups: ({ text: "white" }) }',
        "singleton Style": 'QtObject { readonly property var font: ({ baseSize: 12, family: "sans" }) }',
    },
    "qs.Ui": {
        "Button": """Item {
    property string text
    property bool bordered
    property color foreground
    property string fontFamily
    signal clicked()
}""",
    },
}

QML = """
import QtQuick
import QtTest
import Quickshell.Io
import "STAGED" as Displays
import "MODEL" as Model

TestCase {
    name: "DisplayService"

    Component { id: displayService; Displays.DisplayService {} }

    function init() {
        FakeCommands.started = []
        FakeCommands.state = ({})
        FakeCommands.failing = ({})
    }

    function monitor(name, x) {
        return { name: name, x: x, y: 0, width: 1920, height: 1080, refreshRate: 60, scale: 1 }
    }

    function commands(executable) {
        return FakeCommands.started.filter(function(args) { return args[0] === executable })
    }

    function brightnessWrites() {
        return commands("omarchy-brightness-display").filter(function(args) {
            return !(args.length === 3 && args[1] === "--monitor")
        })
    }

    function test_workers_expire_independently() {
        var service = createTemporaryObject(displayService, this)
        service.startDdcPoll([], Date.now())
        service.startScdcPoll([], Date.now())
        tryVerify(function() { return commands("python3").filter(a => a[3] === "ddc-worker").length === 2 })
        service._handleWorkerLine(JSON.stringify({id: service.ddcPollReqId, code: 1}), false)
        wait(200)
        verify(service.scdcPollBusy)
        service.startDdcPoll([], Date.now())
        tryVerify(function() { return commands("python3").filter(a => a[3] === "ddc-worker").length === 3 }, 500)
    }

    function test_attach_tv_data() {
        return [
            { tag: "layout_already_matches", needsApply: false },
            { tag: "automatic_apply_succeeds", needsApply: true }
        ]
    }

    function test_attach_tv(data) {
        var service = createTemporaryObject(displayService, this)
        verify(service)
        var existing = [monitor("HDMI-A-1", 0), monitor("eDP-1", 1920)]
        var attached = existing.concat([monitor("DP-2", 3840)])
        var savedPlan = Model.planFromLive(attached, {})
        savedPlan[0].brightness = 41
        savedPlan[1].brightness = 40
        var nightLight = { enabled: true, kelvin: 3200 }
        var memory = Model.remember({}, savedPlan, "", { textSize: 16, nightLight: nightLight })
        // Keep the saved setup-wide preferences, with no brightness profile for the TV.
        delete memory.monitors[savedPlan[2].fp]
        FakeCommands.state = { monitors: attached, memory: memory }

        service.loaded = true
        service.memory = memory
        service.monitors = existing
        var previousTopology = service.topologySignature(service.livePlan)
        service.lastPrefsTopology = previousTopology
        service.monitors = data.needsApply ? existing.concat([monitor("DP-2", 0)]) : attached

        service.reconcile()

        tryVerify(function() {
            return !service.reconcileInFlight && !service.currentJob && !service.brightnessBusy
        })
        verify(service.lastPrefsTopology !== previousTopology)
        compare(commands("python3").filter(function(args) { return args[3] === "apply" }).length,
                data.needsApply ? 1 : 0)
        compare(commands("omarchy-display-text-size"), [["omarchy-display-text-size", "16"]])
        compare(service.liveNightLight, nightLight)
        compare(brightnessWrites(), [], "Unexpected brightness writes on attach")
    }

    function test_steady_state_ddc_poll_does_not_cascade_live_plan() {
        var service = createTemporaryObject(displayService, this)
        verify(service)
        var mon = [monitor("eDP-1", 0), monitor("HDMI-A-1", 1920)]
        var savedPlan = Model.planFromLive(mon, {})
        var memory = Model.remember({}, savedPlan, "")
        service.monitors = mon
        service.memory = memory
        service.loaded = true
        service.liveDpms = { "eDP-1": true, "HDMI-A-1": true }

        var fp = savedPlan[1].fp
        var baseState = {
            state: "WATCHING", mode: "scdc", connector: "HDMI-A-1",
            expected: "", pausedCode: "", pausedReason: "",
            otherStreak: 0, failStreak: 0, held: false, lastPollAt: 1000
        }
        var s1 = {}; s1[fp] = baseState
        service.ddcStates = s1

        var livePlanFires = 0
        var ddcOffFires = 0
        var statusSerialBefore = service.ddcStatusSerial
        service.livePlanChanged.connect(function() { livePlanFires++ })
        service.ddcOffChanged.connect(function() { ddcOffFires++ })

        // Simulate 5 steady-state 2s SCDC ticks that only advance lastPollAt
        // and return the same DPMS map.
        for (var i = 0; i < 5; i++) {
            var nextStates = {}
            nextStates[fp] = Object.assign({}, baseState, { lastPollAt: 3000 + i * 2000 })
            service.ddcStates = nextStates
            service.finishPollBatch(0, {
                ok: true, dpmsKnown: true, globalIdle: false,
                dpms: { "eDP-1": true, "HDMI-A-1": true },
                dpmsAtMs: 5000 + i * 2000,
                readings: {}, suspendMs: 0
            }, [], service.ddcPollEpoch, 3000 + i * 2000)
        }
        compare(livePlanFires, 0)
        compare(ddcOffFires, 0)
        compare(service.ddcStatusSerial, statusSerialBefore)
    }

    function helperCalls(verb) {
        return commands("python3").filter(function(args) { return args[3] === verb }).length
    }

    function test_failed_revert_keeps_plan_reports_error_and_retries() {
        var service = createTemporaryObject(displayService, this)
        verify(service)
        var mon = [monitor("eDP-1", 0), monitor("HDMI-A-1", 1920)]
        var previous = Model.planFromLive(mon, {})
        var prefs = { openedTextSize: 12 }
        FakeCommands.state = { monitors: mon, memory: {} }
        service.confirming = true
        service.revertPlan = previous
        service.revertPrefs = prefs
        FakeCommands.failing = ({ revert: true })

        service.revert()

        tryVerify(function() { return !service.revertInFlight && service.revertFailed })
        compare(service.revertPlan, previous)
        compare(service.revertPrefs, prefs)
        verify(service.lastError.indexOf("Could not restore") === 0, service.lastError)
        compare(helperCalls("revert"), 1)
        // Unresolved rollback failure reports busy to dev restore and blocks new Apply.
        var wakeBefore = JSON.parse(service.wakeStatusJson())
        verify(wakeBefore.busy)
        verify(wakeBefore.revertFailed)
        service.applyFromPanel(previous, {}, null)
        compare(helperCalls("apply"), 0)
        compare(service.revertPlan, previous)
        verify(service.revertFailed)

        // The overlay's retry succeeds once the helper does: only then is the plan dropped.
        FakeCommands.failing = ({})
        service.retryRevert()
        tryVerify(function() { return service.revertPlan === null })
        verify(!service.revertFailed)
        compare(service.revertPrefs, null)
        compare(service.lastError, "")
        verify(!JSON.parse(service.wakeStatusJson()).busy)
        compare(helperCalls("revert"), 2)

        // Dismissing a failed revert clears the retry state without crashing.
        service.confirming = true
        service.revertPlan = previous
        service.revertPrefs = prefs
        FakeCommands.failing = ({ revert: true })
        service.revert()
        tryVerify(function() { return !service.revertInFlight && service.revertFailed })
        service.dismissRevertFailure()
        verify(!service.revertFailed)
        compare(service.revertPlan, null)
        compare(service.revertPrefs, null)
    }

    function test_successful_revert_clears_plan() {
        var service = createTemporaryObject(displayService, this)
        service.confirming = true
        service.revertPlan = Model.planFromLive([monitor("eDP-1", 0)], {})
        service.revertPrefs = ({})
        service.revert()
        tryVerify(function() { return service.revertPlan === null && !service.revertInFlight })
        verify(!service.revertFailed)
        compare(service.lastError, "")
    }

    function test_persist_failure_rollback_keeps_plan_until_restore_succeeds() {
        var service = createTemporaryObject(displayService, this)
        var rollback = Model.planFromLive([monitor("eDP-1", 0)], {})
        var mon = [monitor("eDP-1", 0), monitor("HDMI-A-1", 1920)]
        var plan = Model.planFromLive(mon, {})
        service.monitors = mon
        service.loaded = true
        FakeCommands.state = { monitors: mon, memory: {} }
        FakeCommands.failing = ({ persist: true, revert: true })

        service.commit(plan, {}, rollback, null)

        tryVerify(function() { return service.revertFailed && !service.revertInFlight })
        compare(service.revertPlan, rollback)
        verify(service.lastError.indexOf("Could not restore") === 0, service.lastError)

        FakeCommands.failing = ({})
        service.retryRevert()
        tryVerify(function() { return service.revertPlan === null })
        verify(!service.revertFailed)
    }

    function test_nightlight_coalesces_queued_updates_and_idle_timer_stops_without_externals() {
        var service = createTemporaryObject(displayService, this)
        verify(service)
        service.monitors = [monitor("eDP-1", 0)]
        service.loaded = true
        compare(service.ddcEffectiveInterval, 0)

        // Hold currentJob busy so subsequent setNightLight calls queue and coalesce.
        service.currentJob = { args: ["state"], input: null, done: null }
        service.setNightLight(true, 3200, null)
        service.setNightLight(true, 3500, null)
        service.setNightLight(true, 3900, null)
        compare(service.jobs.length, 1)
        compare(service.jobs[0].args, ["nightlight", "on", "3900"])
        service.currentJob = null
    }
}
"""


class DisplayServiceTest(unittest.TestCase):
    def test_hotplug_preferences(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            imports = directory / "imports"
            for module, types in STUB_MODULES.items():
                stub = imports.joinpath(*module.split("."))
                stub.mkdir(parents=True, exist_ok=True)
                qmldir = [f"module {module}"]
                for qml_type, body in types.items():
                    filename = qml_type.split()[-1] + ".qml"
                    singleton = "pragma Singleton\n" if qml_type.startswith("singleton ") else ""
                    (stub / filename).write_text(f"{singleton}import QtQuick\n{body}\n")
                    qmldir.append(f"{qml_type} {filename}")
                (stub / "qmldir").write_text("\n".join(qmldir) + "\n")

            # Strip only WlrLayershell attached properties from the never-instantiated
            # overlay delegates so qmltestrunner loads DisplayService with pure QML stubs.
            staged = directory / "staged"
            staged.mkdir()
            raw_service = (DISPLAYS / "DisplayService.qml").read_text()
            stripped, count = WLR_ATTACHED_RE.subn("", raw_service)
            self.assertGreater(count, 0, "Expected WlrLayershell properties in DisplayService.qml")
            stripped = stripped.replace("interval: 45000", "interval: 50")
            model_uri = (DISPLAYS / "DisplayModel.js").as_uri()
            stripped = stripped.replace('import "DisplayModel.js" as Model', f'import "{model_uri}" as Model', 1)
            (staged / "DisplayService.qml").write_text(stripped)

            fixture = directory / "tst_display_service.qml"
            fixture.write_text(QML.replace("STAGED", staged.as_uri()).replace("MODEL", model_uri))
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture), "-import", str(imports)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "XDG_RUNTIME_DIR": tmp, "XDG_CACHE_HOME": tmp},
                capture_output=True, text=True, timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
