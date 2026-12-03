"""tollbooth_state: the shared state, in state.db: one SQLite file in the state folder that every agent shares.

It holds the last call time per bucket (for the call gap), the blocks every agent must honor, the budget
charges per label and hour, the shared backoff for a secondary limit that names no wait, and the call log.
A request is two writes, each one transaction:
- start(), before it is sent: charge the label, mark the bucket's call time and add a log row with status 0.
  So a request killed while it waits for GitHub (Ctrl-C, SIGTERM, SIGKILL) is already charged, spaced and logged.
- finish(), after: mark the call time again (the gap counts from the answer), record the blocks and the
  backoff, and set the log row's status and time.
Reads: look() (what a turn checks, in one transaction), blocked_for(), gap(), used() and entries().
Every step is one short transaction, safe with or without the machine-wide lock. A folder or file that can't
be used is exit 1; another agent's change that takes too long is exit 76.
Not here: the lock, the rules of a turn and the bucket list (tollbooth_throttle).
"""
from __future__ import annotations

import errno
import os
import re
import sqlite3
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import TypeVar

from tenacity import retry, retry_if_exception, stop_after_attempt

import tollbooth_core as core
from tollbooth_core import EX_FAIL, TollboothError, log
from tollbooth_text import printable

T = TypeVar("T")

FS_RETRIES = 5             # tries for a file step whose folder someone deletes (rm -rf ~/.cache/gh-tollbooth)
# How a file step fails when the folder is deleted under it: not found, mkdir losing a race (exists),
# and on macOS, creating a file in a folder that is being deleted (invalid argument)
VANISHED = (errno.ENOENT, errno.EEXIST, errno.EINVAL)
FIRST_BACKOFF = 60         # seconds to wait after a secondary limit that names none; doubled on each such answer
BLOCK_CAP = 3600           # seconds; GitHub limits reset hourly, so a longer wait is recorded as one hour...
BLOCK_STALE = 3700         # ...and a block further ahead than this can't be real (a clock step): it is ignored
BUDGET_WINDOW_HOURS = 24   # a budget counts the charges of this hour and the 24 before it
STATE_WAIT = 10            # seconds to wait for another agent's change to state.db (each is one short transaction)
LOG_KEEP = 5000            # calls kept in the call log; older ones are deleted
LOG_SUMMARY = 160          # characters kept of what each call asked

# The tables of state.db, made on first use. STRICT: SQLite refuses a value of the wrong type, so readers
# don't have to check what they get back.
SCHEMA = """
CREATE TABLE IF NOT EXISTS last_call (bucket TEXT PRIMARY KEY, at REAL NOT NULL) STRICT;
CREATE TABLE IF NOT EXISTS block (bucket TEXT PRIMARY KEY, until REAL NOT NULL) STRICT;
CREATE TABLE IF NOT EXISTS charge (label TEXT NOT NULL, hour INTEGER NOT NULL, n INTEGER NOT NULL CHECK (n >= 0),
                                   PRIMARY KEY (label, hour)) STRICT;
CREATE TABLE IF NOT EXISTS call (id INTEGER PRIMARY KEY, at REAL NOT NULL, label TEXT NOT NULL, pid INTEGER NOT NULL,
                                 bucket TEXT NOT NULL, status INTEGER NOT NULL, secs REAL NOT NULL,
                                 summary TEXT NOT NULL) STRICT;
CREATE TABLE IF NOT EXISTS backoff (id INTEGER PRIMARY KEY CHECK (id = 1), seconds REAL NOT NULL) STRICT;
"""


@dataclass(frozen=True)
class Call:
    """One row of the call log."""
    at: float       # wall-clock Unix time the request started
    label: str
    pid: int
    bucket: str
    status: int     # HTTP status, 0 if GitHub gave no answer (or not yet)
    secs: float
    summary: str    # what was asked, cut to LOG_SUMMARY characters, hidden characters as "?"


@dataclass(frozen=True)
class Look:
    """What a turn checks before it sends, read in one transaction."""
    blocked_for: float  # seconds until the bucket's block ends; 0 or less: not blocked
    used: int           # calls charged to the label in the budget window
    gap: float          # seconds to wait before the next call in the bucket


@dataclass(frozen=True)
class Block:
    """What a rate-limited answer makes every agent do: stop `buckets` for `seconds`.

    `seconds` None: GitHub didn't say, so the shared backoff decides. No buckets: nothing is shared."""
    buckets: tuple[str, ...]
    seconds: float | None


def unusable(path: Path, e: BaseException) -> TollboothError:
    """Exit 1: the state folder or a file in it can't be used (permissions, a file in the way, ...)."""
    return TollboothError(f"can't use {path} ({getattr(e, 'strerror', None) or e}); fix its permissions or set "
                          "TOLLBOOTH_STATE_DIR to a folder you can write to", EX_FAIL)


def _vanished(e: BaseException) -> bool:
    if isinstance(e, sqlite3.OperationalError):  # SQLite can't open, read or write a file whose folder was deleted
        code = getattr(e, "sqlite_errorcode", 0)
        return ((code & 0xFF) in (sqlite3.SQLITE_CANTOPEN, sqlite3.SQLITE_IOERR)
                or code == sqlite3.SQLITE_READONLY_DBMOVED)
    return isinstance(e, OSError) and e.errno in VANISHED


@retry(retry=retry_if_exception(_vanished), stop=stop_after_attempt(FS_RETRIES), reraise=True)
def in_folder(folder: Path, step: Callable[[], T]) -> T:
    """Run a file step in `folder`, making the folder first; if it vanished meanwhile, try again.

    After FS_RETRIES tries, the last error goes to the caller.
    """
    folder.mkdir(parents=True, exist_ok=True)
    return step()


class State:
    """state.db in `folder`. Times come from `clock`'s wall clock: they are shared between processes."""

    def __init__(self, folder: Path, clock: core.Clock):
        self.folder = folder
        self.clock = clock
        self.path = folder / "state.db"
        try:
            folder.mkdir(parents=True, exist_ok=True)
        except OSError as e:
            raise unusable(folder, e) from None

    # ---- reads ----

    def look(self, label: str, bucket: str, spacing: float) -> Look:
        """The bucket's block, the label's charges and the bucket's call gap (`spacing` seconds), at once."""
        return self._run(lambda con: Look(self._blocked_for(con, bucket), self._used(con, label),
                                          self._gap(con, bucket, spacing)), write=False)

    def blocked_for(self, bucket: str) -> float:
        """Seconds until a recorded block on `bucket` ends (0 or less if none). Blocks over an hour ahead are stale."""
        return self._run(lambda con: self._blocked_for(con, bucket), write=False)

    def gap(self, bucket: str, spacing: float) -> float:
        """Seconds to wait before the next call in `bucket`: what is left of `spacing` since its last call.
        A last call in the future waits 0."""
        return self._run(lambda con: self._gap(con, bucket, spacing), write=False)

    def used(self, label: str) -> int:
        """Calls charged to `label` in this hour and the 24 before it (the hour after counts too: a clock step)."""
        return self._run(lambda con: self._used(con, label), write=False)

    def entries(self, since: float = 0.0) -> list[Call]:
        """Calls logged at or after `since` (wall-clock time), oldest first, hidden characters as "?"."""
        rows = self._run(lambda con: con.execute("SELECT at, label, pid, bucket, status, secs, summary FROM call "
                                                 "WHERE at >= ? ORDER BY id", (since,)).fetchall(), write=False)
        return [Call(at, printable(label), pid, printable(bucket), status, secs, printable(summary))
                for at, label, pid, bucket, status, secs, summary in rows]

    # ---- a request: two writes ----

    def start(self, label: str, bucket: str, summary: str) -> int:
        """Before a request is sent: charge `label`, mark `bucket`'s call time and log the call with status 0.
        Returns the call's id, for finish(). Charges older than the budget window are deleted, and the log
        keeps its newest LOG_KEEP calls."""
        summary = printable(re.sub(r"\s+", " ", summary))[:LOG_SUMMARY]

        def record(con: sqlite3.Connection) -> int:
            now = self.clock.now()
            hour = int(now // 3600)
            con.execute("DELETE FROM charge WHERE hour NOT BETWEEN ? AND ?", (hour - BUDGET_WINDOW_HOURS, hour + 1))
            con.execute("INSERT INTO charge VALUES (?, ?, 1) ON CONFLICT (label, hour) DO UPDATE SET n = n + 1",
                        (label, hour))
            self._mark(con, bucket, now)
            call = con.execute("INSERT INTO call (at, label, pid, bucket, status, secs, summary) "
                               "VALUES (?, ?, ?, ?, 0, 0, ?)", (now, label, os.getpid(), bucket, summary)).lastrowid
            con.execute("DELETE FROM call WHERE id <= ? - ?", (call, LOG_KEEP))
            return call or 0
        return self._run(record)

    def finish(self, call: int, bucket: str, status: int, secs: float, block: Block | None = None,
               reset_backoff: bool = False) -> float:
        """After a request: mark `bucket`'s call time again, set the log row's `status` (0: no answer) and `secs`,
        and record `block` for every agent. Returns the seconds the block lasts (0 without one).

        A block's wait is its own seconds, or the shared backoff's: FIRST_BACKOFF, doubled on each such answer
        to any agent. Either is cut to BLOCK_CAP. A shorter block never shortens a longer one, unless the stored
        one is stale (more than BLOCK_STALE ahead). `reset_backoff`: GitHub answered without a limit, so the
        next backoff starts at FIRST_BACKOFF again.
        """
        def record(con: sqlite3.Connection) -> float:
            now = self.clock.now()
            self._mark(con, bucket, now)
            con.execute("UPDATE call SET status = ?, secs = ? WHERE id = ?", (status, secs, call))
            if reset_backoff:
                con.execute("DELETE FROM backoff")
            if block is None:
                return 0.0
            return self._record_block(con, block, now)
        return self._run(record)

    def record_block(self, block: Block) -> float:
        """Record a limit and advance its backoff atomically, without charging or logging a request."""
        return self._run(lambda con: self._record_block(con, block, self.clock.now()))

    # ---- inside one transaction ----

    def _record_block(self, con: sqlite3.Connection, block: Block, now: float) -> float:
        seconds = min(self._next_backoff(con) if block.seconds is None else block.seconds, BLOCK_CAP)
        for b in block.buckets:
            con.execute("INSERT INTO block VALUES (:b, :until) ON CONFLICT (bucket) DO UPDATE SET until = "
                        "CASE WHEN until - :now > :stale THEN excluded.until ELSE max(until, excluded.until) END",
                        {"b": b, "until": now + seconds, "now": now, "stale": BLOCK_STALE})
        return seconds

    def _blocked_for(self, con: sqlite3.Connection, bucket: str) -> float:
        row = con.execute("SELECT until FROM block WHERE bucket = ?", (bucket,)).fetchone()
        left = row[0] - self.clock.now() if row else 0.0
        return 0.0 if left > BLOCK_STALE else left

    def _gap(self, con: sqlite3.Connection, bucket: str, spacing: float) -> float:
        row = con.execute("SELECT at FROM last_call WHERE bucket = ?", (bucket,)).fetchone()
        elapsed = self.clock.now() - row[0] if row else spacing
        return spacing - elapsed if 0 <= elapsed < spacing else 0.0

    def _used(self, con: sqlite3.Connection, label: str) -> int:
        hour = int(self.clock.now() // 3600)
        sql = "SELECT coalesce(sum(n), 0) FROM charge WHERE label = ? AND hour BETWEEN ? AND ?"
        return con.execute(sql, (label, hour - BUDGET_WINDOW_HOURS, hour + 1)).fetchone()[0]

    @staticmethod
    def _mark(con: sqlite3.Connection, bucket: str, now: float) -> None:
        con.execute("INSERT INTO last_call VALUES (?, ?) ON CONFLICT (bucket) DO UPDATE SET at = excluded.at",
                    (bucket, now))

    @staticmethod
    def _next_backoff(con: sqlite3.Connection) -> float:
        """The shared backoff's wait now; the next one is twice as long. It lives in state.db, so it keeps
        growing across calls and agents until an answer that isn't a limit."""
        row = con.execute("SELECT seconds FROM backoff").fetchone()
        seconds = row[0] if row else float(FIRST_BACKOFF)
        con.execute("INSERT INTO backoff VALUES (1, :s) ON CONFLICT (id) DO UPDATE SET seconds = :s",
                    {"s": min(seconds * 2, BLOCK_CAP)})
        return seconds

    def _run(self, work: Callable[[sqlite3.Connection], T], write: bool = True) -> T:
        """Run `work` in one transaction on state.db and close the connection.

        A write starts with BEGIN IMMEDIATE, SQLite's write lock, so what it reads and what it writes are
        one step for every agent; another agent waits up to STATE_WAIT seconds, then gets exit 76. A deleted
        folder is made again (in_folder). A file that isn't a database is moved to state.db.broken. Any
        other error is exit 1.
        """
        def once() -> T:
            con = sqlite3.connect(self.path, timeout=STATE_WAIT, isolation_level=None)
            try:
                con.executescript(SCHEMA)
                con.execute("BEGIN IMMEDIATE" if write else "BEGIN")
                result = work(con)
                con.execute("COMMIT")
                return result
            finally:
                con.close()  # an unfinished transaction is rolled back

        try:
            return in_folder(self.folder, once)
        except sqlite3.DatabaseError as e:
            if (getattr(e, "sqlite_errorcode", 0) & 0xFF) not in (sqlite3.SQLITE_NOTADB, sqlite3.SQLITE_CORRUPT):
                raise self._error(e) from None
        except OSError as e:
            raise unusable(self.folder, e) from None
        log.warning("%s is not a SQLite database; moved it to state.db.broken and started a new one", self.path)
        try:
            self.path.replace(self.path.with_name("state.db.broken"))
            return in_folder(self.folder, once)
        except (sqlite3.DatabaseError, OSError) as e:
            raise self._error(e) from None

    def _error(self, e: sqlite3.DatabaseError | OSError) -> TollboothError:
        if isinstance(e, sqlite3.DatabaseError) and (getattr(e, "sqlite_errorcode", 0) & 0xFF) == sqlite3.SQLITE_BUSY:
            return core.busy("another agent held the state file too long")
        return unusable(self.path, e)
