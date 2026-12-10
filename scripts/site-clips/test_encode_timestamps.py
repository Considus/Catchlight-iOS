#!/usr/bin/env python3
"""Checks that encode.py keeps a recording's real frame times.

    python3 -I test_encode_timestamps.py [RAW.mov]

A simulator recording can hold two frames with the same display time. Without `-fflags +igndts`,
ffmpeg then reads the decode times, which run seconds behind, and the end-of-test frames (the app
being torn down, then the Home Screen) land seconds early, inside the clip.

Check 1 always runs: the 30 fps step must pass `-fflags +igndts` before `-i`.
Check 2 runs when a raw recording is given (or SITE_CLIPS_RAW is set): the last big change in the
30 fps copy must sit within 1 s of the raw's own last frame time. Needs ffmpeg and ffprobe.
"""
import importlib.util, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("encode", os.path.join(HERE, "encode.py"))
encode = importlib.util.module_from_spec(spec)
spec.loader.exec_module(encode)

RAW = sys.argv.pop(1) if len(sys.argv) > 1 and not sys.argv[1].startswith("-") else os.environ.get("SITE_CLIPS_RAW")
BIG = 5.0  # mean 0-255 change that only a whole-screen cut reaches (the teardown), not an animation


class Timestamps(unittest.TestCase):
    def test_fps_step_ignores_decode_times(self):
        seen = []
        real = encode.run
        def fake(cmd, **kw):
            seen.append(cmd)
            class R:
                stdout = b""
            return R()
        encode.run = fake
        try:
            encode.frame_diffs("raw.mov", tempfile.gettempdir())
        finally:
            encode.run = real
        cmd = seen[0]
        self.assertIn("+igndts", cmd)
        self.assertLess(cmd.index("+igndts"), cmd.index("-i"))
        self.assertEqual(cmd[cmd.index("+igndts") - 1], "-fflags")

    @unittest.skipUnless(RAW and os.path.exists(RAW or ""), "no raw recording given")
    def test_teardown_keeps_its_real_time(self):
        pts = [float(x.strip(",")) for x in encode.run(
            ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "frame=pts_time",
             "-of", "csv=p=0", RAW]).stdout.decode().split()]
        last = max(pts)
        with tempfile.TemporaryDirectory() as tmp:
            _, diffs = encode.frame_diffs(RAW, tmp)
        big = [i / encode.FPS for i, d in enumerate(diffs) if d > BIG]
        self.assertTrue(big, "no whole-screen cut found")
        print(f"raw last frame {last:.2f} s, last big cut in the 30 fps copy {big[-1]:.2f} s")
        self.assertGreater(big[-1], last - 1.0)


if __name__ == "__main__":
    unittest.main()
