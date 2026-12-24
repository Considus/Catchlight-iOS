#!/usr/bin/env python3
"""record.sh must stay readable by the workspace's script checks.

The checks that read a script before it runs refuse a command word the shell
builds at run time (a line starting with a variable), and a quoted `;` inside a
command substitution (read as the end of a command). They also have to find the
encoder and the folder the script cd's to from any folder, and they pool a
variable's values across every script they read, so ROOT (set elsewhere too)
won't do. These tests keep the spelling they can follow: the encoder is run
from SITE_CLIPS_DIR, record.sh's own folder, the cd is spelt from $0, and no
line starts with a variable.
"""
import pathlib
import re
import unittest

RECORD = pathlib.Path(__file__).with_name("record.sh")
DOLLAR = chr(36)
BUILT_WORD = re.compile(r'^\s*"?' + re.escape(DOLLAR))


class RecordShStaysReadable(unittest.TestCase):
    def lines(self):
        return RECORD.read_text().splitlines()

    def test_no_line_starts_with_a_variable(self):
        bad = [f"{n}: {l.strip()}" for n, l in enumerate(self.lines(), 1) if BUILT_WORD.match(l)]
        self.assertEqual(bad, [], "command word built from a variable")

    def test_encoder_is_run_from_the_folder_record_sh_is_in(self):
        code = [(n, l.strip()) for n, l in enumerate(self.lines()) if not l.lstrip().startswith("#")]
        runs = [(n, l) for n, l in code if "encode.py" in l]
        self.assertEqual(
            [l for _, l in runs],
            ['python3 "$SITE_CLIPS_DIR/encode.py" "$run/raw.mov" "$run/$clip.taps.json" "$OUT" '
             '"$stem$suffix$SCENE_SUFFIX" "$look" $extra | tee -a "$RESULTS"'])
        cds = [(n, l) for n, l in code if l.startswith("cd ") and n < runs[0][0]]
        self.assertEqual([l for _, l in cds], ['cd "${0:A:h:h:h}"'], "the one cd, to the repo root")
        # Set once, and before the cd: a relative $0 no longer resolves after it.
        sets = [(n, l) for n, l in code if re.search(r"SITE_CLIPS_DIR\+?=", l)]
        self.assertEqual([l for _, l in sets], ['SITE_CLIPS_DIR="${0:A:h}"'])
        self.assertLess(sets[0][0], cds[0][0])
        self.assertTrue(RECORD.with_name("encode.py").is_file(), "encode.py is not beside record.sh")

    def test_no_semicolon_inside_a_sed_program(self):
        bad = [f"{n}: {l.strip()}" for n, l in enumerate(self.lines(), 1)
               if re.search(r"sed [^|]*'s/[^']*;", l)]
        self.assertEqual(bad, [])


if __name__ == "__main__":
    unittest.main()
