"""Development deployment tests use temporary folders and mocked shell IPC."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("development", ROOT / "scripts/dev.py")
dev = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(dev)
PLUGIN_ID = json.loads((ROOT / "manifest.json").read_text())["id"]
SETTLED_WAKE = json.dumps({"pausedCount": 0, "parkedCount": 0, "busy": False, "confirming": False})


def _settled_cmd(*args):
    if args[-1] == "wakeDisplays":
        return "woke 0"
    if args[-1] == "wakeStatus":
        return SETTLED_WAKE
    return ""


class DevelopmentTest(unittest.TestCase):
    def test_recovery_does_not_require_a_working_source_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory) / "omarchy/development"
            state.mkdir(parents=True)
            journal = state / (PLUGIN_ID + ".json")
            journal.write_text(json.dumps({"previous": PLUGIN_ID}))
            with patch.dict(os.environ, {"XDG_STATE_HOME": directory, "XDG_CONFIG_HOME": directory}), \
                 patch.object(dev, "ROOT", Path(directory) / "missing-source"), \
                 patch.object(sys, "argv", ["dev.py", "restore"]), patch.object(dev, "listed", return_value=[]), \
                 patch.object(dev, "command"), patch.object(dev, "rescan_until"):
                dev.main()
            self.assertFalse(journal.exists())

    def test_state_directory_others_can_plant_entries_in_is_refused(self):
        # Another account must not be able to redirect the lock or journal writes.
        for shared in ("writable", "symlinked"):
            with self.subTest(shared), tempfile.TemporaryDirectory() as directory:
                victim = Path(directory) / "private.txt"
                victim.write_text("keep\n")
                planted = Path(directory) / "planted"
                planted.mkdir()
                planted.chmod(0o777)
                for name in (PLUGIN_ID + ".lock", PLUGIN_ID + ".json"):
                    (planted / name).symlink_to(victim)
                state = Path(directory) / "omarchy/development"
                state.parent.mkdir()
                if shared == "writable":
                    planted.rename(state)
                else:
                    state.symlink_to(planted)
                with patch.dict(os.environ, {"XDG_STATE_HOME": directory, "XDG_CONFIG_HOME": directory}), \
                     patch.object(sys, "argv", ["dev.py", "restore"]), patch.object(dev, "listed", return_value=[]), \
                     patch.object(dev, "command") as command, patch.object(dev, "rescan_until"):
                    with self.assertRaisesRegex(ValueError, "not private"):
                        dev.main()
                self.assertEqual(victim.read_text(), "keep\n")
                command.assert_not_called()

    def test_runtime_snapshot_excludes_tooling_and_scopes_development_id(self):
        files = dev.snapshot(ROOT)
        self.assertFalse(any(set(path.parts) & dev.EXCLUDED for path in files))
        self.assertIn(Path("notifications/scrim-dither.png"), files)
        self.assertNotIn(Path("preview.png"), files)
        with tempfile.TemporaryDirectory() as directory:
            stage = Path(directory)
            dev.write_stage(files, stage, PLUGIN_ID)
            manifest = json.loads((stage / "manifest.json").read_text())
            self.assertEqual(manifest["id"], PLUGIN_ID + ".dev")
            rev = dev.revision_tag(files)
            self.assertTrue(manifest["entryPoints"]["bar"].startswith(rev + "/"))
            self.assertTrue((stage / manifest["entryPoints"]["bar"]).is_file())
            for path in stage.rglob("*.qml"):
                self.assertNotIn('"' + PLUGIN_ID + '"', path.read_text())
            ctl_files = list(stage.rglob("display_ctl.py"))
            self.assertEqual(len(ctl_files), 1)
            self.assertIn(f'-- BEGIN {PLUGIN_ID} displays', ctl_files[0].read_text())

    def test_symlinks_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "linked.qml").symlink_to(ROOT / "manifest.json")
            with self.assertRaisesRegex(ValueError, "Symlink"):
                dev.snapshot(root)

    def test_invalid_update_preserves_previous_development_and_production(self):
        files = dev.snapshot(ROOT)
        with tempfile.TemporaryDirectory() as directory:
            plugins = Path(directory)
            production = plugins / PLUGIN_ID
            production.mkdir()
            (production / "sentinel").write_text("stable")
            with patch.object(dev, "command"):
                dev.deploy(files, plugins, PLUGIN_ID)
            target = plugins / (PLUGIN_ID + ".dev")
            before = (target / "manifest.json").read_bytes()
            with patch.object(dev, "command", side_effect=subprocess.CalledProcessError(1, "validate")):
                with self.assertRaises(subprocess.CalledProcessError):
                    dev.deploy(files, plugins, PLUGIN_ID)
            self.assertEqual((target / "manifest.json").read_bytes(), before)
            self.assertEqual((production / "sentinel").read_text(), "stable")

    def test_unmanaged_development_folder_is_not_replaced(self):
        with tempfile.TemporaryDirectory() as directory:
            plugins = Path(directory)
            (plugins / (PLUGIN_ID + ".dev")).mkdir()
            with self.assertRaisesRegex(ValueError, "unmanaged"):
                dev.deploy(dev.snapshot(ROOT), plugins, PLUGIN_ID)

    def test_start_restores_previous_activation_on_interrupt(self):
        kind = "bar" if PLUGIN_ID == "dicey.bar" else "menu"
        rows = [{"id": PLUGIN_ID, "kinds": [kind], "enabled": True}]
        active = [{"id": PLUGIN_ID + ".dev", "kinds": [kind], "enabled": True}]
        with tempfile.TemporaryDirectory() as directory:
            env = {"XDG_CONFIG_HOME": directory + "/config", "XDG_STATE_HOME": directory + "/state"}
            with patch.dict(os.environ, env), patch.object(sys, "argv", ["dev.py", "start"]), \
                 patch.object(dev, "listed", side_effect=[rows, active]), \
                 patch.object(dev, "command", side_effect=_settled_cmd) as command, patch.object(dev, "rescan_until"), patch.object(dev.signal, "signal"), \
                 patch.object(dev.time, "sleep", side_effect=KeyboardInterrupt):
                dev.main()
            calls = [call.args for call in command.call_args_list]
            self.assertIn(("omarchy", "plugin", "enable", PLUGIN_ID + ".dev"), calls)
            if kind == "bar":
                self.assertNotIn(("omarchy", "plugin", "disable", PLUGIN_ID + ".dev"), calls)
                self.assertIn(("omarchy-shell", "shell", "rescanPlugins"), calls)
            else:
                self.assertIn(("omarchy", "plugin", "disable", PLUGIN_ID + ".dev"), calls)
            self.assertIn(("omarchy", "plugin", "enable", PLUGIN_ID), calls)
            self.assertFalse((Path(env["XDG_CONFIG_HOME"]) / "omarchy/plugins" / (PLUGIN_ID + ".dev")).exists())
            self.assertFalse((Path(env["XDG_STATE_HOME"]) / "omarchy/development" / (PLUGIN_ID + ".json")).exists())

    def test_start_disables_and_restores_host_notifications_when_enabled(self):
        rows = [
            {"id": PLUGIN_ID, "kinds": ["bar"], "enabled": True},
            {"id": "omarchy.notifications", "kinds": ["service"], "enabled": True},
        ]
        active = [{"id": PLUGIN_ID + ".dev", "kinds": ["bar"], "enabled": True}]
        with tempfile.TemporaryDirectory() as directory:
            env = {"XDG_CONFIG_HOME": directory + "/config", "XDG_STATE_HOME": directory + "/state"}
            with patch.dict(os.environ, env), patch.object(sys, "argv", ["dev.py", "start"]), \
                 patch.object(dev, "listed", side_effect=[rows, active]), \
                 patch.object(dev, "command", side_effect=_settled_cmd) as command, patch.object(dev, "rescan_until"), patch.object(dev.signal, "signal"), \
                 patch.object(dev.time, "sleep", side_effect=KeyboardInterrupt):
                dev.main()
            calls = [call.args for call in command.call_args_list]
            self.assertIn(("omarchy", "plugin", "disable", "omarchy.notifications"), calls)
            self.assertIn(("omarchy", "plugin", "enable", "omarchy.notifications"), calls)
            self.assertLess(
                calls.index(("omarchy", "plugin", "disable", "omarchy.notifications")),
                calls.index(("omarchy", "plugin", "enable", PLUGIN_ID + ".dev")),
            )
            self.assertGreater(
                calls.index(("omarchy", "plugin", "enable", "omarchy.notifications")),
                calls.index(("omarchy", "plugin", "enable", PLUGIN_ID)),
            )

    def test_start_leaves_already_disabled_host_notifications_disabled(self):
        rows = [
            {"id": PLUGIN_ID, "kinds": ["bar"], "enabled": True},
            {"id": "omarchy.notifications", "kinds": ["service"], "enabled": False},
        ]
        active = [{"id": PLUGIN_ID + ".dev", "kinds": ["bar"], "enabled": True}]
        with tempfile.TemporaryDirectory() as directory:
            env = {"XDG_CONFIG_HOME": directory + "/config", "XDG_STATE_HOME": directory + "/state"}
            with patch.dict(os.environ, env), patch.object(sys, "argv", ["dev.py", "start"]), \
                 patch.object(dev, "listed", side_effect=[rows, active]), \
                 patch.object(dev, "command", side_effect=_settled_cmd) as command, patch.object(dev, "rescan_until"), patch.object(dev.signal, "signal"), \
                 patch.object(dev.time, "sleep", side_effect=KeyboardInterrupt):
                dev.main()
            calls = [call.args for call in command.call_args_list]
            self.assertNotIn(("omarchy", "plugin", "disable", "omarchy.notifications"), calls)
            self.assertNotIn(("omarchy", "plugin", "enable", "omarchy.notifications"), calls)

    def test_start_leaves_host_notifications_enabled_when_island_disabled_in_shell_json(self):
        rows = [
            {"id": PLUGIN_ID, "kinds": ["bar"], "enabled": True},
            {"id": "omarchy.notifications", "kinds": ["service"], "enabled": True},
        ]
        active = [{"id": PLUGIN_ID + ".dev", "kinds": ["bar"], "enabled": True}]
        with tempfile.TemporaryDirectory() as directory:
            cfg_dir = Path(directory) / "config/omarchy"
            cfg_dir.mkdir(parents=True)
            (cfg_dir / "shell.json").write_text(json.dumps({"bar": {"id": PLUGIN_ID, "notificationIsland": False}}))
            env = {"XDG_CONFIG_HOME": directory + "/config", "XDG_STATE_HOME": directory + "/state"}
            with patch.dict(os.environ, env), patch.object(sys, "argv", ["dev.py", "start"]), \
                 patch.object(dev, "listed", side_effect=[rows, active]), \
                 patch.object(dev, "command", side_effect=_settled_cmd) as command, patch.object(dev, "rescan_until"), patch.object(dev.signal, "signal"), \
                 patch.object(dev.time, "sleep", side_effect=KeyboardInterrupt):
                dev.main()
            calls = [call.args for call in command.call_args_list]
            self.assertNotIn(("omarchy", "plugin", "disable", "omarchy.notifications"), calls)
            self.assertNotIn(("omarchy", "plugin", "enable", "omarchy.notifications"), calls)

    def test_rescan_until_waits_for_watcher_and_falls_back_once(self):
        rows = [[], [], [{"id": "x.dev", "kinds": ["bar"], "enabled": False}]]
        ticks = iter([0.0, 0.2, 2.0, 2.5, 3.0])
        with patch.object(dev, "command") as command, patch.object(dev, "listed", side_effect=rows), \
             patch.object(dev.time, "monotonic", side_effect=ticks), patch.object(dev.time, "sleep"):
            dev.rescan_until("x.dev", True)
        self.assertEqual(
            [c.args for c in command.call_args_list],
            [("omarchy-shell", "shell", "rescanPlugins")],
        )

    def test_failed_restore_keeps_recovery_journal(self):
        with tempfile.TemporaryDirectory() as directory:
            journal = Path(directory) / "session.json"
            journal.write_text(json.dumps({"previous": PLUGIN_ID}))
            with patch.object(dev, "listed", return_value=[]), \
                 patch.object(dev, "command", side_effect=subprocess.CalledProcessError(1, "enable")):
                with self.assertRaises(subprocess.CalledProcessError):
                    dev.restore(journal, Path(directory), PLUGIN_ID)
            self.assertTrue(journal.exists())

    def test_seed_dev_state_copies_production_files_without_mutating_production(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            prod = base / "dicey-bar"
            prod.mkdir(mode=0o700)
            (prod / "displays.json").write_text('{"version":1,"monitors":{"a":{}},"layouts":{}}\n')
            (prod / "ddc.json").write_text('{"version":1,"monitors":{"a":{"input":"0x11"}}}\n')
            (prod / "ignored.txt").write_text("do-not-copy\n")
            dev.seed_dev_state(base)
            dev_dir = base / "dicey-bar-dev"
            self.assertEqual((dev_dir / "displays.json").read_text(), (prod / "displays.json").read_text())
            self.assertEqual((dev_dir / "ddc.json").read_text(), (prod / "ddc.json").read_text())
            self.assertFalse((dev_dir / "ignored.txt").exists())
            # Mutating dev copy leaves production untouched.
            (dev_dir / "displays.json").write_text('{"version":1,"monitors":{},"layouts":{}}\n')
            self.assertIn('"a"', (prod / "displays.json").read_text())
            # Symlinked dev state directory is refused even when production state dir is missing.
            victim = base / "victim"
            victim.mkdir(mode=0o700)
            for child in list(dev_dir.iterdir()):
                child.unlink()
            dev_dir.rmdir()
            dev_dir.symlink_to(victim)
            for child in list(prod.iterdir()):
                child.unlink()
            prod.rmdir()
            with self.assertRaisesRegex(ValueError, "not private"):
                dev.seed_dev_state(base)

    def test_seed_dev_state_drops_dev_files_production_lacks(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            (base / "dicey-bar").mkdir(mode=0o700)
            (base / "dicey-bar" / "displays.json").write_text("{}\n")
            dev_dir = base / "dicey-bar-dev"
            dev_dir.mkdir(mode=0o700)
            (dev_dir / "ddc.json").write_text('{"monitors":{"old":{"input":"0x11"}}}\n')
            dev.seed_dev_state(base)
            self.assertEqual((dev_dir / "displays.json").read_text(), "{}\n")
            self.assertFalse((dev_dir / "ddc.json").exists())
            # No production folder at all: both dev copies go.
            (base / "dicey-bar" / "displays.json").unlink()
            (base / "dicey-bar").rmdir()
            dev.seed_dev_state(base)
            self.assertFalse((dev_dir / "displays.json").exists())

    def test_seed_dev_state_skips_fifo_without_blocking(self):
        # S4: a FIFO in production state dir must never hang seed_dev_state().
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            prod = base / "dicey-bar"
            prod.mkdir(mode=0o700)
            os.mkfifo(prod / "displays.json")
            (prod / "ddc.json").write_text('{"version":1,"monitors":{}}\n')
            dev.seed_dev_state(base)
            dev_dir = base / "dicey-bar-dev"
            self.assertFalse((dev_dir / "displays.json").exists())
            self.assertTrue((dev_dir / "ddc.json").is_file())

    def test_restore_wakes_paused_dev_displays_before_switching_bars(self):
        # S15: dev.restore() asks the active dev bar to wake paused displays
        # and waits for Hyprland readback before switching back to production.
        with tempfile.TemporaryDirectory() as directory:
            journal = Path(directory) / "session.json"
            journal.write_text(json.dumps({"previous": PLUGIN_ID}))
            active = [{"id": PLUGIN_ID + ".dev", "kinds": ["bar"], "enabled": True}]
            seen = []

            def fake_cmd(*args):
                seen.append(args)
                if args == ("omarchy-shell", "omarchy.monitor", "wakeDisplays"):
                    return "woke 1"
                if args == ("hyprctl", "monitors", "all", "-j"):
                    return json.dumps([{"name": "eDP-1", "disabled": False, "mirrorOf": "none"},
                                       {"name": "HDMI-A-1", "disabled": False, "mirrorOf": "none"}])
                return ""

            with patch.object(dev, "listed", return_value=active), \
                 patch.object(dev, "command", side_effect=fake_cmd), \
                 patch.object(dev, "rescan_until"):
                dev.restore(journal, Path(directory), PLUGIN_ID)
            wake_idx = seen.index(("omarchy-shell", "omarchy.monitor", "wakeDisplays"))
            readback_idx = seen.index(("hyprctl", "monitors", "all", "-j"))
            enable_idx = seen.index(("omarchy", "plugin", "enable", PLUGIN_ID))
            self.assertLess(wake_idx, readback_idx)
            self.assertLess(readback_idx, enable_idx)

    def test_wake_waits_out_a_confirmation_and_refuses_while_still_paused(self):
        clock = [0.0]

        def run(statuses):
            replies = iter(statuses)
            seen = []

            def fake_cmd(*args):
                seen.append(args)
                if args[-1] == "wakeStatus":
                    return json.dumps(next(replies, statuses[-1]))
                return "woke 1"

            with patch.object(dev, "command", side_effect=fake_cmd), \
                 patch.object(dev.time, "sleep", side_effect=lambda s: clock.__setitem__(0, clock[0] + s)), \
                 patch.object(dev.time, "monotonic", side_effect=lambda: clock[0]):
                dev._wake_dev_displays()
            return seen

        settled = {"pausedCount": 0, "parkedCount": 0, "busy": False, "confirming": False}
        confirming = {"pausedCount": 1, "parkedCount": 0, "busy": True, "confirming": True}
        # A pending Apply confirmation is waited out, then the wake settles.
        seen = run([confirming, confirming, settled])
        self.assertEqual(seen.count(("omarchy-shell", "omarchy.monitor", "wakeStatus")), 3)
        # A failed status query after a known pause is not taken as settled.
        with self.assertRaisesRegex(RuntimeError, "still paused"):
            run([confirming, None])
        # Still paused past the deadline: the dev bar is not unloaded.
        with self.assertRaisesRegex(RuntimeError, "still paused"):
            run([{"pausedCount": 1, "parkedCount": 0, "busy": False, "confirming": False}])

    def test_restore_keeps_dev_bar_and_journal_until_wake_is_confirmed(self):
        # Wake IPC failure, an unreadable status with an odd reply, and a Hyprland
        # readback that never confirms must all abort restore() before any unload.
        clock = [0.0]
        active = [{"id": PLUGIN_ID + ".dev", "kinds": ["bar"], "enabled": True}]
        stuck = json.dumps([{"name": "HDMI-A-1", "disabled": True, "mirrorOf": "none"}])
        cases = {
            "wake IPC fails": (subprocess.CalledProcessError(1, "wakeDisplays"), "wake request failed"),
            "wake IPC missing": (FileNotFoundError("omarchy-shell"), "wake request failed"),
            "unexpected reply": ("garbage", "unexpected wake reply"),
            "woke 0 with disabled display": ("woke 0", "disabled or mirrored display"),
            "display never recovers": ("woke 1", "disabled or mirrored display"),
        }
        for label, (wake, message) in cases.items():
            with self.subTest(label), tempfile.TemporaryDirectory() as directory:
                journal = Path(directory) / "session.json"
                journal.write_text(json.dumps({"previous": PLUGIN_ID}))
                seen = []

                def fake_cmd(*args):
                    seen.append(args)
                    if args[-1] == "wakeDisplays":
                        if isinstance(wake, BaseException):
                            raise wake
                        return wake
                    if args[-1] == "wakeStatus":
                        return "not json"
                    if args[:2] == ("hyprctl", "monitors"):
                        return stuck
                    return ""

                with patch.object(dev, "listed", return_value=active), \
                     patch.object(dev, "command", side_effect=fake_cmd), \
                     patch.object(dev, "rescan_until"), \
                     patch.object(dev.time, "sleep", side_effect=lambda s: clock.__setitem__(0, clock[0] + s)), \
                     patch.object(dev.time, "monotonic", side_effect=lambda: clock[0]):
                    with self.assertRaisesRegex(RuntimeError, message):
                        dev.restore(journal, Path(directory), PLUGIN_ID)
                self.assertTrue(journal.exists())
                self.assertNotIn(("omarchy", "plugin", "enable", PLUGIN_ID), seen)


class BarBackupTest(unittest.TestCase):
    """The pre-session `bar` safety net only ever reads shell.json."""
    BAR = {"widgets": ["b", "a"], "height": 32}

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        base = Path(directory.name)
        self.omarchy = base / "config/omarchy"
        self.omarchy.mkdir(parents=True)
        self.shell_json = self.omarchy / "shell.json"
        self.state = base / "state/omarchy/development"
        self.journal = self.state / (PLUGIN_ID + ".json")
        env = patch.dict(os.environ, {"XDG_CONFIG_HOME": str(base / "config"), "XDG_STATE_HOME": str(base / "state")})
        env.start()
        self.addCleanup(env.stop)
        self.pretty = json.dumps(self.BAR, indent=2) + "\n"

    def backups(self):
        return sorted(self.state.glob(PLUGIN_ID + ".bar-backup-*.json")) if self.state.exists() else []

    def single_backup(self):
        found = self.backups()
        self.assertEqual(len(found), 1, f"expected 1 backup, found {found}")
        return found[0]

    def write_shell(self, **top):
        self.shell_json.write_text(json.dumps({"theme": "x", **top}))

    def run_dev(self, action="start", during=None, fail_enable=False):
        rows = [{"id": PLUGIN_ID, "kinds": [dev.KIND], "enabled": True}]
        active = [{"id": PLUGIN_ID + ".dev", "kinds": [dev.KIND], "enabled": True}]

        def sleep(_seconds):
            if during:
                during()
            raise KeyboardInterrupt

        def command(*args):
            if fail_enable and args == ("omarchy", "plugin", "enable", PLUGIN_ID):
                raise subprocess.CalledProcessError(1, "enable")
            if args[-1] == "wakeDisplays":
                return "woke 0"
            if args[-1] == "wakeStatus":
                return json.dumps({"pausedCount": 0, "parkedCount": 0, "busy": False, "confirming": False})
            return ""

        listed = dict(side_effect=[rows, active]) if action == "start" else dict(return_value=active)
        out = io.StringIO()
        with patch.object(sys, "argv", ["dev.py", action]), patch.object(dev, "listed", **listed), \
             patch.object(dev, "command", side_effect=command), patch.object(dev, "rescan_until"), \
             patch.object(dev.signal, "signal"), patch.object(dev.time, "sleep", side_effect=sleep), \
             contextlib.redirect_stdout(out):
            dev.main()
        return out.getvalue()

    def test_unchanged_bar_deletes_backup_and_stays_quiet(self):
        self.write_shell(bar=self.BAR)
        original = self.shell_json.read_bytes()

        def during():
            backup = self.single_backup()
            self.assertEqual(backup.read_text(), self.pretty)
            self.assertEqual(backup.stat().st_mode & 0o777, 0o600)
            self.assertEqual(self.shell_json.read_bytes(), original)
            # Unrelated keys, key order and formatting do not count as a change.
            self.shell_json.write_text(json.dumps({"bar": dict(reversed(list(self.BAR.items()))), "other": 1}, indent=4))

        out = self.run_dev(during=during)
        self.assertEqual(self.backups(), [])
        self.assertNotIn("shell.json", out)
        self.assertIn("Restored", out)
        self.assertIn("production plugin files were not modified", out)

    def test_modified_bar_keeps_backup_and_never_writes_shell_json(self):
        self.write_shell(bar=self.BAR)
        changed = json.dumps({"bar": {"height": 40}})

        out = self.run_dev(during=lambda: self.shell_json.write_text(changed))
        backup = self.single_backup()
        self.assertEqual(backup.read_text(), self.pretty)
        self.assertEqual(self.shell_json.read_text(), changed)
        self.assertIn("shell.json", out)
        self.assertIn(str(backup), out)
        self.assertNotIn("/proc/self/fd", out)

    def test_subsequent_session_preserves_kept_backup_from_earlier_session(self):
        self.write_shell(bar=self.BAR)
        changed = json.dumps({"bar": {"height": 40}})
        self.run_dev(during=lambda: self.shell_json.write_text(changed))
        first_backup = self.single_backup()
        self.assertEqual(first_backup.read_text(), self.pretty)
        # Starting a second session that ends unchanged must not overwrite or delete the earlier backup.
        out = self.run_dev()
        self.assertNotIn("shell.json", out)
        self.assertEqual(self.backups(), [first_backup])
        self.assertEqual(first_backup.read_text(), self.pretty)

    def test_failed_restore_keeps_journal_and_backup_for_a_retry(self):
        self.write_shell(bar=self.BAR)
        changed = json.dumps({"bar": {"height": 40}})
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_dev(during=lambda: self.shell_json.write_text(changed), fail_enable=True)
        self.assertTrue(self.journal.exists())
        backup = self.single_backup()
        self.assertEqual(backup.read_text(), self.pretty)
        out = self.run_dev("restore")
        self.assertFalse(self.journal.exists())
        self.assertEqual(backup.read_text(), self.pretty)
        self.assertEqual(self.shell_json.read_text(), changed)
        self.assertIn(str(backup), out)
        self.assertNotIn("/proc/self/fd", out)

    def test_retry_after_failed_restore_cleans_up_when_bar_is_unchanged(self):
        self.write_shell(bar=self.BAR)
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_dev(fail_enable=True)
        self.assertEqual(len(self.backups()), 1)
        out = self.run_dev("restore")
        self.assertEqual(self.backups(), [])
        self.assertFalse(self.journal.exists())
        self.assertNotIn("shell.json", out)

    def test_bar_lost_or_shell_json_broken_still_restores_and_keeps_backup(self):
        for label, broken in (("invalid", "{not json"), ("no bar", '{"theme":"x"}'),
                              ("not an object", "[1]"), ("deleted", None)):
            with self.subTest(label):
                self.write_shell(bar=self.BAR)

                def during():
                    if broken is None:
                        self.shell_json.unlink()
                    else:
                        self.shell_json.write_text(broken)

                out = self.run_dev(during=during)
                self.assertFalse(self.journal.exists())
                backup = self.single_backup()
                self.assertEqual(backup.read_text(), self.pretty)
                self.assertIn("shell.json", out)
                self.assertIn(str(backup), out)
                backup.unlink()

    def test_no_bar_at_start_is_quiet_unless_one_appears(self):
        for label, initial in (("missing file", None), ("no bar key", '{"theme":"x"}')):
            with self.subTest(label):
                if initial is None:
                    self.shell_json.unlink(missing_ok=True)
                else:
                    self.shell_json.write_text(initial)
                out = self.run_dev()
                self.assertNotIn("shell.json", out)
                self.assertEqual(self.backups(), [])
                out = self.run_dev(during=lambda: self.write_shell(bar=self.BAR))
                self.assertIn("shell.json", out)
                self.assertEqual(self.backups(), [])
                self.assertFalse(self.journal.exists())

    def test_missing_config_directory_does_not_block(self):
        self.omarchy.rmdir()
        out = self.run_dev()
        self.assertIn("Restored", out)
        self.assertNotIn("shell.json", out)

    def test_symlinked_shell_json_is_snapshotted_read_only(self):
        target = self.omarchy.parent / "dotfiles-shell.json"
        target.write_text(json.dumps({"bar": self.BAR}))
        self.shell_json.symlink_to(target)
        changed = json.dumps({"bar": {"height": 40}})
        out = self.run_dev(during=lambda: target.write_text(changed))
        backup = self.single_backup()
        self.assertEqual(backup.read_text(), self.pretty)
        self.assertEqual(target.read_text(), changed)
        self.assertIn(str(backup), out)

    def test_unreadable_shell_json_at_start_never_blocks(self):
        def fifo():
            os.mkfifo(self.shell_json)

        for label, make in (("fifo", fifo),
                            ("invalid", lambda: self.shell_json.write_text("{nope")),
                            ("array", lambda: self.shell_json.write_text("[]"))):
            with self.subTest(label):
                self.shell_json.unlink(missing_ok=True)
                make()
                seen = []
                out = self.run_dev(during=lambda: seen.append(json.loads(self.journal.read_text())["bar_snapshot"]))
                self.assertEqual(seen, [{"status": "unreadable"}])
                self.assertIn("Restored", out)
                self.assertNotIn("shell.json", out)
                self.assertEqual(self.backups(), [])
                self.assertFalse(self.journal.exists())

    def test_older_journal_without_snapshot_restores_quietly(self):
        self.write_shell(bar=self.BAR)
        self.state.mkdir(parents=True, mode=0o700)
        self.journal.write_text(json.dumps({"previous": PLUGIN_ID}))
        out = self.run_dev("restore")
        self.assertNotIn("shell.json", out)
        self.assertFalse(self.journal.exists())
