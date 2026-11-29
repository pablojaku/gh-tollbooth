"""Shared-state tests: call spacing, rate-limit blocks, the backoff, budgets and the call log, all in state.db.

Mock-first: the State is given a FakeClock, so times are exact and no test waits.
ManyProcesses runs real processes on the real clock.
Run: uv run pytest
"""
import errno
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import tollbooth_core as core
import tollbooth_state
from _fixtures import SCRIPTS, WALL0, FakeClock, record
from tollbooth_state import Block, Call, State

SEARCH = 2.2  # seconds between calls, as the throttle spaces the search bucket
EVERY = ("graphql", "core", "search", "code_search")


class StateCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name) / "state"
        self.clock = FakeClock()
        self.state = State(self.dir, self.clock)

    def other_agent(self):
        """A second State on the same folder, as another process would have."""
        return State(self.dir, self.clock)

    def rows(self, sql: str) -> list:
        """Rows straight from state.db, to see what is stored."""
        con = sqlite3.connect(self.state.path)
        try:
            return con.execute(sql).fetchall()
        finally:
            con.close()


class Spacing(StateCase):
    def test_the_gap_is_what_is_left_of_the_buckets_spacing(self):
        self.assertEqual(self.state.gap("search", SEARCH), 0.0)  # no call yet
        record(self.state, "search")
        self.assertAlmostEqual(self.other_agent().gap("search", SEARCH), SEARCH)
        self.clock.sleep(1.0)
        self.assertAlmostEqual(self.state.gap("search", SEARCH), SEARCH - 1.0)
        self.clock.sleep(5.0)
        self.assertEqual(self.state.gap("search", SEARCH), 0.0)

    def test_buckets_are_spaced_separately(self):
        record(self.state, "code_search")
        self.assertEqual(self.state.gap("core", 0.5), 0.0)

    def test_a_last_call_time_in_the_future_waits_nothing(self):
        self.clock.wall += 25
        record(self.state)  # written before a backward clock step
        self.clock.wall -= 25
        self.assertEqual(self.state.gap("core", 0.5), 0.0)

    def test_the_gap_counts_from_the_start_and_again_from_the_answer(self):
        call = self.state.start("lab", "search", "GET x")
        self.assertAlmostEqual(self.other_agent().gap("search", SEARCH), SEARCH)  # spaced before it is sent
        self.clock.sleep(5.0)  # GitHub takes 5 s to answer
        self.assertEqual(self.state.gap("search", SEARCH), 0.0)
        self.state.finish(call, "search", 200, 5.0)
        self.assertAlmostEqual(self.state.gap("search", SEARCH), SEARCH)


class Blocks(StateCase):
    def test_a_block_is_seen_by_every_agent(self):
        self.assertEqual(self.state.blocked_for("core"), 0.0)
        self.assertEqual(record(self.state, "graphql", block=Block(EVERY, 30)), 30)
        for b in EVERY:
            self.assertAlmostEqual(self.other_agent().blocked_for(b), 30, delta=0.01)
        self.clock.sleep(31)
        self.assertLessEqual(self.state.blocked_for("core"), 0)

    def test_a_shorter_block_never_shortens_a_longer_one(self):
        record(self.state, block=Block(("core",), 60))
        record(self.other_agent(), block=Block(("core",), 10))
        self.assertAlmostEqual(self.state.blocked_for("core"), 60, delta=0.01)

    def test_a_block_longer_than_an_hour_is_capped_not_dropped(self):
        seconds = record(self.state, block=Block(("core",), 7200))  # e.g. Retry-After: 7200
        self.assertEqual(seconds, tollbooth_state.BLOCK_CAP)
        self.assertAlmostEqual(self.other_agent().blocked_for("core"), tollbooth_state.BLOCK_CAP, delta=0.01)
        self.clock.wall -= 60  # the wall clock steps back a minute: the capped block must still count
        self.assertAlmostEqual(self.state.blocked_for("core"), tollbooth_state.BLOCK_CAP + 60, delta=0.01)
        self.clock.sleep(tollbooth_state.BLOCK_CAP + 61)
        self.assertLessEqual(self.state.blocked_for("core"), 0)

    def test_a_block_too_far_ahead_is_ignored_and_overwritten(self):
        # left by a clock step or a reboot: GitHub limits reset hourly, so it can't be real
        self.clock.wall += 7200
        record(self.state, block=Block(("core",), 3600))
        self.clock.wall -= 7200
        self.assertEqual(self.state.blocked_for("core"), 0.0)
        record(self.state, block=Block(("core",), 60))
        self.assertAlmostEqual(self.state.blocked_for("core"), 60, delta=0.01)

    def test_a_limit_that_names_no_wait_takes_the_shared_backoff_which_doubles(self):
        unnamed = Block(EVERY, None)
        self.assertEqual([record(self.state, block=unnamed), record(self.other_agent(), block=unnamed)], [60, 120])
        self.assertAlmostEqual(self.state.blocked_for("search"), 120, delta=0.01)
        self.assertEqual(record(self.state, block=Block(("core",), 5)), 5)  # a wait GitHub names leaves it be
        self.assertEqual(record(self.state, block=unnamed), 240)

    def test_only_an_answer_that_is_not_a_limit_resets_the_backoff(self):
        unnamed = Block(EVERY, None)
        record(self.state, block=unnamed)
        call = self.state.start("lab", "core", "GET x")
        self.state.finish(call, "core", 0, 1.0)  # no answer: says nothing about GitHub's limits
        self.assertEqual(record(self.state, block=unnamed), 120)
        call = self.state.start("lab", "core", "GET x")
        self.state.finish(call, "core", 200, 1.0, reset_backoff=True)
        self.assertEqual(record(self.state, block=unnamed), 60)


class Budgets(StateCase):
    def test_charges_are_counted_per_label(self):
        for _ in range(3):
            self.state.start("lab", "core", "GET x")
        self.other_agent().start("other", "core", "GET x")
        self.assertEqual((self.state.used("lab"), self.state.used("other"), self.state.used("new")), (3, 1, 0))

    def test_charges_age_out_after_a_day(self):
        self.state.start("lab", "core", "GET x")
        self.clock.wall += 23 * 3600
        self.assertEqual(self.state.used("lab"), 1)
        self.clock.wall += 3 * 3600
        self.assertEqual(self.state.used("lab"), 0)
        self.state.start("other", "core", "GET x")  # the next charge deletes the old one
        self.assertEqual(self.rows("SELECT label FROM charge"), [("other",)])

    def test_a_charge_in_the_future_is_not_counted(self):
        # left by a clock that ran ahead: without an upper limit it would count against the label for a year
        self.clock.wall += 365 * 24 * 3600
        self.state.start("lab", "core", "GET x")
        self.clock.wall -= 365 * 24 * 3600
        self.assertEqual(self.state.used("lab"), 0)
        self.state.start("other", "core", "GET x")  # the next charge deletes it
        self.assertEqual(self.rows("SELECT label FROM charge"), [("other",)])
        self.state.start("lab", "core", "GET x")
        self.clock.wall -= 1800  # a small step back, into the hour before, keeps a charge just made
        self.assertEqual(self.state.used("lab"), 1)


class Look(StateCase):
    def test_what_a_turn_checks_comes_back_at_once(self):
        record(self.state, "search", block=Block(("search",), 30))
        self.state.start("lab", "search", "GET x")
        self.clock.sleep(1.0)
        look = self.state.look("lab", "search", SEARCH)
        self.assertAlmostEqual(look.blocked_for, 29, delta=0.01)
        self.assertEqual(look.used, 2)
        self.assertAlmostEqual(look.gap, SEARCH - 1.0)


class StateFile(StateCase):
    def test_spacing_blocks_and_charges_share_the_file_without_clobbering(self):
        self.state.start("lab", "core", "GET x")
        record(self.state, block=Block(("search",), 30))
        self.assertEqual(self.state.used("lab"), 2)
        self.assertAlmostEqual(self.state.blocked_for("search"), 30, delta=0.01)
        self.assertAlmostEqual(self.state.gap("core", 0.5), 0.5)

    @unittest.skipIf(os.geteuid() == 0, "root can open a file without permission")
    def test_a_file_that_cannot_be_opened_is_an_error_not_empty(self):
        record(self.state, block=Block(("core",), 60))
        self.state.path.chmod(0)
        self.addCleanup(self.state.path.chmod, 0o644)
        with self.assertRaises(core.TollboothError) as cm:
            self.state.blocked_for("core")
        self.assertEqual(cm.exception.code, core.EX_FAIL)
        self.assertIn("TOLLBOOTH_STATE_DIR", str(cm.exception))
        self.state.path.chmod(0o644)
        self.assertAlmostEqual(self.state.blocked_for("core"), 60, delta=0.01)  # the block survived

    def test_a_file_that_is_not_a_database_is_moved_aside_and_started_again(self):
        self.state.path.write_bytes(b"not a database " * 100)
        with self.assertLogs("gh-tollbooth", "WARNING") as logs:
            self.assertEqual(self.state.blocked_for("core"), 0.0)
        self.assertIn("state.db.broken", logs.output[0])
        self.assertTrue((self.dir / "state.db.broken").exists())
        record(self.state, block=Block(("core",), 30))
        self.assertAlmostEqual(self.state.blocked_for("core"), 30, delta=0.01)

    @unittest.skipIf(os.geteuid() == 0, "root can open a file without permission")
    def test_a_file_that_is_not_a_database_and_cannot_be_moved_is_exit_1(self):
        self.state.path.write_bytes(b"not a database " * 100)
        self.dir.chmod(0o555)  # the folder can't take state.db.broken
        self.addCleanup(self.dir.chmod, 0o755)
        with self.assertLogs("gh-tollbooth", "WARNING"), self.assertRaises(core.TollboothError) as cm:
            self.state.blocked_for("core")
        self.assertEqual(cm.exception.code, core.EX_FAIL)
        self.assertIn("TOLLBOOTH_STATE_DIR", str(cm.exception))

    def test_a_busy_file_is_exit_76_and_a_start_that_fails_leaves_nothing(self):
        holder = sqlite3.connect(self.state.path, isolation_level=None)
        self.addCleanup(holder.close)
        holder.execute("BEGIN IMMEDIATE")  # another agent in the middle of a change
        with mock.patch.object(tollbooth_state, "STATE_WAIT", 0.1), self.assertRaises(core.TollboothError) as cm:
            self.state.start("lab", "core", "GET x")
        self.assertEqual(cm.exception.code, core.EX_BUSY)
        holder.execute("ROLLBACK")
        # the charge, the spacing mark and the log row are one step: none of them was written
        self.assertEqual((self.state.used("lab"), self.state.gap("core", 0.5), self.state.entries()), (0, 0.0, []))


class FolderUnusable(StateCase):
    """The state folder can't be used: exit 1, with what to do, never a traceback."""

    def assertExit1(self, cm, path):
        self.assertEqual(cm.exception.code, core.EX_FAIL)
        self.assertIn(str(path), str(cm.exception))
        self.assertIn("TOLLBOOTH_STATE_DIR", str(cm.exception))

    def test_a_folder_that_cannot_be_made(self):
        a_file = self.dir / "file"
        a_file.write_text("")
        for folder in (a_file, a_file / "state"):  # the path is a file; a parent of the path is a file
            with self.assertRaises(core.TollboothError) as cm:
                State(folder, self.clock)
            self.assertExit1(cm, folder)

    def test_a_folder_that_turns_into_a_file(self):
        self.dir.rmdir()
        self.dir.write_text("")  # mkdir fails with "exists" on every try
        with self.assertRaises(core.TollboothError) as cm:
            self.state.blocked_for("core")
        self.assertExit1(cm, self.dir)


class FolderVanishes(StateCase):
    """Someone deletes the state folder (rm -rf ~/.cache/gh-tollbooth) around a step."""

    def deleting_after_connect(self, open_file_first: bool):
        """sqlite3.connect, except that the first connection's folder is deleted right after it is made."""
        real, left = sqlite3.connect, [1]

        def connect(*args, **kwargs):
            con = real(*args, **kwargs)
            if left[0]:
                left[0] = 0
                if open_file_first:
                    con.execute("SELECT count(*) FROM sqlite_master").fetchone()
                shutil.rmtree(self.dir)
            return con
        return mock.patch.object(tollbooth_state.sqlite3, "connect", connect)

    def test_before_a_step(self):
        shutil.rmtree(self.dir)
        self.state.start("lab", "core", "GET x")
        self.assertEqual(self.state.used("lab"), 1)

    def test_before_the_file_is_opened(self):
        with self.deleting_after_connect(open_file_first=False):
            self.state.start("lab", "core", "GET x")
        self.assertEqual(self.state.used("lab"), 1)

    def test_while_the_file_is_open(self):
        self.state.start("lab", "core", "GET x")
        with self.deleting_after_connect(open_file_first=True):
            self.state.start("lab", "core", "GET x")
        self.assertEqual(self.state.used("lab"), 1)  # the folder, and the first charge, are gone


class InFolder(unittest.TestCase):
    """in_folder: a file step whose folder vanishes is retried, FS_RETRIES times at most."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name) / "state"

    def step(self, *errors):
        """A file step that raises `errors` one by one, then returns "done"; and the list of its calls."""
        calls = []

        def run():
            calls.append(1)
            if len(calls) <= len(errors):
                raise errors[len(calls) - 1]
            return "done"
        return run, calls

    def test_a_vanished_folder_is_made_again_and_the_step_tried_again(self):
        for code in tollbooth_state.VANISHED:
            run, calls = self.step(OSError(code, "gone"), OSError(code, "gone"))
            self.assertEqual(tollbooth_state.in_folder(self.folder, run), "done")
            self.assertEqual(len(calls), 3, code)
            self.assertTrue(self.folder.is_dir())

    def test_any_other_error_goes_to_the_caller_at_once(self):
        run, calls = self.step(PermissionError(errno.EACCES, "no"))
        with self.assertRaises(PermissionError):
            tollbooth_state.in_folder(self.folder, run)
        self.assertEqual(len(calls), 1)

    def test_the_last_error_goes_to_the_caller_after_fs_retries_tries(self):
        run, calls = self.step(*[FileNotFoundError(errno.ENOENT, "gone")] * 10)
        with self.assertRaises(FileNotFoundError):
            tollbooth_state.in_folder(self.folder, run)
        self.assertEqual(len(calls), tollbooth_state.FS_RETRIES)


class CallLog(StateCase):
    def test_a_call_comes_back_as_one_record_with_the_time_it_started(self):
        call = self.state.start("lab", "search", "GET search/repositories?q=x")
        self.clock.sleep(2.0)
        self.state.finish(call, "search", 200, 1.234)
        self.assertEqual(self.state.entries(), [Call(WALL0, "lab", os.getpid(), "search", 200, 1.234,
                                                     "GET search/repositories?q=x")])

    def test_a_request_that_never_finishes_is_charged_spaced_and_logged_with_status_0(self):
        # the process was killed while GitHub had the request (Ctrl-C, SIGTERM, SIGKILL): no finish() comes
        self.state.start("lab", "search", "GET search/repositories?q=x")
        (call,) = self.other_agent().entries()
        self.assertEqual((call.status, call.secs), (0, 0.0))
        self.assertEqual(self.other_agent().used("lab"), 1)
        self.assertAlmostEqual(self.other_agent().gap("search", SEARCH), SEARCH)

    def test_what_was_asked_is_one_line_of_at_most_160_characters(self):
        self.state.start("lab", "graphql", "POST graphql query {\n\tviewer { login }\n}" + "x" * 300)
        (call,) = self.state.entries()
        self.assertEqual(len(call.summary), 160)
        self.assertTrue(call.summary.startswith("POST graphql query { viewer { login } }"))

    def test_since_leaves_out_older_calls(self):
        record(self.state, summary="GET old")
        self.clock.sleep(3601)
        record(self.state, summary="GET new")
        self.assertEqual([c.summary for c in self.state.entries(since=self.clock.now() - 3600)], ["GET new"])

    def test_the_log_keeps_its_newest_calls(self):
        with mock.patch.object(tollbooth_state, "LOG_KEEP", 50):
            for i in range(60):
                record(self.state, summary=f"GET {i}")
        summaries = [c.summary for c in self.state.entries()]
        self.assertEqual((len(summaries), summaries[0], summaries[-1]), (50, "GET 10", "GET 59"))

    def test_control_characters_never_come_back_from_the_log(self):
        # another agent's query text must not drive the terminal of whoever runs `status`
        record(self.state, summary="GET q=\x1b[2J\x1b]0;title\x07 end\x00\x7f\x9b")
        self.assertNotIn("\x1b", self.rows("SELECT summary FROM call")[0][0])
        con = sqlite3.connect(self.state.path)  # a writer that did not clean its text
        con.execute("INSERT INTO call (at, label, pid, bucket, status, secs, summary) "
                    "VALUES (?, 'lab\x1b', 1, 'core', 200, 0.1, 'GET \x1b[31mred')", (WALL0,))
        con.commit()
        con.close()
        first, second = self.state.entries()
        self.assertEqual((first.summary, second.label, second.summary),
                         ("GET q=?[2J?]0;title? end???", "lab?", "GET ?[31mred"))

    def test_budgets_do_not_depend_on_the_log(self):
        record(self.state, summary="GET repos/o/r")
        con = sqlite3.connect(self.state.path)
        con.execute("DELETE FROM call")
        con.commit()
        con.close()
        self.assertEqual(self.state.used("lab"), 1)


class ManyProcesses(unittest.TestCase):
    """Real processes, real clock: changes to state.db are safe with or without the machine-wide lock."""

    WORKER = """
import sys, time
sys.path.insert(0, sys.argv[1])
import tollbooth_throttle as throttling
t = throttling.Throttle(sys.argv[2])
def step():
    call = t.state.start("lab", "core", "GET x"); t.state.finish(call, "core", 200, 0.1)
for _ in range(40):
    if sys.argv[3] == "hold":
        with t.hold(time.monotonic() + 60):
            step()
    else:
        step()
"""

    def run_workers(self, mode: str):
        with tempfile.TemporaryDirectory() as d:
            procs = [subprocess.Popen([sys.executable, "-c", self.WORKER, str(SCRIPTS), d, mode],
                                      stderr=subprocess.PIPE, text=True) for _ in range(6)]
            errors = [p.communicate()[1][-300:] for p in procs]
            self.assertEqual([p.returncode for p in procs], [0] * 6, errors)
            state = State(Path(d), FakeClock())
            calls = state.entries()
            self.assertEqual((len(calls), {c.status for c in calls}), (240, {200}))

    def test_writers_outside_the_lock_lose_nothing(self):
        self.run_workers("free")

    def test_writers_inside_the_lock_lose_nothing(self):
        self.run_workers("hold")


if __name__ == "__main__":
    unittest.main()
