#!/usr/bin/env python3
"""Tests for the pure parts of device.py: device choice, log text, crash filtering.

    python3 scripts/device/test_device.py

The device and build calls need a phone and are proved by running the commands.
"""

import json
import os
import sys
import subprocess
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import device  # noqa: E402


def phone(name, ident, udid, platform="iOS", pairing="paired", reality="physical"):
    return {"identifier": ident,
            "deviceProperties": {"name": name},
            "hardwareProperties": {"platform": platform, "udid": udid, "reality": reality},
            "connectionProperties": {"pairingState": pairing, "tunnelState": "connected"}}


class ChooseDevice(unittest.TestCase):
    def test_single_paired_iphone_is_used(self):
        devices = [phone("Mark's iPhone 17", "68C8", "0000-A"),
                   phone("Old iPad", "11AA", "0000-B", pairing="unpaired"),
                   phone("Apple Watch", "22BB", "0000-C", platform="watchOS")]
        self.assertEqual(device.choose_device(devices)["identifier"], "68C8")

    def test_none_paired_fails_with_advice(self):
        with self.assertRaisesRegex(device.Failure, "no paired iPhone"):
            device.choose_device([phone("Old", "1", "u", pairing="unpaired")])

    def test_two_paired_needs_a_choice(self):
        devices = [phone("A", "1", "u1"), phone("B", "2", "u2")]
        with self.assertRaisesRegex(device.Failure, "pass --device"):
            device.choose_device(devices)
        self.assertEqual(device.choose_device(devices, "b")["identifier"], "2")
        self.assertEqual(device.choose_device(devices, "u1")["identifier"], "1")

    def test_simulators_are_not_phones(self):
        # Since Xcode 27, `devicectl list devices` also lists simulators, as paired iOS devices
        # with reality "simulated". Counted as phones, two of them stopped every command.
        sims = [phone("iPhone 17", "3B5F", "3B5F", reality="simulated"),
                phone("iPhone 18 Pro", "00A5", "00A5", reality="simulated")]
        with self.assertRaisesRegex(device.Failure, "no paired iPhone"):
            device.choose_device(sims)
        self.assertEqual(device.choose_device(sims + [phone("Mark's iPhone", "68C8", "0000-A")])["identifier"],
                         "68C8")
        with self.assertRaisesRegex(device.Failure, "no single paired"):
            device.choose_device(sims, "iphone 17")

    def test_part_of_a_name_matches(self):
        devices = [phone("Mark\u2019s iPhone 17", "68C8", "0000-A"), phone("Spare iPad", "11AA", "0000-B")]
        self.assertEqual(device.choose_device(devices, "iphone 17")["identifier"], "68C8")


class DiagnosticsText(unittest.TestCase):
    def setUp(self):
        # Pin local time to UTC so the expected lines are fixed literals.
        self._tz = os.environ.get("TZ")
        os.environ["TZ"] = "UTC"
        if hasattr(__import__("time"), "tzset"):
            __import__("time").tzset()

    def tearDown(self):
        if self._tz is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = self._tz
        if hasattr(__import__("time"), "tzset"):
            __import__("time").tzset()

    def test_reference_date_and_order(self):
        # 0 s is 2001-01-01 00:00:00 UTC (Foundation's reference date);
        # 812678400 s later is 2026-10-03 00:00:00 UTC.
        entries = [{"timestamp": 812678400, "category": "lifecycle", "message": "launch 2919625"},
                   {"timestamp": 0, "category": "storage", "message": "[CCIOS-101] first"}]
        self.assertEqual(device.diagnostics_text(entries),
                         "2001-01-01 00:00:00  [storage]  [CCIOS-101] first\n"
                         "2026-10-03 00:00:00  [lifecycle]  launch 2919625\n")

    def test_empty_log_is_empty_text(self):
        self.assertEqual(device.diagnostics_text([]), "")


class MalformedLog(unittest.TestCase):
    def test_a_bad_entry_is_shown_raw_and_sorted_last(self):
        saved = os.environ.get("TZ")
        os.environ["TZ"] = "UTC"
        __import__("time").tzset()
        try:
            text = device.diagnostics_text([{"category": "storage"},
                                            {"timestamp": 0, "category": "storage", "message": "ok"}])
        finally:
            if saved is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = saved
            __import__("time").tzset()
        self.assertEqual(text, '2001-01-01 00:00:00  [storage]  ok\n'
                               '(malformed entry) {"category": "storage"}\n')


class DataAffecting(unittest.TestCase):
    def test_ui_only_change_is_safe(self):
        self.assertEqual(device.data_affecting(["Catchlight/UI/TakeRow.swift", "AGENTS.md"], ""), [])

    def test_store_and_sync_paths_are_flagged(self):
        self.assertEqual(device.data_affecting(["Catchlight/Sync/Engine.swift",
                                                "Catchlight/Database/Store.swift",
                                                "Catchlight/UI/X.swift"], ""),
                         ["Catchlight/Database/Store.swift", "Catchlight/Sync/Engine.swift"])

    def test_a_core_pin_bump_is_flagged(self):
        diff = "@@ -52,7 +52,7 @@\n   CatchlightCore:\n-    exactVersion: 1.4.0\n+    exactVersion: 1.5.0\n"
        self.assertEqual(device.data_affecting(["project.yml"], diff),
                         ["project.yml: a package pin (Core or AppleStorage) changed"])

    def test_other_project_yml_edits_are_not(self):
        diff = "@@ -10 +10 @@\n-    MARKETING_VERSION: 1.0.0\n+    MARKETING_VERSION: 1.0.1\n"
        self.assertEqual(device.data_affecting(["project.yml"], diff), [])


class SameBuild(unittest.TestCase):
    def test_different_abbreviation_lengths_match(self):
        self.assertTrue(device.same_build("c6e80ac", "c6e80ac1f"))
        self.assertTrue(device.same_build("C6E80AC1F", "c6e80ac"))

    def test_other_commits_and_dirty_stamps_do_not(self):
        self.assertFalse(device.same_build("c6e80ac", "c6e80ad"))
        self.assertFalse(device.same_build("c6e80ac+dirty", "c6e80ac"))
        self.assertFalse(device.same_build("1", "c6e80ac"))
        self.assertFalse(device.same_build(None, "c6e80ac"))


class OnMain(unittest.TestCase):
    """install builds only a commit that is on origin/main, unless Mark has approved it."""

    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.repo = os.path.realpath(tmp.name)
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
                   GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")

        def git(*a):
            return subprocess.run(["git", "-C", cls.repo, *a], capture_output=True, text=True,
                                  check=True, env=env).stdout.strip()

        def commit(name):
            git("commit", "-q", "--allow-empty", "-m", name)
            return git("rev-parse", "HEAD")
        git("init", "-q", "-b", "main")
        cls.older = commit("older")
        git("checkout", "-q", "-b", "pull-request")
        cls.in_between = commit("in between")
        git("checkout", "-q", "main")
        git("merge", "-q", "--no-ff", "-m", "tip", "pull-request")
        cls.tip = git("rev-parse", "HEAD")
        git("update-ref", "refs/remotes/origin/main", "HEAD")
        cls.unmerged = commit("unmerged")
        # A local branch with the remote's name must not count as main.
        git("update-ref", "refs/heads/origin/main", "HEAD")
        # Nor may a tag named like the tip's short SHA stand in for the tip.
        git("tag", git("rev-parse", "--short", cls.tip), cls.unmerged)

    def args(self, approved=False):
        return type("Args", (), {"ref": "x", "device": None, "dest": "/nonexistent/Catchlight.app",
                                 "not_on_main_approved": approved, "allow_downgrade": False,
                                 "data_change_approved": False, "launch": False})()

    def test_commits_on_main_pass(self):
        device.check_on_main(self.repo, self.older, self.args())
        device.check_on_main(self.repo, self.tip, self.args())

    def test_an_unmerged_commit_is_refused(self):
        with self.assertRaisesRegex(device.Failure, "--not-on-main-approved"):
            device.check_on_main(self.repo, self.unmerged, self.args())

    def test_a_merged_pull_requests_in_between_commit_is_refused(self):
        with self.assertRaisesRegex(device.Failure, "--not-on-main-approved"):
            device.check_on_main(self.repo, self.in_between, self.args())

    def test_marks_approval_lets_it_through(self):
        device.check_on_main(self.repo, self.unmerged, self.args(approved=True))

    def test_a_missing_main_is_refused(self):
        with tempfile.TemporaryDirectory() as empty:
            subprocess.run(["git", "init", "-q", empty], check=True)
            with self.assertRaises(device.Failure):
                device.check_on_main(empty, self.tip, self.args())

    def test_install_refuses_before_it_builds(self):
        calls = []

        def fake(cmd, *a, check=True, **k):
            calls.append(cmd)
            code, out = (1, "") if "rev-list" in cmd else (0, self.unmerged)
            return out if check else (code, out)
        saved = {n: getattr(device, n) for n in ("run", "repo_root", "find_device", "check_against_phone")}
        device.run = fake
        device.repo_root = lambda: self.repo
        device.find_device = lambda _wanted: {"hardwareProperties": {"udid": "u"}}
        device.check_against_phone = lambda *a: None
        try:
            with self.assertRaisesRegex(device.Failure, "--not-on-main-approved"):
                device.install_locked(self.args())
        finally:
            for name, value in saved.items():
                setattr(device, name, value)
        self.assertEqual([c for c in calls if "worktree" in c or c[0] != "git"], [])

    def test_install_builds_the_full_sha_it_checked(self):
        built = []
        real = device.run

        def fake(cmd, *a, **k):
            if "worktree" in cmd and "add" in cmd:
                built.append(cmd[-1])
                raise device.Failure("stop before the build")
            return real(["true"] if "fetch" in cmd else cmd, *a, **k)
        stubs = {"run": fake, "repo_root": lambda: self.repo, "BUILD_ROOT": None,
                 "find_device": lambda _wanted: {"hardwareProperties": {"udid": "u"}},
                 "installed_build": lambda _device: None}
        args = self.args()
        args.ref = self.tip
        with tempfile.TemporaryDirectory() as tmp:
            saved = {n: getattr(device, n) for n in stubs}
            for name, value in dict(stubs, BUILD_ROOT=tmp).items():
                setattr(device, name, value)
            try:
                with self.assertRaisesRegex(device.Failure, "stop before the build"):
                    device.install_locked(args)
            finally:
                for name, value in saved.items():
                    setattr(device, name, value)
        self.assertEqual(built, [self.tip])


class PipedIntoPython(unittest.TestCase):
    """The line Mark pastes pipes main's script into python3, so no checkout is trusted."""

    def test_it_uses_a_fresh_clone_and_deletes_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = os.path.realpath(tmp)
            remote, here = os.path.join(tmp, "remote"), os.path.join(tmp, "here")
            os.mkdir(here)
            env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
                       GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
            for cmd in (["init", "-q", "-b", "main", remote],
                        ["-C", remote, "commit", "-q", "--allow-empty", "-m", "merged"],
                        ["-C", remote, "update-ref", "refs/pull/7/head", "HEAD"]):
                subprocess.run(["git", *cmd], check=True, env=env)
            # Files planted in the current folder must not be used in place of the real ones.
            for name in ("argparse.py", "<stdin>"):
                with open(os.path.join(here, name), "w") as f:
                    f.write("raise SystemExit('ran a planted file')\n")
            with open(device.__file__) as f:
                source = f.read().split('if __name__ == "__main__":')[0]
            # A hook from the global git settings must not run in the clone.
            hooks, marker = os.path.join(tmp, "hooks"), os.path.join(tmp, "hook-ran")
            os.mkdir(hooks)
            with open(os.path.join(hooks, "post-checkout"), "w") as f:
                f.write(f"#!/bin/sh\ntouch '{marker}'\n")
            os.chmod(os.path.join(hooks, "post-checkout"), 0o755)
            with open(os.path.join(tmp, "gitconfig"), "w") as f:
                f.write(f"[core]\n\thooksPath = {hooks}\n")
            source += (f"REPO_URL = {remote!r}\nBUILD_ROOT = {os.path.join(tmp, 'build')!r}\n"
                       "root = repo_root()\n"
                       "refs = subprocess.run(['git', '-C', root, 'for-each-ref', '--format=%(refname)'],\n"
                       "                      capture_output=True, text=True, check=True).stdout.split()\n"
                       "run(['git', '-C', root, 'worktree', 'add', '--detach', root + '/wt', 'origin/main'], 60)\n"
                       "print(json.dumps([root, refs]))\n")
            proc = subprocess.run([sys.executable, "-I", "-"], input=source, cwd=here,
                                  capture_output=True, text=True,
                                  env=dict(os.environ, GIT_CONFIG_GLOBAL=os.path.join(tmp, "gitconfig")))
            self.assertEqual(proc.returncode, 0, proc.stderr)
            root, refs = json.loads(proc.stdout.splitlines()[-1])
            self.assertEqual(os.path.dirname(root), os.path.join(tmp, "build"))
            self.assertIn("refs/remotes/origin/main", refs)
            self.assertIn("refs/remotes/pull/7", refs)
            self.assertFalse(os.path.exists(root))
            self.assertFalse(os.path.exists(marker))


class FreshInstall(unittest.TestCase):
    def test_no_app_on_the_phone_needs_no_approval(self):
        saved = device.installed_build
        device.installed_build = lambda _device: None
        try:
            args = type("Args", (), {"allow_downgrade": False, "data_change_approved": False})()
            device.check_against_phone("/nonexistent", {}, "c6e80ac", args)
        finally:
            device.installed_build = saved


class AgainstThePhone(unittest.TestCase):
    """check_against_phone on a throwaway repo: A is the older commit, B the newer."""
    @classmethod
    def setUpClass(cls):
        cls.repo = tempfile.mkdtemp()
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")

        def git(*a):
            return subprocess.run(["git", "-C", cls.repo, *a], capture_output=True, text=True, check=True, env=env).stdout.strip()
        git("init", "-q", "-b", "main")
        for name in ("a", "b"):
            open(os.path.join(cls.repo, name + ".txt"), "w").write(name)
            git("add", "-A")
            git("commit", "-q", "-m", name)
            setattr(cls, name, git("rev-parse", "HEAD"))
        # A tag named like B's short SHA, on a commit unrelated to either.
        orphan = git("commit-tree", "-m", "orphan", git("rev-parse", "HEAD^{tree}"))
        git("tag", cls.b[:7], orphan)

    def test_a_stamp_names_its_commit_and_a_shorter_one_names_none(self):
        self.assertEqual(device.stamp_commit(self.repo, self.b[:7]), self.b)
        self.assertIsNone(device.stamp_commit(self.repo, self.b[:6]))

    def check(self, stamp, sha, **flags):
        saved = device.installed_build
        device.installed_build = lambda _device: ("1.0", stamp)
        try:
            args = type("Args", (), {"allow_downgrade": False, "data_change_approved": False, **flags})()
            device.check_against_phone(self.repo, {}, sha, args)
        finally:
            device.installed_build = saved

    def test_an_older_build_than_the_phones_is_refused(self):
        with self.assertRaises(device.Failure) as caught:
            self.check(self.b[:7], self.a)
        self.assertIn("downgrade", str(caught.exception))

    def test_the_downgrade_flag_lets_it_through(self):
        self.check(self.b, self.a, allow_downgrade=True)

    # On the iPhone a "1" or "+dirty" build is never installed over without Mark's approval:
    # its local edits, or its whole commit, can't be checked for changes to his data.
    # (Installing fresh over those builds is the Mac rule only.)

    def needs_approval(self, stamp, sha, **flags):
        with self.assertRaises(device.Failure) as caught:
            self.check(stamp, sha, **flags)
        self.assertIn("--data-change-approved", str(caught.exception))

    def test_a_dirty_stamp_is_downgrade_checked_by_its_commit(self):
        with self.assertRaises(device.Failure) as caught:
            self.check(self.b + "+dirty", self.a, data_change_approved=True)
        self.assertIn("downgrade", str(caught.exception))
        self.check(self.b + "+dirty", self.a, data_change_approved=True, allow_downgrade=True)

    def test_a_dirty_build_needs_marks_approval(self):
        self.needs_approval(self.a + "+dirty", self.b)
        self.check(self.a + "+dirty", self.b, data_change_approved=True)

    def test_a_dirty_build_of_the_same_commit_needs_approval_not_the_downgrade_flag(self):
        self.needs_approval(self.a + "+dirty", self.a)
        self.check(self.a + "+dirty", self.a, data_change_approved=True)
        self.check(self.b + "+dirty", self.b, data_change_approved=True)

    def test_a_dirty_stamp_of_an_unknown_commit_needs_marks_approval(self):
        self.needs_approval("deadbee+dirty", self.b)
        self.check("deadbee+dirty", self.b, data_change_approved=True)

    def test_the_pre_stamp_build_needs_marks_approval(self):
        self.needs_approval("1", self.b)
        self.check("1", self.b, data_change_approved=True)

    def test_any_other_unknown_stamp_still_needs_marks_approval(self):
        self.needs_approval("deadbee", self.b)


class SigningSession(unittest.TestCase):
    """A background service's session can't sign, so install says so before it builds."""

    def setUp(self):
        self.calls = []
        self._run = device.run

    def tearDown(self):
        device.run = self._run

    def session(self, name, code=0):
        def fake(cmd, *a, **k):
            self.calls.append(cmd)
            return code, name + "\n"
        device.run = fake

    def test_the_system_session_is_refused(self):
        self.session("System")
        with self.assertRaisesRegex(device.Failure, "Terminal"):
            device.check_can_sign()

    def test_the_refusal_gives_the_line_to_paste(self):
        self.session("System")
        with self.assertRaises(device.Failure) as caught:
            device.check_can_sign()
        self.assertIn("refs/heads/main", str(caught.exception))
        self.assertNotIn("same command", str(caught.exception))

    def test_a_lookup_that_cannot_run_does_not_block(self):
        def fake(cmd, *a, **k):
            raise device.Failure("launchctl managername did not finish within 120s")
        device.run = fake
        device.check_can_sign()

    def test_the_login_session_passes(self):
        self.session("Aqua")
        device.check_can_sign()

    def test_an_unanswered_lookup_does_not_block(self):
        self.session("", code=1)
        device.check_can_sign()

    def test_install_stops_before_anything_else(self):
        self.session("System")
        self.assertEqual(device.main(["install"]), 1)
        self.assertEqual(self.calls, [["launchctl", "managername"]])


class CrashFilter(unittest.TestCase):
    def test_keeps_only_catchlight_reports(self):
        paths = ["Catchlight-2026-10-06-120000.ips", "CatchlightWidgets-2026-10-06.ips",
                 "Retired/Catchlight-2026-09-01-080000.ips", "ExcUserFault_Catchlight-2026-10-02.ips",
                 "AlexaMobileiOS-prod-2026-10-06-171359.ips", "NotCatchlight-2026.ips",
                 "Catchlight.notes.txt", "DiagnosticLogs/sysdiag.log"]
        self.assertEqual(device.catchlight_crashes(paths),
                         ["Catchlight-2026-10-06-120000.ips", "CatchlightWidgets-2026-10-06.ips",
                          "ExcUserFault_Catchlight-2026-10-02.ips",
                          "Retired/Catchlight-2026-09-01-080000.ips"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
