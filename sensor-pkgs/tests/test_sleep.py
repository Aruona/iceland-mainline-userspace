#!/usr/bin/env python3
"""Exercise the installed helper's lifecycle without suspending the host."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

HELPER = Path(__file__).resolve().parents[1] / "iceland-sensors/src/iceland-sensors-sleep"


class SleepLifecycle(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.state = self.root / "active"
        self.state.write_text("active")
        self.log = self.root / "calls"
        mock = self.root / "systemctl"
        mock.write_text('''#!/bin/sh
echo "$*" >> "$TEST_LOG"
case "$1" in
show) cat "$TEST_ACTIVE" ;;
stop)
    case ${TEST_STOP:-ok} in
    fail) exit 1 ;;
    timeout) exec sleep 5 ;;
    incomplete) exit 0 ;;
    crash) echo failed > "$TEST_ACTIVE"; exit 0 ;;
    esac
    echo inactive > "$TEST_ACTIVE" ;;
--no-block) echo active > "$TEST_ACTIVE" ;;
*) exit 2 ;;
esac
''')
        mock.chmod(0o755)
        self.env = dict(os.environ, ICELAND_SENSORS_SYSTEMCTL=str(mock),
                        ICELAND_SENSORS_SLEEP_STATE=str(self.root / "runtime"),
                        ICELAND_SENSORS_SLEEP_BOUND="0.1",
                        TEST_LOG=str(self.log), TEST_ACTIVE=str(self.state))

    def run_helper(self, action):
        return subprocess.run([str(HELPER), action], env=self.env,
                              capture_output=True, text=True, timeout=3)

    def test_normal_and_repeated_resume(self):
        self.assertEqual(self.run_helper("pause").returncode, 0)
        self.assertEqual(self.state.read_text().strip(), "inactive")
        self.assertEqual(self.run_helper("resume").returncode, 0)
        self.assertEqual(self.run_helper("resume").returncode, 0)
        self.assertEqual(self.state.read_text().strip(), "active")
        self.assertEqual(self.log.read_text().count("--no-block start"), 1)

    def test_inactive_or_failed_stays_untouched(self):
        for initial in ("inactive", "failed"):
            with self.subTest(initial=initial):
                self.state.write_text(initial)
                self.assertEqual(self.run_helper("pause").returncode, 0)
                self.assertEqual(self.run_helper("resume").returncode, 0)
                self.assertEqual(self.state.read_text(), initial)
        self.assertNotIn("start", self.log.read_text())
        self.assertNotIn("stop", self.log.read_text())

    def test_failed_stop_refuses_sleep_and_restores(self):
        for result in ("fail", "timeout", "incomplete", "crash"):
            with self.subTest(result=result):
                self.state.write_text("active")
                self.env["TEST_STOP"] = result
                self.assertNotEqual(self.run_helper("pause").returncode, 0)
                # systemd runs ExecStopPost even when ExecStart fails.
                self.assertEqual(self.run_helper("resume").returncode, 0)
                self.assertEqual(self.state.read_text().strip(), "active")

    def test_sleep_cancelled_after_successful_preparation(self):
        self.assertEqual(self.run_helper("pause").returncode, 0)
        self.assertEqual(self.run_helper("resume").returncode, 0)
        self.assertEqual(self.state.read_text().strip(), "active")


if __name__ == "__main__":
    unittest.main()
