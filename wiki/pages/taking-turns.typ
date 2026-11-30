#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "taking-turns",
  title: "How do agents on one machine take turns calling GitHub?",
  layer: "L1",
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "A machine-wide lock lets one request through at a time, and a gap per bucket spaces the requests out.",
  up: <what-is-gh-tollbooth>,
  down: (<request-path>, <shared-state>),
)[
  #answer(scope: [Agents that call GitHub through gh-tollbooth on one machine.])[
    One machine-wide file lock lets one request through at a time, so the calls of every agent on the machine
    become a single stream.#src("docs/design.md", lines: (49, 50))

    - Each bucket also has a gap between calls, 0.5 s or more.#src("docs/design.md", lines: 50) #src("scripts/tollbooth_throttle.py", lines: 35)
    - The gap is slept outside the lock, and waiters try the lock every 0.2 s, so an agent that arrives during a
      long sweep gets in between the sweep's requests.#src("docs/design.md", lines: (50, 52))
    - There is no queue, so turn order is not first-come.#src("docs/design.md", lines: (51, 52))
  ]

  #panel[What happens when two agents call at once?][
    #sequence-figure(
      sequence(
        participants: (
          a: (label: [Agent A], kind: "actor"),
          b: (label: [Agent B], kind: "actor"),
          lock: (label: [Lock file], kind: "store"),
          github: (label: [GitHub API], kind: "external"),
        ),
        messages: (
          (from: "a", to: "a", label: [sleeps its gap],
           body: [Agent A first sleeps out the bucket's call gap, without holding the
             lock.#src("scripts/tollbooth_throttle.py", lines: (225, 229)) #src("scripts/tollbooth_throttle.py", lines: (148, 149))]),
          (from: "a", to: "lock", label: [takes the lock],
           body: [Then it takes the lock, giving up at `start_by`, the last moment a request can start, which is before
             its deadline.#src("scripts/tollbooth_throttle.py", lines: (143, 145)) #src("scripts/tollbooth_throttle.py", lines: 239) #src("scripts/tollbooth_throttle.py", lines: (87, 100))]),
          (from: "b", to: "lock", label: [tries every 0.2 s],
           body: [Agent B finds the lock held and tries again every 0.2 s. After 5 s of waiting it prints one
             "waiting" line on stderr.#src("scripts/tollbooth_throttle.py", lines: (28, 29)) #src("scripts/tollbooth_throttle.py", lines: (153, 167))]),
          (from: "a", to: "github", label: [request],
           body: [Under the lock, A first records its start: it charges its label, marks the bucket's call time and
             logs the call with status 0. Then it sends the request. A request killed from here on stays charged,
             spaced and logged.#src("scripts/tollbooth_throttle.py", lines: (247, 255)) #src("scripts/tollbooth_state.py", lines: (154, 171))]),
          (from: "github", to: "a", label: [answer], reply: true),
          (from: "a", to: "lock", label: [lets go],
           body: [A records the answer: the bucket's last call time again, and the status and seconds in its log row.
             Then it lets go of the lock.#src("scripts/tollbooth_throttle.py", lines: (256, 259)) #src("scripts/tollbooth_state.py", lines: (173, 197)) #src("scripts/tollbooth_throttle.py", lines: (172, 175))]),
          (from: "b", to: "lock", label: [takes the lock],
           body: [B gets the lock. A has just used the bucket, so B sleeps the new gap under the lock when it is
             2.5 s or less. A longer gap, such as code search's 6.5 s, makes B let go and take its turn
             again.#src("scripts/tollbooth_throttle.py", lines: (245, 248)) #src("scripts/tollbooth_throttle.py", lines: 32) #src("scripts/tollbooth_throttle.py", lines: 35) #src("scripts/tollbooth_throttle.py", lines: (196, 201))]),
          (from: "b", to: "github", label: [request]),
        ),
      ),
      caption: [Two agents, one lock: B waits for A's request to finish],
    )
  ]

  #panel[How long will an agent wait for its turn?][
    Every request has a deadline: `TOLLBOOTH_DEADLINE`, 100 s by default, for waiting on the lock, a block or
    GitHub.#src("SKILL.md", lines: (126, 127)) #src("scripts/tollbooth_core.py", lines: 44)
    That keeps a command inside the 120 s default timeout of Claude Code's Bash tool.#src("SKILL.md", lines: (127, 128))

    No request starts with less than 15 s left, or half the deadline if that is shorter, and the wait for the lock
    ends at that moment too.#src("docs/design.md", lines: (119, 121)) #src("scripts/tollbooth_throttle.py", lines: 30) #src("scripts/tollbooth_throttle.py", lines: (99, 100))
    An agent that can't get the lock by then stops with exit 76: gh-tollbooth is busy, not rate-limited, so it
    waits a minute and retries once.#src("scripts/tollbooth_throttle.py", lines: (168, 169)) #src("scripts/tollbooth_core.py", lines: (57, 60)) #src("scripts/tollbooth_core.py", lines: 48)
    What 76 and the other codes ask of an agent: @exit-codes
  ]

  #panel[What are the limits of taking turns?][
    #callout(kind: "warning", title: [Known limits])[
      - Agents waiting at the same moment are served in any order. Under heavy code-search contention, an
        earlier caller can exit 76 while a later one is served.#src("docs/design.md", lines: (276, 278))
      - If the lock file is deleted while it is held, a later agent can't see the holder, and the two overlap
        once.#src("docs/design.md", lines: 279)
      - Turn-taking binds only agents that go through gh-tollbooth: raw `gh` or `curl` calls bypass
        it.#src("docs/design.md", lines: (274, 275))
    ]

    There is no first-come queue today; the code's own note says to add one if agents
    starve.#src("scripts/tollbooth_throttle.py", lines: (148, 149))
  ]
]
