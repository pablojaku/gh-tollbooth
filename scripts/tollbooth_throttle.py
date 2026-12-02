"""tollbooth_throttle: the machine-wide lock, and the turn every request takes through it and the shared state.

The machine-wide lock is a filelock FileLock (flock on Unix) on `lock` in the shared state folder.
A Deadline is one call's time budget: every wait asks it first, and it picks exit 75 or 76.
BUCKETS are the rate-limit buckets the throttle tracks; infer_bucket() says which one a request goes to.
A command takes one turn per request with Throttle.turn(): check the budget and blocks, wait without
the lock, then under the lock check again, record the start, send and record the answer.
Not here: settings, exit codes and errors (tollbooth_core); state.db (tollbooth_state).
"""
from __future__ import annotations

import contextlib
import datetime as dt
from collections.abc import Callable, Generator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, TypeVar

from filelock import FileLock, Timeout

import tollbooth_core as core
from tollbooth_core import EX_BUDGET, EX_LIMITED, TollboothError, log
from tollbooth_state import Block, State, in_folder, unusable

R = TypeVar("R")

LOCK_POLL = 0.2            # seconds between tries for a held lock
WAIT_NOTICE = 5            # seconds of waiting for the lock before one "waiting" line on stderr
MIN_CALL_TIME = 15         # seconds; no request starts with less time left (or half the deadline, if shorter)
MIN_SEND_TIME = 1.0        # seconds a charged request gets even past the deadline: once charged, it is sent
SPACING_UNDER_LOCK = 2.5   # seconds; a longer call gap (code search) is slept without the lock
MAX_PASSES = 60            # turns one call takes before it gives up; a safety net, waits end it sooner
MAX_ANSWERS = 4            # rate-limited answers one call takes; the fourth is exit 75
SPACING = {"graphql": 1.0, "core": 0.5, "search": 2.2, "code_search": 6.5}  # seconds between calls, per bucket
BUCKETS = tuple(SPACING)   # the buckets the throttle tracks, in the order status shows them; GitHub has more
SECONDARY = "secondary"  # a shared cooldown marker, separate from GitHub's primary buckets


@dataclass(frozen=True)
class Limit:
    """A rate limit GitHub reported for one request, as send() hands it to Throttle.turn()."""
    what: str                 # for messages: a bucket, "every bucket", or an untracked resource
    buckets: tuple[str, ...]  # the buckets every agent must stop for; empty: only this call stops
    seconds: float | None     # how long GitHub said to wait; None: it didn't say, so the shared backoff decides


@dataclass(frozen=True)
class Stop:
    """send's word that the call ends on this answer, which isn't a rate limit (GitHub gave up: a 502/504)."""
    error: TollboothError     # what the call stops with; the turn raises it as a StoppedOnAnswer


class StoppedOnAnswer(TollboothError):
    """A call stopped on GitHub's own answer (a rate limit it won't wait out, or a 502/504).

    `answer` is that answer, as send returned it, so a command can still show what GitHub said."""

    def __init__(self, error: TollboothError, answer: Any):
        super().__init__(str(error), error.code)
        self.answer = answer


def infer_bucket(path: str) -> str:
    """GitHub's rate-limit bucket for a relative API path. GitHub routes `SEARCH/x` like `search/x`."""
    ep = path.lstrip("/").lower()
    if ep == "graphql":
        return "graphql"
    if ep.startswith("search/code"):
        return "code_search"
    return "search" if ep.startswith("search/") else "core"


def _limited(what: str, seconds: float, clock: core.Clock) -> TollboothError:
    """Exit 75: `what` is rate-limited for `seconds` more. Stop and report; don't retry in a loop."""
    until = dt.datetime.fromtimestamp(clock.now() + seconds).strftime("%H:%M:%S")
    return TollboothError(f"{what} is rate-limited until {until}. Stop and report; do not retry in a loop.",
                          EX_LIMITED)


def _budget_error(label: str, budget: int) -> TollboothError:
    return TollboothError(f"the budget of {budget} GitHub calls for '{label}' is used up. "
                          "Stop querying and report what you have.", EX_BUDGET)


# ---------- one call's time ----------

class Deadline:
    """One GitHub call's time budget: TOLLBOOTH_DEADLINE seconds of the monotonic clock, from its start.

    Every wait asks it first, and it picks the exit code when a wait doesn't fit: 75 (rate-limited, stop)
    when the wait is for a rate limit, 76 (busy, retry once) when it isn't. `at` is the deadline and
    `start_by` the last moment a request can start, both on the monotonic clock: MIN_CALL_TIME must be
    left for the request, or half the deadline if that is shorter.
    """

    def __init__(self, clock: core.Clock, seconds: float | None = None):
        self.clock = clock
        self.seconds = core.SETTINGS.deadline if seconds is None else seconds
        self.at = clock.mono() + self.seconds
        self.start_by = self.at - min(MIN_CALL_TIME, self.seconds / 2)

    def left(self) -> float:
        """Seconds until the deadline; negative once it has passed."""
        return self.at - self.clock.mono()

    def fits(self, wait: float) -> bool:
        """True if a request can still start after waiting `wait` seconds (by `start_by`)."""
        return self.clock.mono() + wait <= self.start_by

    def wait(self, seconds: float, limit: str | None = None) -> None:
        """Sleep `seconds`, or stop if a request couldn't start afterwards.

        `limit` names the rate limit the wait is for (a bucket, or "every bucket"): longer than
        TOLLBOOTH_MAX_WAIT, or past the deadline, is exit 75. Any other wait that doesn't fit is exit 76.
        A wait for a limit says so on stderr; every wait here is slept without the lock, but a call gap.
        """
        if limit is not None and (seconds > core.SETTINGS.max_wait or not self.fits(seconds)):
            raise _limited(limit, seconds, self.clock)
        if not self.fits(seconds):
            raise core.busy("not enough time left for another GitHub request")
        if seconds > 0:
            if limit is not None:
                log.info("%s is rate-limited; waiting %.0f s (lock released)", limit, seconds)
            self.clock.sleep(seconds)


# ---------- shared throttle ----------

class Throttle:
    """The machine-wide lock, and the turn every request takes through it and the shared state (`state`).

    Times come from `clock`: its wall clock for what is shared between processes, its monotonic clock
    for a call's own deadline. A state folder, lock or state.db that can't be used is exit 1.
    """

    def __init__(self, state_dir: Path | None = None, clock: core.Clock = core.SYSTEM_CLOCK):
        self.dir = core.SETTINGS.state_dir if state_dir is None else Path(state_dir)
        self.clock = clock
        self.state = State(self.dir, clock)
        self.lock_path = self.dir / "lock"

    @contextmanager
    def hold(self, deadline: float) -> Generator[Throttle, None, None]:
        """Hold the machine-wide lock; give up (exit 76) at `deadline`, a value of the monotonic clock.

        filelock tries every LOCK_POLL seconds and opens the file again on each try, so a waiter follows a
        lock file that was deleted or replaced. One line on stderr says so after WAIT_NOTICE seconds.
        There is no first-come queue. Callers sleep their call gap outside the lock, so a latecomer gets in
        between a busy agent's calls. Add a queue if agents starve.
        Known limit: if the lock file is deleted while held, a later agent can't see the holder and
        the two overlap once.
        """
        lock = FileLock(self.lock_path, thread_local=False)

        def wait_until(limit: float) -> None:
            in_folder(self.dir, lambda: lock.acquire(timeout=max(0.0, limit - self.clock.mono()),
                                                      poll_interval=LOCK_POLL))

        notice_at = self.clock.mono() + WAIT_NOTICE
        try:
            try:
                wait_until(min(deadline, notice_at))
            except Timeout:
                if notice_at >= deadline:
                    raise
                log.info("waiting for another agent's GitHub call to finish...")
                wait_until(deadline)
        except Timeout:
            raise core.busy("another agent held the GitHub lock too long") from None
        except OSError as e:  # after Timeout, which is an OSError too
            raise unusable(self.lock_path, e) from None
        try:
            yield self
        finally:
            lock.release()

    # ---- one turn ----

    def probe(self, deadline: Deadline, send: Callable[[float], tuple[R, Limit | None]]) -> R:
        """One uncharged status request under the lock. Primary blocks don't stop it; secondary ones do.

        A secondary response is saved before the lock is released and exits 75 without an automatic retry.
        No call gap, budget charge or call-log row is added.
        """
        with self.hold(deadline.start_by):
            left = self.state.blocked_for(SECONDARY)
            if left > 0:
                raise _limited("every bucket", left, self.clock)
            deadline.wait(0)
            result, limit = send(deadline.left())
            if limit is not None:
                seconds = self.state.record_block(Block(limit.buckets, limit.seconds))
                raise StoppedOnAnswer(_limited(limit.what, seconds, self.clock), result)
            return result

    def turn(self, label: str, budget: int | None, bucket: str, deadline: Deadline, summary: str,
             send: Callable[[float], tuple[R, int, Limit | Stop | None]]) -> R:
        """One request through the shared throttle; returns what `send` returned with no rate limit.

        1. Check: the label's budget (exit 4) and a block on the bucket longer than TOLLBOOTH_MAX_WAIT (75).
        2. Without the lock: wait out a short block, then the bucket's call gap; the Deadline decides.
        3. Under the lock: check again, charge the label, call send(seconds_left), record the call.
        If another agent blocked or used the bucket while we waited for the lock, go round again.
        `send` returns (result, HTTP status, Limit, Stop or None). A Limit is recorded as a block for every
        agent; the turn then waits it out and sends again, up to MAX_ANSWERS limited answers. A limit
        on a resource the throttle doesn't track is not shared, and ends this call (exit 75). A Stop
        ends the call too, without resetting the shared backoff: GitHub gave up, it didn't answer. A
        limit or a Stop that ends the call is a StoppedOnAnswer that carries send's result.
        A request is charged, spaced and logged before it is sent, so a killed process pays and shows in the
        log with status 0.
        """
        answers = 0
        for _ in range(MAX_PASSES):
            self.check(label, budget, bucket)
            self._wait_turn(bucket, deadline)
            got = self._attempt(label, budget, bucket, deadline, summary, send)
            if got is None:
                continue
            result, verdict, seconds = got
            if verdict is None:
                return result
            if isinstance(verdict, Stop):
                raise StoppedOnAnswer(verdict.error, result)
            answers += 1
            try:
                if not verdict.buckets or answers >= MAX_ANSWERS:
                    raise _limited(verdict.what, seconds, self.clock)
                deadline.wait(seconds, limit=verdict.what)
            except TollboothError as e:  # the call stops on this answer: hand it to the caller
                raise StoppedOnAnswer(e, result) from None
        raise core.busy("still not our turn after repeated waits")

    def check(self, label: str, budget: int | None, bucket: str) -> None:
        """Fail before any work if `label` can't call `bucket` now: its budget is used up (exit 4), or the
        bucket is blocked for longer than TOLLBOOTH_MAX_WAIT (exit 75)."""
        look = self.state.look(label, bucket, SPACING[bucket])
        if budget is not None and look.used >= budget:
            raise _budget_error(label, budget)
        if look.blocked_for > core.SETTINGS.max_wait:
            raise _limited(bucket, look.blocked_for, self.clock)

    def _wait_turn(self, bucket: str, deadline: Deadline) -> None:
        left = self.state.blocked_for(bucket)
        if left > 0:
            deadline.wait(left, limit=bucket)
        deadline.wait(self.state.gap(bucket, SPACING[bucket]))

    def _attempt(self, label: str, budget: int | None, bucket: str, deadline: Deadline, summary: str,
                 send: Callable[[float], tuple[R, int, Limit | Stop | None]]
                 ) -> tuple[R, Limit | Stop | None, float] | None:
        """Under the lock: check again, record the start, send, record the answer. Returns send's result, its
        Limit or Stop and the seconds to wait for a Limit; None means another agent got in first.

        The time check comes before the start is recorded, and that can be slow (another agent's change to
        state.db), so send gets at least MIN_SEND_TIME: a charged request is always sent."""
        with self.hold(deadline.start_by):  # no request starts after it, so waiting longer is no use
            look = self.state.look(label, bucket, SPACING[bucket])
            if look.blocked_for > 0:  # another agent recorded a block while we waited for the lock
                return None
            if budget is not None and look.used >= budget:
                raise _budget_error(label, budget)  # checked under the lock, so calls at once can't overrun it
            if look.gap > SPACING_UNDER_LOCK:  # another agent's code search landed meanwhile
                return None
            deadline.wait(look.gap)
            call = self.state.start(label, bucket, summary)
            started = self.clock.mono()
            try:
                result, status, verdict = send(max(deadline.left(), MIN_SEND_TIME))
            except BaseException:  # no answer, Ctrl-C included: the call stays logged with status 0
                with contextlib.suppress(Exception):  # the error that ended the call is the one to report
                    self.state.finish(call, bucket, 0, self.clock.mono() - started)
                raise
            block = Block(verdict.buckets, verdict.seconds) if isinstance(verdict, Limit) else None
            seconds = self.state.finish(call, bucket, status, self.clock.mono() - started, block,
                                        reset_backoff=verdict is None)  # a Stop isn't a clean answer
            return result, verdict, seconds
