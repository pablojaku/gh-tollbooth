"""Turn tests: one call's time budget (Deadline) and one turn through the throttle (Throttle.turn).

Mock-first: a FakeClock stands in for both clocks, so no test waits.
RealProcesses runs real processes through turn() on the real clock.
Run: uv run pytest
"""
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import tollbooth_core as core
import tollbooth_throttle as throttling
from _fixtures import MONO0, SCRIPTS, FakeClock, record, settings
from tollbooth_state import Block, State
from filelock import FileLock, Timeout


def in_local_time(case: unittest.TestCase) -> None:
    """Local time is UTC+05:30 until the test ends, so a message's HH:MM:SS can be written down. Not UTC
    itself: a message printed in UTC instead of local time must fail."""
    p = mock.patch.dict(os.environ, {"TZ": "XXX-05:30"})  # POSIX TZ: the sign is inverted, so UTC+05:30
    p.start()
    time.tzset()
    case.addCleanup(time.tzset)  # runs after p.stop, so it reads the restored TZ
    case.addCleanup(p.stop)


class ClockCase(unittest.TestCase):
    """A FakeClock, and settings fixed at a 100 s deadline and a 60 s max wait."""

    def setUp(self):
        self.clock = FakeClock()
        p = mock.patch.object(core, "SETTINGS", settings(deadline=100, max_wait=60))
        p.start()
        self.addCleanup(p.stop)


class Deadline(ClockCase):
    def test_left_counts_down_on_the_monotonic_clock(self):
        d = throttling.Deadline(self.clock)
        self.assertEqual(d.left(), 100)
        self.clock.wall -= 3600  # a wall-clock step changes nothing
        self.clock.sleep(30)
        self.assertEqual(d.left(), 70)

    def test_a_wait_fits_only_if_a_request_can_still_start_after_it(self):
        d = throttling.Deadline(self.clock)
        self.assertTrue(d.fits(85))  # 15 s are left for the request
        self.assertFalse(d.fits(85.1))
        short = throttling.Deadline(self.clock, seconds=20)
        self.assertTrue(short.fits(10))  # half of a short deadline is kept for the request
        self.assertFalse(short.fits(10.1))

    def test_start_by_is_the_last_moment_a_request_can_start(self):
        d = throttling.Deadline(self.clock)
        self.assertEqual(d.start_by, MONO0 + 85)  # 15 s before the deadline
        self.assertEqual(throttling.Deadline(self.clock, seconds=20).start_by, MONO0 + 10)  # half a short deadline
        self.clock.sleep(85)
        self.assertTrue(d.fits(0))
        self.clock.sleep(0.1)
        self.assertFalse(d.fits(0))

    def test_a_wait_that_fits_is_slept_and_a_limit_wait_says_so(self):
        d = throttling.Deadline(self.clock)
        with self.assertNoLogs("gh-tollbooth"):
            d.wait(2.5)  # a call gap
        with self.assertLogs("gh-tollbooth", "INFO") as logs:
            d.wait(20, limit="search")
        self.assertEqual(self.clock.sleeps, [2.5, 20])
        self.assertEqual(logs.output, ["INFO:gh-tollbooth:search is rate-limited; waiting 20 s (lock released)"])

    def test_a_call_gap_that_does_not_fit_is_busy(self):
        d = throttling.Deadline(self.clock)
        self.clock.sleep(90)
        with self.assertRaises(core.TollboothError) as cm:
            d.wait(2.5)
        self.assertEqual(cm.exception.code, core.EX_BUSY)
        self.assertEqual(self.clock.sleeps, [90])  # nothing more was slept

    def test_a_limit_longer_than_max_wait_is_exit_75_at_once(self):
        in_local_time(self)
        with self.assertRaises(core.TollboothError) as cm:
            throttling.Deadline(self.clock).wait(61, limit="search")
        self.assertEqual(cm.exception.code, core.EX_LIMITED)
        # WALL0 is 08:00:00 UTC, 13:30:00 local; the limit ends 61 s later
        self.assertEqual(str(cm.exception),
                         "search is rate-limited until 13:31:01. Stop and report; do not retry in a loop.")
        self.assertEqual(self.clock.sleeps, [])

    def test_a_limit_that_outlasts_the_deadline_is_exit_75_not_76(self):
        # it is a rate limit that doesn't fit, so the agent must stop, not retry
        d = throttling.Deadline(self.clock)
        self.clock.sleep(60)
        with self.assertRaises(core.TollboothError) as cm:
            d.wait(30, limit="core")
        self.assertEqual(cm.exception.code, core.EX_LIMITED)
        d.wait(25, limit="core")  # this one fits: 15 s are left after it
        self.assertEqual(self.clock.sleeps, [60, 25])


class TurnCase(ClockCase):
    """A Throttle on a temporary state folder, with the fake clock; `sent` records each send's time left."""

    def setUp(self):
        super().setUp()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name) / "state"
        self.throttle = throttling.Throttle(self.dir, self.clock)
        self.sent = []

    def other_agent(self):
        return throttling.Throttle(self.dir, self.clock)

    def send(self, left):
        self.sent.append(round(left, 3))
        return "answer", 200, None

    def turn(self, bucket="core", budget=None, deadline=None, send=None):
        deadline = deadline or throttling.Deadline(self.clock)
        return self.throttle.turn("lab", budget, bucket, deadline, "GET x", send or self.send)

    def lock_is_free(self):
        probe = FileLock(self.throttle.lock_path, thread_local=False)
        try:
            probe.acquire(blocking=False)
        except Timeout:
            return False
        probe.release()
        return True


class Turn(TurnCase):
    def test_a_charged_request_is_sent_even_if_charging_ate_the_time_left(self):
        # a slow state.db (another agent's change) can take longer than the time kept for the request
        start = self.throttle.state.start

        def slow_start(*args):
            call = start(*args)
            self.clock.sleep(150)  # well past the 100 s deadline
            return call
        with mock.patch.object(self.throttle.state, "start", slow_start):
            self.assertEqual(self.turn(), "answer")
        self.assertEqual(self.sent, [1.0])
        self.assertEqual(self.throttle.state.used("lab"), 1)

    def test_one_turn_sends_once_holding_the_lock_and_records_it(self):
        held = []

        def send(left):
            held.append(not self.lock_is_free())
            return "answer", 200, None
        self.assertEqual(self.turn(send=send), "answer")
        self.assertEqual(held, [True])
        self.assertTrue(self.lock_is_free())
        (call,) = self.throttle.state.entries()
        self.assertEqual((call.label, call.bucket, call.status, call.summary), ("lab", "core", 200, "GET x"))
        self.assertEqual(self.throttle.state.used("lab"), 1)
        self.assertAlmostEqual(self.throttle.state.gap("core", 0.5), 0.5)

    def test_the_call_gap_is_waited_before_the_next_request(self):
        # the spacing table in SKILL.md
        for bucket, gap in (("graphql", 1.0), ("core", 0.5), ("search", 2.2), ("code_search", 6.5)):
            with self.subTest(bucket):
                self.clock.sleeps.clear()
                self.turn(bucket=bucket)
                self.turn(bucket=bucket)
                self.assertEqual(self.clock.sleeps, [gap])

    def test_send_is_given_the_time_left(self):
        deadline = throttling.Deadline(self.clock)
        self.clock.sleep(30)
        self.turn(deadline=deadline)
        self.assertEqual(self.sent, [70])

    def test_a_failed_send_is_still_charged_spaced_and_logged_with_status_0(self):
        def no_answer(left):
            raise RuntimeError("no answer")
        with self.assertRaises(RuntimeError):
            self.turn(send=no_answer)
        calls = [c.status for c in self.throttle.state.entries()]
        self.assertEqual((self.throttle.state.used("lab"), calls), (1, [0]))
        self.assertAlmostEqual(self.throttle.state.gap("core", 0.5), 0.5)
        self.assertTrue(self.lock_is_free())

    def test_an_interrupted_send_is_still_charged_spaced_and_logged_with_status_0(self):
        # Ctrl-C is no Exception; SIGTERM and SIGKILL run no handler at all (RealProcesses)
        def interrupted(left):
            self.clock.sleep(3)
            raise KeyboardInterrupt
        with self.assertRaises(KeyboardInterrupt):
            self.turn(send=interrupted)
        (call,) = self.throttle.state.entries()
        self.assertEqual((self.throttle.state.used("lab"), call.status, call.secs), (1, 0, 3.0))
        self.assertAlmostEqual(self.throttle.state.gap("core", 0.5), 0.5)  # spaced from when it ended
        self.assertTrue(self.lock_is_free())


class Checks(TurnCase):
    def test_a_short_block_is_waited_out_without_the_lock(self):
        record(self.other_agent().state, "graphql", label="other", block=Block(("core",), 20))
        with self.assertLogs("gh-tollbooth", "INFO"):
            self.turn()
        self.assertEqual((self.clock.sleeps, len(self.sent)), ([20], 1))

    def test_a_block_longer_than_max_wait_is_exit_75_before_anything(self):
        record(self.other_agent().state, "graphql", label="other", block=Block(("core",), 120))
        with self.assertRaises(core.TollboothError) as cm:
            self.turn()
        self.assertEqual(cm.exception.code, core.EX_LIMITED)
        self.assertEqual((self.sent, self.clock.sleeps, self.throttle.state.used("lab")), ([], [], 0))

    def test_a_used_up_budget_is_exit_4_and_sends_nothing(self):
        self.turn(budget=1)
        with self.assertRaises(core.TollboothError) as cm:
            self.turn(budget=1)
        self.assertEqual((cm.exception.code, len(self.sent)), (core.EX_BUDGET, 1))

    def test_the_budget_is_checked_again_under_the_lock(self):
        # calls at the same time can't overrun a budget: another agent charges between the two checks
        hold = self.throttle.hold

        def hold_after_another_agent_charged(at):
            self.other_agent().state.start("lab", "graphql", "GET y")  # after the check, before the lock
            return hold(at)
        with mock.patch.object(self.throttle, "hold", hold_after_another_agent_charged), \
                self.assertRaises(core.TollboothError) as cm:
            self.turn(budget=1)
        self.assertEqual((cm.exception.code, self.sent), (core.EX_BUDGET, []))


class AnotherRound(TurnCase):
    """Another agent got in while we waited for the lock: the turn goes round again."""

    def test_a_block_recorded_meanwhile(self):
        self.turn(bucket="search")
        self.clock.sleeps.clear()
        sleep = self.clock.sleep

        def sleep_while_another_agent_is_blocked(seconds):
            sleep(seconds)
            if len(self.clock.sleeps) == 1:  # during the call gap
                record(self.other_agent().state, "graphql", label="other", block=Block(("search",), 10))
        with mock.patch.object(self.clock, "sleep", sleep_while_another_agent_is_blocked):
            self.turn(bucket="search")
        self.assertEqual((self.clock.sleeps, len(self.sent)), ([2.2, 10], 2))

    def test_a_long_call_gap_landed_meanwhile(self):
        hold = self.throttle.hold
        landed = []

        def hold_after_another_agents_code_search(at):
            if not landed:
                landed.append(1)
                self.other_agent().state.start("other", "code_search", "GET y")
            return hold(at)
        with mock.patch.object(self.throttle, "hold", hold_after_another_agents_code_search):
            self.turn(bucket="code_search")
        self.assertEqual((self.clock.sleeps, len(self.sent)), ([6.5], 1))


class Stops(TurnCase):
    """send says the call ends on this answer, though it isn't a rate limit (GitHub gave up: a 502/504)."""

    GAVE_UP = core.TollboothError("GitHub gave up", core.EX_HEAVY)

    def test_a_stop_is_recorded_as_a_call_then_ends_it_with_sends_result(self):
        with self.assertRaises(throttling.StoppedOnAnswer) as cm:
            self.turn(send=lambda left: ("the 502", 502, throttling.Stop(self.GAVE_UP)))
        self.assertEqual((cm.exception.code, str(cm.exception), cm.exception.answer),
                         (core.EX_HEAVY, "GitHub gave up", "the 502"))
        state = self.throttle.state
        self.assertEqual(([c.status for c in state.entries()], state.used("lab")), ([502], 1))
        self.assertAlmostEqual(state.gap("core", 0.5), 0.5)
        self.assertEqual(self.other_agent().state.blocked_for("core"), 0.0)  # not a limit: no other agent waits
        self.assertTrue(self.lock_is_free())

    def test_a_stop_does_not_reset_the_backoff(self):
        # a 502 is GitHub giving up, not GitHub answering: the next limit that names no wait still waits 120 s
        unnamed = throttling.Limit("every bucket", throttling.BUCKETS, None)
        queue = [("limited", 429, unnamed), ("the 502", 502, throttling.Stop(self.GAVE_UP))]
        with self.assertRaises(throttling.StoppedOnAnswer), self.assertLogs("gh-tollbooth", "INFO"):
            self.turn(send=lambda left: queue.pop(0))
        self.assertEqual(self.clock.sleeps, [60])
        self.clock.sleep(61)
        with self.assertRaises(core.TollboothError) as cm:
            self.turn(send=lambda left: ("limited", 429, unnamed))
        self.assertEqual(cm.exception.code, core.EX_LIMITED)  # 120 s is over TOLLBOOTH_MAX_WAIT
        self.assertEqual(self.clock.sleeps, [60, 61])  # at once: a reset backoff would wait 60 s and send again
        self.assertAlmostEqual(self.other_agent().state.blocked_for("core"), 120, delta=0.01)


class Limits(TurnCase):
    """What a rate-limited answer does: blocks every agent, waits, sends again, or ends the call."""

    def answers(self, *limits):
        """A send that answers with each Limit in turn (None: not limited), then with no limit."""
        queue = list(limits)

        def send(left):
            self.sent.append(round(left, 3))
            limit = queue.pop(0) if queue else None
            return "answer", 403 if limit else 200, limit
        return send

    def test_a_primary_limit_blocks_its_bucket_for_every_agent_then_sends_again(self):
        seen = []
        sleep = self.clock.sleep

        def sleep_and_look(seconds):
            seen.append(round(self.other_agent().state.blocked_for("search"), 3))
            sleep(seconds)
        with mock.patch.object(self.clock, "sleep", sleep_and_look), self.assertLogs("gh-tollbooth", "INFO"):
            self.assertEqual(self.turn("search", send=self.answers(throttling.Limit("search", ("search",), 20))),
                             "answer")
        self.assertEqual((seen[0], self.clock.sleeps[0], len(self.sent)), (20, 20, 2))
        self.assertEqual([c.status for c in self.throttle.state.entries()], [403, 200])

    def test_a_secondary_limit_blocks_every_bucket(self):
        every = throttling.Limit("every bucket", throttling.BUCKETS, 30)
        with self.assertRaises(core.TollboothError):
            self.turn(deadline=throttling.Deadline(self.clock, seconds=30), send=self.answers(every))
        for b in throttling.BUCKETS:
            self.assertAlmostEqual(self.other_agent().state.blocked_for(b), 30, delta=0.01)

    def test_a_wait_longer_than_max_wait_is_exit_75_and_the_block_stays_for_every_agent(self):
        with self.assertRaises(core.TollboothError) as cm:
            self.turn(send=self.answers(throttling.Limit("core", ("core",), 3000)))
        self.assertEqual((cm.exception.code, len(self.sent)), (core.EX_LIMITED, 1))
        self.assertAlmostEqual(self.other_agent().state.blocked_for("core"), 3000, delta=0.01)

    def test_the_fourth_limited_answer_is_exit_75(self):
        one = throttling.Limit("core", ("core",), 1)
        with self.assertRaises(throttling.StoppedOnAnswer) as cm:
            self.turn(send=self.answers(one, one, one, one))
        self.assertEqual((cm.exception.code, len(self.sent)), (core.EX_LIMITED, 4))
        self.assertEqual(cm.exception.answer, "answer")  # send's result, for the command to show

    def test_a_limit_on_a_resource_the_throttle_does_not_track_is_not_shared(self):
        with self.assertRaises(core.TollboothError) as cm:
            self.turn(send=self.answers(throttling.Limit("dependency_sbom", (), 30)))
        self.assertEqual(cm.exception.code, core.EX_LIMITED)
        self.assertIn("dependency_sbom is rate-limited", str(cm.exception))
        self.assertEqual((len(self.sent), self.other_agent().state.blocked_for("core")), (1, 0.0))

    def test_the_backoff_doubles_across_calls_and_agents_until_an_answer_is_not_limited(self):
        unnamed = throttling.Limit("every bucket", throttling.BUCKETS, None)
        with self.assertRaises(core.TollboothError):  # waits 60 s, then 120 s is over TOLLBOOTH_MAX_WAIT
            self.turn(send=self.answers(unnamed, unnamed))
        self.assertEqual(self.clock.sleeps, [60])
        self.clock.sleep(200)
        with self.assertRaises(core.TollboothError):  # another agent's call: 240 s, at once
            self.other_agent().turn("lab", None, "core", throttling.Deadline(self.clock), "GET y",
                                    self.answers(unnamed))
        self.assertAlmostEqual(self.other_agent().state.blocked_for("core"), 240, delta=0.01)
        self.clock.sleep(241)
        self.turn()  # GitHub answers: the backoff starts over
        with self.assertRaises(core.TollboothError):
            self.turn(deadline=throttling.Deadline(self.clock, seconds=30), send=self.answers(unnamed))
        self.assertAlmostEqual(self.other_agent().state.blocked_for("core"), 60, delta=0.01)


class RealProcesses(unittest.TestCase):
    """Real processes through turn(), on the real clock: one request at a time, spaced, within the budget."""

    WORKER = """
import os, sys, time
sys.path.insert(0, sys.argv[1])
import tollbooth_core as core
import tollbooth_throttle as throttling
throttling.SPACING["core"] = 0.2  # shorter than the real 0.5 s, so the test is quick
t = throttling.Throttle(sys.argv[2])

def send(left):
    if sys.argv[4] == "die":
        os._exit(9)  # killed while GitHub has the request, like SIGKILL: no except, no finally
    start = time.time()
    time.sleep(0.05)
    with open(sys.argv[3], "a") as f:
        f.write(f"{start} {time.time()}\\n")
    return None, 200, None

for _ in range(int(sys.argv[5])):
    try:
        t.turn("lab", 15, "core", throttling.Deadline(core.SYSTEM_CLOCK, 30), "GET x", send)
    except core.TollboothError as e:
        assert e.code == core.EX_BUDGET, e
"""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir, self.sends = Path(tmp.name) / "state", Path(tmp.name) / "sends"
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("TOLLBOOTH_")}

    def run_workers(self, n: int, mode: str, turns: int) -> list[int]:
        procs = [subprocess.Popen([sys.executable, "-c", self.WORKER, str(SCRIPTS), str(self.dir), str(self.sends),
                                   mode, str(turns)], env=self.env, stderr=subprocess.PIPE, text=True)
                 for _ in range(n)]
        errors = [p.communicate()[1][-300:] for p in procs]
        codes = [p.returncode for p in procs]
        self.assertEqual(codes, [9 if mode == "die" else 0] * n, errors)
        return codes

    def test_sends_never_overlap_keep_the_call_gap_and_stop_at_the_budget(self):
        self.run_workers(4, "send", 5)  # 20 turns for a budget of 15
        times = sorted(tuple(map(float, line.split())) for line in self.sends.read_text().splitlines())
        self.assertEqual(len(times), 15)
        gaps = [start - end for (_, end), (start, _) in zip(times, times[1:])]
        self.assertGreaterEqual(min(gaps), 0.19, gaps)  # after the end of the one before, by the call gap
        state = State(self.dir, core.SYSTEM_CLOCK)
        self.assertEqual((state.used("lab"), [c.status for c in state.entries()]), (15, [200] * 15))

    def test_a_process_killed_in_send_is_charged_spaced_and_logged_with_status_0(self):
        self.run_workers(1, "die", 1)
        state = State(self.dir, core.SYSTEM_CLOCK)
        (call,) = state.entries()
        self.assertEqual((state.used("lab"), call.status, call.secs), (1, 0, 0.0))
        self.assertGreater(state.gap("core", 3600), 0)  # its call time is marked


if __name__ == "__main__":
    unittest.main()
