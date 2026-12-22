#!/usr/bin/env python3
"""record.sh runs one take at a time.

Takes share one work folder, so a second take would empty the first one's results
and remove its run folders. These tests run the real script with stand-in tools
and a temporary home, so no simulator is touched. The first take is held at the
simulator boot.
"""
import os
import pathlib
import signal
import subprocess
import tempfile
import time
import unittest

RECORD = pathlib.Path(__file__).with_name("record.sh")

XCRUN = """#!/bin/sh
echo "$*" >> "$STUB_LOG"
case "$*" in
  "simctl list devices"*) echo "    Claude iPhone 17 (00000000-0000-0000-0000-000000000000) (Shutdown)" ;;
  "simctl list runtimes"*) echo "iOS 27.0 (27.0 - 1A1) - com.apple.CoreSimulator.SimRuntime.iOS-27-0" ;;
  "simctl bootstatus"*)
    if [ -n "${HOLD:-}" ]; then touch "$HOLD"; exec sleep 60; fi
    exit 1 ;;
esac
"""


class OneTakeAtATime(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = pathlib.Path(tmp.name)
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir()
        for name, body in {"xcrun": XCRUN, "xcodegen": "#!/bin/sh\n", "ffmpeg": "#!/bin/sh\n",
                           "cwebp": "#!/bin/sh\n"}.items():
            (bin_dir / name).write_text(body)
            (bin_dir / name).chmod(0o755)
        self.env = {"HOME": str(self.tmp), "PATH": f"{bin_dir}:/usr/bin:/bin"}

    def command(self, out):
        return ["/bin/zsh", str(RECORD), "--draft", "--out", str(self.tmp / out)]

    def env_for(self, log, **extra):
        return {**self.env, "STUB_LOG": str(self.tmp / log), **extra}

    def hold_a_take(self):
        """Start a take and return once it is inside the simulator boot."""
        held = self.tmp / "held"
        take = subprocess.Popen(self.command("first"), env=self.env_for("first.log", HOLD=str(held)),
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        self.addCleanup(self.stop, take)
        for _ in range(500):
            if held.exists():
                return take
            time.sleep(0.02)
        self.fail("the first take never reached the simulator boot")

    def stop(self, take):
        try:
            os.killpg(take.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        take.wait()

    def second_take(self, out="second"):
        return subprocess.run(self.command(out), env=self.env_for("second.log"),
                              capture_output=True, text=True, timeout=30)

    def test_a_second_take_stops_at_once_and_leaves_the_simulator_alone(self):
        self.hold_a_take()
        second = self.second_take()
        self.assertNotEqual(second.returncode, 0)
        self.assertIn("another take is already running", second.stderr)
        self.assertFalse((self.tmp / "second.log").exists(), "the refused take must not call simctl")

    def test_a_refused_take_leaves_the_note_in_its_folder(self):
        self.hold_a_take()
        note = self.tmp / "second" / "RECORDED.txt"
        note.parent.mkdir()
        note.write_text("earlier take\n")
        self.second_take()
        self.assertEqual(note.read_text(), "earlier take\n")

    def test_a_killed_take_does_not_block_the_next(self):
        take = self.hold_a_take()
        # Only the script dies: what it started lives on, as after a hard kill.
        take.kill()
        take.wait()
        second = self.second_take()
        self.assertNotIn("another take is already running", second.stderr)
        self.assertIn("simctl bootstatus", (self.tmp / "second.log").read_text())

    def test_an_old_note_is_moved_aside_when_a_take_starts(self):
        out = self.tmp / "second"
        out.mkdir()
        (out / "RECORDED.txt").write_text("earlier take\n")
        self.second_take()
        self.assertFalse((out / "RECORDED.txt").exists(), "an old note reads as a finished take")
        self.assertEqual((out / "RECORDED.previous.txt").read_text(), "earlier take\n")


if __name__ == "__main__":
    unittest.main()
