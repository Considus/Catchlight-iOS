#!/usr/bin/env python3
"""record.sh records on a simulator that is already booted and never boots one.

Booting is left to whoever runs it, so that a machine allowing one simulator at
a time can make them wait their turn. These tests run the real script with
stand-in tools and a temporary home, so no simulator is touched.
"""
import os
import pathlib
import subprocess
import tempfile
import unittest

RECORD = pathlib.Path(__file__).with_name("record.sh")

OLDER = "11111111-1111-1111-1111-111111111111"
HELD = "22222222-2222-2222-2222-222222222222"

XCRUN = f"""#!/bin/sh
echo "xcrun $*" >> "$STUB_LOG"
case "$*" in
  "simctl list devices"*) [ -n "${{NONE:-}}" ] && exit 0 ;;
esac
case "$*" in
  "simctl list devices booted"*)
    if [ -n "${{BOOTED:-}}" ]; then echo "    Claude iPhone 17 ({HELD}) (Booted)"; fi ;;
  "simctl list devices"*)
    echo "    Claude iPhone 17 ({OLDER}) (Shutdown)"
    echo "    Claude iPhone 17 ({HELD}) (${{BOOTED:-Shutdown}})" ;;
  "simctl list runtimes"*) echo "iOS 27.0 (27.0 - 1A1) - com.apple.CoreSimulator.SimRuntime.iOS-27-0" ;;
esac
"""

# The build leaves a test run file behind, then the first recording test fails at once.
XCODEBUILD = """#!/bin/sh
echo "xcodebuild $*" >> "$STUB_LOG"
case "$1" in
  build-for-testing)
    mkdir -p "$HOME/CatchlightBuild/site-clips-work/DerivedData/Build/Products"
    : > "$HOME/CatchlightBuild/site-clips-work/DerivedData/Build/Products/a.xctestrun" ;;
  *) exit 1 ;;
esac
"""


class RecordsOnABootedSimulator(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = pathlib.Path(tmp.name)
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir()
        for name, body in {"xcrun": XCRUN, "xcodebuild": XCODEBUILD, "xcodegen": "#!/bin/sh\n",
                           "ffmpeg": "#!/bin/sh\n", "cwebp": "#!/bin/sh\n"}.items():
            (bin_dir / name).write_text(body)
            (bin_dir / name).chmod(0o755)
        self.out = self.tmp / "out"
        self.log = self.tmp / "calls.log"
        self.env = {"HOME": str(self.tmp), "PATH": f"{bin_dir}:/usr/bin:/bin",
                    "STUB_LOG": str(self.log)}

    def take(self, **extra):
        return subprocess.run(["/bin/zsh", str(RECORD), "--draft", "--out", str(self.out)],
                              env={**self.env, **extra}, capture_output=True, text=True, timeout=60)

    def calls(self):
        return self.log.read_text().splitlines()

    def boots(self):
        return [c for c in self.calls()
                if c.startswith("xcrun simctl boot ") or (c.startswith("xcrun simctl bootstatus") and " -b" in c)]

    def test_nothing_booted_means_no_take_and_nothing_touched(self):
        self.out.mkdir()
        (self.out / "RECORDED.txt").write_text("earlier take\n")
        result = self.take()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is not booted", result.stderr)
        self.assertIn(f"xcrun simctl boot {OLDER}", result.stderr)
        self.assertEqual(self.boots(), [])
        self.assertEqual([c for c in self.calls() if "shutdown" in c or c.startswith("xcodebuild")], [])
        self.assertEqual((self.out / "RECORDED.txt").read_text(), "earlier take\n")

    def test_a_missing_simulator_is_not_created(self):
        result = self.take(NONE="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('xcrun simctl create "Claude iPhone 17"', result.stderr)
        self.assertEqual([c for c in self.calls() if c.startswith("xcrun simctl create")], [])

    def test_it_uses_the_booted_one_of_two_with_the_name_and_shuts_it_down(self):
        self.take(BOOTED="Booted")
        self.assertEqual(self.boots(), [])
        self.assertIn(f"xcrun simctl bootstatus {HELD}", self.calls())
        self.assertIn(f"xcrun simctl shutdown {HELD}", self.calls())
        self.assertEqual([c for c in self.calls() if OLDER in c], [])

    def test_the_recording_test_cannot_start_more_simulators(self):
        self.take(BOOTED="Booted")
        runs = [c for c in self.calls() if c.startswith("xcodebuild test-without-building")]
        self.assertEqual(len(runs), 1, self.calls())
        self.assertIn("-parallel-testing-enabled NO", runs[0])


if __name__ == "__main__":
    unittest.main()
