"""Isolated tests: no running compositor, D-Bus calls, or credentials."""

import importlib.util
import io
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

PATH = (Path(__file__).resolve().parents[1]
        / "dots/.config/quickshell/ii/scripts/keyring/prompt_guard.py")
SPEC = importlib.util.spec_from_file_location("prompt_guard", PATH)
guard = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(guard)
QUERY = guard.query


class PromptGuardTests(unittest.TestCase):
    def setUp(self):
        instances = [{"instance": "session", "wl_socket": "wayland-1"},
                     {"instance": "owned", "wl_socket": "wayland-1"}]
        query = patch.object(guard, "query", return_value=instances)
        query.start()
        self.addCleanup(query.stop)

    def test_startup_unknown_then_locked_then_unlocked(self):
        with patch.object(guard, "prompt_state", side_effect=["waiting: shell startup incomplete", "waiting: shell locked", "releasing prompt"]) as state, \
                patch.object(guard.time, "sleep") as sleep, \
                patch.object(guard.os, "execv") as execute:
            guard.main(["--component=secrets"], {})
        self.assertEqual(state.call_count, 3)
        self.assertEqual(sleep.call_count, 2)
        execute.assert_called_once_with(guard.PROMPTER,
                                      [guard.PROMPTER, "--component=secrets"])

    def test_other_desktop_does_not_wait(self):
        with patch.object(guard, "prompt_state") as state, \
                patch.object(guard.os, "execv") as execute:
            guard.main([], {"XDG_CURRENT_DESKTOP": "GNOME"})
        state.assert_not_called()
        execute.assert_called_once()

    def test_compositor_unlocked_before_shell_startup_does_not_release_prompt(self):
        results = ["initializing", True, False]
        with patch.object(guard, "instance_signature", return_value="session"), \
                patch.object(guard, "shell_lock_state", side_effect=results), \
                patch.object(guard, "lock_state", return_value=False) as compositor, \
                patch.object(guard.time, "sleep") as sleep, \
                patch.object(guard.os, "execv") as execute:
            guard.main([], {"WAYLAND_DISPLAY": "wayland-1"})
        self.assertEqual(sleep.call_count, 2)
        compositor.assert_called_once_with({"HYPRLAND_INSTANCE_SIGNATURE": "session", "WAYLAND_DISPLAY": "wayland-1"})
        execute.assert_called_once()

    def test_both_shell_and_compositor_must_allow_prompt(self):
        for compositor in [None, True, False]:
            with self.subTest(compositor=compositor), \
                    patch.object(guard, "instance_signature", return_value="owned"), \
                    patch.object(guard, "shell_lock_state", return_value=False) as shell, \
                    patch.object(guard, "lock_state", return_value=compositor) as lock:
                self.assertEqual(guard.prompt_state({"PATH": "/usr/bin", "WAYLAND_DISPLAY": "wayland-1"}),
                                 "releasing prompt" if compositor is False else
                                 "waiting: compositor locked" if compositor is True else
                                 "waiting: compositor status unavailable")
                expected = {"PATH": "/usr/bin", "HYPRLAND_INSTANCE_SIGNATURE": "owned", "WAYLAND_DISPLAY": "wayland-1"}
                shell.assert_called_once_with(expected)
                lock.assert_called_once_with(expected)

    def test_no_owned_instance_does_not_query_shell(self):
        with patch.object(guard, "instance_signature", return_value=None), \
                patch.object(guard, "shell_lock_state") as shell:
            self.assertEqual(guard.prompt_state({}), "waiting: compositor instance unavailable")
        shell.assert_not_called()

    def test_display_discovery_uses_only_the_owned_instance(self):
        entries = [{"instance": "other", "wl_socket": "wayland-9"},
                   {"instance": "owned", "wl_socket": "wayland-1"}]
        with patch.object(guard, "instance_signature", return_value="owned"), \
                patch.object(guard, "query", return_value=entries), \
                patch.object(guard, "shell_lock_state", return_value=False) as shell, \
                patch.object(guard, "lock_state", return_value=False):
            self.assertEqual(guard.prompt_state({}), "releasing prompt")
        shell.assert_called_once_with({"HYPRLAND_INSTANCE_SIGNATURE": "owned",
                                       "WAYLAND_DISPLAY": "wayland-1"})

    def test_missing_or_malformed_display_does_not_query_shell(self):
        for entries in [None, {}, [], [{"instance": "other", "wl_socket": "wayland-1"}],
                        [{"instance": "owned", "wl_socket": "../socket"}],
                        [{"instance": "owned", "wl_socket": None}],
                        [{"instance": "owned", "wl_socket": "wayland-1"}] * 2]:
            with self.subTest(entries=entries), \
                    patch.object(guard, "instance_signature", return_value="owned"), \
                    patch.object(guard, "query", return_value=entries), \
                    patch.object(guard, "shell_lock_state") as shell:
                self.assertEqual(guard.prompt_state({}), "waiting: compositor display unavailable")
            shell.assert_not_called()

    def test_diagnostics_log_only_state_transitions(self):
        states = ["waiting: shell locked", "waiting: shell locked", "releasing prompt"]
        output = io.StringIO()
        with patch.object(guard, "prompt_state", side_effect=states), \
                patch.object(guard.time, "sleep"), \
                patch.object(guard.os, "execv"), patch.object(guard.sys, "stderr", output):
            guard.main([], {})
        self.assertEqual(output.getvalue().splitlines(), [
            "keyring prompt guard: waiting: shell locked",
            "keyring prompt guard: releasing prompt"])

    def test_shell_status_requires_completed_startup_and_boolean_lock(self):
        for output, expected in [
                ('{"startupInitialized":true,"screenLocked":false}', False),
                ('{"startupInitialized":true,"screenLocked":true}', True),
                ('{"startupInitialized":false,"screenLocked":false}', "initializing"),
                ('{"startupInitialized":1,"screenLocked":false}', None),
                ('{"startupInitialized":true,"screenLocked":0}', None),
                ('{"screenLocked":false}', None), ('false', None),
                ('null', None), ('{}', None), ('not json', None)]:
            with self.subTest(output=output), patch.object(
                    guard.subprocess, "run",
                    return_value=subprocess.CompletedProcess([], 0, output)):
                self.assertEqual(guard.shell_lock_state({}), expected)

    def test_shell_query_is_bounded_and_uses_matched_session_environment(self):
        environment = {"PATH": "/usr/bin", "HYPRLAND_INSTANCE_SIGNATURE": "owned"}
        with patch.object(guard.subprocess, "run", return_value=subprocess.CompletedProcess(
                [], 0, '{"startupInitialized":true,"screenLocked":false}')) as run:
            self.assertIs(guard.shell_lock_state(environment), False)
        run.assert_called_once_with(
            ["qs", "-c", "ii", "ipc", "call", "lock", "promptStatus"],
            capture_output=True, text=True, timeout=2, check=False, env=environment)

    def test_shell_query_errors_fail_closed(self):
        with patch.object(guard.subprocess, "run", return_value=subprocess.CompletedProcess(
                [], 1, '{"startupInitialized":true,"screenLocked":false}')):
            self.assertIsNone(guard.shell_lock_state({}))
        for error in [OSError("missing qs"), subprocess.TimeoutExpired("qs", 2)]:
            with self.subTest(error=error), patch.object(guard.subprocess, "run", side_effect=error):
                self.assertIsNone(guard.shell_lock_state({}))

    def test_hyprland_desktop_tokens_are_case_insensitive(self):
        self.assertFalse(guard.is_other_desktop({"XDG_CURRENT_DESKTOP": "Hyprland:wlroots"}))
        self.assertFalse(guard.is_other_desktop({}))

    def test_known_lock_results_only(self):
        with patch.object(guard, "instance_signature", return_value="session"):
            for result, expected in [(True, True), (False, False),
                                     ({"locked": False}, False),
                                     ({"locked": True}, True),
                                     ({"locked": 0}, None), (0, None),
                                     ("false", None), ({}, None), (None, None)]:
                with self.subTest(result=result), patch.object(guard, "query", return_value=result):
                    self.assertIs(guard.lock_state({}), expected)

    def test_absent_instance_keeps_state_unknown(self):
        with patch.object(guard, "instance_signature", return_value=None), \
                patch.object(guard, "query") as query:
            self.assertIsNone(guard.lock_state({}))
        query.assert_not_called()

    def test_discovery_requires_exactly_one_owned_live_instance(self):
        entries = [{"instance": "one", "pid": 123}, {"instance": "two", "pid": 124}]
        with patch.object(guard, "query", return_value=entries), \
                patch.object(guard, "owned_instance", return_value=True), \
                patch.object(guard.os, "kill"):
            self.assertIsNone(guard.instance_signature({}))
        with patch.object(guard, "query", return_value=entries), \
                patch.object(guard, "owned_instance", side_effect=[True, False]), \
                patch.object(guard.os, "kill"):
            self.assertEqual(guard.instance_signature({}), "one")

    def test_dead_or_malformed_instances_are_unknown(self):
        for entries in [None, {}, [None], [{"instance": "one", "pid": True}],
                        [{"instance": "one", "pid": 123}]]:
            with self.subTest(entries=entries), \
                    patch.object(guard, "query", return_value=entries), \
                    patch.object(guard, "owned_instance", return_value=True), \
                    patch.object(guard.os, "kill", side_effect=ProcessLookupError):
                self.assertIsNone(guard.instance_signature({}))

    def test_explicit_instance_is_validated(self):
        with patch.object(guard, "owned_instance", return_value=False), \
                patch.object(guard, "query") as query:
            self.assertIsNone(guard.instance_signature({"HYPRLAND_INSTANCE_SIGNATURE": "stale"}))
        query.assert_not_called()

    def test_path_traversal_rejected(self):
        for signature in ["", ".", "..", "../other", "/tmp/socket", None]:
            self.assertFalse(guard.owned_instance(signature, Path("/tmp"), 1000))

    def test_failed_queries_are_unknown(self):
        for result in [subprocess.CompletedProcess([], 1, "false"),
                       subprocess.CompletedProcess([], 0, "not json")]:
            with patch.object(guard.subprocess, "run", return_value=result):
                self.assertIsNone(QUERY(["-j", "locked"]))
        with patch.object(guard.subprocess, "run", side_effect=subprocess.TimeoutExpired("hyprctl", 2)):
            self.assertIsNone(QUERY(["-j", "locked"]))


if __name__ == "__main__":
    unittest.main()
