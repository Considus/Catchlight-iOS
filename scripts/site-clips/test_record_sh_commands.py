#!/usr/bin/env python3
"""record.sh must stay readable by the workspace's script checks.

The checks that read a script before it runs refuse a command word the shell
builds at run time (a line starting with a variable), a script path that holds
a variable, and a quoted `;` inside a command substitution (read as the end of
a command). These tests keep the script plain: the encoder is run by python3
with a plain repo-root path (the script has cd'd to the root by then), and no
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

    def test_encoder_path_is_plain_and_found_from_where_the_script_runs_it(self):
        lines = self.lines()
        runs = [(n, l) for n, l in enumerate(lines) if "encode.py" in l and not l.lstrip().startswith("#")]
        self.assertEqual(len(runs), 1, runs)
        n, line = runs[0]
        self.assertTrue(line.lstrip().startswith("python3 "), line)
        script = line.split()[1]
        self.assertNotIn(DOLLAR, script, "script path must hold no variable")
        self.assertFalse(script.startswith("/"), script)
        # Behaviour: the script runs the encoder from the folder it last cd'd into
        # before this line, and the path must exist there.
        cds = [l for l in lines[:n] if l.startswith("cd ")]
        self.assertEqual(cds, ['cd "$ROOT"'], "the encoder is run from the repo root")
        root = RECORD.parent.parent.parent
        self.assertTrue((root / script).is_file(), f"{script} not found from {root}")

    def test_no_semicolon_inside_a_sed_program(self):
        bad = [f"{n}: {l.strip()}" for n, l in enumerate(self.lines(), 1)
               if re.search(r"sed [^|]*'s/[^']*;", l)]
        self.assertEqual(bad, [])


if __name__ == "__main__":
    unittest.main()
