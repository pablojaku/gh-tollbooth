#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "budgets",
  title: "What is a budget, and what can't it stop?",
  layer: "L1",
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "A cooperative cap on the GitHub requests one label makes in about a day.",
  up: <what-is-gh-tollbooth>,
  down: (<request-path>, <shared-state>),
)[
  #answer(scope: [Requests made through gh-tollbooth under a label other than `anon`.#src("docs/design.md", lines: (61, 62)) #src("scripts/tollbooth_loop.py", lines: (38, 41))])[
    A budget caps the GitHub requests made under one label in the last 24 to 25 hours, set with
    `--as LABEL --budget N`.#src("docs/design.md", lines: (58, 59))

    - An orchestrator uses budgets to split what is left of GitHub's limit among its subagents, for example
      4 agents × 25 calls.#src("SKILL.md", lines: 150)
    - A request is charged just before it is sent, so a killed process still pays.#src("docs/design.md", lines: (59, 60)) #src("scripts/tollbooth_throttle.py", lines: (248, 252))
    - The budget is checked again under the lock, so parallel calls can't overrun it.#src("docs/design.md", lines: (60, 61)) #src("scripts/tollbooth_throttle.py", lines: (243, 244))
    - It is cooperative: it can't stop an agent that drops `--budget`, picks another label or calls GitHub
      another way.#src("docs/design.md", lines: (64, 65))
  ]

  #panel[How is a budget counted?][
    + `State.start()` adds one charge to the label's row for the current wall-clock hour, in
      `state.db`. The same write also marks the bucket's call time and adds the request's log row, so the three
      happen together or not at all.#src("scripts/tollbooth_state.py", lines: (154, 171)) #src("scripts/tollbooth_throttle.py", lines: 248) #src("scripts/tollbooth_state.py", lines: (231, 232)) #src("scripts/tollbooth_state.py", lines: (243, 245)) #src("scripts/tollbooth_state.py", lines: (113, 119))
    + That write also deletes charges older than the window.#src("scripts/tollbooth_state.py", lines: 163)
    + The count adds up the charges of this hour and the 24 before it. The hour after counts too, in case the
      clock stepped.#src("scripts/tollbooth_state.py", lines: (211, 214)) #src("scripts/tollbooth_state.py", lines: 41)
    + A request is refused once the count reaches the budget.#src("scripts/tollbooth_throttle.py", lines: (243, 244))

    Because hours are counted whole, the window is 24 to 25 hours long.#src("docs/design.md", lines: (58, 59))
    The charges live with the rest of the shared state. Read more: @shared-state
  ]

  #panel[What happens when the budget runs out?][
    #example(caption: [From the project's tests: the same call twice, with a budget of 1.])[
      ```sh
      gh-tollbooth call --as lab --budget 1 --no-cache -- api repos/o/r
      gh-tollbooth call --as lab --budget 1 --no-cache -- api repos/o/r
      ```
      #src("tests/test_cli.py", lines: (284, 286))
    ][
      ```
      first:   exit 0
      second:  gh-tollbooth: the budget of 1 GitHub calls for 'lab' is used up.
               Stop querying and report what you have.
               exit 4, nothing sent
      ```
      #src("tests/test_cli.py", lines: (285, 290)) #src("scripts/tollbooth_throttle.py", lines: (81, 82)) #src("scripts/tollbooth_core.py", lines: 48) #src("scripts/tollbooth_cli.py", lines: (101, 103))
    ]

    `sweep` and `repos` check the budget before their first request, so a spent budget costs
    nothing.#src("scripts/tollbooth_sweep.py", lines: 103) #src("scripts/tollbooth_repos.py", lines: 77)
    Exit 4 tells the agent to stop querying and report what it has.#src("SKILL.md", lines: 124)
  ]

  #panel[Who sets a budget, and how?][
    - `--budget` needs a label other than the default `anon`, because calls are counted per
      label.#src("scripts/tollbooth_cli.py", lines: (87, 88))
    - A label is 1 to 40 letters, digits, `.`, `_` or `-`.#src("scripts/tollbooth_text.py", lines: 18) #src("scripts/tollbooth_cli.py", lines: (85, 86))
    - `--as` and `--budget` go before or after the command; a value after it wins.#src("docs/design.md", lines: 62)
    - `TOLLBOOTH_AS` sets the label when `--as` is not given.#src("scripts/tollbooth_cli.py", lines: 137)

    In the multi-agent playbook, the orchestrator gives each subagent a unique label, `<run>-<slice>`, and its
    own budget.#src("SKILL.md", lines: (151, 152))
  ]
]
