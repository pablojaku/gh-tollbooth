#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "shared-state",
  title: "What do agents share on disk, and how does it stay consistent?",
  layer: "L2",
  commit: "b73fd53aa56df7d1d06eed58b9e9b4a74a87fff9",
  summary: "One folder with a lock file and one SQLite file, changed one short transaction at a time.",
  up: <taking-turns>,
  down: (<settings-and-install>,),
)[
  #answer(scope: [Every agent on a machine that uses the same state folder.])[
    Everything the agents share is in one folder, `~/.cache/gh-tollbooth` by default: a lock file and one SQLite
    file, `state.db`.#src("README.md", lines: (72, 74))

    - Every step is one short SQLite transaction. A write starts with `BEGIN IMMEDIATE`, so what it reads and what
      it writes are one step for every agent.#src("docs/design.md", lines: (77, 78))
    - The tables are `STRICT`, so a value of the wrong type is refused when it is written.#src("docs/design.md", lines: (78, 79))
    - Times shared between processes use the wall clock; a call's own deadline uses the monotonic
      clock.#src("docs/design.md", lines: 84)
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
    #src("docs/design.md", lines: (70, 72)) #src("scripts/tollbooth_throttle.py", lines: (58, 67))

    The call log keeps the newest 5,000 calls: time, label, process id, bucket, HTTP status (0 if there was no
    answer), seconds, and what was asked, cut to 160 characters.#src("docs/design.md", lines: (73, 75))
    It is informational: budgets don't depend on it, and a call that can't be logged is
    dropped.#src("docs/design.md", lines: 75) #src("scripts/tollbooth_throttle.py", lines: 440)
  ]

  #panel[What happens when two agents write at once?][
    Each step opens `state.db`, starts a transaction, does its work, commits and closes; an unfinished transaction
    is rolled back.#src("scripts/tollbooth_throttle.py", lines: (341, 350))
    A write takes SQLite's write lock at once with `BEGIN IMMEDIATE`, and another agent waits up to 10 s for
    it.#src("scripts/tollbooth_throttle.py", lines: (336, 337)) #src("scripts/tollbooth_throttle.py", lines: 52)
    An agent that waits longer gets exit 76: "another agent held the state file too
    long".#src("scripts/tollbooth_throttle.py", lines: (366, 368)) #src("scripts/tollbooth_throttle.py", lines: (110, 112)) #src("scripts/tollbooth_core.py", lines: 48)
  ]

  #panel[What if the state breaks?][
    #table(
      columns: (auto, 1fr),
      table.header[What goes wrong][What gh-tollbooth does],
      [`state.db` is not a database], [Moves it to `state.db.broken`, starts a new one, and says so in one stderr
        line#src("scripts/tollbooth_throttle.py", lines: (354, 362))],
      [Someone deletes the folder while agents run], [Makes it again, up to 5 tries#src("scripts/tollbooth_throttle.py", lines: (35, 38)) #src("scripts/tollbooth_throttle.py", lines: (140, 147))],
      [The folder or a file in it can't be used], [Exit 1, with a hint to fix its permissions or set
        `TOLLBOOTH_STATE_DIR`#src("scripts/tollbooth_throttle.py", lines: (127, 130))],
      [A block is more than 3,700 s ahead], [Ignores it, as the sign of a clock step#src("scripts/tollbooth_throttle.py", lines: 50) #src("scripts/tollbooth_throttle.py", lines: (371, 376))],
      [A last call time is in the future], [Waits no gap#src("scripts/tollbooth_throttle.py", lines: (378, 383))],
    )

    A block is never recorded for more than an hour, and a shorter block never shortens a longer one, unless the
    stored one is stale.#src("scripts/tollbooth_throttle.py", lines: (389, 390)) #src("scripts/tollbooth_throttle.py", lines: (400, 403))
  ]

  #panel[Why two clocks?][
    The wall clock gives the times that processes share in `state.db`. The monotonic clock gives a call's own
    deadline, so a step of the wall clock can't bend it.#src("scripts/tollbooth_core.py", lines: (95, 101))
    Both come from one `Clock` seam: the system clock in production, and a fake that never sleeps in the
    tests.#src("scripts/tollbooth_core.py", lines: (92, 93)) #src("tests/_fixtures.py", lines: (61, 63))
  ]
]
