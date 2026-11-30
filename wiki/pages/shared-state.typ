#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "shared-state",
  title: "What do agents share on disk, and how does it stay consistent?",
  layer: "L2",
  commit: "4fe5ddeb0be9afeacdefad482077c3bee85b469a",
  summary: "One folder with a lock file and one SQLite file, changed one short transaction at a time; a request is two writes.",
  up: <taking-turns>,
  down: (<settings-and-install>,),
)[
  #answer(scope: [Every agent on a machine that uses the same state folder.])[
    Everything the agents share is in one folder, `~/.cache/gh-tollbooth` by default: a lock file and one SQLite
    file, `state.db`.#src("README.md", lines: (90, 92))

    - Every step is one short SQLite transaction. A write starts with `BEGIN IMMEDIATE`, so what it reads and what
      it writes are one step for every agent.#src("docs/design.md", lines: (79, 83))
    - A request is two writes, one before it is sent and one after, so a request killed in between has still
      paid and is in the log.#src("docs/design.md", lines: (79, 82))
    - The tables are `STRICT`, so a value of the wrong type is refused when it is written.#src("docs/design.md", lines: (83, 85))
    - Times shared between processes use the wall clock; a call's own deadline uses the monotonic
      clock.#src("docs/design.md", lines: (89, 90))
  ]

  #panel[What is in state.db?][
    #table(
      columns: (auto, 1fr),
      table.header[Table][What it holds],
      [`last_call`], [The last call time per bucket, for spacing],
      [`block`], [Until when each bucket is blocked],
      [`charge`], [Budget charges per label and hour],
      [`backoff`], [The shared secondary-limit backoff],
      [`call`], [The call log],
    )
    #src("docs/design.md", lines: (72, 74)) #src("scripts/tollbooth_state.py", lines: (48, 56))

    The call log keeps the newest 5,000 calls: the time the request started, label, process id, bucket, HTTP
    status (0 if there was no answer, or not yet), seconds, and what was asked, cut to 160
    characters.#src("docs/design.md", lines: (75, 77)) #src("scripts/tollbooth_state.py", lines: (60, 69)) #src("scripts/tollbooth_state.py", lines: (43, 44))
    Budgets don't depend on it.#src("docs/design.md", lines: 77)
  ]

  #panel[What does one request write?][
    `tollbooth_state.py` owns `state.db`. A request is two writes, each one transaction.#src("scripts/tollbooth_state.py", lines: (5, 9)) #src("scripts/tollbooth_state.py", lines: (1, 1)) #src("scripts/tollbooth_state.py", lines: (113, 114)) #src("scripts/tollbooth_throttle.py", lines: 8)

    + Before the send, `start()` charges the label, marks the bucket's call time and adds a log row with status 0.
      The log row is part of this transaction, so it can't be lost on its own.#src("scripts/tollbooth_state.py", lines: (154, 171))
    + After the answer, `finish()` marks the call time again, sets the row's status and seconds, and writes any
      block. A clean answer, one that is not a limit and not a 502/504, also resets the shared
      backoff.#src("scripts/tollbooth_state.py", lines: (173, 197)) #src("scripts/tollbooth_throttle.py", lines: (256, 259)) #src("scripts/tollbooth_loop.py", lines: (80, 81)) #src("scripts/tollbooth_http.py", lines: (298, 299))

    A request killed while GitHub has it (Ctrl-C, `kill`, a closed terminal) stays charged, spaced and logged with
    status 0.#src("docs/design.md", lines: (79, 82)) #src("scripts/tollbooth_throttle.py", lines: (248, 255))
  ]

  #panel[What happens when two agents write at once?][
    Each step opens `state.db`, starts a transaction, does its work, commits and closes; an unfinished transaction
    is rolled back.#src("scripts/tollbooth_state.py", lines: (239, 248))
    A write takes SQLite's write lock at once with `BEGIN IMMEDIATE`, and another agent waits up to 10 s for
    it.#src("scripts/tollbooth_state.py", lines: (231, 236)) #src("scripts/tollbooth_state.py", lines: 42)
    An agent that waits longer gets exit 76: "another agent held the state file too
    long".#src("scripts/tollbooth_state.py", lines: (264, 266)) #src("scripts/tollbooth_core.py", lines: (57, 60)) #src("scripts/tollbooth_core.py", lines: 48)
  ]

  #panel[What if the state breaks?][
    #table(
      columns: (auto, 1fr),
      table.header[What goes wrong][What gh-tollbooth does],
      [`state.db` is not a database], [Moves it to `state.db.broken`, starts a new one, and says so in one stderr
        line#src("scripts/tollbooth_state.py", lines: (250, 262))],
      [Someone deletes the folder while agents run], [Makes it again, up to 5 tries#src("scripts/tollbooth_state.py", lines: (34, 37)) #src("scripts/tollbooth_state.py", lines: (95, 110))],
      [The folder or a file in it can't be used], [Exit 1, with a hint to fix its permissions or set
        `TOLLBOOTH_STATE_DIR`#src("scripts/tollbooth_state.py", lines: (89, 92))],
      [A block is more than 3,700 s ahead], [Ignores it, as the sign of a clock step#src("scripts/tollbooth_state.py", lines: 40) #src("scripts/tollbooth_state.py", lines: (201, 204))],
      [A last call time is in the future], [Waits no gap#src("scripts/tollbooth_state.py", lines: (206, 209))],
    )

    A block is never recorded for more than an hour, and a shorter block never shortens a longer one, unless the
    stored one is stale.#src("scripts/tollbooth_state.py", lines: (178, 181)) #src("scripts/tollbooth_state.py", lines: (191, 195)) #src("scripts/tollbooth_state.py", lines: 39)
  ]

  #panel[Why two clocks?][
    The wall clock gives the times that processes share in `state.db`. The monotonic clock gives a call's own
    deadline, so a step of the wall clock can't bend it.#src("scripts/tollbooth_core.py", lines: (98, 107))
    Both come from one `Clock` seam: the system clock in production, and a fake that never sleeps in the
    tests.#src("scripts/tollbooth_core.py", lines: (98, 99)) #src("tests/_fixtures.py", lines: (62, 64))
  ]
]
