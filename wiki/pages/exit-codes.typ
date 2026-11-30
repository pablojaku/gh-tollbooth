#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "exit-codes",
  title: "What does each exit code tell an agent to do?",
  layer: "L1",
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "Seven exit codes, each with one meaning and one next step: 75 means stop, 76 means retry once.",
  up: <what-is-gh-tollbooth>,
  down: (<rate-limit-handling>, <request-path>),
)[
  #answer(scope: [Every gh-tollbooth command. Ctrl-C exits 130.#src("docs/design.md", lines: (250, 251)) #src("docs/design.md", lines: 248)])[
    gh-tollbooth ends with one of seven exit codes, and the table says what each one means.#src("docs/design.md", lines: (254, 262))

    - 75 and 76 split "stop" from "try again": 75 is a GitHub rate limit, 76 means gh-tollbooth was busy or ran
      out of time.#src("scripts/tollbooth_core.py", lines: (46, 47))
    - Every failure is one `gh-tollbooth: ...` line on stderr, never a traceback.#src("docs/design.md", lines: 248)
    - `sweep` and `repos` print the rows they have before they exit 3.#src("docs/design.md", lines: 259)
  ]

  #panel[What does each code mean, and what should the agent do?][
    #table(
      columns: (auto, 1fr, 1fr),
      table.header[Code][Meaning][What to do],
      [0], [OK#src("docs/design.md", lines: 256)], [Done#src("SKILL.md", lines: 113)],
      [1], [No token, no answer from GitHub, an HTTP error answer, no usable state folder, or a
        bug#src("docs/design.md", lines: 257)], [Read the message: for example run `gh auth login`, or set
        `GH_TOKEN`#src("SKILL.md", lines: (114, 117))],
      [2], [gh-tollbooth refused the command line, the request or an input
        file#src("docs/design.md", lines: 258)], [Nothing was sent; fix the command#src("SKILL.md", lines: (118, 119))],
      [3], [GitHub gave up on all or part of a request#src("docs/design.md", lines: 259)], [Make the query
        lighter#src("SKILL.md", lines: (120, 121))],
      [4], [Budget used up#src("docs/design.md", lines: 260)], [Stop querying and report what you
        have#src("SKILL.md", lines: 124)],
      [75], [GitHub rate limit#src("docs/design.md", lines: 261)], [Stop and report the reset time from the
        message; never retry in a loop#src("SKILL.md", lines: 125)],
      [76], [Busy or out of time#src("docs/design.md", lines: 262)], [Wait a minute and retry once; if it happens
        again, stop and report#src("SKILL.md", lines: (126, 129))],
    )
  ]

  #panel[Why are 75 and 76 different?][
    Each request has a deadline, and every wait asks it first. When a wait doesn't fit, the deadline picks the
    code: 75 when the wait is for a rate limit, 76 when it isn't.#src("scripts/tollbooth_throttle.py", lines: (90, 91)) #src("scripts/tollbooth_throttle.py", lines: (117, 120))
    A wait fits only if a request can still start after it, by `start_by`: the deadline minus 15 s, or half the
    deadline if that is shorter.#src("scripts/tollbooth_throttle.py", lines: (91, 93)) #src("scripts/tollbooth_throttle.py", lines: (106, 108)) #src("scripts/tollbooth_throttle.py", lines: 30)
    The wait for the lock ends at that same moment, and that is exit 76 as well.#src("scripts/tollbooth_throttle.py", lines: 239) #src("scripts/tollbooth_throttle.py", lines: (168, 169))
    Every 76 is built by one function, `busy()` in `tollbooth_core`.#src("scripts/tollbooth_core.py", lines: (57, 60)) #src("scripts/tollbooth_core.py", lines: 48) #src("scripts/tollbooth_throttle.py", lines: 120) #src("scripts/tollbooth_throttle.py", lines: 169) #src("scripts/tollbooth_throttle.py", lines: 214) #src("scripts/tollbooth_state.py", lines: 266)
    In the multi-agent playbook, an exit 75 makes the orchestrator cancel the subagents that haven't started,
    since they would hit the same wall.#src("SKILL.md", lines: (160, 161))
    An exit 76 only means gh-tollbooth was busy: that agent retries once later, and nothing is
    cancelled.#src("SKILL.md", lines: (161, 162))
  ]

  #panel[What does a failure look like?][
    - One `gh-tollbooth: ...` line on stderr, with hidden characters shown as `?`, never quoting a file's text
      or a token.#src("docs/design.md", lines: (248, 249))
    - A bug prints `internal error (Type: message); please report it` and exits 1.#src("docs/design.md", lines: (249, 250))
    - A usage error prints Click's usage message and exits 2.#src("docs/design.md", lines: 250)
    - After a non-zero exit from `sweep` or `repos`, the redirected file holds only the rows fetched before the
      failure.#src("SKILL.md", lines: (132, 133))

    One command class turns every failure into that line and its code.#src("scripts/tollbooth_cli.py", lines: (106, 126))
    Where each code comes from in a request: @request-path
  ]
]
