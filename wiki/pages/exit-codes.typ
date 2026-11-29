#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "exit-codes",
  title: "What does each exit code tell an agent to do?",
  layer: "L1",
  commit: "b73fd53aa56df7d1d06eed58b9e9b4a74a87fff9",
  summary: "Seven exit codes, each with one meaning and one next step: 75 means stop, 76 means retry once.",
  up: <what-is-gh-tollbooth>,
  down: (<rate-limit-handling>, <request-path>),
)[
  #answer(scope: [Every gh-tollbooth command. Ctrl-C exits 130.#src("docs/design.md", lines: (243, 244)) #src("docs/design.md", lines: 241)])[
    gh-tollbooth ends with one of seven exit codes, and the table says what each one means.#src("docs/design.md", lines: (247, 255))

    - 75 and 76 split "stop" from "try again": 75 is a GitHub rate limit, 76 means gh-tollbooth was busy or ran
      out of time.#src("scripts/tollbooth_core.py", lines: (46, 47))
    - Every failure is one `gh-tollbooth: ...` line on stderr, never a traceback.#src("docs/design.md", lines: 241)
    - `sweep` and `repos` print the rows they have before they exit 3.#src("docs/design.md", lines: 252)
  ]

  #panel[What does each code mean, and what should the agent do?][
    #table(
      columns: (auto, 1fr, 1fr),
      table.header[Code][Meaning][What to do],
      [0], [OK#src("docs/design.md", lines: 249)], [Done#src("SKILL.md", lines: 113)],
      [1], [No token, no answer from GitHub, an HTTP error answer, no usable state folder, or a
        bug#src("docs/design.md", lines: 250)], [Read the message: for example run `gh auth login`, or set
        `GH_TOKEN`#src("SKILL.md", lines: (114, 117))],
      [2], [gh-tollbooth refused the command line, the request or an input
        file#src("docs/design.md", lines: 251)], [Nothing was sent; fix the command#src("SKILL.md", lines: (118, 119))],
      [3], [GitHub gave up on all or part of a request#src("docs/design.md", lines: 252)], [Make the query
        lighter#src("SKILL.md", lines: (120, 121))],
      [4], [Budget used up#src("docs/design.md", lines: 253)], [Stop querying and report what you
        have#src("SKILL.md", lines: 124)],
      [75], [GitHub rate limit#src("docs/design.md", lines: 254)], [Stop and report the reset time from the
        message; never retry in a loop#src("SKILL.md", lines: 125)],
      [76], [Busy or out of time#src("docs/design.md", lines: 255)], [Wait a minute and retry once; if it happens
        again, stop and report#src("SKILL.md", lines: (126, 129))],
    )
  ]

  #panel[Why are 75 and 76 different?][
    Each request has a deadline, and every wait asks it first. When a wait doesn't fit, the deadline picks the
    code: 75 when the wait is for a rate limit, 76 when it isn't.#src("scripts/tollbooth_throttle.py", lines: (152, 156))
    In the multi-agent playbook, an exit 75 makes the orchestrator cancel the subagents that haven't started,
    since they would hit the same wall.#src("SKILL.md", lines: (160, 161))
    An exit 76 only means gh-tollbooth was busy: that agent retries once later, and nothing is
    cancelled.#src("SKILL.md", lines: (161, 162))
  ]

  #panel[What does a failure look like?][
    - One `gh-tollbooth: ...` line on stderr, with hidden characters shown as `?`, never quoting a file's text
      or a token.#src("docs/design.md", lines: (241, 242))
    - A bug prints `internal error (Type: message); please report it` and exits 1.#src("docs/design.md", lines: (242, 243))
    - A usage error prints Click's usage message and exits 2.#src("docs/design.md", lines: 243)
    - After a non-zero exit from `sweep` or `repos`, the redirected file holds only the rows fetched before the
      failure.#src("SKILL.md", lines: (132, 133))

    One command class turns every failure into that line and its code.#src("scripts/tollbooth_cli.py", lines: (106, 126))
    Where each code comes from in a request: @request-path
  ]
]
