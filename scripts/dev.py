#!/usr/bin/env python3
"""Opt-in development deployment; never write the production plugin folder."""
import argparse
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import signal
import stat
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
PLUGIN_ID = "dicey.bar"
KIND = "bar"
EXCLUDED = {".git", ".dev", ".venv", ".serena", ".opencode", "__pycache__",
            "docs", "tests", "scripts", "mockups", "preview", "node_modules"}
MARKER = ".dicey-development"


def command(*args):
    # A plugin reload tears down and rebuilds every bar and panel across all
    # monitors, which can exceed omarchy-shell's 2s default IPC timeout.
    env = os.environ.copy()
    env.setdefault("OMARCHY_SHELL_IPC_TIMEOUT", "15s")
    return subprocess.run(args, check=True, capture_output=True, text=True, timeout=60, env=env).stdout.strip()


def snapshot(root):
    """Read runtime files only; reject symlinks rather than follow them."""
    files = {}
    for directory, dirs, names in os.walk(root, followlinks=False):
        dirs[:] = sorted(d for d in dirs if d not in EXCLUDED and not d.startswith("."))
        for name in dirs + names:
            path = Path(directory) / name
            if path.is_symlink():
                raise ValueError(f"Symlink is not allowed: {path}")
        for name in sorted(names):
            path = Path(directory) / name
            if not name.startswith(".") and (path.suffix in {".qml", ".js", ".py", ".json"} or name in {"LICENSE", "THIRD_PARTY_NOTICES.md", "scrim-dither.png"}):
                files[path.relative_to(root)] = path.read_bytes()
    return files


def revision_tag(files):
    digest = hashlib.sha256()
    for relative in sorted(files):
        digest.update(str(relative).encode())
        digest.update(b"\0")
        digest.update(files[relative])
        digest.update(b"\0")
    return "r" + digest.hexdigest()[:12]


def write_stage(files, stage, plugin_id):
    dev_id = plugin_id + ".dev"
    rev = revision_tag(files)
    for relative, data in files.items():
        # Place runtime files under a content-hashed subdirectory so each edit
        # changes entryPoints URLs and bypasses Quickshell's QML component cache.
        destination = (stage / relative) if relative == Path("manifest.json") else (stage / rev / relative)
        destination.parent.mkdir(parents=True, exist_ok=True)
        # Scope quoted plugin-ID literals only; keep prose markers such as
        # display_ctl.py's "-- BEGIN dicey.bar displays" aligned with production.
        if relative.suffix in {".qml", ".js", ".py", ".json"}:
            data = data.decode().replace(f'"{plugin_id}"', f'"{dev_id}"').encode()
        destination.write_bytes(data)
    manifest_path = stage / "manifest.json"
    manifest = json.loads(manifest_path.read_text())
    manifest["id"] = dev_id
    if isinstance(manifest.get("entryPoints"), dict):
        manifest["entryPoints"] = {k: f"{rev}/{v}" for k, v in manifest["entryPoints"].items()}
    if isinstance(manifest.get("name"), str):
        manifest["name"] += " (development)"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    (stage / MARKER).write_text(plugin_id + "\n")


def require_owned(target, plugin_id):
    if target.is_symlink() or not (target / MARKER).is_file() or (target / MARKER).read_text() != plugin_id + "\n":
        raise ValueError(f"Refusing to replace an unmanaged development folder: {target}")


def _staging_root(plugins, staging_parent):
    """Prefer a staging directory on the same filesystem outside `plugins` so
    deleting old copies never floods Omarchy's recursive inotify watcher."""
    if staging_parent is not None:
        try:
            staging_parent.mkdir(parents=True, exist_ok=True)
            if os.stat(staging_parent).st_dev == os.stat(plugins).st_dev:
                return staging_parent
        except OSError:
            pass
    return plugins


def _swap_in(stage, target, scratch):
    if target.exists():
        # Prefer kernel atomic RENAME_EXCHANGE (GNU mv --exchange) so `target`
        # never briefly vanishes mid-scan; fall back to two renames if absent.
        if shutil.which("mv"):
            probe = subprocess.run(
                ["mv", "--exchange", "--no-copy", "-T", "--", str(stage), str(target)],
                capture_output=True, text=True, timeout=30,
            )
            if probe.returncode == 0:
                return
        old = scratch / "previous"
        target.rename(old)
        try:
            stage.rename(target)
        except OSError:
            if old.exists():
                old.rename(target)
            raise
    else:
        stage.rename(target)


def deploy(files, plugins, plugin_id, staging_parent=None):
    target = plugins / (plugin_id + ".dev")
    plugins.mkdir(parents=True, exist_ok=True)
    if target.exists() or target.is_symlink():
        require_owned(target, plugin_id)
    stage_dir = _staging_root(plugins, staging_parent)
    with tempfile.TemporaryDirectory(prefix=".dicey-stage-", dir=stage_dir) as directory:
        scratch = Path(directory)
        stage = scratch / "plugin"
        stage.mkdir()
        write_stage(files, stage, plugin_id)
        command("omarchy", "plugin", "validate", str(stage))
        _swap_in(stage, target, scratch)
    # Do not call rescanPlugins here: moving `target` into `plugins` already
    # wakes Omarchy's 150ms debounced inotify watcher for a single clean reload.


def listed():
    return json.loads(command("omarchy", "plugin", "list", "--json"))


def rescan_until(plugin_id, present):
    # Let PluginRegistry's inotify watcher finish one reload; poll read-only and
    # only send a single fallback rescanPlugins if discovery hasn't settled.
    start = time.monotonic()
    deadline = start + 25
    fallback_sent = False
    while True:
        try:
            if any(row["id"] == plugin_id for row in listed()) == present:
                return
            if not fallback_sent and time.monotonic() - start >= 1.5:
                command("omarchy-shell", "shell", "rescanPlugins")
                fallback_sent = True
        except (subprocess.SubprocessError, ValueError):
            if time.monotonic() >= deadline:
                raise
        if time.monotonic() >= deadline:
            raise ValueError(f"Shell discovery did not settle for {plugin_id}")
        time.sleep(0.25)


def _remove_quietly(target, plugins, staging_parent):
    stage_dir = _staging_root(plugins, staging_parent)
    try:
        with tempfile.TemporaryDirectory(prefix=".dicey-remove-", dir=stage_dir) as trash:
            target.rename(Path(trash) / "plugin")
            return
    except OSError as exc:
        if exc.errno != errno.EXDEV:
            raise
    shutil.rmtree(target)


def _query_wake_status():
    try:
        raw = str(command("omarchy-shell", "omarchy.monitor", "wakeStatus") or "").strip()
        data = json.loads(raw)
        return data if isinstance(data, dict) else None
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def _wake_settled(status):
    return (
        not status.get("pausedCount")
        and not status.get("parkedCount")
        and not status.get("busy")
    )


_WAKE_RETRY_HINT = (
    "Run 'omarchy-shell omarchy.monitor wakeDisplays' and re-run 'scripts/dev.py restore'; "
    "the dev bar and recovery journal are kept until displays are recovered."
)


def _wake_dev_displays():
    """Wake any input-paused monitors while dicey.bar.dev is still active and
    wait until DisplayService reports zero paused/parked/busy displays before
    unloading the dev bar. Raises (so restore keeps the dev bar and journal) if
    the wake request fails or recovery cannot be confirmed."""
    try:
        reply = str(command("omarchy-shell", "omarchy.monitor", "wakeDisplays") or "").strip()
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError(
            f"Refusing to unload dicey.bar.dev: the display wake request failed ({exc}). {_WAKE_RETRY_HINT}"
        ) from exc
    status = _query_wake_status()
    if status is not None:
        if _wake_settled(status):
            return
        # Allow a 10 s Apply confirmation overlay to finish/revert cleanly.
        timeout = 13.0 if status.get("confirming") else 5.0
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            time.sleep(0.25)
            status = _query_wake_status()
            if status is None:
                # A pause is known: only a settled answer lets the bar unload.
                continue
            if status.get("pausedCount") and not status.get("confirming"):
                try:
                    command("omarchy-shell", "omarchy.monitor", "wakeDisplays")
                except (OSError, subprocess.SubprocessError):
                    pass
            if _wake_settled(status):
                return
        raise RuntimeError(
            "Refusing to unload dicey.bar.dev while displays are still paused, parked, "
            "or waiting on an Apply confirmation. Finish or cancel confirmation. " + _WAKE_RETRY_HINT
        )
    if not reply.startswith("woke "):
        raise RuntimeError(
            f"Refusing to unload dicey.bar.dev: unexpected wake reply {reply!r} and no wake status. "
            + _WAKE_RETRY_HINT
        )
    deadline = time.monotonic() + 3.0
    while time.monotonic() < deadline:
        try:
            mons = json.loads(command("hyprctl", "monitors", "all", "-j"))
            if isinstance(mons, list) and all(
                not m.get("disabled") and str(m.get("mirrorOf") or "none").lower() == "none"
                for m in mons if isinstance(m, dict) and m.get("name")
            ):
                return
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
        time.sleep(0.25)
    raise RuntimeError(
        "Refusing to unload dicey.bar.dev: Hyprland still reports a disabled or mirrored display "
        "after the wake request. " + _WAKE_RETRY_HINT
    )


def read_shell_bar(omarchy_config):
    """Classify the "bar" subtree of shell.json without ever writing to it.
    Uses O_NONBLOCK + S_ISREG so a FIFO or non-regular file never hangs the read."""
    try:
        fd = os.open(omarchy_config / "shell.json", os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
    except FileNotFoundError:
        return {"status": "absent"}
    except OSError:
        return {"status": "unreadable"}
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return {"status": "unreadable"}
        with os.fdopen(fd, "rb") as handle:
            fd = -1
            data = json.loads(handle.read())
    except (OSError, ValueError, RecursionError):
        return {"status": "unreadable"}
    finally:
        if fd >= 0:
            os.close(fd)
    if not isinstance(data, dict):
        return {"status": "unreadable"}
    if "bar" not in data:
        return {"status": "absent"}
    canonical = json.dumps(data["bar"], sort_keys=True, separators=(",", ":"))
    return {"status": "present", "bar": data["bar"], "sha256": hashlib.sha256(canonical.encode()).hexdigest()}


def backup_shell_bar(omarchy_config, state_fd, plugin_id):
    """Snapshot the pre-session `bar` into the private state directory and
    return the journal entry. Never fails the session: shell.json is read-only."""
    current = read_shell_bar(omarchy_config)
    if current["status"] != "present":
        return {"status": current["status"]}
    name = f"{plugin_id}.bar-backup-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(3)}.json"
    tmp = f".{name}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=state_fd)
    try:
        with os.fdopen(fd, "w") as handle:
            handle.write(json.dumps(current["bar"], indent=2) + "\n")
        os.replace(tmp, name, src_dir_fd=state_fd, dst_dir_fd=state_fd)
    except BaseException:
        try:
            os.unlink(tmp, dir_fd=state_fd)
        except OSError:
            pass
        raise
    return {"status": "present", "sha256": current["sha256"], "backup": name}


def check_shell_bar(initial, omarchy_config, state_fd, state_dir):
    """Compare shell.json's `bar` with the pre-session snapshot: drop the backup
    when unchanged, otherwise keep it and return a one-line notice."""
    status = initial.get("status")
    current = read_shell_bar(omarchy_config)
    cur_status = current["status"]
    if status == "present":
        backup = initial["backup"]
        if cur_status == "present" and current.get("sha256") == initial["sha256"]:
            try:
                os.unlink(backup, dir_fd=state_fd)
            except OSError:
                pass
            return None
        path = state_dir / backup
        if cur_status == "present":
            return f"The bar config in shell.json changed during the dev session; pre-session backup kept at {path}"
        if cur_status == "absent":
            return f"The bar config in shell.json was removed during the dev session; pre-session backup kept at {path}"
        return f"shell.json became unreadable during the dev session; pre-session bar backup kept at {path}"
    if status == "absent" and cur_status != "absent":
        if cur_status == "present":
            return "A bar config was added to shell.json during the dev session (none was present before)."
        return "shell.json became unreadable during the dev session (no bar config was present before)."
    return None


def restore(journal, plugins, plugin_id, staging_parent=None, omarchy_config=None, state_fd=None, state_dir=None):
    if not journal.exists():
        raise ValueError("No development session to restore.")
    session = json.loads(journal.read_text())
    previous = session["previous"]
    dev_id = plugin_id + ".dev"
    target = plugins / dev_id
    if target.exists() or target.is_symlink():
        require_owned(target, plugin_id)
    dev_active = any(row["id"] == dev_id and row["enabled"] for row in listed())
    if KIND == "bar" and dev_active:
        _wake_dev_displays()
    if KIND != "bar" and dev_active:
        command("omarchy", "plugin", "disable", dev_id)
    command("omarchy", "plugin", "enable", previous)
    if target.exists():
        _remove_quietly(target, plugins, staging_parent)
    rescan_until(dev_id, False)
    if session.get("host_notifications_was_enabled"):
        command("omarchy", "plugin", "enable", "omarchy.notifications")
    # Only after the dev bar is gone, so a failed restore keeps its backup for a retry.
    notice = None
    if (KIND == "bar" and "bar_snapshot" in session and omarchy_config is not None
            and state_fd is not None and state_dir is not None):
        notice = check_shell_bar(session["bar_snapshot"], omarchy_config, state_fd, state_dir)
    journal.unlink()
    print(f"Restored {previous}; production plugin files were not modified.", flush=True)
    if notice:
        print(notice, flush=True)


def seed_dev_state(state_base):
    """Copy production display state into the isolated dev state directory on
    session start so dev mode begins from current settings without touching
    production files. Always validates the dev state directory and opens source
    files relative to a verified directory fd with O_NOFOLLOW."""
    dev_dir = state_base / "dicey-bar-dev"
    dev_fd = open_state(dev_dir)
    try:
        prod = state_base / "dicey-bar"
        try:
            prod_fd = os.open(prod, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        except FileNotFoundError:
            # No production state yet: the dev session starts empty too.
            for name in ("displays.json", "ddc.json"):
                try:
                    os.unlink(name, dir_fd=dev_fd)
                except FileNotFoundError:
                    pass
            return
        except OSError:
            return
        try:
            prod_info = os.fstat(prod_fd)
            if prod_info.st_uid != os.getuid() or prod_info.st_mode & 0o022:
                return
            for name in ("displays.json", "ddc.json"):
                try:
                    src_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=prod_fd)
                except FileNotFoundError:
                    # Production has none: drop the dev copy so an older dev
                    # session's state is never mixed with current production.
                    try:
                        os.unlink(name, dir_fd=dev_fd)
                    except FileNotFoundError:
                        pass
                    continue
                except OSError:
                    continue
                try:
                    if not stat.S_ISREG(os.fstat(src_fd).st_mode):
                        continue
                    with os.fdopen(src_fd, "rb") as src_handle:
                        src_fd = -1
                        data = src_handle.read()
                finally:
                    if src_fd >= 0:
                        os.close(src_fd)
                tmp = f".{name}.seed.{os.getpid()}"
                fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=dev_fd)
                try:
                    with os.fdopen(fd, "wb") as handle:
                        handle.write(data)
                    os.replace(tmp, name, src_dir_fd=dev_fd, dst_dir_fd=dev_fd)
                except BaseException:
                    try:
                        os.unlink(tmp, dir_fd=dev_fd)
                    except OSError:
                        pass
                    raise
        finally:
            os.close(prod_fd)
    finally:
        os.close(dev_fd)


def open_state(path):
    """Open the state directory only if no other account can plant entries in it."""
    refusal = f"Refusing a development state directory that is not private to you: {path}"
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        raise ValueError(refusal) from None
    info = os.fstat(fd)
    if info.st_uid != os.getuid() or info.st_mode & 0o022:
        os.close(fd)
        raise ValueError(refusal)
    return fd


def interrupted(_signum, _frame):
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["start", "restore"])
    args = parser.parse_args()
    # Recovery must work even while the source manifest is broken or missing.
    plugin_id = PLUGIN_ID
    kind = KIND
    # Same fallback as the state directory: an empty XDG_CONFIG_HOME means unset.
    omarchy_config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "omarchy"
    plugins = omarchy_config / "plugins"
    # Same fallback as the helper: an empty XDG_STATE_HOME means unset.
    state_base = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    state = state_base / "omarchy/development"
    state_fd = open_state(state)  # Kept open for the process lifetime.
    # Use the verified directory itself, so a swapped path cannot redirect writes.
    journal = Path(f"/proc/self/fd/{state_fd}") / (plugin_id + ".json")
    lock_fd = os.open(plugin_id + ".lock", os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600,
                      dir_fd=state_fd)
    with os.fdopen(lock_fd, "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.exit(1, "Development is already running. Stop it with Ctrl+C in its terminal.\n")
        if args.action == "restore":
            restore(journal, plugins, plugin_id, staging_parent=state,
                    omarchy_config=omarchy_config, state_fd=state_fd, state_dir=state)
            return
        if journal.exists():
            parser.exit(1, "An interrupted session exists. Run scripts/dev.py restore first.\n")
        target = plugins / (plugin_id + ".dev")
        if target.exists() or target.is_symlink():
            parser.exit(1, f"Development folder already exists; inspect it before continuing: {target}\n")
        installed = listed()
        previous = [row["id"] for row in installed if kind in row["kinds"] and row["enabled"]]
        if len(previous) != 1:
            parser.exit(1, f"Expected one enabled {kind}; found {previous}. No activation changed.\n")
        files = snapshot(ROOT)
        seed_dev_state(state_base)
        record = {"previous": previous[0]}
        disable_host_notifications = False
        if kind == "bar":
            # Read-only: shell.json is never written, only compared on restore.
            record["bar_snapshot"] = backup_shell_bar(omarchy_config, state_fd, plugin_id)
            current_bar = read_shell_bar(omarchy_config)
            island_disabled = (current_bar.get("status") == "present"
                               and isinstance(current_bar.get("bar"), dict)
                               and current_bar["bar"].get("notificationIsland") is False)
            host_notifs_enabled = any(row["id"] == "omarchy.notifications" and row["enabled"] for row in installed)
            if host_notifs_enabled and not island_disabled:
                record["host_notifications_was_enabled"] = True
                disable_host_notifications = True
        journal.write_text(json.dumps(record) + "\n")
        signal.signal(signal.SIGTERM, interrupted)
        signal.signal(signal.SIGINT, interrupted)
        try:
            deploy(files, plugins, plugin_id, staging_parent=state)
            rescan_until(plugin_id + ".dev", True)
            if kind == "menu":
                command("omarchy", "plugin", "disable", previous[0])
            if disable_host_notifications:
                command("omarchy", "plugin", "disable", "omarchy.notifications")
            command("omarchy", "plugin", "enable", plugin_id + ".dev")
            if kind == "bar":
                # Omarchy's initial PluginBarWidgetRegistryApi.createObject()
                # strips QQmlComponent pointers inside its initial property map
                # until syncPluginApis() reassigns `widgets` on a rescan.
                command("omarchy-shell", "shell", "rescanPlugins")
            print(f"Development active: {plugin_id}.dev from {ROOT}\nCtrl+C restores {previous[0]}.", flush=True)
            while True:
                time.sleep(0.5)
                try:
                    changed = snapshot(ROOT)
                    if changed != files:
                        deploy(changed, plugins, plugin_id, staging_parent=state)
                        files = changed
                        print("Development copy updated.", flush=True)
                except (OSError, ValueError, subprocess.SubprocessError) as error:
                    print(f"Update rejected; fix the source and save again: {getattr(error, 'stderr', None) or error}", flush=True)
        except KeyboardInterrupt:
            pass
        finally:
            # Keep the journal on failure so restore can be retried, including
            # after a shell crash or an uncatchable termination.
            restore(journal, plugins, plugin_id, staging_parent=state,
                    omarchy_config=omarchy_config, state_fd=state_fd, state_dir=state)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit(getattr(error, "stderr", None) or str(error))
