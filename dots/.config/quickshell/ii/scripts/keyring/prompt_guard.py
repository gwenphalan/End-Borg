#!/usr/bin/env python3
"""Defer GNOME's keyring dialog until Quickshell and Hyprland are unlocked.

This only gates dialog activation. It never reads credentials or changes a lock.
Quickshell must finish its startup lock decision before a prompt can activate.
An unlocked compositor alone does not establish that startup authentication ended.
"""

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import time

PROMPTER = "/usr/lib/gcr-prompter"
POLL_SECONDS = 0.25


def query(arguments):
    try:
        result = subprocess.run(
            ["hyprctl", *arguments], capture_output=True, text=True,
            timeout=2, check=False,
        )
        if result.returncode == 0:
            return json.loads(result.stdout)
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass
    return None


def owned_instance(signature, runtime, uid):
    if not isinstance(signature, str) or not signature or signature in (".", ".."):
        return False
    if "/" in signature or "\\" in signature:
        return False
    try:
        runtime_info = runtime.stat()
        directory = runtime / "hypr" / signature
        directory_info = directory.stat()
        socket_info = (directory / ".socket.sock").stat()
        return (runtime_info.st_uid == uid and stat.S_ISDIR(runtime_info.st_mode)
                and directory_info.st_uid == uid and stat.S_ISDIR(directory_info.st_mode)
                and socket_info.st_uid == uid and stat.S_ISSOCK(socket_info.st_mode))
    except OSError:
        return False


def instance_signature(environment):
    uid = os.getuid()
    runtime = Path(environment.get("XDG_RUNTIME_DIR") or f"/run/user/{uid}")
    explicit = environment.get("HYPRLAND_INSTANCE_SIGNATURE")
    if explicit:
        return explicit if owned_instance(explicit, runtime, uid) else None
    instances = query(["-j", "instances"])
    if not isinstance(instances, list):
        return None
    candidates = set()
    for instance in instances:
        if not isinstance(instance, dict):
            continue
        signature = instance.get("instance")
        pid = instance.get("pid")
        if type(pid) is not int or pid <= 0:
            continue
        if not owned_instance(signature, runtime, uid):
            continue
        try:
            os.kill(pid, 0)
        except OSError:
            continue
        candidates.add(signature)
    return next(iter(candidates)) if len(candidates) == 1 else None


def lock_state(environment):
    signature = instance_signature(environment)
    if signature is None:
        return None
    value = query(["-i", signature, "-j", "locked"])
    if type(value) is bool:
        return value
    if isinstance(value, dict) and type(value.get("locked")) is bool:
        return value["locked"]
    return None


def is_other_desktop(environment):
    desktop = environment.get("XDG_CURRENT_DESKTOP", "").strip()
    return bool(desktop) and "hyprland" not in desktop.lower().split(":")


def shell_lock_state(environment):
    try:
        result = subprocess.run(
            ["qs", "-c", "ii", "ipc", "call", "lock", "promptStatus"],
            capture_output=True, text=True, timeout=2, check=False,
            env=dict(environment),
        )
        if result.returncode != 0:
            return None
        value = json.loads(result.stdout)
        if isinstance(value, dict) and value.get("startupInitialized") is False:
            return "initializing"
        if (isinstance(value, dict)
                and value.get("startupInitialized") is True
                and type(value.get("screenLocked")) is bool):
            return value["screenLocked"]
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass
    return None


def prompt_state(environment):
    signature = instance_signature(environment)
    if signature is None:
        return "waiting: compositor instance unavailable"
    session_environment = dict(environment)
    session_environment["HYPRLAND_INSTANCE_SIGNATURE"] = signature
    instances = query(["-j", "instances"])
    if not isinstance(instances, list):
        return "waiting: compositor display unavailable"
    matches = [entry for entry in instances
               if isinstance(entry, dict) and entry.get("instance") == signature]
    if len(matches) != 1:
        return "waiting: compositor display unavailable"
    display = matches[0].get("wl_socket")
    if (not isinstance(display, str) or not display.startswith("wayland-")
            or not display[8:].isdigit()):
        return "waiting: compositor display unavailable"
    session_environment["WAYLAND_DISPLAY"] = display
    shell = shell_lock_state(session_environment)
    if shell == "initializing":
        return "waiting: shell startup incomplete"
    if shell is True:
        return "waiting: shell locked"
    if shell is not False:
        return "waiting: shell status unavailable"
    compositor = lock_state(session_environment)
    if compositor is True:
        return "waiting: compositor locked"
    if compositor is not False:
        return "waiting: compositor status unavailable"
    return "releasing prompt"


def main(arguments=None, environment=None):
    environment = os.environ if environment is None else environment
    arguments = sys.argv[1:] if arguments is None else arguments
    if not is_other_desktop(environment):
        previous_state = None
        while True:
            state = prompt_state(environment)
            if state != previous_state:
                print(f"keyring prompt guard: {state}", file=sys.stderr, flush=True)
                previous_state = state
            if state == "releasing prompt":
                break
            time.sleep(POLL_SECONDS)
    os.execv(PROMPTER, [PROMPTER, *arguments])


if __name__ == "__main__":
    main()
