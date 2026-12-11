#!/usr/bin/env python3
"""record.sh must stay readable by the workspace's script checks.

The checks that read a script before it runs refuse a command word the shell
builds at run time (a line starting with a variable), a script path that holds
a variable, and a quoted `;` inside a command substitution (read as the end of
a command). These tests keep the script plain: the encoder is run by python3
from the script's own folder, and no line starts with a variable.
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

    def test_encoder_is_run_by_python3_from_the_scripts_folder(self):
        runs = [l for l in self.lines() if "encode.py" in l and not l.lstrip().startswith("#")]
        self.assertEqual(len(runs), 1, runs)
        self.assertTrue(runs[0].lstrip().startswith("python3 "), runs[0])
        self.assertIn("/encode.py", runs[0])

    def test_no_semicolon_inside_a_sed_program(self):
        bad = [f"{n}: {l.strip()}" for n, l in enumerate(self.lines(), 1)
               if re.search(r"sed [^|]*'s/[^']*;", l)]
        self.assertEqual(bad, [])


if __name__ == "__main__":
    unittest.main()
